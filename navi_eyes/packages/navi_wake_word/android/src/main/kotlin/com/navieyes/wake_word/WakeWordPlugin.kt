package com.navieyes.wake_word

import io.flutter.embedding.engine.plugins.FlutterPlugin

/** Registra [WakeWordListener] en la app (Flutter lo carga solo). */
class WakeWordPlugin : FlutterPlugin {
    private var listener: WakeWordListener? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        listener = WakeWordListener(binding.applicationContext).also {
            it.register(binding.binaryMessenger)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        listener?.dispose()
        listener = null
    }
}
