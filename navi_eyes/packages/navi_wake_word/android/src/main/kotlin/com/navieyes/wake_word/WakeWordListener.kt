package com.navieyes.wake_word

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AutomaticGainControl
import android.media.audiofx.NoiseSuppressor
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import org.vosk.LibVosk
import org.vosk.LogLevel
import org.vosk.Model
import org.vosk.Recognizer
import java.io.File
import java.util.concurrent.Executors

private const val TAG = "NAVI-EYES Wake"
private const val MODEL_ASSET_DIR = "vosk-es"
private const val MODEL_VERSION = "vosk-model-small-es-0.42"
private const val SAMPLE_RATE = 16000

/**
 * Lo único que distingue el reconocedor del nombre. «Itan» no está en el
 * vocabulario del modelo: se escribe con palabras que sí están y suenan igual
 * («Ethan», «y tan», «ita»). `[unk]` se lleva todo lo demás.
 */
private val WAKE_GRAMMAR = JSONArray(
    listOf(
        "ethan", "y tan", "e tan", "i tan", "ita", "oye ethan", "hola ethan",
        "ethan para", "y tan para", "callate", "silencio", "basta",
        "detente", "para", "[unk]",
    ),
)

/**
 * Escucha «Itan» dentro del teléfono, sin Internet, como el «Alexa» de un
 * altavoz: graba con la fuente de llamadas (VOICE_COMMUNICATION) y el
 * cancelador de eco del teléfono, así la voz de Ethan que sale por el
 * altavoz casi no llega al reconocedor y se le puede interrumpir mientras
 * habla. Vosk transcribe en el teléfono; Dart decide si lo llamaron.
 *
 * Solo una app puede usar el micrófono a la vez: Dart lo para antes de abrir
 * el reconocedor de Google para la pregunta.
 */
class WakeWordListener(private val context: Context) : EventChannel.StreamHandler {
    private val main = Handler(Looper.getMainLooper())
    private val loader = Executors.newSingleThreadExecutor { Thread(it, "NAVI-EYES-WakeModel") }
    private var events: EventChannel.EventSink? = null

