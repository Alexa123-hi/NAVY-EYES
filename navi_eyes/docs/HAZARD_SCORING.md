# Puntuación de riesgo por objeto (F4)

Estado: **heurística inicial y sin calibrar**. `HazardScorer`
([hazard_scorer.dart](../lib/services/hazard/hazard_scorer.dart)) evalúa cada
objeto de un `MobilitySnapshot` (F1–F3). El nivel `danger` dispara los avisos
hablados de [HAZARD_ALERTS.md](HAZARD_ALERTS.md). El detalle de cada evaluación
se ve en el modo técnico de Explorar entorno.

La puntuación **no es una probabilidad de colisión**. La proximidad es relativa
a cada fotograma y el corredor es una región fija de la imagen. Los pesos se
eligieron por criterio y deben validarse con sesiones reales.

## Entrada y salida

Para cada `MobilityObject` el scorer devuelve una `HazardAssessment` con:

- `trackId`, `label`, `classGroup` y `classWeight`.
- `status`: `evaluated`, `unconfirmed` (el track aún no está confirmado) o
  `invalidObject` (caja degenerada).
- Solo cuando `status` es `evaluated`: `level`, `score`, `scoreLow` y
  `scoreHigh`.
- `factors`: el valor de cada factor, o null si faltó, con su peso.
- `uncertainties`, `proximityStatus` y `corridorIssue`: qué faltó y por qué.

## Fórmula

Todos los valores van de 0 a 1.

```
exposición = Σ wᵢ·fᵢ / Σ wᵢ        (solo factores disponibles)
score      = peso_clase × exposición
scoreLow   = peso_clase × Σ_disp wᵢ·fᵢ / W               (faltantes = 0)
scoreHigh  = peso_clase × (Σ_disp wᵢ·fᵢ + Σ_falt wᵢ) / W  (faltantes = 1)
```

| Factor | Peso | Valor |
|---|---|---|
| Proximidad | 0,5 | `ObjectProximity.proximity`, solo si el estado es `valid` |
| Corredor | 0,4 | 0,5·`boxFraction` + 0,5·(1 si la base está dentro, si no 0), solo si la medición es válida |
| Tendencia | 0,1 | 1 acercamiento, 0 alejamiento, 0,5 «cambio medido bajo el umbral». Sin muestras suficientes o con área y proximidad contradictorias, falta |

Un dato que falta **no vale 0**: se excluye de la estimación y abre la
distancia entre `scoreLow` y `scoreHigh`. Así una profundidad ausente no hace
que un objeto parezca seguro. Si no hay ningún factor espacial, `score` es null
y solo queda la cota de peor caso.

## Niveles

| Nivel | Regla |
|---|---|
| `danger` | `score` ≥ 0,6 **y** proximidad válida **y** corredor válido |
| `caution` | `score` ≥ 0,35, **o** `scoreHigh` ≥ 0,6 (los datos no permiten descartar el peligro) |
| `informational` | en cualquier otro caso |

Cuando la puntuación alcanzaría `danger` pero falta proximidad o corredor, el
nivel queda en `caution` con `insufficientEvidenceForDanger`. Un dato ausente
nunca confirma un peligro ni declara seguro un objeto.

## Pesos de clase

`DetectionClassCategory` no es un nivel de riesgo. Por ejemplo, `knife` es
`potentialHazard`, pero al caminar es un objeto pequeño de mano. Por eso hay una
tabla propia que cubre todas las clases KEEP y PENDING; una prueba lo verifica.

| Grupo | Peso | Clases | Justificación |
|---|---|---|---|
| motorVehicle | 0,9 | car, motorcycle, bus, truck, train | Rápidos y con daño potencial alto |
| microMobility | 0,75 | bicycle, skateboard, skis, snowboard | Móviles y silenciosos |
| person | 0,7 | person | Choque frecuente, daño moderado |
| largeObstacle | 0,65 | bench, chair, couch, potted plant, dining table, fire hydrant, parking meter, bed, toilet, refrigerator, oven, sink, suitcase, boat | Obstáculos fijos con los que se puede tropezar |
| animal | 0,55 | dog, cat, horse, sheep, cow, elephant, bear, zebra, giraffe | Movimiento imprevisible |
| signage | 0,3 | traffic light, stop sign | Suelen estar elevados. El poste no se detecta y el estado del semáforo no se lee |
| carried | 0,3 | backpack, umbrella, handbag | Normalmente los lleva una persona |
| smallObject | 0,15 | resto de objetos de mano o mesa, comida, bird, knife, scissors, baseball bat… | Rara vez obstruyen la marcha |

Una etiqueta fuera de la tabla usa 0,3 y se marca con `unmappedClass`.

**Consecuencias de los umbrales:** con todo medido, un vehículo, una persona o
un obstáculo grande cerca y en el corredor llegan a `danger`. Un objeto pequeño
nunca pasa de `informational`. Sin ningún dato espacial, los grupos con peso
≥ 0,6 quedan en `caution` y los demás en `informational`.

## Qué no considera

- La confianza de YOLO: ya filtra con 0,5 y no mide riesgo. La confirmación del
  tracker cumple la función de evidencia.
- La semántica del corredor: escaleras o calzada al frente son riesgos del
  entorno, no de un objeto. Quedan para la siguiente fase.
- El estado de los semáforos, los huecos, los bordillos y los postes: no hay
  modelo que los detecte.

## Registro para investigación

En el modo investigación, cada evaluación se guarda en `hazard_trace.jsonl`,
independiente de la captura de fusión. Esquema, muestreo y protocolo:
[F4_VALIDATION_PROTOCOL.md](F4_VALIDATION_PROTOCOL.md).

## Pendiente de validar

Pesos, umbrales, la geometría del corredor y la edad máxima de 4 s, con sesiones
reales grabadas en el modo investigación. Medir también cuántos `caution` y
`danger` aparecen por minuto antes de diseñar F5 (alertas).
