# Coordenadas del overlay YOLO

El overlay es una ayuda visual de desarrollo y demostración. Está excluido del
árbol semántico para no añadir ruido a TalkBack y no sustituye futuras señales
accesibles.

## Transformación

```text
YOLO 640×640 con letterbox
        ↓ inversa de letterbox
frame orientado de cámara
        ↓ normalización 0..1
boundingBox de DetectedObject
        ↓ BoxFit.cover compartido con CameraPreview
previewRect real dentro/fuera del viewport
        ↓ recorte al viewport
bounding box visual
```

La rotación se aplica una sola vez durante el preprocesamiento. Para el caso
físico de un buffer `720×480`, sensor a 90° y teléfono en portrait, el frame
orientado usado tanto por detección como por overlay es `480×720`.

`DetectionOverlayTransform.cover` calcula la escala como el máximo entre las
escalas horizontal y vertical. Por ello `previewRect` puede extenderse fuera del
widget: esas zonas representan exactamente el recorte de `BoxFit.cover`. Tanto
el `CameraPreview` como el painter utilizan ese mismo rectángulo.

Cada detección se transforma por separado. La caja se intersecta con el
viewport. La etiqueta se coloca encima de su propia caja si cabe; si la caja
toca el borde superior, se coloca dentro de ella. Finalmente se limita a los
bordes visibles.