    @Volatile private var model: Model? = null
    @Volatile private var running = false
    private var thread: Thread? = null

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "navi_eyes/wake_word").setMethodCallHandler { call, result ->
            when (call.method) {
                "prepare" -> loader.execute {
                    val ok = loadModel()
                    main.post { result.success(ok) }
                }
                "start" -> loader.execute {
                    val ok = loadModel() && hasMicPermission()
                    main.post {
                        if (ok) startLoop()
                        result.success(ok && running)
                    }
                }
                "stop" -> {
                    stopLoop()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, "navi_eyes/wake_word/events").setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) {
        events = sink
    }

    override fun onCancel(arguments: Any?) {
        events = null
    }

    fun dispose() {
        stopLoop()
        model?.close()
        model = null
    }

    private fun hasMicPermission() =
        context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    /** Copia el modelo de los assets a la memoria de la app (una vez) y lo carga. */
    private fun loadModel(): Boolean {
        model?.let { return true }
        return try {
            LibVosk.setLogLevel(LogLevel.WARNINGS)
            val dir = File(context.noBackupFilesDir, MODEL_ASSET_DIR)
            val stamp = File(dir, ".version")
            if (!stamp.exists() || stamp.readText() != MODEL_VERSION) {
                dir.deleteRecursively()
                copyAssets(MODEL_ASSET_DIR, dir)
                stamp.writeText(MODEL_VERSION)
            }
            model = Model(dir.absolutePath)
            Log.i(TAG, "modelo listo")
            true
        } catch (error: Throwable) {
            Log.e(TAG, "no se pudo cargar el modelo", error)
            false
        }
    }

    private fun copyAssets(path: String, target: File) {
        val children = context.assets.list(path).orEmpty()
        if (children.isEmpty()) {
            target.parentFile?.mkdirs()
            context.assets.open(path).use { input ->
                target.outputStream().use { input.copyTo(it) }
            }
            return
        }
        target.mkdirs()
        for (child in children) copyAssets("$path/$child", File(target, child))
    }

    @SuppressLint("MissingPermission")
    private fun startLoop() {
        if (running) return
        val loaded = model ?: return
        val minBuffer = AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        val record = try {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_COMMUNICATION,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                maxOf(minBuffer, SAMPLE_RATE),
            )
        } catch (error: Throwable) {
            Log.e(TAG, "no se pudo abrir el micrófono", error)
            return
        }
        if (record.state != AudioRecord.STATE_INITIALIZED) {
            Log.e(TAG, "micrófono no inicializado")
            record.release()
            return
        }
        val headset = useHeadsetMic(record)
        val session = record.audioSessionId
        val echo = if (AcousticEchoCanceler.isAvailable()) {
            AcousticEchoCanceler.create(session)?.apply { enabled = true }
        } else null
        val noise = if (NoiseSuppressor.isAvailable()) {
            NoiseSuppressor.create(session)?.apply { enabled = true }
        } else null
        val gain = if (AutomaticGainControl.isAvailable()) {
            AutomaticGainControl.create(session)?.apply { enabled = true }
        } else null
        Log.i(
            TAG,
            "escuchando: eco=${echo?.enabled == true} ruido=${noise?.enabled == true} " +
                "ganancia=${gain?.enabled == true} audífonos=$headset",
        )
        running = true
        thread = Thread({
            // Dos reconocedores con el mismo audio: uno solo distingue el
            // nombre y las palabras para callarlo (el modelo libre escribía
            // «Itan» como «y tal», «ita» o «edad»); el otro escribe lo que se
            // dijo, para atender «Itan, abre la cámara» de corrido. Los tiempos
            // de cada palabra permiten saber qué se dijo después del nombre.
            val wake = Recognizer(loaded, SAMPLE_RATE.toFloat(), WAKE_GRAMMAR.toString())
                .apply { setWords(true) }
            val free = Recognizer(loaded, SAMPLE_RATE.toFloat()).apply { setWords(true) }
            val buffer = ShortArray(SAMPLE_RATE / 10)
            var lastPartial = ""
            try {
                record.startRecording()
                while (running) {
                    val read = record.read(buffer, 0, buffer.size)
                    if (read <= 0) continue
                    if (wake.acceptWaveForm(buffer, read)) {
                        lastPartial = ""
                        emitResult(wake.result, free = false)
                    } else {
                        val partial = JSONObject(wake.partialResult).optString("partial")
                        if (partial.isNotBlank() && partial != lastPartial) {
                            lastPartial = partial
                            emit(mapOf("text" to partial, "final" to false, "free" to false))
                        }
                    }
                    if (free.acceptWaveForm(buffer, read)) emitResult(free.result, free = true)
                }
            } catch (error: Throwable) {
                Log.e(TAG, "falló la escucha", error)
                running = false
            } finally {
                try {
                    record.stop()
                } catch (_: Throwable) {
                }
                record.release()
                if (headset) releaseHeadsetMic()
                echo?.release()
                noise?.release()
                gain?.release()
                wake.close()
                free.close()
            }
        }, "NAVI-EYES-Wake").apply { start() }
    }

    /**
     * Con audífonos Bluetooth conectados se escucha por su micrófono, que está
     * junto a la boca y oye menos la lluvia o la calle. Sin audífonos queda el
     * del teléfono, como antes.
     */
    private fun useHeadsetMic(record: AudioRecord): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return false
        val audio = context.getSystemService(AudioManager::class.java) ?: return false
        val output = audio.availableCommunicationDevices
            .firstOrNull { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO } ?: return false
        val input = audio.getDevices(AudioManager.GET_DEVICES_INPUTS)
            .firstOrNull { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
        return try {
            if (!audio.setCommunicationDevice(output)) return false
            input?.let { record.preferredDevice = it }
            true
        } catch (error: Throwable) {
            Log.w(TAG, "no se pudo usar el micrófono de los audífonos", error)
            false
        }
    }

    private fun releaseHeadsetMic() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        try {
            context.getSystemService(AudioManager::class.java)?.clearCommunicationDevice()
        } catch (_: Throwable) {
        }
    }

    private fun emitResult(json: String, free: Boolean) {
        val result = JSONObject(json)
        val text = result.optString("text")
        if (text.isBlank()) return
        val words = result.optJSONArray("result")
        val timings = buildList {
            if (words != null) {
                for (i in 0 until words.length()) {
                    val word = words.getJSONObject(i)
                    add(
                        mapOf(
                            "word" to word.optString("word"),
                            "start" to word.optDouble("start"),
                            "end" to word.optDouble("end"),
                            // Qué tan seguro está Vosk de la palabra (0–1): el
                            // eco de la voz de Ethan llega como «ita» con poca
                            // confianza; un llamado de verdad, con mucha.
                            "conf" to word.optDouble("conf", 1.0),
                        ),
                    )
                }
            }
        }
        emit(mapOf("text" to text, "final" to true, "free" to free, "words" to timings))
    }

    private fun stopLoop() {
        running = false
        val current = thread
        thread = null
        // Se espera a que suelte el micrófono antes de que Google lo abra.
        current?.join(1000)
    }

    private fun emit(event: Map<String, Any>) {
        main.post { events?.success(event) }
    }
}
