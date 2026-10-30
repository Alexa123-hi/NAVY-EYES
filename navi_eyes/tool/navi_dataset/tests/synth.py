"""TEST DATA: exportaciones sintéticas para pruebas automáticas.

Nunca son datos de un piloto ni sirven como resultado. Reproducen el formato
de `lib/services/research/research_export.dart` (la fixture golden generada
por Dart verifica que ambos coinciden).
"""
from __future__ import annotations

import json
import shutil
from pathlib import Path

from navi_dataset.common import (
    ADJUDICATION_PROTOCOL,
    ANNOTATION_PROTOCOL,
    CAPTURE_PROTOCOL,
    EXPORT_FORMAT,
    SCHEMA_ID,
    SCHEMA_VERSION,
    SOURCES,
    STATUSES,
    TARGETS,
    canonical_json,
    feature_manifest_hash,
    sha256_bytes,
)

REPO = Path(__file__).resolve().parents[3]
GOLDEN = REPO / "test" / "fixtures" / "research_export_golden" / "Sfa0c66cf90281418"
TEST_MODELS = {k: "test-only" for k in ("yolo", "color", "depth", "segmentation", "navigation")}
TEST_EXTRACTOR = "e" * 64


def vector(person=0.0):
    """Vector válido: todo NOT_RUN; con [person] > 0, YOLO OK_DATA y una persona."""
    features, masks, states = [0.0] * 133, [0] * 133, []
    for _ in SOURCES:
        states += [1, 0, 0, 0, 0, 0, 0]
    if person:
        states[0:7] = [0, 0, 0, 0, 0, 0, 1]
        for i in range(45):
            masks[i] = 1
        features[0], features[1], features[3] = 0.2, person, 0.1
    return features, masks, states


def labels(value=0.5, **overrides):
    out = {t: value for t in TARGETS}
    out.update(overrides)
    return out


def ann(annotation_id, segment, annotator, targets, status="FINAL", reason=None, supersedes=None,
        evidence_consulted=False, protocol=ANNOTATION_PROTOCOL):
    return {
        "annotation_id": annotation_id,
        "segment_id": segment,
        "annotator": annotator,
        "evidence_consulted": evidence_consulted,
        "protocol_version": protocol,
        "status": status,
        "reason_code": reason if status != "FINAL" else None,
        "supersedes_annotation_id": supersedes,
        "targets": targets,
    }


def adj(adjudication_id, segment, adjudicator, reviewed, targets, status="RESOLVED", role="INDEPENDENT",
        reason=None, supersedes=None):
    return {
        "adjudication_id": adjudication_id,
        "segment_id": segment,
        "adjudicator": adjudicator,
        "adjudicator_role": role,
        "protocol_version": ADJUDICATION_PROTOCOL,
        "status": status,
        "reason_code": reason if status != "RESOLVED" else None,
        "reviewed_annotation_ids": sorted(reviewed),
        "supersedes_adjudication_id": supersedes,
        "targets": targets,
    }


