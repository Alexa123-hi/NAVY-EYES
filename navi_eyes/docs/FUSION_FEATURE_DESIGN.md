# Diseño de características de fusión NAVI-EYES

Fecha de auditoría: **15 de octubre de 2026**. Estado: **propuesta técnica v2.0.0-draft1**, no implementada ni entrenada. Único entregable de esta tarea. No se modifica producción, modelos, tests ni documentación histórica. No se incorpora semáforo especializado, OCR, voz, TTS o vibración. Ningún modelo preentrenado se afinará; el único entrenamiento específico previsto es el de fusión.

## 1. Resultado de la auditoría y alcance real

Propuesta: **F = 133 float32**, índices 0–132, con **M = 133 máscaras binarias** de validez por feature y **S = 42 indicadores binarios** de estado (6 fuentes × 7 estados). Interfaz propuesta de tres tensores: F[133], M[133], S[6,7]. Si el runtime exige concatenar: **308 float32**, índices 0–307, 1.232 bytes. No confundir 133 features con la dimensión completa de entrada 308.

El diseño anterior tenía 181 valores que mezclaban características y algunos indicadores de disponibilidad; no tenía esta máscara completa. No es correcto comparar 181 y 308 como si fueran entradas equivalentes. La información de contenido baja de 181 posiciones conceptuales a 133; el mayor coste explícito corresponde a distinguir ausencia, error y expiración.

**Hechos actuales** y **extracciones propuestas** se separan a continuación. No existe hoy un ensamblador productivo de este vector, un registrador sincronizado ni un modelo de fusión operativo. AnalysisCoordinator actual coordina Depth/SegFormer; no es la implementación de todos los contratos conceptuales de MULTI_MODEL_ARCHITECTURE.md.

### 1.1 YOLO26n: salida comprobada

Fuentes principales: [configuración](../lib/config/detection_config.dart), [filtro COCO](../lib/config/detection_class_filter.dart), [decoder](../lib/services/detection/yolo_output_decoder.dart), [servicio](../lib/services/detection/object_detection_service.dart) y [modelos](../lib/models/detected_object.dart).

- Asset yolo26n_w8a32.tflite; 80 clases COCO, entrada de 640×640. Decoder lee 4 canales xywh y 80 scores para 8.400 candidatos; la exportación entrega xywh normalizado y se transforma a píxeles del tensor.
- Se elige el score/clase máximo por candidato. Umbral 0,5; NMS **por misma clase** con IoU 0,45; máximo global 25 detecciones tras NMS. Orden de salida por confidence descendente. No se vuelve a aplicar NMS en la propuesta.
- Política real: **55 KEEP, 19 PENDING, 6 IGNORE**. PENDING también pasa: allows solo rechaza IGNORE; KEEP no implica anunciar siempre.
- IGNORE exactas: airplane, tie, frisbee, kite, baseball glove, tennis racket.
- PENDING exactas: boat, bird, horse, sheep, cow, elephant, bear, zebra, giraffe, skis, snowboard, sports ball, baseball bat, surfboard, wine glass, toaster, teddy bear, hair drier, toothbrush.
- KEEP exactas: person, bicycle, car, motorcycle, bus, train, truck, traffic light, fire hydrant, stop sign, parking meter, bench, cat, dog, backpack, umbrella, handbag, suitcase, skateboard, bottle, cup, fork, knife, spoon, bowl, banana, apple, sandwich, orange, broccoli, carrot, hot dog, pizza, donut, cake, chair, couch, potted plant, bed, dining table, toilet, tv, laptop, mouse, remote, keyboard, cell phone, microwave, oven, sink, refrigerator, book, clock, vase, scissors.
- DetectedObject expone label (identificador COCO inglés), confidence, boundingBox normalizada al **frame orientado original**, centerX/Y, horizontalPosition, relativeArea, timestamp y colorObservation opcional.
- Bounding box: left/top/right/bottom en [0,1], con deshacer letterbox y recorte; cajas degeneradas se descartan. Centro y área son derivados de la caja. Izquierda: x<1/3; frente visual: 1/3≤x<2/3; derecha: x≥2/3.
- **Frente significa tercio de imagen**, no trayectoria del peatón. Área grande no demuestra proximidad física: depende de tamaño del objeto, perspectiva y encuadre.
- timestamp se asigna mediante DateTime.now después de inferir/decodificar, antes del análisis de color; **no es un timestamp de captura compartido**. DetectionResult no tiene timestamp propio: una lista vacía no permite recuperar tiempo a partir de sus objetos.
- DetectionResult incluye dimensiones, métricas de preparación/inferencia/postproceso/color, inf/s y RGB orientado prestado. Buffer no persistente, puede reutilizarse al siguiente frame.
- No hay tracking ID, velocidad de objetos, TTC, distancia métrica, oclusión cuantificada ni persistencia temporal por objeto. El classIndex del decoder no queda como campo en DetectedObject: se puede reconstruir con la tabla COCO fija, no con etiquetas traducidas.
- detect devuelve null tanto por omisión/busy/throttling como por ciertos fallos. null no equivale a lista vacía válida ni permite conocer por sí solo el motivo.

**Exclusión operativa solicitada:** traffic light se excluye del extractor propuesto, aunque hoy YOLO lo detecta y muestra. No se altera YOLO ni su filtro productivo. Quedan hasta 73 clases elegibles (74 permitidas menos traffic light). NMS y límite 25 previos pueden haber consumido candidatos con semáforos: excluirlos después no recupera detecciones truncadas. Registrar esta limitación.

### 1.2 ColorAnalyzer: salida comprobada

[ColorObservation](../lib/models/color_observation.dart), [algoritmo](../lib/services/color/color_analyzer.dart) y función associateColorsWithDetections del servicio YOLO.

- Clasificador determinista RGB→HSV, no red entrenada. Región interior de cada bounding box con margen 0,18 por borde.
- Colores: red, orange, yellow, green, blue, purple, pink, brown, black, white, gray, unknown.
- color es la decisión; winner y secondColor pueden existir aunque la decisión sea unknown. No sustituir unknown por winner.
- El cálculo base es confidence = clip((0,75×dominantRatio + 0,25×dominanceMargin)×min(1,validPixelCount/minimumValidPixels)), con minimumValidPixels=25 en la configuración actual. Existe una regla de evidencia insuficiente: si validPixelCount < minimumValidPixels, ColorAnalyzer devuelve confidence=0 aunque el cálculo base previo pudiera ser positivo. Es consistencia heurística, **no probabilidad calibrada** ni confidence YOLO. F[71] utiliza directamente ColorObservation.confidence; el extractor no recalcula esta confianza. Esto es coherente con Cq.
- dominantRatio y secondRatio usan píxeles válidos; dominanceMargin = dominantRatio−secondRatio. analyzedPixelRatio = píxeles válidos / píxeles de la caja completa, no de la región interior.
- Incluye validPixelCount, sampledPixelCount, topCategories hasta 3, ignoredPixelRatio derivado y HSV representativo opcional. Hue es angular, no escalar ordinal; no se añade al vector.
- Reglas iniciales: mínimo 25 píxeles, dominancia 0,55 y margen 0,15, o mayoría clara 0,50 / 0,25 / confidence 0,45. Son umbrales heurísticos actuales.
- UnknownReason distingue insufficientPixels, lowDominance, lowMargin, combinedEvidenceBelowThreshold, invalidRegion.
- Asociación por el mismo DetectedObject/caja/frame; no por color global de la escena. La implementación excluye explícitamente traffic light y cajas inutilizables; conserva label, confidence y geometría.
- Sin timestamp independiente, available propio o estado de ejecución uniforme. Hereda la evidencia del objeto y su frame. null (no resultado) y unknown (se analizó sin clasificar con certeza) son distintos.

