"""Consenso por segmento (`navi_consensus_v2`). Nunca inventa ni completa targets.

Reglas aprobadas:
- Se usan las revisiones VIGENTES (cabeza de cada cadena `supersedes`).
- Solo cuentan las cabezas FINAL. Con dos o más FINAL, una cabeza PENDING o
  EXCLUDED de otro anotador se IGNORA (queda en `ignored` para trazabilidad):
  no invalida el consenso de las FINAL. (v1 descartaba el segmento.)
- Menos de dos FINAL → PENDING si alguna cabeza está PENDING; si no, EXCLUDED
  si alguna está EXCLUDED; si no, INSUFFICIENT_ANNOTATORS.
- Con N ≥ 2 FINAL se mide, por target, max − min entre TODAS las FINAL.
- Todas las FINAL idénticas → EXACT_AGREEMENT (esos valores).
- max − min ≤ 0,25 en los seis targets → MEAN_AGREEMENT (promedio de las N
  FINAL por target, continuo; no se vuelve a redondear: 0,5/0,75/0,5 →
  0,58333…).
- max − min > 0,25 en algún target → hace falta una adjudicación vigente que
  cite exactamente esas FINAL: RESOLVED → ADJUDICATED (sus seis valores);
  EXCLUDED → ADJUDICATED_EXCLUDED; si no hay → NEEDS_ADJUDICATION.
- Quien tenga o haya tenido cualquier revisión en el segmento (FINAL, PENDING
  o EXCLUDED) y adjudique debe figurar como ANNOTATOR_EXCEPTION.
- Solo con `single_annotator=True` (opt-in, fuera de las reglas aprobadas): un
  segmento cuya única cabeza es una FINAL → SINGLE_ANNOTATOR (esos valores). El
  acuerdo entre anotadores no se mide y hay que reportarlo.

No confundir: una ANOTACIÓN EXCLUDED es el juicio de un anotador (se ignora si
hay dos o más FINAL); una ADJUDICACIÓN EXCLUDED es la decisión formal sobre una
discrepancia y sí saca el segmento del dataset.
`evidence_consulted` es metadata de auditoría: no interviene aquí.
"""
from __future__ import annotations

from dataclasses import dataclass, field

from .common import DISCREPANCY_THRESHOLD, EPSILON, TARGETS, DatasetError

CONSENSUS_ALGORITHM = "navi_consensus_v2"

ELIGIBLE = {"EXACT_AGREEMENT", "MEAN_AGREEMENT", "ADJUDICATED", "SINGLE_ANNOTATOR"}
METHOD = {
    "EXACT_AGREEMENT": "exact_agreement",
    "MEAN_AGREEMENT": "mean_agreement",
    "ADJUDICATED": "adjudicated",
    "SINGLE_ANNOTATOR": "single_annotator",
}
SEGMENT_STATUSES = [
    "NO_ANNOTATIONS",
    "PENDING",
    "EXCLUDED",
    "INSUFFICIENT_ANNOTATORS",
    "EXACT_AGREEMENT",
    "MEAN_AGREEMENT",
    "NEEDS_ADJUDICATION",
    "ADJUDICATED",
    "ADJUDICATED_EXCLUDED",
    "SINGLE_ANNOTATOR",
]


@dataclass
class SegmentDecision:
    segment_id: str
    status: str
    target: list | None = None
    finals: list = field(default_factory=list)
    heads: list = field(default_factory=list)
    # Cabezas PENDING/EXCLUDED que no participaron porque había ≥ 2 FINAL.
    ignored: list = field(default_factory=list)
    adjudication: dict | None = None
    unused_adjudications: int = 0

    @property
    def eligible(self) -> bool:
        return self.status in ELIGIBLE

    @property
    def method(self):
        return METHOD.get(self.status)


def _heads(items, id_key, parent_key, owner_key, where):
    """Cabezas de las cadenas de revisión; rechaza bifurcaciones y saltos."""
    by_id = {i[id_key]: i for i in items}
    children = {}
    for item in items:
        parent = item.get(parent_key)
        if parent is None:
            continue
        if parent not in by_id:
            raise DatasetError(f"{where}: {item[id_key]} revisa {parent}, que no existe.")
        if owner_key and by_id[parent][owner_key] != item[owner_key]:
            raise DatasetError(f"{where}: {item[id_key]} revisa la cadena de otra persona.")
        if parent in children:
            raise DatasetError(f"{where}: {parent} tiene dos revisiones (cadena bifurcada).")
        children[parent] = item[id_key]
    heads = [i for i in items if i[id_key] not in children]
    if owner_key:
        owners = [h[owner_key] for h in heads]
        if len(owners) != len(set(owners)):
            raise DatasetError(f"{where}: una persona tiene dos cadenas de anotación.")
    return heads


