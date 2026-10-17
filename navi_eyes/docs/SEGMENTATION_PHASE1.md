# Segmentación Fase 1: selección y smoke test LiteRT

## Comparación

| Propiedad | DeepLabV3+ MobileNetV2 MLCommons | SegFormer-B0 Qualcomm/NVIDIA |
|---|---|---|
| Arquitectura | CNN móvil con convoluciones separables y decoder DeepLab | Transformer jerárquico MiT-B0 y decoder MLP |
| Dataset | ADE20K reducido para benchmark móvil | ADE20K completo |
| Clases reales | 32 salidas | 150 salidas |
| Clases NAVI-EYES | wall, floor, road, sidewalk y door; no conserva stairs/railing | wall, floor, road, sidewalk, door, fence, railing, stairs y otras |
| Artefacto | TFLite MLCommons v0.7 | TFLite Qualcomm AI Hub desde checkpoint NVIDIA |
| Tamaño inspeccionado | 9.076.480 bytes | 15.113.532 bytes |
| Dtype | Input Float32; output INT32 ArgMax | Input y output Float32 |
| Input | `[1,512,512,3]` NHWC | `[1,512,512,3]` NHWC |
| Output | `[1,512,512]` IDs | `[1,128,128,150]` logits |
| Cuantización | Ninguna en variante inspeccionada | Ninguna; FP32 |
| LiteRT esperado | Muy alto; referencia MLPerf TFLite móvil | Alto; TFLite publicado y validado por Qualcomm en Android, CPU LiteRT pendiente del smoke físico |
| Licencia | Apache-2.0 | Pesos originales bajo licencia indicada por NVIDIA/Transformers; artefacto desplegable bajo Qualcomm AI Hub Proprietary License |
| Procedencia | MLCommons `mobile_models` | Qualcomm AI Hub, checkpoint `nvidia/segformer-b0-finetuned-ade-512-512` |
| Conversión local | No | No |
| Adecuación Android | Excelente, menor coste | Buena por tamaño y publicación Android; mayor coste y postproceso |
| Coste esperado | Menor | Mayor que DeepLab, pero con taxonomía completa |

Se seleccionó SegFormer-B0 porque la salida reducida de DeepLab elimina clases
centrales para NAVI-EYES. La diferencia de 6 MB no justifica perder escaleras,
barandas y cercas. El artefacto final no fue convertido ni cuantizado por el
proyecto.

## Artefacto seleccionado

- Archivo local: `assets/models/segformer_b0_ade20k_float.tflite`
- Fuente: `https://huggingface.co/qualcomm/Segformer-Base`
- Revisión verificada: `dfccf620614b59c8aa1894b5e8ad0cf93f863a2f`
- URL: `https://huggingface.co/qualcomm/Segformer-Base/resolve/dfccf620614b59c8aa1894b5e8ad0cf93f863a2f/Segformer-Base.tflite`
- Tamaño: 15.113.532 bytes
- SHA-256: `b4b970adf77e79f3ee8a082237fd97472e47712fe679992fe7678f15fda797cd`
- Precisión: FP32, sin cuantización
- Dataset: ADE20K, 150 clases

La licencia del artefacto desplegable no es Apache-2.0: Qualcomm remite a su
`Qualcomm AI Hub Proprietary License`. Esto requiere revisión jurídica antes de
distribuir el modelo en un producto. El código de AI Hub Models usa BSD-3-Clause,
pero esa licencia de código no reemplaza la del binario desplegable.

## Contrato inspeccionado

El FlatBuffer tiene un subgrafo y no contiene `SignatureDef`; se ejecuta por el
índice 0.

Entrada:

- Tensor `image`
- Float32 `[1,512,512,3]`, NHWC
- 786.432 elementos / 3.145.728 bytes
- RGB redimensionado a 512×512 y reescalado a `[0,1]`
- El wrapper exportado incluye internamente la normalización torchvision/ImageNet

Salida:

- Tensor `class_logits`
- Float32 `[1,128,128,150]`, NHWC
- 2.457.600 elementos / 9.830.400 bytes
- Logits crudos, no probabilidades, no IDs y sin ArgMax

Para integración futura se deben interpolar los logits al tamaño deseado y
aplicar `argmax` sobre el eje de 150 clases. Softmax no es necesario para obtener
el ID ganador, aunque podría usarse si se justifican scores comparables. No se
ha implementado postprocesamiento en producción.

## Taxonomía NAVI-EYES

La selección inicial y sus IDs exactos están en
`docs/segmentation_ade20k_navi_classes.csv`. Son decisiones de conservación de
salida, no fine-tuning. `KEEP` indica utilidad semántica, nunca camino seguro.

## Smoke test

`:segmentationSmoke` empaqueta exclusivamente SegFormer, usa
`com.google.ai.edge.litert:litert:2.1.5`, `CompiledModel` y `Accelerator.CPU`.
Crea un gradiente RGB NHWC `[0,1]`, ejecuta una inferencia por subgrafo 0,
valida 2.457.600 logits finitos con variación y mide solamente `run()`.

## Posibles features futuras, no implementadas

- proporción de wall en la región frontal;
- proporción de sidewalk, road y floor en la banda inferior central;
- presencia/proporción de stairs, stairway o escalator;
- presencia/proporción de railing, bannister o fence;
- histogramas normalizados por regiones izquierda, centro y derecha;
- entropía o margen de logits para disponibilidad/calidad;
- disponibilidad del componente y antigüedad de la observación.

No se fija el vector de fusión y ninguna proporción constituye por sí sola una
afirmación de transitabilidad o seguridad.

## Limitaciones

- Compatibilidad y latencia CPU con LiteRT 2.1.5 requieren prueba física.
- Salida a un cuarto de resolución; el postprocesamiento futuro tiene coste.
- Entrada cuadrada puede deformar frames si no se define una política adecuada.
- ADE20K describe semántica visual, no seguridad, geometría ni profundidad.
- Clases pequeñas y fronteras pueden perderse a 128×128.
- La licencia propietaria del artefacto debe revisarse antes de distribución.
