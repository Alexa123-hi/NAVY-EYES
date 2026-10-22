package com.navieyes.navi_eyes

import android.util.Log
import com.google.ai.edge.litert.Accelerator
import com.google.ai.edge.litert.CompiledModel
import com.google.ai.edge.litert.TensorBuffer
import com.google.ai.edge.litert.TensorType
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

private const val TAG = "NAVI-EYES LiteRT"
private const val CHANNEL = "com.navieyes.navi_eyes/litert_yolo"
private const val MODEL_ASSET = "assets/models/yolo26n_w8a32.tflite"
private const val SIGNATURE = "serving_default"
private const val INPUT_NAME = "args_0"
private const val OUTPUT_NAME = "output_0"
private const val INPUT_ELEMENTS = 1 * 3 * 640 * 640
private const val OUTPUT_ELEMENTS = 1 * 84 * 8400

class MainActivity : FlutterActivity() {
    private val depthRunner by lazy { DepthLiteRtRunner(assets) }
    private val segmentationRunner by lazy { SegmentationLiteRtRunner(assets) }
    private val beepMuter by lazy { RecognizerBeepMuter(applicationContext) }
    private val executor = Executors.newSingleThreadExecutor { task ->
        Thread(task, "NAVI-EYES-LiteRT").apply { priority = Thread.NORM_PRIORITY }
    }
    private val inferenceActive = AtomicBoolean(false)
    private val initializationActive = AtomicBoolean(false)
    private val lock = Any()

