package com.navieyes.navi_eyes

import android.content.res.AssetManager
import android.util.Log
import com.google.ai.edge.litert.CompiledModel
import com.google.ai.edge.litert.TensorBuffer
import com.google.ai.edge.litert.TensorType
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

private const val DEPTH_TAG = "NAVI-EYES.Depth"
private const val DEPTH_CHANNEL = "com.navieyes.navi_eyes/litert_depth"
private const val DEPTH_MODEL_ASSET =
    "assets/models/depth_anything_v2_small_wi8_afp32.tflite"
private const val DEPTH_SIGNATURE = "serving_default"
private const val DEPTH_INPUT_NAME = "args_0"
private const val DEPTH_OUTPUT_NAME = "output_0"
private const val DEPTH_HEIGHT = 518
private const val DEPTH_WIDTH = 686
private const val DEPTH_INPUT_ELEMENTS = 1 * 3 * DEPTH_HEIGHT * DEPTH_WIDTH
private const val DEPTH_OUTPUT_ELEMENTS = 1 * DEPTH_HEIGHT * DEPTH_WIDTH

/** Runtime Depth aislado: no comparte buffers, executor ni estado con YOLO. */
class DepthLiteRtRunner(private val assets: AssetManager) {
    private val executor = Executors.newSingleThreadExecutor { task ->
        Thread(task, "NAVI-EYES-Depth-LiteRT").apply { priority = Thread.NORM_PRIORITY }
    }
    private val inferenceActive = AtomicBoolean(false)
    private val initializationActive = AtomicBoolean(false)
    private val lock = Any()

