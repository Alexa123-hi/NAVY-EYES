# Migración YOLO a LiteRT 2.1.5

La aplicación usa un `MethodChannel` interno en lugar de un plugin separado. Es
la frontera más pequeña para una integración exclusivamente Android y mantiene
el contrato multimodelo de Dart mediante `YoloInferenceBridge`.

## Flujo

`CameraService` y el preprocesamiento Dart producen un `Float32List` NCHW de
1.228.800 elementos. `StandardMethodCodec` lo codifica como un arreglo Float32;
Kotlin lo recibe como `FloatArray`, valida su tamaño y lo escribe sin transponer
en el buffer de entrada de LiteRT. El resultado de 705.600 Float32 cruza el mismo
canal en el orden `[1,84,8400]` y se entrega al `YoloOutputDecoder` existente.

`MainActivity` crea una sola instancia de `CompiledModel` con
`Accelerator.CPU`, valida shapes y tipos y conserva tanto el modelo como sus
buffers hasta `dispose`. La ejecución ocurre en un executor nativo de un solo
hilo. Guardas independientes en Dart y Kotlin impiden inferencias simultáneas;
no existe una cola de frames.

Se retiraron el worker isolate, `Interpreter` y `tflite_flutter`, pues no había
otro consumidor de ese runtime. El smoke test Android `litert2Smoke` permanece
como aplicación diagnóstica separada y no es dependencia de `:app`.

Las métricas distinguen preprocesamiento, transferencia Flutter a Kotlin,
inferencia LiteRT, transferencia Kotlin a Flutter, postprocesamiento, total e
inferencias por segundo. Las transferencias se estiman con marcas de tiempo de
pared a ambos lados; LiteRT se mide con reloj monotónico nativo.
