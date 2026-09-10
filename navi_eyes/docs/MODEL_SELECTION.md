# Selección del modelo de detección — Fase 3

## Decisión

NAVI-EYES utiliza **EfficientDet-Lite0, variante INT8, versión 1**, descargado
del repositorio oficial de modelos de MediaPipe/Google. No se realizó
entrenamiento ni fine-tuning.

| Propiedad | Valor |
|---|---|
| Tarea | Detección de objetos |
| Preentrenamiento | COCO 2017 |
| Clases | 80 categorías COCO |
| Entrada | RGB `uint8`, 320 × 320 |
| Salidas | boxes, classes, scores, number of detections (máximo 25) |
| Archivo | `efficientdet_lite0.tflite` |
| Tamaño local | 4,602,795 bytes (≈4.39 MiB) |
| SHA-256 | `0720bf247bd76e6594ea28fa9c6f7c5242be774818997dbbeffc4da460c723bb` |
| Formato | TensorFlow Lite/LiteRT cuantizado INT8 con metadata |
| Licencia | Apache License 2.0 |
| Runtime | `tflite_flutter` 0.12.1 (TensorFlow Lite C API), 4 hilos CPU |
| Fuente | `https://storage.googleapis.com/mediapipe-models/object_detector/efficientdet_lite0/int8/1/efficientdet_lite0.tflite` |

## Motivo

EfficientDet-Lite fue diseñado específicamente para móvil/IoT. Lite0 conserva
un equilibrio razonable entre tamaño, consumo y precisión: Google publica
aproximadamente 4.4 MB, 37 ms en un Pixel 4 con cuatro hilos y 25.69 % mAP en
COCO 2017. Frente a SSD MobileNetV2 320, cuesta algo más de tiempo pero mejora
la precisión publicada; frente a Lite1–4 reduce tamaño y latencia. YOLO11n se
descartó como primera opción por su licencia AGPL-3.0/Enterprise y por requerir
un postprocesamiento/exportación adicional.

El formato TFLite permite inferencia completamente local en Android y la
arquitectura EfficientDet-Lite admite un flujo posterior de entrenamiento con
datos propios. Ese trabajo queda explícitamente fuera de esta fase.

## Coordenadas y rendimiento

Cada frame YUV420 se rota según `sensorOrientation`, se convierte a RGB y se
redimensiona a 320 × 320 sin usar dimensiones de pantalla. Las cajas normalizadas
del modelo se proyectan sobre las dimensiones del frame orientado original; solo
después se calcula el centro y LEFT/CENTER/RIGHT. El servicio centraliza el
umbral (0.50), los límites (1/3 y 2/3) y el intervalo mínimo (300 ms).

CameraService y ObjectDetectionService impiden inferencias concurrentes. No hay
cola: un frame recibido mientras otro se procesa, o antes del intervalo mínimo,
se descarta.

## Fuentes oficiales consultadas

- TensorFlow Blog, *Easier object detection on mobile with TensorFlow Lite*.
- Google AI Edge, documentación de MediaPipe Object Detector.
- TensorFlow-managed `tensorflow/flutter-tflite`.
- Catálogo oficial TensorFlow/Kaggle del modelo EfficientDet.
- Ultralytics, documentación oficial de modelos y licencia YOLO11.
