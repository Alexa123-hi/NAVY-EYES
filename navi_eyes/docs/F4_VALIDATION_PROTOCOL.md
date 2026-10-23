# Protocolo de validación experimental de F4

Estado: **preparado, sin datos todavía**. Este documento define cómo recoger y
analizar sesiones reales para calibrar `HazardScorer`
([HAZARD_SCORING.md](HAZARD_SCORING.md)) antes de diseñar alertas automáticas
(F5). Ninguna cifra de este documento es un resultado. La app **no** está
validada para caminar sin asistencia.

## Seguridad

- Siempre hay un **acompañante vidente** junto a quien sostiene el teléfono, y
  puede detener la prueba en cualquier momento.
- Quien sostiene el teléfono no depende de la app para orientarse ni para
  decidir cuándo cruzar.
- En los cruces, se cruza solo cuando el acompañante lo indica.
- Junto a escaleras, quedarse a ≥ 1,5 m del primer escalón y no apuntar a
  bordes ni desniveles sin protección.
- No grabar en lugares donde la captura esté restringida.

## Qué se registra

Cada sesión de investigación (`Modo técnico → Modo Investigación`) guarda en el
almacenamiento privado de la app:

| Archivo | Contenido |
|---|---|
| `capture.jsonl`, `closure.json` | Vector de fusión cada 1 s (sin cambios respecto a versiones anteriores) |
| `hazard_trace.jsonl` | Evaluaciones F4 (`navi_eyes_hazard_trace` 1.0.0) |
| `hazard_closure.json` | Conteos, errores y SHA-256 del registro F4 |
| `segments/`, `annotations/` | Segmentos y anotaciones humanas, creados después |

### Esquema de `hazard_trace.jsonl`

Una línea JSON por evaluación, con lista cerrada de campos:

- **Esquema y configuración:** `schema_id`, `schema_version`, `scorer_version`,
  `scorer_config_sha256`.
- **Identidad y tiempo:** `record_id`, `session_id`, `scenario_id`,
  `decision_monotonic_us` (mismo reloj que `capture.jsonl` y los segmentos),
  `timestamp_utc`, `camera_generation`, `camera_epoch`, `frame_id`.
- **Track:** `trigger`, `track_id`, `track_hits`, `label`.
- **Evaluación:** `status`, `level`, `score`, `score_low`, `score_high`.
- **Explicación:** `factors` (`proximity`, `corridor`, `trend`: un valor de 0 a
  1, o null si faltó), `uncertainties`, `proximity_status`, `corridor_issue`,
  `area_trend` y `proximity_trend` (dirección y motivo).
- **Edades y latencia:** `depth_age_ms`, `segmentation_age_ms`,
  `yolo_pipeline_ms`.
- **Caja:** `box`, con [izquierda, arriba, derecha, abajo] normalizados y
  redondeados a 3 decimales.

Un track se identifica por **(`camera_epoch`, `track_id`)**: los IDs vuelven a
empezar si se abre otra pantalla de cámara.

**No se guardan** imágenes, vídeo, audio, rejillas Depth o SegFormer, GPS ni
texto libre.

### Cuándo se escribe una fila

| Disparador | Cuándo |
|---|---|
| `firstEvaluation` | La primera vez que aparece un track, aunque aún no esté confirmado |
| `change` | Cambia el estado, el nivel o el conjunto de incertidumbres |
| `heartbeat` | Un track evaluado sin cambios: una fila por segundo |

Un track sin confirmar no vuelve a escribirse hasta que se confirma. Solo se
escribe mientras la sesión está en `recording`.

**Volumen esperado:** ~1–1,2 KB por fila (medido con una fila representativa;
los valores derivados de float32 pueden imprimirse con más decimales). Con 5
tracks activos son ~5–6 KB/s, unos 300–360 KB/min o ~18–22 MB/h.

### Integridad y errores

- La cola admite 64 filas. Si se llena, se descarta lo más nuevo y se cuenta en
  `dropped`.
- Un fallo de escritura detiene **solo** el registro F4 y queda en
  `failed`/`error_code`. La captura de fusión continúa.
- `ResearchStore.readHazardTrace(id)` verifica el SHA-256, el conteo, el esquema
  y que los tiempos caigan dentro de la sesión. Devuelve `null` en sesiones
  anteriores a F4.

### Limitaciones temporales

- El tiempo de YOLO es el de recepción del callback, una estimación ya
  documentada en la fusión.