### 1.3 Depth Anything V2 Small: salida comprobada

[Observación](../lib/models/depth_observation.dart), [resumen](../lib/services/depth/depth_summary.dart), [servicio](../lib/services/depth/depth_analysis_service.dart), [bridge](../lib/services/depth/depth_inference_bridge.dart).

- Entrada float32 NCHW [1,3,518,686], salida float32 [1,518,686]. Resize bicúbico del RGB orientado y normalización ImageNet en preprocesado.
- Resumen conserva mínimo, máximo, media, percentiles robustLow=P5 y robustHigh=P95 del mapa de inverse-depth.
- Cada tercio vertical utiliza su mediana. Proximity = clip((mediana−P5)/(P95−P5)); mayor significa **relativamente más cercano dentro de ese frame**.
- Con rango robusto ≤1e-12, implementación devuelve 0,5 en los tres tercios. Eso es un caso degenerado, no evidencia de distancia intermedia.
- Valores crudos y percentiles no tienen escala métrica estable entre escenas. No convertir a metros ni comparar amplitudes crudas como certeza global.
- No se expone mapa denso a UI; se resume y el buffer puede reordenarse con quickselect. No hay profundidad por bbox ni asociación objeto↔Depth.
- Timestamp DateTime.now al completar; generation identifica ciclo de vida, **no frame individual**. Incluye dimensiones y tiempos detallados (scheduler, copia, isolates, bridge, tensor, inferencia, resumen, total).
- No existe available en DepthObservation. Deben leerse depthAvailable/depthError y ciclo activo de AnalysisCoordinator; un latestDepth no nulo puede ser antiguo o de una generación anterior.
- Cadencia nominal: mínimo 1.800 ms entre aceptaciones; no garantiza llegada cada 1.800 ms.

### 1.4 SegFormer-B0: salida comprobada

[Contrato](../lib/services/segmentation/segmentation_contract.dart), [observaciones](../lib/models/segmentation_observation.dart), [resumen](../lib/services/segmentation/segmentation_summary.dart), [servicio](../lib/services/segmentation/segmentation_analysis_service.dart) y resumen Kotlin.

- Entrada float32 NHWC [1,512,512,3], RGB/255, resize bilineal directo; normalización ImageNet dentro del wrapper. Salida [1,128,128,150].
- Producción hace argmax y conteos en Kotlin, no devuelve los logits completos a Dart. No se ofrece confidence/probabilidad calibrada por clase.
- KEEP real, IDs ADE20K **base cero**: 0 wall, 3 floor, 6 road, 11 sidewalk, 14 door, 32 fence, 38 railing, 53 stairs, 59 stairway, 95 bannister, 96 escalator.
- Devuelve las once clases, incluso con coverage=0. coverage = total de píxeles de clase / 16.384; present es exactamente coverage>0, no un umbral robusto.
- left/front/right = píxeles de esa clase en el tercio / total de esa clase. Suman 1 si presente y 0 si ausente. **No son coverage del tercio**.
- En width=128, los tercios x×3<width y x×3<2width tienen 43,43,42 columnas. Una clase que ocupa la mitad de la imagen con todos sus píxeles en un lado no puede interpretarse mediante left como ocupación de ese lado.
- Timestamp al completar, generation, available=true en una observación producida y métricas; además consultar segmentationAvailable/error actuales. No basta conservar un resultado con available=true tras un fallo.
- Cadencia mínima 2.000 ms y stagger inicial/respecto a Depth 700 ms. Resultados de distintos frames no están simultáneamente alineados por tener igual generation.
- Road/floor/sidewalk no son espacio libre certificado. No hay pasabilidad, anchura de andén, seguridad de cruce, huecos/postes/bolardos ni dirección segura calculada.

### 1.5 GPS y navegación: salida comprobada

[LocationObservation](../lib/models/location_observation.dart), [LocationService](../lib/services/location/location_service.dart), [NavigationObservation](../lib/models/navigation_observation.dart), [coordinador](../lib/services/navigation/navigation_coordinator.dart), [NavigationFeatures](../lib/models/navigation_features.dart), ruta/destino y matemáticas.

- LocationObservation: latitud/longitud, precisión en m, velocidad m/s opcional, heading opcional, timestamp del proveedor, available e isStale. Velocidad no finita/negativa se elimina; heading solo se conserva si 0≤heading<360 y precisión de heading finita entre 0 y 45°. Esa precisión angular no queda como campo separado en LocationObservation.
- GPS se obtiene puntual o por el stream existente, con filtro 5 m. Frescura operativa actual 15 s y precisión máxima del coordinador 40 m.
- NavigationObservation: GPS disponible/precisión, destino configurado, ruta disponible, distancia y duración restantes opcionales, próxima indicación textual, distancia a siguiente punto, RelativeDirection, desviación, timestamp de actualización de estado, enum y mensaje.
- isNavigating refleja suscripción GPS !=null; no es idéntico a state==navigating: puede persistir suscripción con error de ubicación. Se conserva como contexto de sesión, no como prueba de GPS útil.
- NavigationRoute: distancia/duración total, geometry y steps inmutables, hasValidGeometry. Destino: nombre y coordenadas. No se pasan nombres, lat/long, instrucciones libres o polyline a F.
- Distancia/duración restantes son totales ORS escalados por progreso proyectado sobre geometría; no un cálculo de tráfico en tiempo real. Distancia al siguiente punto es geodésica directa al extremo del step, no longitud restante sobre ruta.
- RelativeDirection usa heading válido y bearing al extremo del step: straight ≤20°, slight turn hasta 60°, behind ≥150°. Es orientación relativa reportada, no movimiento de la persona ni orientación de la cámara.
- Sin geometría válida puede conservar totales/primera instrucción, pero no desviación/progreso fiable. Esta diferencia debe aparecer en máscaras.
- Recálculo existente: desviación >30 m, máximo uno activo, 60 s desde último intento incluidos fallidos. Nada de ello cambia en este documento.
- La muestra de búsqueda con vigencia de cinco minutos **no es evidencia válida para fusión de movilidad**. Búsqueda/Pelias no entra al vector.

