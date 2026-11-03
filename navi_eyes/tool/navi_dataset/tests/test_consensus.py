"""Consenso, revisiones y adjudicación (TEST DATA únicamente)."""
import unittest

from navi_dataset.common import DatasetError
from navi_dataset.consensus import resolve_segment, values

from .synth import adj, ann, labels


def resolve(annotations, adjudications=()):
    return resolve_segment("G1", list(annotations), list(adjudications))


class ConsensusTest(unittest.TestCase):
    def test_exact_agreement_uses_the_shared_values(self):
        d = resolve([ann("a", "G1", "PA", labels(0.5)), ann("b", "G1", "PB", labels(0.5))])
        self.assertEqual(d.status, "EXACT_AGREEMENT")
        self.assertEqual(d.method, "exact_agreement")
        self.assertEqual(d.target, [0.5] * 6)

    def test_mean_agreement_is_continuous_and_not_rounded(self):
        d = resolve([ann("a", "G1", "PA", labels(0.5)), ann("b", "G1", "PB", labels(0.75))])
        self.assertEqual(d.status, "MEAN_AGREEMENT")
        self.assertEqual(d.target, [0.625] * 6)

    def test_zero_is_a_valid_human_label(self):
        d = resolve([ann("a", "G1", "PA", labels(0.0)), ann("b", "G1", "PB", labels(0.0))])
        self.assertTrue(d.eligible)
        self.assertEqual(d.target, [0.0] * 6)
        m = resolve([ann("a", "G1", "PA", labels(0.0)), ann("b", "G1", "PB", labels(0.25))])
        self.assertEqual(m.target, [0.125] * 6)

    def test_difference_over_025_needs_adjudication(self):
        d = resolve([ann("a", "G1", "PA", labels(0.5)), ann("b", "G1", "PB", labels(0.5, object_urgency=1.0))])
        self.assertEqual(d.status, "NEEDS_ADJUDICATION")
        self.assertFalse(d.eligible)
        self.assertIsNone(d.target)

    def test_resolved_adjudication_gives_its_values(self):
        a, b = ann("a", "G1", "PA", labels(0.0)), ann("b", "G1", "PB", labels(1.0))
        d = resolve([a, b], [adj("j", "G1", "PJ", ["a", "b"], labels(0.75))])
        self.assertEqual(d.status, "ADJUDICATED")
        self.assertEqual(d.method, "adjudicated")
        self.assertEqual(d.target, [0.75] * 6)

    def test_excluded_adjudication_removes_the_segment(self):
        a, b = ann("a", "G1", "PA", labels(0.0)), ann("b", "G1", "PB", labels(1.0))
        d = resolve([a, b], [adj("j", "G1", "PJ", ["a", "b"], labels(None), status="EXCLUDED", reason="needs_review")])
        self.assertEqual(d.status, "ADJUDICATED_EXCLUDED")
        self.assertFalse(d.eligible)

    def test_stale_adjudication_does_not_count(self):
        a, b = ann("a", "G1", "PA", labels(0.0)), ann("b", "G1", "PB", labels(1.0))
        b2 = ann("b2", "G1", "PB", labels(1.0, object_relevance=0.75), supersedes="b")
        d = resolve([a, b, b2], [adj("j", "G1", "PJ", ["a", "b"], labels(0.5))])
        self.assertEqual(d.status, "NEEDS_ADJUDICATION")

    def test_pending_and_excluded_never_enter(self):
        pending = ann("b", "G1", "PB", labels(None), status="PENDING", reason="uncertain_recall")
        self.assertEqual(resolve([ann("a", "G1", "PA", labels(0.5)), pending]).status, "PENDING")
        excluded = ann("b", "G1", "PB", labels(None), status="EXCLUDED", reason="protocol_violation")
        self.assertEqual(resolve([ann("a", "G1", "PA", labels(0.5)), excluded]).status, "EXCLUDED")

    def test_null_is_never_turned_into_zero(self):
        pending = ann("b", "G1", "PB", labels(None), status="PENDING", reason="uncertain_recall")
        d = resolve([ann("a", "G1", "PA", labels(0.0)), pending])
        self.assertIsNone(d.target)
        self.assertFalse(d.eligible)

    def test_revisions_use_the_current_head(self):
        a = ann("a", "G1", "PA", labels(0.5))
        b = ann("b", "G1", "PB", labels(0.5))
        b_pending = ann("b2", "G1", "PB", labels(None), status="PENDING", reason="needs_review", supersedes="b")
        self.assertEqual(resolve([a, b, b_pending]).status, "PENDING")
        b_final = ann("b3", "G1", "PB", labels(0.75), supersedes="b2")
        d = resolve([a, b, b_pending, b_final])
        self.assertEqual(d.status, "MEAN_AGREEMENT")
        self.assertEqual(sorted(f["annotation_id"] for f in d.finals), ["a", "b3"])

    def test_one_final_is_not_enough(self):
        self.assertEqual(resolve([ann("a", "G1", "PA", labels(0.5))]).status, "INSUFFICIENT_ANNOTATORS")

    def test_single_annotator_mode_is_opt_in(self):
        a = ann("a", "G1", "PA", labels(0.5, object_urgency=0.75))
        d = resolve_segment("G1", [a], [], single_annotator=True)
        self.assertEqual(d.status, "SINGLE_ANNOTATOR")
        self.assertEqual(d.method, "single_annotator")
        self.assertEqual(d.target, values(a))
        self.assertEqual([f["annotation_id"] for f in d.finals], ["a"])
        # Otra persona con una cabeza no FINAL: no se toma la FINAL sola.
        pending = ann("b", "G1", "PB", labels(None), status="PENDING", reason="uncertain_recall")
        self.assertEqual(resolve_segment("G1", [a, pending], [], single_annotator=True).status, "PENDING")
        # Dos FINAL siguen las reglas de siempre.
        b = ann("b", "G1", "PB", labels(0.5, object_urgency=0.75))
        self.assertEqual(resolve_segment("G1", [a, b], [], single_annotator=True).status, "EXACT_AGREEMENT")

    def test_broken_chains_are_rejected(self):
        with self.assertRaises(DatasetError):
            resolve([ann("a", "G1", "PA", labels(0.5)), ann("b", "G1", "PB", labels(0.5), supersedes="a")])
        with self.assertRaises(DatasetError):
            resolve([
                ann("a", "G1", "PA", labels(0.5)),
                ann("a2", "G1", "PA", labels(0.5), supersedes="a"),
                ann("a3", "G1", "PA", labels(0.5), supersedes="a"),
            ])

    def test_adjudicator_role_must_match_who_annotated(self):
        a, b = ann("a", "G1", "PA", labels(0.0)), ann("b", "G1", "PB", labels(1.0))
        with self.assertRaisesRegex(DatasetError, "rol del adjudicador"):
            resolve([a, b], [adj("j", "G1", "PA", ["a", "b"], labels(0.5))])
        with self.assertRaisesRegex(DatasetError, "rol del adjudicador"):
            resolve([a, b], [adj("j", "G1", "PJ", ["a", "b"], labels(0.5), role="ANNOTATOR_EXCEPTION")])
        d = resolve([a, b], [adj("j", "G1", "PA", ["a", "b"], labels(0.5), role="ANNOTATOR_EXCEPTION")])
        self.assertEqual(d.status, "ADJUDICATED")
        self.assertEqual(d.adjudication["adjudicator_role"], "ANNOTATOR_EXCEPTION")



