# navi_eyes

A new Flutter project.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Learn Flutter](https://docs.flutter.dev/get-started/learn-flutter)
- [Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Flutter learning resources](https://docs.flutter.dev/reference/learning-resources)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.

## Componentes por fase de CRISP-ML(Q)

NAVI-EYES es una tecnología asistiva complementaria: no sustituye el bastón, el
perro guía, el entrenamiento en orientación y movilidad ni el criterio del usuario.

| Fase | Componentes | Documentos |
|---|---|---|
| 1. Entendimiento del negocio y los datos | Alcance asistivo, escenarios del piloto, seis targets humanos, requisitos de seguridad | [Protocolo de anotación](docs/FUSION_ANNOTATION_PROTOCOL.md), [diseño de features](docs/FUSION_FEATURE_DESIGN.md) |
| 2. Ingeniería de datos | Modo Investigación, captura de 308 entradas, marcadores, exportación, dataset, consenso, leakage groups; dataset de semáforos | [Recolección](docs/FUSION_DATA_COLLECTION.md), [pipeline del dataset](docs/FUSION_DATASET_PIPELINE.md), [`training/traffic_light`](training/traffic_light/README.md) |
| 3. Ingeniería del modelo | Modelos preentrenados (YOLO, Depth, SegFormer), red propia de semáforos, Ridge piloto y baselines | [Clasificador de semáforos](docs/TRAFFIC_LIGHT_CURRENT_MODEL.md), [entrenamiento piloto](docs/FUSION_PILOT_TRAINING.md) |
| 4. Aseguramiento de calidad | `evaluate.py` y prueba de campo del semáforo, validación por grupos, IC por bootstrap, BH, acuerdo entre anotadores, pruebas automáticas | [Baseline heurístico](docs/HEURISTIC_BASELINE.md), [supervisión débil](docs/WEAK_LABELING.md), [evaluación F4](docs/F4_VALIDATION_PROTOCOL.md) |
| 5. Despliegue | App Flutter; SafetyRules sobre cualquier modelo; build congelado por ronda. El modelo de pesos **no** está desplegado | [Build congelado](docs/PILOT_FROZEN_BUILD.md), [arquitectura](docs/MULTI_MODEL_ARCHITECTURE.md) |
| 6. Monitoreo y mantenimiento | Procedencia por huellas, `app_build_id`, `capture_rate`, reporte de calidad. Pendiente: monitoreo en uso real | [Pipeline del dataset](docs/FUSION_DATASET_PIPELINE.md) |

