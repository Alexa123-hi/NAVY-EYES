"""Entrenamiento PILOTO y pipeline con un dataset SINTÉTICO.

Todo lo de este archivo es TEST DATA: sirve para probar el código, nunca como
resultado. Necesita numpy (matplotlib es opcional; sin él se omiten las figuras).
"""
import csv
import json
import sys
import tempfile
import unittest
from argparse import Namespace
from datetime import datetime, timezone
from pathlib import Path

import numpy as np

from navi_dataset import heuristic_baseline, weak_labels
from navi_dataset.builder import ROW_KEYS, build_dataset, validate_row
from navi_dataset.common import ANNOTATION_SCALE, TARGETS, DatasetError, feature_manifest_hash, sha256_file
from navi_dataset.export_reader import load_export
from navi_dataset.pilot import (
    SCENARIO_GROUPS,
    check_manifest_unchanged,
    groups_document,
    incomplete_segments,
    load_frozen,
    scenario_prefix,
    select,
)
from navi_dataset.train_pilot import (
    MODELS,
    Ridge,
    Scaler,
    load_dataset,
    make_folds,
    run_cv,
    train_pilot,
    weighted_median,
)

from . import synth

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import pilot_pipeline  # noqa: E402

try:
    import matplotlib  # noqa: F401

    HAS_MATPLOTLIB = True
except ImportError:
    HAS_MATPLOTLIB = False

NOW = datetime(2026, 10, 30, tzinfo=timezone.utc)
BUILD = "test-build"
SCENARIOS = ["corredor_01", "puerta_01", "escaleras_01", "cruce_01"]
FIGURES = ["mae_por_target_baselines.png", "acuerdo_anotadores.png", "distribucion_targets.png",
           "disponibilidad_fuentes.png", "importancia_por_fuente.png", "error_por_escenario.png"]


def frozen():
    return {
        "app_build_id": BUILD,
        "feature_manifest_hash": feature_manifest_hash(),
        "extractor_sha256": synth.TEST_EXTRACTOR,
        "model_versions": dict(synth.TEST_MODELS),
        "excluded_scenarios": ["pilot_corridor_01"],
    }


