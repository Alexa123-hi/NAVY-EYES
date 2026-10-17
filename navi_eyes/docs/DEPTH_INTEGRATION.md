# Integración de Depth Anything V2 Small

## Alcance

NAVI-EYES integra el modelo preentrenado `Depth Anything V2 Small` como un
componente de observación independiente. No fue entrenado ni ajustado por
NAVI-EYES, no recibió fine-tuning y su salida no representa metros. Esta fase
no genera alertas, no decide obstáculos o caminos seguros y no implementa el
modelo de fusión.

## Artefacto y contrato

- Archivo: `assets/models/depth_anything_v2_small_wi8_afp32.tflite`
- SHA-256: `F74509422E4A9270A354B249A9193ABDD4903354BE63701262238A7F4B869611`
- Runtime: LiteRT 2.1.5, `CompiledModel`, CPU
- Firma: `serving_default` (`args_0` → `output_0`)
- Entrada: `FLOAT32 [1,3,518,686]`, NCHW, 1,066,044 elementos
- Salida: `FLOAT32 [1,518,686]`, 355,348 elementos

La salida es profundidad relativa/inverse-depth: dentro de una observación, un
valor mayor indica una región relativamente más próxima. No tiene escala
métrica ni permite afirmar una distancia física.

## Arquitectura

El `ObjectDetectionService` conserva la única conversión YUV420 → RGB y expone
como dato prestado el mismo frame RGB ya orientado usado por YOLO y
`ColorAnalyzer`. `AnalysisCoordinator` aplica backpressure y, solo cuando una
ejecución Depth es aceptada, adquiere una copia propia. Esto evita una segunda
conversión YUV y evita que el siguiente frame de cámara sobrescriba los bytes de
una inferencia asíncrona.

```
CameraService → RGB orientado compartido → YOLO + ColorAnalyzer
                              └──────────→ AnalysisCoordinator
                                            → DepthAnalysisService
                                            → LiteRT Depth (CPU)
                                            → DepthObservation
```

YOLO y Depth tienen canales, executors, modelos y buffers nativos separados.
Una falla Depth se registra como componente no disponible y no cambia el estado
de YOLO ni elimina sus detecciones.

## Preprocesamiento

El frame RGB orientado se redimensiona directamente a 686×518 mediante
interpolación bicúbica. Los canales se convierten a `[0,1]`, se normalizan con:

- mean RGB: `[0.485, 0.456, 0.406]`
- std RGB: `[0.229, 0.224, 0.225]`

y se escriben en tres planos NCHW `FLOAT32`. Izquierda, frente y derecha se
definen sobre este mismo sistema orientado; no se aplica una segunda rotación.
El resize/normalización y el resumen se ejecutan en isolates de trabajo para no
bloquear el isolate de UI durante estas operaciones CPU.

## Scheduler y lifecycle

El intervalo inicial configurable es 1,800 ms. Solo puede existir una
inferencia Depth activa. Una solicitud recibida mientras el componente está
ocupado o dentro del intervalo se descarta y no se encola.

Cada entrada a la pantalla crea una generación lógica. Al pausar o abandonar:

1. el coordinador deja de aceptar frames;
2. invalida la generación;
3. deja terminar de forma segura cualquier `CompiledModel.run()`;
4. ignora su resultado tardío;
5. libera el modelo y los buffers Depth.

Al reanudar, el runtime se vuelve a inicializar una sola vez. El cierre es
idempotente. El executor nativo serializa `dispose` después de una inferencia en
curso, por lo que `run()` nunca se cancela de forma insegura.

## Resumen espacial

`DepthObservation` no conserva permanentemente los 355,348 valores. Contiene
timestamp, generación, dimensiones, mínimo, máximo, media, percentiles robustos
5/95, tiempos y tres proximidades relativas normalizadas entre 0 y 1.

El mapa se divide en tercios verticales izquierda/frente/derecha. Se calcula la
mediana de cada región y se normaliza usando los percentiles globales 5 y 95 del
frame. Un mapa uniforme produce 0.5 en las tres regiones. Este resumen reduce el
efecto de píxeles aislados, pero sigue siendo relativo al frame actual: no debe
compararse como una distancia absoluta entre escenas.

## Instrumentación y limitaciones

Los logs `NAVI-EYES.Depth` separan preprocesamiento, inferencia LiteRT, resumen y
total, además de generación y valores L/F/R. La UI de desarrollo muestra esos
datos como **proximidad relativa**.

La ejecución integrada ya fue comprobada en el Samsung Galaxy S24 FE. La
frecuencia sostenida, latencia después del perfilado, presión térmica y utilidad
bajo iluminación real requieren nuevas mediciones físicas; compilación y tests
de escritorio no sustituyen esas mediciones.