**Vector local ya implementado:** NavigationFeatures produce 8 float32 y 8 máscaras: gpsAvailable; accuracy/100; destinationAvailable; routeAvailable; distanceRemaining/10000; dirección escalar; deviation/100; edad GPS/60000, todos recortados salvo dirección en [-1,1]. Sus máscaras de flags son true y otras comprueban principalmente null. **No validan por sí solas toda la frescura/precisión de fusión.** Además, behind se codifica 0, igual que straight. No reutilizar sin adaptación esa dirección escalar ni concatenar sus ocho valores y duplicarlos con los nuevos. Se conserva producción; la propuesta obtiene los datos originales.

## 2. Qué se conserva y qué se retira del provisional de 181

| Bloque anterior | Dictamen para v2 propuesta |
|---|---|
| 0–73, detector general, 74 | Conservar concepto de agrupación/espacialidad; sustituir resúmenes redundantes por nueve grupos exactos, cinco valores por grupo y un objeto de referencia. No asumir observationId existente. |
| 74–129, obstáculos, 56 | Eliminar completo: no existe detector independiente de huecos, escalones, postes, bolardos o ramas. Ningún cero de relleno simula su disponibilidad. |
| 130–145, entorno, 16 | Sustituir probabilidades/confianzas de espacio libre y preferred_direction no producidas por Depth relativo y once clases reales de SegFormer. |
| 146–161, semáforo, 16 | Eliminar del vector operativo, incluidas presencia/estado/relevancia. Sin reserva artificial. YOLO traffic light tampoco se agrega a un grupo de v2. |
| 162–180, GPS, 19 | Conservar ruta/actividad/distancias/precisión/velocidad; añadir duración/edad y máscaras explícitas; sustituir maniobra supuesta por RelativeDirection realmente expuesta. |
| instruction_urgency | Retirar de entradas: no existe como salida real y sería fuga del target si se generara a partir de anotaciones. |
| bearing/heading absoluto | Auditar, pero omitir de F inicial: no es cámara ni desplazamiento verificado, añade orientación geográfica y es redundante con dirección relativa para este objetivo. Heading válido se refleja en máscara de dirección. |
| Presencia + count; área global + máximos regionales | Eliminar duplicación: presencia=count>0; máximo global=max(regionales). |
| Color y Depth | Añadir explícitamente con semántica real; no estaban representados adecuadamente. |
| Hora, coordenadas, nombres, texto, inf/s y tiempos | Metadatos de auditoría si procede; no features para aprender lugar/dispositivo/escenario o etiquetas accidentales. |

Las afirmaciones históricas de que cambiar detector no cambia 181 quedan **superadas como propuesta**, sin editar esos archivos. dataset/README contiene ideas antiguas de fine-tuning personalizado: no se adoptan. Esta fase no presupone entrenamiento de detectores.

## 3. Contrato de extracción determinista

### 3.1 Agregación YOLO variable

Solo observaciones válidas de un resultado YOLO elegible; después del filtro productivo/NMS, excluir traffic light y validar label/caja/score finitos. Label fuera del registro de 80 no se mete silenciosamente en other: marcar violación de contrato. No mezclar frames ni generaciones.

Taxonomía exhaustiva por conjuntos disjuntos; g8 es el complemento exacto en las 73 clases elegibles:

| g | Nombre | Clases asignadas |
|---:|---|---|
| 0 | person | person |
| 1 | motor_vehicle | car, motorcycle, bus, train, truck |
| 2 | micro_mobility | bicycle, skateboard, skis, snowboard |
| 3 | animal | bird, cat, dog, horse, sheep, cow, elephant, bear, zebra, giraffe |
| 4 | large_fixture | fire hydrant, parking meter, bench, chair, couch, potted plant, bed, dining table, toilet, microwave, oven, sink, refrigerator, toaster |
| 5 | carried | backpack, umbrella, handbag, suitcase |
| 6 | stop_sign | stop sign |
| 7 | small_hazard | knife, scissors, baseball bat |
| 8 | other | Todas las elegibles no incluidas arriba; no incluye IGNORE ni traffic light |

Son **grupos semánticos propuestos**, no clases nuevas ni juicios de peligro. Un vehículo detectado no implica que se mueva y un cuchillo no implica amenaza. Conservar PENDING evita cambiar silenciosamente lo que entrega el sistema; evaluar rareza/ruido y ablar antes de congelar, nunca reasignar con el mismo schema_version.

Para cada g: n_g cuenta objetos, count_norm=min(n_g/5,1); max_confidence=max score del grupo; max área en cada tercio según centerX. Máximos de conjuntos vacíos=0, con M=1 si YOLO analizó correctamente. Conteo se satura a 5 por robustez/tamaño; 5 es una **constante de diseño inicial**, no estadística medida. Registrar saturación; si debe cambiar, versionar.

Referencia única: objeto de **mayor relativeArea** entre elegibles; desempate por confidence descendente, índice COCO ascendente, left/top/right/bottom ascendentes. Coincidencia completa representa la misma extracción geométrica/cromática; no depende del orden accidental. No llamarlo “más peligroso” ni “más prioritario”: es un ancla visual reproducible para asociar color. g one-hot, centro, anchura/altura y confidence pertenecen a ese mismo objeto.

No se incluyen slots ordenados de 25 objetos, seguimiento ni profundidad por objeto inexistente. Se pierde detalle de múltiples clases dentro de un grupo y el color de los demás objetos; conservar referencia de auditoría y evaluar ablations. El modelo v2 prioriza **canales**, no selecciona qué objeto individual anunciar. No puede inferirse esa capacidad por disponer de un ancla.

### 3.2 Color compacto y asociado

Solo el color del objeto de referencia: 12 one-hot y cuatro medidas (confidence, dominantRatio, margin, analyzedPixelRatio). La asociación no cambia por cambiar el color: selección geométrica primero y cromática después. Nunca elegir solo objetos con color conocido, pues sesgaría la referencia.

Unknown es categoría válida de análisis incierto, con máscara de categoría=1 cuando se ejecutó sobre región válida. null es no disponible, con máscara=0. Si no hay objeto, todo el bloque color es no aplicable y sus máscaras=0; no se introduce un color global. No se duplica edad de color: comparte evidencia YOLO; nunca semáforo.

### 3.3 Depth y SegFormer

Depth aporta tres proximity y flag de contraste robusto no degenerado. No se agregan min/max/media crudos al modelo: cambian de escala entre frames. Con rango ≤1e-12: flag=0 válido, las tres proximity se rellenan con 0 y M=0, aunque el resumen productivo entregue 0,5. No presentar ese fallback como medición.

SegFormer aporta **masa de clase por región** = coverage×left/front/right, es decir píxeles de clase en región / píxeles totales. Sumar las tres recupera coverage y su positividad recupera present, sin duplicarlos. No es ocupación relativa a cada tercio: si se necesita esta última, sería masa/(43/128,43/128,42/128), respectivamente, y otra elección versionada. En F no se incluyen ambas representaciones.

## 4. Diccionario exacto F[133]

