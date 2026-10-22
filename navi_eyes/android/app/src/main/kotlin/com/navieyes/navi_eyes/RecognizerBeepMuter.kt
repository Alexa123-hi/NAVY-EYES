package com.navieyes.navi_eyes

import android.content.Context
import android.media.AudioManager
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Silencia el pitido que hace el reconocedor de voz de Android cada vez que
 * abre o cierra el micrófono. Con la escucha continua de Mark sonaba cada pocos
 * segundos aunque nadie lo llamara.
 *
 * Solo restaura los volúmenes que silenció él mismo (si la persona ya tenía uno
 * silenciado, lo respeta) y nunca toca el timbre ni las alarmas.
 */
class RecognizerBeepMuter(context: Context) {
    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val mutedByUs = mutableSetOf<Int>()

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "navi_eyes/recognizer_beep").setMethodCallHandler { call, result ->
            when (call.method) {
                "mute" -> {
                    // `music: false` mientras Mark habla (su voz va por ese canal).
                    val music = call.argument<Boolean>("music") ?: true
                    mute(music)
                    result.success(null)
                }
                "unmute" -> {
                    restore()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    @Synchronized
    fun mute(music: Boolean) {
        val streams = buildList {
            add(AudioManager.STREAM_NOTIFICATION)
            add(AudioManager.STREAM_SYSTEM)
            if (music) add(AudioManager.STREAM_MUSIC)
        }
        // Si ya no hay que silenciar la música (Mark va a hablar), se devuelve.
        if (!music && AudioManager.STREAM_MUSIC in mutedByUs) {
            unmuteStream(AudioManager.STREAM_MUSIC)
        }
        for (stream in streams) {
            if (stream in mutedByUs) continue
            try {
                if (audio.isStreamMute(stream)) continue
                audio.adjustStreamVolume(stream, AudioManager.ADJUST_MUTE, 0)
                mutedByUs.add(stream)
            } catch (error: SecurityException) {
                // «No molestar» activo: Android no deja tocar ese volumen.
                Log.w("NAVI-EYES Voice", "No se pudo silenciar el canal $stream", error)
            }
        }
    }

    @Synchronized
    fun restore() {
        for (stream in mutedByUs.toList()) unmuteStream(stream)
    }

    private fun unmuteStream(stream: Int) {
        try {
            audio.adjustStreamVolume(stream, AudioManager.ADJUST_UNMUTE, 0)
        } catch (error: SecurityException) {
            Log.w("NAVI-EYES Voice", "No se pudo restaurar el canal $stream", error)
        }
        mutedByUs.remove(stream)
    }
}
