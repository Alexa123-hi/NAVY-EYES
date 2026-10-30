# Conversión controlada Autoware ONNX → TFLite FP32

> **Alternativa evaluada, no integrada.** Este documento describe el modelo
> Autoware MobileNetV2, que se evaluó y se convirtió de forma experimental pero
> **no** está en la app. El clasificador que usa NAVI-EYES es la red propia
> descrita en [TRAFFIC_LIGHT_CURRENT_MODEL.md](TRAFFIC_LIGHT_CURRENT_MODEL.md).

## Conclusión

**A. La conversión es viable y suficientemente fiel para continuar a un smoke aislado LiteRT 2.1.5.**

Esta conclusión demuestra fidelidad matemática sobre ocho entradas sintéticas.
No valida precisión con semáforos colombianos, Android ni producción.

## Fuente y contratos

- Modelo: traffic_light_classifier_mobilenetv2_batch_1.onnx.
- Versión: v4.0; commit 527c4905afd8f1bfcc03253529a105f7fa5a6d36.
- Tamaño ONNX: 8.926.508 bytes.
- SHA-256 verificado antes y después:
  455B71B3B20D3A96AA0E49F32714BA50421F668A2F9B9907C30B1346AC8A3703.
- ONNX input: input, FLOAT32 [1,3,224,224], NCHW.
- ONNX output: output, FLOAT32 [1,11].
- Final ONNX: Gemm → Softmax; las salidas son probabilidades.

El orden permanece: 0 green; 1 left,red; 2 left,red,straight; 3 red;
4 red,right; 5 red,straight; 6 unknown; 7 yellow; 8 red,up_left;
9 red,right,straight; 10 red,up_right.

## Entorno reproducible

| Componente | Versión |
|---|---:|
| Python | 3.10.11 |
| TensorFlow / tf-keras | 2.19.0 / 2.19.0 |
| ONNX / ONNX Runtime | 1.17.0 / 1.20.1 |
| onnx2tf | 1.28.8 |
| onnx-graphsurgeon / onnxsim | 0.5.8 / 0.4.36 |
| sng4onnx / psutil | 1.0.4 / 7.1.0 |
| ai-edge-litert | 2.1.5 |
| NumPy | 2.1.3 |
| Plataforma | Windows 10 10.0.26200, CPU |

onnx2tf 2.0.7 no llegó a instalarse porque requiere Python 3.12. Se usó
1.28.8, compatible con Python 3.10.11 y TensorFlow/Keras 2.19.

## Cadena y comandos

Cadena final:

ONNX oficial → onnx2tf → SavedModel temporal → TFLite FP32.

~~~powershell
python -m venv $env:TEMP\navi_eyes_traffic_light_conversion_venv
& $env:TEMP\navi_eyes_traffic_light_conversion_venv\Scripts\python.exe -m pip install -r tool\traffic_light_conversion\requirements.txt
& $env:TEMP\navi_eyes_traffic_light_conversion_venv\Scripts\python.exe tool\traffic_light_conversion\generate_onnx_reference.py --model tool\traffic_light_model_inspection\traffic_light_classifier_mobilenetv2_batch_1.onnx --output-dir tool\traffic_light_conversion\evidence
& $env:TEMP\navi_eyes_traffic_light_conversion_venv\Scripts\python.exe tool\traffic_light_conversion\convert_model.py --model tool\traffic_light_model_inspection\traffic_light_classifier_mobilenetv2_batch_1.onnx --output-dir tool\traffic_light_conversion\evidence
& $env:TEMP\navi_eyes_traffic_light_conversion_venv\Scripts\python.exe tool\traffic_light_conversion\compare_onnx_tflite.py --onnx tool\traffic_light_model_inspection\traffic_light_classifier_mobilenetv2_batch_1.onnx --tflite tool\traffic_light_conversion\evidence\traffic_light_classifier_mobilenetv2_batch_1_fp32.tflite --inputs tool\traffic_light_conversion\evidence\parity_inputs.npz --output-dir tool\traffic_light_conversion\evidence
~~~

Comando interno:

~~~text
onnx2tf -i conversion_input.onnx -o onnx2tf_saved_model -nuo -v info
~~~

- -nuo deshabilita la simplificación opcional; no modifica pesos.
- El conversor recibe una copia desechable, nunca el ONNX fuente.
- Un hash guard valida la fuente antes y después.
- onnx2tf 1.28.8 siempre pide un tensor para su comparación interna. El
  wrapper crea localmente un FLOAT32 determinista de ceros [20,128,128,3].
  No interviene en cuantización, calibración ni pesos.
- onnx2tf genera también FP16, pero el wrapper lo elimina junto con SavedModel,
  la copia ONNX y auxiliares. Solo conserva el FP32.

### Incidencias controladas

Un primer intento con -coion activó la generación de nombres y onnx2tf
reescribió el archivo entregado. El hash guard detectó el cambio antes del
siguiente intento. Se restauró el mismo artefacto oficial v4.0 y su SHA volvió
a coincidir. El script final siempre trabaja sobre una copia.

