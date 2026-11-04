# Auditoría de NAVI-EYES

Fecha: 2026-11-03. Rama `fase1-semaforo`, commit `1639f36`. Solo inspección: no se modificó código, modelos ni datos. Los únicos archivos creados son esta auditoría y las copias de las gráficas en `export_doc/`. No se muestran secretos.

---

## 1. Piloto del modelo de pesos

Fuente principal: `results/pilot_2026-11-02/metrics.json`. Fue generado el 2026-11-03T02:07:06Z con `tool/pilot_pipeline.py --single-annotator --allow-incomplete`, seed 20261030 y 2.000 réplicas de bootstrap.

Aviso del propio archivo: «PILOTO con 52 segmentos humanos: resultados exploratorios, no una estimación del rendimiento del modelo ni evidencia para desplegarlo. Modo de un solo anotador: el acuerdo entre anotadores NO se midió.»

| Dato | Valor |
|---|---|
| Segmentos humanos | 52 |
| Filas | 899 |
| Grupos de fuga | 5 |
| Validación | leave-one-group-out |
| Etiquetas | `label_source: human` |

Modelos comparados:

| Código | Modelo |
|---|---|
| B0 | media |
| B1 | mediana |
| B2 | Ridge con 175 máscaras y estados |
| B3 | Ridge con las 308 entradas |
| BH | heurística |

Alphas probados: 0,01 a 10.000. En los 5 pliegues se eligió α = 10.000 para B2 y B3 (`metrics.json` → `folds[].alpha_B2`, `folds[].alpha_B3`).

### 1a. MAE por target, con IC 95 %

El IC 95 % es bootstrap por grupo (`metrics.json` → `overall.<modelo>.mae` y `overall.<modelo>.ci95_group_bootstrap.mae`). Escala de 0 a 1.

| Target | B0 media | B1 mediana | B2 Ridge 175 | B3 Ridge 308 | BH heurística |
|---|---|---|---|---|---|
| object_relevance | 0,217 [0,153–0,270] | 0,197 [0,120–0,275] | 0,218 [0,164–0,271] | 0,217 [0,162–0,273] | 0,470 [0,365–0,605] |
| object_urgency | 0,221 [0,151–0,283] | 0,202 [0,120–0,288] | 0,222 [0,162–0,283] | 0,221 [0,160–0,285] | 0,548 [0,434–0,673] |
| environment_relevance | 0,159 [0,130–0,194] | 0,168 [0,135–0,203] | 0,157 [0,128–0,192] | 0,164 [0,135–0,197] | 0,200 [0,178–0,231] |
| environment_urgency | 0,163 [0,129–0,206] | 0,173 [0,141–0,208] | 0,161 [0,127–0,205] | 0,168 [0,133–0,209] | 0,373 [0,352–0,396] |
| navigation_relevance | 0,010 [0,006–0,018] | 0,005 [0,000–0,016] | 0,011 [0,006–0,019] | 0,010 [0,006–0,019] | 0,005 [0,000–0,016] |
| navigation_urgency | 0,000 [0,000–0,000] | 0,000 [0,000–0,000] | 0,000 [0,000–0,000] | 0,000 [0,000–0,000] | 0,000 [0,000–0,000] |
| **Media de los 6** | **0,128 [0,097–0,159]** | **0,124 [0,090–0,162]** | **0,128 [0,099–0,159]** | **0,130 [0,101–0,161]** | **0,266 [0,235–0,306]** |

RMSE medio (`overall.<modelo>.rmse_mean`): B0 0,153 · B1 0,168 · B2 0,155 · B3 0,158 · BH 0,318.

Lectura:
- B3 no supera a los baselines constantes; los intervalos se traslapan.
- BH tiene el mayor error.
- Los targets de navegación casi no varían en este piloto: es de interiores y no hubo GPS.

### 1b. Importancia por fuente de B3

`metrics.json` → `source_importance_B3`.

| Fuente | % media | Desviación entre pliegues (puntos %) |
|---|---:|---:|
| SegFormer | 25,1 | 4,6 |
| máscaras | 24,0 | 4,0 |
| YOLO | 22,9 | 1,2 |
| estados | 7,9 | 0,9 |
| objeto de referencia | 7,0 | 0,8 |
| color | 6,5 | 0,8 |
| edades | 4,3 | 0,8 |
| depth | 2,2 | 0,3 |
| GPS | 0,0 | 0,0 |
| navegación | 0,0 | 0,0 |

Disponibilidad de cada fuente: fracción de filas con dato válido (`metrics.json` → `source_availability`).

| Fuente | Disponibilidad |
|---|---:|
| yolo | 0,997 |
| segmentation | 0,794 |
| color | 0,434 |
| navigation | 0,073 |
| depth | 0,069 |
| gps | 0,000 |

### 1c. MAE medio por escenario, cuando es el grupo de prueba

