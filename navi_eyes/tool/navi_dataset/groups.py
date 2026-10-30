"""Asignación EXPLÍCITA de leakage_group_id por sesión (`navi_leakage_groups_v1`).

El split nunca usa session_id como grupo por defecto: cada sesión exportada
debe tener una asignación escrita y revisada por una persona, para unir
sesiones del mismo sitio, recorrido o escenario repetido. Los ids son
neutros (`group_001`) o aleatorios (`g_3fa9…`): nunca nombres de lugares.
"""
from __future__ import annotations

import json
import re
from pathlib import Path

from .common import DatasetError, canonical_json

GROUPS_FORMAT = "navi_leakage_groups_v1"
GROUP_ID = re.compile(r"^(group_[0-9]{3,6}|g_[0-9a-f]{8,32})$")


def template(exports) -> dict:
    """Plantilla de trabajo (privada, fuera del dataset): una fila por sesión
    con su etiqueta del dispositivo para que una persona agrupe. La sugerencia
    une sesiones con la misma etiqueta; debe revisarse antes de usarla."""
    labels = sorted({e.session.get("device_group_label", "") for e in exports})
    suggested = {label: f"group_{i + 1:03d}" for i, label in enumerate(labels)}
    return {
        "format": GROUPS_FORMAT,
        "note": (
            "ARCHIVO DE TRABAJO PRIVADO: revisa y une los grupos del mismo sitio, recorrido "
            "o escenario repetido. Solo leakage_group_id pasa al dataset."
        ),
        "assignments": [
            {
                "session_pseudonym": e.pseudonym,
                "scenario_id": e.session.get("scenario_id"),
                "device_group_label": e.session.get("device_group_label"),
                "leakage_group_id": suggested[e.session.get("device_group_label", "")],
            }
            for e in sorted(exports, key=lambda e: e.pseudonym)
        ],
    }


def write_template(exports, path) -> None:
    path = Path(path)
    if path.exists():
        raise DatasetError(f"{path} ya existe: no se sobrescribe una asignación de grupos.")
    path.write_text(json.dumps(template(exports), indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def load_groups(path, exports) -> dict:
    """session_pseudonym → leakage_group_id, validado contra las exportaciones."""
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    if data.get("format") != GROUPS_FORMAT:
        raise DatasetError(f"{path}: formato de grupos desconocido.")
    mapping = {}
    for entry in data.get("assignments", []):
        session, group = entry.get("session_pseudonym"), entry.get("leakage_group_id")
        if not isinstance(group, str) or not GROUP_ID.match(group):
            raise DatasetError(
                f"{path}: leakage_group_id {group!r} inválido; usa group_001… o g_<hex> (sin nombres de lugares)."
            )
        if session in mapping:
            raise DatasetError(f"{path}: {session} tiene dos asignaciones.")
        mapping[session] = group
    missing = sorted(e.pseudonym for e in exports if e.pseudonym not in mapping)
    if missing:
        raise DatasetError(f"{path}: sesiones sin leakage_group_id explícito: {missing}.")
    return {e.pseudonym: mapping[e.pseudonym] for e in exports}


def groups_sha256(mapping: dict) -> str:
    import hashlib

    return hashlib.sha256(canonical_json(dict(sorted(mapping.items()))).encode("utf-8")).hexdigest()