La descarga automática del tensor interno devolvió contenido inválido. Se
eliminó esa dependencia mutable generando el tensor determinista local. Estas
incidencias no alteraron el ONNX conservado ni el TFLite final.

## Preprocessing y layout

- RGB, resize directo 224 × 224 y FLOAT32 en escala 0..255.
- Mean RGB [123.675, 116.28, 103.53].
- Std RGB [58.395, 57.12, 57.375].
- normalized = (pixel - mean) / std.
- ONNX recibe NCHW [1,3,224,224].
- El TFLite real recibe NHWC [1,224,224,3].

La paridad transpone únicamente NCHW → NHWC; no cambia valores.

## TFLite real

| Campo | Resultado |
|---|---|
| Archivo | traffic_light_classifier_mobilenetv2_batch_1_fp32.tflite |
| Tamaño | 8.907.704 bytes |
| SHA-256 | 6C6E1A50ECCF9C6529214ED5749529376B41134DADB4F0685F51BBC5731ACA62 |
| Input | input, FLOAT32 [1,224,224,3], NHWC |
| Output | Identity, FLOAT32 [1,11] |
| Cuantización | ninguna |
| Softmax final | presente |

Los operadores incluyen PAD, CONV_2D, DEPTHWISE_CONV_2D, ADD, MEAN,
FULLY_CONNECTED y SOFTMAX. No se aplica un segundo Softmax.

## Metodología

Se compararon ocho muestras sin descargar imágenes arbitrarias:
zero_preprocessed, constant_preprocessed, rgb_gradient,
pseudo_random_seed_20260929, black_rgb, white_rgb, channel_ramps y
checkerboard.

parity_inputs.npz conserva los tensores. onnx_reference.json conserva los once
valores ONNX, suma, argmax, confianza y margen. Los mismos valores se ejecutan
con ONNX Runtime CPU y el Interpreter de ai-edge-litert 2.1.5.

## Resultados por muestra

| Muestra | Max abs. | Mean abs. | RMSE | Argmax O/T | Margen ONNX | Margen TFLite |
|---|---:|---:|---:|---|---:|---:|
| zero_preprocessed | 1.1921e-7 | 1.0839e-8 | 3.5943e-8 | 6 / 6 | 0.99999297 | 0.99999285 |
| constant_preprocessed | 1.1921e-7 | 1.0877e-8 | 3.5943e-8 | 6 / 6 | 0.99996358 | 0.99996370 |
| rgb_gradient | 1.4305e-6 | 2.5590e-7 | 5.7953e-7 | 0 / 0 | 0.42813307 | 0.42813036 |
| pseudo_random_seed_20260929 | 9.8720e-8 | 1.4806e-8 | 3.1207e-8 | 3 / 3 | 0.95037907 | 0.95037919 |
| black_rgb | 2.5630e-6 | 4.5720e-7 | 1.0450e-6 | 6 / 6 | 0.79218620 | 0.79218125 |
| white_rgb | 1.1325e-6 | 2.0657e-7 | 4.7051e-7 | 0 / 0 | 0.43688357 | 0.43688577 |
| channel_ramps | 5.3644e-7 | 8.8976e-8 | 1.8775e-7 | 6 / 6 | 0.40321550 | 0.40321621 |
| checkerboard | 1.6298e-9 | 3.7709e-10 | 6.1962e-10 | 3 / 3 | 0.99672145 | 0.99672145 |

La peor muestra fue black_rgb. El margen menor fue channel_ramps, 0,4032;
ninguna muestra sintética quedó cerca de cambiar de clase.

## Resultados globales y aceptación

| Métrica | Resultado |
|---|---:|
| Muestras / valores | 8 / 88 |
| MaxAbsoluteError | 2.562999725341797e-6 |
| MeanAbsoluteError | 1.3069311242826356e-7 |
| RMSE | 4.593536682651014e-7 |
| Cosine similarity | 0.9999999999985933 |
| Coincidencia argmax | 8/8 |
| Outputs finitos y probabilidades válidas | sí |
| Sumas cercanas a 1, tolerancia 1e-5 | sí |

Límites: maxAbsoluteError ≤ 1e-4, meanAbsoluteError ≤ 1e-5, argmax idéntico,
finitud, shape, rango y suma válidos. Todos se cumplieron sin relajarlos.

## Limitaciones

- Solo se midió fidelidad con entradas sintéticas, no accuracy.
- No se evaluaron imágenes colombianas ni casos reales cerca de empate.
- LiteRT de escritorio no sustituye CompiledModel en Android.
- No se midieron latencia, memoria ni estabilidad en Samsung.
- El TFLite provisional permanece fuera de assets de producción.

## Evidencia

tool/traffic_light_conversion/evidence contiene parity_inputs.npz,
onnx_reference.json, parity_results.json/csv, tflite_contract.json,
conversion_environment.json y el TFLite FP32.

La siguiente fase permitida es solo un smoke Android aislado LiteRT 2.1.5.
