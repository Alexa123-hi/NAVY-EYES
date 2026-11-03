# Entrenamiento piloto del modelo de pesos

Fecha: 30 de octubre de 2026. Compara baselines con un dataset pequeño de
etiquetas humanas. **No despliega nada:** el modelo no se usa en la app, no hay
shadow mode ni WeightedPolicy, y SafetyRules sigue por encima de cualquier
modelo. Estado de los datos: dataset real 0 hasta grabar y anotar las sesiones.

## Antes de cada captura

- No grabar mientras el teléfono carga ni por encima de estado térmico 2.
- Si se calienta, dejarlo enfriar 2–3 minutos entre sesiones.
- Batería por encima de 40 % al empezar.
- No salir de la app ni cambiar de aplicación durante una captura: la sesión se
  detiene, y con poca memoria Android puede cerrar la app en segundo plano.

Para ver el estado térmico con el teléfono conectado:

```powershell
adb shell "dumpsys thermalservice | grep 'Thermal Status'"
```

## 1. Pipeline

Desde `navi_eyes/`, con Python 3.10 (numpy y matplotlib):

```powershell
py -3.10 tool/pilot_pipeline.py                  # copia del teléfono con adb
py -3.10 tool/pilot_pipeline.py --exports CARPETA    # sin teléfono
powershell -ExecutionPolicy Bypass -File tool\pilot_pipeline.ps1   # lo mismo en Windows
```

Pasos: adb export → verify-export → grupos → build → verify-dataset → report →
train-pilot → `results/pilot_<fecha>/`. Los datos de trabajo quedan en
`pilot_work/`, ignorado por Git.

Se detiene con un mensaje claro si:

| Situación | Qué hacer |
|---|---|
| No hay teléfono | Conectarlo y autorizar la depuración USB |
| Sesiones sin sellar | Revisarlas; `--allow-unsealed` sigue sin ellas |
| Segmentos sin anotación completa | Terminar y **volver a exportar** (`--allow-incomplete` los ignora) |
| Un solo anotador por segmento | `--single-annotator` (ver abajo) |
| Menos de 3 leakage groups | Grabar más escenarios distintos |
| Cambió el manifest respecto al build congelado | No mezclar: revisar el cambio |

**La exportación es una foto:** lo anotado después no está en ella, y la app no la
sobrescribe. Si se exportó antes de terminar, la app lo avisa. Para repetirla:

```powershell
adb shell run-as com.navieyes.navi_eyes rm -rf no_backup/fusion_exports
```

(borra solo copias derivadas; las sesiones originales quedan intactas). Luego
«Exportar todas las sesiones selladas».

### Un solo anotador (`--single-annotator`)

Fuera de las reglas aprobadas de consenso y solo si se pide: un segmento cuya
única anotación vigente es una FINAL usa esos valores como target
(`single_annotator`). Si otra persona dejó una PENDING o EXCLUDED, no se toma; con
dos o más FINAL se aplica el consenso normal. El acuerdo entre anotadores **no se
mide**: `metrics.json` y `dataset_manifest.json` lo marcan, las figuras llevan
«1 anotador» y no se genera `acuerdo_anotadores.png`. Hay que reportarlo como
limitación: sin acuerdo no hay techo práctico con el que comparar el error.

### Qué sesiones entran

La referencia está en `docs/PILOT_FROZEN_BUILD.md`. Una sesión se excluye, con
aviso y sin borrarla, si: está en `excluded_scenarios` (`pilot_corridor_01`), es
`prueba_frecuencia_*` (solo va a `capture_rate.json`), su escenario no está en la
tabla, o es de otro build (`app_build_id`, extractor, modelos o manifest
distintos). `app_build_id` es necesario porque builds que no tocan modelos ni
extractor tienen las mismas huellas de procedencia. La lista queda en
`excluded_sessions.json`.

| `scenario_id` | Grupo |
|---|---|
| `corredor_*` | group_001 |
| `puerta_*` | group_002 |
| `escaleras_*` | group_003 |
| `anden_obstaculos_*` | group_004 |
| `anden_navegacion_*` | group_005 |
| `cruce_*` | group_006 |
| `parqueadero_*` | group_007 |
| `abierto_*` | group_008 |