    @Volatile private var compiledModel: CompiledModel? = null
    @Volatile private var onGpu = false
    private var inputBuffers: List<TensorBuffer> = emptyList()
    private var outputBuffers: List<TensorBuffer> = emptyList()

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, DEPTH_CHANNEL).setMethodCallHandler(::handleMethodCall)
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
            result.error("DEPTH_INITIALIZING", "Depth ya se está inicializando.", null)
            return
        }
        executor.execute {
            var pendingModel: CompiledModel? = null
            var pendingInputs: List<TensorBuffer> = emptyList()
            var pendingOutputs: List<TensorBuffer> = emptyList()
            try {
                log("initialization start runtime=2.1.5")
                val assetKey = FlutterInjector.instance().flutterLoader()
                    .getLookupKeyForAsset(DEPTH_MODEL_ASSET)
                val loaded = loadCompiledModel(assets, assetKey, DEPTH_TAG)
                onGpu = loaded.onGpu
                val model = loaded.model
                pendingModel = model
                verifyTensorType(
                    model.getInputTensorType(DEPTH_INPUT_NAME, DEPTH_SIGNATURE),
                    listOf(1, 3, DEPTH_HEIGHT, DEPTH_WIDTH),
                    "input",
                )
                verifyTensorType(
                    model.getOutputTensorType(DEPTH_OUTPUT_NAME, DEPTH_SIGNATURE),
                    listOf(1, DEPTH_HEIGHT, DEPTH_WIDTH),
                    "output",
                )
                val newInputs = model.createInputBuffers(DEPTH_SIGNATURE)
                val newOutputs = model.createOutputBuffers(DEPTH_SIGNATURE)
                pendingInputs = newInputs
                pendingOutputs = newOutputs
                check(newInputs.size == 1 && newOutputs.size == 1) {
                    "Depth requiere exactamente una entrada y una salida."
                }
                synchronized(lock) {
                    compiledModel = model
                    inputBuffers = newInputs
                    outputBuffers = newOutputs
                }
                pendingModel = null
                pendingInputs = emptyList()
                pendingOutputs = emptyList()
                log("input=[1,3,518,686] FLOAT32 output=[1,518,686] FLOAT32 ready")
                result.success(contract())
            } catch (error: Throwable) {
                pendingOutputs.forEach(TensorBuffer::close)
                pendingInputs.forEach(TensorBuffer::close)
                pendingModel?.close()
                closeNativeResources()
                reportError(result, "DEPTH_INITIALIZATION_FAILED", error)
            } finally {
                initializationActive.set(false)
            }
        }
    }

    private fun runInference(call: MethodCall, result: MethodChannel.Result) {
        // La llamada llega aquí después de que StandardMethodCodec decodificó
        // el Float32List como FloatArray, sin List<Double> ni boxing por valor.
        val nativeReceivedEpochMicros = System.currentTimeMillis() * 1_000L
        val input = (call.arguments as? Map<*, *>)?.get("input") as? FloatArray
        if (input == null || input.size != DEPTH_INPUT_ELEMENTS) {
            result.error(
                "DEPTH_INVALID_INPUT",
                "Input Depth inválido: ${input?.size}; esperado: $DEPTH_INPUT_ELEMENTS.",
                null,
            )
            return
        }
        if (compiledModel == null) {
            result.error("DEPTH_NOT_INITIALIZED", "Depth no está inicializado.", null)
            return
        }
        if (!inferenceActive.compareAndSet(false, true)) {
            result.error("DEPTH_BUSY", "Ya existe una inferencia Depth activa.", null)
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
                        model = checkNotNull(compiledModel) { "Depth fue liberado." }
                        inputs = inputBuffers
                        outputs = outputBuffers
                    }
                    val inputWriteStartedNanos = System.nanoTime()
                    inputs.single().writeFloat(input)
                    val inputTensorWriteMicros =
                        (System.nanoTime() - inputWriteStartedNanos) / 1_000L
                    val startedNanos = System.nanoTime()
                    model.run(inputs, outputs, DEPTH_SIGNATURE)
                    val inferenceMicros = (System.nanoTime() - startedNanos) / 1_000L
                    val outputReadStartedNanos = System.nanoTime()
                    val output = outputs.single().readFloat()
                    val outputTensorReadMicros =
                        (System.nanoTime() - outputReadStartedNanos) / 1_000L
                    check(output.size == DEPTH_OUTPUT_ELEMENTS) {
                        "Output Depth con ${output.size}; esperado: $DEPTH_OUTPUT_ELEMENTS."
                    }
                    val outputValidationStartedNanos = System.nanoTime()
                    check(output.all(Float::isFinite)) { "Output Depth no finito." }
                    val nativeOutputValidationMicros =
                        (System.nanoTime() - outputValidationStartedNanos) / 1_000L
                    val nativeFinishedEpochMicros = System.currentTimeMillis() * 1_000L
                    return mapOf(
                        "output" to output,
                        "inferenceMicros" to inferenceMicros,
                        "nativeReceivedEpochMicros" to nativeReceivedEpochMicros,
                        "nativeFinishedEpochMicros" to nativeFinishedEpochMicros,
                        "nativeQueueWaitMicros" to nativeQueueWaitMicros,
                        "inputTensorWriteMicros" to inputTensorWriteMicros,
                        "outputTensorReadMicros" to outputTensorReadMicros,
                        "nativeOutputValidationMicros" to nativeOutputValidationMicros,
                    )
                }
                val response = try {
                    infer()
                } catch (error: Throwable) {
                    // La GPU compiló el modelo pero falló al inferir: se vuelve a
                    // la CPU (como antes) y se reintenta una vez.
                    if (!onGpu) throw error
                    Log.w(DEPTH_TAG, "GPU falló al inferir; se usa CPU", error)
                    reloadOnCpu()
                    infer()
                }
                result.success(response)
            } catch (error: Throwable) {
                reportError(result, "DEPTH_INFERENCE_FAILED", error)
            } finally {
                inferenceActive.set(false)
            }
        }
    }

    private fun disposeModel(result: MethodChannel.Result) {
        // El executor serial garantiza que run() termine antes de liberar buffers.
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
            .getLookupKeyForAsset(DEPTH_MODEL_ASSET)
        val loaded = loadCompiledModel(assets, assetKey, DEPTH_TAG, preferGpu = false)
        val model = loaded.model
        try {
            verifyTensorType(
                model.getInputTensorType(DEPTH_INPUT_NAME, DEPTH_SIGNATURE),
                listOf(1, 3, DEPTH_HEIGHT, DEPTH_WIDTH),
                "input",
            )
            verifyTensorType(
                model.getOutputTensorType(DEPTH_OUTPUT_NAME, DEPTH_SIGNATURE),
                listOf(1, DEPTH_HEIGHT, DEPTH_WIDTH),
                "output",
            )
            val newInputs = model.createInputBuffers(DEPTH_SIGNATURE)
            val newOutputs = model.createOutputBuffers(DEPTH_SIGNATURE)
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

    private fun verifyTensorType(type: TensorType, shape: List<Int>, label: String) {
        check(type.elementType == TensorType.ElementType.FLOAT) {
            "$label Depth no es FLOAT32: ${type.elementType}"
        }
        check(type.layout?.dimensions == shape) {
            "Shape $label Depth inesperado: ${type.layout?.dimensions}"
        }
    }

    private fun contract(): Map<String, Any> = mapOf(
        "inputShape" to listOf(1, 3, DEPTH_HEIGHT, DEPTH_WIDTH),
        "inputType" to "FLOAT32",
        "outputShape" to listOf(1, DEPTH_HEIGHT, DEPTH_WIDTH),
        "outputType" to "FLOAT32",
    )

    private fun reportError(
        result: MethodChannel.Result,
        code: String,
        error: Throwable,
    ) {
        Log.e(DEPTH_TAG, "NAVI-EYES.Depth: $code: ${error.message}", error)
        result.error(code, error.message ?: error.javaClass.simpleName, error.stackTraceToString())
    }

    private fun log(message: String) {
        Log.i(DEPTH_TAG, "NAVI-EYES.Depth: $message")
    }
}
