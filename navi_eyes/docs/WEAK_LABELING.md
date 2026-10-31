# Supervisión débil (plan B)

`tool/navi_dataset/weak_labels.py`, `label_source = "weak_rule_v1"`.

**Solo se usa si el equipo lo pide**, con `--labels weak`. Por defecto el
entrenamiento usa etiquetas humanas. El plan B existe por si no se alcanzan
suficientes segmentos anotados antes de la entrega.

## Garantías

- Las etiquetas débiles **no son juicios humanos**: se calculan al entrenar, no
  se escriben en el dataset (su fila no admite `label_source`) y nunca se mezclan
  con anotaciones FINAL. En cada pliegue, también las filas con etiqueta humana se
  entrenan con su etiqueta débil.
- La evaluación es **siempre contra etiquetas humanas** de grupos excluidos del
  entrenamiento. Sin etiquetas humanas no hay evaluación válida.
- Se reporta aparte `rule_fit`, marcado «ajuste a la regla, no rendimiento»: cuánto
  imita el modelo a la regla, que no dice nada sobre el juicio humano.
- `metrics.json`, `predictions.csv` y las figuras llevan `weak_rule_v1`.

## Reglas

Asignan los niveles 0, 0,25, 0,5, 0,75 y 1. La primera que se cumple gana.
Son criterios del equipo, deliberadamente más graduales que BH.

**Objeto** (grupos de peligro; `cerca` = `depth_front` ≥ 0,45)

| Condición | Relevancia | Urgencia |
|---|---:|---:|
| Al frente y `depth_front` ≥ 0,8 | 1,00 | 1,00 |
| Al frente con área ≥ 0,02, o al frente y cerca | 0,75 | 0,75 si cerca; si no, 0,50 |
| Al frente | 0,50 | 0,25 |
| A un lado | 0,50 | 0,25 si cerca; si no, 0 |
| Solo objetos menores | 0,25 | 0 |
| Nada | 0 | 0 |

**Entorno** (`peligro` = escaleras o calzada)

| Condición | Relevancia | Urgencia |
|---|---:|---:|
| Sin SegFormer | 0 | 0 |
| Peligro ≥ 0,35 al frente | 1,00 | 0,75 |
| Peligro ≥ 0,15 al frente, o pared/puerta/reja ≥ 0,5 al frente | 0,75 | 0,50 |
| Peligro ≥ 0,15 en alguna zona | 0,50 | 0,25 |
| Lo demás | 0,25 | 0 |

**Navegación**

| Condición | Relevancia | Urgencia |
|---|---:|---:|
| Sin navegación activa | 0 | 0 |
| Activa, maniobra sin dato | 0,50 | 0,25 |
| Maniobra ≤ 20 m | 1,00 | 1,00 |
| Maniobra ≤ 50 m | 0,75 | 0,75 |
| Maniobra ≤ 100 m | 0,75 | 0,50 |
| Más lejos | 0,50 | 0,25 |

## Uso

```powershell
cd navi_eyes/tool
py -3.10 -m navi_dataset train-pilot DATASET --out RESULTADOS --labels weak
# con filas sin anotar para entrenar (nunca para evaluar):
py -3.10 -m navi_dataset train-pilot DATASET --out RESULTADOS --labels weak --weak-exports EXPORT... --groups leakage_groups.json
```

## Cómo interpretarlo

Un modelo entrenado con estas reglas aprende, como mucho, las reglas. Si supera a
los baselines contra las etiquetas humanas, indica que las reglas capturan algo del
juicio humano, no que el modelo sepa más que ellas. Debe presentarse siempre como
plan B y nunca como entrenamiento con etiquetas humanas.
