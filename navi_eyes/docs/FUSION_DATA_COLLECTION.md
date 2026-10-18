# Infraestructura de registros de fusión

Fecha: 16 de octubre de 2026. Preparación técnica; **sin campaña de captura,
entrenamiento, datos de entrenamiento ficticios ni validación física**.
Fuente semántica: [FUSION_FEATURE_DESIGN.md](FUSION_FEATURE_DESIGN.md).

**Continuación del 17 de octubre de 2026:** ya existe un Modo Investigación
opt-in dentro de Modo técnico, con muestreo explícito a 1 Hz, cierre verificable,
segmentos y anotaciones humanas separadas. La descripción/validación del 16 de
octubre que sigue se conserva como antecedente. El funcionamiento vigente de
sesiones, privacidad y anotación está en
[FUSION_ANNOTATION_PROTOCOL.md](FUSION_ANNOTATION_PROTOCOL.md).
El protocolo independiente `navi_fusion_human_5level_v1` reemplaza la antigua
rúbrica de targets, sin cambiar schema/version/hash/dimensiones de features.
FINAL exige seis selecciones; PENDING/EXCLUDED conservan null donde falte
evidencia y motivo obligatorio. Los campos de targets de capture.jsonl siguen
null y sus máscaras cero; no son etiquetas negativas ni se sobrescriben.

## Contrato y alcance

- `schema_id`: `navi_eyes_fusion`.
- `schema_version`: `2.0.0-draft1`.
- `extractor_version`: `1.0.0`.
- `F[133]`, `M[133]`, `S[6,7]`: **308 float32** al concatenar.
- F ocupa 0–132; M ocupa 133–265; S ocupa 266–307.
- S usa `266 + 7 * source + status`. Fuentes: YOLO, color del ancla,
  Depth, SegFormer, GPS y navegación, en ese orden.
- F y máscaras se guardan por separado en JSONL, sin duplicar el concatenado.
  Los números JSON se interpretan según el manifiesto; F se redondea a float32.
- [FUSION_FEATURE_MANIFEST.json](FUSION_FEATURE_MANIFEST.json) define índice,
  nombre, normalización, gate, taxonomía y constantes. Su SHA-256, calculado
  sobre JSON UTF-8 canónico (claves ordenadas, separadores compactos, sin salto
  final), se incluye en cada registro y en `fusion_schema.dart`.

La deserialización rechaza otro esquema, versión, extractor o hash; tampoco
trunca, rellena ni acepta 181 valores antiguos. Cambiar semánticas exige nueva
versión y nuevo manifiesto. El semáforo especializado queda fuera; su futura
integración requiere otro esquema mayor, como describe el diseño.

## Arquitectura y activación explícita

```text
callback de cámara existente
  → FusionTimeline: frame_id + recepción monotónica/UTC
  → YOLO/Color existentes → trazabilidad del resultado
  → schedulers existentes → decoradores Depth/SegFormer → trazabilidad

NavigationCoordinator existente
  → un listener de lectura → GPS/contexto de navegación

FusionTraceCollector (solo últimas observaciones, en memoria)
  → snapshot causal actual
  → FusionFeatureExtractor
  → FusionRecord (scenario_id externo, targets null)
  → FeatureRecorder (opt-in, cola limitada)
  → FusionJsonlFileWriter (otro isolate → JSONL)
```

`CameraPreviewScreen(fusionTrace: collector)` y
`NavigationScreen(fusionTrace: collector)` aceptan el mismo observador opcional.
Los constructores normales no lo crean ni activan grabación. No se agregó UI
de dataset, temporizador de muestreo, archivo de salida predeterminado ni botón
en la interfaz principal. Esta fase deja APIs inyectables para un futuro host
de investigación; no crea una pantalla simultánea cámara+navegación.

Los decoradores delegan los mismos argumentos a los servicios originales y
devuelven sus mismas observaciones. AnalysisCoordinator, CameraService,
NavigationCoordinator, Worker, rutas, NMS, modelos, thresholds y schedulers
permanecen funcionalmente iguales. El servicio YOLO solo incorpora eventos
opcionales de trazabilidad; un callback de investigación que falle no altera
su resultado. No se inicia ningún nuevo stream GPS ni petición de red.

