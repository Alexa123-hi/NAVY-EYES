package com.navieyes.navi_eyes

import android.content.res.AssetManager
import android.util.Log
import com.google.ai.edge.litert.CompiledModel
import com.google.ai.edge.litert.TensorBuffer
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

private const val SEGMENTATION_TAG = "NAVI-EYES.SegFormer"
private const val SEGMENTATION_CHANNEL = "com.navieyes.navi_eyes/litert_segmentation"
private const val SEGMENTATION_MODEL_ASSET = "assets/models/segformer_b0_ade20k_float.tflite"
private const val SEGMENTATION_INPUT_ELEMENTS = 1 * 512 * 512 * 3
private const val SEGMENTATION_OUTPUT_WIDTH = 128
private const val SEGMENTATION_OUTPUT_HEIGHT = 128
private const val SEGMENTATION_CLASS_COUNT = 150
private const val SEGMENTATION_OUTPUT_ELEMENTS =
    SEGMENTATION_OUTPUT_WIDTH * SEGMENTATION_OUTPUT_HEIGHT * SEGMENTATION_CLASS_COUNT
private val SEGMENTATION_KEEP_IDS = intArrayOf(0, 3, 6, 11, 14, 32, 38, 53, 59, 95, 96)

/** Solo para el mapa de etiquetas (mismo orden que segmentationObstacleClasses). */
private val SEGMENTATION_OBSTACLE_IDS =
    intArrayOf(93, 42, 87, 4, 43, 138, 41, 111, 17, 121, 33, 15, 10, 35, 44, 24, 62, 45, 8)

/** Valor del mapa de etiquetas para píxeles cuyo argmax no es una clase KEEP. */
private const val SEGMENTATION_UNLABELED: Byte = 0xFF.toByte()

/** Runtime aislado de SegFormer. Resume el tensor en nativo antes del MethodChannel. */
class SegmentationLiteRtRunner(private val assets: AssetManager) {
    private val executor = Executors.newSingleThreadExecutor { task ->
        Thread(task, "NAVI-EYES-SegFormer-LiteRT").apply { priority = Thread.NORM_PRIORITY }
    }
    private val inferenceActive = AtomicBoolean(false)
    private val initializationActive = AtomicBoolean(false)
    private val lock = Any()