`metrics.json` → `by_scenario`.

| Grupo | Escenarios | Segmentos | Filas | B0 | B1 | B2 | B3 | BH |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| group_001 | corredor_03, corredor_04 | 13 | 180 | 0,183 | 0,189 | 0,183 | 0,184 | 0,217 |
| group_002 | puerta_03, puerta_04 | 10 | 179 | 0,126 | 0,125 | 0,125 | 0,127 | 0,270 |
| group_003 | escaleras_03, escaleras_04 | 10 | 180 | 0,127 | 0,117 | 0,127 | 0,130 | 0,335 |
| group_007 | parqueadero_04, parqueadero_05 | 10 | 180 | 0,100 | 0,083 | 0,100 | 0,103 | 0,264 |
| group_008 | abierto_03, abierto_04 | 9 | 180 | 0,085 | 0,083 | 0,085 | 0,085 | 0,259 |

### 1d. Distribución de cada target

Conteo de segmentos por nivel (`results/pilot_2026-11-02/tables/target_distribution.csv` y `quality_report.json` → `target_distribution`). Total: 52 segmentos.

| Target | 0 | 0,25 | 0,5 | 0,75 | 1 |
|---|---:|---:|---:|---:|---:|
| object_relevance | 0 | 8 | 15 | 19 | 10 |
| object_urgency | 0 | 8 | 15 | 18 | 11 |
| environment_relevance | 3 | 23 | 22 | 4 | 0 |
| environment_urgency | 3 | 22 | 23 | 3 | 1 |
| navigation_relevance | 51 | 1 | 0 | 0 | 0 |
| navigation_urgency | 52 | 0 | 0 | 0 | 0 |

### 1e. Las 11 sesiones válidas

Fuentes:
- `quality_report.json` → `capture_rate` (duración y registros).
- `results/pilot_2026-11-02/predictions.csv` (sesión → escenario y grupo).
- `quality_report.json` → `segments_per_scenario` (segmentos).

| scenario_id | Grupo | Sesión | Duración (s) | Filas (registros) | Segmentos |
|---|---|---|---:|---:|---:|
| corredor_03 | group_001 | S71a3cebf181c3b20 | 90,0 | 90 | 9 |
| corredor_04 | group_001 | S4382c0283ce3b912 | 90,0 | 90 | 4 |
| puerta_03 | group_002 | S5d100866c8174a74 | 90,0 | 90 | 5 |
| puerta_04 | group_002 | S8bc7e1c7a9214622 | 90,0 | 89 | 5 |
| escaleras_03 | group_003 | S6db613068700bfe4 | 90,0 | 90 | 5 |
| escaleras_04 | group_003 | Sd7327800ba9f6fa2 | 90,0 | 90 | 5 |
| parqueadero_03 | group_007 | S731b7d965e463939 | 9,1 | 9 | 0 |
| parqueadero_04 | group_007 | S7e9f0f1359d7a854 | 90,0 | 90 | 5 |
| parqueadero_05 | group_007 | Sc9f66eb5eeb59f65 | 90,0 | 90 | 5 |
| abierto_03 | group_008 | S9a75a5d18375e58b | 90,0 | 90 | 4 |
| abierto_04 | group_008 | Se2633bb53d5aa2a8 | 90,0 | 90 | 5 |

Totales: 908 registros y 52 segmentos.
- 9 registros quedaron fuera de todo segmento (`quality_report.json` → `discarded_records.outside_any_segment`); son los de parqueadero_03.
- Registros por segmento: mínimo 7, máximo 45, media 17,3.
- parqueadero_03 aparece en `capture_rate` con 9 registros y sin segmentos. Su grupo se deduce del nombre del escenario (`pilot_work/leakage_groups.json`); en `predictions.csv` no tiene filas.

### 1f. Sesiones excluidas, calidad y frecuencia de captura

`results/pilot_2026-11-02/excluded_sessions.json` tiene 14 entradas sobre 13 escenarios; `prueba_frecuencia_04` aparece dos veces.

| scenario_id | Motivo |
|---|---|
| corredor_01, corredor_02, puerta_01, puerta_02, escaleras_01, escaleras_02, abierto_01, abierto_02, parqueadero_01, parqueadero_02 | Build distinto al congelado: `app_build_id` 7d51f2445eca…, y distintas `model_versions` |
| prueba_frecuencia_02, prueba_frecuencia_04 | Prueba de frecuencia: solo cuenta para `capture_rate` |
| pilot_corridor_01 | Excluida del piloto: solo sirvió para practicar la anotación |

Resumen de `quality_report.json`:

