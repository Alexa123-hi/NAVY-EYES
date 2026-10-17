# Detector general seleccionado: YOLO26n

## Decisión vigente

NAVI-EYES utiliza **YOLO26n Detect preentrenado en COCO** como único detector
general. EfficientDet-Lite0 fue el baseline anterior y permanece recuperable en
el commit Git `fd59ec2`, pero no se ejecuta junto con YOLO.

Los pesos de YOLO26n no se entrenan, ajustan ni modifican. Las clases que no son
útiles se filtran después de la inferencia; este postprocesamiento no constituye
entrenamiento ni fine-tuning. Los futuros componentes especializados también
usarán modelos preentrenados. El único modelo previsto para entrenamiento propio
es el futuro modelo de pesos/fusión.

## Artefacto integrado y procedencia

| Propiedad | Valor |
|---|---|
| Modelo fuente | `yolo26n.pt`, YOLO26 Detect preentrenado en COCO |
| Artefacto Android | `yolo26n_w8a32.tflite` |
| Fuente | Release oficial `ultralytics/yolo-flutter-app` `v0.6.6` |
| URL | `https://github.com/ultralytics/yolo-flutter-app/releases/download/v0.6.6/yolo26n_w8a32.tflite` |
| Tamaño | 2.875.553 bytes |
| SHA-256 | `d9cef07ce652ccfa9ce58e4ac8a4df98ff037739a9dad20a8afcae21b545df73` |
| Exportador en metadata | Ultralytics 8.4.104 |
| Cuantización | w8a32: pesos INT8 y activaciones FP32 |
| Tarea | Detección, 80 clases COCO |
| Licencia declarada | AGPL-3.0 / licencia comercial de Ultralytics |
| Runtime | `com.google.ai.edge.litert:litert:2.1.5`, `CompiledModel`, CPU |

Ultralytics documenta que la exportación LiteRT local se soporta en Linux
x86_64 y macOS. No se improvisó una conversión en Windows: se utilizó el artefacto
Android oficial, versionado y publicado por Ultralytics. La compatibilidad de
licencia debe revisarse antes de distribuir la aplicación, especialmente si el
proyecto no se distribuye bajo AGPL-3.0.

## Contrato real inspeccionado

El contrato fue leído directamente del FlatBuffer TFLite integrado:

| Tensor | Nombre | Forma | Tipo |
|---|---|---|---|
| Entrada | `serving_default_args_0` | `[1, 3, 640, 640]` | `float32` |
| Salida | `serving_default_output_0_output` | `[1, 84, 8400]` | `float32` |

La metadata declara `task=detect`, `imgsz=[640,640]`, `end2end=false`, 80
etiquetas COCO y `quantize=w8a32`.

La entrada es NCHW RGB normalizada a `[0,1]`. El frame orientado se escala con
letterbox hasta 640×640 y el relleno usa RGB 114. La salida contiene 8.400
candidatos con cuatro canales `xywh` normalizados a `0..1` y 80 scores. El
decoder multiplica una sola vez `x/w` por 640 y `y/h` por 640 antes de invertir
el letterbox. Como el grafo no es
end-to-end, NAVI-EYES aplica filtrado de confianza y NMS externo por clase. Las
cajas se revierten desde el letterbox al frame orientado antes de calcular
centro, área y posición izquierda/frente/derecha.

## Política de clases

El filtro independiente está en `lib/config/detection_class_filter.dart`. La
política vigente, sus categorías y la tabla completa de las 80 clases están en
`docs/YOLO_CLASS_FILTER.md` y `docs/yolo_coco_class_policy.csv`.

**KEEP no significa anunciar siempre.** Las clases `KEEP` y `PENDING` conservan
información potencialmente útil. Una capa futura de contexto/fusión decidirá
qué priorizar y comunicar; solo `IGNORE` se descarta en este punto.

## Arquitectura y rendimiento

YOLO26n ocupa solo el bloque de detector general de
`MULTI_MODEL_ARCHITECTURE.md` y produce `DetectedObject`. El vector conceptual
de 181 características no cambia. La agrupación COCO debe usar ahora los índices
consecutivos 0–79 de YOLO; EfficientDet usaba IDs COCO dispersos.

Se conserva una inferencia activa, descarte de frames, ausencia de cola, isolate
de inferencia, CPU con cuatro threads, intervalo mínimo y métricas. No se
habilitaron GPU, NNAPI ni otros delegates. El rendimiento real debe medirse en
el Samsung Galaxy S24 FE; aquí no se atribuyen cifras no observadas.

## Fuentes oficiales

- Documentación oficial de Ultralytics para YOLO26.
- Documentación oficial de exportación LiteRT.
- Repositorio oficial `ultralytics/yolo-flutter-app`, guía de modelos y release
  `v0.6.6`.
- Documentación oficial de salidas YOLO26 end-to-end y RAW.
