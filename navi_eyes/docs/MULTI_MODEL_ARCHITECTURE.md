# Arquitectura multimodelo y contrato de fusión de NAVI-EYES

## 1. Alcance y principios

Este documento define contratos conceptuales para incorporar componentes de
análisis sin acoplarlos al detector general concreto. No integra
modelos, GPS, OCR, voz ni vibración, y no prescribe todavía una tecnología para
el detector especializado.

Principios:

- YOLO26n preentrenado es el detector general seleccionado. EfficientDet-Lite0
  fue el baseline anterior y permanece recuperable en Git.
- La UI consume resultados coordinados, no servicios de modelos concretos.
- Todos los componentes comparten el mismo identificador y tiempo de captura
  para poder fusionar resultados coherentes.
- Las coordenadas espaciales se normalizan al frame orientado: origen arriba a
  la izquierda, `x` hacia la derecha, `y` hacia abajo y valores en `[0, 1]`.
- Las listas variables se resumen antes de llegar al modelo de fusión.
- Todo contrato persistente y todo vector numérico lleva versión de esquema.
- Ausencia, error, dato obsoleto y valor numérico cero son estados distintos.
- Los cambios futuros, incluido OCR, se incorporan mediante una nueva versión
  del esquema; no se cambia silenciosamente el significado de un índice.

## 2. Flujo conceptual

```text
FrameSource / CameraService
          |
          v
FrameData + SharedPreprocessor
          |
          v
AnalysisCoordinator / Scheduler
   |          |           |           |          |
   v          v           v           v          v
General   Obstacle    Free-space   Traffic     Navigation
detector  detector    analyzer     light       context
   |          |           |           |          |
   +----------+-----------+-----------+----------+
                          |
                          v
                 ComponentResult<T>
                          |
                          v
                FusionFeatureExtractor
                          |
                          v
          NormalizedFeatureVector (181 valores)
                    |             |
                    v             v
              FusionModel    FeatureRecorder
                    |
                    v
             PrioritizationEngine
```

`SharedPreprocessor` aparece como responsabilidad arquitectónica futura, no
como contrato obligatorio de esta fase. Su finalidad sería evitar que cada
modelo repita rotación, conversión de color y escalado.

## 3. Contratos

Los tipos se expresan con nomenclatura Dart, pero son especificaciones y no
implementaciones actuales.

### 3.1 `FrameData`

**Responsabilidad.** Representar de forma inmutable una captura y su geometría,
independientemente de la UI y de un modelo concreto.

| Campo | Tipo conceptual | Regla |
|---|---|---|
| `schemaVersion` | `int` | Comienza en `1` |
| `frameId` | `int` o `String` | Único durante la sesión |
| `sessionId` | `String` | Seudónimo; no contiene identidad personal |
| `capturedAtUtc` | `DateTime` | Tiempo de pared UTC de la captura |
| `capturedAtMonotonicUs` | `int` | Reloj monotónico para edad y latencia |
| `width`, `height` | `int` | Dimensiones del frame original |
| `rotationDegrees` | `int` | Uno de `0`, `90`, `180`, `270` |
| `pixelFormat` | `PixelFormat` | Por ejemplo, YUV420 o RGB888 |
| `planes` o `bufferHandle` | `FrameBuffer` | Vista/handle con ciclo de vida controlado |
| `cameraId` | `String?` | Opcional; no se usa como feature del modelo |
| `lensDirection` | `LensDirection` | Trasera/frontal/externa |
| `metadata` | `Map<String, num>` | Solo claves registradas por versión |

Lo produce la fuente de frames, inicialmente la capa que adapte
`CameraService`. Lo consumen el coordinador, preprocesadores y componentes de
visión. Un frame sin buffer o dimensiones válidas se rechaza: no se representa
como imagen vacía. Metadatos opcionales ausentes permanecen `null` y nunca se
convierten implícitamente en cero.

El buffer debe tener propiedad y vencimiento explícitos. Ningún componente
puede conservarlo después de que el coordinador cierre el ciclo del frame.

### 3.2 `AnalysisComponent<I, O>`

**Responsabilidad.** Contrato de ciclo de vida y ejecución para cualquier
analizador, sea TFLite, algorítmico o procedente de sensores.

