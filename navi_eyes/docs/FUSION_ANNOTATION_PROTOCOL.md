# Protocolo de investigación y anotación humana

Fecha: 17 de octubre de 2026; actualizado el 29 de octubre de 2026 (Fase 1 y
cierre de la Fase 2). `protocol_version = navi_fusion_human_5level_v2` (v1 se
sigue leyendo; ver «Cierre de la Fase 2»). Captura:
`navi_research_capture_v2`. Features: `navi_eyes_fusion`, versión
`2.0.0-draft1`, **133 + 133 + 42 = 308 entradas sin cambios**.

Esta política aprobada sustituye la escala provisional 0/1/2 y la regla de
«urgencia no aplicable si relevancia=0» del diseño inicial. Tampoco se adopta
su propuesta de 12 logits: no se entrena ni define una red en esta fase.

## Fase 1 (29 de octubre de 2026): preparación para el piloto

Cambios de infraestructura; las 308 entradas, su orden y su significado no
cambian. No hubo recolección, dataset, split ni entrenamiento.

- **Semáforos del zoom (P1).** `mergeTrafficLights` ya no supera
  `DetectionConfig.maximumDetections` (25). Si sobra, salen primero los
  objetos que no son semáforos de menor confianza; los semáforos solo salen si
  ellos mismos pasan del límite. Antes, 25 detecciones + semáforos del zoom
  dejaban YOLO y color INVALID en todo el frame. La huella `yolo` cambió por
  este ajuste.
- **Manifest.** Un test recalcula el SHA-256 del JSON canónico de
  `FUSION_FEATURE_MANIFEST.json` y lo compara con `fusionManifestSha256`.
- **Identidad del extractor.** Cada fila lleva `extractor_version` (etiqueta
  humana) y `extractor_sha256`: huella del código que decide las 308 entradas
  (`fusion_feature_extractor.dart`, `fusion_schema.dart`, `fusion_timeline.dart`,
  `fusion_trace_collector.dart`, `detection_class_filter.dart`), generada por
  `tool/update_research_provenance.py`. Un test recalcula la huella y otro fija
  la pareja versión ↔ huella: cambiar el extractor obliga a regenerar la
  huella **y** a subir `fusionExtractorVersion`. Por este campo nuevo, la
  captura pasa a `navi_research_capture_v2`; las sesiones v1 no se listan ni se
  borran (la pantalla indica cuántas hay).
- **Segmentos en tiempo relativo** (ver «Segmentación temporal»).
- **Evidencia de apoyo y notas del observador** (ver «Evidencia»).
- **Guía de los seis targets** dentro del editor (ver «Seis targets»).
- **Dos anotadores y adjudicación** (ver «Formato de anotación»).

## Cierre de la Fase 2 (29 de octubre de 2026): micro-piloto

Las 308 entradas, los 6 targets, la escala y el protocolo de captura
`navi_research_capture_v2` no cambian.

- **`evidence_consulted` (anotación v2).** Cada anotación guarda
  `evidence_consulted: true/false`: si quien anota abrió la evidencia
  estructurada de ese segmento antes de guardar. Es una acción real: el panel
  «Evidencia …» empieza **cerrado** (también la vista previa al crear un
  segmento) y solo al abrirlo pasa a true. Al cambiar de segmento vuelve a
  false. Si la persona abrió la evidencia del intervalo al crearlo, ese
  segmento empieza en true. El editor muestra «Evidencia consultada: sí/no».
  Es **solo metadata de auditoría**: no es target, no entra en las 308
  entradas, no modifica etiquetas y no participa en el consenso, los pesos,
  el split ni en SafetyRules. Es un booleano: no contiene datos privados.
  Compatibilidad: `navi_fusion_human_5level_v1` se sigue leyendo con
  `evidence_consulted = null` («no registrado», nunca false); las anotaciones
  nuevas siempre se guardan en v2 (la app rechaza guardar v1).
