package com.navieyes.navi_eyes

import android.content.res.AssetManager
import android.util.Log
import com.google.ai.edge.litert.Accelerator
import com.google.ai.edge.litert.CompiledModel

/**
 * Un modelo LiteRT compilado y en qué procesador corre.
 *
 * [onGpu]: se pidió la GPU (con la CPU de respaldo para las operaciones que
 * la GPU no soporta). Si la GPU falla al inferir, quien lo usa vuelve a
 * cargarlo solo en CPU con [loadCompiledModel] (`preferGpu = false`).
 */
class LoadedModel(val model: CompiledModel, val onGpu: Boolean) {
    val acceleratorName: String get() = if (onGpu) "GPU+CPU" else "CPU"
}

/**
 * Usar la GPU para los modelos de la cámara. Apagada: medido en el Galaxy
 * S24 FE (Exynos), compilar para la GPU hacía que Explorar entorno tardara
 * de 4 a 20 s más en arrancar (profundidad) y 16 s (SegFormer) cada vez que
 * se abría la cámara, y después no inferían más rápido (SegFormer, peor:
 * ~1,5 s por ciclo frente a ~1 s en CPU).
 */
const val USE_GPU = false

/**
 * Compila un modelo de la cámara (YOLO, profundidad o SegFormer). Con
 * [preferGpu] intenta la GPU del teléfono y, si no la hay o el modelo no se
 * puede compilar para ella, usa la CPU.
 */
fun loadCompiledModel(
    assets: AssetManager,
    assetKey: String,
    tag: String,
    preferGpu: Boolean = USE_GPU,
): LoadedModel {
    if (preferGpu) {
        try {
            val model = CompiledModel.create(
                assets,
                assetKey,
                CompiledModel.Options(Accelerator.GPU, Accelerator.CPU),
            )
            Log.i(tag, "accelerator=GPU+CPU")
            return LoadedModel(model, onGpu = true)
        } catch (error: Throwable) {
            Log.w(tag, "GPU no disponible, se usa CPU: ${error.message}")
        }
    }
    val model = CompiledModel.create(
        assets,
        assetKey,
        CompiledModel.Options(Accelerator.CPU),
    )
    Log.i(tag, "accelerator=CPU")
    return LoadedModel(model, onGpu = false)
}
