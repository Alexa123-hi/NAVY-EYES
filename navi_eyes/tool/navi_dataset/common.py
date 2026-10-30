"""Constantes del contrato y utilidades compartidas (JSON canónico, SHA-256)."""
from __future__ import annotations

import hashlib
import json
import math
import re
from pathlib import Path

# Contrato de fusión: 133 features + 133 máscaras + 42 estados = 308.
FEATURE_COUNT = 133
STATUS_COUNT = 42
INPUT_COUNT = FEATURE_COUNT * 2 + STATUS_COUNT
SOURCES = ["yolo", "color", "depth", "segmentation", "gps", "navigation"]
STATUSES = ["NOT_RUN", "UNAVAILABLE", "ERROR", "STALE", "INVALID", "OK_EMPTY", "OK_DATA"]
USABLE_STATUSES = {"OK_EMPTY", "OK_DATA"}

# Seis targets humanos (orden fijo del vector de salida).
TARGETS = [
    "object_relevance",
    "object_urgency",
    "environment_relevance",
    "environment_urgency",
    "navigation_relevance",
    "navigation_urgency",
]
ANNOTATION_SCALE = (0.0, 0.25, 0.5, 0.75, 1.0)
DISCREPANCY_THRESHOLD = 0.25
EPSILON = 1e-9

EXPORT_FORMAT = "navi_research_export_v1"
CAPTURE_PROTOCOL = "navi_research_capture_v2"
# v2 añade `evidence_consulted` (bool, metadata de auditoría). Las anotaciones
# v1 se siguen leyendo; su `evidence_consulted` es null (no se registró).
ANNOTATION_PROTOCOL = "navi_fusion_human_5level_v2"
LEGACY_ANNOTATION_PROTOCOL = "navi_fusion_human_5level_v1"
ANNOTATION_PROTOCOLS = (LEGACY_ANNOTATION_PROTOCOL, ANNOTATION_PROTOCOL)
ADJUDICATION_PROTOCOL = "navi_fusion_adjudication_v2"
SCHEMA_ID = "navi_eyes_fusion"
SCHEMA_VERSION = "2.0.0-draft1"
DATASET_SCHEMA = "navi_fusion_dataset_v1"

REPO_ROOT = Path(__file__).resolve().parents[2]
FEATURE_MANIFEST_PATH = REPO_ROOT / "docs" / "FUSION_FEATURE_MANIFEST.json"
PROVENANCE_PATH = REPO_ROOT / "lib" / "services" / "research" / "research_provenance.dart"

HEX64 = re.compile(r"^[a-f0-9]{64}$")


class DatasetError(Exception):
    """Un problema que impide usar los datos: se explica, nunca se corrige."""


def canonical_json(value) -> str:
    """Claves ordenadas, separadores compactos, UTF-8 sin escapar (igual que Dart)."""
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False, allow_nan=False)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    return sha256_bytes(Path(path).read_bytes())


def canonical_line_bytes(value) -> bytes:
    return (canonical_json(value) + "\n").encode("utf-8")


def write_jsonl(path: Path, rows) -> str:
    """Escribe filas canónicas (una por línea) y devuelve el SHA-256 del archivo."""
    data = b"".join(canonical_line_bytes(r) for r in rows)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return sha256_bytes(data)


def write_canonical(path: Path, value) -> str:
    data = canonical_line_bytes(value)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return sha256_bytes(data)


def read_jsonl(path: Path) -> list:
    text = Path(path).read_text(encoding="utf-8")
    rows = []
    for number, line in enumerate(text.split("\n"), start=1):
        if line == "":
            continue
        try:
            rows.append(json.loads(line))
        except json.JSONDecodeError as error:
            raise DatasetError(f"{path.name}:{number}: JSON inválido ({error.msg}).") from error
    return rows


def is_finite_number(value) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def feature_manifest_hash(path: Path = FEATURE_MANIFEST_PATH) -> str:
    """SHA-256 del JSON canónico de docs/FUSION_FEATURE_MANIFEST.json."""
    manifest = json.loads(Path(path).read_text(encoding="utf-8"))
    return sha256_bytes(canonical_json(manifest).encode("utf-8"))


def current_extractor_sha256(path: Path = PROVENANCE_PATH):
    """La huella del extractor generada en research_provenance.dart, o None."""
    if not Path(path).exists():
        return None
    match = re.search(r"researchExtractorSha256\s*=\s*'([a-f0-9]{64})'", Path(path).read_text(encoding="utf-8"))
    return match.group(1) if match else None
