# Depth Anything V2 Small — selección y smoke test LiteRT

## Artefacto seleccionado

| Propiedad | Valor |
|---|---|
| Modelo | Depth Anything V2 Small, DINOv2-S + decoder DPT completo |
| Archivo | `depth_anything_v2_small_wi8_afp32.tflite` |
| Formato | FlatBuffer TFLite/LiteRT |
| Cuantización | Pesos INT8 dinámicos para operaciones soportadas; interfaz y activaciones FP32 |
| Tamaño exacto | 27.733.680 bytes |
| SHA-256 | `f74509422e4a9270a354b249a9193abdd4903354be63701262238a7f4b869611` |
| Fuente | `https://huggingface.co/litert-community/depth-anything-v2-small` |
| Descarga | `https://huggingface.co/litert-community/depth-anything-v2-small/resolve/main/tflite/depth_anything_v2_small_wi8_afp32.tflite` |
| Checkpoint base | `depth-anything/Depth-Anything-V2-Small-hf`, revisión `5426e4f0f36572d16453bbda7a8389317b1bef99` |
| Licencia Small | Apache-2.0 |

Se eligió la variante WI8/AFP32 porque conserva exactamente la interfaz
Float32 de la variante FP32, incluye el decoder completo, no requiere archivos
laterales y reduce el artefacto publicado de 99,53 MB a 27,73 MB. No se realizó
conversión, calibración, cuantización ni ajuste local.

## Contrato inspeccionado

El FlatBuffer local declara un subgrafo, un input
`serving_default_args_0` Float32 `[1,3,518,686]` y un output
`serving_default_output_0_output` Float32 `[1,518,686]`. Contiene tensores INT8
internos y la firma `serving_default(args_0 -> output_0)`.

El input es RGB NCHW. Cada imagen debe estirarse mediante interpolación bicúbica
a ancho 686 y alto 518 (`keep_aspect_ratio=false`), reescalarse por `1/255` y
normalizarse por canal con media `[0.485,0.456,0.406]` y desviación
`[0.229,0.224,0.225]`.

El output es un mapa monocular de **profundidad relativa inversa** (similar a
disparidad) de 518×686: dentro de una predicción, valores mayores indican
regiones relativamente más próximas y valores menores regiones relativamente
más lejanas. Sus valores crudos preservan la escala producida por el modelo:
no representan metros ni una distancia calibrada. La normalización min/max puede
servir para visualización, pero elimina información de escala relativa y no debe
confundirse con calibración métrica.

## Smoke test aislado

El módulo Android `:depthSmoke` usa LiteRT 2.1.5, `CompiledModel` y
`Accelerator.CPU`. Carga solamente el artefacto publicado, crea un gris sintético
normalizado con el contrato anterior, ejecuta una inferencia, comprueba tamaño y
finitud y registra mínimo, máximo y latencia. No usa Flutter, cámara ni YOLO.

## Integración futura (no implementada)

Un futuro coordinador podría alimentar YOLO26n y Depth Anything V2 Small desde
un frame preprocesado, mantener el mapa relativo con timestamp y extraer
features normalizadas antes del modelo de fusión. Candidatas a evaluar:

- estadísticos o percentiles relativos en izquierda, centro y derecha;
- percentiles por bandas verticales y región inferior/suelo;
- contraste relativo entre una región de suelo y una estructura delante;
- proporción de píxeles en cuantiles de proximidad relativa;
- disponibilidad, confianza operativa y antigüedad de la observación.

No se fija todavía el vector, la frecuencia, un scheduler ni reglas de
obstáculos. La latencia física decidirá si conviene ejecutar cada frame, cada N
frames, bajo demanda o mediante coordinación multimodelo.

## Limitaciones

- Profundidad monocular relativa, no distancia métrica.
- Shape fijo y deformación a 686×518 exigida por este export.
- La cuantización es sólo de pesos soportados; no es un modelo integer-only.
- Transparencias, reflejos, escenas ambiguas y cambios de dominio pueden fallar.
- El smoke sintético sólo demuestra carga/ejecución/contrato, no calidad visual.
- Rendimiento y compatibilidad quedan pendientes de la prueba física S24 FE.