```dart
abstract interface class AnalysisComponent<I, O> {
  String get componentId;
  String get componentVersion;
  int get outputSchemaVersion;
  ComponentCapabilities get capabilities;
  Future<void> initialize(ExecutionProfile profile);
  Future<ComponentResult<O>> analyze(I input, AnalysisContext context);
  Future<void> close();
}
```

`ComponentCapabilities` declara tipo de entrada, si requiere imagen, formatos,
resolución, aceleradores opcionales, posibilidad de cancelación y estimación de
costo **configurada**, no fingida como medición. `AnalysisContext` contiene el
perfil, deadline, token de cancelación e ID del ciclo.

Lo implementa cada adaptador: detector general, detector de obstáculos,
analizador de espacio, semáforo o navegación. Lo consume exclusivamente el
coordinador. El contrato devuelve un `ComponentResult` también ante ausencia,
timeout o error; no sustituye esos estados por una lista vacía.

### 3.3 `ComponentResult<T>`

**Responsabilidad.** Envolver una salida con procedencia, tiempo, calidad y
estado uniforme.

| Campo | Tipo | Regla |
|---|---|---|
| `schemaVersion` | `int` | Versión del envoltorio |
| `componentId` | `String` | Identidad estable del productor |
| `componentVersion` | `String` | Versión de implementación/modelo |
| `outputSchemaVersion` | `int` | Versión de `T` |
| `frameId` | `String/int?` | `null` para una fuente no visual |
| `cycleId` | `String/int` | Une fuentes en un ciclo de fusión |
| `capturedAtUtc` | `DateTime` | Tiempo de la evidencia, no de entrega |
| `capturedAtMonotonicUs` | `int` | Base para calcular antigüedad |
| `completedAtMonotonicUs` | `int` | Fin del análisis |
| `status` | `ResultStatus` | `ok`, `unavailable`, `skipped`, `timeout`, `error`, `stale` |
| `data` | `T?` | Solo obligatorio cuando `status == ok` |
| `quality` | `double?` | `[0,1]`, con semántica definida por el productor |
| `metrics` | `ComponentMetrics` | Latencia y datos de ejecución medidos |
| `errorCode` | `String?` | Código estable, sin datos sensibles |

Lo produce cada `AnalysisComponent`; lo consumen coordinador, extractor,
diagnóstico y registrador. La antigüedad se calcula en el momento de la fusión:
`fusionMonotonicUs - capturedAtMonotonicUs`; no debe derivarse de `DateTime`.
Un resultado `ok` con cero observaciones significa “analizó y no encontró”. Un
resultado `unavailable/error/timeout` produce máscara cero.

### 3.4 `SpatialObservation`

**Responsabilidad.** Representar una observación espacial normalizada común a
detectores, sin exponer el tensor de un modelo concreto.

| Campo | Tipo | Regla |
|---|---|---|
| `schemaVersion` | `int` | Inicialmente `1` |
| `observationId` | `String` | Único dentro del resultado |
| `sourceComponentId` | `String` | Procedencia |
| `semanticId` | `String` | ID estable, no texto traducido |
| `displayLabel` | `String?` | Solo UI; no se usa como feature |
| `confidence` | `double` | `[0,1]` |
| `boundingBox` | `NormalizedRect` | `left, top, right, bottom` en `[0,1]` |
| `centerX`, `centerY` | `double` | `[0,1]` |
| `relativeArea` | `double` | `[0,1]` |
| `horizontalRegion` | `SpatialRegion` | izquierda/frente/derecha |
| `distanceMeters` | `double?` | Solo si existe una fuente válida |
| `distanceConfidence` | `double?` | Requerida si existe distancia |
| `capturedAtMonotonicUs` | `int` | Tiempo de la evidencia |
| `attributes` | `Map<String, double>` | Claves numéricas registradas por esquema |

La produce un detector/adaptador y la consume el extractor. La ausencia de
distancia no se representa con `0 m`, sino con `null` y una futura máscara si se
incorpora al vector. Las colecciones de observaciones pueden ser variables
dentro de `ComponentResult`, pero nunca se pasan directamente al modelo de
fusión.

### 3.5 `NormalizedFeatureVector`

