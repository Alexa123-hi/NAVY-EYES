"""Constructor del dataset `navi_fusion_dataset_v1` y su verificación.

Fila entrenable (una por registro de un segmento con target final):
  input          308 números: features[0:133] + masks[133:266] + estados[266:308]
  target         6 números en [0,1], orden de TARGETS
  sample_weight  1 / registros del segmento (cada segmento pesa 1 en total)
  split, cv_fold
  meta           todo lo demás (procedencia, segmento, grupo, método…): NUNCA
                 entra en `input`.
"""
from __future__ import annotations

import json
import math
import platform
from datetime import datetime, timezone
from pathlib import Path

from . import TOOL_NAME, TOOL_VERSION
from .common import (
    DATASET_SCHEMA,
    FEATURE_COUNT,
    INPUT_COUNT,
    SOURCES,
    TARGETS,
    DatasetError,
    canonical_json,
    current_extractor_sha256,
    feature_manifest_hash,
    is_finite_number,
    read_jsonl,
    sha256_bytes,
    sha256_file,
    write_canonical,
    write_jsonl,
)
from .consensus import CONSENSUS_ALGORITHM, resolve_export, values
from .export_reader import check_compatible, load_export, validate_input_vector
from .groups import groups_sha256, load_groups
from .report import quality_report, write_report_tables
from .split import SPLITS, check_disjoint, load_sealed, make_split, split_sha256

SAMPLE_WEIGHT_ALGORITHM = "inverse_segment_record_count_v1"
MANIFEST_FILE = "dataset_manifest.json"
MANIFEST_HASH_FILE = "dataset_manifest.sha256"
ROW_KEYS = {"dataset_schema", "row_id", "input", "target", "sample_weight", "split", "cv_fold", "meta"}


def load_exports(paths, allow_mixed_model_versions=False, require_extractor_sha256=None):
    expected = feature_manifest_hash()
    exports = [load_export(p, expected_feature_manifest_hash=expected) for p in paths]
    check_compatible(exports, allow_mixed_model_versions=allow_mixed_model_versions)
    if require_extractor_sha256:
        wrong = [e.pseudonym for e in exports if e.manifest["extractor_sha256"] != require_extractor_sha256]
        if wrong:
            raise DatasetError(f"extractor_sha256 distinto del exigido en: {wrong}.")
    return exports


def validate_row(row):
    """Contrato estricto de una fila entrenable."""
    if set(row) != ROW_KEYS or row["dataset_schema"] != DATASET_SCHEMA:
        raise DatasetError(f"{row.get('row_id')}: campos de fila inesperados.")
    x, y = row["input"], row["target"]
    if not isinstance(x, list) or len(x) != INPUT_COUNT:
        raise DatasetError(f"{row['row_id']}: input debe tener exactamente {INPUT_COUNT} valores.")
    validate_input_vector(x[:FEATURE_COUNT], x[FEATURE_COUNT : 2 * FEATURE_COUNT], x[2 * FEATURE_COUNT :], row["row_id"])
    if not isinstance(y, list) or len(y) != len(TARGETS):
        raise DatasetError(f"{row['row_id']}: target debe tener exactamente 6 valores.")
    if any(not is_finite_number(v) or not 0 <= v <= 1 for v in y):
        raise DatasetError(f"{row['row_id']}: target fuera de [0,1] o no finito.")
    w = row["sample_weight"]
    if not is_finite_number(w) or not 0 < w <= 1:
        raise DatasetError(f"{row['row_id']}: sample_weight inválido.")
    if row["split"] not in SPLITS + ("unsplit",):
        raise DatasetError(f"{row['row_id']}: split desconocido.")


