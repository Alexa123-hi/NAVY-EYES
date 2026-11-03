"""Reporte DESCRIPTIVO de calidad (`navi_dataset_quality_v1`). No son
resultados de ningún modelo: solo cuenta lo que hay en las exportaciones."""
from __future__ import annotations

import csv
import itertools
from collections import Counter
from pathlib import Path

from .common import DISCREPANCY_THRESHOLD, EPSILON, SOURCES, STATUSES, TARGETS, USABLE_STATUSES
from .consensus import SEGMENT_STATUSES, resolve_export, values

REPORT_FORMAT = "navi_dataset_quality_v1"


def _stats(numbers):
    if not numbers:
        return {"count": 0, "min": None, "max": None, "mean": None}
    return {
        "count": len(numbers),
        "min": min(numbers),
        "max": max(numbers),
        "mean": sum(numbers) / len(numbers),
    }


def agreement_pairs(exports):
    """Pares de FINAL vigentes del mismo segmento (anotador A < B)."""
    pairs = []
    for export in exports:
        for decision in resolve_export(export):
            for a, b in itertools.combinations(decision.finals, 2):
                pairs.append((export.pseudonym, decision.segment_id, a, b))
    return pairs


def agreement_rows(exports):
    """Filas largas de las FINAL vigentes (sesión, segmento, anotador, target,
    valor): la matriz que necesita un alfa de Krippendorff posterior."""
    rows = []
    for export in exports:
        for decision in resolve_export(export):
            for final in decision.finals:
                for target, value in zip(TARGETS, values(final)):
                    rows.append(
                        {
                            "session_pseudonym": export.pseudonym,
                            "segment_id": decision.segment_id,
                            "annotator": final["annotator"],
                            "annotation_id": final["annotation_id"],
                            "target": target,
                            "value": value,
                        }
                    )
    return rows


def agreement_summary(exports):
    pairs = agreement_pairs(exports)
    summary = {}
    for i, target in enumerate(TARGETS):
        diffs = [abs(values(a)[i] - values(b)[i]) for *_, a, b in pairs]
        summary[target] = {
            "pairs": len(diffs),
            "exact_fraction": (sum(d == 0 for d in diffs) / len(diffs)) if diffs else None,
            "within_025_fraction": (
                sum(d <= DISCREPANCY_THRESHOLD + EPSILON for d in diffs) / len(diffs) if diffs else None
            ),
            "mean_abs_diff": (sum(diffs) / len(diffs)) if diffs else None,
            "abs_diff_counts": dict(sorted(Counter(round(d, 4) for d in diffs).items())),
        }
    return summary


def capture_rate(export) -> dict:
    """Frecuencia real de captura de una sesión (la app muestrea a 1 Hz)."""
    times = [r["decision_relative_us"] for r in export.records]
    gaps = sorted((b - a) / 1000 for a, b in zip(times, times[1:]))
    duration_s = export.manifest["session_duration_us"] / 1e6

    def pct(q):
        return gaps[min(len(gaps) - 1, int(q * len(gaps)))] if gaps else None

    return {
        "records": len(times),
        "duration_s": duration_s,
        "records_per_second": len(times) / duration_s if duration_s else None,
        "interval_ms": {"median": pct(0.5), "p95": pct(0.95), "max": gaps[-1] if gaps else None},
    }


