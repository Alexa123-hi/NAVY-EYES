# Pipeline del dataset del modelo de pesos (Fase 2)

Fecha: 29 de octubre de 2026. Esta fase solo construye datos: no entrena,
no define Ridge/MLP, no produce curvas ni métricas de modelo.

```
sesión v2 sellada (dispositivo)
  → Exportar (Research Mode)        lib/services/research/research_export.dart
  → copia al PC (adb, debug)        no_backup/fusion_exports/<S…>/
  → verify-export                   tool/navi_dataset (Python, offline)
  → init-groups (revisión humana)   leakage_groups.json (privado)
  → build                           rows/ + split + reporte + manifest
  → verify-dataset / seal-test
```

## 1. Exportación (Dart, en el dispositivo)

En Modo Investigación, cada sesión de la lista tiene «Exportar». Solo se
exporta una sesión `navi_research_capture_v2`, cerrada sana y cuyo SHA-256,
conteo, orden y ventana se verifican (`ResearchStore.verifiedCapture`). Se
rechaza además si no tiene filas, si mezcla extractor/modelos/protocolo, o si
un segmento, anotación o adjudicación no corresponde a la captura. Las
capturas v1 son históricas: no se exportan ni se borran.

La exportación es una copia **derivada**: los archivos sellados no se tocan.
Se escribe en `<carpeta>.partial` y se renombra al terminar; nunca
sobrescribe. Es reproducible byte a byte (no lleva fecha). Copiar al PC
(build debug):

```
adb exec-out run-as com.navieyes.navi_eyes tar -c no_backup/fusion_exports > exports.tar
```

Archivos (`navi_research_export_v1`), todos JSON canónico (claves ordenadas,
compacto, UTF-8, una entrada por línea):

| Archivo | Contenido |
|---|---|
| `session.json` | session_pseudonym, scenario_id, device_group_label, protocolo, esquema, feature_manifest_hash |
| `closure.json` | session_duration_us, written, dropped, failed, stop_reason, healthy, source_capture_sha256, traffic_light_field_recorder_active_at_start y app_build_id (de `capture_conditions.json`; null en capturas anteriores) |
| `capture.jsonl` | por fila: record_id (`r000001`…), decision_relative_us, features[133], availability_masks[133], component_status_masks[42], source_status[6] (source, status, reason_code, scheduler_skip_reason, age_us, saturated_groups), reference_object (coco_id, label) |
| `segments.jsonl` | segment_id (seudónimo), start_relative_us, end_relative_us_exclusive, first/last_record_id, record_count, segment_origin (proposed_accepted / proposed_edited / manual; null en segmentos anteriores) |
| `annotations.jsonl` | todas las revisiones: annotation_id, segment_id, annotator (seudónimo), status, reason_code, supersedes_annotation_id, targets, protocol_version, evidence_consulted (true/false en v2; null en anotaciones v1) |
| `adjudications.jsonl` | todas las revisiones: adjudication_id, segment_id, adjudicator, adjudicator_role, status, reason_code, reviewed_annotation_ids, supersedes_adjudication_id, targets, protocol_version |
| `events.jsonl` | marcadores de la captura: at_relative_us, label (puerta, escalera, obstaculo, vehiculo, persona, giro, borde_anden, marca), source (button, volume_key). Opcional: las exportaciones anteriores no lo tienen |
| `audit/notes.jsonl` | solo si se pide: notas vigentes (at_relative_us, origin, author, text) |
| `export_manifest.json` + `.sha256` | ver abajo |

**Manifest de exportación:** export_format, exporter {name, version},
session_pseudonym, scenario_id, capture_protocol_version, schema_id,
schema_version, feature_manifest_hash, extractor_version, extractor_sha256,
model_versions, annotation/adjudication/note protocol, source_capture_sha256,
session_duration_us, counts {records, segments, annotations, adjudications,
notes_available, notes_exported}, privacy {removed, pseudonymized,
relative_time, notes_included} y files {archivo: SHA-256}. El `.sha256` fija
el manifest; un archivo no declarado, un hash distinto o un manifest editado
hacen fallar la verificación (Dart `verifyResearchExport` y Python).

## 2. Transformaciones de privacidad

