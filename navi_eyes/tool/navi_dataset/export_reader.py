"""Lectura y verificación estricta de una exportación `navi_research_export_v1`."""
from __future__ import annotations

import json
from dataclasses import dataclass, field
from pathlib import Path

from .common import (
    ADJUDICATION_PROTOCOL,
    ANNOTATION_PROTOCOL,
    ANNOTATION_PROTOCOLS,
    ANNOTATION_SCALE,
    CAPTURE_PROTOCOL,
    EPSILON,
    EXPORT_FORMAT,
    FEATURE_COUNT,
    HEX64,
    SCHEMA_ID,
    SCHEMA_VERSION,
    SOURCES,
    STATUS_COUNT,
    STATUSES,
    TARGETS,
    DatasetError,
    is_finite_number,
    read_jsonl,
    sha256_bytes,
)

MANIFEST_FILE = "export_manifest.json"
MANIFEST_HASH_FILE = "export_manifest.sha256"
REQUIRED_FILES = {
    "session.json",
    "closure.json",
    "capture.jsonl",
    "segments.jsonl",
    "annotations.jsonl",
    "adjudications.jsonl",
}
OPTIONAL_FILES = {"audit/notes.jsonl", "events.jsonl"}
# Marcadores de la captura: solo tiempo relativo, etiqueta y origen.
EVENT_LABELS = {"puerta", "escalera", "obstaculo", "vehiculo", "persona", "giro", "borde_anden", "marca"}
EVENT_SOURCES = {"button", "volume_key"}
EVENT_KEYS = {"at_relative_us", "label", "source"}
# null = segmento anterior a la Fase 2 (sin registro de origen).
SEGMENT_ORIGINS = (None, "proposed_accepted", "proposed_edited", "manual")


@dataclass
class Export:
    path: Path
    manifest: dict
    manifest_sha256: str
    session: dict
    closure: dict
    records: list
    segments: list
    annotations: list
    adjudications: list
    has_notes: bool = False
    events: list = field(default_factory=list)
    records_by_id: dict = field(default_factory=dict)

    @property
    def pseudonym(self) -> str:
        return self.manifest["session_pseudonym"]


def _fail(export: Path, message: str):
    raise DatasetError(f"{export.name}: {message}")


def validate_input_vector(features, masks, states, where: str):
    """Las 308 entradas: longitudes, finitud, rangos, máscara 0 ⇒ feature 0 y
    un one-hot de 7 estados por fuente."""
    if not (isinstance(features, list) and isinstance(masks, list) and isinstance(states, list)):
        raise DatasetError(f"{where}: features/máscaras/estados deben ser listas.")
    if len(features) != FEATURE_COUNT or len(masks) != FEATURE_COUNT or len(states) != STATUS_COUNT:
        raise DatasetError(
            f"{where}: longitudes {len(features)}/{len(masks)}/{len(states)}; "
            f"se esperaban {FEATURE_COUNT}/{FEATURE_COUNT}/{STATUS_COUNT} (= 308)."
        )
    for i, (value, mask) in enumerate(zip(features, masks)):
        if not is_finite_number(value) or not 0 <= value <= 1:
            raise DatasetError(f"{where}: feature {i} fuera de [0,1] o no finita.")
        if mask not in (0, 1) or isinstance(mask, bool):
            raise DatasetError(f"{where}: máscara {i} no es 0/1.")
        if mask == 0 and value != 0:
            raise DatasetError(f"{where}: feature {i} sin disponibilidad debe valer 0.")
    for c in range(len(SOURCES)):
        block = states[c * 7 : c * 7 + 7]
        if any(v not in (0, 1) or isinstance(v, bool) for v in block) or sum(block) != 1:
            raise DatasetError(f"{where}: estados de {SOURCES[c]} no son un one-hot.")


def _check_targets(targets, where: str, allow_null: bool):
    if not isinstance(targets, dict) or set(targets) != set(TARGETS):
        raise DatasetError(f"{where}: se requieren exactamente los seis targets.")
    for name, value in targets.items():
        if value is None:
            if not allow_null:
                raise DatasetError(f"{where}: {name} sin evaluar en una decisión FINAL/RESOLVED.")
            continue
        if not is_finite_number(value) or not any(abs(value - s) < EPSILON for s in ANNOTATION_SCALE):
            raise DatasetError(f"{where}: {name}={value} fuera de la escala 0/.25/.5/.75/1.")


