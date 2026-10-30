# Selección técnica del clasificador de semáforos

> **Alternativa evaluada, no integrada.** Este documento describe el modelo
> Autoware MobileNetV2, que se evaluó y se convirtió de forma experimental pero
> **no** está en la app. El clasificador que usa NAVI-EYES es la red propia
> descrita en [TRAFFIC_LIGHT_CURRENT_MODEL.md](TRAFFIC_LIGHT_CURRENT_MODEL.md).

## Objetivo y alcance

Esta fase evalúa el modelo preentrenado oficial de Autoware Foundation como
clasificador especializado de un crop de semáforo. No lo integra con YOLO, no
modifica producción, no entrena, no hace fine-tuning y no convierte ONNX a
TensorFlow/LiteRT.

## Fuente, revisión y licencia

- Repositorio oficial:
  [AutowareFoundation/traffic_light_classifier](https://huggingface.co/AutowareFoundation/traffic_light_classifier).
- Documentación:
  [autoware_traffic_light_classifier](https://autowarefoundation.github.io/autoware_universe/main/perception/autoware_traffic_light_classifier/).
- Versión de artefactos: **v4.0**, confirmada por deploy_metadata.yaml.
- Revisión inspeccionada: **527c4905afd8f1bfcc03253529a105f7fa5a6d36**.
- Procedencia anterior declarada:
  awf.ml.dev.web.auto/perception/models/traffic_light_classifier/v4.
- Licencia del artefacto/model card: **Apache-2.0**.

La licencia está declarada directamente en el encabezado YAML y en la tabla de
la tarjeta oficial; no se infiere solamente desde el repositorio de código.
Una descarga futura debe fijar v4.0 o la revisión completa, no seguir main.

## Artefacto vehicular inspeccionado

| Campo | Valor |
|---|---|
| Archivo | traffic_light_classifier_mobilenetv2_batch_1.onnx |
| URL fijada | https://huggingface.co/AutowareFoundation/traffic_light_classifier/resolve/v4.0/traffic_light_classifier_mobilenetv2_batch_1.onnx |
| Tamaño | 8.926.508 bytes |
| SHA-256 | 455B71B3B20D3A96AA0E49F32714BA50421F668A2F9B9907C30B1346AC8A3703 |
| Arquitectura | MobileNetV2, clasificador vehicular |
| Formato | ONNX, IR 6, opset ai.onnx 11 |
| Productor | PyTorch 1.13.1 |
| Batch | fijo, 1 |
| Precisión | FP32; 106 inicializadores FLOAT, sin Q/DQ |
| Parámetros almacenados | 2.220.907 elementos FLOAT |
| Validación | onnx.checker.check_model correcta |

El grafo tiene 171 nodos y termina en GlobalAveragePool → Flatten → Gemm →
Softmax. Por ello, el output real son **probabilidades**, no logits.

### Contrato real

| Dirección | Nombre | Shape | Dtype | Layout | Elementos |
|---|---|---:|---|---|---:|
| Input | input | [1,3,224,224] | FLOAT32 | NCHW | 150.528 |
| Output | output | [1,11] | FLOAT32 | clase | 11 |

El modelo no incorpora preprocessing: el primer tramo útil es una convolución.
Resize, orden de color, NCHW y normalización son externos.

## Preprocessing

La configuración oficial requiere:

- ROI/crop de un semáforo vehicular;
- resize directo a 224 × 224;
- canales **RGB**;
- píxeles en escala 0..255;
- normalized[c] = (pixel[c] - mean[c]) / std[c];
- mean RGB: [123.675, 116.28, 103.53];
- std RGB: [58.395, 57.12, 57.375];
- FLOAT32 NCHW [1,3,224,224].

La documentación de entrenamiento/prueba especifica Resize(scale=224), no un
center crop adicional. La integración futura debe fijar explícitamente la
interpolación del resize, porque el ONNX no registra ese detalle.

Autoware también puede reemplazar por UNKNOWN los ROI con exposición extrema.
Esa política no forma parte del ONNX y deberá evaluarse separadamente, no
introducirse durante una prueba de paridad.

## Labels y postprocesamiento

lamp_labels.txt contiene exactamente:

| Índice | Label oficial |
|---:|---|
| 0 | green |
| 1 | left,red |
| 2 | left,red,straight |
| 3 | red |
| 4 | red,right |
| 5 | red,straight |
| 6 | unknown |
| 7 | yellow |
| 8 | red,up_left |
| 9 | red,right,straight |
| 10 | red,up_right |

Cada posición de output[0] corresponde a la línea del mismo índice. Se aplica
argmax y se conserva el valor ganador como confianza. **No se aplica otro
Softmax**, porque ya está dentro del grafo. Los labels compuestos no deben
reducirse prematuramente a un único color.

### Normalización NAVI-EYES propuesta

La estructura futura conservará rawAutowareLabel, classId, confidence,
circularState (RED, YELLOW, GREEN o UNKNOWN) y activeDirections (conjunto de
LEFT, RIGHT, STRAIGHT, UP_LEFT y UP_RIGHT).

| ID | Label | circularState | activeDirections |
|---:|---|---|---|
| 0 | green | GREEN | {} |
| 1 | left,red | RED | {LEFT} |
| 2 | left,red,straight | RED | {LEFT, STRAIGHT} |
| 3 | red | RED | {} |
| 4 | red,right | RED | {RIGHT} |
| 5 | red,straight | RED | {STRAIGHT} |
| 6 | unknown | UNKNOWN | {} |
| 7 | yellow | YELLOW | {} |
| 8 | red,up_left | RED | {UP_LEFT} |
| 9 | red,right,straight | RED | {RIGHT, STRAIGHT} |
| 10 | red,up_right | RED | {UP_RIGHT} |

Las direcciones se guardan como señales activas separadas; no se les inventa
un color que el label no codifique explícitamente. El label crudo siempre se
conserva.

## Peatonal: documentado, no integrado

El repositorio publica
ped_traffic_light_classifier_mobilenetv2_batch_1.onnx y lamp_labels_ped.txt:

| Índice | Label |
|---:|---|
| 0 | red |
| 1 | green |
| 2 | unknown |

Podría añadirse posteriormente como clasificador distinto para crops de
semáforos peatonales y normalizarse a RED, GREEN o UNKNOWN. No debe aplicarse
el vehicular a semáforos peatonales ni mezclar ambos espacios. El ONNX peatonal
no se descargó en esta fase.

## Datos, métricas y riesgo de dominio

Autoware publica para MobileNetV2 vehicular:

- 83.400 imágenes internas TIER IV de semáforos japoneses;
- 58.600 train, 14.800 evaluación y 10.000 test;
- accuracy de test: **99,81 %** a 224 × 224.

Para MobileNetV2 peatonal:

- 21.199 imágenes internas japonesas;
- 17.860 train, 2.114 evaluación y 1.225 test;
- accuracy de test: **99,10 %**.

Estas métricas corresponden exclusivamente a esa población interna japonesa.
No son accuracy de NAVI-EYES ni estiman el rendimiento en Colombia.

### DOMAIN SHIFT RISK

Colombia puede diferir en geometría y disposición de cabezales, flechas,
luminancia, carcasas, fondo urbano, cámara, exposición, distancia y resolución
del crop. YOLO también puede producir crops parciales o con contexto distinto
al ROI de Autoware. Antes de uso asistivo se requiere evaluación local
colombiana, sin fine-tuning, con día/noche, lluvia, contraluz, oclusión,
señales pequeñas y apagadas.

Limitaciones adicionales:

- taxonomía cerrada de 11 clases vehiculares;
- estados fuera de la lista pueden caer en cualquier clase conocida;
- confianza Softmax no implica calibración;
- no selecciona cuál semáforo es relevante para el peatón;
- clasificar una luz no autoriza cruzar ni determina transitabilidad.

## ONNX frente a LiteRT

No hay un TFLite/LiteRT oficial equivalente en v4.0. El inventario oficial
completo contiene ONNX batch 1/4/6, labels y metadatos, pero ningún .tflite.

| Opción | Fidelidad | Android y tamaño | Mantenimiento/riesgo |
|---|---|---|---|
| A. ONNX → TensorFlow → TFLite reproducible | Debe demostrarse paridad; la cadena puede cambiar padding, Softmax o numerics | Reutiliza LiteRT 2.1.5 y evita otro runtime | Exige versiones fijadas, SHA, contrato inspeccionado y comparación muestra a muestra. No se convirtió aquí |
| B. ONNX Runtime Mobile | Ejecuta directamente el oficial y minimiza riesgo de conversión | Añade segundo runtime, tamaño, ABI y otra capa nativa | Menor desviación del artefacto, mayor complejidad operacional |
| C. TFLite oficial | Sería preferible por procedencia | Integración natural con LiteRT | No existe en la publicación v4.0; no debe sustituirse por terceros |

### Recomendación para la fase siguiente

1. Fijar ONNX v4.0 y preparar crops deterministas.
2. Obtener outputs de referencia con ONNX Runtime de escritorio.
3. Ensayar conversión reproducible a TFLite **sin cuantización**.
4. Comparar las 11 probabilidades, argmax y error numérico muestra a muestra.
5. Solo si hay paridad, crear smoke Android LiteRT 2.1.5 aislado.
6. Si la conversión no es fiel/compatible, evaluar ONNX Runtime Mobile en un
   APK aislado antes de aceptar un segundo runtime.

Se favorece LiteRT por coherencia con NAVI-EYES, pero no se presume que la
conversión vaya a ser válida. No debe integrarse con YOLO antes de paridad,
smoke físico y evaluación local.

## Integración futura conceptual

~~~text
YOLO traffic light
  → boundingBox válida
  → crop RGB orientado
  → resize 224x224 + normalización oficial + NCHW
  → MobileNetV2 vehicular
  → 11 probabilidades
  → argmax + confianza + label crudo
  → estado circular + direcciones activas
  → features futuras del modelo de fusión
~~~

Esta arquitectura no se implementa en esta fase.

## Evidencia local

tool/traffic_light_model_inspection/ contiene, fuera de assets:

- ONNX vehicular batch 1;
- lamp_labels.txt y lamp_labels_ped.txt;
- deploy_metadata.yaml;
- copia del model card oficial;
- metadatos de la revisión.

tool/inspect_onnx_contract.py inspecciona en modo lectura y usa onnx.checker.
Nada de esta carpeta se registra como asset Flutter ni forma parte del APK.