| Original | En la exportación |
|---|---|
| `session.created_utc`, `timestamp_utc`, `created_utc` de anotaciones, adjudicaciones y notas | eliminados |
| `source_metadata[].timing` / `attempt_timing` (incluye `provider_timestamp_utc`) | eliminados (se conserva `age_us`) |
| `frame_id`, `reference_object_metadata.detection_key` | eliminados |
| esquema y procedencia repetidos en cada fila | solo en el manifest |
| `session_id` | `S` + 16 hex de SHA-256 (determinista: un duplicado se detecta) |
| `record_id` | `r000001`… por orden de captura |
| `segment_id` | `G` + 12 hex de SHA-256 (sesión + segmento) |
| annotator / adjudicator / autor de nota | `P` + 12 hex de SHA-256 (mismo espacio: se detecta quien adjudica su propio segmento) |
| `decision_monotonic_us`, límites de segmento, instante de nota | relativos al inicio de la captura |
| `hazard_trace.jsonl`, `hazard_closure.json` | no se exportan |
| notas del observador | no se exportan salvo petición explícita, y nunca entran al dataset |

No hay imágenes, vídeo, audio, coordenadas, rutas, destinos ni búsquedas en
ninguna capa (nunca estuvieron en la captura). El seudónimo de personas es
un hash con espacio de nombres fijo: protege contra lectura casual, no contra
quien pruebe nombres candidatos; por eso los ids deben ser anónimos desde el
origen. `scenario_id` y `device_group_label` se exportan tal como se
escribieron (deben ser códigos neutros); `device_group_label` no pasa al
dataset.

## 3. Dataset `navi_fusion_dataset_v1` (Python, offline)

Desde `navi_eyes/tool`:

```
python -m navi_dataset verify-export EXPORT...
python -m navi_dataset report [--out report.json] EXPORT...
python -m navi_dataset init-groups --out leakage_groups.json EXPORT...
python -m navi_dataset build --groups leakage_groups.json --out DATASET [--seed N] [--sealed-test F] EXPORT...
python -m navi_dataset verify-dataset DATASET
python -m navi_dataset seal-test --dataset DATASET --name NOMBRE --out sealed_test.json
python -m unittest discover -s navi_dataset/tests -t .
```

El builder valida manifest y hashes, rechaza v1, esquema distinto,
`feature_manifest_hash` distinto del de `docs/FUSION_FEATURE_MANIFEST.json`,
mezclas de extractor/protocolos/modelos (los modelos solo con
`--allow-mixed-model-versions`, que queda registrado) y sesiones duplicadas.
`--require-extractor-sha256` exige una huella concreta. No hay migraciones.

**Fila:**

```
{dataset_schema, row_id, input[308], target[6], sample_weight, split, cv_fold, meta{…}}
input  = features[0:133] + availability_masks[133:266] + component_status_masks[266:308]
target = [object_relevance, object_urgency, environment_relevance,
          environment_urgency, navigation_relevance, navigation_urgency] ∈ [0,1]
meta   = session_pseudonym, record_id, decision_relative_us, segment_id,
         segment_record_count, segment_origin, segment_events[{at_relative_us,
         label}], scenario_id, leakage_group_id, target_method,
         annotations[{annotation_id, annotator, values[6], evidence_consulted}],
         ignored_annotations[{annotation_id, annotator, status, reason_code}],
         adjudication, export_manifest_sha256, extractor_sha256,
         feature_manifest_hash
```

`meta` nunca entra en `input`. `evidence_consulted` vive solo en
`meta.annotations[]` (y en el conteo descriptivo
`evidence_consulted_current_final` del reporte): no está en `input`, no es
target, no cambia el consenso, `sample_weight` ni el split. Cada fila se valida: 308 entradas finitas,
features en [0,1], máscaras y estados 0/1, máscara 0 ⇒ feature 0, un one-hot
por fuente, 6 targets finitos en [0,1], peso en (0,1].

## 4. Consenso (`navi_consensus_v2`) y adjudicación

Se usan las cabezas de cada cadena de revisión (bifurcaciones o revisiones de
otra persona se rechazan). Solo participan las cabezas **FINAL**:

- **Tercer anotador (cambio respecto de v1).** Con dos o más FINAL, una
  cabeza PENDING o EXCLUDED de otro anotador se **ignora**: no invalida el
  consenso y queda en `meta.ignored_annotations` (y en
  `ignored_non_final_heads` del reporte). En v1 cualquier cabeza PENDING o
  EXCLUDED sacaba el segmento.
