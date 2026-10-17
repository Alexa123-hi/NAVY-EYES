package com.navieyes.segmentationsmoke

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
import java.security.MessageDigest
import java.util.Locale

private const val TAG = "NAVI-EYES SegmentationSmoke"
private const val MODEL_ASSET = "segformer_b0_ade20k_float.tflite"
private const val RUNTIME_VERSION = "2.1.5"
private const val MODEL_BYTES = 15_113_532L
private const val MODEL_SHA256 = "B4B970ADF77E79F3EE8A082237FD97472E47712FE679992FE7678F15FDA797CD"
private const val INPUT_HEIGHT = 512
private const val INPUT_WIDTH = 512
private const val INPUT_CHANNELS = 3
private const val INPUT_ELEMENTS = INPUT_HEIGHT * INPUT_WIDTH * INPUT_CHANNELS
private const val OUTPUT_HEIGHT = 128
private const val OUTPUT_WIDTH = 128
private const val CLASS_COUNT = 150
private const val OUTPUT_ELEMENTS = OUTPUT_HEIGHT * OUTPUT_WIDTH * CLASS_COUNT

class SegmentationSmokeActivity : Activity() {
    private lateinit var status: TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        status = TextView(this).apply {
            text = "Ejecutando smoke test SegFormer-B0 ADE20K con LiteRT…"
            textSize = 18f
            gravity = Gravity.CENTER
            setPadding(48, 48, 48, 48)
            contentDescription = text
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        setContentView(ScrollView(this).apply { addView(status) })
        Thread(::runSmokeTest, "NAVI-EYES-Segmentation-Smoke").start()
    }

    private fun runSmokeTest() {
        var model: CompiledModel? = null
        var inputBuffers: List<TensorBuffer> = emptyList()
        var outputBuffers: List<TensorBuffer> = emptyList()
        try {
            val initializationStartedNanos = System.nanoTime()
            log("runtime=$RUNTIME_VERSION")
            log("accelerator=CPU")
            log("model=$MODEL_ASSET")
            val modelBytes = countAssetBytes(MODEL_ASSET)
            check(modelBytes == MODEL_BYTES) {
                "Tamaño inesperado: $modelBytes; esperado: $MODEL_BYTES"
            }
            log("model bytes=$modelBytes")
            val modelSha256 = sha256Asset(MODEL_ASSET)
            log("model SHA-256=$modelSha256")
            check(modelSha256 == MODEL_SHA256) {
                "SHA-256 inesperado: $modelSha256; esperado: $MODEL_SHA256"
            }

            model = CompiledModel.create(
                assets,
                MODEL_ASSET,
                CompiledModel.Options(Accelerator.CPU),
            )
            // El export no contiene SignatureDef; se ejecuta el subgrafo 0.
            inputBuffers = model.createInputBuffers(0)
            outputBuffers = model.createOutputBuffers(0)
            check(inputBuffers.size == 1) { "Inputs inesperados: ${inputBuffers.size}" }
            check(outputBuffers.size == 1) { "Outputs inesperados: ${outputBuffers.size}" }
            log("input=[1,512,512,3] FLOAT32")
            log("output=[1,128,128,150] FLOAT32")
            log("inputElements=$INPUT_ELEMENTS")
            log("outputElements=$OUTPUT_ELEMENTS")

            inputBuffers.single().writeFloat(createSyntheticInput())
            val initializationMillis = elapsedMillis(initializationStartedNanos)
            log("initializationMs=${formatDecimal(initializationMillis)}")
            log("inference start")
            val inferenceStartedNanos = System.nanoTime()
            model.run(inputBuffers, outputBuffers, 0)
            val inferenceMillis = elapsedMillis(inferenceStartedNanos)

            val output = outputBuffers.single().readFloat()
            check(output.size == OUTPUT_ELEMENTS) {
                "Output con ${output.size} elementos; esperados: $OUTPUT_ELEMENTS"
            }
            var minimum = Float.POSITIVE_INFINITY
            var maximum = Float.NEGATIVE_INFINITY
            var sum = 0.0
            var finite = true
            output.forEach { value ->
                finite = finite && value.isFinite()
                if (value < minimum) minimum = value
                if (value > maximum) maximum = value
                sum += value
            }
            check(finite) { "El output contiene valores no finitos" }
            check(minimum < maximum) { "Los logits no presentan variación: $minimum" }
            val mean = sum / output.size

            val histogram = IntArray(CLASS_COUNT)
            val pixelCount = OUTPUT_HEIGHT * OUTPUT_WIDTH
            for (pixel in 0 until pixelCount) {
                val base = pixel * CLASS_COUNT
                var winningClass = 0
                var winningLogit = output[base]
                for (classId in 1 until CLASS_COUNT) {
                    val logit = output[base + classId]
                    if (logit > winningLogit) {
                        winningLogit = logit
                        winningClass = classId
                    }
                }
                check(winningClass in 0 until CLASS_COUNT)
                histogram[winningClass]++
            }
            val uniqueClassIds = histogram.indices.filter { histogram[it] > 0 }
            val dominantClass = histogram.indices.maxByOrNull { histogram[it] }
                ?: error("Histograma vacío")
            val dominantPercent = histogram[dominantClass] * 100.0 / pixelCount
            val classHistogram = uniqueClassIds.joinToString(",", prefix = "{", postfix = "}") {
                "$it:${histogram[it]}"
            }

            log("invoke success")
            log("finite=$finite")
            log("minLogit=$minimum")
            log("maxLogit=$maximum")
            log("meanLogit=$mean")
            log("argmaxPixels=$pixelCount")
            log("uniqueClassIds=$uniqueClassIds")
            log("classHistogram=$classHistogram")
            log("dominantClass=$dominantClass")
            log("dominantPercent=${formatDecimal(dominantPercent)}")
            log("inferenceMs=${formatDecimal(inferenceMillis)}")
            log("PHYSICAL TEST PASSED")
            showStatus(
                "ÉXITO: SegFormer-B0 produjo logits ADE20K finitos por CPU " +
                    "en ${formatDecimal(inferenceMillis)} ms.",
            )
        } catch (error: Throwable) {
            Log.e(TAG, "NAVI-EYES SegmentationSmoke: invoke failed: ${error.message}", error)
            showStatus("FALLO: ${error.javaClass.simpleName}: ${error.message}")
        } finally {
            outputBuffers.forEach(TensorBuffer::close)
            inputBuffers.forEach(TensorBuffer::close)
            model?.close()
        }
    }

