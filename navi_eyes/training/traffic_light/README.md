# Clasificador de semáforos: entrenamiento, reproducción y evaluación

Todo lo necesario para entrenar, reproducir y medir la red de semáforos que usa
la app (`assets/models/semaforo_colombia.json`). La descripción del modelo está
en [`docs/TRAFFIC_LIGHT_CURRENT_MODEL.md`](../../docs/TRAFFIC_LIGHT_CURRENT_MODEL.md).

| Ruta | Qué es |
|---|---|
| `RedNeuronal_Semaforos_colombia.ipynb` | Cuaderno original con sus salidas, **sin modificar** (SHA-256 `c6a363ec…aa192`) |
| `dataset_semaforos_colombia/` | 3.397 recortes: `entrenamiento/` (2.408) y `prueba/` (989), `metadatos.csv`, `README.md` |
| `reproduce.py` | Ejecuta el cuaderno sin cambiar su lógica y compara los pesos con el asset de la app |
| `evaluate.py` | Mide el modelo congelado de la app sobre cualquier carpeta etiquetada por clase |
| `tests/` | Pruebas del evaluador |
| `results/` | Reproducción independiente (`metricas.json`, `predicciones.csv`, 3 PNG) |
| `results/reproduction_check/` | Comparación de pesos de `reproduce.py` (`weight_comparison.json`; el `.log` no se versiona) |
| `results/app_model_test_split/` | `evaluate.py` sobre `prueba/` con el modelo de la app |

## Dataset

- `metadatos.csv`: SHA-256 `30f743ac548163fb82e541b6a87dc854c9fd12b0c65fff431a855b4b0d6cd013`.
- Conteo: entrenamiento 2.408 (rojo 581, amarillo 257, verde 454, apagado 431,
  peatonal_rojo 375, peatonal_verde 310); prueba 989 (247, 102, 214, 169, 148,
  109). Tamaño: ~20,6 MB.
- Licencia: fotos de Mapillary, **CC BY-SA 4.0**. `metadatos.csv` guarda autor y
  URL de cada foto, necesarios para la atribución: no se debe borrar ni separar
  de las imágenes. También guarda ciudad, esquina y coordenadas de la foto
  original de Mapillary (datos públicos de la plataforma, no del usuario).
- La carpeta original entregada tenía una copia anidada idéntica
  (`dataset_semaforos_colombia/dataset_semaforos_colombia/`); aquí se versiona
  una sola copia.
- Este dataset es **solo** del clasificador de semáforos. No tiene relación con
  el dataset del modelo de pesos (`tool/navi_dataset`) ni con `dataset/`.

## Reproducir el entrenamiento (~7–8 min en CPU)

```powershell
# Desde navi_eyes/ (Python 3.10 o 3.11)
py -3.10 -m pip install -r training/traffic_light/requirements.txt
py -3.10 training/traffic_light/reproduce.py --out $env:TEMP\semaforos_repro
```

- Ejecuta las celdas de código en orden con el backend «Agg» de matplotlib
  (cada `plt.show()` se guarda como PNG). La celda 14 (prueba externa de
  Wikimedia Commons, 16 fotos) se omite si falta `prueba_colombia/`, que no se
  entregó.
- Semillas del cuaderno: `RandomState(0)` para el aumento de datos y
  `random.seed(1..5)` para cada una de las 5 redes (pesos iniciales y orden de
  las observaciones).
- Escribe en `--out`: `modelo_semaforos_colombia.npz`,
  `semaforo_colombia_reproducido.json` (formato de la app),
  `weight_comparison.json`, `ejecucion.log` y `figures/`. **Nunca reemplaza el
  asset.**
- Resultado verificado el 30-10-2026 (Python 3.10.11, NumPy 2.2.6, Pillow
  12.2.0, matplotlib 3.10.9, Windows): **los pesos reproducidos son idénticos
  bit a bit al asset** (`max |Δ| = 0` en W1, W2, Wb1, Wb2, media y
  desviación; mismas clases, sesgo, porcentaje de píxeles y rango azul), en
  437,9 s. Ver `results/reproduction_check/weight_comparison.json`.
- El cuaderno original corrió con Python 3.11.9; sus versiones de NumPy y
  Pillow no quedaron registradas.

## Evaluar el modelo congelado

```powershell
py -3.10 training/traffic_light/evaluate.py CARPETA --out SALIDA [--app-log recortes.csv]
```

`CARPETA` tiene una subcarpeta por clase: `rojo/ amarillo/ verde/ apagado/
peatonal_rojo/ peatonal_verde/`. Las etiquetas las pone una persona al
ordenar los recortes.

- Misma inferencia que la app: las 395 características se calculan con la
  celda del cuaderno que define `extraer_caracteristicas`, se normalizan con el
  JSON, se promedian las 5 redes en el recorte y su espejo, y si la mayor
  salida es menor que 0,4 la predicción es `desconocido`. Una prueba verifica
  que da las mismas características y probabilidades (±1e-6) que el cuaderno
  en los 12 recortes de `test/fixtures/semaforo`.
- Salidas: `predictions.csv`, `metrics.json` (accuracy con y sin umbral, tasa
  de desconocido, precisión/recall/F1 por clase, macro-F1, confusiones
  críticas rojo↔verde y peatonal↔vehicular, matriz 6×7, SHA-256 del modelo y
  del cuaderno, fecha, comando y versiones) y `confusion_matrix.png`.
- `--app-log`: el `recortes.csv` del teléfono; añade la predicción que dio la
  app a cada recorte y cuenta cuántas coinciden.
- `desconocido` cuenta como error: la app no anuncia color en ese caso.

Pruebas: `py -3.10 -m unittest discover -s training/traffic_light/tests`.

## Prueba de campo (Villavicencio, Samsung S24 FE)

1. En la app: Inicio → «Modo técnico / desarrollo» → activa «Guardar recortes de
   semáforo (prueba de campo)». Empieza apagado cada vez que se abre la app.
2. Usa «Explorar entorno» o la navegación apuntando a los semáforos. Cada
   recorte que YOLO entrega a la red se guarda tal cual lo recibe la red, con su
   predicción, en `no_backup/traffic_light_field/campo_<fecha_hora>/`
   (`recorte_00001.png`… y `recortes.csv`). Tope: 3.000 por prueba.
3. Apaga el interruptor al terminar.
4. Copia al PC (build debug):
   ```powershell
   adb exec-out run-as com.navieyes.navi_eyes tar -c no_backup/traffic_light_field > semaforos_campo.tar
   tar -xf semaforos_campo.tar
   ```
5. Una persona ordena los PNG en subcarpetas por clase **mirando la imagen,
   no la predicción**. Los que no son semáforos o no se distinguen van a
   `descartados/`, que el evaluador ignora.
6. Evalúa:
   `py -3.10 training/traffic_light/evaluate.py CARPETA_ORDENADA --out resultados_campo --app-log no_backup/traffic_light_field/campo_.../recortes.csv`

Los recortes de campo **no** se versionan en el repo y **nunca** entran al
dataset del modelo de pesos.
