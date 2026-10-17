# Reconocimiento general de colores — fase 1

## Objetivo y alcance

`ColorAnalyzer` estima de forma determinista el color visual dominante de una
región de una imagen RGB ya orientada. La fase 1 validó el módulo aislado; la
integración controlada posterior lo ejecuta sobre detecciones finales de YOLO y
lo muestra únicamente en la interfaz de desarrollo. No activa voz ni vibración.

No se usa otra red neuronal porque esta primera aproximación necesita una
clasificación cromática ligera, explicable y reproducible. No se descargó,
entrenó, ajustó, convirtió ni cuantizó ningún modelo.

## Flujo y contrato

El flujo implementado es:

`frame RGB orientado → bounding box YOLO normalizada → ColorAnalyzer → ColorObservation`

La API recibe bytes RGB intercalados (`R,G,B`), ancho, alto y una
`NormalizedColorRegion` expresada respecto del mismo frame orientado. Devuelve:

- categoría `DetectedColor` y etiqueta española;
- `confidence` heurística;
- proporción de píxeles analizados respecto de la caja original;
- cantidad de píxeles válidos;
- HSV representativo de la categoría dominante.

## Integración con cámara y YOLO

La conversión YUV420 genera una sola vez un buffer RGB con las dimensiones y la
orientación del frame que usa `DetectedObject.boundingBox`. El mismo buffer se
muestrea para construir el tensor NCHW letterbox de YOLO y se conserva hasta el
postprocesamiento del frame. No se realiza una segunda conversión YUV→RGB.

El decoder aplica primero confidence, política de clases y NMS. Solo entonces
las cajas finales se transforman del tensor 640×640 al frame orientado y se
normalizan a `[0,1]`. `ColorAnalyzer` recibe directamente esas coordenadas y el
RGB orientado; nunca recibe coordenadas del overlay o de pantalla.

El análisis es síncrono dentro de la única inferencia activa. Conserva el
backpressure existente y no crea colas. Si la cámara cambia de generación antes
de terminar el frame completo, el resultado con color se descarta mediante la
misma protección de lifecycle usada por YOLO.

`DetectedObject.colorObservation` es opcional. `UNKNOWN` se conserva como tal y
no elimina el objeto, no cambia la confidence YOLO y no modifica su caja. Una
caja degenerada queda sin observación de color.

La clase `traffic light` se excluye antes de llamar al analizador: HSV general
no representa ni determina el estado de un semáforo.

## Región interior

Una caja de YOLO suele contener fondo. Por defecto se descarta el 18 % de cada
borde y se analiza el rectángulo central restante. El valor es configurable con
`ColorAnalyzerConfig.innerMarginFraction` (rango válido: 0 a menos de 0.5).
`analyzedPixelRatio` es `píxeles válidos de la región interior / píxeles de la
caja recortada al frame`.

Este recorte reduce, pero no elimina, cielo, pared, piso, sombras u otros
objetos. La arquitectura permite sustituir o complementar la selección por una
máscara de segmentación en una fase posterior.

## Reglas HSV

Cada píxel se convierte de RGB a HSV. No se promedia RGB: se clasifica cada
píxel, se construye un histograma y se elige su categoría dominante.

Reglas predeterminadas:

| Categoría | Regla principal |
|---|---|
| negro | `value <= 0.16` |
| blanco | `saturation <= 0.16` y `value >= 0.88` |
| gris | `saturation <= 0.16`, después de excluir negro y blanco |
| marrón | hue `[15°,45°)`, `value < 0.60`, `saturation >= 0.25` |
| rojo | hue `[345°,360°)` o `[0°,15°)` |
| naranja | hue `[15°,45°)` |
| amarillo | hue `[45°,70°)` |
| verde | hue `[70°,170°)` |
| azul | hue `[170°,260°)` |
| morado | hue `[260°,300°)` |
| rosado | hue `[300°,345°)` |

Blanco, gris y negro se resuelven antes que el hue porque este deja de ser
informativo con baja saturación. Lab no se incorporó en esta fase: las reglas
explícitas de saturación y valor cubren el contrato actual con menos complejidad.
Podrá evaluarse con capturas reales si HSV no separa bien los acromáticos.