- Menos de dos FINAL → no entra (PENDING si alguna cabeza está PENDING; si
  no, EXCLUDED si alguna está EXCLUDED; si no, INSUFFICIENT_ANNOTATORS).
- **N ≥ 2 FINAL.** Por target, `max − min` entre todas las FINAL. Todas
  iguales → `exact_agreement`. `max − min ≤ 0,25` en los seis targets →
  `mean_agreement`: promedio continuo de **todas** las FINAL por target, sin
  volver a redondear (0,50 y 0,75 → 0,625; 0,50/0,75/0,50 → 0,58333…). El
  límite 0,25 está incluido (con tolerancia 1e-9 para el binario).
- `max − min > 0,25` en cualquier target → solo entra con una adjudicación
  vigente que cite exactamente **todas** las FINAL: RESOLVED → `adjudicated`
  con sus seis valores; EXCLUDED → fuera; caducada o ausente →
  NEEDS_ADJUDICATION, fuera.

**Anotación EXCLUDED ≠ adjudicación EXCLUDED.** La primera es el juicio de
un anotador sobre el segmento (con ≥ 2 FINAL de otros, se ignora). La segunda
es la decisión formal de quien adjudica una discrepancia y siempre excluye el
segmento. Los valores individuales de cada FINAL quedan en
`meta.annotations[].values` para auditoría. Una adjudicación de quien anotó
el segmento (cualquier revisión, vigente o histórica, FINAL, PENDING o
EXCLUDED) debe declararse
`ANNOTATOR_EXCEPTION` (protocolo `navi_fusion_adjudication_v2`); si no
coincide, el build falla. Null nunca se convierte en 0; 0 es un juicio válido.

## 5. Pesos, grupos, split y test sellado

- **sample_weight** = 1 / registros del segmento (`inverse_segment_record_count_v1`).
- **leakage_group_id**: archivo explícito `navi_leakage_groups_v1`, revisado por
  una persona; ids `group_001` o `g_<hex>`. Falta una sesión → error. Nunca se
  usa session_id por defecto. `init-groups` crea una plantilla privada que une
  por la etiqueta del dispositivo; solo el id neutro pasa al dataset.
- **Split** (`navi_group_hash_split_v1`): grupos ordenados por
  SHA-256(`navi_split_v1:<seed>:<grupo>`); ~20 % TEST, ~20 % del resto
  VALIDATION, resto TRAIN; pliegues GroupKFold sobre TRAIN+VALIDATION. Se
  exigen ≥ 3 grupos; intersecciones → error. Ni filas ni etiquetas intervienen.
- **Test sellado** (`navi_sealed_test_v1`): `seal-test` congela los grupos de
  TEST de un dataset oficial con su `seal_sha256`. Con `--sealed-test`, esos
  grupos son siempre TEST, los nuevos nunca, y si falta uno sellado el build se
  rechaza. Editar el archivo invalida el sello. Los grupos TEST no deben usarse
  para elegir arquitectura ni hiperparámetros.

## 6. Manifest, reporte y tablas

`dataset_manifest.json`: esquema, builder, input_layout, targets,
feature_manifest_hash, extractor (versión, SHA-256, si coincide con el
repositorio), model_versions, protocolos, inputs (seudónimo + SHA-256 de cada
export manifest), counts, leakage_groups_sha256, consenso, sample_weight,
split + split_sha256, files {SHA-256}, `content_sha256` (todo salvo
build_info) y build_info (fecha UTC, Python). `.sha256` fija el archivo.

`quality_report.json` (`navi_dataset_quality_v1`, descriptivo): sesiones,
grupos, segmentos, registros, registros por segmento, segmentos por escenario,
anotaciones vigentes y revisiones por estado, estado de cada segmento,
targets por método, excepciones de adjudicación, distribución de los 6
targets, disponibilidad y frecuencia de los 7 estados por fuente, registros
descartados, acuerdo entre anotadores (pares, exacto, ±0,25, |A−B| medio) y
procedencia. Sin exportaciones dice «0 real samples». `tables/*.csv` deja
listas las tablas para gráficas futuras, incluida `agreement_rows.csv`
(formato largo para un alfa de Krippendorff posterior).

## 7. Build congelado por ronda de recolección