- **Tercer anotador.** Un anotador cuya revisión vigente es PENDING o EXCLUDED
  no invalida el consenso de las FINAL de los demás: con dos o más FINAL se
  ignora (queda registrado para trazabilidad). Una **anotación** EXCLUDED es el
  juicio de una persona; una **adjudicación** EXCLUDED es la decisión formal
  sobre una discrepancia y sí excluye el segmento.
- **Independencia del adjudicador.** Quien tenga o haya tenido cualquier
  revisión en el segmento (FINAL, PENDING o EXCLUDED, vigente o histórica)
  no es independiente: si adjudica, se registra `ANNOTATOR_EXCEPTION`. La
  app lo exige al guardar y el builder falla si no coincide.
- **Más de dos FINAL.** Se mide, por target, max − min entre todas las FINAL
  vigentes. ≤ 0,25 en los seis → acuerdo (el target del dataset es el
  promedio continuo de todas, p. ej. 0,50/0,75/0,50 → 0,5833…). > 0,25 en
  alguno → NEEDS_ADJUDICATION. Detalle en `FUSION_DATASET_PIPELINE.md`.
- **Build congelado por ronda** (ver `FUSION_DATASET_PIPELINE.md` §7).

## Herramientas de anotación para el piloto (30 de octubre de 2026)

Las 308 entradas, los 6 targets, el consenso y la adjudicación no cambian.

- **Propuesta de segmentos.** En la anotación posterior, «Proponer segmentos»
  lee `capture.jsonl` (sesión sellada y verificada) y propone cortes donde
  cambia lo grabado: estado de una fuente, aparición o desaparición de un grupo
  YOLO, clase dominante de SegFormer en una zona, navegación activa o un salto
  ≥ 0,3 de proximidad relativa de Depth. Se eligen primero los cambios con más
  motivos, a ≥ 8 s entre sí y de los extremos; los tramos de más de 25 s se
  parten en partes iguales (`navi_segment_proposal_v1`,
  `lib/services/research/segment_proposal.dart`). Cada corte muestra solo la
  fuente que cambió (p. ej. «objetos (YOLO)»), nunca qué se vio, y queda
  **pendiente** hasta que la persona lo acepta, lo mueve (cambia la hora y lo
  acepta) o lo descarta. Solo con todos decididos se crean los segmentos
  (`seg_001`, `seg_002`…). La propuesta no sugiere targets ni prellena nada, y
  solo se ofrece en una sesión sin segmentos.
- **`segment_origin`** (metadata del segmento, no target ni entrada):
  `proposed_accepted` (sus dos bordes son cortes aceptados sin mover y no se
  descartó ningún corte dentro), `proposed_edited` (algún borde se movió o se
  fusionaron tramos al descartar) o `manual` (creado con inicio y fin
  escritos). Los segmentos anteriores no lo tienen (null). Se exporta en
  `segments.jsonl` y llega al dataset en `meta.segment_origin`.
- **Sin anclaje.** La comparación entre anotadores (valores, nombres y estados
  de los demás) está oculta hasta que quien anota (el id escrito) tiene su FINAL
  vigente en ese segmento. Un adjudicador que no anotó puede abrirla con «Soy
  adjudicador: ver la comparación»; desde ese momento la pantalla no le deja
  guardar una anotación de ese segmento (vuelve a permitirlo al elegir otro
  segmento). Depende de que cada persona use su propio id.
- **Exclusión con el grabador de semáforos.** El Modo Investigación y
  «Guardar recortes de semáforo (prueba de campo)» no pueden estar activos a la
  vez: con el grabador encendido no se crea ni se inicia una sesión, y con una
  sesión abierta (desde que se crea hasta salir del Modo Investigación) el
  interruptor queda bloqueado con un mensaje. Al iniciar la captura se escribe
  `capture_conditions.json` con `traffic_light_field_recorder_active_at_start:
  false` (archivo aparte: el contrato de `closure.json` no cambia); la
  exportación lo lleva en su `closure.json` y el builder rechaza una con true.

