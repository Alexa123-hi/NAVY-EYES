# Percepción para movilidad (F1–F3)

Estado: **implementado como información técnica**. La puntuación de riesgo
(F4) está en [HAZARD_SCORING.md](HAZARD_SCORING.md) y los avisos hablados (F5)
en [HAZARD_ALERTS.md](HAZARD_ALERTS.md). Los resultados solo se ven en
el texto técnico de Explorar entorno (`DetectionConfig.showDevelopmentOverlay`).
La descripción hablada y el esquema de fusión de 308 dimensiones no cambian.

## Correspondencia espacial

YOLO, Depth Anything V2 y SegFormer leen el **mismo RGB orientado**. Depth
(686×518) y SegFormer (512×512 → 128×128) hacen resize directo sin recorte ni
letterbox, y las cajas YOLO están normalizadas sobre ese frame. Por eso una
coordenada normalizada (x, y) es el mismo punto en las tres salidas.

Cada mapa guarda las dimensiones del RGB de origen (`sourceWidth/Height`). Si no
coinciden con las del frame de detección (por ejemplo, tras un giro), el
resultado es `frameMismatch` y no se usa.

Depth y SegFormer corren cada ~1,8 s y ~2 s. Las cajas son del frame actual,
pero el mapa puede ser de un frame anterior: un objeto que se movió desde
entonces se mide en su posición vieja. La edad máxima (4 s, propuesta sin
validar) acota ese desfase. Si se supera, el resultado es `stale`.

## F1 · Proximidad relativa por objeto

- **Mapa:** `DepthObservation.grid` es un `DepthGrid` de 98×74 (media por bloques
  de 7×7, ~29 KB) calculado en el mismo isolate del resumen, sin inferencias
  nuevas. Si un bloque tiene algún valor no finito, la celda queda en NaN.
- **Estimador:** `ObjectProximityEstimator` toma la mediana de las celdas cuyo
  centro cae en la **mitad inferior** de la caja (`lowerFraction`, 0,5) y la
  normaliza con los percentiles 5/95 del frame. 0 equivale a tan lejos como el
  percentil 5 y 1 a tan cerca como el percentil 95.
- **No son metros:** la profundidad monocular no tiene escala métrica sin
  calibración, y la escala relativa cambia entre frames.
- **Inválido sin valor:** `unavailable`, `otherGeneration`, `stale`,
  `frameMismatch`, `degenerateBox`, `degenerateDepth` (mapa uniforme) e
  `insufficientCells` (menos de 2 celdas válidas o menos del 50 %). Nunca se
  sustituye por 0,5.
- **Objetos pequeños:** con 98×74 celdas, una caja de menos de ~1 % del ancho
  puede quedar sin celdas y resultar `insufficientCells`.

## F2 · Corredor probable de marcha

- **Corredor:** `WalkingCorridorConfig` es un trapecio fijo. Abajo va de x 0,15
  a 0,85 en y = 1; arriba, de 0,38 a 0,62 en y = 0,55. Supone el teléfono en
  vertical, nivelado y apuntando al frente. **No es una trayectoria medida** ni
  sigue la ruta GPS.
- **Geometría por objeto:** `CorridorOverlap` da el área exacta de intersección
  (recorte de polígonos) como fracción de la caja (`boxFraction`) y del
  corredor (`corridorFraction`), y `contactInCorridor` indica si el punto medio
  inferior de la caja cae dentro. Si la caja es degenerada, las tres mediciones
  son null e `invalidReason` lo explica: nunca equivalen a «0 % dentro». Estar en el centro de la imagen no implica
  estar en el corredor: un letrero alto queda fuera.
- **Semántica del frame:** `CorridorSemantics` da tres bandas horizontales,
  de cerca a lejos. Cada una trae la fracción de celdas por clase KEEP más
  grupos: superficie (`floor`, `sidewalk`, `road`), cambio de nivel (`stairs`,
  `stairway`, `escalator`) y estructuras (`wall`, `fence`, `railing`,
  `bannister`, `door`). También trae la fracción no etiquetada. Usa el nuevo
  `labelMap` 128×128 del runner nativo (16 KB, sale del mismo argmax).
- **Superficie no es seguridad:** que la región sea suelo segmentado no
  descarta bordillos, huecos u objetos no reconocidos. La intersección
  geométrica y la evidencia semántica se reportan por separado.

## F3 · Seguimiento temporal

- **Asociación:** `ObjectTracker` asocia de forma greedy por IoU (≥ 0,3) solo
  entre detecciones de la misma clase, empezando por el par de mayor IoU. Los
  IDs nunca se reutilizan.
- **Confirmación y caducidad:** un track se confirma con 3 asociaciones.
  Caduca tras más de 3 frames sin asociar o más de 1,5 s sin verse.
- **Reinicio:** al cambiar de generación de cámara, con un salto de más de 2 s,
  si el tiempo retrocede, o con `reset()` (pausa de la app).
- **Tendencias:** pendiente por mínimos cuadrados de ln(área), sin usar cajas
  recortadas por el borde, y de la proximidad, contando solo muestras válidas y
  una vez por observación Depth. El resultado es `approachingEstimate`,
  `recedingEstimate` o `noReliableTrend`, con su motivo.
- **Movimiento relativo:** la tendencia es entre cámara y objeto. Caminar hacia
  un objeto quieto o girar el teléfono también la cambia.
- **Cadencia:** con Depth cada ~1,8 s, la tendencia de proximidad necesita al
  menos ~2 s de track.

## Integración

`MobilityPerception.update` se llama en `CameraPreviewScreen._onFrame` después
de cada resultado YOLO, con la última observación Depth y SegFormer de
`AnalysisCoordinator`. El trabajo por frame es O(objetos × tracks), con un
máximo de 25 detecciones, más las medianas sobre celdas del mapa reducido.

## Pendiente

Validar en un dispositivo los umbrales, la edad máxima y la geometría del
corredor con capturas reales. F4 (puntuador de riesgo) consumirá
`MobilitySnapshot`.