**Responsabilidad.** Entrada numérica estable del modelo de fusión.

| Campo | Tipo | Regla |
|---|---|---|
| `schemaId` | `String` | `navi_eyes_fusion_features` |
| `schemaVersion` | `int` | Diseño inicial: `1` |
| `cycleId` | `String/int` | Trazabilidad |
| `generatedAtUtc` | `DateTime` | Auditoría |
| `generatedAtMonotonicUs` | `int` | Cálculo temporal |
| `values` | `Float32List` | Longitud exacta `181` |
| `sourceVersions` | `Map<String,String>` | No entra al modelo, sí al dataset |
| `validationFlags` | `Set<String>` | Fuera del vector; control de calidad |

Lo produce `FusionFeatureExtractor`; lo consumen el futuro modelo de fusión y
`FeatureRecorder`. Si la longitud, versión, rango o finitud no son válidos, el
vector se rechaza. No se trunca ni rellena automáticamente entre versiones.

### 3.6 `AnalysisCoordinator`

**Responsabilidad.** Crear ciclos coherentes, aplicar backpressure, elegir qué
componentes ejecutar y respetar el presupuesto del perfil.

Campos conceptuales:

- `components: Map<String, AnalysisComponent>`.
- `profile: ExecutionProfile` y `profileVersion: int`.
- `scheduler: ComponentScheduler`.
- `frameSource` y, posteriormente, `sharedPreprocessor`.
- `cycleId`, `lastRunByComponent` y deadlines.
- límites de concurrencia, CPU, memoria y antigüedad.
- política de degradación térmica y por errores.

Lo configura la capa de aplicación; consume frames y fuentes de contexto;
produce un conjunto de `ComponentResult` alineado. Un componente omitido por
presupuesto genera `status=skipped`; uno no configurado genera
`status=unavailable`. El coordinador no interpreta clases ni construye el
vector: eso corresponde al extractor.

### 3.7 `FusionFeatureExtractor`

**Responsabilidad.** Convertir resultados heterogéneos en los 181 valores del
esquema y validar sus rangos.

Campos conceptuales:

- `featureSchema` con nombre, versión, offsets, rangos y normalizadores.
- taxonomías versionadas para objetos generales y obstáculos.
- escalas de normalización configuradas y congeladas por versión.
- `maximumSignalAge` por componente.
- reglas deterministas de agregación y desempate.

Lo consume el coordinador después de cada ciclo. Produce
`NormalizedFeatureVector`. Para un componente disponible sin detecciones,
mantiene `availability=1` y valores de presencia/conteo en cero. Para un
componente ausente utiliza `availability=0` y relleno numérico canónico en
cero. La máscara es la que otorga significado al relleno.

### 3.8 `FeatureRecorder`

**Responsabilidad.** Persistir ejemplos reproducibles para construir un futuro
dataset, sin formar parte de la ruta crítica de inferencia.

Campos/configuración conceptuales:

- `recorderSchemaVersion`.
- ID seudónimo de sesión y secuencia de muestra.
- `NormalizedFeatureVector` completo.
- versiones de app, componentes, modelos, perfil y esquema.
- timestamps UTC y monotónico relativo a sesión.
- objetivo/anotación inicialmente `null` y procedencia posterior de la etiqueta.
- contexto de calidad: estado, latencias, antigüedades y flags.
- consentimiento, política de retención y estado de anonimización.

El registrador consume copias del vector y metadatos en una cola acotada. Debe
escribir por lotes fuera del hilo de UI, usar formato versionado y operaciones
atómicas, y descartar de manera observable cuando alcance su presupuesto. No
debe guardar imágenes, ubicación precisa ni identificadores de dispositivo por
defecto. Cualquier captura de evidencia adicional requiere consentimiento y
una política independiente.

Los datos ausentes se conservan mediante máscaras y `status`; no se imputan al
registrar. La imputación, si se adopta, pertenece al pipeline de entrenamiento
y queda documentada con su versión.

## 4. Vector numérico fijo v1

### 4.1 Convenciones

- Dimensión total: **181 `float32`**.
- La mayoría de variables se limita a `[0,1]`.
- `bearing_sin` y `bearing_cos` usan `[-1,1]` para evitar la discontinuidad
  angular de 359° a 0°.