    @Volatile private var compiledModel: CompiledModel? = null
    @Volatile private var onGpu = false
    private var inputBuffers: List<TensorBuffer> = emptyList()
    private var outputBuffers: List<TensorBuffer> = emptyList()

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, SEGMENTATION_CHANNEL).setMethodCallHandler(::handleMethodCall)
    }

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "initializeModel" -> initializeModel(result)
            "runInference" -> runInference(call, result)
            "dispose" -> disposeModel(result)
            else -> result.notImplemented()
        }
    }

    private fun initializeModel(result: MethodChannel.Result) {
        if (compiledModel != null) {
            result.success(contract())
            return
        }
        if (!initializationActive.compareAndSet(false, true)) {
            result.error("SEGMENTATION_INITIALIZING", "SegFormer ya se está inicializando.", null)
            return
        }
        executor.execute {
            var pendingModel: CompiledModel? = null
            var pendingInputs: List<TensorBuffer> = emptyList()
            var pendingOutputs: List<TensorBuffer> = emptyList()
            try {
                log("initialization start runtime=2.1.5")
                val assetKey = FlutterInjector.instance().flutterLoader()
                    .getLookupKeyForAsset(SEGMENTATION_MODEL_ASSET)
                val loaded = loadCompiledModel(assets, assetKey, SEGMENTATION_TAG)
                onGpu = loaded.onGpu
                val model = loaded.model
                pendingModel = model
                // Este artefacto no contiene SignatureDef; usa el subgrafo 0.
                val newInputs = model.createInputBuffers(0)
                val newOutputs = model.createOutputBuffers(0)
                pendingInputs = newInputs
                pendingOutputs = newOutputs
                check(newInputs.size == 1 && newOutputs.size == 1) {
                    "SegFormer requiere exactamente una entrada y una salida."
                }
                synchronized(lock) {
                    compiledModel = model
                    inputBuffers = newInputs
                    outputBuffers = newOutputs
                }
                pendingModel = null
                pendingInputs = emptyList()
                pendingOutputs = emptyList()
                log("input=[1,512,512,3] FLOAT32 output=[1,128,128,150] FLOAT32 ready")
                result.success(contract())
            } catch (error: Throwable) {
                pendingOutputs.forEach(TensorBuffer::close)
                pendingInputs.forEach(TensorBuffer::close)
                pendingModel?.close()
                closeNativeResources()
                reportError(result, "SEGMENTATION_INITIALIZATION_FAILED", error)
            } finally {
                initializationActive.set(false)
            }
        }
    }

    private fun runInference(call: MethodCall, result: MethodChannel.Result) {
        val nativeReceivedEpochMicros = System.currentTimeMillis() * 1_000L
        val input = (call.arguments as? Map<*, *>)?.get("input") as? FloatArray
        if (input == null || input.size != SEGMENTATION_INPUT_ELEMENTS) {
            result.error(
                "SEGMENTATION_INVALID_INPUT",
                "Input SegFormer inválido: ${input?.size}; esperado $SEGMENTATION_INPUT_ELEMENTS.",
                null,
            )
            return
        }
        if (compiledModel == null) {
            result.error("SEGMENTATION_NOT_INITIALIZED", "SegFormer no está inicializado.", null)
            return
        }
        if (!inferenceActive.compareAndSet(false, true)) {
            result.error("SEGMENTATION_BUSY", "Ya existe una inferencia SegFormer activa.", null)
            return
        }
        val queuedNanos = System.nanoTime()
        executor.execute {
            try {
                fun infer(): Map<String, Any> {
                    val nativeQueueWaitMicros = (System.nanoTime() - queuedNanos) / 1_000L
                    val model: CompiledModel
                    val inputs: List<TensorBuffer>
                    val outputs: List<TensorBuffer>
                    synchronized(lock) {
                        model = checkNotNull(compiledModel) { "SegFormer fue liberado." }
                        inputs = inputBuffers
                        outputs = outputBuffers
                    }
                    val writeStarted = System.nanoTime()
                    inputs.single().writeFloat(input)
                    val inputTensorWriteMicros = (System.nanoTime() - writeStarted) / 1_000L
                    val inferenceStarted = System.nanoTime()
                    model.run(inputs, outputs, 0)
                    val inferenceMicros = (System.nanoTime() - inferenceStarted) / 1_000L
                    val readStarted = System.nanoTime()
                    val logits = outputs.single().readFloat()
                    val outputTensorReadMicros = (System.nanoTime() - readStarted) / 1_000L
                    check(logits.size == SEGMENTATION_OUTPUT_ELEMENTS) {
                        "Output SegFormer con ${logits.size}; esperado $SEGMENTATION_OUTPUT_ELEMENTS."
                    }
                    val summaryStarted = System.nanoTime()
                    val summary = summarize(logits)
                    val argmaxSummaryMicros = (System.nanoTime() - summaryStarted) / 1_000L
                    val nativeFinishedEpochMicros = System.currentTimeMillis() * 1_000L
                    return mapOf(
                        "classIds" to SEGMENTATION_KEEP_IDS,
                        "totalCounts" to summary.total,
                        "leftCounts" to summary.left,
                        "frontCounts" to summary.front,
                        "rightCounts" to summary.right,
                        "labelMap" to summary.labels,
                        "pixelCount" to SEGMENTATION_OUTPUT_WIDTH * SEGMENTATION_OUTPUT_HEIGHT,
                        "inferenceMicros" to inferenceMicros,
                        "argmaxSummaryMicros" to argmaxSummaryMicros,
                        "nativeReceivedEpochMicros" to nativeReceivedEpochMicros,
                        "nativeFinishedEpochMicros" to nativeFinishedEpochMicros,
                        "nativeQueueWaitMicros" to nativeQueueWaitMicros,
                        "inputTensorWriteMicros" to inputTensorWriteMicros,
                        "outputTensorReadMicros" to outputTensorReadMicros,
                    )
                }
                val response = try {
                    infer()
                } catch (error: Throwable) {
                    // La GPU compiló el modelo pero falló al inferir: se vuelve a
                    // la CPU (como antes) y se reintenta una vez.
                    if (!onGpu) throw error
                    Log.w(SEGMENTATION_TAG, "GPU falló al inferir; se usa CPU", error)
                    reloadOnCpu()
                    infer()
                }
                result.success(response)
            } catch (error: Throwable) {
                reportError(result, "SEGMENTATION_INFERENCE_FAILED", error)
            } finally {
                inferenceActive.set(false)
            }
        }
    }

    private fun summarize(logits: FloatArray): SegmentationCounts {
        val lookup = IntArray(SEGMENTATION_CLASS_COUNT) { -1 }
        SEGMENTATION_KEEP_IDS.forEachIndexed { index, classId -> lookup[classId] = index }
        // El mapa de etiquetas añade obstáculos tras las KEEP; los conteos no.
        val labelLookup = lookup.copyOf()
        SEGMENTATION_OBSTACLE_IDS.forEachIndexed { index, classId ->
            labelLookup[classId] = SEGMENTATION_KEEP_IDS.size + index
        }
        val total = IntArray(SEGMENTATION_KEEP_IDS.size)
        val left = IntArray(SEGMENTATION_KEEP_IDS.size)
        val front = IntArray(SEGMENTATION_KEEP_IDS.size)
        val right = IntArray(SEGMENTATION_KEEP_IDS.size)
        val pixels = SEGMENTATION_OUTPUT_WIDTH * SEGMENTATION_OUTPUT_HEIGHT
        // Índice de etiqueta del argmax por píxel (16 KB): permite regiones arbitrarias
        // en Dart sin transportar los logits.
        val labels = ByteArray(pixels) { SEGMENTATION_UNLABELED }
        for (pixel in 0 until pixels) {
            val base = pixel * SEGMENTATION_CLASS_COUNT
            var winner = 0
            var winningLogit = logits[base]
            check(winningLogit.isFinite()) { "Output SegFormer no finito." }
            for (classId in 1 until SEGMENTATION_CLASS_COUNT) {
                val logit = logits[base + classId]
                check(logit.isFinite()) { "Output SegFormer no finito." }
                if (logit > winningLogit) {
                    winningLogit = logit
                    winner = classId
                }
            }
            val labelIndex = labelLookup[winner]
            if (labelIndex >= 0) labels[pixel] = labelIndex.toByte()
            val keepIndex = lookup[winner]
            if (keepIndex < 0) continue
            total[keepIndex]++
            val x = pixel % SEGMENTATION_OUTPUT_WIDTH
            when {
                x * 3 < SEGMENTATION_OUTPUT_WIDTH -> left[keepIndex]++
                x * 3 < SEGMENTATION_OUTPUT_WIDTH * 2 -> front[keepIndex]++
                else -> right[keepIndex]++
            }
        }
        return SegmentationCounts(total, left, front, right, labels)
    }

    private fun disposeModel(result: MethodChannel.Result) {
        // El executor serial espera una inferencia activa antes de liberar recursos.
        executor.execute {
            closeNativeResources()
            log("disposed")
            result.success(null)
        }
    }

    /** Vuelve a compilar el modelo solo en CPU (la GPU falló); en el executor. */
    private fun reloadOnCpu() {
        closeNativeResources()
        val assetKey = FlutterInjector.instance().flutterLoader()
            .getLookupKeyForAsset(SEGMENTATION_MODEL_ASSET)
        val loaded = loadCompiledModel(assets, assetKey, SEGMENTATION_TAG, preferGpu = false)
        val model = loaded.model
        try {
            val newInputs = model.createInputBuffers(0)
            val newOutputs = model.createOutputBuffers(0)
            synchronized(lock) {
                compiledModel = model
                inputBuffers = newInputs
                outputBuffers = newOutputs
                onGpu = false
            }
        } catch (error: Throwable) {
            model.close()
            throw error
        }
    }

    private fun closeNativeResources() {
        synchronized(lock) {
            outputBuffers.forEach(TensorBuffer::close)
            inputBuffers.forEach(TensorBuffer::close)
            outputBuffers = emptyList()
            inputBuffers = emptyList()
            compiledModel?.close()
            compiledModel = null
        }
    }

    private fun contract(): Map<String, Any> = mapOf(
        "inputShape" to listOf(1, 512, 512, 3),
        "inputType" to "FLOAT32",
        "outputShape" to listOf(1, 128, 128, 150),
        "outputType" to "FLOAT32",
    )

    private fun reportError(result: MethodChannel.Result, code: String, error: Throwable) {
        Log.e(SEGMENTATION_TAG, "NAVI-EYES.SegFormer: $code: ${error.message}", error)
        result.error(code, error.message ?: error.javaClass.simpleName, error.stackTraceToString())
    }

    private fun log(message: String) {
        Log.i(SEGMENTATION_TAG, "NAVI-EYES.SegFormer: $message")
    }
}

private data class SegmentationCounts(
    val total: IntArray,
    val left: IntArray,
    val front: IntArray,
    val right: IntArray,
    val labels: ByteArray,
)