**Una ronda de recolección = un build y una procedencia congelados.** Durante
una misma ronda del piloto no se modifica nada que pueda cambiar la
distribución o el significado de las 308 entradas:

- `lib/services/fusion/fusion_feature_extractor.dart`, `fusion_schema.dart`,
  `fusion_timeline.dart` (si afecta la captura) y `fusion_trace_collector.dart`;
- `lib/config/detection_class_filter.dart` y `detection_config.dart`;
- el pipeline de YOLO (servicio, decodificador, puente LiteRT, Kotlin);
- Depth y SegFormer (preprocesado, resumen, servicio, puente, Kotlin);
- cualquier modelo `.tflite` de `assets/models/`;
- `docs/FUSION_FEATURE_MANIFEST.json` y cualquier configuración que altere
  las 308 entradas;
- `lib/services/research/research_provenance.dart` (huellas) y el protocolo de
  captura.

Procedimiento: antes de la ronda se compila **un** APK debug, se instala y se
anota su huella: `researchExtractorSha256` y `researchModelVersions` de
`lib/services/research/research_provenance.dart` en ese build (cada
exportación las lleva en su manifest como `extractor_sha256` y
`model_versions`). Toda la ronda se captura con ese APK. Si hay
que cambiar algo de la lista, se cierra la ronda y la siguiente empieza con
un build nuevo; sus exportaciones no se mezclan con las anteriores.

No hay un bloqueo automático en la app; la garantía está en el builder, que
sigue rechazando mezclas: distinto `extractor_sha256`/`extractor_version`,
`feature_manifest_hash`, esquema, protocolo de captura, de anotación o de
adjudicación, o `model_versions` (esto último solo con
`--allow-mixed-model-versions`, que queda registrado).
`--require-extractor-sha256 <huella de la ronda>` fija explícitamente el
build de la ronda. Cambios de UI, voz o navegación que no estén en la lista no
alteran las entradas, pero también conviene evitarlos durante una ronda.

Para el micro-piloto se usa **build debug + adb** (§1). La exportación desde
un build release no está implementada.

## 8. Frecuencia de captura (~1 Hz)

`ResearchController` muestrea con un `Timer.periodic` de 1 s y descarta una
muestra si la anterior fue hace menos de 900 ms (`minimumSampleGapUs`): el margen
absorbe la imprecisión del temporizador sin duplicar filas en el mismo segundo.
Con el mínimo anterior de 1 s, los ticks que llegaban unos ms antes se perdían y el
S24 FE capturaba 0,61 filas/s, con intervalos de 1 o 2 s (build `00a2bc5`). El
grabador de recortes de semáforo no toca ese temporizador; apagado, solo añade una
comprobación booleana por semáforo clasificado.

`python -m navi_dataset report EXPORT` incluye `capture_rate` por sesión:
`records`, `duration_s`, `records_per_second` y los intervalos entre filas
(`median`, `p95`, `max`, en ms).

**Procedimiento en el S24 FE** (antes de la primera ronda, sin anotar):

1. Con el APK congelado, grabador de semáforos apagado: Modo Investigación →
   botón «Prueba de frecuencia» (llena `prueba_frecuencia_NN` y 120 s) → crear la
   sesión → «Abrir cámara de investigación» → «Iniciar con temporizador», con el
   teléfono quieto en un pasillo → «Exportar todas las sesiones selladas».
2. El pipeline deja el resultado en `capture_rate.json`; también sirve
   `python -m navi_dataset report EXPORT`.
3. Para comparar con el comportamiento anterior a la Fase 1, repetir con un APK
   compilado desde el commit `dfa2392` (no hay datos previos con que comparar).
4. Aceptable: en ambas `records` ≥ 0,95 × `duration_s` (unas 114 filas en
   120 s), mediana del intervalo entre 1.000 y 1.050 ms, y p95 de la nueva
   como mucho 100 ms mayor que la anterior. Una diferencia mayor indica que el
   pipeline de cámara retrasa el temporizador.

Las sesiones `prueba_frecuencia_*` son de verificación técnica: no se anotan y el
pipeline las excluye del dataset.

**Estado de los datos:** la infraestructura está validada con TEST DATA
(fixtures sintéticas y la exportación golden de `test/fixtures`). Dataset real:
0 sesiones, 0 segmentos, 0 filas.
