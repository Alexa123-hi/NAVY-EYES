"""Plan B: supervisión débil (`weak_rule_v1`). SOLO se usa con --labels weak.

Asigna los 6 targets con reglas sobre las 308 entradas, en los niveles
0, .25, .5, .75 y 1. NO son juicios humanos: llevan label_source = "weak_rule_v1",
nunca se escriben en el dataset, nunca se mezclan con anotaciones FINAL y solo se
usan para entrenar; la evaluación es siempre contra etiquetas humanas de grupos
excluidos del entrenamiento. Reglas en `docs/WEAK_LABELING.md`.
"""
from __future__ import annotations

import numpy as np

from .common import ANNOTATION_SCALE, TARGETS
from .heuristic_baseline import HAZARD_GROUPS, MINOR_GROUPS, ZONES, _Row, feature_names

LABEL_SOURCE = "weak_rule_v1"
NEAR = 0.45
VERY_NEAR = 0.8
LARGE_AREA = 0.02


def object_weak(r: _Row):
    front = max((r.get(f"yolo_{g}_front_max_area") or 0.0) for g in HAZARD_GROUPS)
    side = max((r.get(f"yolo_{g}_{z}_max_area") or 0.0) for g in HAZARD_GROUPS for z in ("left", "right"))
    near, very_near = r.at_least("depth_front", NEAR), r.at_least("depth_front", VERY_NEAR)
    if front > 0 and very_near:
        return 1.0, 1.0
    if front >= LARGE_AREA or (front > 0 and near):
        return 0.75, 0.75 if near else 0.5
    if front > 0:
        return 0.5, 0.25
    if side > 0:
        return 0.5, 0.25 if near else 0.0
    if any(r.positive(f"yolo_{g}_count_norm") for g in MINOR_GROUPS):
        return 0.25, 0.0
    return 0.0, 0.0


def environment_weak(r: _Row):
    if r.get("seg_floor_front_mass") is None:
        return 0.0, 0.0
    hazard = ("stairs", "stairway", "escalator", "road")
    front = r.mass(hazard, "front")
    side = max(r.mass(hazard, z) for z in ZONES)
    solid = r.mass(("wall", "door", "fence"), "front")
    if front >= 0.35:
        return 1.0, 0.75
    if front >= 0.15 or solid >= 0.5:
        return 0.75, 0.5
    if side >= 0.15:
        return 0.5, 0.25
    return 0.25, 0.0


def navigation_weak(r: _Row):
    if not r.positive("navigation_active"):
        return 0.0, 0.0
    distance = r.get("next_maneuver_distance_norm")
    if distance is None:
        return 0.5, 0.25
    if distance <= 20 / 500:
        return 1.0, 1.0
    if distance <= 50 / 500:
        return 0.75, 0.75
    if distance <= 100 / 500:
        return 0.75, 0.5
    return 0.5, 0.25


def weak_targets(inputs) -> np.ndarray:
    """Matriz n×6 en el orden de TARGETS, solo con los 5 niveles de la escala."""
    index = {name: i for i, name in enumerate(feature_names())}
    rows = []
    for x in inputs:
        r = _Row(x, index)
        rows.append([*object_weak(r), *environment_weak(r), *navigation_weak(r)])
    out = np.array(rows, float).reshape(-1, len(TARGETS))
    if not np.isin(out, ANNOTATION_SCALE).all():
        raise ValueError("Una regla débil salió de la escala.")
    return out