def load_export(path, expected_feature_manifest_hash=None) -> Export:
    """Verifica y carga una exportación. Cualquier discrepancia es un error."""
    path = Path(path)
    manifest_file, hash_file = path / MANIFEST_FILE, path / MANIFEST_HASH_FILE
    if not manifest_file.exists() or not hash_file.exists():
        _fail(path, "falta export_manifest.json o su .sha256.")
    manifest_bytes = manifest_file.read_bytes()
    manifest_sha = sha256_bytes(manifest_bytes)
    if hash_file.read_text(encoding="utf-8").strip() != manifest_sha:
        _fail(path, "el manifest de exportación fue modificado (SHA-256 discordante).")
    manifest = json.loads(manifest_bytes.decode("utf-8"))
    if manifest.get("export_format") != EXPORT_FORMAT:
        _fail(path, f"formato {manifest.get('export_format')!r}; se esperaba {EXPORT_FORMAT}.")
    if manifest.get("capture_protocol_version") != CAPTURE_PROTOCOL:
        _fail(
            path,
            f"protocolo de captura {manifest.get('capture_protocol_version')!r}: el dataset "
            f"oficial solo admite {CAPTURE_PROTOCOL} (las capturas v1 son históricas).",
        )
    if manifest.get("schema_id") != SCHEMA_ID or manifest.get("schema_version") != SCHEMA_VERSION:
        _fail(path, f"esquema {manifest.get('schema_id')}/{manifest.get('schema_version')} incompatible.")
    if not HEX64.match(str(manifest.get("feature_manifest_hash", ""))):
        _fail(path, "feature_manifest_hash inválido.")
    if expected_feature_manifest_hash and manifest["feature_manifest_hash"] != expected_feature_manifest_hash:
        _fail(
            path,
            "feature_manifest_hash no coincide con docs/FUSION_FEATURE_MANIFEST.json: "
            "las 308 entradas no significan lo mismo.",
        )
    if not HEX64.match(str(manifest.get("extractor_sha256", ""))):
        _fail(path, "extractor_sha256 inválido.")
    if manifest.get("annotation_protocol_version") not in ANNOTATION_PROTOCOLS:
        _fail(path, "protocolo de anotación incompatible.")
    if manifest.get("adjudication_protocol_version") != ADJUDICATION_PROTOCOL:
        _fail(path, "protocolo de adjudicación incompatible.")

    declared = manifest.get("files", {})
    if not REQUIRED_FILES.issubset(declared) or not set(declared).issubset(REQUIRED_FILES | OPTIONAL_FILES):
        _fail(path, "el manifest no declara exactamente los archivos del formato.")
    present = {
        p.relative_to(path).as_posix()
        for p in path.rglob("*")
        if p.is_file() and p.name not in (MANIFEST_FILE, MANIFEST_HASH_FILE)
    }
    if present - set(declared):
        _fail(path, f"archivos no declarados: {sorted(present - set(declared))}.")
    for name, expected in declared.items():
        file = path / name
        if not file.exists() or sha256_bytes(file.read_bytes()) != expected:
            _fail(path, f"SHA-256 discordante: {name}.")

    session = json.loads((path / "session.json").read_text(encoding="utf-8"))
    closure = json.loads((path / "closure.json").read_text(encoding="utf-8"))
    if session.get("session_pseudonym") != manifest.get("session_pseudonym"):
        _fail(path, "session.json no corresponde al manifest.")
    if session.get("feature_manifest_hash") != manifest["feature_manifest_hash"]:
        _fail(path, "session.json declara otro feature_manifest_hash.")
    if closure.get("healthy") is not True or closure.get("source_capture_sha256") != manifest.get(
        "source_capture_sha256"
    ):
        _fail(path, "la sesión no se cerró correctamente.")
    # Desde la Fase 2 la captura registra que el grabador de recortes de
    # semáforo estaba apagado (la app no deja iniciar con él encendido).
    if closure.get("traffic_light_field_recorder_active_at_start") not in (None, False):
        _fail(path, "la captura empezó con el grabador de recortes de semáforo encendido.")
    duration = manifest.get("session_duration_us")
    if not isinstance(duration, int) or duration < 0 or closure.get("session_duration_us") != duration:
        _fail(path, "duración de sesión inválida.")

    records = read_jsonl(path / "capture.jsonl")
    by_id, previous = {}, -1
    for r in records:
        where = f"{path.name}/{r.get('record_id')}"
        validate_input_vector(r.get("features"), r.get("availability_masks"), r.get("component_status_masks"), where)
        t = r.get("decision_relative_us")
        if not isinstance(t, int) or t <= previous or t < 0 or t > duration:
            _fail(path, f"{r.get('record_id')}: tiempo relativo fuera de orden o de la sesión.")
        if r["record_id"] in by_id:
            _fail(path, f"registro duplicado {r['record_id']}.")
        status = r.get("source_status")
        if not isinstance(status, list) or [s.get("source") for s in status] != SOURCES:
            _fail(path, f"{r['record_id']}: source_status incompleto.")
        for c, s in enumerate(status):
            one_hot = r["component_status_masks"][c * 7 : c * 7 + 7]
            if s.get("status") != STATUSES[one_hot.index(1)]:
                _fail(path, f"{r['record_id']}: el estado de {s['source']} no coincide con su one-hot.")
        previous = t
        by_id[r["record_id"]] = r
    counts = manifest.get("counts", {})
    if len(records) == 0 or counts.get("records") != len(records) or closure.get("written") != len(records):
        _fail(path, "conteo de registros inconsistente.")

    segments = read_jsonl(path / "segments.jsonl")
    seen_segments = set()
    ordered = sorted(segments, key=lambda s: s.get("start_relative_us", -1))
    last_end = -1
    for s in ordered:
        start, end = s.get("start_relative_us"), s.get("end_relative_us_exclusive")
        if not (isinstance(start, int) and isinstance(end, int)) or start < 0 or end <= start or end > duration + 1:
            _fail(path, f"segmento {s.get('segment_id')}: límites inválidos.")
        if start < last_end:
            _fail(path, f"segmento {s['segment_id']} se solapa con otro.")
        last_end = end
        if s["segment_id"] in seen_segments:
            _fail(path, f"segmento duplicado {s['segment_id']}.")
        if s.get("segment_origin") not in SEGMENT_ORIGINS:
            _fail(path, f"segmento {s['segment_id']}: segment_origin desconocido.")
        seen_segments.add(s["segment_id"])
        inside = [r for r in records if start <= r["decision_relative_us"] < end]
        if (
            not inside
            or len(inside) != s.get("record_count")
            or inside[0]["record_id"] != s.get("first_record_id")
            or inside[-1]["record_id"] != s.get("last_record_id")
        ):
            _fail(path, f"segmento {s['segment_id']}: no coincide con los registros.")
    if counts.get("segments") != len(segments):
        _fail(path, "conteo de segmentos inconsistente.")

    annotations = read_jsonl(path / "annotations.jsonl")
    ids = set()
    for a in annotations:
        where = f"{path.name}/anotación {a.get('annotation_id')}"
        if a.get("annotation_id") in ids:
            _fail(path, f"anotación duplicada {a.get('annotation_id')}.")
        ids.add(a.get("annotation_id"))
        if a.get("segment_id") not in seen_segments:
            _fail(path, f"{where}: segmento desconocido.")
        if a.get("status") not in ("FINAL", "PENDING", "EXCLUDED"):
            _fail(path, f"{where}: estado inválido.")
        # Una exportación v1 solo trae anotaciones v1; una v2 puede traer
        # anotaciones v1 antiguas (sin registro de evidencia) y v2.
        allowed = ANNOTATION_PROTOCOLS if manifest["annotation_protocol_version"] == ANNOTATION_PROTOCOL else (
            manifest["annotation_protocol_version"],
        )
        if a.get("protocol_version") not in allowed:
            _fail(path, f"{where}: protocolo de anotación inválido.")
        consulted = a.get("evidence_consulted")
        if a["protocol_version"] == ANNOTATION_PROTOCOL:
            if not isinstance(consulted, bool):
                _fail(path, f"{where}: evidence_consulted debe ser true/false en {ANNOTATION_PROTOCOL}.")
        elif consulted is not None:
            _fail(path, f"{where}: una anotación v1 no registró evidence_consulted (debe ser null).")
        _check_targets(a.get("targets"), where, allow_null=a["status"] != "FINAL")
        if (a["status"] == "FINAL") != (a.get("reason_code") is None):
            _fail(path, f"{where}: FINAL no lleva motivo; PENDING/EXCLUDED sí.")
    if counts.get("annotations") != len(annotations):
        _fail(path, "conteo de anotaciones inconsistente.")

    adjudications = read_jsonl(path / "adjudications.jsonl")
    adj_ids = set()
    for a in adjudications:
        where = f"{path.name}/adjudicación {a.get('adjudication_id')}"
        if a.get("adjudication_id") in adj_ids:
            _fail(path, f"adjudicación duplicada {a.get('adjudication_id')}.")
        adj_ids.add(a.get("adjudication_id"))
        if a.get("segment_id") not in seen_segments:
            _fail(path, f"{where}: segmento desconocido.")
        if (
            a.get("protocol_version") != ADJUDICATION_PROTOCOL
            or a.get("status") not in ("RESOLVED", "EXCLUDED")
            or a.get("adjudicator_role") not in ("INDEPENDENT", "ANNOTATOR_EXCEPTION")
        ):
            _fail(path, f"{where}: protocolo, estado o rol inválido.")
        reviewed = a.get("reviewed_annotation_ids")
        if not isinstance(reviewed, list) or len(reviewed) < 2 or reviewed != sorted(set(reviewed)):
            _fail(path, f"{where}: anotaciones revisadas inválidas.")
        if any(r not in ids for r in reviewed):
            _fail(path, f"{where}: cita anotaciones inexistentes.")
        _check_targets(a.get("targets"), where, allow_null=a["status"] != "RESOLVED")
        if (a["status"] == "RESOLVED") != (a.get("reason_code") is None):
            _fail(path, f"{where}: RESOLVED no lleva motivo; EXCLUDED sí.")
    if counts.get("adjudications") != len(adjudications):
        _fail(path, "conteo de adjudicaciones inconsistente.")

    events = read_jsonl(path / "events.jsonl") if "events.jsonl" in declared else []
    last_event = -1
    for e in events:
        at = e.get("at_relative_us")
        if (
            set(e) != EVENT_KEYS
            or e["label"] not in EVENT_LABELS
            or e["source"] not in EVENT_SOURCES
            or not isinstance(at, int)
            or at < last_event
            or at > duration + 1
        ):
            _fail(path, f"marcador inválido o fuera de orden: {e}.")
        last_event = at
    if "events" in counts and counts["events"] != len(events):
        _fail(path, "conteo de marcadores inconsistente.")

    return Export(
        path=path,
        manifest=manifest,
        manifest_sha256=manifest_sha,
        session=session,
        closure=closure,
        records=records,
        segments=ordered,
        annotations=annotations,
        adjudications=adjudications,
        has_notes="audit/notes.jsonl" in declared,
        events=events,
        records_by_id=by_id,
    )