clip(z)=min(max(z,0),1). Todas las F están en [0,1]. One-hot no impone orden ordinal. Constantes de saturación son especificación inicial: revisar con piloto de desarrollo y congelar antes del entrenamiento/test final. No estimarlas usando test ni cambiarlas silenciosamente.

Máscaras simbólicas se definen en §5. **Todo relleno es 0 con M=0**, salvo ceros observados válidos con M=1.

| Índice F | Nombre | Cálculo/normalización | Máscara |
|---:|---|---|---|
| 0 | yolo_person_count_norm | min(n_g / 5, 1) | Y |
| 1 | yolo_person_max_confidence | max(conf); vacío=0 | Y |
| 2 | yolo_person_left_max_area | max(area en L); vacío=0 | Y |
| 3 | yolo_person_front_max_area | max(area en F); vacío=0 | Y |
| 4 | yolo_person_right_max_area | max(area en R); vacío=0 | Y |
| 5 | yolo_motor_vehicle_count_norm | min(n_g / 5, 1) | Y |
| 6 | yolo_motor_vehicle_max_confidence | max(conf); vacío=0 | Y |
| 7 | yolo_motor_vehicle_left_max_area | max(area en L); vacío=0 | Y |
| 8 | yolo_motor_vehicle_front_max_area | max(area en F); vacío=0 | Y |
| 9 | yolo_motor_vehicle_right_max_area | max(area en R); vacío=0 | Y |
| 10 | yolo_micro_mobility_count_norm | min(n_g / 5, 1) | Y |
| 11 | yolo_micro_mobility_max_confidence | max(conf); vacío=0 | Y |
| 12 | yolo_micro_mobility_left_max_area | max(area en L); vacío=0 | Y |
| 13 | yolo_micro_mobility_front_max_area | max(area en F); vacío=0 | Y |
| 14 | yolo_micro_mobility_right_max_area | max(area en R); vacío=0 | Y |
| 15 | yolo_animal_count_norm | min(n_g / 5, 1) | Y |
| 16 | yolo_animal_max_confidence | max(conf); vacío=0 | Y |
| 17 | yolo_animal_left_max_area | max(area en L); vacío=0 | Y |
| 18 | yolo_animal_front_max_area | max(area en F); vacío=0 | Y |
| 19 | yolo_animal_right_max_area | max(area en R); vacío=0 | Y |
| 20 | yolo_large_fixture_count_norm | min(n_g / 5, 1) | Y |
| 21 | yolo_large_fixture_max_confidence | max(conf); vacío=0 | Y |
| 22 | yolo_large_fixture_left_max_area | max(area en L); vacío=0 | Y |
| 23 | yolo_large_fixture_front_max_area | max(area en F); vacío=0 | Y |
| 24 | yolo_large_fixture_right_max_area | max(area en R); vacío=0 | Y |
| 25 | yolo_carried_count_norm | min(n_g / 5, 1) | Y |
| 26 | yolo_carried_max_confidence | max(conf); vacío=0 | Y |
| 27 | yolo_carried_left_max_area | max(area en L); vacío=0 | Y |
| 28 | yolo_carried_front_max_area | max(area en F); vacío=0 | Y |
| 29 | yolo_carried_right_max_area | max(area en R); vacío=0 | Y |
| 30 | yolo_stop_sign_count_norm | min(n_g / 5, 1) | Y |
| 31 | yolo_stop_sign_max_confidence | max(conf); vacío=0 | Y |
| 32 | yolo_stop_sign_left_max_area | max(area en L); vacío=0 | Y |
| 33 | yolo_stop_sign_front_max_area | max(area en F); vacío=0 | Y |
| 34 | yolo_stop_sign_right_max_area | max(area en R); vacío=0 | Y |
| 35 | yolo_small_hazard_count_norm | min(n_g / 5, 1) | Y |
| 36 | yolo_small_hazard_max_confidence | max(conf); vacío=0 | Y |
| 37 | yolo_small_hazard_left_max_area | max(area en L); vacío=0 | Y |
| 38 | yolo_small_hazard_front_max_area | max(area en F); vacío=0 | Y |
| 39 | yolo_small_hazard_right_max_area | max(area en R); vacío=0 | Y |
| 40 | yolo_other_count_norm | min(n_g / 5, 1) | Y |
| 41 | yolo_other_max_confidence | max(conf); vacío=0 | Y |
| 42 | yolo_other_left_max_area | max(area en L); vacío=0 | Y |
| 43 | yolo_other_front_max_area | max(area en F); vacío=0 | Y |
| 44 | yolo_other_right_max_area | max(area en R); vacío=0 | Y |
| 45 | ref_group_person | one-hot, 0/1 | R |
| 46 | ref_group_motor_vehicle | one-hot, 0/1 | R |
| 47 | ref_group_micro_mobility | one-hot, 0/1 | R |
| 48 | ref_group_animal | one-hot, 0/1 | R |
| 49 | ref_group_large_fixture | one-hot, 0/1 | R |
| 50 | ref_group_carried | one-hot, 0/1 | R |
| 51 | ref_group_stop_sign | one-hot, 0/1 | R |
| 52 | ref_group_small_hazard | one-hot, 0/1 | R |
| 53 | ref_group_other | one-hot, 0/1 | R |
| 54 | ref_center_x | centerX | R |
| 55 | ref_center_y | centerY | R |
| 56 | ref_width | bbox.right−bbox.left | R |
| 57 | ref_height | bbox.bottom−bbox.top | R |
| 58 | ref_confidence | confidence | R |
| 59 | ref_color_red | one-hot de color, 0/1 | C |
| 60 | ref_color_orange | one-hot de color, 0/1 | C |
| 61 | ref_color_yellow | one-hot de color, 0/1 | C |
| 62 | ref_color_green | one-hot de color, 0/1 | C |
| 63 | ref_color_blue | one-hot de color, 0/1 | C |
| 64 | ref_color_purple | one-hot de color, 0/1 | C |
| 65 | ref_color_pink | one-hot de color, 0/1 | C |
| 66 | ref_color_brown | one-hot de color, 0/1 | C |
| 67 | ref_color_black | one-hot de color, 0/1 | C |
| 68 | ref_color_white | one-hot de color, 0/1 | C |
| 69 | ref_color_gray | one-hot de color, 0/1 | C |
| 70 | ref_color_unknown | one-hot de color, 0/1 | C |
| 71 | ref_color_confidence | confidence heurística | Cq |
| 72 | ref_color_dominant_ratio | dominantRatio | Cr |
| 73 | ref_color_margin | dominanceMargin | Cr |
| 74 | ref_color_analyzed_ratio | analyzedPixelRatio | Cq |
| 75 | depth_left | leftProximity | D |
| 76 | depth_front | frontProximity | D |
| 77 | depth_right | rightProximity | D |
| 78 | depth_contrast_valid | 1 si robustHigh−robustLow > 1e-12; si no 0 | Dq |
| 79 | seg_wall_left_mass | coverage × left | S |
| 80 | seg_wall_front_mass | coverage × front | S |
| 81 | seg_wall_right_mass | coverage × right | S |
| 82 | seg_floor_left_mass | coverage × left | S |
| 83 | seg_floor_front_mass | coverage × front | S |
| 84 | seg_floor_right_mass | coverage × right | S |
| 85 | seg_road_left_mass | coverage × left | S |
| 86 | seg_road_front_mass | coverage × front | S |
| 87 | seg_road_right_mass | coverage × right | S |
| 88 | seg_sidewalk_left_mass | coverage × left | S |
| 89 | seg_sidewalk_front_mass | coverage × front | S |
| 90 | seg_sidewalk_right_mass | coverage × right | S |
| 91 | seg_door_left_mass | coverage × left | S |
| 92 | seg_door_front_mass | coverage × front | S |
| 93 | seg_door_right_mass | coverage × right | S |
| 94 | seg_fence_left_mass | coverage × left | S |
| 95 | seg_fence_front_mass | coverage × front | S |
| 96 | seg_fence_right_mass | coverage × right | S |
| 97 | seg_railing_left_mass | coverage × left | S |
| 98 | seg_railing_front_mass | coverage × front | S |
| 99 | seg_railing_right_mass | coverage × right | S |
| 100 | seg_stairs_left_mass | coverage × left | S |
| 101 | seg_stairs_front_mass | coverage × front | S |
| 102 | seg_stairs_right_mass | coverage × right | S |
| 103 | seg_stairway_left_mass | coverage × left | S |
| 104 | seg_stairway_front_mass | coverage × front | S |
| 105 | seg_stairway_right_mass | coverage × right | S |
| 106 | seg_bannister_left_mass | coverage × left | S |
| 107 | seg_bannister_front_mass | coverage × front | S |
| 108 | seg_bannister_right_mass | coverage × right | S |
| 109 | seg_escalator_left_mass | coverage × left | S |
| 110 | seg_escalator_front_mass | coverage × front | S |
| 111 | seg_escalator_right_mass | coverage × right | S |
| 112 | gps_operational_usable | bool de fix usable a t (edad/precisión) | Gflag |
| 113 | gps_accuracy_norm | clip(accuracyMeters / 100) | Ga |
| 114 | gps_speed_norm | clip(speedMetersPerSecond / 5) | Gv |
| 115 | destination_configured | destination != null, 0/1 | Nflag |
| 116 | route_available | route != null, 0/1; no implica geometría válida | Nflag |
| 117 | navigation_active | coordinator.isNavigating, 0/1 | Nflag |
| 118 | distance_remaining_norm | clip(distanceRemainingMeters / 10000) | Np |
| 119 | duration_remaining_norm | clip(durationRemaining.inMilliseconds / 7200000) | Np |
| 120 | next_maneuver_distance_norm | clip(nextManeuverDistanceMeters / 500) | Np |
| 121 | route_deviation_norm | clip(routeDeviationMeters / 100) | Np |
| 122 | relative_straight | one-hot RelativeDirection.straight, 0/1 | Nr |
| 123 | relative_slight_left | one-hot RelativeDirection.slightLeft, 0/1 | Nr |
| 124 | relative_left | one-hot RelativeDirection.left, 0/1 | Nr |
| 125 | relative_slight_right | one-hot RelativeDirection.slightRight, 0/1 | Nr |
| 126 | relative_right | one-hot RelativeDirection.right, 0/1 | Nr |
| 127 | relative_behind | one-hot RelativeDirection.behind, 0/1 | Nr |
| 128 | navigation_state_age_norm | clip(edad de NavigationObservation / 15 s) | An |
| 129 | yolo_age_norm | clip(edad de evidencia YOLO / 1.5 s) | Ay |
| 130 | depth_age_norm | clip(edad de evidencia Depth / 4 s) | Ad |
| 131 | segmentation_age_norm | clip(edad de evidencia SegFormer / 4 s) | As |
| 132 | gps_age_norm | clip(edad de RawLocation.timestamp / 15 s) | Ag |