def write_export(root, pseudo="S0000000000000001", records=4, segments=(("G1", 0, 4_500_000),),
                 annotations=(), adjudications=(), scenario="test_fixture", label="test_group",
                 manifest_overrides=None, notes=None, person=0.7, events=(), build_id="test-build",
                 field_recorder=False):
    """Escribe una exportación sintética válida y devuelve su carpeta."""
    out = Path(root) / pseudo
    out.mkdir(parents=True)
    duration = records * 1_000_000 + 500_000
    rows = []
    for i in range(records):
        f, m, s = vector(person if i % 2 else 0.0)
        rows.append({
            "record_id": f"r{i + 1:06d}",
            "decision_relative_us": 200_000 + i * 1_000_000,
            "features": f,
            "availability_masks": m,
            "component_status_masks": s,
            "source_status": [
                {"source": src, "status": STATUSES[s[c * 7:c * 7 + 7].index(1)], "reason_code": None,
                 "scheduler_skip_reason": None, "age_us": None}
                for c, src in enumerate(SOURCES)
            ],
            "reference_object": None,
        })
    segs = []
    for sid, start, end in segments:
        inside = [r for r in rows if start <= r["decision_relative_us"] < end]
        segs.append({
            "segment_id": sid,
            "start_relative_us": start,
            "end_relative_us_exclusive": end,
            "first_record_id": inside[0]["record_id"] if inside else None,
            "last_record_id": inside[-1]["record_id"] if inside else None,
            "record_count": len(inside),
            "segment_origin": "manual",
        })
    files = {
        "session.json": [{
            "session_pseudonym": pseudo, "scenario_id": scenario, "device_group_label": label,
            "capture_protocol_version": CAPTURE_PROTOCOL, "schema_id": SCHEMA_ID,
            "schema_version": SCHEMA_VERSION, "feature_manifest_hash": feature_manifest_hash(),
        }],
        "closure.json": [{
            "session_duration_us": duration, "written": records, "dropped": 0, "failed": 0,
            "stop_reason": "operator_stop", "healthy": True, "source_capture_sha256": "c" * 64,
            "traffic_light_field_recorder_active_at_start": field_recorder,
            "app_build_id": build_id,
        }],
        "capture.jsonl": rows,
        "segments.jsonl": segs,
        "annotations.jsonl": list(annotations),
        "adjudications.jsonl": list(adjudications),
        "events.jsonl": list(events),
    }
    if notes is not None:
        files["audit/notes.jsonl"] = notes
    for name, items in files.items():
        (out / name).parent.mkdir(parents=True, exist_ok=True)
        (out / name).write_bytes("".join(canonical_json(i) + "\n" for i in items).encode("utf-8"))
    manifest = {
        "export_format": EXPORT_FORMAT,
        "exporter": {"name": "navi_eyes.research_exporter", "version": "1.0.0"},
        "session_pseudonym": pseudo,
        "scenario_id": scenario,
        "capture_protocol_version": CAPTURE_PROTOCOL,
        "schema_id": SCHEMA_ID,
        "schema_version": SCHEMA_VERSION,
        "feature_manifest_hash": feature_manifest_hash(),
        "extractor_version": "1.0.0",
        "extractor_sha256": TEST_EXTRACTOR,
        "model_versions": dict(TEST_MODELS),
        "annotation_protocol_version": ANNOTATION_PROTOCOL,
        "adjudication_protocol_version": ADJUDICATION_PROTOCOL,
        "note_protocol_version": "navi_research_note_v1" if notes is not None else None,
        "source_capture_sha256": "c" * 64,
        "session_duration_us": duration,
        "counts": {
            "records": records, "segments": len(segs), "annotations": len(annotations), "events": len(events),
            "adjudications": len(adjudications), "notes_available": len(notes or []),
            "notes_exported": len(notes or []),
        },
        "privacy": {"notes_included": notes is not None},
    }
    manifest.update(manifest_overrides or {})
    reseal(out, manifest)
    return out


def reseal(out, manifest=None):
    """Recalcula hashes y manifest tras editar un archivo (simula una
    exportación modificada pero internamente consistente)."""
    out = Path(out)
    if manifest is None:
        manifest = json.loads((out / "export_manifest.json").read_text(encoding="utf-8"))
    manifest["files"] = {
        p.relative_to(out).as_posix(): sha256_bytes(p.read_bytes())
        for p in sorted(out.rglob("*"))
        if p.is_file() and p.name not in ("export_manifest.json", "export_manifest.sha256")
    }
    data = (canonical_json(manifest) + "\n").encode("utf-8")
    (out / "export_manifest.json").write_bytes(data)
    (out / "export_manifest.sha256").write_text(sha256_bytes(data) + "\n", encoding="utf-8")


def copy_golden(root):
    target = Path(root) / GOLDEN.name
    shutil.copytree(GOLDEN, target)
    return target


def groups_file(root, mapping, name="groups.json"):
    path = Path(root) / name
    path.write_text(json.dumps({
        "format": "navi_leakage_groups_v1",
        "assignments": [{"session_pseudonym": s, "leakage_group_id": g} for s, g in mapping.items()],
    }), encoding="utf-8")
    return path


def agreed_export(root, pseudo, records=4, value=0.5):
    """Sesión con un único segmento de acuerdo exacto (A = B)."""
    return write_export(
        root, pseudo, records=records,
        segments=(("G1", 0, records * 1_000_000 + 500_000),),
        annotations=(ann(f"{pseudo}_a", "G1", "PA", labels(value)), ann(f"{pseudo}_b", "G1", "PB", labels(value))),
    )