- Conteos y distancias se normalizan con constantes de saturación que deben
  definirse usando datos de desarrollo y congelarse en el esquema. Hasta
  entonces son parámetros abiertos, no cifras medidas.
- `age_norm = min(age / maxAgeDelComponente, 1)`. Solo se interpreta si su
  máscara principal vale `1`.
- Todo valor no finito invalida la fila.
- Los IDs de grupo y sus asignaciones se versionan; una categoría nunca cambia
  de grupo silenciosamente.

### 4.2 Resumen de offsets

| Rango inclusivo | Longitud | Bloque |
|---|---:|---|
| `0..73` | 74 | Detector general |
| `74..129` | 56 | Detector especializado de obstáculos |
| `130..145` | 16 | Paredes / espacio transitable |
| `146..161` | 16 | Semáforo y estado |
| `162..180` | 19 | GPS / navegación |
| **Total** | **181** | Esquema v1 |

### 4.3 Detector general: 74 valores

Cabecera:

| Índice | Feature |
|---:|---|
| 0 | `general_available` |
| 1 | `general_age_norm` |

Se definen ocho grupos semánticos versionados:

1. `person`.
2. `road_vehicle` (automóvil, motocicleta, bus, camión, tren).
3. `micro_mobility` (bicicleta, patineta y equivalentes COCO).
4. `traffic_control` (semáforo y señal de pare; no sustituye al analizador de
   estado del semáforo).
5. `animal`.
6. `large_static_object` (banca, silla, sofá, maceta y equivalentes).
7. `carried_or_small_object` (maleta, mochila, paraguas y similares).
8. `other_coco`.

Cada grupo ocupa nueve posiciones, desde `base = 2 + groupIndex * 9`:

| Desplazamiento | Feature | Justificación |
|---:|---|---|
| +0 | `presence` | Separa ausencia de detección de confidencias pequeñas |
| +1 | `max_confidence` | Evidencia más fuerte del grupo |
| +2 | `count_norm` | Distingue un objeto de una escena congestionada |
| +3 | `max_relative_area` | Proxy visual de cercanía/importancia, no distancia real |
| +4 | `representative_center_x` | Localización del objeto más relevante |
| +5 | `representative_center_y` | Posición vertical y contexto geométrico |
| +6 | `left_max_confidence` | Riesgo/evidencia por corredor izquierdo |
| +7 | `center_max_confidence` | Evidencia frente al usuario |
| +8 | `right_max_confidence` | Riesgo/evidencia por corredor derecho |

La observación representativa es la de mayor `confidence * relativeArea`; el
desempate usa confianza y luego `observationId`, para garantizar determinismo.
Esta fórmula es una hipótesis inicial y debe evaluarse antes de congelar el
dataset.

### 4.4 Detector de obstáculos: 56 valores

| Índice | Feature |
|---:|---|
| 74 | `obstacle_available` |
| 75 | `obstacle_age_norm` |

Clases candidatas iniciales, en orden estable: `hueco`, `escalon`, `bordillo`,
`poste`, `bolardo`, `rama_baja`.

Cada clase ocupa nueve posiciones desde `base = 76 + classIndex * 9`, con el
mismo resumen del detector general: presencia, confianza máxima, conteo
normalizado, área máxima, centro representativo X/Y y confianza máxima por
izquierda/frente/derecha.

No se afirma que estas seis clases sean definitivas. Agregar, eliminar o
reinterpretar una clase exige una nueva versión del vector.

### 4.5 Paredes / espacio transitable: 16 valores

| Índice | Feature |
|---:|---|
| 130 | `environment_available` |
| 131 | `environment_age_norm` |
| 132 | `traversability_available` |
| 133 | `wall_analysis_available` |
| 134..136 | `free_probability_left/center/right` |
| 137..139 | `free_confidence_left/center/right` |
| 140..142 | `wall_occupancy_left/center/right` |
| 143..145 | `preferred_direction_left/center/right` one-hot |

La probabilidad de espacio libre y su confianza se separan: una estimación de
0 no equivale a falta de certeza. `wall_occupancy` resume la proporción del
corredor ocupada por pared. Si no existe análisis de paredes, sus valores se
rellenan con cero y `wall_analysis_available=0`.