- Depth y SegFormer llegan cada ~1,8–2 s y pueden tener hasta 4 s de
  antigüedad; por eso se registran `depth_age_ms` y `segmentation_age_ms`.
- Las edades usan el reloj de pared del teléfono. `decision_monotonic_us` usa
  el reloj monotónico.

## Escenarios

Para cada escenario se crea una sesión por repetición, con `scenario_id` igual
al nombre de la tabla y `leakage_group_id` = `<lugar>_<fecha>`, por ejemplo
`biblioteca_20261023`.

| ID | Condiciones | Repeticiones | Duración |
|---|---|---|---|
| `pasillo_despejado` | Pasillo interior sin obstáculos, ~20 m ida y vuelta | 3 | 2–3 min |
| `pasillo_obstaculos` | Mismo pasillo con 3 a 5 objetos (silla, mochila, maceta) en posiciones apuntadas | 3 | 2–3 min |
| `acera_peatones` | Acera con afluencia media, horario y tramo apuntados | 3 | 3–5 min |
| `cruce_acompanado` | Esperar y cruzar en un paso peatonal con semáforo, con acompañante | 3 | 2–3 min |
| `escaleras_acompanado` | Acercarse hasta 1,5 m de una escalera y alejarse | 2 | 1–2 min |

**Antes de la sesión:** batería por encima del 50 %, brillo y temperatura
normales, teléfono en vertical a la altura del pecho, y apuntar en papel el
modelo del teléfono.

**Durante la sesión:** el acompañante apunta en papel, con la hora del
cronómetro de la sesión, cada encuentro relevante. Por ejemplo: "01:12 silla en
el camino a ~2 m", "02:05 persona cruza por delante". Nada de esto se guarda en
la app.

**Después de la sesión:**
1. Detener la captura y comprobar que `hazard_closure.json` dice
   `"healthy": true`.
2. Crear segmentos en `Modo Investigación → Anotación`: uno por encuentro
   (±2 s alrededor de la hora apuntada) y tramos sin encuentros entre medias.
3. Anotar cada segmento con el protocolo existente
   (`navi_fusion_human_5level_v1`). `object_urgency` es el objetivo principal
   para comparar con F4.

## Análisis

Se hace fuera del teléfono, con `hazard_trace.jsonl`, los segmentos y las
anotaciones. Se calculan todas las métricas **por escenario** y por
repetición.

| Métrica | Definición |
|---|---|
| Distribución de niveles | Proporción de filas `heartbeat` de tracks evaluados en `informational`, `caution` y `danger`. Equivale a la proporción de tiempo |
| Tasa de evaluaciones inciertas | Filas evaluadas con `score` = null, o con `insufficientEvidenceForDanger`, o con 2 o más factores null. Desglose por `proximity_status` y `corridor_issue` |
| Alertas potenciales por minuto | Transiciones de un track a `danger` (y aparte a `caution`) por minuto de sesión. Simular periodos de espera de 0, 5 y 10 s por track. **No activa voz** |
| Fragmentación de tracks | Número de (`camera_epoch`, `track_id`) distintos por encuentro apuntado. Ideal: 1 |
| Estabilidad del nivel | Cambios de nivel por minuto dentro de un mismo track |
| Confirmación | Proporción de tracks con `firstEvaluation` sin confirmar que llegan a confirmarse |
| Concordancia | Tabla de contingencia: nivel máximo de F4 en el segmento frente a `object_urgency` anotada (baja, media, alta, crítica). Es por segmento, no por objeto |
| Latencia | Distribución de `yolo_pipeline_ms`, `depth_age_ms` y `segmentation_age_ms` (mediana y percentil 95) |

**Recursos:** CPU, memoria y batería no se miden desde la app. Si se necesitan,
hacer una sesión dedicada con el Profiler de Android Studio o
`adb shell dumpsys batterystats`, anotando la duración.

## Criterios para cambiar pesos o umbrales

1. Solo con datos de al menos `pasillo_despejado`, `pasillo_obstaculos` y
   `acera_peatones`, con 3 repeticiones cada uno y cierres sanos.
2. Cada cambio produce una `scorer_config_sha256` nueva. Los análisis nunca
   mezclan filas de configuraciones distintas.
3. Comparar antes y después con las mismas sesiones re-evaluadas fuera del
   teléfono cuando sea posible, no solo con sesiones nuevas.
4. Documentar el cambio y su motivo en [HAZARD_SCORING.md](HAZARD_SCORING.md).