## Automatización de la captura (Fase 2B, 30 de octubre de 2026)

Solo interfaz y metadata: las 308 entradas y los 6 targets no cambian.

- **Escenarios predefinidos.** Ocho botones y «Prueba de frecuencia» llenan
  `scenario_id` con numeración consecutiva (`corredor_01`, `corredor_02`…) y el
  grupo de escenarios (tabla en `lib/services/research/research_scenarios.dart`).
  Los dos campos se pueden editar a mano.
- **Temporizador.** En la cámara de investigación, «Iniciar con temporizador»:
  duración configurable (90 s por defecto, 10–600 s), cuenta regresiva de 3 s,
  vibración y pitido al iniciar y al terminar, detención y sellado
  automáticos (`stop_reason = timer_complete`). Si la captura termina por otra
  causa, el temporizador se retira. Los botones manuales siguen disponibles.
- **Marcadores.** Durante la captura, siete botones grandes (puerta, escalera,
  obstáculo, vehículo, persona, giro, borde de andén) y la tecla de bajar
  volumen (marca genérica; fuera de la captura el volumen funciona normal).
  Van a `events.jsonl` (`navi_research_events_v1`): tiempo relativo, etiqueta y
  origen, sin audio, imagen ni coordenadas. Una cola aparte escribe a disco:
  marcar no retrasa el muestreo de 1 Hz y un fallo no detiene la captura. Son
  metadata: no entran en `input` ni en `target`. Se exportan y llegan a
  `meta.segment_events`.
- **Cortes.** La propuesta de segmentos usa los marcadores como candidatos con
  prioridad sobre los cambios automáticos, respetando 8–25 s.
- **En la anotación.** Cada segmento muestra sus marcadores («00:14.2 puerta»).
  Son visibles sin abrir la evidencia y **no** cuentan como
  `evidence_consulted`: los puso quien grabó y describen el recorrido, sin
  sugerir valores.
- **Exportar en lote.** «Exportar todas las sesiones selladas» exporta las que
  no tienen exportación. Nunca sobrescribe: si se anotó después de exportar, lo
  avisa (exportar siempre **después** de anotar).
- **Identidad del build.** `capture_conditions.json` guarda `app_build_id`,
  fijado al compilar con `--dart-define=NAVI_BUILD_ID=<commit>` (`dev` si no).
  Hace falta porque las huellas de procedencia no cambian entre builds que no
  tocan modelos ni extractor.
- **Voz durante la captura.** Al iniciar se pausa la escucha de fondo de Ethan y
  se reanuda al terminar, aun si la captura falla. Así no hay vibraciones que se
  confundan con las de inicio y fin, ni carga extra. Queda en
  `capture_conditions.json` como `voice_listening_paused`. Solo afecta lo que Ethan
  oye: los avisos de peligro y lo demás que dice siguen igual. Tocar la barra de voz
  sigue abriendo el micrófono, así que no debe tocarse durante la captura.

## Uso del Modo Investigación

Acceso: Inicio → Modo técnico → Modo Investigación. No cambia los flujos
habituales de explorar/navegar. Abrir el modo no abre cámara, pide GPS ni graba.

1. En reposo, indicar `scenario_id` y `leakage_group_id` anónimos obligatorios.
   Revisar protocolo/consentimiento y confirmar la casilla correspondiente.
   Esa casilla no sustituye el consentimiento informado institucional.
2. Crear sesión; se genera un session_id aleatorio sin identidad del dispositivo.
   Crear sesión no inicia el recorder ni crea un archivo de observaciones.
3. Opcionalmente configurar una ruta real con la pantalla existente. El mismo
   NavigationCoordinator permanece en memoria al abrir cámara; no se crea otro
   stream GPS. Sin ruta/GPS, las máscaras expresan su ausencia real.
4. Abrir cámara explícitamente. Esto activa percepción normal, no escritura.
   Para incluir visión, mantener esa pantalla abierta durante la captura.