Resumen verificable:

| Rango inclusivo F | Dimensión | Contenido |
|---|---:|---|
| 0–44 | 45 | 9 grupos YOLO × 5 |
| 45–58 | 14 | Grupo/ancla geométrica |
| 59–74 | 16 | Color de la misma ancla |
| 75–78 | 4 | Depth relativo y degeneración |
| 79–111 | 33 | 11 KEEP SegFormer × 3 masas |
| 112–128 | 17 | GPS/navegación |
| 129–132 | 4 | Edades YOLO/Depth/SegFormer/GPS |
| Total | **133** | Índices únicos y contiguos 0–132 |

No hay huecos ni reserva de semáforo. Anchura, altura y centro permiten reconstruir la caja; no se duplica su área como feature del ancla. Los máximos regionales no representan ni profundidad ni espacio seguro.

## 5. Máscaras y estados: ceros sin ambigüedad

### 5.1 M[133] por feature

M[i]=1 significa dato **válido para la semántica de ese índice**, no certeza de verdad del modelo ni calidad clínica. M[i]=0 invalida F[i]; relleno=0. No usar -1, NaN ni un color como sentinel.

| Código | Regla exacta de M |
|---|---|
| Y | Resultado YOLO válido, ciclo activo/generación correcta, evidencia con edad≤1,5 s. Grupo ausente: sus cinco ceros tienen M=1. |
| R | Y y existe ancla. Si no hay objetos elegibles, todos los atributos del ancla tienen M=0; no es una persona con caja cero. |
| C | R y colorObservation existe, región no inválida. Categoría unknown sigue teniendo M=1; color ausente tiene M=0. |
| Cq | C; confidence finita es utilizable incluso 0 por evidencia insuficiente; analyzedPixelRatio utilizable con región/caja válida. |
| Cr | C y validPixelCount>0, ratios finitos. Si solo son defaults por cero píxeles válidos, M=0. |
| Dq | Depth actual válido, disponible, generación correcta y edad≤4 s. Flag de contraste 0 es dato válido con M=1. |
| D | Dq y robustHigh−robustLow>1e-12, valores finitos/rango válido. |
| S | Resumen SegFormer válido/disponible, generación correcta y edad≤4 s. Clase ausente: tres ceros válidos con M=1. |
| Gflag | Estado de acceso/adquisición conocido; F112=1 solo con available, muestra no stale a t, edad≤15 s y precisión≤40 m/configuración del coordinador. Sin fix conocido: 0 válido. Sin observación del estado del subsistema: M=0. |
| Ga | Hay muestra GPS disponible, finita y de edad≤15 s. Se conserva precisión medible aun si >40 m, para explicar por qué F112=0. |
| Gv | Gflag con F112=1 y velocidad finita/no negativa presente. Velocidad 0 estacionaria tiene M=1; velocidad null M=0. |
| Nflag | Coordinador observado/estado conocido. Destino, ruta y actividad 0 son estados válidos; no confundir con subsistema no observado. |
| Np | Ruta real válida con geometría, GPS operativo F112=1, NavigationObservation de edad≤15 s y state routeReady o navigating; campo correspondiente no null y finito/no negativo. Sin geometría no se interpretan sus totales conservados como progreso restante. |
| Nr | Np para contexto de maniobra, heading validado presente y RelativeDirection distinto de unknown. Las seis máscaras iguales; exactamente un 1 de categoría. unknown: seis M=0, no seis ceros válidos. |
| An/Ay/Ad/As/Ag | Timestamp de la evidencia/estado correspondiente conocido, perteneciente a sesión y no futuro. Se conserva edad como dato diagnóstico incluso si expiró o hay fallo posterior; sin timestamp M=0. |

