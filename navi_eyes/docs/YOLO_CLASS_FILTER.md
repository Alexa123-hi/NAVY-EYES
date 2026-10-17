# Política de clases YOLO26n

YOLO26n conserva su salida neuronal original de 80 clases COCO. Esta política
actúa únicamente después de la inferencia y no modifica pesos, no entrena, no
hace fine-tuning y no cambia el contrato del modelo.

**KEEP no significa anunciar siempre.** `KEEP` indica que la detección contiene
información potencialmente útil. La decisión de comunicarla dependerá en el
futuro del modo activo, el contexto y el modelo de fusión.

```text
YOLO
  ↓
detecciones
  ↓
filtro de clases potencialmente útiles
  ↓
detecciones conservadas
  ↓
contexto / fusión (futuro)
  ↓
priorización
  ↓
comunicación al usuario
```

## Decisiones y categorías

- `KEEP`: conservar explícitamente.
- `PENDING`: conservar mientras se evalúa su utilidad; no se descarta.
- `IGNORE`: descartar en este postprocesamiento.
- `MOBILITY`: personas, vehículos, infraestructura u obstáculos frecuentes.
- `EVERYDAY_OBJECT`: objetos cotidianos útiles bajo consulta contextual.
- `POTENTIAL_HAZARD`: semántica potencialmente peligrosa, sin alarma automática.
- `CONTEXTUAL`: información cuya prioridad depende fuertemente del modo.
- `IGNORE`: baja utilidad en los modos previstos actualmente.

La revisión queda en 55 `KEEP`, 19 `PENDING` y 6 `IGNORE`. Cuchillo y tijeras
son `POTENTIAL_HAZARD`; esto no implica una alarma porque una detección visual
puede equivocarse. La tabla completa con ID estable, traducción y justificación
está en `docs/yolo_coco_class_policy.csv`.

## Cambios desde la política anterior

De `IGNORE` a `KEEP`: `cup`, `fork`, `spoon`, `bowl`, los diez alimentos COCO,
`tv`, `laptop`, `mouse`, `remote`, `keyboard`, `microwave` y `book`.

De `PENDING` a `KEEP`: `cat`, `backpack`, `umbrella`, `handbag`, `bottle`,
`knife`, `bed`, `toilet`, `cell phone`, `oven`, `sink`, `clock`, `vase` y
`scissors`.

`wine glass` pasa de `IGNORE` a `PENDING`: sigue disponible para evaluación sin
declararlo todavía como clase prioritaria.
