# Protocolo de investigación y anotación humana

Fecha: 17 de octubre de 2026. `protocol_version = navi_fusion_human_5level_v1`.
Captura: `navi_research_capture_v1`. Features: `navi_eyes_fusion`, versión
`2.0.0-draft1`, **133 + 133 + 42 = 308 entradas sin cambios**.

Esta política aprobada sustituye la escala provisional 0/1/2 y la regla de
«urgencia no aplicable si relevancia=0» del diseño inicial. Tampoco se adopta
su propuesta de 12 logits: no se entrena ni define una red en esta fase.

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
protocol_version: navi_fusion_human_5level_v1
status: PENDING | EXCLUDED | FINAL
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