Edad GPS se recalcula a t, no se confía solo en isStale persistido. La vigencia de búsqueda de cinco minutos queda excluida. Una ruta Fake no sirve para entrenar el modelo real: excluir sus filas de la colección principal, no ocultar su origen.

Las reglas propuestas Np son del futuro extractor, **no cambios de NavigationCoordinator**. Su protección contra mezclar totales sin geometría o valores reseteados por estados es necesaria porque las máscaras actuales de NavigationFeatures solo comprueban null en varios campos.

### 5.2 S[6,7]: razón de disponibilidad explícita

Orden de fuentes c: 0 YOLO, 1 color del ancla, 2 Depth, 3 SegFormer, 4 GPS, 5 navegación. Orden de estado k:

| k | Estado | Significado |
|---:|---|---|
| 0 | NOT_RUN | Aún no se ejecutó/observó; color sin ancla usa reason=no_reference. |
| 1 | UNAVAILABLE | Desactivado, sin acceso, sin proveedor o motivo de falta de salida no determinable. |
| 2 | ERROR | Fallo/timeout explícitamente observado en el intento vigente. |
| 3 | STALE | Última evidencia válida vencida. |
| 4 | INVALID | Contrato/números/geometría de salida inconsistentes o asociación inválida. |
| 5 | OK_EMPTY | Ejecución válida sin objetos elegibles o sin píxeles KEEP; no demuestra vía libre. |
| 6 | OK_DATA | Ejecución válida con salida; color unknown y Depth degenerado pueden ser OK_DATA con máscaras finas. |

S[c,k] es one-hot y siempre tiene exactamente un estado por fuente. No se concatenan códigos ordinales 0–6 como si fueran magnitudes.

Precedencia para decisión de estado: ciclo inactivo/proveedor inaccesible→UNAVAILABLE; fallo explícito del intento vigente→ERROR; contrato inválido→INVALID; evidencia vencida→STALE; éxito vacío/datos→OK_EMPTY/OK_DATA; nunca ejecutado→NOT_RUN. Si null no permite distinguir motivo, usar UNAVAILABLE con reason=unspecified, **no inventar ERROR o NOT_RUN**. Timeout explícito es ERROR con reason=timeout. Busy/throttled no convierten en fallo una última muestra aún válida: quedan como metadatos de scheduler. Fallo posterior sí invalida datos antiguos del bloque, excepto edades y flags diagnósticos expresamente definidos.

Con F y M aislados, error/expiración/no ejecutado podrían verse iguales. S evita esa ambigüedad; reason_code detalla fuera del modelo. Un frame sin detecciones tras excluir traffic light es OK_EMPTY para el vocabulario de esta propuesta, no ausencia de cámara.

### 5.3 Índices de entrada completa, si se concatena

- F[i] ocupa i, 0≤i≤132.
- M[i] ocupa 133+i, índices 133–265.
- S[c,k] ocupa 266+7c+k, índices 266–307.
- Rangos de estado: YOLO 266–272; color 273–279; Depth 280–286; SegFormer 287–293; GPS 294–300; navegación 301–307.

Estas fórmulas asignan un índice exacto a **cada una de las 308 entradas**. Campos de edad son diagnóstico, no autorización para usar features expiradas. La validación futura debe verificar M=0⇒F=0, finitud, grupos one-hot, sumas y rangos; no imputar un fallo con una clase negativa.

## 6. Sincronización y disponibilidad: requisitos antes de recopilar

Valores propuestos de máxima edad de evidencia: YOLO/color 1,5 s; Depth/SegFormer 4 s; GPS 15 s; actualización de contexto de maniobra 15 s. Los primeros límites son **propuestas**, no reglas productivas ni umbrales de seguridad validados. Se eligieron considerando scheduler nominal 450/1.800/2.000 ms y requieren piloto de latencias. Un exceso invalida evidencia, nunca justifica tratarla como reciente.

As-of t: seleccionar únicamente resultados que ya habían terminado a t, de la misma sesión/generación; nunca el frame más próximo que terminó después de t. No interpolar muestras futuras de GPS o percepción. Cada fuente tiene su propio source_frame_id, tiempo de captura y de disponibilidad. generation solo evita cruce de ciclo de vida, no alinea frames.

**Brechas actuales bloqueantes para una colección definitiva:**

1. YOLO vacío no tiene timestamp de resultado. Depth/SegFormer datan finalización, no captura, y no comparten frame_id ni reloj monotónico de captura con YOLO. No afirmar que su edad DateTime actual mide antigüedad real de la escena.
2. Los stopwatches de servicios no son automáticamente una base monotónica compartida. No restar tiempos de distintos relojes, ni reconstruir captura exacta como timestamp−totalTime.
3. latestDepth puede mantenerse tras cambios de generación; latestSegmentation puede tener available=true aunque el coordinador haya marcado fallo después. Cruzar generation, estado vigente y timestamps.
4. No existe ComponentResult uniforme que distinga todas las razones de null. El futuro registrador/adaptador necesitará capturar eventos de aceptación, omisión y error; hoy no deben etiquetarse por conjetura.
5. CameraPreviewScreen posee AnalysisCoordinator; NavigationScreen crea/posee NavigationCoordinator. No se observa actualmente un snapshot global simultáneo cámara+navegación ni un recorder común. La ausencia de GPS en una sesión de cámara no prueba que el usuario no navegue.
6. Orientación y tercios son relativos al teléfono. Hace falta un protocolo de sujeción/orientación; no hay calibración persona↔cámara que convierta tercios visuales en corredores transitables.

Resolver estas brechas requerirá **otra tarea autorizada** de adquisición/metadatos, sin entrenar ni modificar modelos base. Este documento no las implementa. No llenar las brechas con datos sintéticos, “timestamps de captura” ficticios ni máscaras inferidas de una pantalla.

Futuro registro mínimo: capturado_monotonic_us, completed_monotonic_us, available_at_monotonic_us, source_frame_id, generation por fuente y t de decisión. GPS conservará tiempo de medición del proveedor y su recepción monotónica, con política de correspondencia/reloj. Un cambio de reloj o timestamp futuro se marca inválido; no se convierte en edad cero silenciosa.