| Campo | Valor |
|---|---|
| Sesiones | 11 |
| Grupos de fuga | 5 |
| Segmentos | 52 |
| Registros | 908 |
| Anotaciones vigentes | FINAL 52 · PENDING 0 · EXCLUDED 0 |
| Revisiones de anotación | 62 FINAL |
| Estado de los segmentos | SINGLE_ANNOTATOR 52; los demás estados en 0 |
| Origen de los segmentos | 29 propuestos y aceptados · 23 propuestos y editados |
| Marcadores de evento | vehículo 31 · giro 29 · obstáculo 11 · escalera 9 · puerta 9 · persona 1 |
| Evidencia consultada al anotar | sí en 1 · no en 51 |
| Acuerdo entre anotadores | 0 pares: no medido |

Estado de cada fuente por registro (`quality_report.json` → `status_frequency`):

| Fuente | Con dato | Vacía | Vencida | No ejecutada |
|---|---:|---:|---:|---:|
| yolo | 397 | 508 | 3 | 0 |
| color | 397 | 0 | 3 | 508 |
| depth | 64 | 0 | 843 | 1 |
| segmentation | 716 | 7 | 185 | 0 |
| gps | 0 | 0 | 0 | 908 |
| navigation | 72 | 0 | 836 | 0 |

En las columnas: «Con dato» = OK_DATA, «Vacía» = OK_EMPTY, «Vencida» = STALE, «No ejecutada» = NOT_RUN.

Frecuencia de captura:
- Sesiones válidas (`quality_report.json` → `capture_rate`): 0,989 a 1,000 registros/s. Intervalo: mediana ≈ 1.000 ms, p95 de 1.021 a 1.064 ms, máximo 1.886 ms (puerta_04).
- Pruebas de frecuencia (`results/pilot_2026-11-02/capture_rate.json`):
  - prueba_frecuencia_02 (build anterior): 55 registros en 90,0 s, 0,611 registros/s, mediana de 1.978 ms entre registros.
  - prueba_frecuencia_04 (corregida): 16 registros en 17,0 s, 0,944 registros/s, mediana de 1.000 ms.

### 1g. Gráficas copiadas

Origen: `results/pilot_2026-11-02/`. Copias en `export_doc/piloto/`:
- `mae_por_target_baselines.png`
- `distribucion_targets.png`
- `disponibilidad_fuentes.png`
- `importancia_por_fuente.png`
- `error_por_escenario.png`

---

## 2. Contrato del modelo de pesos

Fuentes: `docs/FUSION_FEATURE_MANIFEST.json` (esquema `navi_eyes_fusion` 2.0.0-draft1) y `docs/FUSION_FEATURE_DESIGN.md` §1, §4 y §5.

### 2a. Bloques 133 + 133 + 42 = 308

| Bloque | Índices | Qué es |
|---|---|---|
| F | 0–132 | 133 features float32 |
| M | 133–265 | 133 máscaras binarias de validez; M[i] ocupa 133+i. M = 0 significa «sin dato», que no es lo mismo que un 0 válido |
| S | 266–307 | 42 indicadores one-hot de estado: 6 fuentes × 7 estados |

Orden de las fuentes en S: yolo, color, depth, segmentation, gps, navigation. Rangos: YOLO 266–272, color 273–279, Depth 280–286, SegFormer 287–293, GPS 294–300, navegación 301–307.

Orden de los estados: NOT_RUN, UNAVAILABLE, ERROR, STALE, INVALID, OK_EMPTY, OK_DATA.

Grupos de F por fuente (conteo desde `features[].mask` y el prefijo del nombre en el manifiesto):

| Grupo | Máscara | Entradas | Contenido |
|---|---|---:|---|
| YOLO | Y | 45 | Conteo, confianza máxima y área máxima izquierda/frente/derecha por grupo de clases |
| Objeto de referencia | R | 14 | Grupo y posición del objeto principal, confianza |
| Color del objeto | C | 12 | One-hot de 12 colores (red … unknown) |
| Calidad del color | Cq + Cr | 4 | Confianza, proporción analizada, proporción dominante, margen |
| Depth | D + Dq | 4 | Profundidad izquierda/frente/derecha y contraste válido |
| SegFormer | S | 33 | Masa de 11 clases ADE20K × 3 regiones |
| GPS | Gflag + Ga + Gv | 3 | GPS utilizable, precisión, velocidad |
| Navegación | Nflag + Np + Nr | 13 | Destino, ruta y navegación activa (3), distancias y duración y desvío (4), dirección relativa one-hot (6) |
| Edades | Ay + Ad + As + Ag + An | 5 | Antigüedad de YOLO, Depth, SegFormer, GPS y navegación |
| **Total** | | **133** | |

Grupos de clases YOLO (`yolo_groups`, 8 grupos):
1. person
2. vehículos: car, motorcycle, bus, train, truck
3. micromovilidad: bicycle, skateboard, skis, snowboard
4. animales: bird, cat, dog, horse, sheep, cow, elephant, bear, zebra, giraffe
5. mobiliario y obstáculos: fire hydrant, parking meter, bench, chair, couch, potted plant, bed, dining table, toilet, microwave, oven, sink, refrigerator, toaster
6. objetos personales: backpack, umbrella, handbag, suitcase
7. stop sign
8. objetos cortantes: knife, scissors, baseball bat