### 4.6 Semáforo y estado: 16 valores

| Índice | Feature |
|---:|---|
| 146 | `traffic_light_available` |
| 147 | `traffic_light_age_norm` |
| 148 | `traffic_light_state_available` |
| 149 | `traffic_light_presence` |
| 150 | `traffic_light_max_confidence` |
| 151 | `traffic_light_count_norm` |
| 152 | `traffic_light_representative_x` |
| 153 | `traffic_light_representative_y` |
| 154 | `traffic_light_representative_area` |
| 155..158 | estado one-hot: `red/yellow/green/unknown` |
| 159 | `traffic_light_state_confidence` |
| 160 | `traffic_light_route_relevance_available` |
| 161 | `traffic_light_route_relevance` |

La presencia y el estado se separan porque detectar un semáforo no implica
reconocer correctamente su luz. La relevancia para la ruta solo se interpreta
cuando puede relacionarse con el contexto de navegación.

### 4.7 GPS / navegación: 19 valores

| Índice | Feature |
|---:|---|
| 162 | `navigation_available` |
| 163 | `navigation_age_norm` |
| 164 | `gps_fix_available` |
| 165 | `route_available` |
| 166 | `route_active` |
| 167..172 | maniobra one-hot: `none/straight/left/right/u_turn/arrive` |
| 173 | `distance_to_maneuver_norm` |
| 174 | `bearing_sin` |
| 175 | `bearing_cos` |
| 176 | `route_deviation_norm` |
| 177 | `gps_accuracy_norm` |
| 178 | `speed_norm` |
| 179 | `distance_to_destination_norm` |
| 180 | `instruction_urgency` |

No se incluye latitud ni longitud en el vector. Distancias, velocidad, precisión
y desviación requieren escalas de saturación versionadas. Si hay ruta pero no
fix GPS reciente, `route_available=1`, `gps_fix_available=0` y los campos
dependientes del fix se rellenan con cero.

### 4.8 Extensión futura para OCR

OCR no pertenece a v1. Se agregaría como bloque nuevo en v2, con su máscara y
agregados numéricos, manteniendo intactos los índices `0..180`. Un modelo
entrenado con v1 solo acepta v1; un adaptador explícito podría proyectar v2 a v1
eliminando el bloque nuevo.

## 5. Máscaras y datos ausentes

Las máscaras también son features `float32`, con valores exactos `0` o `1`:

- `*_available=1`: el componente ejecutó correctamente y la ausencia de
  detecciones es evidencia válida.
- `*_available=0`: no ejecutó, falló, expiró o no está instalado. Sus valores se
  rellenan con cero y el `ComponentResult.status` conserva el motivo fuera del
  vector.
- Las submáscaras (`state`, `wall`, `gps`, `route`, `route_relevance`) distinguen
  resultados parcialmente disponibles.
- Un resultado demasiado antiguo pasa a `status=stale` y máscara cero. El
  umbral de antigüedad es configurable y versionado por componente.
- `age_norm=0` puede significar evidencia reciente; no significa ausencia,
  porque siempre se interpreta junto con su máscara.

No se usa `NaN` como indicador de ausencia: complica runtimes móviles,
normalización y exportación. El par `(mask, value)` mantiene la distinción de
forma portable.

## 6. Variable objetivo del modelo de fusión

Las clases provisionales se conservan:

- `OBSTACULO`
- `SEMAFORO`
- `NAVEGACION`
- `ENTORNO`

No son mutuamente excluyentes: frente a un cruce pueden ser simultáneamente
relevantes un bordillo, el semáforo y la siguiente instrucción. Por ello, una
clasificación softmax de una sola clase perdería información y haría ambiguas
las anotaciones.

La propuesta para la primera formulación supervisada es un objetivo
**multietiqueta de cuatro valores binarios**:

```text
y = [obstaculo_relevante, semaforo_relevante,
     navegacion_relevante, entorno_relevante]
```

Cada salida usaría probabilidad independiente (por ejemplo, sigmoid). El caso
`[0,0,0,0]` representa que ninguna categoría requiere comunicación en ese
instante; no hace falta agregar una clase `NINGUNO` redundante.

Definiciones de anotación propuestas:

- `OBSTACULO`: existe una condición espacial que requiere atención para avanzar.
- `SEMAFORO`: información del semáforo es relevante para la decisión actual.
- `NAVEGACION`: una instrucción de ruta debe comunicarse ahora.
- `ENTORNO`: información contextual no cubierta por las anteriores aporta valor
  inmediato para orientación.

Estas definiciones necesitan un manual de etiquetado con ventanas temporales y
ejemplos de frontera. `ENTORNO` es la clase más ambigua y debe precisarse antes
de recopilar etiquetas.

Si el objetivo final fuera escoger **una sola prioridad**, podría construirse
un segundo target `primary_priority` o un ranking anotado. No debe confundirse
relevancia multietiqueta con prioridad exclusiva. Inicialmente se recomienda
que el modelo estime relevancia y que un `PrioritizationEngine` separado aplique
reglas de seguridad, urgencia y repetición. Esta separación es una decisión
abierta a validación experimental.

## 7. Construcción futura de una fila

Una fila corresponde a un `cycleId`, no a cada detección. El proceso sería:

1. Seleccionar resultados dentro de la ventana temporal del ciclo.
2. Marcar resultados ausentes, obsoletos o fallidos.
3. Agregar listas de detecciones según las reglas del esquema.
4. Normalizar con parámetros congelados.
5. Validar longitud, rangos y valores finitos.
6. Guardar vector, máscaras, versiones y estados.
7. Incorporar después la etiqueta humana y su procedencia, sin sobrescribir la
   muestra original.

### EJEMPLO ILUSTRATIVO — no es un dato real

La siguiente notación representa de forma compacta un vector de 181 ceros al
que se asignan algunos índices. Los índices no mostrados conservan `0.0`.

```json
{
  "schemaId": "navi_eyes_fusion_features",
  "schemaVersion": 1,
  "cycleId": "example-cycle-0001",
  "vectorLength": 181,
  "defaultValue": 0.0,
  "nonZeroValues": {
    "0": 1.0,
    "1": 0.05,
    "2": 1.0,
    "3": 0.91,
    "4": 0.10,
    "5": 0.18,
    "6": 0.52,
    "7": 0.68,
    "9": 0.91,
    "74": 0.0,
    "130": 1.0,
    "131": 0.08,
    "132": 1.0,
    "134": 0.30,
    "135": 0.75,
    "136": 0.55,
    "137": 0.80,
    "138": 0.90,
    "139": 0.84,
    "144": 1.0,
    "146": 1.0,
    "147": 0.04,
    "148": 1.0,
    "149": 1.0,
    "150": 0.87,
    "151": 0.10,
    "152": 0.51,
    "153": 0.23,
    "154": 0.02,
    "155": 1.0,
    "159": 0.82,
    "162": 1.0,
    "163": 0.02,
    "164": 1.0,
    "165": 1.0,
    "166": 1.0,
    "167": 1.0,
    "173": 0.12,
    "174": 0.71,
    "175": 0.71,
    "177": 0.20,
    "179": 0.64,
    "180": 0.70
  },
  "target": [0, 1, 1, 0],
  "targetStatus": "illustrative_only"
}
```

En el ejemplo, `obstacle_available` (74) vale cero: los ceros de su bloque no
significan que el detector comprobó la ausencia de obstáculos. El target también
es puramente ilustrativo.

## 8. Registro y construcción posterior del dataset

Formato lógico sugerido por registro:

```text
record metadata
  recorder_schema_version
  feature_schema_id/version
  session_id, sample_id, cycle_id
  timestamps
  app/profile/component/model versions
  component statuses and measured latencies
features
  float32[181]
annotation
  target[4] nullable
  annotation_status
  annotator/procedure version
  annotation timestamp
quality
  validation flags
  consent/policy version
```

Requisitos del futuro `FeatureRecorder`:

- Opt-in y consentimiento explícito antes de registrar.
- Sesiones seudónimas y rotables.
- Sin imágenes ni coordenadas GPS precisas por defecto.
- Cola acotada y escritura por lotes para no degradar la asistencia.
- Cifrado y retención acordes con la política que se defina.
- Exportación determinista y validación de esquema.
- Separación por sesión/persona/recorrido al crear train/validation/test para
  evitar fuga temporal o del mismo usuario.