    private fun createSyntheticInput(): FloatArray {
        val input = FloatArray(INPUT_ELEMENTS)
        var index = 0
        for (y in 0 until INPUT_HEIGHT) {
            for (x in 0 until INPUT_WIDTH) {
                input[index++] = x.toFloat() / (INPUT_WIDTH - 1)
                input[index++] = y.toFloat() / (INPUT_HEIGHT - 1)
                input[index++] = 0.5f
            }
        }
        return input
    }

    private fun countAssetBytes(name: String): Long = assets.open(name).use { stream ->
        val chunk = ByteArray(64 * 1024)
        var total = 0L
        while (true) {
            val read = stream.read(chunk)
            if (read < 0) break
            total += read
        }
        total
    }

    private fun sha256Asset(name: String): String = assets.open(name).use { stream ->
        val digest = MessageDigest.getInstance("SHA-256")
        val chunk = ByteArray(64 * 1024)
        while (true) {
            val read = stream.read(chunk)
            if (read < 0) break
            digest.update(chunk, 0, read)
        }
        digest.digest().joinToString("") { "%02X".format(Locale.US, it.toInt() and 0xff) }
    }

    private fun elapsedMillis(startedNanos: Long): Double =
        (System.nanoTime() - startedNanos) / 1_000_000.0

    private fun formatDecimal(value: Double): String = String.format(Locale.US, "%.3f", value)

    private fun log(message: String) {
        Log.i(TAG, "NAVI-EYES SegmentationSmoke: $message")
    }

    private fun showStatus(message: String) {
        runOnUiThread {
            status.text = message
            status.contentDescription = message
        }
    }
}