Excluidas (`yolo_excluded`): airplane, tie, frisbee, kite, baseball glove, tennis racket y traffic light. El semáforo no está en las 308 entradas.

Constantes de vida útil (`constants`): YOLO 1,5 s · Depth 4 s · SegFormer 4 s · GPS 15 s · navegación 15 s.

### 2b. Los 6 targets y los niveles

Fuente: `docs/FUSION_ANNOTATION_PROTOCOL.md`, sección «Seis targets y escala oficial».

| Target | Qué evalúa |
|---|---|
| object_relevance | Utilidad de comunicar información sobre objetos para la tarea actual |
| object_urgency | Cuánto puede diferirse la comunicación sobre objetos sin perder utilidad |
| environment_relevance | Utilidad de comunicar estructura visual o del entorno |
| environment_urgency | Prioridad temporal de comunicar cambios o estructura del entorno |
| navigation_relevance | Utilidad de comunicar el contexto de orientación o ruta actual |
| navigation_urgency | Prioridad temporal de comunicar orientación o instrucción de ruta |

| Valor | Nivel |
|---:|---|
| 0,00 | ninguna |
| 0,25 | baja |
| 0,50 | media |
| 0,75 | alta |
| 1,00 | crítica |

No se permiten otros valores. Con dos anotadores, una diferencia ≤ 0,25 cuenta como acuerdo, y el target es el promedio. Si es mayor, el segmento pasa a NEEDS_ADJUDICATION.

### 2c. P0–P3, SafetyRules y HeuristicPolicy

Niveles (`docs/HEURISTIC_BASELINE.md`, `lib/services/hazard/hazard_alerts.dart`, `lib/services/hazard/hazard_scorer.dart`):

| Nivel | Significado | Ejemplos en el código |
|---|---|---|
| P0 | Peligro inmediato; interrumpe todo | Objeto justo al frente y muy cerca, bache, borde de andén, calzada a los pies |
| P1 | Prepararse; espera a lo que suena pero no se descarta | Persona, vehículo, bicicleta, animal u obstáculo grande en el camino; señal de pare |
| P2 | Informativo | Un grupo de peligro a la vista |
| P3 | Solo contexto | Muebles de interiores (`indoorObjects`): se narran solo si están en el camino y cerca |

`SafetyRules` (`lib/services/communication/announcement_policy.dart`, clase en la línea 167):
- Usa `AutomaticSpeech.evaluateSafety` con la escena de movilidad.
- Si hay alerta, produce un candidato protegido con `kind: hazard`.
- El P0 (`HazardAlertLevel.critical`) recibe prioridad `critical`.
- El P1 recibe prioridad `navigation` y `waitsForResponse`, así que no corta a Ethan mientras responde.
- Con un semáforo encendido a la vista, los vehículos no se avisan en P1 (`hazard_alerts.dart`, comentario en la línea 287).

`HeuristicPolicy` (`lib/services/communication/heuristic_policy.dart`):
- Trabaja después de SafetyRules (`evaluateAfterSafety`) y produce el semáforo y la narración.
- No cambia SafetyRules.

BH (`docs/HEURISTIC_BASELINE.md`) traduce P0–P3 a valores solo para comparar; nunca se usa como target. La tabla de traducción es un «juicio del equipo, sin calibrar»:

| Nivel | Relevancia | Urgencia |
|---|---:|---:|
| P0 | 1,00 | 1,00 |
| P1 | 0,75 | 0,75 |
| P2 | 0,50 | 0,25 |
| P3 | 0,25 | 0,00 |
| Nada | 0,00 | 0,00 |

Prioridades de voz (`lib/services/communication/announcement.dart`), de mayor a menor: critical, navigation (ruta y semáforo), response, information.

---

## 3. Clasificador de semáforos

Fuentes: `training/traffic_light/results/metricas.json`, `training/traffic_light/dataset_semaforos_colombia/metadatos.csv`, `docs/TRAFFIC_LIGHT_CURRENT_MODEL.md` y `training/traffic_light/README.md`.

### 3a. Matriz de confusión 6×6 y métricas por clase

`metricas.json` → `matriz`. Filas: clase real; columnas: clase predicha. Es la clase de mayor salida, sin umbral, sobre 989 recortes de 325 esquinas.