**Decisión de infraestructura aprobada el 16 de octubre de 2026:** CameraImage no expone el instante del sensor. Para esta fase se permite usar la recepción del callback como referencia temporal **estimada**, declarada mediante time_basis=callback_receipt_estimate. capture_monotonic_us permanece null; no se inventa captura física. Las edades visuales 129–131 se calculan desde esa referencia estimada y no representan la latencia anterior a la recepción. La opción conservadora sin estimación mantiene máscaras visuales a cero cuando falta captura. Esto no convierte la estimación en una medición del sensor ni valida físicamente los TTL. Véase FUSION_DATA_COLLECTION.md para la implementación y sus límites.

## 7. Qué debe aprender la primera fusión

Sustituir [OBSTACULO, SEMAFORO, NAVEGACION, ENTORNO] por **tres canales no exclusivos**:

1. object_information: información de objetos observados.
2. spatial_environment: estructura visual/Depth relativo/segmentación.
3. route_guidance: información de la ruta/GPS.

Recomendación: **dos tareas supervisadas por canal: relevancia y urgencia de comunicación**. Prioridad se deriva después de ambas; no entrenar una “ponderación correcta” sin ground truth, ni forzar softmax de pesos que sumen 1. Los tres canales pueden ser importantes o los tres irrelevantes. Esto no selecciona una ruta segura, una clase nueva ni un objeto particular.

**Política de anotación aprobada el 17 de octubre de 2026:** el protocolo
`navi_fusion_human_5level_v1` sustituye la rúbrica provisional de tres niveles,
la regla de urgencia no aplicable cuando relevance=0 y la propuesta asociada de
12 logits. No se selecciona ni implementa una arquitectura de salida entrenable.
El esquema de entrada `navi_eyes_fusion / 2.0.0-draft1` y sus 308 entradas no cambian.

Cada anotación FINAL exige exactamente seis juicios humanos independientes:
`object_relevance`, `object_urgency`, `environment_relevance`,
`environment_urgency`, `navigation_relevance`, `navigation_urgency`.
Solo admiten 0.00=ninguna, 0.25=baja, 0.50=media, 0.75=alta, 1.00=crítica.
Relevancia significa utilidad para la tarea; urgencia, prioridad temporal de
comunicar. relevance=0 no rellena ni restringe automáticamente urgency.

0.00 es un juicio humano de ausencia, nunca desconocido/no evaluable.
Si falta evidencia para uno o más targets, la anotación permanece PENDING o
EXCLUDED con motivo explícito y valores no evaluados null; nunca se rellena
con cero. Ninguno de esos estados constituye etiquetado FINAL para entrenamiento.
Las capturas originales conservan sus targets null y máscaras de targets cero;
las anotaciones se guardan por separado bajo su protocol_version independiente.
No convertir esas máscaras de captura en seis labels negativos ni reutilizar
la antigua propuesta ordinal como si definiera esta nueva rúbrica.
Véase [FUSION_ANNOTATION_PROTOCOL.md](FUSION_ANNOTATION_PROTOCOL.md).

No añadir un séptimo target “prioridad” duplicado: evaluar ranking entre canales a partir de urgencia y relevancia anotadas. Criterio inicial para evaluación de orden: urgencia entre relevantes y luego relevancia, dejando empate como empate. Una futura política de emisión necesitará abstención, límites de repetición y salvaguardas; **no se implementa ni se autoriza ahora**.

Los labels deben referirse a información que estos inputs pueden sostener. Si el annotator ve un hueco no observable por los componentes, registrar limitación/ocultamiento y excluir ese target, no enseñar a inferirlo desde ceros. Evaluar además cobertura de percepción: enmascarar un target no debe ocultar una carencia del sistema. Model confidence y máscaras no equivalen a seguridad.

Color puede ayudar a describir el objeto de referencia, pero no identifica el estado de un semáforo. Relevancia de objetos pequeños puede aprenderse de agregados, pero la referencia por área no identifica necesariamente ese objeto: no etiquetar una salida de selección individual que el vector no representa.

## 8. Estructura de una fila del dataset futuro

**Especificación de tipos, no fila de datos, no dataset generado.** Formato sugerido: Parquet/Arrow con listas de longitud fija; también es posible JSONL validado durante piloto. Esto no prescribe una librería ni se implementa.

~~~text
schema_id                    string = navi_eyes_fusion
schema_version               string = 2.0.0-draft1
feature_manifest_hash        string
extractor_version            string
scenario_id                  pseudonymous string
session_id                   pseudonymous string
leakage_group_id              pseudonymous string
sample_id                    unique string
timestamp_utc                timestamp
decision_monotonic_us        int64 relative to session
features                     fixed_size_list<float32,133>
availability_masks           fixed_size_list<uint8,133>
component_status_masks       fixed_size_list<uint8,42>
source_metadata              struct per six source slots:
  source_frame_id / generation / capture / completion / available_at
  status / reason_code / age_us / quality_flags / saturation_flags
model_versions               hashes of five components/config/filter/normalizers
reference_object_metadata    COCO label/id + source detection key, optional audit
target_schema_version        string
target_relevance             nullable ordinal[3]
target_communication_urgency  nullable ordinal[3]
target_masks                 uint8[6]
annotation_metadata          rubric_version / pseudonymous raters / agreement
collection_protocol_version  string
evidence_reference           optional restricted reference, not an input
partition_manifest_version   string
~~~ 

schema_id no contiene nombres de personas/lugares; IDs/UTC/procedencia/targets no entran a F. Definir generación de claves de detección reproducible porque no existe trackingId. No guardar RGB prestado sin copia ni lifecycle adecuado; el archivo con evidencia requiere consentimiento/retención por separado. Por defecto no incluir latitud/longitud, dirección, nombre del destino o identificador físico del dispositivo en el dataset numérico. Agrupar recorridos seudónimamente en un registro de colección separado; no reconstruir ubicación a partir de features.

No guardar una lista de features en cualquier orden: manifest contiene índice, nombre, definición, rango, gate de máscara, escala, grupos COCO y KEEP ADE20K. Hashear manifiesto y versiones de modelos/configuración. Modelo entrenado debe rechazar schema/longitud/hash incompatibles; no truncar ni rellenar a 181.

Para reproducir extracción hacen falta resúmenes/observaciones de origen versionados o una referencia controlada a ellos; solo F no permite regenerar una taxonomía distinta. No recolectar imágenes por defecto; acordar qué evidencia mínima permite auditoría y anotación ética. No registrar datos antes de tener protocolo/consentimiento.

Colección propuesta: snapshots causales a una cadencia inicial máxima de 1 Hz y eventos de cambio, no una fila por frame de cámara sin límite. Congelar selección/muestreo; registrar source IDs repetidos y ponderar por episodio para que el carry-forward de Depth no multiplique artificialmente evidencia. Esa cadencia tampoco es una medición o decisión implementada.

## 9. Prevención de leakage y evaluación