- Conservación de filas con componentes ausentes: son necesarias para entrenar
  robustez, siempre que las máscaras y motivos sean correctos.
- Muestreo temporal para evitar miles de filas casi idénticas y sesgo hacia
  escenas largas; la frecuencia se definirá con datos reales.
- Etiquetas agregadas en una fase posterior y auditables; nunca inferidas como
  verdad a partir de la salida de los propios detectores.

## 9. Perfiles conceptuales de ejecución

Los valores siguientes son **configuraciones iniciales hipotéticas y objetivos
de diseño**, no benchmarks medidos. Deberán ajustarse usando latencia, memoria,
batería y temperatura en una matriz real de dispositivos.

| Parámetro | LOW | MEDIUM | HIGH |
|---|---|---|---|
| Inferencias visuales pesadas simultáneas | 1 | 1; hasta 2 solo si la medición lo permite | Hasta 2; 3 solo tras validación |
| Threads por intérprete | 1–2 | 2–4 | Hasta 4 inicialmente |
| Intervalo objetivo por componente visual | 800–1200 ms | 450–800 ms | 250–500 ms |
| Captura inicial | Baja/media | Media | Media; alta solo si un componente la necesita |
| Tensor | Resolución nativa mínima de cada modelo | Resolución nativa | Resolución nativa; no escalar sin beneficio medido |
| Duty cycle de visión objetivo | ≤30 % | ≤45 % | ≤60 % |
| Política | Alternar componentes; priorizar seguridad | Planificación intercalada | Paralelismo acotado y medido |
| Degradación | Aumentar intervalo y omitir baja prioridad | Reducir concurrencia | Descender a MEDIUM ante presión térmica/memoria |

El duty cycle es la fracción objetivo del tiempo de pared ocupada por visión,
no un porcentaje de CPU medido. Los rangos son puntos de partida para pruebas.

Parámetros adaptables:

- intervalo y deadline por componente;
- número máximo de trabajos simultáneos;
- threads por intérprete;
- preset de cámara y resoluciones derivadas compartidas;
- frecuencia de cada componente según prioridad contextual;
- edad máxima aceptable de cada señal;
- límite de memoria, tamaño de buffers y cola del registrador;
- activación de componentes no esenciales;
- fallback por temperatura, batería o errores repetidos.

El perfil no debe elegirse exclusivamente por el modelo comercial del teléfono.
Debe comenzar con una configuración conservadora y poder calibrarse mediante
mediciones cortas, capacidades disponibles y señales de presión del sistema.

## 10. Riesgos y decisiones abiertas

1. Falta definir con datos reales las constantes de normalización de conteo,
   distancias, velocidad, precisión y antigüedad.
2. La taxonomía de ocho grupos COCO y la regla de observación representativa son
   hipótesis que requieren validación.
3. Las seis clases de obstáculos son candidatas; su detectabilidad y definición
   de anotación aún no están demostradas.
4. `ENTORNO` necesita una definición operacional más estrecha para conseguir
   acuerdo entre anotadores.
5. Debe decidirse si la fusión predice relevancia, prioridad, urgencia o varias
   salidas. Este documento recomienda relevancia multietiqueta como primer
   objetivo y prioridad como etapa separada.
6. Deben definirse ventanas temporales y sincronización entre visión, semáforo y
   navegación.
7. El preprocesamiento compartido debe diseñarse sin alterar la geometría
   letterbox ni el contrato NCHW ya validados para YOLO26n.
8. Los perfiles requieren pruebas en Android de gama baja, media y alta;
   ningún valor de la tabla constituye rendimiento comprobado.
9. Deben establecerse consentimiento, privacidad, retención y anonimato antes
   de activar `FeatureRecorder`.
10. El esquema debe congelarse antes de recopilar datos de entrenamiento. Todo
    cambio posterior exige migración explícita o una nueva versión.

## 11. Siguiente paso recomendado

Revisar y aprobar las definiciones semánticas, taxonomías, máscaras, objetivo y
offsets de este documento. La futura implementación de los contratos debe
envolver YOLO26n como un componente preentrenado sin cambiar arbitrariamente el
vector v1.