def build_rows(exports, groups, single_annotator=False):
    """Filas de los segmentos con target final, en orden (sesión, tiempo)."""
    rows = []
    for export in sorted(exports, key=lambda e: e.pseudonym):
        decisions = {d.segment_id: d for d in resolve_export(export, single_annotator)}
        for segment in export.segments:
            decision = decisions[segment["segment_id"]]
            if not decision.eligible:
                continue
            inside = [
                r
                for r in export.records
                if segment["start_relative_us"] <= r["decision_relative_us"] < segment["end_relative_us_exclusive"]
            ]
            weight = 1 / len(inside)
            for r in inside:
                row = {
                    "dataset_schema": DATASET_SCHEMA,
                    "row_id": f"{export.pseudonym}:{r['record_id']}",
                    "input": [*r["features"], *r["availability_masks"], *r["component_status_masks"]],
                    "target": list(decision.target),
                    "sample_weight": weight,
                    "split": "unsplit",
                    "cv_fold": None,
                    "meta": {
                        "session_pseudonym": export.pseudonym,
                        "record_id": r["record_id"],
                        "decision_relative_us": r["decision_relative_us"],
                        "segment_id": segment["segment_id"],
                        "segment_record_count": len(inside),
                        "segment_origin": segment.get("segment_origin"),
                        # Marcadores de quien grabó dentro del segmento: metadata,
                        # nunca entrada ni target.
                        "segment_events": [
                            {"at_relative_us": e["at_relative_us"], "label": e["label"]}
                            for e in export.events
                            if segment["start_relative_us"] <= e["at_relative_us"] < segment["end_relative_us_exclusive"]
                        ],
                        "scenario_id": export.session.get("scenario_id"),
                        "leakage_group_id": groups[export.pseudonym],
                        "target_method": decision.method,
                        # Auditoría: valores individuales de cada FINAL usada y si
                        # su anotador consultó la evidencia (null = no registrado,
                        # anotación v1). Nada de esto entra en `input` ni en `target`.
                        "annotations": [
                            {
                                "annotation_id": f["annotation_id"],
                                "annotator": f["annotator"],
                                "values": values(f),
                                "evidence_consulted": f.get("evidence_consulted"),
                            }
                            for f in decision.finals
                        ],
                        "ignored_annotations": [
                            {
                                "annotation_id": h["annotation_id"],
                                "annotator": h["annotator"],
                                "status": h["status"],
                                "reason_code": h["reason_code"],
                            }
                            for h in decision.ignored
                        ],
                        "adjudication": None
                        if decision.adjudication is None
                        else {
                            "adjudication_id": decision.adjudication["adjudication_id"],
                            "adjudicator_role": decision.adjudication["adjudicator_role"],
                        },
                        "export_manifest_sha256": export.manifest_sha256,
                        "extractor_sha256": export.manifest["extractor_sha256"],
                        "feature_manifest_hash": export.manifest["feature_manifest_hash"],
                    },
                }
                validate_row(row)
                rows.append(row)
    return rows


def build_dataset(
    export_paths,
    groups_path,
    out_dir,
    seed=20261029,
    test_fraction=0.2,
    validation_fraction=0.2,
    folds=5,
    sealed_test_path=None,
    no_split=False,
    allow_mixed_model_versions=False,
    require_extractor_sha256=None,
    single_annotator=False,
    now=None,
):
    out = Path(out_dir)
    if out.exists() and any(out.iterdir()):
        raise DatasetError(f"{out} no está vacío: un dataset no se sobrescribe.")
    exports = load_exports(export_paths, allow_mixed_model_versions, require_extractor_sha256)
    if not exports:
        raise DatasetError("0 real samples: no hay exportaciones para construir un dataset.")
    groups = load_groups(groups_path, exports)
    rows = build_rows(exports, groups, single_annotator)
    if not rows:
        raise DatasetError("0 filas entrenables: ningún segmento tiene un target final.")
    split = None
    if not no_split:
        sealed = load_sealed(sealed_test_path) if sealed_test_path else None
        split = make_split(
            [r["meta"]["leakage_group_id"] for r in rows], seed, test_fraction, validation_fraction, folds, sealed
        )
        membership = {g: name for name in SPLITS for g in split["groups"][name]}
        for r in rows:
            group = r["meta"]["leakage_group_id"]
            r["split"] = membership[group]
            r["cv_fold"] = split["cv_folds"].get(group)
    out.mkdir(parents=True, exist_ok=True)
    files = {}
    for name in (SPLITS if split else ("unsplit",)):
        files[f"rows/{name}.jsonl"] = write_jsonl(out / "rows" / f"{name}.jsonl", [r for r in rows if r["split"] == name])
    report = quality_report(exports, groups, rows, single_annotator)
    files["quality_report.json"] = write_canonical(out / "quality_report.json", report)
    for table in write_report_tables(report, exports, out / "tables"):
        files[f"tables/{table}"] = sha256_file(out / "tables" / table)
    current_extractor = current_extractor_sha256()
    content = {
        "dataset_schema": DATASET_SCHEMA,
        "builder": {"name": TOOL_NAME, "version": TOOL_VERSION},
        "input_layout": {
            "length": INPUT_COUNT,
            "features": [0, FEATURE_COUNT],
            "availability_masks": [FEATURE_COUNT, 2 * FEATURE_COUNT],
            "component_status_masks": [2 * FEATURE_COUNT, INPUT_COUNT],
            "status_sources": SOURCES,
        },
        "targets": TARGETS,
        "feature_manifest_hash": exports[0].manifest["feature_manifest_hash"],
        "schema": {"id": exports[0].manifest["schema_id"], "version": exports[0].manifest["schema_version"]},
        "extractor": {
            "version": exports[0].manifest["extractor_version"],
            "sha256": exports[0].manifest["extractor_sha256"],
            "matches_repository": exports[0].manifest["extractor_sha256"] == current_extractor,
        },
        "model_versions": sorted({canonical_json(e.manifest["model_versions"]) for e in exports}),
        "mixed_model_versions_allowed": allow_mixed_model_versions,
        "protocols": {
            "capture": exports[0].manifest["capture_protocol_version"],
            "annotation": exports[0].manifest["annotation_protocol_version"],
            "adjudication": exports[0].manifest["adjudication_protocol_version"],
            "export": exports[0].manifest["export_format"],
        },
        "inputs": [
            {"session_pseudonym": e.pseudonym, "export_manifest_sha256": e.manifest_sha256}
            for e in sorted(exports, key=lambda e: e.pseudonym)
        ],
        "counts": {
            "sessions": len(exports),
            "leakage_groups": len({r["meta"]["leakage_group_id"] for r in rows}),
            "segments": len({(r["meta"]["session_pseudonym"], r["meta"]["segment_id"]) for r in rows}),
            "rows": len(rows),
            "rows_per_split": {name: sum(r["split"] == name for r in rows) for name in (SPLITS if split else ("unsplit",))},
        },
        "leakage_groups_sha256": groups_sha256(groups),
        "consensus": {
            "algorithm": CONSENSUS_ALGORITHM,
            "discrepancy_threshold": 0.25,
            "rules": [
                "current revision heads only",
                "only FINAL heads take part; with >= 2 FINAL, PENDING/EXCLUDED heads of other annotators "
                "are ignored (kept in meta.ignored_annotations)",
                "fewer than 2 FINAL -> not trainable (PENDING / EXCLUDED / INSUFFICIENT_ANNOTATORS)",
                "identical FINAL -> exact_agreement",
                "max-min over all FINAL <= 0.25 on all 6 targets -> mean_agreement "
                "(continuous mean of all FINAL, never re-rounded)",
                "max-min > 0.25 on any target -> adjudicated (RESOLVED) / excluded (adjudication EXCLUDED) "
                "/ not trainable (none or stale)",
                "evidence_consulted is audit metadata only: never used for consensus, weights or split",
            ]
            + (
                ["single_annotator mode (opt-in): one FINAL as the only head -> single_annotator; "
                 "inter-annotator agreement NOT measured"]
                if single_annotator
                else []
            ),
            **({"single_annotator": True} if single_annotator else {}),
        },
        "sample_weight": {
            "algorithm": SAMPLE_WEIGHT_ALGORITHM,
            "formula": "1 / number_of_records_in_segment (each segment sums to 1)",
        },
        "split": split,
        "split_sha256": split_sha256(split) if split else None,
        "files": dict(sorted(files.items())),
    }
    content_sha = sha256_bytes(canonical_json(content).encode("utf-8"))
    manifest = {
        **content,
        "content_sha256": content_sha,
        "build_info": {
            "built_at_utc": (now or datetime.now(timezone.utc)).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "python": platform.python_version(),
        },
    }
    manifest_bytes = (json.dumps(manifest, indent=2, ensure_ascii=False, sort_keys=True) + "\n").encode("utf-8")
    (out / MANIFEST_FILE).write_bytes(manifest_bytes)
    (out / MANIFEST_HASH_FILE).write_text(sha256_bytes(manifest_bytes) + "\n", encoding="utf-8")
    return manifest