class ThirdAnnotatorTest(unittest.TestCase):
    """Ajuste 1: una cabeza PENDING/EXCLUDED de otro anotador no invalida un
    consenso válido entre las FINAL; una ADJUDICACIÓN EXCLUDED sí excluye."""

    def ab(self, a=0.5, b=0.75):
        return [ann("a", "G1", "PA", labels(a)), ann("b", "G1", "PB", labels(b))]

    def test_pending_third_annotator_is_ignored(self):
        pending = ann("c", "G1", "PC", labels(None), status="PENDING", reason="uncertain_recall")
        d = resolve(self.ab() + [pending])
        self.assertEqual(d.status, "MEAN_AGREEMENT")
        self.assertEqual(d.target, [0.625] * 6)
        self.assertEqual([h["annotation_id"] for h in d.ignored], ["c"])
        self.assertEqual(sorted(f["annotation_id"] for f in d.finals), ["a", "b"])

    def test_excluded_third_annotator_does_not_remove_consensus(self):
        excluded = ann("c", "G1", "PC", labels(None), status="EXCLUDED", reason="protocol_violation")
        d = resolve(self.ab(0.5, 0.5) + [excluded])
        self.assertEqual(d.status, "EXACT_AGREEMENT")
        self.assertTrue(d.eligible)
        self.assertEqual(d.target, [0.5] * 6)
        # Trazabilidad: la cabeza ignorada sigue a la vista con su estado y motivo.
        self.assertEqual([(h["status"], h["reason_code"]) for h in d.ignored], [("EXCLUDED", "protocol_violation")])
        self.assertEqual(len(d.heads), 3)

    def test_pending_and_excluded_third_parties_together(self):
        pending = ann("c", "G1", "PC", labels(None), status="PENDING", reason="needs_review")
        excluded = ann("d", "G1", "PD", labels(None), status="EXCLUDED", reason="insufficient_evidence")
        d = resolve(self.ab() + [pending, excluded])
        self.assertEqual(d.status, "MEAN_AGREEMENT")
        self.assertEqual(sorted(h["annotation_id"] for h in d.ignored), ["c", "d"])

    def test_ignored_heads_never_enter_the_target(self):
        # PENDING con valores parciales: jamás se promedian ni se vuelven 0.
        pending = ann("c", "G1", "PC", labels(None, object_relevance=1.0), status="PENDING", reason="needs_review")
        d = resolve(self.ab(0.0, 0.0) + [pending])
        self.assertEqual(d.target, [0.0] * 6)

    def test_excluded_adjudication_still_excludes(self):
        a, b = ann("a", "G1", "PA", labels(0.0)), ann("b", "G1", "PB", labels(1.0))
        pending = ann("c", "G1", "PC", labels(None), status="PENDING", reason="needs_review")
        d = resolve(
            [a, b, pending],
            [adj("j", "G1", "PJ", ["a", "b"], labels(None), status="EXCLUDED", reason="needs_review")],
        )
        self.assertEqual(d.status, "ADJUDICATED_EXCLUDED")
        self.assertFalse(d.eligible)
        self.assertIsNone(d.target)

    def test_discrepancy_with_ignored_third_still_needs_adjudication(self):
        excluded = ann("c", "G1", "PC", labels(None), status="EXCLUDED", reason="protocol_violation")
        finals = [ann("a", "G1", "PA", labels(0.0)), ann("b", "G1", "PB", labels(1.0))]
        self.assertEqual(resolve(finals + [excluded]).status, "NEEDS_ADJUDICATION")
        resolved = resolve(finals + [excluded], [adj("j", "G1", "PJ", ["a", "b"], labels(0.5))])
        self.assertEqual(resolved.status, "ADJUDICATED")
        self.assertEqual(resolved.target, [0.5] * 6)

    def test_with_fewer_than_two_final_the_previous_statuses_remain(self):
        excluded = ann("b", "G1", "PB", labels(None), status="EXCLUDED", reason="protocol_violation")
        pending = ann("c", "G1", "PC", labels(None), status="PENDING", reason="needs_review")
        a = ann("a", "G1", "PA", labels(0.5))
        self.assertEqual(resolve([a, excluded]).status, "EXCLUDED")
        self.assertEqual(resolve([a, excluded, pending]).status, "PENDING")
        self.assertEqual(resolve([excluded]).status, "EXCLUDED")

    def test_a_later_revision_to_pending_is_ignored_with_two_other_finals(self):
        c = ann("c", "G1", "PC", labels(0.5))
        c_pending = ann("c2", "G1", "PC", labels(None), status="PENDING", reason="needs_review", supersedes="c")
        d = resolve(self.ab(0.5, 0.5) + [c, c_pending])
        self.assertEqual(d.status, "EXACT_AGREEMENT")
        self.assertEqual([h["annotation_id"] for h in d.ignored], ["c2"])


