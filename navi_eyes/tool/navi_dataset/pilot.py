"""Reglas del piloto: build congelado, tabla de escenarios y exclusiones.

La referencia del build es el bloque JSON de `docs/PILOT_FROZEN_BUILD.md`. Una
exportación entra al dataset del piloto solo si su escenario está en la tabla
y es del build congelado; si no, se excluye con su motivo (nunca se borra).
"""
from __future__ import annotations

import json
import re
from dataclasses import dataclass
from pathlib import Path

from .common import (
    FEATURE_MANIFEST_PATH,
    REPO_ROOT,
    DatasetError,
    feature_manifest_hash,
    sha256_file,
)
from .consensus import resolve_export
from .groups import GROUPS_FORMAT

FROZEN_BUILD_DOC = REPO_ROOT / "docs" / "PILOT_FROZEN_BUILD.md"

# prefijo de scenario_id → leakage_group_id. La misma tabla está en
# lib/services/research/research_scenarios.dart. None = nunca entra al dataset.
SCENARIO_GROUPS = {
    "corredor": "group_001",
    "puerta": "group_002",
    "escaleras": "group_003",
    "anden_obstaculos": "group_004",
    "anden_navegacion": "group_005",
    "cruce": "group_006",
    "parqueadero": "group_007",
    "abierto": "group_008",
    "prueba_frecuencia": None,
}
FREQUENCY_PREFIX = "prueba_frecuencia"
INCOMPLETE = {"NO_ANNOTATIONS", "PENDING", "INSUFFICIENT_ANNOTATORS", "NEEDS_ADJUDICATION"}


def load_frozen(path: Path = FROZEN_BUILD_DOC) -> dict:
    """La referencia del build: el último bloque ```json del documento."""
    blocks = re.findall(r"```json\r?\n(.*?)\r?\n```", Path(path).read_text(encoding="utf-8"), re.S)
    if not blocks:
        raise DatasetError(f"{Path(path).name} no tiene el bloque JSON del build congelado.")
    return json.loads(blocks[-1])


def check_manifest_unchanged(frozen: dict, manifest_path: Path = FEATURE_MANIFEST_PATH) -> None:
    """El contrato de 308 entradas del repositorio sigue siendo el congelado."""
    if sha256_file(manifest_path) != frozen["feature_manifest_file_sha256"]:
        raise DatasetError(
            "docs/FUSION_FEATURE_MANIFEST.json cambió respecto al build congelado: "
            "las 308 entradas ya no significan lo mismo."
        )
    if feature_manifest_hash(manifest_path) != frozen["feature_manifest_hash"]:
        raise DatasetError("El hash canónico del manifest no coincide con el build congelado.")


def scenario_prefix(scenario_id: str):
    """El prefijo de la tabla (el más largo que encaje) o None."""
    matches = [p for p in SCENARIO_GROUPS if re.fullmatch(rf"{re.escape(p)}_.+", scenario_id or "")]
    return max(matches, key=len) if matches else None


@dataclass
class Selection:
    export: object
    group: str | None
    reason: str | None  # None = entra al dataset

    @property
    def included(self) -> bool:
        return self.reason is None


def select(export, frozen: dict) -> Selection:
    """Decide si una exportación entra al dataset del piloto, y por qué no."""
    scenario = export.session.get("scenario_id")
    if scenario in frozen.get("excluded_scenarios", []):
        return Selection(export, None, "excluida del piloto (solo para practicar la anotación)")
    prefix = scenario_prefix(scenario)
    if prefix is None:
        return Selection(export, None, f"escenario {scenario!r} fuera de la tabla")
    if prefix == FREQUENCY_PREFIX:
        return Selection(export, None, "prueba de frecuencia (solo capture_rate)")
    manifest = export.manifest
    build = export.closure.get("app_build_id")
    problems = []
    if build != frozen["app_build_id"]:
        problems.append(f"app_build_id {build!r}")
    if manifest.get("feature_manifest_hash") != frozen["feature_manifest_hash"]:
        problems.append("feature_manifest_hash")
    if manifest.get("extractor_sha256") != frozen["extractor_sha256"]:
        problems.append("extractor_sha256")
    if manifest.get("model_versions") != frozen["model_versions"]:
        problems.append("model_versions")
    if problems:
        return Selection(export, None, "build distinto al congelado: " + ", ".join(problems))
    return Selection(export, SCENARIO_GROUPS[prefix], None)


def incomplete_segments(export, single_annotator=False) -> list:
    """(segmento, estado) de los segmentos que faltan por anotar o adjudicar."""
    return [(d.segment_id, d.status) for d in resolve_export(export, single_annotator) if d.status in INCOMPLETE]


def groups_document(selections, existing=None) -> dict:
    """`navi_leakage_groups_v1` según la tabla. Lo ya asignado no se toca."""
    assignments = list((existing or {}).get("assignments", []))
    known = {a.get("session_pseudonym") for a in assignments}
    for s in sorted(selections, key=lambda s: s.export.pseudonym):
        if s.included and s.export.pseudonym not in known:
            assignments.append({
                "session_pseudonym": s.export.pseudonym,
                "scenario_id": s.export.session.get("scenario_id"),
                "leakage_group_id": s.group,
            })
    return {
        "format": GROUPS_FORMAT,
        "note": "ARCHIVO PRIVADO generado con la tabla del piloto; solo leakage_group_id pasa al dataset.",
        "assignments": assignments,
    }