5. Pulsar **Iniciar captura**. Muestreo causal máximo de 1 Hz, fuera del callback
   de cámara, con el FeatureRecorder existente y su cola limitada a 32.
   No se solicita ubicación ni se recalculan rutas desde el muestreador.
6. Pulsar **Detener captura**. Se drena la cola, cierra el writer y sella la sesión.
   También se detiene al abandonar cámara/modo o pasar la app a segundo plano.
   No hay reanudación automática ni sobrescritura: para otra captura crear sesión.
7. Anotar solo después de terminar el recorrido, en reposo. El editor exige
   confirmación explícita de esa condición y no está disponible mientras se graba.

El estado técnico muestra escritos, aceptados, pendientes, descartados y errores.
Un cierre fallido, proceso interrumpido sin cierre o archivo inconsistente se
rechaza para anotación; no se reconstruye ni se descarta silenciosamente.
Una captura de cero registros puede quedar cerrada, pero no crear un segmento.
Entrar al modo en este desarrollo no se ha utilizado para recopilar datos reales.

## Sesiones y archivos privados

Ubicación Android: `noBackupFilesDir/fusion_research/<session_id>/`.
No usa almacenamiento público, sincronización automática, red ni backup Android.
Desinstalar/borrar datos elimina este almacenamiento privado. Exportación,
retención y borrado supervisado se decidirán antes del piloto; no se agregaron
operaciones de exportación/borrado a la interfaz.

```text
session.json                         identidad, grupo, esquema y protocolo
capture.jsonl                        observaciones originales sin etiquetas
closure.json                         límites, contadores, motivo y SHA-256 bruto
segments/<segment_id>.json            intervalos e IDs de observaciones
annotations/<annotation_id>.json      una revisión humana inmutable
```

La escritura de archivos nuevos rechaza nombres existentes. La anotación nunca
reescribe `capture.jsonl`, `session.json`, segmentos ni revisiones previas.
Se verifica el SHA-256 de la captura cerrada al cargar/anotar; cambiarla impide
guardar anotaciones sobre esa identidad. El hash detecta alteración, pero no es
una firma criptográfica ni una defensa frente a manipulación integral del dispositivo.

Las cinco huellas de modelos/configuración se calculan a partir de archivos
reales mediante `python tool/update_research_provenance.py`, sin modificar esos
archivos. Un test verifica las huellas. Regenerar la metadata y ejecutar tests
antes de un piloto/rebuild si cambian fuentes; el listado exacto está en
research_provenance.dart. No cargar ni hashear modelos en el hilo de cámara.
`crypto` 3.0.7 se declara directamente para SHA-256; ya era dependencia transitiva.

No guardar fotos, video, audio, GPS absoluto, geometría, búsqueda o nombre de
destino. Tampoco texto libre de observación o nombres de personas. Usar IDs
seudónimos y códigos de motivos, nunca direcciones o coordenadas en esos IDs.
Los únicos datos de percepción escritos son el contrato de features/máscaras/
estados y su procedencia restringida ya existente. Todo dato de ubicación/ruta
que necesita la navegación se mantiene en su flujo habitual, fuera de estos archivos.

## Segmentación temporal

**Tiempo relativo (Fase 1).** El anotador escribe inicio y fin en tiempo de
sesión, `mm:ss` (también `h:mm:ss` y hasta milésimas, `02:10.5`), contados
desde `started_monotonic_us` de `closure.json`. «fin» es el final exacto de la
captura. El intervalo es `[inicio, fin)`: «00:35 – 00:47» incluye las filas
con tiempo relativo 35,000 s ≤ t < 47,000 s. Antes de crear el segmento,
«Revisar intervalo» muestra las filas exactas que entrarían (cantidad, primera
y última) y su evidencia; «Crear segmento» guarda los mismos µs monotónicos de
siempre, así que el formato del segmento, el sellado y el SHA-256 no cambian.
Un texto mal escrito, inicio ≥ fin, un intervalo fuera de la sesión o sin
filas se rechazan con su motivo: nunca se recortan ni se corrigen.