| Real \ Predicho | rojo | amarillo | verde | apagado | peatonal_rojo | peatonal_verde |
|---|---:|---:|---:|---:|---:|---:|
| rojo | 227 | 0 | 0 | 4 | 15 | 1 |
| amarillo | 0 | 102 | 0 | 0 | 0 | 0 |
| verde | 0 | 1 | 200 | 10 | 0 | 3 |
| apagado | 1 | 0 | 1 | 167 | 0 | 0 |
| peatonal_rojo | 6 | 0 | 0 | 0 | 142 | 0 |
| peatonal_verde | 0 | 1 | 3 | 1 | 1 | 103 |

`metricas.json` → `por_clase`:

| Clase | n | Precision | Recall | F1 |
|---|---:|---:|---:|---:|
| rojo | 247 | 0,970 | 0,919 | 0,944 |
| amarillo | 102 | 0,981 | 1,000 | 0,990 |
| verde | 214 | 0,980 | 0,935 | 0,957 |
| apagado | 169 | 0,918 | 0,988 | 0,952 |
| peatonal_rojo | 148 | 0,899 | 0,959 | 0,928 |
| peatonal_verde | 109 | 0,963 | 0,945 | 0,954 |

Métricas generales (`metricas.json`):

| Métrica | Valor |
|---|---|
| Accuracy | 0,9515; IC 95 % por esquina [0,9312–0,9694] |
| Macro-F1 | 0,9541 |
| Color correcto (peatonal o vehicular indistinto) | 0,9788 |
| Tasa de desconocido con umbral 0,4 | 0,0162 |
| Accuracy sin desconocidos | 0,9630 |
| Accuracy en entrenamiento | 0,9983 |
| Confusiones rojo↔verde | 2: un rojo dicho peatonal_verde (Cali) y un peatonal_verde dicho peatonal_rojo (Bogotá) |

Accuracy según la distancia de la foto de prueba a una esquina de entrenamiento:

| Distancia | n | Accuracy |
|---|---:|---:|
| < 30 m | 172 | 0,948 |
| 30–150 m | 322 | 0,966 |
| ≥ 150 m | 495 | 0,943 |

Los F1 con el umbral de 0,4 de la app están en `docs/TRAFFIC_LIGHT_CURRENT_MODEL.md` §5 y `training/traffic_light/results/app_model_test_split/`: rojo 0,946 · amarillo 0,990 · verde 0,957 · apagado 0,960 · peatonal_rojo 0,940 · peatonal_verde 0,953.

### 3b. Imágenes por clase y por ciudad

Conteo desde `metadatos.csv` (3.397 filas; 751 esquinas en entrenamiento y 325 en prueba).

| Clase | Entrenamiento | Prueba |
|---|---:|---:|
| rojo | 581 | 247 |
| amarillo | 257 | 102 |
| verde | 454 | 214 |
| apagado | 431 | 169 |
| peatonal_rojo | 375 | 148 |
| peatonal_verde | 310 | 109 |
| **Total** | **2.408** | **989** |

Por ciudad. La accuracy de prueba viene de `metricas.json` → `por_ciudad`.

| Ciudad | Entrenamiento | Prueba | Accuracy de prueba |
|---|---:|---:|---:|
| medellin | 749 | 355 | 0,952 |
| cali | 727 | 269 | 0,974 |
| bogota | 440 | 154 | 0,948 |
| barranquilla | 330 | 134 | 0,933 |
| cartagena | 124 | 64 | 0,891 |
| pereira | 26 | 3 | 1,000 |
| bucaramanga | 6 | 8 | 1,000 |
| manizales | 6 | 2 | 1,000 |

Con n = 2, 3 y 8, la accuracy de pereira, bucaramanga y manizales no es representativa.

### 3c. Las 395 features

Fuente: `docs/TRAFFIC_LIGHT_CURRENT_MODEL.md` §3. Se calculan sobre el recorte en HSV y en gris.

| Bloque | Entradas | Qué mide |
|---|---:|---|
| Resumen de la luz (HSV) | 35 | Puntaje saturación × brillo², con los tonos azules 0,52–0,85 llevados a 0. Del 0,5 % de píxeles con mayor puntaje: histograma de tono (24), altura (5), intensidad (2) y forma (4) |
| Luz por color en cuadrícula | 96 | Rojo, amarillo y verde en una cuadrícula de 4 × 8 (3 × 32) |
| Miniatura en gris | 72 | Recorte reducido a 6 × 12 |
| Orientación de bordes | 192 | 4 × 8 celdas × 6 direcciones |
| **Total** | **395** | |

La prueba `test/traffic_light_classifier_test.dart` verifica con 12 recortes que Python y Dart coinciden a ±1e-3.

### 3d. Hiperparámetros

Fuentes: `docs/TRAFFIC_LIGHT_CURRENT_MODEL.md` §2 y `training/traffic_light/README.md`.