Si `pilot_work/leakage_groups.json` existe, lo ya asignado no se toca; las sesiones
nuevas se añaden según la tabla. Agrupar por tipo de escenario significa que el
pliegue de un grupo evalúa un **tipo de escenario no visto**: es más exigente que
evaluar otra sesión del mismo tipo.

## 2. Protocolo de `train-pilot`

```powershell
cd tool
py -3.10 -m navi_dataset train-pilot DATASET --out RESULTADOS [--labels human|weak]
```

- **Validación:** leave-one-group-out por `leakage_group_id`; GroupKFold de 10
  pliegues con más de 10 grupos. Mínimo 3 grupos.
- **Sin fuga:** en cada pliegue el escalado, las medias y alpha se ajustan solo con
  los grupos de entrenamiento. Alpha se elige con validación interna anidada entre
  0,01 y 10.000.
- **`sample_weight`** en el ajuste y en las métricas: cada segmento pesa lo mismo.

| Modelo | Qué es | Para qué está |
|---|---|---|
| B0 | Media de cada target | Piso: no mira las entradas |
| B1 | Mediana de cada target | Piso robusto a valores extremos |
| B2 | Ridge con 175 entradas (máscaras y estados) | ¿Basta con saber qué fuentes funcionan? |
| BH | Heurística ([HEURISTIC_BASELINE.md](HEURISTIC_BASELINE.md)) | Lo que ya hace la política |
| B3 | Ridge con las 308 entradas | El candidato |

No se entrena MLP: con tan pocos segmentos no se podría evaluar.

## 3. Salidas

`metrics.json` (hash del dataset, semilla, versiones, comando, grupos, segmentos,
filas, `label_source`, «PILOTO»), `predictions.csv`, `quality_report.json`,
`tables/`, `excluded_sessions.json`, `capture_rate.json` y las seis figuras, todas
con «PILOTO» y el número de segmentos humanos.

| Figura o métrica | Cómo leerla |
|---|---|
| **MAE** | Error medio en la escala 0–1: 0,25 equivale a un nivel de la escala |
| **RMSE** | Como el MAE, pero castiga más los errores grandes |
| **IC 95 %** | Bootstrap remuestreando grupos. Con pocos grupos será ancho: si dos intervalos se solapan mucho, no hay diferencia demostrada |
| `mae_por_target_baselines.png` | B3 solo aporta si baja de B0, B1 y B2 de forma clara |
| `acuerdo_anotadores.png` | Techo práctico: un modelo no debería parecer mejor que el acuerdo entre personas |
| `distribucion_targets.png` | Si casi todo es 0, B0 y B1 parecerán buenos sin aprender nada |
| `disponibilidad_fuentes.png` | Si una fuente falla mucho, sus features casi no aportan |
| `importancia_por_fuente.png` | % de la suma de \|coef\| de B3, con entradas estandarizadas. Es asociación, no causa; entradas correlacionadas reparten su peso |
| `error_por_escenario.png` | Qué tipo de escenario, cuando no se ve al entrenar, es más difícil |

## 4. Límites

- Es un **piloto**: pocos segmentos y a lo sumo 8 grupos. Sirve para validar el
  proceso y detectar problemas, no para afirmar rendimiento.
- Todos los datos vienen de un teléfono, una ciudad y pocas personas.
- Dos anotadores pueden compartir sesgos; el consenso no es una verdad absoluta.
- Las filas de un segmento comparten target y están correlacionadas en el tiempo.
- Las etiquetas valoran comunicación; un buen MAE no demuestra que el anuncio ayude
  a una persona con discapacidad visual. Eso requiere evaluación con usuarios.
- Comparar varios modelos con los mismos pocos grupos favorece el azar: no elegir
  un ganador por diferencias pequeñas.
- Los marcadores de eventos son visibles durante la anotación, sin abrir la
  evidencia, y no cuentan en `evidence_consulted`. Pueden influir en el juicio del
  anotador; esa influencia no se mide.
- Cada grupo es un tipo de escenario, así que la validación mide la generalización
  a **tipos de escenario no vistos**, no a otra sesión del mismo tipo. Con a lo sumo
  8 grupos, los intervalos serán anchos.

## 5. Cómo reportarlo

Citar siempre: «PILOTO», número de segmentos, grupos y anotadores, `label_source`,
hash del dataset, IC 95 % y el acuerdo entre anotadores. Si se usa `--labels weak`,
decirlo y mostrar el ajuste a la regla por separado.