Para una futura sesión autorizada, el host deberá:

1. Crear un `FusionTraceCollector` con session_id seudónimo y un reloj común.
2. Inyectarlo en los productores que realmente estén activos. Sin productor,
   la fuente permanece NOT_RUN; no inferir navegación desactivada por pantalla.
3. Crear un writer con ruta privada explícita y un recorder que lo utilice.
4. Llamar `start(scenarioId: ...)` con escenario previamente asignado.
5. Construir snapshots actuales, extraer, crear registros con IDs únicos,
   versiones/fingerprints reales de componentes/configuración y protocolo.
6. Usar `tryRecord`; observar contadores y errores, sin esperar escritura en
   callbacks de percepción. No hay captura automática por cada frame.
7. Al finalizar: `await recorder.stop()`, `await writer.close()`, desacoplar
   observadores y cerrar recursos. Un archivo existente nunca se sobrescribe.

Estas instrucciones describen las APIs; no se ejecutó una sesión de captura.

## Frame ID y relojes

Formato reproducible con sesión/generación/secuencia conocidas:
`<session_id>:<generation>:<sequence>`. La secuencia aumenta por callback
aceptado por el handler instrumentado, incluso si YOLO luego aplica throttling.
La combinación identifica el frame recibido; no es tracking de objetos.
Los resultados derivados conservan **ese** source_frame_id. Otro frame produce
otro ID; un nuevo objeto de sesión requiere otro session_id seudónimo.

Una época interna adicional evita aceptar resultados tardíos si una pantalla
nueva reutiliza el mismo número de generación. Suspensión desactiva el
observador visual; reanudación inicia una época y borra sus caches. Se conserva
la independencia del ciclo GPS/navegación frente al de cámara.

El reloj monotónico común parte de la sesión. Los stopwatches productivos solo
siguen sirviendo para sus métricas; sus valores no se restan entre sí.

Cada resultado puede registrar:

- `received_monotonic_us`: recepción del frame en el handler.
- `capture_monotonic_us`: captura del sensor si se conoce y se ha mapeado al
  reloj de sesión; **null en CameraImage actual**.
- `analysis_started_us`: entrada efectiva al análisis aceptado.
- `analysis_completed_us`: retorno observado del análisis.
- `available_at_us`: instante en que el resultado pasa a estar disponible.
- `evidence_monotonic_us`: referencia para calcular edad.
- `source_frame_id`, `generation`, `session_id` y `time_basis`.

**Política aprobada:** usar recepción como estimación de la referencia temporal
visual, `time_basis=callback_receipt_estimate`. No se denomina captura física y
no se reconstruye restando totalTime. La edad así medida omite retraso entre
sensor y callback: es una estimación, no antigüedad exacta de escena. Un sensor
futuro con timestamp fiable podrá usar `sensor_capture`; no mezclar ambos sin
registrar procedencia. `allowReceiptEstimate=false` ofrece la alternativa
conservadora: ausencia de captura → evidencia temporal desconocida → máscaras
visuales a cero. `FusionTimeline.finishFrame` no estima implícitamente; el
collector aplica explícitamente la política configurada.

GPS conserva timestamp del proveedor y recepción monotónica. El adaptador
mapea edad UTC al reloj de sesión en la primera observación. Timestamp futuro,
anterior al comienzo de la sesión o discontinuidad de reloj observada superior
a un segundo producen referencia desconocida/INVALID. No se convierten en
edad cero. Una medición GPS sin cambios mantiene su timestamp original.
La tolerancia de discontinuidad es de infraestructura, no de seguridad.

## Asociación temporal y estados

No hay barrera entre componentes ni espera de un frame común. Cada snapshot
contiene las últimas observaciones que **ya** estaban disponibles en ese
instante; conserva IDs y tiempos independientes. Un snapshot ya construido no
se actualiza al terminar otra inferencia. No existe consulta histórica/replay:
para eso se necesitará un almacén de eventos autorizado por separado.

