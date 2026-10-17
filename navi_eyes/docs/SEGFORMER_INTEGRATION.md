# Integración de SegFormer-B0

## Modelo, procedencia y licencia

- Modelo: SegFormer-B0, checkpoint ADE20K de 150 clases.
- Artefacto: `assets/models/segformer_b0_ade20k_float.tflite`.
- Fuente: Qualcomm AI Hub (`qualcomm/Segformer-Base`), revisión
  `dfccf620614b59c8aa1894b5e8ad0cf93f863a2f`.
- SHA-256: `B4B970ADF77E79F3EE8A082237FD97472E47712FE679992FE7678F15FDA797CD`.
- Formato: TFLite FP32, 15.113.532 bytes.
- Runtime: LiteRT 2.1.5, `CompiledModel`, CPU.

El binario está sujeto a **Qualcomm AI Hub Proprietary License**. El uso actual
es académico/de prototipo. La licencia BSD-3-Clause de código relacionado no
reemplaza la licencia del artefacto, que debe revisarse antes de una distribución
de producción.

## Contrato y preprocesamiento

Entrada: tensor `image`, `[1,512,512,3]`, FLOAT32, NHWC, 786.432 elementos
(3.145.728 bytes). Se reutiliza el RGB orientado que produce el pipeline de
cámara; solo cuando el scheduler acepta una ejecución se adquiere una copia. Se
aplica resize directo bilineal a 512×512, sin crop, sin letterbox y sin cambiar
la orientación. Los canales se mantienen RGB y se escalan a `[0,1]`. El wrapper
exportado incorpora internamente la normalización torchvision/ImageNet; aplicarla
otra vez sería incorrecto.

Salida: tensor `class_logits`, `[1,128,128,150]`, FLOAT32 NHWC, 2.457.600 logits
(9.830.400 bytes, aproximadamente 9,375 MiB). Son logits, no probabilidades ni
IDs. Se obtiene la clase ganadora mediante `argmax` sobre las 150 clases, sin
softmax.

## Resumen nativo y transferencia

El output completo se lee en Kotlin, donde se valida que cada logit sea finito y
se realiza `argmax`. Para las 11 clases KEEP se acumulan conteos globales y por
tercios izquierda/frente/derecha. Los logits se descartan después de ese recorrido
y nunca se conservan en el estado Dart ni se envían por MethodChannel.

Kotlin devuelve cinco `IntArray` de 11 elementos: IDs, total, izquierda, frente y
derecha. Son 220 bytes de datos primitivos, más el sobre de `StandardMethodCodec`,
en lugar de 9.830.400 bytes de logits. La entrada sí cruza como `Float32List` /
`FloatArray`, sin `List<double>` ni boxing por elemento.

## Clases KEEP y significado

| ID | Clase |
|---:|---|
| 0 | wall |
| 3 | floor |
| 6 | road |
| 11 | sidewalk |
| 14 | door |
| 32 | fence |
| 38 | railing |
| 53 | stairs |
| 59 | stairway |
| 95 | bannister |
| 96 | escalator |

KEEP solo significa que la categoría puede aportar contexto a NAVI-EYES. No
significa que una superficie sea segura, transitable o esté libre.

## `SegmentationObservation`

La observación contiene timestamp, generación, disponibilidad, dimensiones del
mapa 128×128, tiempos del pipeline y una lista para las clases KEEP. Cada clase
tiene presencia, cobertura del mapa y distribución de sus propios píxeles entre
izquierda/frente/derecha. La distribución suma uno cuando la clase está presente.
No se retienen logits ni una máscara completa.

## Scheduler y lifecycle

`AnalysisCoordinator` usa un intervalo configurable inicial de 2.000 ms, una
única ejecución SegFormer activa y descarte inmediato al estar ocupado o antes
del intervalo. No hay cola. SegFormer espera al menos 700 ms desde el inicio de
la generación o desde el último arranque aceptado de Depth. El desfase evita que
ambos modelos pesados arranquen en el mismo instante, sin bloquear YOLO ni
serializar forzosamente todas las inferencias. Depth conserva su intervalo de
1.800 ms.

Al pausar o cerrar no se aceptan solicitudes nuevas. Un `run()` activo termina
de forma segura en el executor nativo serial; un resultado cuya generación ya no
es vigente se ignora. Después se liberan buffers y `CompiledModel`. Los errores
marcan únicamente SegFormer como no disponible: YOLO, ColorAnalyzer y Depth
continúan.

## Instrumentación

Una línea `NAVI-EYES.SegFormerPerf` por ejecución incluye generación, copia RGB,
dispatch de isolate, preprocesamiento, Dart→Kotlin, espera nativa, escritura de
input, LiteRT, lectura de output, Kotlin→Dart, argmax/resumen, total y las tres
clases KEEP principales. La UI de desarrollo muestra el total y hasta tres
coberturas. No se presenta máscara ni se infiere seguridad.

## Limitaciones

- La integración todavía no ha sido medida físicamente dentro del pipeline en el
  Galaxy S24 FE; los ~311 ms corresponden solo al smoke aislado.
- El resize cuadrado directo deforma la relación de aspecto, conforme a la
  política de entrada elegida para este artefacto.
- El mapa 128×128 pierde detalle de bordes y clases pequeñas.
- Las proporciones son descriptivas y no sustituyen profundidad, detección ni una
  decisión multimodelo.
- La competencia CPU entre YOLO, Depth y SegFormer debe medirse físicamente antes
  de ajustar intervalos, threads o aceleradores.