| Parámetro | Valor |
|---|---|
| Arquitectura | 5 redes independientes: 395 → 48 ocultas (sigmoide) → 6 salidas (sigmoide); unos 96.500 pesos |
| Predicción | Promedio de las 5 redes y del recorte con su espejo horizontal |
| Entrenamiento | Descenso de gradiente observación por observación, error cuadrático |
| Épocas | 60 |
| Tasa de aprendizaje | 0,02 |
| Inicialización | Pesos uniformes en [-1, 1], sesgos en 0 |
| Normalización | z-score con la media y la desviación del entrenamiento aumentado |
| Aumento de datos | Cada foto 8 veces: original, espejo y 6 variaciones con recorte corrido hasta 10 %, espejo al azar, brillo 0,75–1,25 y contraste 0,8–1,2 |
| Semillas | `RandomState(0)` para el aumento; `random.seed(1..5)` para cada red |
| Umbral en la app | Si la mayor salida es < 0,4, el resultado es desconocido |
| Reproducibilidad | `reproduce.py` obtiene pesos idénticos bit a bit (`results/reproduction_check/weight_comparison.json`) |

### 3e. Suavizado temporal y aviso al usuario

Fuente: `lib/services/traffic_light/traffic_light_announcer.dart` (`TrafficLightAnnouncerConfig`, `TrafficLightTracker`, `TrafficLightAnnouncer`).

| Regla | Valor |
|---|---|
| Observaciones iguales antes de anunciar | 2 seguidas (unos 0,9 s con YOLO cada 450 ms) |
| Repetición si no cambia | cada 20 s |
| Olvido | sin semáforo encendido durante 6 s, el siguiente se anuncia aunque tenga el mismo color |
| Tolerancia a cuadros perdidos | 1,5 s sin semáforo no reinicia la racha |
| Selección | El peatonal encendido tiene prioridad sobre el de carros; entre varios, el del frente y el más grande |
| Conflicto | Rojo y verde del mismo tipo a la vez: Ethan pide esperar |

Detección previa (`lib/config/detection_config.dart`):
- Umbral de YOLO para semáforos: 0,4.
- Zoom en las dos zonas superiores cada 2 inferencias.

Cómo se avisa al usuario:
- **Voz de Ethan**, con prioridad `navigation` y tipo `trafficLight`. Por ejemplo: «Semáforo peatonal en rojo al frente. Espera, todavía no es tu turno de cruzar.» o «… Es tu turno de cruzar: hazlo con precaución, escucha el tráfico, atento a los carros que giran, y usa tu bastón.»
- **Vehículos cerca:** la frase añade «Ojo: aún veo vehículos cerca.» con el verde, o «Veo vehículos en la vía.» con los demás estados.
- **Vibración:** `heavyImpact` con el rojo y `mediumImpact` con los demás (`lib/services/hazard/automatic_speech.dart`, `hapticFor`).
- **Pantalla:** el texto completo aparece como subtítulo.
- **Interrupciones:** un cambio de color corta el anuncio anterior.

### 3f. Gráficas copiadas

Origen: `training/traffic_light/results/`. Copias en `export_doc/semaforos/`:
- `matriz_confusion.png`
- `f1_por_clase.png`
- `curvas_aprendizaje.png`

---

## 4. Aplicativo

### 4a. Flutter, Dart y paquetes

Versiones según `flutter --version`: Flutter 3.47.8 (stable, 2026-10-22) y Dart 3.13.7. SDK en `pubspec.yaml`: `^3.11.4`.

Paquetes (versión resuelta en `pubspec.lock`):

| Uso | Paquete | Versión |
|---|---|---|
| Cámara | camera | 0.12.0+2 |
| Voz del teléfono (TTS) | flutter_tts | 4.2.5 |
| Reconocimiento de voz (STT) | speech_to_text | 7.5.0 |
| Detector del nombre «Ethan» | navi_wake_word (paquete local, Vosk `vosk-android` 0.3.75) | local |
| Reproducción del audio de Google Cloud TTS | audioplayers | 6.8.1 |
| GPS | geolocator | 14.1.1 |
| Mapas | google_maps_flutter | 2.19.0 |
| OCR | google_mlkit_text_recognition | 0.17.1 |
| Preferencias | shared_preferences | 2.5.6 |
| Huellas SHA-256 | crypto | 3.0.7 |
| Inferencia de los modelos | LiteRT nativo `com.google.ai.edge.litert:litert:2.1.5` (`android/app/build.gradle.kts`) | 2.1.5 |
| Vibración | No hay paquete. Se usa `HapticFeedback` de Flutter | — |

### 4b. Modelos integrados