Edades máximas: YOLO/color 1,5 s, Depth 4 s, SegFormer 4 s, GPS/navegación 15 s.
Son parámetros metodológicos del extractor, no cambios de reglas productivas ni
umbrales de seguridad físicamente validados. Al expirar, el contenido queda
enmascarado y se conserva edad diagnóstica válida, saturada en 1.

| Índice de estado | Estado | Uso |
|---:|---|---|
| 0 | NOT_RUN | Fuente nunca observada/ejecutada; color sin ancla: no_reference |
| 1 | UNAVAILABLE | Inactiva, sin acceso o salida no determinable; reason específico |
| 2 | ERROR | Fallo o timeout observado explícitamente |
| 3 | STALE | Evidencia válida fuera de TTL |
| 4 | INVALID | Contrato, generación, sesión, tiempo o números inválidos |
| 5 | OK_EMPTY | Éxito sin detecciones elegibles o píxeles KEEP |
| 6 | OK_DATA | Éxito con datos, incluso color unknown o Depth degenerado |

AVAILABLE se representa con OK_EMPTY/OK_DATA; NOT_CONFIGURED con UNAVAILABLE y
`reason_code=not_configured` cuando el host conoce esa condición. SKIPPED
se representa mediante `scheduler_skip_reason` (busy, throttled, staggered,
etc.), sin sustituir un estado de evidencia todavía válido. Un null ambiguo
no inventa un error: UNAVAILABLE/unspecified. No se interpretan mensajes libres
de navegación para inferir timeout o motivos que su contrato no expone.

Una ejecución fallida invalida el contenido anterior. `timing` conserva la
última evidencia para edad diagnóstica; `attempt_timing` identifica el intento
fallido de percepción cuando lo hubo. No se extiende la edad de evidencia
al timestamp del error. Ciclos inactivos/acceso imposible tienen precedencia
UNAVAILABLE; errores explícitos ERROR; luego INVALID, STALE y éxito.

Flags observados de acceso/destino/ruta/actividad permanecen interpretables
según sus gates. Una ruta cargada sin geometría no habilita progreso. GPS
operativo requiere precisión ≤40 m (o configuración del coordinador), muestra
fresca/disponible y timestamp válido. Rutas Fake se rechazan al crear registros
para la colección principal. Desacoplar el observador marca fuentes no
disponibles, sin inventar navegación detenida.

## Extracción

La agregación YOLO usa nueve grupos disjuntos, conteo saturado a cinco,
confidence máxima y áreas máximas por tercio. Descartar semáforo en el extractor
no modifica el filtro YOLO. Clases desconocidas o geometría no finita producen
INVALID, sin infiltrar el grupo other. La referencia es área descendente,
confidence descendente, índice COCO ascendente y caja lexicográfica. No se
interpreta como objeto más peligroso. No se aplica otro NMS.

Color se asocia exclusivamente a esa referencia. F[71] copia exactamente
`ColorObservation.confidence`, incluido cero por píxeles insuficientes.
Unknown observado es distinto de color ausente; cero píxeles invalida ratios.

Depth sigue siendo relativo: tres proximity y flag de contraste. Rango robusto
degenerado conserva flag=0 válido, pero no utiliza el fallback productivo 0,5
como evidencia de proximidad. SegFormer utiliza las once KEEP en orden fijo,
coverage × distribución izquierda/frente/derecha. No infiere espacio seguro.

Navegación utiliza observaciones originales, flags actuales y geometría válida;
no concatena el antiguo NavigationFeatures local. RelativeDirection se
codifica one-hot: behind no se confunde con straight. No incluye coordenadas,
heading absoluto, texto de instrucciones o nombre del destino en F.

Todo F es finito en [0,1]; M y S son binarias. M=0 implica F=0. Cada bloque
S tiene exactamente un 1. Los objetos/snapshots y la salida numérica no cambian
por resultados posteriores. No se entrenó ningún modelo ni se definieron
decisiones de emisión, cruce o seguridad.

## Una línea JSONL: estructura exacta

Especificación de campos y tipos, **no ejemplo de dataset**. El JSON real es
compacto y tiene un único salto final por registro.