class MultiAnnotatorTest(unittest.TestCase):
    """Ajuste 2: max − min por target entre TODAS las FINAL vigentes."""

    def finals(self, *vals, **overrides):
        return [
            ann(f"x{i}", "G1", f"P{i}", labels(v, **(overrides if i == 0 else {})))
            for i, v in enumerate(vals)
        ]

    def test_exactly_two_final(self):
        d = resolve(self.finals(0.25, 0.5))
        self.assertEqual(d.status, "MEAN_AGREEMENT")
        self.assertEqual(d.target, [0.375] * 6)

    def test_three_final_mean_is_continuous(self):
        d = resolve(self.finals(0.5, 0.75, 0.5))
        self.assertEqual(d.status, "MEAN_AGREEMENT")
        for v in d.target:
            self.assertAlmostEqual(v, 0.5833333333333334, places=12)
        self.assertNotIn(d.target[0], (0.5, 0.75))  # nunca se vuelve a redondear

    def test_three_identical_final_is_exact(self):
        d = resolve(self.finals(0.75, 0.75, 0.75))
        self.assertEqual(d.status, "EXACT_AGREEMENT")
        self.assertEqual(d.target, [0.75] * 6)

    def test_more_than_three_final(self):
        d = resolve(self.finals(0.25, 0.5, 0.5, 0.25, 0.5))
        self.assertEqual(d.status, "MEAN_AGREEMENT")
        self.assertAlmostEqual(d.target[0], 0.4, places=12)
        self.assertEqual(len(d.finals), 5)

    def test_spread_exactly_025_is_agreement(self):
        # max − min = 0,75 − 0,5 = 0,25: el límite está incluido.
        d = resolve(self.finals(0.5, 0.75, 0.75, 0.5))
        self.assertEqual(d.status, "MEAN_AGREEMENT")
        self.assertEqual(d.target, [0.625] * 6)

    def test_spread_over_025_needs_adjudication_even_if_neighbours_agree(self):
        # 0,25 → 0,5 → 0,75: cada vecino difiere 0,25, pero max − min = 0,5.
        d = resolve(self.finals(0.25, 0.5, 0.75))
        self.assertEqual(d.status, "NEEDS_ADJUDICATION")
        self.assertIsNone(d.target)

    def test_one_target_over_threshold_is_enough(self):
        d = resolve(self.finals(0.5, 0.5, 0.5, object_urgency=1.0))
        self.assertEqual(d.status, "NEEDS_ADJUDICATION")

    def test_adjudication_must_cite_all_finals(self):
        fs = self.finals(0.0, 1.0, 0.5)
        stale = resolve(fs, [adj("j", "G1", "PJ", ["x0", "x1"], labels(0.5))])
        self.assertEqual(stale.status, "NEEDS_ADJUDICATION")
        ok = resolve(fs, [adj("j", "G1", "PJ", ["x0", "x1", "x2"], labels(0.5))])
        self.assertEqual(ok.status, "ADJUDICATED")

    def test_mix_of_final_and_pending(self):
        pending = ann("p", "G1", "PP", labels(None), status="PENDING", reason="uncertain_recall")
        d = resolve(self.finals(0.5, 0.75, 0.5) + [pending])
        self.assertEqual(d.status, "MEAN_AGREEMENT")
        self.assertAlmostEqual(d.target[0], 0.5833333333333334, places=12)

    def test_mix_of_final_and_independent_excluded(self):
        excluded = ann("e", "G1", "PE", labels(None), status="EXCLUDED", reason="protocol_violation")
        d = resolve(self.finals(0.0, 0.25, 0.0) + [excluded])
        self.assertEqual(d.status, "MEAN_AGREEMENT")
        self.assertAlmostEqual(d.target[0], 0.25 / 3, places=12)

    def test_individual_values_are_kept_for_audit(self):
        d = resolve(self.finals(0.5, 0.75, 0.5))
        self.assertEqual([values(f)[0] for f in d.finals], [0.5, 0.75, 0.5])

    def test_evidence_consulted_never_changes_the_decision(self):
        plain = resolve(self.finals(0.5, 0.75))
        flagged = resolve([
            ann("x0", "G1", "P0", labels(0.5), evidence_consulted=True),
            ann("x1", "G1", "P1", labels(0.75), evidence_consulted=False),
        ])
        self.assertEqual((plain.status, plain.target), (flagged.status, flagged.target))


