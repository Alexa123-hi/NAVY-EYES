# Baseline heurístico BH

`tool/navi_dataset/heuristic_baseline.py` (`navi_heuristic_baseline_v1`).

BH responde una pregunta: si solo tuviéramos la política actual, ¿qué tan cerca
quedaría de lo que juzgan las personas? Es un **predictor para comparar**. Nunca
se usa como target, nunca se escribe en el dataset y no cambia SafetyRules, P0–P3
ni HeuristicPolicy, que siguen funcionando igual en la app.

## Cómo se calcula

Por cada fila de 308 entradas se asigna un nivel por canal (objeto, entorno,
navegación) y cada nivel se traduce a relevancia y urgencia. Solo usa las 308
entradas: una feature con máscara 0 es «sin dato», nunca 0, así que una
profundidad no disponible no cuenta como «cerca».

| Nivel | Significado en la política | Relevancia | Urgencia |
|---|---|---:|---:|
| P0 | Interrumpe: peligro inmediato | 1,00 | 1,00 |
| P1 | Prepararse; espera a lo que suena | 0,75 | 0,75 |
| P2 | Informativo | 0,50 | 0,25 |
| P3 | Solo contexto | 0,25 | 0,00 |
| Nada | Sin candidato | 0,00 | 0,00 |

Esta tabla es **un juicio del equipo, sin calibrar**: la política ordena avisos,
no produce valores en [0,1]. Justificación: P0 corta cualquier locución (máximo en
ambos); P1 no se descarta y va con la ruta (alta); P2 se dice si hay espacio (media
y poco urgente); P3 solo se narra (baja y sin urgencia).

### Reglas por canal

La primera que se cumple gana. Umbrales de `HazardAlertConfig`
(`lib/services/hazard/hazard_alerts.dart`). «Grupo de peligro» = persona,
vehículo, micromovilidad, animal u obstáculo grande.

| Canal | Nivel | Condición |
|---|---|---|
| Objeto | P0 | Grupo de peligro al frente y `depth_front` ≥ 0,8 (`veryCloseProximity`) |
| | P1 | Grupo de peligro al frente y `depth_front` ≥ 0,45 (`personAheadProximity`), o señal de pare |
| | P2 | Algún grupo de peligro a la vista |
| | P3 | Objetos llevados, peligros pequeños u otros |
| Entorno | P0 | Escaleras ≥ 0,2 o calzada ≥ 0,35 al frente; o pared/puerta/reja ≥ 0,7 con suelo ≤ 0,05 |
| | P1 | Pared/puerta/reja ≥ 0,5 con suelo ≤ 0,35; o escaleras o calzada a un lado |
| | P2 | Puerta, reja o baranda ≥ 0,08 al frente |
| | P3 | SegFormer disponible, sin lo anterior |
| Navegación | P1 | Navegación activa y maniobra a ≤ 20 m |
| | P2 | Maniobra a ≤ 100 m |
| | P3 | Navegación activa, maniobra más lejos |

La guía de navegación nunca es P0 en la app, por eso el canal llega hasta P1.

## Límites

Es una **aproximación de un solo registro**, no la política ejecutada:

- no tiene seguimiento de objetos, tendencia, cooldowns ni el corredor de marcha;
- no ve el texto del anuncio ni qué se dijo antes;
- los 20 m y 100 m de maniobra son elección del equipo, no constantes de la app;
- el semáforo no está en las 308 entradas, así que BH no lo considera;
- SegFormer aporta masa por zona, no la banda cercana/media que usan los avisos.

Por eso, un mal resultado de BH no significa que la política de la app sea mala:
significa que esta traducción a valores se aleja del juicio humano.
