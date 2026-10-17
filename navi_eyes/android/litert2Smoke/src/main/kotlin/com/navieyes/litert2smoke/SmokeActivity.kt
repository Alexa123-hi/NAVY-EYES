package com.navieyes.litert2smoke

import android.app.Activity
import android.os.Bundle
import android.util.Log
import android.view.View
import android.view.Gravity
import android.widget.ScrollView
import android.widget.TextView
import com.google.ai.edge.litert.Accelerator
import com.google.ai.edge.litert.CompiledModel
import com.google.ai.edge.litert.TensorType

private const val TAG = "YOLO LITERT2"
private const val MODEL_ASSET = "yolo26n_w8a32.tflite"
private const val RUNTIME_VERSION = "2.1.5"
private const val INPUT_ELEMENTS = 1 * 3 * 640 * 640
private const val INPUT_BYTES = INPUT_ELEMENTS * Float.SIZE_BYTES
private const val OUTPUT_ELEMENTS = 1 * 84 * 8400
private const val OUTPUT_BYTES = OUTPUT_ELEMENTS * Float.SIZE_BYTES

class SmokeActivity : Activity() {
    private lateinit var status: TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        status = TextView(this).apply {
            text = "Ejecutando smoke test YOLO26n con LiteRT 2.x…"
            textSize = 18f
            gravity = Gravity.CENTER
            setPadding(48, 48, 48, 48)
            contentDescription = text
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        setContentView(ScrollView(this).apply { addView(status) })
        Thread(::runSmokeTest, "YOLO-LiteRT2-Smoke").start()
    }

    private fun runSmokeTest() {
        var model: CompiledModel? = null
        var inputBuffers = emptyList<com.google.ai.edge.litert.TensorBuffer>()
        var outputBuffers = emptyList<com.google.ai.edge.litert.TensorBuffer>()
        try {
            log("runtime=$RUNTIME_VERSION accelerator=CPU")
            assets.open(MODEL_ASSET).use { stream ->
                check(stream.available() == 2_875_553) {
                    "Tamaño de modelo inesperado: ${stream.available()}"
                }
            }
            model = CompiledModel.create(
                assets,
                MODEL_ASSET,
                CompiledModel.Options(Accelerator.CPU),
            )
            log("model loaded")
            val inputType = model.getInputTensorType("args_0", "serving_default")
            val outputType = model.getOutputTensorType("output_0", "serving_default")
            verifyTensorType(inputType, listOf(1, 3, 640, 640), "input")
            verifyTensorType(outputType, listOf(1, 84, 8400), "output")
            log("input shape=${inputType.layout!!.dimensions} type=FLOAT32")
            log("output shape=${outputType.layout!!.dimensions} type=FLOAT32")

            val input = FloatArray(INPUT_ELEMENTS)
            check(input.size * Float.SIZE_BYTES == INPUT_BYTES)
            inputBuffers = model.createInputBuffers("serving_default")
            outputBuffers = model.createOutputBuffers("serving_default")
            check(inputBuffers.size == 1) { "Entradas inesperadas: ${inputBuffers.size}" }
            check(outputBuffers.size == 1) { "Salidas inesperadas: ${outputBuffers.size}" }
            inputBuffers.single().writeFloat(input)

            log("invoke start")
            model.run(inputBuffers, outputBuffers, "serving_default")
            val output = outputBuffers.single().readFloat()
            check(output.size == OUTPUT_ELEMENTS) {
                "Salida con ${output.size} elementos; esperados: $OUTPUT_ELEMENTS"
            }
            check(output.size * Float.SIZE_BYTES == OUTPUT_BYTES)
            check(output.all(Float::isFinite)) { "La salida contiene valores no finitos" }
            log("invoke success output elements=${output.size} bytes=${output.size * Float.SIZE_BYTES}")
            showStatus("ÉXITO: LiteRT 2.x completó la inferencia YOLO26n por CPU.")
        } catch (error: Throwable) {
            Log.e(TAG, "[YOLO LITERT2] invoke failed: ${error.message}", error)
            showStatus("FALLO: ${error::class.java.simpleName}: ${error.message}")
        } finally {
            outputBuffers.forEach { it.close() }
            inputBuffers.forEach { it.close() }
            model?.close()
        }
    }

    private fun verifyTensorType(type: TensorType, shape: List<Int>, label: String) {
        check(type.elementType == TensorType.ElementType.FLOAT) {
            "$label no es FLOAT32: ${type.elementType}"
        }
        check(type.layout?.dimensions == shape) {
            "Shape $label inesperado: ${type.layout?.dimensions}"
        }
    }

    private fun log(message: String) {
        Log.i(TAG, "[YOLO LITERT2] $message")
    }

    private fun showStatus(message: String) {
        runOnUiThread {
            status.text = message
            status.contentDescription = message
        }
    }
}