class AdjudicatorIndependenceTest(unittest.TestCase):
    """Quien tenga o haya tenido cualquier revisión en el segmento no es
    independiente, sea cual sea su estado vigente."""

    def discrepant(self):
        return [ann("a", "G1", "PA", labels(0.0)), ann("b", "G1", "PB", labels(1.0))]

    def check(self, extra, who):
        anns = self.discrepant() + extra
        with self.assertRaisesRegex(DatasetError, "rol del adjudicador"):
            resolve(anns, [adj("j", "G1", who, ["a", "b"], labels(0.5))])
        d = resolve(anns, [adj("j", "G1", who, ["a", "b"], labels(0.5), role="ANNOTATOR_EXCEPTION")])
        self.assertEqual(d.status, "ADJUDICATED")
        self.assertEqual(d.adjudication["adjudicator"], who)
        self.assertEqual(d.adjudication["adjudicator_role"], "ANNOTATOR_EXCEPTION")

    def test_current_pending_annotator_is_not_independent(self):
        self.check([ann("c", "G1", "PC", labels(None), status="PENDING", reason="needs_review")], "PC")

    def test_current_excluded_annotator_is_not_independent(self):
        self.check([ann("c", "G1", "PC", labels(None), status="EXCLUDED", reason="protocol_violation")], "PC")

    def test_historical_final_revision_counts(self):
        c = ann("c", "G1", "PC", labels(0.5))
        c2 = ann("c2", "G1", "PC", labels(None), status="EXCLUDED", reason="protocol_violation", supersedes="c")
        self.check([c, c2], "PC")

    def test_final_annotator_still_requires_exception(self):
        self.check([], "PA")

    def test_person_without_revisions_is_independent(self):
        anns = self.discrepant() + [ann("c", "G1", "PC", labels(None), status="PENDING", reason="needs_review")]
        with self.assertRaisesRegex(DatasetError, "rol del adjudicador"):
            resolve(anns, [adj("j", "G1", "PJ", ["a", "b"], labels(0.5), role="ANNOTATOR_EXCEPTION")])
        d = resolve(anns, [adj("j", "G1", "PJ", ["a", "b"], labels(0.5))])
        self.assertEqual(d.adjudication["adjudicator_role"], "INDEPENDENT")

if __name__ == "__main__":
    unittest.main()