class Base(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def session(self, index, scenario, build=BUILD, values=(0.5, 0.75)):
        """Sesión SINTÉTICA con dos segmentos anotados por A y B."""
        pseudo = f"S{index:016d}"
        return synth.write_export(
            self.root / "exports", pseudo, records=8, scenario=scenario, build_id=build,
            segments=(("G1", 0, 4_000_000), ("G2", 4_000_000, 8_500_000)),
            annotations=(
                synth.ann("a1", "G1", "PA", synth.labels(values[0], object_relevance=0.25 * (index % 4))),
                synth.ann("b1", "G1", "PB", synth.labels(values[1], object_relevance=0.25 * (index % 4))),
                synth.ann("a2", "G2", "PA", synth.labels(0.25)),
                synth.ann("b2", "G2", "PB", synth.labels(0.25)),
            ),
        )

    def dataset(self, scenarios=SCENARIOS):
        exports = [self.session(i, s) for i, s in enumerate(scenarios)]
        selections = [select(load_export(e), frozen()) for e in exports]
        self.assertTrue(all(s.included for s in selections))
        groups = self.root / "groups.json"
        groups.write_text(json.dumps(groups_document(selections)), encoding="utf-8")
        path = self.root / "dataset"
        build_dataset(exports, groups, path, no_split=True, now=NOW)
        return path


class RidgeTest(unittest.TestCase):
    def test_recovers_a_linear_relation(self):
        rng = np.random.default_rng(0)
        x = rng.random((200, 3))
        y = (x @ np.array([[0.5], [0.2], [0.1]]))
        model = Ridge(x, y, np.ones(200), 1e-6)
        self.assertLess(np.abs(model.predict(x) - y).max(), 1e-3)

    def test_weighted_median(self):
        self.assertEqual(weighted_median([0.0, 1.0], [0.9, 0.1]), 0.0)
        self.assertEqual(weighted_median([0.0, 0.5, 1.0], [1, 1, 1]), 0.5)

    def test_scaler_only_knows_what_it_receives_and_handles_constants(self):
        s = Scaler(np.array([[1.0, 5.0], [3.0, 5.0]]), np.ones(2))
        self.assertEqual(s.mean.tolist(), [2.0, 5.0])
        self.assertEqual(s.std.tolist(), [1.0, 1.0])  # constante → 1, sin dividir por 0


class FoldsTest(unittest.TestCase):
    def test_logo_with_up_to_10_groups(self):
        groups = np.array([f"group_{i:03d}" for i in range(10) for _ in range(3)])
        folds = make_folds(groups)
        self.assertEqual(len(folds), 10)
        self.assertTrue(all(len(f) == 1 for f in folds))

    def test_group_k_fold_with_more_than_10_groups_keeps_groups_whole(self):
        groups = np.array([f"group_{i:03d}" for i in range(13) for _ in range(i + 1)])
        folds = make_folds(groups)
        self.assertEqual(len(folds), 10)
        names = [g for f in folds for g in f]
        self.assertEqual(sorted(names), sorted(set(groups.tolist())))

    def test_fewer_than_3_groups_is_rejected(self):
        with self.assertRaisesRegex(DatasetError, "al menos 3"):
            make_folds(np.array(["group_001", "group_002"]))


class CrossValidationTest(Base):
    def test_no_group_in_train_and_test_of_the_same_fold(self):
        cv = run_cv(load_dataset(self.dataset()))
        self.assertEqual(len(cv["folds"]), 4)
        for fold in cv["folds"]:
            self.assertFalse(set(fold["train_groups"]) & set(fold["test_groups"]))
        self.assertTrue((cv["fold_of"] >= 0).all())  # cada fila se predice una vez

    def test_scaling_does_not_use_test_data(self):
        data = load_dataset(self.dataset())
        cv = run_cv(data)
        for fold in cv["folds"]:
            test = np.isin(data.groups, fold["test_groups"])
            expected = Scaler(data.x[~test], data.w[~test])
            model = fold["_models"]["B3"]
            np.testing.assert_allclose(model.scaler.mean, expected.mean)
            np.testing.assert_allclose(model.scaler.std, expected.std)
        # Alterar las filas de prueba no cambia nada de lo ajustado.
        first = cv["folds"][0]
        test = np.isin(data.groups, first["test_groups"])
        data.x[test] = data.x[test] * 0 + 1
        again = run_cv(data)
        np.testing.assert_allclose(again["folds"][0]["_models"]["B3"].coef, first["_models"]["B3"].coef)

    def test_human_targets_are_the_dataset_targets(self):
        data = load_dataset(self.dataset())
        before = data.y.copy()
        run_cv(data)
        np.testing.assert_array_equal(data.y, before)


class OutputsTest(Base):
    def run_training(self, **kwargs):
        return train_pilot(self.dataset(), self.root / "out", reps=50, now=NOW, command="test", **kwargs)

    def test_metrics_format(self):
        m = self.run_training()
        self.assertEqual(m["stage"], "PILOTO")
        self.assertIn("PILOTO", m["notice"])
        self.assertEqual(m["label_source"], "human")
        self.assertEqual(m["n_segments_human"], 8)
        self.assertEqual(m["n_groups"], 4)
        self.assertEqual(m["validation"], "leave-one-group-out")
        for key in ("dataset_content_sha256", "seed", "environment", "command", "n_rows"):
            self.assertIn(key, m)
        self.assertEqual(sorted(m["overall"]), sorted(MODELS))
        for model in MODELS:
            block = m["overall"][model]
            self.assertEqual(sorted(block["mae"]), sorted(TARGETS))
            low, high = block["ci95_group_bootstrap"]["mae_mean"]
            self.assertLessEqual(low, high)
        self.assertEqual(len(m["folds"]), 4)
        self.assertNotIn("_models", m["folds"][0])
        stored = json.loads((self.root / "out" / "metrics.json").read_text(encoding="utf-8"))
        self.assertEqual(stored["n_rows"], m["n_rows"])

    def test_importance_adds_up_to_100_and_scenarios_are_reported(self):
        m = self.run_training()
        self.assertAlmostEqual(sum(v["mean_pct"] for v in m["source_importance_B3"].values()), 100, places=6)
        self.assertEqual(len(m["by_scenario"]), 4)
        self.assertEqual(sorted(m["by_scenario"]["group_001"]["mae_mean"]), sorted(MODELS))

    def test_agreement_counts_each_segment_once(self):
        m = self.run_training()
        self.assertEqual(m["agreement"]["per_target"]["object_urgency"]["pairs"], 8)
        self.assertEqual(m["agreement"]["adjudications"], 0)

    def test_predictions_are_labelled_with_their_source(self):
        m = self.run_training()
        with open(self.root / "out" / "predictions.csv", encoding="utf-8") as f:
            rows = list(csv.DictReader(f))
        self.assertEqual(len(rows), m["n_rows"] * 5 * 6)
        self.assertEqual({r["label_source"] for r in rows}, {"human"})

    @unittest.skipUnless(HAS_MATPLOTLIB, "sin matplotlib")
    def test_all_figures_are_written(self):
        m = self.run_training()
        self.assertEqual(sorted(m["figures"]), sorted(FIGURES))
        for name in FIGURES:
            self.assertGreater((self.root / "out" / name).stat().st_size, 0)


class HeuristicAndWeakTest(Base):
    def row(self, values=None, masks=()):
        names = heuristic_baseline.feature_names()
        x = np.zeros(308)
        x[266::7] = 1  # todas las fuentes NOT_RUN
        for name, value in (values or {}).items():
            i = names.index(name)
            x[i], x[133 + i] = value, 1
        for name in masks:
            x[133 + names.index(name)] = 1
        return x

    def test_nothing_visible_gives_zero(self):
        np.testing.assert_array_equal(heuristic_baseline.predict([self.row()]), [[0.0] * 6])

    def test_person_very_close_in_front_is_p0(self):
        x = self.row({"yolo_person_count_norm": 0.2, "yolo_person_front_max_area": 0.1, "depth_front": 0.9})
        self.assertEqual(heuristic_baseline.predict([x])[0, :2].tolist(), [1.0, 1.0])

    def test_unavailable_depth_is_not_read_as_close(self):
        x = self.row({"yolo_person_count_norm": 0.2, "yolo_person_front_max_area": 0.1})
        self.assertEqual(heuristic_baseline.predict([x])[0, :2].tolist(), [0.5, 0.25])  # P2, no P0

    def test_stairs_in_front_and_maneuver_near(self):
        x = self.row({"seg_floor_front_mass": 0.1, "seg_stairs_front_mass": 0.3, "navigation_active": 1,
                      "next_maneuver_distance_norm": 0.02})
        self.assertEqual(heuristic_baseline.predict([x])[0, 2:].tolist(), [1.0, 1.0, 0.75, 0.75])

    def test_weak_rules_stay_on_the_scale(self):
        rng = np.random.default_rng(0)
        names = heuristic_baseline.feature_names()
        rows = [self.row({n: float(v) for n, v in zip(names, rng.random(133))}) for _ in range(50)]
        self.assertTrue(np.isin(weak_labels.weak_targets(rows), ANNOTATION_SCALE).all())

    def test_bh_and_weak_never_become_human_targets(self):
        data = load_dataset(self.dataset())
        human = data.y.copy()
        cv = run_cv(data, labels="weak")
        np.testing.assert_array_equal(data.y, human)  # la evaluación sigue siendo humana
        self.assertFalse(np.array_equal(cv["weak"], human))
        np.testing.assert_array_equal(cv["predictions"]["BH"], heuristic_baseline.predict(data.x))
        self.assertFalse(np.array_equal(cv["predictions"]["BH"], human))
        self.assertTrue(all("label_source" not in r for r in data.rows))
        self.assertNotIn("label_source", ROW_KEYS)  # el dataset no admite otra fuente
        with self.assertRaisesRegex(DatasetError, "campos de fila"):
            validate_row({**data.rows[0], "label_source": "weak_rule_v1"})

    def test_weak_mode_is_marked_and_keeps_rule_fit_apart(self):
        m = train_pilot(self.dataset(), self.root / "weak", labels="weak", reps=20, now=NOW, command="test")
        self.assertEqual(m["label_source"], "weak_rule_v1")
        self.assertEqual(m["evaluated_against"], "human")
        self.assertEqual(m["rule_fit"]["warning"], "ajuste a la regla, no rendimiento")
        with open(self.root / "weak" / "predictions.csv", encoding="utf-8") as f:
            self.assertEqual({r["label_source"] for r in csv.DictReader(f)}, {"weak_rule_v1"})

    def test_weak_training_excludes_the_test_group(self):
        data = load_dataset(self.dataset())
        extra = data.x[:5]
        groups = np.array(["group_001"] * 5)
        cv = run_cv(data, "weak", extra, groups)
        for fold in cv["folds"]:
            if fold["test_groups"] == ["group_001"]:
                self.assertNotIn("group_001", fold["train_groups"])
                self.assertEqual(fold["n_train_rows"], int((data.groups != "group_001").sum()))
            else:
                self.assertEqual(fold["n_train_rows"], int((~np.isin(data.groups, fold["test_groups"])).sum()) + 5)


class PilotRulesTest(Base):
    def test_table(self):
        self.assertEqual(scenario_prefix("anden_obstaculos_03"), "anden_obstaculos")
        self.assertEqual(scenario_prefix("prueba_frecuencia_01"), "prueba_frecuencia")
        self.assertIsNone(scenario_prefix("pilot_corridor_01"))
        self.assertIsNone(scenario_prefix("corredor"))
        self.assertEqual(SCENARIO_GROUPS["abierto"], "group_008")

    def test_selection_reasons(self):
        cases = {
            "corredor_01": (BUILD, None),
            "pilot_corridor_01": (None, "excluida del piloto"),
            "prueba_frecuencia_01": (BUILD, "prueba de frecuencia"),
            "laboratorio_01": (BUILD, "fuera de la tabla"),
            "puerta_01": ("otro-build", "build distinto"),
            "cruce_01": (None, "build distinto"),
        }
        for i, (scenario, (build, reason)) in enumerate(cases.items()):
            s = select(load_export(self.session(i, scenario, build=build)), frozen())
            if reason is None:
                self.assertTrue(s.included, scenario)
                self.assertEqual(s.group, "group_001")
            else:
                self.assertFalse(s.included, scenario)
                self.assertIn(reason, s.reason)

    def test_same_fingerprints_but_older_build_is_excluded(self):
        # Las huellas coinciden; solo app_build_id delata el build anterior.
        e = load_export(self.session(1, "corredor_02", build=None))
        self.assertEqual(e.manifest["model_versions"], frozen()["model_versions"])
        self.assertIn("app_build_id", select(e, frozen()).reason)

    def test_groups_document_never_touches_existing_assignments(self):
        s = select(load_export(self.session(1, "puerta_01")), frozen())
        existing = {"assignments": [{"session_pseudonym": s.export.pseudonym, "leakage_group_id": "group_009"}]}
        self.assertEqual(groups_document([s], existing)["assignments"][0]["leakage_group_id"], "group_009")
        self.assertEqual(groups_document([s])["assignments"][0]["leakage_group_id"], "group_002")

    def test_frozen_build_document_is_readable_and_matches_the_repository(self):
        f = load_frozen()
        self.assertEqual(f["excluded_scenarios"], ["pilot_corridor_01"])
        self.assertEqual(len(f["app_build_id"]), 40)
        check_manifest_unchanged(f)

    def test_changed_manifest_stops(self):
        with self.assertRaisesRegex(DatasetError, "cambió respecto al build congelado"):
            check_manifest_unchanged({**load_frozen(), "feature_manifest_file_sha256": "0" * 64})

    def test_incomplete_segments_are_listed(self):
        out = synth.write_export(self.root, "S0000000000000009", annotations=(synth.ann("a", "G1", "PA", synth.labels(0.5)),))
        self.assertEqual(incomplete_segments(load_export(out)), [("G1", "INSUFFICIENT_ANNOTATORS")])


class FakeAdb:
    """adb simulado: ningún teléfono real."""

    def __init__(self, devices="List of devices attached\nR5CY device\n", files=()):
        self.devices, self.files = devices, files

    def __call__(self, *args):
        if args[0] == "devices":
            return Namespace(stdout=self.devices.encode())
        if "find" in args:
            return Namespace(stdout="\n".join(self.files).encode())
        return Namespace(stdout=b"")


class PipelineTest(Base):
    def args(self, **overrides):
        doc = self.root / "frozen.md"
        doc.write_text("```json\n" + json.dumps({
            **frozen(),
            "feature_manifest_file_sha256": sha256_file(
                Path(__file__).resolve().parents[3] / "docs" / "FUSION_FEATURE_MANIFEST.json"),
        }) + "\n```\n", encoding="utf-8")
        base = dict(exports=self.root / "exports", work=self.root / "work", results=self.root / "results", frozen=doc,
                    labels="human", seed=1, date="2026-10-30", allow_unsealed=False, allow_incomplete=False,
                    single_annotator=False)
        return Namespace(**{**base, **overrides})

    def test_no_phone_stops(self):
        with self.assertRaisesRegex(pilot_pipeline.PipelineStop, "No hay teléfono"):
            pilot_pipeline.check_phone(FakeAdb(devices="List of devices attached\n"))

    def test_unsealed_sessions_stop(self):
        files = ["no_backup/fusion_research/s1/capture.jsonl", "no_backup/fusion_research/s2/capture.jsonl",
                 "no_backup/fusion_research/s2/closure.json", "no_backup/fusion_research/s3/session.json"]
        self.assertEqual(pilot_pipeline.unsealed_sessions(files), ["s1"])
        self.assertEqual(pilot_pipeline.sealed_sessions(files), ["s2"])
        args = self.args(exports=None)
        with self.assertRaisesRegex(pilot_pipeline.PipelineStop, "sin sellar"):
            pilot_pipeline.run(args, adb=FakeAdb(files=files), log=lambda _: None)

    def test_pseudonym_matches_the_dart_exporter(self):
        self.assertEqual(pilot_pipeline.session_pseudonym("session"), synth.GOLDEN.name)

    def test_incomplete_segments_stop(self):
        synth.write_export(self.root / "exports", "S0000000000000001", scenario="corredor_01", build_id=BUILD,
                           annotations=(synth.ann("a", "G1", "PA", synth.labels(0.5)),))
        with self.assertRaisesRegex(pilot_pipeline.PipelineStop, "sin anotación FINAL"):
            pilot_pipeline.run(self.args(), log=lambda _: None)

    def test_fewer_than_3_groups_stop(self):
        self.session(1, "corredor_01")
        self.session(2, "corredor_02")
        self.session(3, "puerta_01")
        with self.assertRaisesRegex(pilot_pipeline.PipelineStop, "al menos 3"):
            pilot_pipeline.run(self.args(), log=lambda _: None)

    def test_only_excluded_sessions_stop(self):
        self.session(1, "pilot_corridor_01", build=None)
        with self.assertRaisesRegex(pilot_pipeline.PipelineStop, "build congelado"):
            pilot_pipeline.run(self.args(), log=lambda _: None)

    def test_full_run_excludes_warns_and_writes_results(self):
        for i, s in enumerate(SCENARIOS):
            self.session(i, s)
        self.session(7, "pilot_corridor_01", build=None)
        self.session(8, "prueba_frecuencia_01")
        log = []
        out = pilot_pipeline.run(self.args(), log=log.append)
        self.assertEqual(out.name, "pilot_2026-10-30")
        text = "\n".join(log)
        self.assertIn("excluida pilot_corridor_01", text)
        self.assertIn("excluida prueba_frecuencia_01", text)
        metrics = json.loads((out / "metrics.json").read_text(encoding="utf-8"))
        self.assertEqual(metrics["n_groups"], 4)
        self.assertEqual(metrics["n_segments_human"], 8)
        self.assertTrue((out / "quality_report.json").exists())
        self.assertIn("prueba_frecuencia_01", json.loads((out / "capture_rate.json").read_text(encoding="utf-8")))
        excluded = json.loads((out / "excluded_sessions.json").read_text(encoding="utf-8"))
        self.assertEqual(sorted(e["scenario_id"] for e in excluded), ["pilot_corridor_01", "prueba_frecuencia_01"])
        # Repetir con sesiones nuevas conserva leakage_groups.json.
        pilot_pipeline.run(self.args(), log=lambda _: None)

    def test_single_annotator_mode_is_opt_in_and_reported(self):
        for i, s in enumerate(SCENARIOS):
            synth.write_export(
                self.root / "exports", f"S{i:016d}", records=8, scenario=s, build_id=BUILD,
                segments=(("G1", 0, 4_000_000), ("G2", 4_000_000, 8_500_000)),
                annotations=(synth.ann("a1", "G1", "PA", synth.labels(0.5, object_relevance=0.25 * (i % 4))),
                             synth.ann("a2", "G2", "PA", synth.labels(0.25))),
            )
        with self.assertRaisesRegex(pilot_pipeline.PipelineStop, "INSUFFICIENT_ANNOTATORS"):
            pilot_pipeline.run(self.args(), log=lambda _: None)
        log = []
        out = pilot_pipeline.run(self.args(single_annotator=True), log=log.append)
        self.assertIn("un solo anotador", "\n".join(log))
        metrics = json.loads((out / "metrics.json").read_text(encoding="utf-8"))
        self.assertTrue(metrics["single_annotator"])
        self.assertIn("NO se midió", metrics["notice"])
        self.assertEqual(metrics["n_segments_human"], 8)
        self.assertEqual(metrics["agreement"]["segments_by_method"], {"single_annotator": 8})
        self.assertEqual(metrics["agreement"]["per_target"]["object_urgency"]["pairs"], 0)
        self.assertNotIn("acuerdo_anotadores.png", metrics.get("figures", []))
        report = json.loads((out / "quality_report.json").read_text(encoding="utf-8"))
        self.assertEqual(report["targets_by_method"]["single_annotator"], 8)
        dataset = next((self.root / "work").glob("dataset_*"))
        manifest = json.loads((dataset / "dataset_manifest.json").read_text(encoding="utf-8"))
        self.assertTrue(manifest["consensus"]["single_annotator"])


if __name__ == "__main__":
    unittest.main()