```text
{
  schema_id: string = navi_eyes_fusion,
  schema_version: string = 2.0.0-draft1,
  feature_manifest_hash: string = SHA256 del manifiesto canónico,
  extractor_version: string = 1.0.0,
  record_id: string seudónimo único suministrado por el host,
  scenario_id: string seudónimo externo obligatorio,
  session_id: string seudónimo,
  leakage_group_id: string seudónimo externo,
  timestamp_utc: string ISO8601 UTC,
  decision_monotonic_us: int,
  frame_id: string | null,
  features: number[133],
  availability_masks: int[133],
  component_status_masks: int[42],
  source_metadata: source[6],
  reference_object_metadata: {coco_id:int, label:string, detection_key:string} | null,
  model_versions: {yolo:string, color:string, depth:string, segmentation:string, navigation:string},
  collection_protocol_version: string,
  target_schema_version: string = relevance_urgency_v1-draft,
  target_relevance: null,
  target_communication_urgency: null,
  target_masks: [0,0,0,0,0,0],
  annotation_metadata: null
}
source = {
  source: string,
  status: string,
  reason_code: string | null,
  scheduler_skip_reason: string | null,
  timing: timing | null,
  attempt_timing: timing | null,
  age_us: int | null,
  saturated_groups?: int[]
}
timing = {
  session_id: string, generation:int, source_frame_id:string|null,
  received_monotonic_us:int|null, capture_monotonic_us:int|null,
  evidence_monotonic_us:int|null, analysis_started_us:int,
  analysis_completed_us:int, available_at_us:int,
  provider_timestamp_utc:string|null, time_basis:string
}
```

La clave de detección combina frame, clase y caja; no es identidad de una
persona ni tracking. source_metadata no se concatena como input adicional.
Un mismo source_frame_id puede repetirse legítimamente en snapshots sucesivos.
El host debe evitar duplicar record_id y registrar versiones/fingerprints
reales (hashes de modelos y configuración), no valores de pruebas.

El lector valida longitudes, máscaras, finitud y esquema. Rechaza etiquetas
rellenadas o campos raíz desconocidos: esta API corresponde a **captura sin
anotar**. El flujo separado de anotación utiliza el protocolo aprobado de cinco
niveles descrito arriba; no modifica estos archivos brutos ni genera labels
desde las features. Las seis máscaras cero de captura no son máscaras de
aplicabilidad de una futura anotación FINAL.

## Recorder, backpressure y fallos

FeatureRecorder comienza desactivado. Cola por defecto: **32 registros**,
incluyendo el que se escribe. Rango permitido de configuración: 1–1024.
`tryRecord` no espera disco; al saturarse descarta el nuevo registro y aumenta
`dropped`. Conserva orden FIFO de los aceptados. Escenario discordante produce
error explícito; no mezcla escenarios silenciosamente.

Un único mensaje de escritura está en vuelo. El isolate escritor codifica JSON,
escribe y hace flush antes del ACK; no acumula otra cola ilimitada. `written`
cuenta ACKs, `failed` errores y `lastError` permite inspección explícita. Ante
fallo de escritura, el recorder se desactiva y descarta la cola pendiente.
No registra el texto del error en logs ni reintenta sin límite. `stop` impide
nuevas entradas y espera drenar; `close` impide reiniciar el recorder.

El writer limita a 15 segundos la espera del ACK de escritura/cierre y a
10 segundos su arranque; una terminación inesperada del isolate también
notifica error. Un fallo o cierre abrupto puede dejar la última línea parcial:
el lector la rechaza, sin repararla ni inventar una observación. El archivo
existente se conserva para revisión; JSONL no es una transacción de base de datos.

La extracción es pequeña (como máximo 25 detecciones productivas y once clases
de segmentación) y se solicita explícitamente fuera del callback de cámara.
No se ejecuta cada frame. Antes del piloto falta medir su coste y el del envío
de mensajes en el S24 FE. Un futuro muestreador deberá respetar el máximo
propuesto de 1 Hz más eventos documentados, sin multiplicar filas por FPS.

## Privacidad y separación del dataset

No se guardan imágenes, RGB, video, audio, rutas, coordenadas, nombres de
destinos, texto de búsquedas, IDs del dispositivo ni historial automático.
El observador conserva únicamente las últimas observaciones en RAM; no las
envía a servicios externos. Solo se persisten features, máscaras, estado y
procedencia restringida cuando se active expresamente el recorder.