COMPATIBILITY_FIELDS = [
    "export_format",
    "capture_protocol_version",
    "schema_id",
    "schema_version",
    "feature_manifest_hash",
    "extractor_version",
    "extractor_sha256",
    "annotation_protocol_version",
    "adjudication_protocol_version",
]


def check_compatible(exports, allow_mixed_model_versions=False):
    """Rechaza por defecto mezclar exportaciones incompatibles y explica por qué."""
    if not exports:
        return
    pseudonyms = [e.pseudonym for e in exports]
    duplicates = sorted({p for p in pseudonyms if pseudonyms.count(p) > 1})
    if duplicates:
        raise DatasetError(f"sesiones exportadas más de una vez: {duplicates}.")
    reference = exports[0]
    problems = []
    for e in exports[1:]:
        for name in COMPATIBILITY_FIELDS:
            if e.manifest.get(name) != reference.manifest.get(name):
                problems.append(
                    f"{e.pseudonym}: {name}={e.manifest.get(name)!r} ≠ "
                    f"{reference.pseudonym}: {reference.manifest.get(name)!r}"
                )
        if not allow_mixed_model_versions and e.manifest.get("model_versions") != reference.manifest.get(
            "model_versions"
        ):
            problems.append(
                f"{e.pseudonym}: model_versions distintas de {reference.pseudonym} "
                "(usa --allow-mixed-model-versions solo con una justificación documentada)"
            )
    if problems:
        raise DatasetError(
            "exportaciones incompatibles; no se mezclan sin una regla de migración explícita:\n  - "
            + "\n  - ".join(problems)
        )