    @Volatile private var compiledModel: CompiledModel? = null
    private var inputBuffers: List<TensorBuffer> = emptyList()
    private var outputBuffers: List<TensorBuffer> = emptyList()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "navi_eyes/research_storage")
            .setMethodCallHandler { call, result ->
                if (call.method == "privateDirectory") {
                    result.success(java.io.File(noBackupFilesDir, "fusion_research").absolutePath)
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler(::handleMethodCall)
        depthRunner.register(flutterEngine.dartExecutor.binaryMessenger)
        segmentationRunner.register(flutterEngine.dartExecutor.binaryMessenger)
        beepMuter.register(flutterEngine.dartExecutor.binaryMessenger)
    }

    // Al salir de la app nunca se dejan volúmenes silenciados.
    override fun onPause() {
        beepMuter.restore()
        super.onPause()
    }

    override fun onDestroy() {
        beepMuter.restore()
        super.onDestroy()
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
            result.error("INITIALIZING", "LiteRT ya se está inicializando.", null)
            return
        }
        executor.execute {
            var pendingModel: CompiledModel? = null
            var pendingInputs: List<TensorBuffer> = emptyList()
            var pendingOutputs: List<TensorBuffer> = emptyList()
            try {
                log("initialization start")
                log("runtime=2.1.5 accelerator=CPU")
                val assetKey = FlutterInjector.instance().flutterLoader()
                    .getLookupKeyForAsset(MODEL_ASSET)
                val model = CompiledModel.create(
                    assets,
                    assetKey,
                    CompiledModel.Options(Accelerator.CPU),
                )
                pendingModel = model
                val inputType = model.getInputTensorType(INPUT_NAME, SIGNATURE)
                val outputType = model.getOutputTensorType(OUTPUT_NAME, SIGNATURE)
                verifyTensorType(inputType, listOf(1, 3, 640, 640), "input")
                verifyTensorType(outputType, listOf(1, 84, 8400), "output")
                val newInputs = model.createInputBuffers(SIGNATURE)
                val newOutputs = model.createOutputBuffers(SIGNATURE)
                pendingInputs = newInputs
                pendingOutputs = newOutputs
                check(newInputs.size == 1) { "Se esperaba exactamente una entrada." }
                check(newOutputs.size == 1) { "Se esperaba exactamente una salida." }
                synchronized(lock) {
                    compiledModel = model
                    inputBuffers = newInputs
                    outputBuffers = newOutputs
                }
                pendingModel = null
                pendingInputs = emptyList()
                pendingOutputs = emptyList()
                log("input=[1,3,640,640] FLOAT32")
                log("output=[1,84,8400] FLOAT32")
                log("ready")
                result.success(contract())
            } catch (error: Throwable) {
                pendingOutputs.forEach(TensorBuffer::close)
                pendingInputs.forEach(TensorBuffer::close)
                pendingModel?.close()
                closeNativeResources()
                reportError(result, "INITIALIZATION_FAILED", error)
            } finally {
                initializationActive.set(false)
            }
        }
    }

    private fun runInference(call: MethodCall, result: MethodChannel.Result) {
        val arguments = call.arguments as? Map<*, *>
        val input = arguments?.get("input") as? FloatArray
        if (input == null) {
            result.error("INVALID_INPUT", "El input debe ser Float32List.", null)
            return
        }
        if (input.size != INPUT_ELEMENTS) {
            result.error(
                "INVALID_INPUT_SIZE",
                "Input con ${input.size} elementos; esperados: $INPUT_ELEMENTS.",
                null,
            )
            return
        }
        if (compiledModel == null) {
            result.error("NOT_INITIALIZED", "LiteRT no está inicializado.", null)
            return
        }
        if (!inferenceActive.compareAndSet(false, true)) {
            result.error("INFERENCE_BUSY", "Ya existe una inferencia activa.", null)
            return
        }
        val nativeReceivedEpochMicros = System.currentTimeMillis() * 1_000L
        executor.execute {
            try {
                log("inference start")
                log("input elements=${input.size}")
                val model: CompiledModel
                val inputs: List<TensorBuffer>
                val outputs: List<TensorBuffer>
                synchronized(lock) {
                    model = checkNotNull(compiledModel) { "LiteRT fue liberado." }
                    inputs = inputBuffers
                    outputs = outputBuffers
                }
                inputs.single().writeFloat(input)
                val startedNanos = System.nanoTime()
                model.run(inputs, outputs, SIGNATURE)
                val inferenceMicros = (System.nanoTime() - startedNanos) / 1_000L
                val output = outputs.single().readFloat()
                check(output.size == OUTPUT_ELEMENTS) {
                    "Output con ${output.size} elementos; esperados: $OUTPUT_ELEMENTS."
                }
                check(output.all(Float::isFinite)) { "El output contiene valores no finitos." }
                val nativeFinishedEpochMicros = System.currentTimeMillis() * 1_000L
                log("invoke success")
                log("output elements=${output.size}")
                log("inference=${inferenceMicros / 1_000.0}ms")
                result.success(
                    mapOf(
                        "output" to output,
                        "inferenceMicros" to inferenceMicros,
                        "nativeReceivedEpochMicros" to nativeReceivedEpochMicros,
                        "nativeFinishedEpochMicros" to nativeFinishedEpochMicros,
                    ),
                )
            } catch (error: Throwable) {
                reportError(result, "INFERENCE_FAILED", error)
            } finally {
                inferenceActive.set(false)
            }
        }
    }

    private fun disposeModel(result: MethodChannel.Result) {
        executor.execute {
            closeNativeResources()
            result.success(null)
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

    private fun verifyTensorType(type: TensorType, shape: List<Int>, label: String) {
        check(type.elementType == TensorType.ElementType.FLOAT) {
            "$label no es FLOAT32: ${type.elementType}"
        }
        check(type.layout?.dimensions == shape) {
            "Shape $label inesperado: ${type.layout?.dimensions}"
        }
    }

    private fun contract(): Map<String, Any> = mapOf(
        "inputShape" to listOf(1, 3, 640, 640),
        "inputType" to "FLOAT32",
        "outputShape" to listOf(1, 84, 8400),
        "outputType" to "FLOAT32",
    )

    private fun reportError(
        result: MethodChannel.Result,
        code: String,
        error: Throwable,
    ) {
        Log.e(TAG, "[NAVI-EYES LiteRT] $code: ${error.message}", error)
        result.error(code, error.message ?: error.javaClass.simpleName, error.stackTraceToString())
    }

    private fun log(message: String) {
        Log.i(TAG, "[NAVI-EYES LiteRT] $message")
    }
}
