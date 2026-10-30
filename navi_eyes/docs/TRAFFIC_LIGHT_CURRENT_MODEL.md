# Clasificador de semáforos de la app

Fecha: 30 de octubre de 2026. Modelo en uso: `assets/models/semaforo_colombia.json`
(SHA-256 `4feb08ef50622dea4a2adade9ef00acf67f0d6e6a9f6078176493745415f7da5`),
ejecutado por `lib/services/traffic_light/traffic_light_classifier.dart`.
Entrenamiento, dataset y scripts: [`training/traffic_light/`](../training/traffic_light/README.md).

El modelo Autoware MobileNetV2 de `TRAFFIC_LIGHT_MODEL_SELECTION.md` y
`TRAFFIC_LIGHT_MODEL_CONVERSION.md` es una alternativa evaluada que **no** se
integró.

NAVI-EYES es una tecnología asistiva complementaria: el color que anuncia el
semáforo no autoriza a cruzar ni reemplaza el bastón, el perro guía ni el
criterio de la persona.

## 1. Qué hace

YOLO detecta «traffic light». Cada caja se recorta del frame orientado (con un
margen de 15 % por lado y como máximo 160 px de alto) y la red dice una de 6
clases: `rojo`, `amarillo`, `verde` (vehiculares), `apagado` (sin luz visible,
de lado o de espaldas), `peatonal_rojo` y `peatonal_verde`. Si la mayor salida
es menor que 0,4, el resultado es «desconocido» y no se anuncia color.

El anuncio lo hace Ethan con `TrafficLightTracker`/`TrafficLightAnnouncer`:
2 observaciones iguales seguidas, repetición cada 20 s, prioridad al peatonal,
«espera» si se ven rojo y verde a la vez. Va con prioridad de navegación,
después de los peligros (P0) y fuera de SafetyRules. El semáforo **no** forma
parte de las 308 entradas del modelo de pesos (`traffic light` está en
`yolo_excluded`).

## 2. Arquitectura

Red neuronal propia, entrenada desde cero en NumPy (sin transfer learning): la
misma idea del perceptrón de la compuerta AND del curso, ampliada.

- 5 redes independientes (semillas 1–5): 395 entradas → 48 ocultas (sigmoide) →
  6 salidas (sigmoide, no softmax). Unos 96.500 pesos en total.
- Predicción: promedio de las 5 redes, y promedio del recorte con su espejo
  horizontal.
- Entrenamiento: descenso de gradiente observación por observación, error
  cuadrático, tasa 0,02, 60 épocas, pesos iniciales uniformes en [-1, 1] y
  sesgos en 0. Normalización z-score con la media y la desviación del
  entrenamiento (aumentado).
- Aumento (solo entrenamiento): cada foto 8 veces (original, espejo y 6 con
  recorte corrido hasta 10 %, espejo al azar, brillo 0,75–1,25 y contraste
  0,8–1,2). Semilla `RandomState(0)`.

## 3. Las 395 características

Calculadas sobre el recorte en HSV y en gris, idénticas en Python (cuaderno) y
Dart (app); la prueba `test/traffic_light_classifier_test.dart` lo verifica
con 12 recortes a ±1e-3.

| Bloque | Valores | Qué mide |
|---|---|---|
| Resumen de la luz | 35 | Puntaje `saturación × brillo²` (tonos azules 0,52–0,85 → 0); del 0,5 % de píxeles con mayor puntaje: histograma de tono (24), altura (5), intensidad (2); forma de la zona encendida (4) |
| Luz por color | 96 | Dónde brilla el rojo, el amarillo y el verde en una cuadrícula de 4×8 |
| Miniatura en gris | 72 | Recorte reducido a 6×12 y normalizado (forma de la carcasa) |
| Orientaciones de bordes | 192 | 4×8 celdas × 6 direcciones (muñeco frente a círculo) |

## 4. Dataset

3.397 recortes reales de semáforos colombianos, tomados de Mapillary (CC BY-SA
4.0) y revisados a mano: Medellín, Cali, Bogotá, Barranquilla, Cartagena,
Pereira, Bucaramanga y Manizales. `metadatos.csv` (SHA-256
`30f743ac…6cd013`) guarda autor y URL de cada foto para la atribución.

| Clase | Entrenamiento | Prueba |
|---|---:|---:|
| rojo | 581 | 247 |
| amarillo | 257 | 102 |
| verde | 454 | 214 |
| apagado | 431 | 169 |
| peatonal_rojo | 375 | 148 |
| peatonal_verde | 310 | 109 |
| **Total** | **2.408** | **989** |

**Split por esquina (~70 m):** una misma esquina nunca está en entrenamiento y
en prueba; la prueba tiene 325 esquinas. Como máximo 6 fotos por esquina y
clase. Se excluyeron los recortes con rojo y amarillo a la vez, flechas
sueltas, semáforos de bicicleta y los ilegibles. Esto reduce la fuga por fotos
casi idénticas, pero no la elimina: hay fotos de prueba a menos de 30 m de una
esquina de entrenamiento (172 de 989).