| Modelo | Archivo | Tamaño | Entrada | Uso |
|---|---|---:|---|---|
| YOLO26n (COCO, 80 clases), cuantizado w8a32 | `assets/models/yolo26n_w8a32.tflite` | 2.875.553 B | 640 × 640 (`detection_config.dart`) | Objetos y cajas de semáforo; umbral 0,5 (semáforo 0,4) |
| Depth Anything V2 Small, wi8 afp32 | `assets/models/depth_anything_v2_small_wi8_afp32.tflite` | 27.733.680 B | FLOAT32 [1,3,518,686] NCHW (`docs/DEPTH_INTEGRATION.md`) | Profundidad relativa izquierda/frente/derecha |
| SegFormer B0 ADE20K, float | `assets/models/segformer_b0_ade20k_float.tflite` | 15.113.532 B | FLOAT32 [1,512,512,3] NHWC (`docs/SEGFORMER_INTEGRATION.md`) | Suelo, paredes y otras 11 clases por región |
| Clasificador de semáforos propio | `assets/models/semaforo_colombia.json` | 1.929.948 B | Recorte → 395 features | 6 estados del semáforo |
| ML Kit Text Recognition | paquete `google_mlkit_text_recognition` | — | Cuadro de la cámara | Leer texto (OCR) |
| Vosk small-es 0.42 | asset `vosk-es` del paquete `navi_wake_word` | NO ENCONTRADO (tamaño no medido) | Audio de 16 kHz | Detectar «Ethan», «cállate», «para» |
| Gemini (en la nube) | `gemini-3.5-flash-lite` por defecto (`lib/config/gemini_config.dart`) | — | Texto | Conversación de Ethan |

Las huellas SHA-256 de los modelos están en `docs/PILOT_FROZEN_BUILD.md`.

### 4c. Latencias medidas en el S24 FE

| Modelo | Medida | Fuente |
|---|---|---|
| YOLO26n | LiteRT 151–1.218 ms; total 337–1.743 ms; unos 1,25 inferencias/s | logcat del 2026-11-03 02:44, teléfono caliente. No está guardado en el repo |
| SegFormer B0 | LiteRT 919–5.697 ms; total 1.388–7.657 ms | Mismo logcat |
| SegFormer B0 | ~311 ms en una prueba aislada | `docs/SEGFORMER_INTEGRATION.md` §Limitaciones |
| Depth Anything V2 | LiteRT 6.632–12.786 ms; total 7.426–13.622 ms | Mismo logcat |
| Depth Anything V2 | ~1.679 ms aislado; 4.155–4.442 ms en la app | `docs/DEPTH_INTEGRATION.md` |
| Depth Anything V2 | 3 a 5,7 s durante el piloto | Memoria del proyecto, no en el repo |

Falta una medición sistemática por modelo (varias sesiones, en frío y en caliente): NO ENCONTRADO. Se buscó en `docs/` y `results/`.

### 4d. Servicio de rutas

`lib/services/navigation/routing_service.dart` (`createDefaultRoutingService`):
- Usa Google Routes (`https://routes.googleapis.com/directions/v2`, `travelMode: WALK`) si hay clave de Routes configurada.
- Si no la hay, usa un proxy propio.
- En `secrets.json` hay una clave de Routes configurada (no se muestra), así que el build actual usa Google Routes.

Otros servicios:
- Búsqueda de lugares: Google Places (`places.googleapis.com/v1/places`) y Geocoding.
- Mapa: Google Maps.

Inconsistencia que conviene revisar:
- `docs/OPENROUTESERVICE_PROXY.md` dice que Google Routes se reemplazó por OpenRouteService (OSM).
- `docs/GOOGLE_ROUTES_PROXY.md` está marcado como «descartado y no desplegado».
- Pero el código prioriza Google Routes cuando hay clave.

### 4e. Comandos de voz y vibración

Intenciones de voz (`lib/services/voice/voice_commands.dart`, `enum VoiceIntent`):

| Área | Intenciones |
|---|---|
| Navegación | navigateTo, openNavigation, startNavigation, stopNavigation, remaining, repeat, muteGuidance, unmuteGuidance |
| Avisos y voz | muteAlerts, unmuteAlerts, hush, stopHandsFree, startHandsFree |
| Información | weather, time, date, whereAmI, enableLocation, whichScreen |
| Cámara y escena | openCamera, describe, findObject, trafficLight, readText, torchOn, torchOff |
| Interfaz | darkTheme, lightTheme, toggleTheme, back, home, help |
| Diálogo | yes, no, next, choose, cancel, chat, unknown |

Palabras del detector del nombre (`packages/navi_wake_word/.../WakeWordListener.kt`, `WAKE_GRAMMAR`): ethan, y tan, e tan, i tan, ita, oye ethan, hola ethan, ethan para, y tan para, cállate, silencio, basta, detente, para.

Vibración (todo con `HapticFeedback` de Flutter; no hay patrones de duración propios):

