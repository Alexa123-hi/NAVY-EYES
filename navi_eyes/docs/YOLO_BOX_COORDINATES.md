# Coordenadas de cajas YOLO26n w8a32

El output `[1,84,8400]` del artefacto LiteRT w8a32 contiene `cx`, `cy`, `w` y
`h` normalizados respecto del tensor. El flujo definitivo es:

```text
rawYOLO 0..1
  → multiplicar x/w por 640 y y/h por 640
decoded640 xyxy en píxeles
  → restar padding y dividir por escala de letterbox
frame orientado en píxeles
  → dividir por ancho/alto del frame orientado
DetectedObject.boundingBox en 0..1
  → DetectionOverlayTransform
screenBox
```

Para un `CameraImage` de `720×480`, sensor a 90° y portrait, el
preprocesamiento rota al sistema `480×720` antes de construir el letterbox. Por
eso la inversa ya produce coordenadas del frame orientado; `afterLetterbox` y
`afterOrientation` coinciden y no se aplica una segunda rotación.

Ejemplo sintético `rawYOLO=(0.5,0.5,0.25,0.5)`:

```text
decoded640=(240,160,400,480)
afterLetterbox≈(150.75,180,330.75,540) sobre 480×720
normalized≈(0.3141,0.25,0.6891,0.75)
```

La implementación anterior omitía el primer escalado. Restaba el padding de
106 píxeles a coordenadas cercanas a `0.x`, generaba valores negativos y el
clamp de normalización los convertía en `Rect.fromLTRB(0,0,0,0)`.

Las invariantes finales exigen valores finitos dentro de `[0,1]`, con
`right > left` y `bottom > top`. Una caja degenerada se rechaza; nunca se
reemplaza por coordenadas inventadas.