def verify_dataset(out_dir) -> dict:
    """Comprueba manifest, contenido, archivos, filas, pesos y split."""
    out = Path(out_dir)
    manifest_bytes = (out / MANIFEST_FILE).read_bytes()
    if (out / MANIFEST_HASH_FILE).read_text(encoding="utf-8").strip() != sha256_bytes(manifest_bytes):
        raise DatasetError("dataset_manifest.json fue modificado.")
    manifest = json.loads(manifest_bytes)
    content = {k: v for k, v in manifest.items() if k not in ("content_sha256", "build_info")}
    if sha256_bytes(canonical_json(content).encode("utf-8")) != manifest["content_sha256"]:
        raise DatasetError("content_sha256 discordante.")
    present = {
        p.relative_to(out).as_posix()
        for p in out.rglob("*")
        if p.is_file() and p.name not in (MANIFEST_FILE, MANIFEST_HASH_FILE)
    }
    if present != set(manifest["files"]):
        raise DatasetError("archivos del dataset no coinciden con el manifest.")
    for name, digest in manifest["files"].items():
        if sha256_file(out / name) != digest:
            raise DatasetError(f"SHA-256 discordante: {name}.")
    rows = [r for name in manifest["files"] if name.startswith("rows/") for r in read_jsonl(out / name)]
    for r in rows:
        validate_row(r)
    totals = {}
    for r in rows:
        key = (r["meta"]["session_pseudonym"], r["meta"]["segment_id"])
        totals[key] = totals.get(key, 0) + r["sample_weight"]
    if any(not math.isclose(t, 1, abs_tol=1e-9) for t in totals.values()):
        raise DatasetError("los pesos de algún segmento no suman 1.")
    if manifest["split"]:
        check_disjoint(manifest["split"])
        membership = {g: n for n in SPLITS for g in manifest["split"]["groups"][n]}
        for r in rows:
            if membership.get(r["meta"]["leakage_group_id"]) != r["split"]:
                raise DatasetError(f"{r['row_id']}: está en un split distinto al de su grupo.")
    if len(rows) != manifest["counts"]["rows"]:
        raise DatasetError("conteo de filas discordante.")
    return manifest