def quality_report(exports, groups=None, rows=None, single_annotator=False) -> dict:
    """[rows] son las filas entrenables ya construidas (si las hay)."""
    decisions = {e.pseudonym: resolve_export(e, single_annotator) for e in exports}
    segment_status = Counter({s: 0 for s in SEGMENT_STATUSES})
    origins = Counter()
    event_labels = Counter()
    heads = Counter({"FINAL": 0, "PENDING": 0, "EXCLUDED": 0})
    revisions = Counter({"FINAL": 0, "PENDING": 0, "EXCLUDED": 0})
    per_scenario = Counter()
    records_per_segment = []
    status_frequency = {s: Counter({st: 0 for st in STATUSES}) for s in SOURCES}
    exceptions = unused = in_segment = in_eligible = ignored = 0
    consulted = Counter({"true": 0, "false": 0, "not_recorded": 0})
    for export in exports:
        event_labels.update(e["label"] for e in export.events)
        for a in export.annotations:
            revisions[a["status"]] += 1
        for s, d in zip(export.segments, decisions[export.pseudonym]):
            segment_status[d.status] += 1
            origins[s.get("segment_origin") or "not_recorded"] += 1
            per_scenario[export.session.get("scenario_id")] += 1
            records_per_segment.append(s["record_count"])
            in_segment += s["record_count"]
            if d.eligible:
                in_eligible += s["record_count"]
            for h in d.heads:
                heads[h["status"]] += 1
                if h["status"] == "FINAL":
                    flag = h.get("evidence_consulted")
                    consulted["not_recorded" if flag is None else str(flag).lower()] += 1
            ignored += len(d.ignored)
            if d.adjudication and d.adjudication["adjudicator_role"] == "ANNOTATOR_EXCEPTION":
                exceptions += 1
            unused += d.unused_adjudications
        for r in export.records:
            for c, source in enumerate(SOURCES):
                status_frequency[source][STATUSES[r["component_status_masks"][c * 7 : c * 7 + 7].index(1)]] += 1
    total_records = sum(len(e.records) for e in exports)
    availability = {
        source: (
            sum(status_frequency[source][s] for s in USABLE_STATUSES) / total_records if total_records else None
        )
        for source in SOURCES
    }
    rows = rows or []
    distribution = {}
    for i, target in enumerate(TARGETS):
        segment_values = []
        for export in exports:
            for d in decisions[export.pseudonym]:
                if d.eligible:
                    segment_values.append(d.target[i])
        distribution[target] = {
            "segments": _stats(segment_values),
            "value_counts": {f"{v:.4f}": n for v, n in sorted(Counter(segment_values).items())},
        }
    sessions = len(exports)
    return {
        "report_format": REPORT_FORMAT,
        "notice": (
            "Reporte descriptivo de los datos exportados; no contiene resultados de ningún modelo."
            if sessions
            else "0 real samples: no se recibió ninguna exportación."
        ),
        "sessions": sessions,
        "leakage_groups": len(set(groups.values())) if groups else None,
        "segments": sum(len(e.segments) for e in exports),
        "records": total_records,
        "records_per_segment": _stats(records_per_segment),
        "segments_per_scenario": dict(sorted(per_scenario.items())),
        "current_annotations": dict(heads),
        "annotation_revisions": dict(revisions),
        # Solo auditoría: cuántas FINAL vigentes se hicieron tras abrir la
        # evidencia. No afecta targets, consenso, pesos ni split.
        "evidence_consulted_current_final": dict(consulted),
        "ignored_non_final_heads": ignored,
        "segment_status": dict(segment_status),
        "segment_origin": dict(sorted(origins.items())),
        "event_markers": dict(sorted(event_labels.items())),
        "capture_rate": {e.pseudonym: capture_rate(e) for e in exports},
        "targets_by_method": {
            "exact_agreement": segment_status["EXACT_AGREEMENT"],
            "mean_agreement": segment_status["MEAN_AGREEMENT"],
            "adjudicated": segment_status["ADJUDICATED"],
            "single_annotator": segment_status["SINGLE_ANNOTATOR"],
        },
        "adjudicator_exceptions": exceptions,
        "unused_adjudications": unused,
        "eligible_segments": sum(
            segment_status[s] for s in ("EXACT_AGREEMENT", "MEAN_AGREEMENT", "ADJUDICATED", "SINGLE_ANNOTATOR")
        ),
        "trainable_rows": len(rows),
        "target_distribution": distribution,
        "source_availability": availability,
        "status_frequency": {s: dict(c) for s, c in status_frequency.items()},
        "discarded_records": {
            "outside_any_segment": total_records - in_segment,
            "in_non_eligible_segments": in_segment - in_eligible,
            "capture_dropped": sum(int(e.closure.get("dropped", 0)) for e in exports),
            "capture_failed": sum(int(e.closure.get("failed", 0)) for e in exports),
        },
        "agreement": agreement_summary(exports),
        "provenance": {
            "extractor_sha256": sorted({e.manifest["extractor_sha256"] for e in exports}),
            "extractor_version": sorted({e.manifest["extractor_version"] for e in exports}),
            "feature_manifest_hash": sorted({e.manifest["feature_manifest_hash"] for e in exports}),
            "model_versions": sorted(
                {tuple(sorted(e.manifest["model_versions"].items())) for e in exports}
            ),
            "exporters": sorted({f"{e.manifest['exporter']['name']}@{e.manifest['exporter']['version']}" for e in exports}),
        },
    }


def _write_csv(path: Path, header, rows):
    with path.open("w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f, lineterminator="\n")
        writer.writerow(header)
        writer.writerows(rows)


def write_report_tables(report, exports, directory: Path) -> list:
    """Tablas para futuras gráficas (solo con datos reales). Devuelve los nombres."""
    directory.mkdir(parents=True, exist_ok=True)
    _write_csv(
        directory / "target_distribution.csv",
        ["target", "value", "segments"],
        [
            (t, v, n)
            for t, d in report["target_distribution"].items()
            for v, n in d["value_counts"].items()
        ],
    )
    _write_csv(
        directory / "source_status.csv",
        ["source", "status", "records"],
        [(s, st, n) for s, c in report["status_frequency"].items() for st, n in c.items()],
    )
    _write_csv(
        directory / "segments_per_scenario.csv",
        ["scenario_id", "segments"],
        sorted(report["segments_per_scenario"].items()),
    )
    _write_csv(
        directory / "segment_status.csv",
        ["status", "segments"],
        sorted(report["segment_status"].items()),
    )
    rows = agreement_rows(exports)
    _write_csv(
        directory / "agreement_rows.csv",
        ["session_pseudonym", "segment_id", "annotator", "annotation_id", "target", "value"],
        [[r[k] for k in ("session_pseudonym", "segment_id", "annotator", "annotation_id", "target", "value")] for r in rows],
    )
    _write_csv(
        directory / "agreement_summary.csv",
        ["target", "pairs", "exact_fraction", "within_025_fraction", "mean_abs_diff"],
        [
            (t, s["pairs"], s["exact_fraction"], s["within_025_fraction"], s["mean_abs_diff"])
            for t, s in report["agreement"].items()
        ],
    )
    return [
        "target_distribution.csv",
        "source_status.csv",
        "segments_per_scenario.csv",
        "segment_status.csv",
        "agreement_rows.csv",
        "agreement_summary.csv",
    ]