- **Nunca split aleatorio por frames.** Todos los frames, ventanas solapadas y resultados arrastrados de una captura permanecen en el mismo grupo.
- Agrupar al menos recorrido/escenario/sesión; recorridos repetidos del mismo corredor/sitio, participantes y escenas reutilizadas se unen en grupos de fuga conectados. No basta cambiar scenario_id para repartir el mismo lugar entre train y test.
- Antes de entrenar, crear manifiesto inmutable de grupos train/validation/test, aproximadamente 70/15/15 por grupos si su cantidad lo permite; representatividad de escenarios pesa más que proporciones exactas. Si hay pocos grupos, no presentar una validación sólida por tener muchos frames.
- Hacer split **antes** de muestrear ventanas, normalizar con datos, balancear o crear derivados. Duplicados perceptuales/eventos compartidos se detectan antes del congelamiento y permanecen juntos. Separación temporal dentro de una misma sesión no sustituye separación de escenarios.
- No usar timestamp absoluto, GPS absoluto, nombres, IDs, versión del split, texto del annotator, etiquetas o estado de una política de alertas como features. Edad relativa sí es calidad de evidencia; auditar que su patrón no sea atajo de etiquetas.
- Constantes de normalización se congelan antes del test; cualquier ajuste basado en datos utiliza solo entrenamiento. Test no decide taxonomía, TTL, hiperparámetros ni calibración.
- Annotators evalúan evidencia causal hasta t y la tarea fijada, no frames futuros o reacción posterior del usuario. Si en otra versión el target es predictivo, exigir horizonte explícito y embargo temporal entre particiones; no introducirlo silenciosamente aquí.
- Sin labels generados por una regla que ya usa “confidence×area” o urgencia de maniobra: el modelo solo imitaría esa regla. Usar anotación humana independiente, doble revisión, acuerdo ordinal y adjudicación; mantener incertidumbre sin completar falsos ceros.
- Incluir sesiones reales de iluminación, interiores/exteriores, densidades y fallos variados. No provocar riesgo para obtener etiquetas. Ausencia de componente no es automáticamente entorno sin información.
- Métricas propuestas: macro-F1 y error ordinal de relevancia/urgencia por canal, recall de alta urgencia comunicativa, calibración por umbral, ranking entre canales con etiquetas válidas y tasa de abstención. Reportar por escenario, no solo micro-promedio por frame; intervalos por bootstrap de grupos.
- Ablations: sin color, sin Depth, sin segmentación, solo navegación y solo objetos; comparar con baseline de reglas transparente. Medir aporte de referencia/agrupación, saturación y errores de cada componente. Una mejora numérica no demuestra seguridad física.
- Test final sellado; investigar fallos requiere una nueva iteración/desarrollo y eventualmente otro test no visto. No reutilizar material de evaluación previa para entrenar sin romper explícitamente ese protocolo histórico.

## 10. Incorporación posterior del semáforo sin romper contratos

No hay huecos en v2 ni salida de semáforo inactiva. El modelo especializado se añadirá **como última integración y en otro schema mayor** (por ejemplo v3), después de auditar su contrato real y validación propia. No se diseña aquí su estado/clases ni se integra.

Puede conservarse el prefijo F[0..132] de v2 en v3 si sus semánticas permanecen idénticas y anexar el bloque real nuevo; las máscaras/status y dimensión completa cambiarán según un nuevo manifiesto. Un modelo v2 **no acepta** ese vector extendido: debe ejecutarse con el extractor v2 o entrenarse/publicarse un modelo v3 explícito. Añadir features por padding no añade capacidad aprendida.

Datos históricos sin ese componente permanecen con su schema original; una migración autorizada puede marcarlo no ejecutado/no disponible en v3, nunca asignar rojo/verde/desconocido como si se hubiera observado. No rellenar targets de semáforo para esos registros. No activar semáforo a partir del color de YOLO ni volver a incluirlo en other para mantener compatibilidad aparente. Las salidas también se versionan si se incorpora un canal comunicativo nuevo.

## 11. Decisiones pendientes antes de recopilar el dataset definitivo

1. Acordar la tarea/usuarios y el vocabulario de relevancia/urgencia con especialistas: no hay una etiqueta universal sin contexto de uso.
2. Resolver snapshot simultáneo cámara+navegación, IDs/tiempos de captura, razones de omisión y relojes compartidos en una tarea separada.
3. Evaluar en piloto real TTL 1,5/4/4 s y saturaciones 5 objetos, 5 m/s, 10 km, 2 h, 500 m, 100 m. Son propuestas reproducibles pero aún no calibradas.
4. Confirmar taxonomía de nueve grupos y la pérdida de detalle del ancla única; si se requiere priorizar objetos individuales, este target/codificación no basta.
5. Verificar utilidad incremental del color y comportamiento desconocido/ROI; brillo no indica semáforo.
6. Delimitar datos de navegación: contexto fresco/progreso real frente a ruta solo cargada, sin geometría o detenida. No copiar máscaras locales como verdad de frescura.
7. Protocolo de sujeción/cámara, diversidad de personas/recorridos y consentimiento/retención/anotación con evidencia mínima.
8. Definir grupos de fuga, número de escenarios independientes y test sellado antes de capturar material destinado al entrenamiento.
9. Congelar manifiesto y targets solo después del piloto metodológico. No llamar “definitivo implementado” a este RFC ni comenzar entrenamiento por disponer de una tabla.

## 12. Inventario de archivos inspeccionados

Rutas relativas a navi_eyes; lectura únicamente:

- lib/config/detection_config.dart; lib/config/detection_class_filter.dart.
- lib/models/detected_object.dart; color_observation.dart; depth_observation.dart; segmentation_observation.dart; location_observation.dart; navigation_observation.dart; navigation_features.dart; navigation_route.dart; navigation_destination.dart.
- lib/services/detection/object_detection_service.dart; yolo_output_decoder.dart; detection_math.dart.
- lib/services/color/color_analyzer.dart.
- lib/services/depth/depth_summary.dart; depth_analysis_service.dart; depth_preprocessor.dart; depth_inference_bridge.dart.
- lib/services/segmentation/segmentation_contract.dart; segmentation_summary.dart; segmentation_analysis_service.dart; segmentation_preprocessor.dart.
- lib/services/analysis/analysis_coordinator.dart.
- lib/services/location/location_service.dart.
- lib/services/navigation/navigation_coordinator.dart; navigation_math.dart.
- lib/screens/camera_preview_screen.dart; lib/services/camera/camera_service.dart.
- android/app/src/main/kotlin/com/navieyes/navi_eyes/SegmentationLiteRtRunner.kt (resumen nativo).
- docs/MULTI_MODEL_ARCHITECTURE.md; MODEL_SELECTION.md; dataset/README.md.
- test/segmentation_integration_test.dart; depth_integration_test.dart; gps_navigation_test.dart (contratos consultados, sin modificación ni nueva ejecución).

La auditoría es estática del código actual, no un nuevo benchmark ni captura en S24 FE. Se revisó consistencia de índices y dimensiones de este documento. No se generó ninguna fila de dataset, modelo, entrenamiento o integración productiva.