def values(item) -> list:
    return [item["targets"][t] for t in TARGETS]


def resolve_segment(segment_id, annotations, adjudications, single_annotator=False) -> SegmentDecision:
    where = f"segmento {segment_id}"
    heads = _heads(annotations, "annotation_id", "supersedes_annotation_id", "annotator", where)
    decision = SegmentDecision(segment_id=segment_id, status="NO_ANNOTATIONS", heads=heads)
    adjudication_heads = _heads(
        adjudications, "adjudication_id", "supersedes_adjudication_id", None, where
    )
    if len(adjudication_heads) > 1:
        raise DatasetError(f"{where}: más de una adjudicación vigente.")
    if not heads:
        decision.unused_adjudications = len(adjudication_heads)
        return decision
    finals = sorted((h for h in heads if h["status"] == "FINAL"), key=lambda h: h["annotator"])
    others = sorted((h for h in heads if h["status"] != "FINAL"), key=lambda h: h["annotator"])
    if single_annotator and len(heads) == 1 and len(finals) == 1:
        decision.status = "SINGLE_ANNOTATOR"
        decision.finals = finals
        decision.target = [float(v) for v in values(finals[0])]
        decision.unused_adjudications = len(adjudication_heads)
        return decision
    if len(finals) < 2:
        statuses = {h["status"] for h in others}
        decision.status = (
            "PENDING" if "PENDING" in statuses else "EXCLUDED" if "EXCLUDED" in statuses else "INSUFFICIENT_ANNOTATORS"
        )
        if decision.status == "INSUFFICIENT_ANNOTATORS":
            decision.finals = finals
        decision.unused_adjudications = len(adjudication_heads)
        return decision
    decision.finals = finals
    decision.ignored = others
    columns = list(zip(*[values(f) for f in finals]))
    spread = [max(c) - min(c) for c in columns]
    if all(s == 0 for s in spread):
        decision.status = "EXACT_AGREEMENT"
        decision.target = [float(c[0]) for c in columns]
    elif all(s <= DISCREPANCY_THRESHOLD + EPSILON for s in spread):
        decision.status = "MEAN_AGREEMENT"
        decision.target = [sum(c) / len(c) for c in columns]
    if decision.target is not None:
        decision.unused_adjudications = len(adjudication_heads)
        return decision
    decision.status = "NEEDS_ADJUDICATION"
    if not adjudication_heads:
        return decision
    adjudication = adjudication_heads[0]
    final_ids = sorted(f["annotation_id"] for f in finals)
    if adjudication["reviewed_annotation_ids"] != final_ids:
        # Caducada: una anotación cambió después de adjudicar.
        return decision
    # Cualquier persona con alguna revisión en el segmento (FINAL, PENDING o
    # EXCLUDED, vigente o histórica) no es independiente.
    annotators = {a["annotator"] for a in annotations}
    is_annotator = adjudication["adjudicator"] in annotators
    if is_annotator != (adjudication["adjudicator_role"] == "ANNOTATOR_EXCEPTION"):
        raise DatasetError(
            f"{where}: el rol del adjudicador no coincide con quién anotó "
            "(una excepción debe declararse; una tercera persona no es excepción)."
        )
    decision.adjudication = adjudication
    if adjudication["status"] == "EXCLUDED":
        decision.status = "ADJUDICATED_EXCLUDED"
        return decision
    decision.status = "ADJUDICATED"
    decision.target = [float(v) for v in values(adjudication)]
    return decision


def resolve_export(export, single_annotator=False) -> list:
    """Una decisión por segmento de la exportación, en orden temporal."""
    by_segment = {s["segment_id"]: ([], []) for s in export.segments}
    for a in export.annotations:
        by_segment[a["segment_id"]][0].append(a)
    for a in export.adjudications:
        by_segment[a["segment_id"]][1].append(a)
    return [
        resolve_segment(s["segment_id"], *by_segment[s["segment_id"]], single_annotator)
        for s in export.segments
    ]