## Perfilado físico en Samsung Galaxy S24 FE

La primera integración fue validada físicamente: Depth produjo observaciones
L/F/R variables sin romper YOLO ni ColorAnalyzer. El smoke aislado anterior
midió aproximadamente 1,679 ms de inferencia LiteRT. En producción, la UI
mostró 4,155–4,442 ms. Ese campo era el tiempo total del servicio desde antes
del dispatch de preprocesamiento hasta terminar el resumen; incluía dispatches
de isolates, preprocesamiento, bridge, LiteRT y postprocesamiento, pero todavía
no incluía la copia RGB realizada por el scheduler. No demostraba que LiteRT
hubiera tardado cuatro segundos.

### Instrumentación

La UI ahora lo identifica como `Depth total`. Cada inferencia emite un único
`NAVI-EYES.DepthPerf` con:

- espera desde aceptación hasta inicio del servicio y copia RGB;
- dispatch/retorno del isolate y cálculo bicúbico por separado;
- validación Dart del input;
- Dart→Kotlin, espera del executor nativo y copia al TensorBuffer;
- `CompiledModel.run()`;
- lectura/validación nativa del output y Kotlin→Dart;
- dispatch del isolate de resumen y cálculo del resumen;
- total end-to-end y L/F/R.

Los tiempos dentro de Dart, cada isolate y Kotlin usan `Stopwatch` o
`System.nanoTime`, ambos monotónicos. Solo Dart→Kotlin y Kotlin→Dart requieren
timestamps de reloj de pared compartidos entre ambos runtimes; son estimaciones
de transporte. El round-trip completo sigue medido monotónicamente. `schedulerWait`
no representa los 1,800 ms de throttling: no existe una solicitud esperando en
cola; solo mide el pequeño tramo entre aceptar el frame y entrar al servicio.

### Bridge y copias

La entrada contiene 1,066,044 `float32`: 4,264,176 bytes (aprox. 4.07 MiB).
La salida contiene 355,348 `float32`: 1,421,392 bytes (aprox. 1.36 MiB). Son
aproximadamente 5.42 MiB de tensores por inferencia, sin contar envelopes.

`StandardMethodCodec` conserva `Float32List`/`FloatArray`; no se construye un
`List<double>` ni se hace boxing por cada float en el bridge. Se mantienen estas
fronteras importantes: copia RGB adquirida por el scheduler, transporte al
isolate, tensor NCHW nuevo, codificación Dart→Kotlin, `TensorBuffer.writeFloat`,
`TensorBuffer.readFloat`, codificación Kotlin→Dart y transporte del mapa al
isolate de resumen. Algunos transportes de typed data pueden transferirse de
forma optimizada por el motor y por eso se miden, no se presuponen gratuitos.

### Cuellos de botella y optimizaciones seguras

La auditoría encontró trabajo algorítmico evitable fuera de LiteRT:

1. El bicúbico recalculaba índices y funciones cúbicas para cada canal y cada
   píxel. Ahora precalcula los cuatro índices/pesos de cada coordenada X/Y y
   conserva exactamente el mismo kernel, resize, normalización y layout NCHW.
2. El resumen convertía el mapa a `List<double>`, creaba tres listas regionales
   y ordenaba las cuatro listas completas. Ahora usa `Float32List` y quickselect
   in-place para obtener exactamente los mismos percentiles 5/95 y medianas sin
   los cuatro ordenamientos O(n log n) ni boxing.

Antes del cambio, pruebas locales de escritorio observaron aproximadamente
137–239 ms de preprocesamiento, 95–185 ms de resumen y 238–440 ms totales con
un bridge simulado. Después del cambio, una ejecución controlada observó 74 ms
de preprocesamiento, 16 ms de resumen y 113 ms totales. Son datos locales, no
predicen el S24 FE y no prueban que el problema físico esté resuelto.

YOLO y Depth conservan executors y `CompiledModel` separados y pueden coincidir
en CPU. No se configura manualmente el número de threads de LiteRT. Por tanto,
la competencia entre ambos runtimes y los isolates sigue siendo una hipótesis
que la nueva métrica `liteRT` debe confirmar físicamente: si esta aumenta mucho
frente a los 1,679 ms aislados, existe contención; si permanece cercana, la
diferencia estaba principalmente fuera de LiteRT. No se cambió el intervalo de
1,800 ms, el acelerador ni la configuración de threads.

Se requiere una nueva medición física para registrar el desglose real posterior
a estas optimizaciones. No deben inventarse tiempos ni declararse resuelta la
latencia basándose en las pruebas de escritorio.