Cada segmento se identifica por session_id, scenario_id y segment_id.
Sus límites `[start_monotonic_us, end_monotonic_us_exclusive)` se refieren a
`decision_monotonic_us` de las filas, **no** al instante de captura de cámara.
La sesión registra inicio/parada medidos; el extremo exclusivo máximo permitido
es parada+1 µs para incluir una fila que coincida exactamente con esa parada.

El segmento incluye first_record_id, last_record_id, record_count y capture_sha256.
No se interpola GPS, mezcla sesiones, usa UTC para asociar filas ni alinea fuentes
por semejanza de frame_id. Cada fila conserva sus propios source_frame_id y edades.
La recepción visual sigue siendo estimada (`callback_receipt_estimate`), no captura
física del sensor. Ni homogeneidad semántica ni ausencia de movimiento se deducen
de los números: eso requiere evaluación humana y protocolo de campo.

Los intervalos deben contener filas, pertenecer a la captura y no solaparse.
Son inmutables; planificar límites antes de crearlos. Usar segmentos breves y
homogéneos para que los seis juicios representen todas sus filas. No extender
una etiqueta sobre estados claramente distintos para aumentar muestras.
El editor propone la ventana completa únicamente como límite temporal editable;
no propone targets. Una resegmentación versionada de intervalos ya creados no
está implementada; marcar un intervalo incorrecto EXCLUDED y revisarlo antes
de decidir su eventual sustitución en otra fase.

## Seis targets y escala oficial

| Valor permitido | Significado |
|---:|---|
| 0.00 | ninguna |
| 0.25 | baja |
| 0.50 | media |
| 0.75 | alta |
| 1.00 | crítica |

JSON almacena números; `0.0` y `0.00` representan el mismo valor. La interfaz
muestra dos decimales. No se permiten .1, .33, valores negativos, fuera de rango,
NaN o infinito. No hay redondeo automático de valores arbitrarios.

| Target | Qué evalúa | Criterios orientativos para revisar con especialistas |
|---|---|---|
| object_relevance | Utilidad de comunicar información sobre objetos para la tarea actual | Baja: contexto incidental; media: ayuda a describir el escenario; alta/crítica: información central para la tarea actual |
| object_urgency | Cuánto puede diferirse la comunicación sobre objetos sin perder utilidad | Baja: puede esperar; media: próxima oportunidad; alta/crítica: prioridad temporal de comunicación sobre contenido diferible |
| environment_relevance | Utilidad de comunicar estructura visual/entorno | Distinguir contexto ambiental incidental de estructura relevante para la tarea; no confundir road/sidewalk con transitabilidad certificada |
| environment_urgency | Prioridad temporal de comunicar cambios o estructura del entorno | Evaluar cuándo perdería utilidad el mensaje; no inferir distancia métrica, TTC o gravedad desde Depth relativo |
| navigation_relevance | Utilidad de comunicar el contexto de orientación/ruta actual | Distinguir ruta/contexto secundarios de información central para orientarse; GPS disponible no implica por sí solo relevancia alta |
| navigation_urgency | Prioridad temporal de comunicar orientación/instrucción de ruta | Evaluar oportunidad comunicativa con evidencia causal; no derivar el target mediante una regla automática de distancia a maniobra |

0.00 expresa un juicio humano de ausencia **para ese target**. Una información
puede ser útil pero diferible: relevancia alta no obliga a urgencia alta.
Relevancia cero tampoco completa ni restringe urgencia. Cada uno de los seis
selectores empieza **sin evaluar** y debe seleccionarse manualmente.

«Crítica» significa máxima categoría de relevancia o prioridad comunicativa de
esta rúbrica, no una certificación de riesgo físico. NAVI-EYES no aprende una
salida «es seguro avanzar», «puedes cruzar» o equivalente. Ni ORS, profundidad,
segmentación, colores o detecciones demuestran seguridad o accesibilidad.