## 5. Resultados reproducidos

**Los pesos son reproducibles:** `training/traffic_light/reproduce.py` ejecuta
el cuaderno sin cambios y obtiene pesos idénticos bit a bit al asset de la app
(`results/reproduction_check/weight_comparison.json`).

En la prueba (989 recortes de 325 esquinas no vistas), con el modelo de la app:

| Métrica | Valor | Fuente |
|---|---:|---|
| Accuracy (clase de mayor salida, sin umbral) | **95,1 %** (IC 95 % bootstrap por esquina: 93,1–96,9 %) | `results/metricas.json` |
| Accuracy con el umbral 0,4 de la app (desconocido = error) | 94,7 % | `results/app_model_test_split/metrics.json` |
| Tasa de «desconocido» (umbral 0,4) | 1,6 % (16) | ambos |
| Accuracy sin contar los desconocidos | 96,3 % | ambos |
| Color correcto (peatonal/vehicular indistinto), sin umbral | 97,9 % | `results/metricas.json` |
| Macro-F1 sin umbral / con umbral | 0,954 / 0,958 | ambos |
| Accuracy en entrenamiento | 99,8 % | `results/metricas.json` |

F1 por clase con el umbral de la app: rojo 0,946 · amarillo 0,990 · verde
0,957 · apagado 0,960 · peatonal_rojo 0,940 · peatonal_verde 0,953.

**Confusiones críticas (con umbral):** 1 caso rojo↔verde (un peatonal verde
dicho peatonal rojo; en la dirección segura). 24 casos peatonal↔vehicular: 23
con el color correcto (11 rojos vehiculares dichos peatonales rojos, 6
peatonales rojos dichos rojos vehiculares, 3 verdes vehiculares dichos
peatonales verdes, 3 peatonales verdes dichos verdes vehiculares) y 1 peatonal
verde dicho amarillo. Sin umbral, la reproducción registra 2
rojo↔verde: el segundo (un rojo vehicular dicho peatonal verde) queda bajo 0,4
y la app lo descarta como desconocido.

La reproducción independiente (`results/predicciones.csv`) y la evaluación del
modelo de la app dan la misma clase en los 989 recortes, con probabilidades
iguales hasta su redondeo a 4 decimales.

Figuras: `results/matriz_confusion.png`, `results/f1_por_clase.png`,
`results/curvas_aprendizaje.png` (MSE por época, 5 redes) y
`results/app_model_test_split/confusion_matrix.png` (con la columna
«desconocido»).

## 6. Limitaciones

- **Prueba externa débil: 4/16.** En 16 fotos de semáforos colombianos de
  Wikimedia Commons, recortadas a mano, la red acertó 4 (salida guardada en el
  cuaderno, celda 14). Fallaron sobre todo rojos y verdes dichos `apagado` o
  peatonales. La carpeta `prueba_colombia/` no se entregó, así que esta prueba
  no se pudo reproducir. Indica que el 95,1 % vale para recortes parecidos a
  los de Mapillary y que otro tipo de foto o de recorte puede rendir mucho
  peor.
- **Distribución distinta a la de la app:** los recortes de entrenamiento
  vienen de las cajas de Mapillary; en la app vienen de YOLO26n (cajas más
  sueltas o parciales), del S24 FE, con movimiento, contraluz y de noche. El
  rendimiento real debe medirse con la prueba de campo (sección 7).
- Los recortes de prueba de Villavicencio no existen todavía; no hay ninguna
  cifra de campo.
- Salidas sigmoide independientes: la probabilidad no está calibrada.
- No hay fase «prepárese» (rojo + amarillo), flechas ni semáforos de bicicleta.
- La red no decide cuál semáforo corresponde al cruce de la persona; eso lo
  aproxima el tracker (frente y tamaño).
- La detección de YOLO limita todo: un semáforo no detectado no se clasifica.
  La cifra «23 % → 45 % en 240 fotos» del commit `bbb42f1` no tiene un
  conjunto versionado que la respalde.

## 7. Prueba de campo

Modo técnico → «Guardar recortes de semáforo (prueba de campo)» (apagado por
defecto) guarda cada recorte que la red recibe, con su predicción, en
`no_backup/traffic_light_field/`. Se ordenan a mano por clase y se miden con
`training/traffic_light/evaluate.py` (instrucciones en el README de
`training/traffic_light/`). Implementación:
`lib/services/traffic_light/traffic_light_field_recorder.dart`, conectada en
`PerceptionEngine` sin tocar el clasificador, YOLO ni el extractor de fusión.
Los recortes de campo nunca entran al dataset del modelo de pesos.

Al medir en campo, varios recortes seguidos del mismo semáforo no son
independientes: conviene reportar también por semáforo o por cruce, no solo
por recorte.