El host elegirá almacenamiento privado y retención/exportación explícitas.
No incluir nombres, lugares o coordenadas en scenario_id ni otros IDs.
UTC, IDs, metadatos, versión de split y etiquetas no son features del modelo.

**Nunca dividir filas consecutivas aleatoriamente entre train y test.**
scenario_id/recorrido/sesión y leakage_group_id agrupan capturas relacionadas;
repeticiones del mismo lugar/persona/episodio deben permanecer en el mismo
grupo, aunque cambie scenario_id. Congelar particiones antes de muestrear,
balancear o ajustar normalizaciones. Tratar IDs de evidencia repetida como
carry-forward, no como observaciones independientes.

## Pendientes antes de recopilar

- Host de investigación que active productores simultáneos de forma explícita,
  administre escenarios, IDs únicos, muestreo, archivos y consentimiento.
- Protocolo de sujeción del teléfono, diversidad de escenarios y grupos de fuga.
- Rúbrica de anotación humana, evidencia mínima ética y resolución de desacuerdos.
- Fingerprints reales y congelamiento del manifiesto/configuración del piloto.
- Piloto físico de latencias, overhead, saturaciones, reloj, ciclo de vida,
  pérdida de disco, ACKs y TTL. La estimación de recepción no mide retraso sensor.
- Decidir si el dataset definitivo necesita timestamp nativo del sensor y cómo
  obtenerlo sin cambiar los modelos ni inventar metadatos.
- Mantener la advertencia de asistencia complementaria: ninguna feature indica
  que un cruce o recorrido sea seguro o accesible.

Los tests nuevos utilizan fixtures unitarias y archivos temporales eliminados
al terminar; no constituyen un dataset de entrenamiento ni una campaña real.

## Archivos y validación técnica de esta fase

Creados:

- lib/services/fusion/fusion_schema.dart
- lib/services/fusion/fusion_timeline.dart
- lib/services/fusion/fusion_feature_extractor.dart
- lib/services/fusion/fusion_trace_collector.dart
- lib/services/fusion/fusion_record.dart
- lib/services/fusion/feature_recorder.dart
- test/fusion_infrastructure_test.dart
- docs/FUSION_FEATURE_MANIFEST.json
- docs/FUSION_DATA_COLLECTION.md

Modificados en esta tarea: camera_preview_screen.dart y navigation_screen.dart
(inyección opcional del observador), object_detection_service.dart (eventos
opcionales de trazabilidad) y FUSION_FEATURE_DESIGN.md. Los numerosos cambios
preexistentes del workspace se conservaron.

En FUSION_FEATURE_DESIGN.md se aclararon únicamente el cálculo base/excepción
de confidence y la copia directa de F[71], y se añadió la decisión temporal
aprobada de recepción estimada. Se conservaron identificadores, dimensiones,
índices, normalizaciones, thresholds productivos y targets propuestos.

Validación final del 16 de octubre de 2026:

| Comprobación | Resultado |
|---|---|
| dart format lib test tool | Correcto; 84 archivos procesados |
| flutter analyze | No issues found; salida 0 |
| flutter test --reporter expanded | 267 aprobados, 0 fallos; salida 0 |
| Tests nuevos | 37 casos de infraestructura, sin modificar tests existentes |
| flutter build apk --debug con el proxy indicado | Correcto; salida 0; assembleDebug 30,2 s |
| SHA-256 del manifiesto canónico | Verificado contra fusion_schema.dart |

Comando APK utilizado:

```text
flutter build apk --debug --dart-define=NAVI_EYES_ROUTES_PROXY=https://navi-eyes-routes-proxy.navi-eyes.workers.dev/v1/routes:compute
```

Artefacto: build/app/outputs/flutter-apk/app-debug.apk. La infraestructura está
disponible mediante APIs opcionales; el APK no activa una campaña de captura.
No se ejecutó deploy, commit, push, entrenamiento ni recopilación real.
Sin validación física en el Samsung Galaxy S24 FE.