Estos criterios son una rúbrica inicial para revisión metodológica; antes del
piloto definir ejemplos reales consensuados que distingan .25/.50/.75/1 en cada
canal. No generar etiquetas por confidence, área, estados del modelo o reglas GPS.

## Evidencia y estados de anotación

**Evidencia de apoyo (Fase 1).** Al revisar un intervalo, el editor muestra un
resumen leído de las filas de `capture.jsonl` que caen en él (misma regla del
segmento, captura verificada por SHA-256): estado de cada fuente y fracción de
filas con datos; grupos de objetos con su conteo y región; el objeto de
referencia; proximidad relativa de Depth (0–1, no metros); clases de
SegFormer con masa ≥ 0,05 por región; banderas de navegación (activa, ruta
disponible, destino configurado: sí/no, nunca el destino), GPS utilizable,
dirección relativa y distancia aproximada a la maniobra; los cambios entre
filas consecutivas («00:12.2 aparece persona (frente)») y las notas del
observador del intervalo. Es solo lectura: no se guarda, no propone targets y
no usa P0–P3. Un texto fijo recuerda que no es una etiqueta.

**Notas del observador (Fase 1).** Opcionales. Durante la captura, «Marcar
nota» toma el instante al tocar y después se escribe una frase; al revisar se
puede añadir una nota con su tiempo `mm:ss`. Cada nota va en
`notes/<note_id>.json` (`navi_research_note_v1`: note_id, session_id,
author_id, at_monotonic_us, origin live/review, text, retracted, created_utc,
supersedes_note_id). Corregir o retirar crea una revisión nueva; la anterior
no se toca. Máximo 160 caracteres, una línea; se rechazan coordenadas,
direcciones (#, «No. 12»), números de 5 o más cifras, correos y enlaces. La
app nunca escribe una nota sola. Las notas no son targets, no entran en las 308
entradas ni en el modelo.

La anotación sucede después de captura, no al caminar. La app no graba evidencia
audiovisual ni inventa ground truth. Los recuerdos dudosos o features por sí solas
no justifican completar juicios sobre cosas no observadas. Antes del piloto debe
acordarse evidencia humana independiente y consentimiento para su obtención,
siempre separada de esta captura de features. No se autorizan aquí imágenes.

- **FINAL:** seis valores válidos, elegidos por la persona, sin motivo de pendiente/
  exclusión. Indica anotación completa, no adjudicación entre anotadores ni permiso
  automático para entrenar.
- **PENDING:** requiere motivo; los targets no evaluados son null. Puede contener
  selecciones parciales, sin rellenar el resto. No es muestra etiquetada válida.
- **EXCLUDED:** requiere motivo; conserva lo evaluado y null donde no se evaluó.
  No es muestra etiquetada válida.

Códigos ofrecidos: insufficient_evidence, uncertain_recall, needs_review,
perception_gap, protocol_violation. Si el formulario FINAL tiene un null se rechaza
en UI/dominio; nunca se completa con cero. Pendiente/excluido sin motivo se rechaza.
No se autogeneran targets ni se recalculan a partir de datos de la aplicación.

## Formato de anotación y revisiones

Especificación de campos, no una fila de dataset generada:

```text
annotation_id: identificador único
session_id, scenario_id, segment_id: identificadores seudónimos
start_monotonic_us, end_monotonic_us_exclusive: enteros
first_record_id, last_record_id, record_count: selección exacta de filas
capture_sha256: identidad de bytes de la captura bruta
annotator_id: identificador anónimo
protocol_version: navi_fusion_human_5level_v2
status: PENDING | EXCLUDED | FINAL
evidence_consulted: true | false (solo v2; auditoría, nunca input ni target)
reason_code: código requerido salvo FINAL
created_utc: timestamp de anotación (no input del modelo)
supersedes_annotation_id: revisión previa del mismo segmento/anotador o null
targets: {
  object_relevance, object_urgency,
  environment_relevance, environment_urgency,
  navigation_relevance, navigation_urgency
}
```

Los seis nombres siempre existen; solo PENDING/EXCLUDED admiten null.
Cada corrección crea otro archivo e identifica la última revisión del mismo
segmento/anotador. No se edita ni elimina la anterior. Otro anotador crea su propia
cadena; no sustituye juicios de otra persona. `currentAnnotations` devuelve las
revisiones vigentes, incluyendo pendientes y excluidas. Una FINAL histórica
supersedida por PENDING/EXCLUDED no vuelve a entrar al conjunto etiquetado.
No seleccionar «cualquier FINAL» del historial. El formulario no copia targets
históricos al abrir una revisión; exige nuevamente las selecciones manuales.

El `target_schema_version` legacy de las capturas solo acompaña campos null;
no es el protocolo de estas anotaciones. No se cambia el lector bruto existente
para aceptar labels ni se altera su manifest/schema_version. El futuro join será
por identidad de captura, sesión, escenario, IDs e intervalo, nunca por orden de
archivos o nombres parecidos. Conversión a entrenamiento y adjudicación no se
implementan ahora.

## Dos anotadores y adjudicación (Fase 1)

Cada anotador tiene su cadena de revisiones por segmento; nadie puede revisar
la de otro. `review(session, segment)` compara las FINAL vigentes de todos los
pares de anotadores en los seis targets:

- `INSUFFICIENT_ANNOTATORS`: menos de dos FINAL vigentes.
- `AGREED`: ninguna diferencia > 0,25 (equivale a max − min ≤ 0,25 por
  target entre todas las FINAL).
- `NEEDS_ADJUDICATION`: alguna |A − B| > 0,25.
- `ADJUDICATED`: hay una adjudicación que cita exactamente esas FINAL.

Las revisiones vigentes PENDING/EXCLUDED se listan como «sin terminar» pero no
se comparan ni bloquean el estado de las FINAL.

Nunca se promedia ni se elige un valor automáticamente. La adjudicación es otro
archivo, `adjudications/<id>.json` (`navi_fusion_adjudication_v1`): segmento
completo, adjudicator_id, `reviewed_annotation_ids` (las FINAL comparadas),
RESOLVED con seis valores de la escala o EXCLUDED con motivo, created_utc y
`supersedes_adjudication_id`. Si un anotador revisa su FINAL después, la
adjudicación caduca y el segmento vuelve a NEEDS_ADJUDICATION; la nueva debe
citar la anterior. `AGREED` tampoco es todavía una etiqueta de entrenamiento:
cómo derivar el valor final de un segmento en acuerdo se decide en la fase del
dataset. `reliabilityRows` deja las FINAL vigentes en filas (sesión, segmento,
anotador, anotación, target, valor) para calcular después el acuerdo (por
ejemplo alfa de Krippendorff ordinal por target).

## Tiempos absolutos al exportar (pendiente de la Fase 2)

`timestamp_utc`, `provider_timestamp_utc`, `created_utc` y `session.json`
`created_utc` son cuasi-identificadores: junto con un calendario o registros
externos permiten saber cuándo y, a veces, dónde estuvo alguien. No entran en
el vector. Al exportar se recomienda: conservar solo tiempos relativos a la
sesión (`decision_monotonic_us − started_monotonic_us`) y, si hace falta,
la fecha truncada al día o a la semana; quitar `provider_timestamp_utc`;
mantener los hashes calculados sobre los archivos originales para verificar la
procedencia sin publicar los tiempos absolutos.

## Prevención de leakage y pendientes del piloto

Todos los registros/segmentos/revisiones de una sesión deben permanecer juntos.
Escenarios correlacionados, recorridos repetidos, participantes o sitios
compartidos deberán unirse mediante leakage_group_id y un manifiesto de grupos.
Cambiar scenario_id no vuelve independientes dos capturas correlacionadas.
La interfaz exige un grupo externo; no lo deduce de GPS ni de la sesión.

**No split aleatorio por filas.** Tampoco repartir revisiones de anotadores o
segmentos de una misma sesión entre train, validation y test. El split definitivo
no se implementa. IDs, UTC, hashes, anotadores, motivos y labels no se concatenan
al vector de entrada de 308. Congelar grupos antes de muestreo/balanceo y reservar
un test sellado; normalizaciones aprendidas solo con train.

Antes de iniciar el piloto físico en Samsung Galaxy S24 FE faltan:

1. Consentimiento, protocolo de sujeción, roles y manejo de la app sin caminar
   manipulando controles. Esta interfaz no certifica que alguien esté en reposo.
2. Evidencia humana independiente, ejemplos de escala, duración de segmentos y
   procedimiento para desacuerdos, doble anotación y adjudicación.
3. Asignación de escenarios/grupos correlacionados, diversidad y test sellado.
4. Retención, acceso, exportación/borrado y recuperación de sesiones interrumpidas;
   decidir si se necesita resegmentación versionada.
5. Prueba física de cámara+GPS concurrentes, permisos, cambio de pantalla,
   segundo plano, escritor/almacenamiento, TTL, drops y coste a 1 Hz.
6. Revisar si los descartes son aceptables para una sesión y cómo excluirlos
   metodológicamente; actualmente se conservan contadores y filas aceptadas.

No hubo recopilación real, dataset ficticio, entrenamiento o validación física.
Las fixtures y archivos temporales de tests no constituyen un dataset para entrenar.

## Inventario y validación técnica del 17 de octubre de 2026

Creados:

- lib/services/research/research_annotation.dart
- lib/services/research/research_store.dart
- lib/services/research/research_controller.dart
- lib/services/research/research_provenance.dart
- lib/screens/research_screen.dart
- lib/screens/research_annotation_screen.dart
- test/research_mode_test.dart
- tool/update_research_provenance.py
- docs/FUSION_ANNOTATION_PROTOCOL.md

Modificados: technical_info_screen.dart (entrada separada), MainActivity.kt
(solo un canal para obtener noBackupFilesDir, sin tocar inferencias), pubspec.yaml
y pubspec.lock (crypto 3.0.7 pasa de transitiva a directa, sin actualizar versiones),
FUSION_FEATURE_DESIGN.md (política aprobada) y FUSION_DATA_COLLECTION.md (referencias
al flujo actual). El manifiesto y lib/services/fusion permanecen intactos.

| Validación | Resultado |
|---|---|
| flutter pub get | Correcto; no actualización de versiones |
| dart format lib test tool | 91 archivos; formato correcto |
| flutter analyze | No issues found; salida 0 |
| flutter test --reporter expanded | 304 aprobados, 0 fallos; salida 0 |
| Tests nuevos | 37, conservando los 267 anteriores |
| Comparación de hashes del baseline | 14/14 archivos protegidos/fusión sin cambios |
| flutter build apk --debug con proxy actual | Correcto; salida 0; assembleDebug 183,4 s |

El primer intento de build detectó JAVA_HOME apuntando al JBR eliminado de
Android Studio. El único Java instalado localizado era 11, insuficiente para AGP.
Se usó Temurin JDK 17 portátil en TEMP, con checksum verificado contra la API
oficial de Adoptium, solo en el proceso de compilación. No se modificó JAVA_HOME
global ni Gradle. Para repetir el build, configurar un JDK 17 compatible en el
entorno del comando; el temporal puede desaparecer por mantenimiento del sistema.

Comando final utilizado (PowerShell, sin cambios globales):

```powershell
$env:JAVA_HOME=Join-Path $env:TEMP 'navi-research-temurin17-17.0.20.1\jdk-17.0.20.1+1'
flutter build apk --debug --dart-define=NAVI_EYES_ROUTES_PROXY=https://navi-eyes-routes-proxy.navi-eyes.workers.dev/v1/routes:compute
```

APK: build/app/outputs/flutter-apk/app-debug.apk. No se instaló ni probó en el
Samsung Galaxy S24 FE. Sin commit, push, deploy, entrenamiento ni captura real.
