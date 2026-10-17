package com.navieyes.depthsmoke

import android.app.Activity
import android.os.Bundle
import android.util.Log
import android.view.Gravity
import android.view.View
import android.widget.ScrollView
import android.widget.TextView
import com.google.ai.edge.litert.Accelerator
import com.google.ai.edge.litert.CompiledModel
import com.google.ai.edge.litert.TensorBuffer
import com.google.ai.edge.litert.TensorType
import java.security.MessageDigest
import java.util.Locale

private const val TAG = "NAVI-EYES DepthSmoke"
private const val MODEL_ASSET = "depth_anything_v2_small_wi8_afp32.tflite"
private const val RUNTIME_VERSION = "2.1.5"
private const val SIGNATURE = "serving_default"
private const val INPUT_NAME = "args_0"
private const val OUTPUT_NAME = "output_0"
private const val INPUT_HEIGHT = 518
private const val INPUT_WIDTH = 686
private const val INPUT_ELEMENTS = 1 * 3 * INPUT_HEIGHT * INPUT_WIDTH
private const val OUTPUT_ELEMENTS = 1 * INPUT_HEIGHT * INPUT_WIDTH
private const val EXPECTED_MODEL_BYTES = 27_733_680L
private const val EXPECTED_SHA256 = "F74509422E4A9270A354B249A9193ABDD4903354BE63701262238A7F4B869611"

class DepthSmokeActivity : Activity() {
    private lateinit var status: TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        status = TextView(this).apply {
            text = "Ejecutando smoke test Depth Anything V2 Small con LiteRT…"
            textSize = 18f
            gravity = Gravity.CENTER
            setPadding(48, 48, 48, 48)
            contentDescription = text
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        setContentView(ScrollView(this).apply { addView(status) })
        Thread(::runSmokeTest, "NAVI-EYES-Depth-Smoke").start()
    }

    private fun runSmokeTest() {
        var model: CompiledModel? = null
        var inputBuffers: List<TensorBuffer> = emptyList()
        var outputBuffers: List<TensorBuffer> = emptyList()
        try {
            log("runtime=$RUNTIME_VERSION")
            log("accelerator=CPU")
            log("model=$MODEL_ASSET")
            val digest = MessageDigest.getInstance("SHA-256")
            val modelBytes = assets.open(MODEL_ASSET).use { stream ->
                val chunk = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val read = stream.read(chunk)
                    if (read < 0) break
                    digest.update(chunk, 0, read)
                    total += read
                }
                total
            }
            val modelSha256 = digest.digest().joinToString("") { "%02X".format(it) }
            check(modelBytes == EXPECTED_MODEL_BYTES) {
                "Tamaño inesperado: $modelBytes; esperado: $EXPECTED_MODEL_BYTES"
            }
            check(modelSha256 == EXPECTED_SHA256) {
                "SHA-256 inesperado: $modelSha256; esperado: $EXPECTED_SHA256"
            }
            log("model SHA-256=$modelSha256")
            log("modelBytes=$modelBytes")

            val initializationStartedNanos = System.nanoTime()
            model = CompiledModel.create(
                assets,
                MODEL_ASSET,
                CompiledModel.Options(Accelerator.CPU),
            )
            val inputType = model.getInputTensorType(INPUT_NAME, SIGNATURE)
            val outputType = model.getOutputTensorType(OUTPUT_NAME, SIGNATURE)
            verifyTensorType(inputType, listOf(1, 3, INPUT_HEIGHT, INPUT_WIDTH), "input")
            verifyTensorType(outputType, listOf(1, INPUT_HEIGHT, INPUT_WIDTH), "output")
            log("input shape=${inputType.layout!!.dimensions} type=FLOAT32")
            log("output shape=${outputType.layout!!.dimensions} type=FLOAT32")

            inputBuffers = model.createInputBuffers(SIGNATURE)
            outputBuffers = model.createOutputBuffers(SIGNATURE)
            check(inputBuffers.size == 1) { "Inputs inesperados: ${inputBuffers.size}" }
            check(outputBuffers.size == 1) { "Outputs inesperados: ${outputBuffers.size}" }
            inputBuffers.single().writeFloat(createSyntheticInput())
            val initializationMillis =
                (System.nanoTime() - initializationStartedNanos) / 1_000_000.0
            log("inputElements=$INPUT_ELEMENTS")
            log("outputElements=$OUTPUT_ELEMENTS")
            log("initializationMs=${String.format(Locale.US, "%.3f", initializationMillis)}")

            log("inference start")
            val startedNanos = System.nanoTime()
            model.run(inputBuffers, outputBuffers, SIGNATURE)
            val inferenceMillis = (System.nanoTime() - startedNanos) / 1_000_000.0
            val output = outputBuffers.single().readFloat()
            check(output.size == OUTPUT_ELEMENTS) {
                "Output con ${output.size} elementos; esperados: $OUTPUT_ELEMENTS"
            }
            check(output.all(Float::isFinite)) { "El output contiene valores no finitos" }
            val minimum = output.minOrNull() ?: error("Output vacío")
            val maximum = output.maxOrNull() ?: error("Output vacío")
            val mean = output.fold(0.0) { sum, value -> sum + value } / output.size
            log("invoke success")
            log("finite=true")
            log("min=$minimum")
            log("max=$maximum")
            log("mean=$mean")
            log("inferenceMs=${String.format(Locale.US, "%.3f", inferenceMillis)}")
            log("PHYSICAL TEST PASSED")
            showStatus(
                "ÉXITO: Depth Anything V2 Small completó una inferencia " +
                    "relativa por CPU en ${"%.1f".format(inferenceMillis)} ms.",
            )
        } catch (error: Throwable) {
            Log.e(TAG, "NAVI-EYES DepthSmoke: invoke failed: ${error.message}", error)
            showStatus("FALLO: ${error.javaClass.simpleName}: ${error.message}")
        } finally {
            outputBuffers.forEach(TensorBuffer::close)
            inputBuffers.forEach(TensorBuffer::close)
            model?.close()
        }
    }

    private fun createSyntheticInput(): FloatArray {
        val planeSize = INPUT_HEIGHT * INPUT_WIDTH
        val input = FloatArray(INPUT_ELEMENTS)
        val means = floatArrayOf(0.485f, 0.456f, 0.406f)
        val standardDeviations = floatArrayOf(0.229f, 0.224f, 0.225f)
        for (channel in 0 until 3) {
            val normalizedGray = (0.5f - means[channel]) / standardDeviations[channel]
            input.fill(normalizedGray, channel * planeSize, (channel + 1) * planeSize)
        }
        return input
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
        Log.i(TAG, "NAVI-EYES DepthSmoke: $message")
    }

    private fun showStatus(message: String) {
        runOnUiThread {
            status.text = message
            status.contentDescription = message
        }
    }
}