| Evento | Vibración | Fuente |
|---|---|---|
| Objeto en el camino, camino bloqueado, superficie cercana | heavyImpact | `automatic_speech.dart` → `hapticFor` |
| Desnivel o calzada en P0 | heavyImpact | `automatic_speech.dart` → `hapticFor` |
| Semáforo en rojo | heavyImpact | `automatic_speech.dart` → `hapticFor` |
| Otros avisos | mediumImpact | `automatic_speech.dart` → `hapticFor` |
| Ethan empieza a escuchar | mediumImpact | `voice_assistant.dart` |
| Ethan oyó su nombre | lightImpact | `voice_assistant.dart` |
| Botones del Modo Investigación | light, heavy, selectionClick | `research_screen.dart` |

### 4f. Estructura de `lib/` y clases principales

| Carpeta | Contenido |
|---|---|
| `lib/app/` | Arranque y órdenes de voz de la app |
| `lib/config/` | Configuración: detección, Google Maps, Gemini |
| `lib/localization/`, `lib/theme/` | Textos y tema visual |
| `lib/models/` | Modelos de datos (objetos detectados, observaciones) |
| `lib/screens/` | Pantallas |
| `lib/widgets/` | Componentes de interfaz |
| `lib/services/` | analysis, camera, color, communication, depth, detection, fusion, hazard, location, mobility, navigation, ocr, perception, research, segmentation, system, traffic_light, voice, weather |

Pantallas en `lib/screens/`: inicio, Explorar entorno (cámara), entorno, navegación, mapa, estado de ubicación, Modo Investigación, anotación, Modo técnico y splash.

| Clase | Archivo | Responsabilidad |
|---|---|---|
| CameraService | `lib/services/camera/camera_service.dart` | Abre la cámara, entrega cuadros y maneja la linterna |
| ObjectDetectionService | `lib/services/detection/object_detection_service.dart` | Ejecuta YOLO26n y el zoom de semáforos |
| AnalysisCoordinator | `lib/services/analysis/analysis_coordinator.dart` | Programa Depth y SegFormer sobre los cuadros |
| PerceptionEngine | `lib/services/perception/perception_engine.dart` | Une cámara, detección, análisis y semáforo en una escena |
| TrafficLightClassifier | `lib/services/traffic_light/traffic_light_classifier.dart` | Calcula las 395 features y ejecuta las 5 redes |
| TrafficLightTracker / TrafficLightAnnouncer | `lib/services/traffic_light/traffic_light_announcer.dart` | Estabilidad y frase del semáforo |
| SafetyRules | `lib/services/communication/announcement_policy.dart` | Avisos de peligro P0 y P1 protegidos |
| HeuristicPolicy | `lib/services/communication/heuristic_policy.dart` | Semáforo y narración después de SafetyRules |
| SpeechArbiter | `lib/services/communication/speech_arbiter.dart` | Decide qué se dice, cuándo y quién interrumpe |
| VoiceAssistant | `lib/services/voice/voice_assistant.dart` | Ethan: escucha, entiende, responde y habla |
| FusionFeatureExtractor | `lib/services/fusion/fusion_feature_extractor.dart` | Construye las 308 entradas del modelo de pesos |
| ResearchController | `lib/services/research/research_controller.dart` | Grabación del Modo Investigación para el piloto |
| NavigationCoordinator | `lib/services/navigation/navigation_coordinator.dart` | Ruta, GPS e indicaciones |

### 4g. Pruebas

Las tres suites se corrieron el 2026-11-03 sobre el commit `1639f36`.

| Suite | Comando | Resultado |
|---|---|---|
| Dart | `flutter test` | **942 pruebas, todas pasan** |
| Python, pipeline del piloto | `cd tool && py -3.10 -m unittest discover -s navi_dataset/tests -t .` | **122 pruebas, OK** |
| Python, semáforo | `cd training/traffic_light && py -3.10 -m unittest tests.test_evaluate` | **5 pruebas, OK** |

Total: 942 Dart + 127 Python = 1.069 pruebas.

`pytest` no está instalado. Las pruebas de Python usan unittest.

---

## 5. Capturas de pantalla

En el repo no hay capturas de pantalla de la app. Se buscó en las imágenes rastreadas por git. Solo hay:
- íconos en `assets/icon/`;
- 12 recortes de prueba en `test/fixtures/semaforo/`;
- las gráficas de `training/traffic_light/results/`.

Capturas que conviene tomar en el S24 FE (sin ubicaciones exactas, destinos ni datos personales):
1. Pantalla de inicio.
2. Explorar entorno con cajas de YOLO y el panel de alertas.
3. Semáforo detectado con el subtítulo completo de Ethan.
4. Semáforo con vehículos cerca: la frase «Ojo: aún veo vehículos cerca».
5. Hoja «Resumen del entorno».
6. Botón de linterna después de las 6 p. m.
7. Navegación con la siguiente maniobra.
8. Mapa para acompañantes.
9. Estado de ubicación.
10. Modo Investigación durante una grabación.
11. Anotación posterior de un segmento, con la guía de los seis targets.
12. Modo técnico: versión del build y la opción «Guardar recortes de semáforo».
