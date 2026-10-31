"""Baseline heurístico BH: un PREDICTOR de los 6 targets derivado de la política.

Traduce cada fila de 308 entradas a un nivel P0–P3 por canal, con los umbrales
de `HazardAlertConfig` (`lib/services/hazard/hazard_alerts.dart`), y cada nivel a
valores con `LEVEL_TARGETS`. Es solo para comparar: nunca se usa como target.
Es una aproximación de un solo registro (sin seguimiento, tendencia, cooldowns
ni corredor). Justificación y límites en `docs/HEURISTIC_BASELINE.md`.
"""
from __future__ import annotations

import json

import numpy as np

from .common import FEATURE_COUNT, FEATURE_MANIFEST_PATH, TARGETS

BH_ALGORITHM = "navi_heuristic_baseline_v1"
LABEL_SOURCE = "heuristic_baseline"

# Umbrales de HazardAlertConfig.
VERY_CLOSE = 0.8  # veryCloseProximity
PERSON_AHEAD = 0.45  # personAheadProximity
STAIRS = 0.2  # stairsMinimumFraction
OBSTACLE = 0.08  # obstacleMinimumFraction
ROAD = 0.35  # roadMinimumFraction
SURFACE = 0.7  # closeSurfaceMinimumFraction
SURFACE_FLOOR = 0.05  # closeSurfaceMaximumFloor
WALL = 0.5  # wallAheadMinimumFraction
WALL_FLOOR = 0.35  # wallAheadMaximumFloor
# Distancias a la maniobra (normalizadas por 500 m): 20 m y 100 m.
MANEUVER_NEAR = 20 / 500
MANEUVER_FAR = 100 / 500

NONE, P3, P2, P1, P0 = range(5)
# nivel → (relevancia, urgencia). Tabla de juicio, sin calibrar.
LEVEL_TARGETS = {P0: (1.0, 1.0), P1: (0.75, 0.75), P2: (0.5, 0.25), P3: (0.25, 0.0), NONE: (0.0, 0.0)}

HAZARD_GROUPS = ("person", "motor_vehicle", "micro_mobility", "animal", "large_fixture")
MINOR_GROUPS = ("carried", "small_hazard", "other")
ZONES = ("left", "front", "right")


def feature_names() -> list:
    manifest = json.loads(FEATURE_MANIFEST_PATH.read_text(encoding="utf-8"))
    names = [f["name"] for f in sorted(manifest["features"], key=lambda f: f["index"])]
    if len(names) != FEATURE_COUNT:
        raise ValueError("El manifest no tiene 133 features.")
    return names


class _Row:
    """Lectura por nombre; una feature sin disponibilidad cuenta como None."""

    def __init__(self, x, index):
        self.x, self.index = x, index

    def get(self, name):
        i = self.index[name]
        return float(self.x[i]) if self.x[FEATURE_COUNT + i] == 1 else None

    def at_least(self, name, threshold):
        v = self.get(name)
        return v is not None and v >= threshold

    def positive(self, name):
        return self.at_least(name, 1e-12)

    def mass(self, classes, zone):
        return sum(self.get(f"seg_{c}_{zone}_mass") or 0.0 for c in classes)


def object_level(r: _Row) -> int:
    near = r.at_least("depth_front", PERSON_AHEAD)
    very_near = r.at_least("depth_front", VERY_CLOSE)
    in_front = [g for g in HAZARD_GROUPS if r.positive(f"yolo_{g}_front_max_area")]
    if in_front and very_near:
        return P0
    if (in_front and near) or r.positive("yolo_stop_sign_count_norm"):
        return P1
    if any(r.positive(f"yolo_{g}_count_norm") for g in HAZARD_GROUPS):
        return P2
    if any(r.positive(f"yolo_{g}_count_norm") for g in MINOR_GROUPS):
        return P3
    return NONE


def environment_level(r: _Row) -> int:
    stairs = ("stairs", "stairway", "escalator")
    solid = ("wall", "door", "fence")
    if r.get("seg_floor_front_mass") is None:
        return NONE  # SegFormer no disponible
    floor = r.mass(("floor", "sidewalk"), "front")
    if r.mass(stairs, "front") >= STAIRS or r.mass(("road",), "front") >= ROAD:
        return P0
    if r.mass(solid, "front") >= SURFACE and floor <= SURFACE_FLOOR:
        return P0
    if r.mass(solid, "front") >= WALL and floor <= WALL_FLOOR:
        return P1
    if any(r.mass(stairs, z) >= STAIRS or r.mass(("road",), z) >= ROAD for z in ("left", "right")):
        return P1
    if r.mass(("door", "fence", "railing", "bannister"), "front") >= OBSTACLE:
        return P2
    return P3


def navigation_level(r: _Row) -> int:
    if not r.positive("navigation_active"):
        return NONE
    distance = r.get("next_maneuver_distance_norm")
    if distance is not None and distance <= MANEUVER_NEAR:
        return P1
    if distance is not None and distance <= MANEUVER_FAR:
        return P2
    return P3


def predict_row(x, index) -> list:
    r = _Row(x, index)
    levels = (object_level(r), environment_level(r), navigation_level(r))
    return [v for level in levels for v in LEVEL_TARGETS[level]]


def predict(inputs) -> np.ndarray:
    """Matriz n×6, en el orden de TARGETS. Solo mira las 308 entradas."""
    index = {name: i for i, name in enumerate(feature_names())}
    return np.array([predict_row(x, index) for x in inputs], float).reshape(-1, len(TARGETS))
