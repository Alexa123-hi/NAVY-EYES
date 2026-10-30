"""Herramienta OFFLINE del dataset del modelo de pesos de NAVI-EYES.

Convierte exportaciones verificadas de Research Mode
(`navi_research_export_v1`, generadas por `lib/services/research/research_export.dart`)
en un dataset versionado `navi_fusion_dataset_v1` con split por leakage group,
pesos por segmento, reporte de calidad y manifest verificable.

No entrena modelos ni genera datos: solo transforma lo exportado.
Uso (desde `navi_eyes/tool`):  python -m navi_dataset --help
"""

TOOL_NAME = "navi_eyes.navi_dataset"
TOOL_VERSION = "1.0.0"