## Confidence y UNKNOWN

`confidence` no es una probabilidad neuronal ni una medida calibrada. Es:

`(0.75 × proporción dominante + 0.25 × margen frente al segundo color) × evidencia`

La evidencia alcanza 1 al llegar al mínimo configurable de 25 píxeles válidos.

### Evidencia física y calibración conservadora

La primera ejecución en el Samsung Galaxy S24 FE demostró que el analizador sí
funcionaba, pero la regla inicial exigía siempre `dominantRatio >= 0.55` y
`margin >= 0.15`. Por eso observaciones reales con ratios 0.495 (persona), 0.523
(maleta) y 0.519 (mochila) terminaban en `UNKNOWN` sin que el log indicara si
existía un segundo color cercano. También se observó correctamente una mochila
negra con ratio 0.723 y confidence 0.690.

La regla original se conserva y se añade una segunda vía estricta para una
mayoría real claramente separada. El ganador se acepta si cumple una de estas
dos condiciones:

1. regla original: `dominantRatio >= 0.55` y `margin >= 0.15`; o
2. mayoría clara: `dominantRatio >= 0.50`, `margin >= 0.25` y
   `confidence >= 0.45`.

Esta calibración permite, por ejemplo, aceptar 52 % frente a 15 %, pero conserva
`UNKNOWN` para 49 % frente a 45 %, 45 % frente a 20 % y 50/50. No se redujo el
umbral original de forma global: la alternativa requiere simultáneamente
mayoría absoluta, separación fuerte y consistencia heurística.

El resultado permanece `UNKNOWN` cuando:

- hay menos de 25 píxeles válidos;
- ninguna de las dos reglas de aceptación se cumple;
- la ventaja frente al segundo color es insuficiente; o
- la región es inválida.

Cada observación registra un motivo explícito: `INSUFFICIENT_PIXELS`,
`LOW_DOMINANCE`, `LOW_MARGIN`, `COMBINED_EVIDENCE_BELOW_THRESHOLD` o
`INVALID_REGION`. El log incluye ganador, segundo color, ratios, margen,
píxeles válidos y muestreados, porcentaje ignorado y las tres categorías más
frecuentes.

Una región ambigua conserva una `confidence` de consistencia baja para
diagnóstico, aunque su categoría sea `UNKNOWN`. La evidencia insuficiente
devuelve confianza cero.

## Limitaciones

El resultado significa **“color visual estimado bajo las condiciones actuales
de captura”**, no necesariamente el color material real. Puede variar por:

- sombras, exposición y contraluz;
- balance de blancos e iluminación artificial;
- reflejos, transparencias y superficies brillantes;
- compresión, ruido y respuesta de la cámara;
- fondo incluido en la caja;
- objetos multicolor o regiones demasiado pequeñas.

Una persona es un caso especialmente ambiguo: su caja puede contener piel,
cabello, camisa, pantalón, zapatos y fondo. Un único color dominante no describe
necesariamente a la persona. Esta calibración no separa prendas ni fuerza una
etiqueta para personas u otros objetos claramente multicolor; esos casos deben
seguir produciendo `UNKNOWN` cuando no exista una mayoría suficiente.

La nueva regla está respaldada por ratios observados físicamente y pruebas
sintéticas reproducibles, pero necesita una segunda validación física antes de
considerarse calibrada. Una futura máscara de segmentación del objeto podría
reducir la contaminación del fondo.

## Diferencia frente al estado de un semáforo

Este analizador general **no determina el estado de un semáforo**, no decide
transitabilidad y nunca debe producir instrucciones como “puede pasar”,
“espere” o “seguro para cruzar”. YOLO puede conservar `traffic light` como
detección, pero su estado corresponderá a un modelo especializado independiente
que desarrollará otro integrante. Autoware no forma parte de la arquitectura
final; sus artefactos existentes se conservan solo como evidencia técnica.

## Siguiente fase recomendada

Probar la integración visual con un conjunto pequeño y trazable de objetos
reales del S24 FE: objetos uniformes y multicolor bajo luz diurna, sombra,
contraluz e iluminación artificial. Registrar caja, histograma y resultado,
ajustar umbrales solo con evidencia y evaluar después una máscara de objeto.
