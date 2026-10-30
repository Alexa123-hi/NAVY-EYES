"""Dataset, pesos, grupos, split, test sellado y procedencia (TEST DATA)."""
import json
import math
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path

from navi_dataset.builder import build_dataset, build_rows, load_exports, validate_row, verify_dataset
from navi_dataset.common import DatasetError, read_jsonl
from navi_dataset.groups import load_groups, template
from navi_dataset.report import quality_report
from navi_dataset.split import load_sealed, make_split, seal_test

from . import synth

FIXED_NOW = datetime(2026, 10, 29, tzinfo=timezone.utc)
FORBIDDEN_TOKENS = {
    "lat", "lng", "lon", "latitude", "longitude", "coordinates", "coordinate", "address",
    "image", "photo", "video", "audio", "query", "search", "polyline", "geometry", "text",
}
FORBIDDEN_KEYS = {"destination", "destination_name", "route", "provider_timestamp_utc", "timestamp_utc",
                  "created_utc", "device_group_label", "session_id"}


def walk_keys(value):
    if isinstance(value, dict):
        for k, v in value.items():
            yield k
            yield from walk_keys(v)
    elif isinstance(value, list):
        for v in value:
            yield from walk_keys(v)


class BuilderTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def five_groups(self):
        exports = [synth.agreed_export(self.root / "exports", f"S00000000000000{i}") for i in range(5)]
        groups = synth.groups_file(self.root, {f"S00000000000000{i}": f"group_{i + 1:03d}" for i in range(5)})
        return exports, groups

    def build(self, exports, groups, name="dataset", **kwargs):
        return build_dataset(exports, groups, self.root / name, now=FIXED_NOW, **kwargs)

    def test_golden_rows_targets_and_weights(self):
        export = synth.copy_golden(self.root)
        groups = synth.groups_file(self.root, {"Sfa0c66cf90281418": "group_001"})
        self.build([export], groups, no_split=True)
        rows = read_jsonl(self.root / "dataset" / "rows" / "unsplit.jsonl")
        self.assertEqual(len(rows), 4)
        by_method = {}
        for r in rows:
            by_method.setdefault(r["meta"]["target_method"], []).append(r)
        exact, mean, judged = by_method["exact_agreement"], by_method["mean_agreement"], by_method["adjudicated"]
        self.assertEqual(exact[0]["target"], [0.0, 0.5, 0.5, 0.5, 0.5, 0.5])  # el 0 sigue siendo 0
        self.assertEqual(exact[0]["sample_weight"], 1.0)
        self.assertEqual([r["target"] for r in mean], [[0.625] * 6] * 2)
        self.assertEqual([r["sample_weight"] for r in mean], [0.5, 0.5])
        self.assertEqual(judged[0]["target"], [0.5] * 6)
        self.assertEqual(judged[0]["meta"]["adjudication"]["adjudicator_role"], "INDEPENDENT")
        # A y B originales se conservan para auditoría.
        self.assertEqual(sorted(a["values"][0] for a in mean[0]["meta"]["annotations"]), [0.5, 0.75])

    def test_rows_have_308_inputs_6_targets_and_finite_values(self):
        exports, groups = self.five_groups()
        self.build(exports, groups)
        for name in ("train", "validation", "test"):
            for r in read_jsonl(self.root / "dataset" / "rows" / f"{name}.jsonl"):
                validate_row(r)
                self.assertEqual(len(r["input"]), 308)
                self.assertEqual(len(r["target"]), 6)
                self.assertTrue(all(math.isfinite(v) for v in r["input"] + r["target"]))

    def test_input_is_exactly_features_masks_states_and_meta_stays_out(self):
        export = synth.copy_golden(self.root)
        exports = load_exports([export])
        mapping = load_groups(synth.groups_file(self.root, {"Sfa0c66cf90281418": "group_001"}), exports)
        rows = build_rows(exports, mapping)
        records = {r["record_id"]: r for r in exports[0].records}
        for row in rows:
            source = records[row["meta"]["record_id"]]
            self.assertEqual(
                row["input"], source["features"] + source["availability_masks"] + source["component_status_masks"]
            )
            self.assertNotIn("input", row["meta"])
            self.assertEqual(set(row), {"dataset_schema", "row_id", "input", "target", "sample_weight", "split",
                                        "cv_fold", "meta"})

    def test_sample_weights_sum_to_one_per_segment(self):
        export = synth.write_export(
            self.root / "e", "S0000000000000001", records=6,
            segments=(("G1", 0, 3_000_000), ("G2", 3_000_000, 6_500_000)),
            annotations=(
                synth.ann("a1", "G1", "PA", synth.labels(0.5)), synth.ann("b1", "G1", "PB", synth.labels(0.5)),
                synth.ann("a2", "G2", "PA", synth.labels(0.25)), synth.ann("b2", "G2", "PB", synth.labels(0.5)),
            ),
        )
        groups = synth.groups_file(self.root, {"S0000000000000001": "group_001"})
        self.build([export], groups, no_split=True)
        rows = read_jsonl(self.root / "dataset" / "rows" / "unsplit.jsonl")
        totals = {}
        for r in rows:
            totals[r["meta"]["segment_id"]] = totals.get(r["meta"]["segment_id"], 0) + r["sample_weight"]
        self.assertEqual(set(totals), {"G1", "G2"})
        for total in totals.values():
            self.assertAlmostEqual(total, 1.0, places=12)

    def test_pending_excluded_and_unresolved_segments_do_not_enter(self):
        segments = tuple((f"G{i}", i * 1_000_000, (i + 1) * 1_000_000) for i in range(4))
        export = synth.write_export(
            self.root / "e", "S0000000000000001", records=4, segments=segments,
            annotations=(
                synth.ann("a0", "G0", "PA", synth.labels(0.5)),
                synth.ann("b0", "G0", "PB", synth.labels(None), status="PENDING", reason="needs_review"),
                synth.ann("a1", "G1", "PA", synth.labels(0.5)),
                synth.ann("b1", "G1", "PB", synth.labels(None), status="EXCLUDED", reason="protocol_violation"),
                synth.ann("a2", "G2", "PA", synth.labels(0.0)),
                synth.ann("b2", "G2", "PB", synth.labels(1.0)),
                synth.ann("a3", "G3", "PA", synth.labels(0.25)),
                synth.ann("b3", "G3", "PB", synth.labels(0.25)),
            ),
        )
        groups = synth.groups_file(self.root, {"S0000000000000001": "group_001"})
        self.build([export], groups, no_split=True)
        rows = read_jsonl(self.root / "dataset" / "rows" / "unsplit.jsonl")
        self.assertEqual({r["meta"]["segment_id"] for r in rows}, {"G3"})
        report = json.loads((self.root / "dataset" / "quality_report.json").read_text(encoding="utf-8"))
        self.assertEqual(report["segment_status"]["PENDING"], 1)
        self.assertEqual(report["segment_status"]["EXCLUDED"], 1)
        self.assertEqual(report["segment_status"]["NEEDS_ADJUDICATION"], 1)
        self.assertEqual(report["discarded_records"]["in_non_eligible_segments"], 3)

    def test_leakage_groups_must_be_explicit_and_neutral(self):
        exports, _ = self.five_groups()
        loaded = load_exports(exports)
        partial = synth.groups_file(self.root, {"S000000000000000" + "0": "group_001"}, "partial.json")
        with self.assertRaisesRegex(DatasetError, "sin leakage_group_id explícito"):
            load_groups(partial, loaded)
        named = synth.groups_file(self.root, {e.pseudonym: "biblioteca_central" for e in loaded}, "named.json")
        with self.assertRaisesRegex(DatasetError, "sin nombres de lugares"):
            load_groups(named, loaded)
        # La plantilla une por etiqueta del dispositivo, pero requiere revisión humana.
        self.assertIn("ARCHIVO DE TRABAJO PRIVADO", template(loaded)["note"])

    def test_no_group_in_two_splits_and_split_is_reproducible(self):
        exports, groups = self.five_groups()
        a = self.build(exports, groups, "a", seed=7)
        b = self.build(exports, groups, "b", seed=7)
        self.assertEqual(a["content_sha256"], b["content_sha256"])
        self.assertEqual(a["split"], b["split"])
        sets = [set(a["split"]["groups"][n]) for n in ("train", "validation", "test")]
        self.assertFalse(sets[0] & sets[1] or sets[0] & sets[2] or sets[1] & sets[2])
        self.assertEqual(len(a["split"]["groups"]["test"]), 1)  # ~20 % de 5 grupos
        for name in ("train", "validation", "test"):
            for r in read_jsonl(self.root / "a" / "rows" / f"{name}.jsonl"):
                self.assertIn(r["meta"]["leakage_group_id"], a["split"]["groups"][name])

    def test_split_needs_three_groups(self):
        export = synth.agreed_export(self.root / "e", "S0000000000000001")
        groups = synth.groups_file(self.root, {"S0000000000000001": "group_001"})
        with self.assertRaisesRegex(DatasetError, "al menos 3 leakage groups"):
            self.build([export], groups)

    def test_sealed_test_keeps_its_groups(self):
        exports, groups = self.five_groups()
        first = self.build(exports, groups, "first", seed=1)
        sealed_path = self.root / "sealed_test.json"
        seal_test(first["split"], first["content_sha256"], "pilot_v1", sealed_path)
        with self.assertRaisesRegex(DatasetError, "no se reemplaza"):
            seal_test(first["split"], first["content_sha256"], "pilot_v1", sealed_path)
        sealed = load_sealed(sealed_path)
        # Otra semilla y un grupo nuevo: el test sellado no se mueve y el nuevo no entra a test.
        extra = synth.agreed_export(self.root / "exports", "S0000000000000009")
        groups2 = synth.groups_file(
            self.root, {**{f"S00000000000000{i}": f"group_{i + 1:03d}" for i in range(5)},
                        "S0000000000000009": "group_009"}, "groups2.json")
        second = self.build(exports + [extra], groups2, "second", seed=99, sealed_test_path=sealed_path)
        self.assertEqual(second["split"]["groups"]["test"], sealed["test_groups"])
        self.assertNotIn("group_009", second["split"]["groups"]["test"])
        self.assertEqual(second["split"]["sealed_test"]["seal_sha256"], sealed["seal_sha256"])

    def test_sealed_test_detects_incompatible_regeneration_and_tampering(self):
        exports, groups = self.five_groups()
        first = self.build(exports, groups, "first", seed=1)
        sealed_path = self.root / "sealed_test.json"
        sealed = seal_test(first["split"], first["content_sha256"], "pilot_v1", sealed_path)
        test_group = sealed["test_groups"][0]
        remaining = [e for e in exports if f"group_{int(e.name[-1]) + 1:03d}" != test_group]
        with self.assertRaisesRegex(DatasetError, "test sellado"):
            make_split([f"group_{int(e.name[-1]) + 1:03d}" for e in remaining], sealed=sealed)
        data = json.loads(sealed_path.read_text(encoding="utf-8"))
        data["test_groups"] = ["group_999"]
        sealed_path.write_text(json.dumps(data), encoding="utf-8")
        with self.assertRaisesRegex(DatasetError, "fue modificado"):
            load_sealed(sealed_path)

    def test_dataset_provenance_is_verifiable(self):
        exports, groups = self.five_groups()
        m = self.build(exports, groups)
        verified = verify_dataset(self.root / "dataset")
        self.assertEqual(verified["content_sha256"], m["content_sha256"])
        for key in ("dataset_schema", "builder", "feature_manifest_hash", "extractor", "model_versions", "inputs",
                    "counts", "consensus", "sample_weight", "split", "split_sha256", "files", "build_info"):
            self.assertIn(key, m)
        self.assertEqual(len(m["inputs"]), 5)
        self.assertEqual(m["counts"]["leakage_groups"], 5)
        train = self.root / "dataset" / "rows" / "train.jsonl"
        train.write_bytes(train.read_bytes().replace(b'"sample_weight":0.25', b'"sample_weight":0.26', 1))
        with self.assertRaisesRegex(DatasetError, "SHA-256 discordante"):
            verify_dataset(self.root / "dataset")

    def test_manifest_edit_is_detected(self):
        exports, groups = self.five_groups()
        self.build(exports, groups)
        manifest = self.root / "dataset" / "dataset_manifest.json"
        manifest.write_text(manifest.read_text(encoding="utf-8").replace('"seed": 20261029', '"seed": 1'),
                            encoding="utf-8")
        with self.assertRaisesRegex(DatasetError, "modificado"):
            verify_dataset(self.root / "dataset")

    def test_dataset_contains_no_private_fields_or_note_text(self):
        notes = [{"note_id": "n1", "at_relative_us": 300000, "origin": "live", "author": "PA",
                  "text": "Nota libre privada"}]
        export = synth.write_export(
            self.root / "e", "S0000000000000001", notes=notes,
            annotations=(synth.ann("a", "G1", "PA", synth.labels(0.5)), synth.ann("b", "G1", "PB", synth.labels(0.5))),
        )
        groups = synth.groups_file(self.root, {"S0000000000000001": "group_001"})
        self.build([export], groups, no_split=True)
        for path in (self.root / "dataset").rglob("*"):
            if not path.is_file():
                continue
            content = path.read_text(encoding="utf-8")
            self.assertNotIn("Nota libre privada", content, path.name)
            self.assertNotIn("test_group", content, path.name)  # etiqueta del dispositivo
            if path.suffix in (".json", ".jsonl"):
                docs = [json.loads(l) for l in content.splitlines() if l] if path.suffix == ".jsonl" else [
                    json.loads(content)]
                for doc in docs:
                    for key in walk_keys(doc):
                        self.assertNotIn(key.lower(), FORBIDDEN_KEYS, f"{path.name}: {key}")
                        for token in key.lower().split("_"):
                            self.assertNotIn(token, FORBIDDEN_TOKENS, f"{path.name}: {key}")

    def test_zero_exports_means_zero_real_samples(self):
        self.assertIn("0 real samples", quality_report([])["notice"])
        groups = synth.groups_file(self.root, {})
        with self.assertRaisesRegex(DatasetError, "0 real samples"):
            build_dataset([], groups, self.root / "dataset")

    def test_existing_dataset_is_never_overwritten(self):
        exports, groups = self.five_groups()
        self.build(exports, groups)
        with self.assertRaisesRegex(DatasetError, "no se sobrescribe"):
            self.build(exports, groups)

    def export_with(self, name, annotations, records=4):
        return synth.write_export(
            self.root / name, "S0000000000000001", records=records,
            segments=(("G1", 0, records * 1_000_000 + 500_000),), annotations=annotations,
        )

    def rows_of(self, export):
        exports = load_exports([export])
        mapping = load_groups(synth.groups_file(self.root, {"S0000000000000001": "group_001"}), exports)
        return build_rows(exports, mapping)

    def test_evidence_consulted_is_audit_meta_only(self):
        consulted = self.export_with("consulted", (
            synth.ann("a", "G1", "PA", synth.labels(0.5), evidence_consulted=True),
            synth.ann("b", "G1", "PB", synth.labels(0.75), evidence_consulted=False),
        ))
        plain = self.export_with("plain", (
            synth.ann("a", "G1", "PA", synth.labels(0.5)),
            synth.ann("b", "G1", "PB", synth.labels(0.75)),
        ))
        rows, base = self.rows_of(consulted), self.rows_of(plain)
        self.assertEqual(len(rows), 4)
        for r, b in zip(rows, base):
            validate_row(r)
            self.assertEqual(len(r["input"]), 308)
            self.assertEqual(len(r["target"]), 6)
            # Mismas entradas, targets, pesos y grupo: el campo no influye.
            for key in ("input", "target", "sample_weight", "split", "cv_fold"):
                self.assertEqual(r[key], b[key])
            self.assertEqual(r["meta"]["leakage_group_id"], b["meta"]["leakage_group_id"])
            self.assertNotIn("evidence_consulted", r)
            self.assertEqual(
                {a["annotator"]: a["evidence_consulted"] for a in r["meta"]["annotations"]},
                {"PA": True, "PB": False},
            )

    def test_third_annotator_pending_or_excluded_keeps_the_rows(self):
        export = self.export_with("third", (
            synth.ann("a", "G1", "PA", synth.labels(0.5)),
            synth.ann("b", "G1", "PB", synth.labels(0.75)),
            synth.ann("c", "G1", "PC", synth.labels(None), status="EXCLUDED", reason="protocol_violation"),
            synth.ann("d", "G1", "PD", synth.labels(None), status="PENDING", reason="uncertain_recall"),
        ))
        rows = self.rows_of(export)
        self.assertEqual(len(rows), 4)
        self.assertEqual(rows[0]["target"], [0.625] * 6)
        self.assertAlmostEqual(sum(r["sample_weight"] for r in rows), 1.0, places=12)
        self.assertEqual(
            sorted((i["annotator"], i["status"]) for i in rows[0]["meta"]["ignored_annotations"]),
            [("PC", "EXCLUDED"), ("PD", "PENDING")],
        )
        report = quality_report(load_exports([export]))
        self.assertEqual(report["ignored_non_final_heads"], 2)
        self.assertEqual(report["evidence_consulted_current_final"], {"true": 0, "false": 2, "not_recorded": 0})

    def test_three_final_rows_use_the_continuous_mean(self):
        rows = self.rows_of(self.export_with("three", (
            synth.ann("a", "G1", "PA", synth.labels(0.5)),
            synth.ann("b", "G1", "PB", synth.labels(0.75)),
            synth.ann("c", "G1", "PC", synth.labels(0.5)),
        )))
        for v in rows[0]["target"]:
            self.assertAlmostEqual(v, 0.5833333333333334, places=12)
        self.assertEqual(sorted(a["values"][0] for a in rows[0]["meta"]["annotations"]), [0.5, 0.5, 0.75])

    def test_segment_origin_is_meta_and_capture_rate_is_reported(self):
        export = self.export_with("origin", (
            synth.ann("a", "G1", "PA", synth.labels(0.5)),
            synth.ann("b", "G1", "PB", synth.labels(0.5)),
        ))
        rows = self.rows_of(export)
        self.assertTrue(all(r["meta"]["segment_origin"] == "manual" for r in rows))
        self.assertTrue(all(len(r["input"]) == 308 for r in rows))
        report = quality_report(load_exports([export]))
        self.assertEqual(report["segment_origin"], {"manual": 1})
        rate = report["capture_rate"]["S0000000000000001"]
        # TEST DATA: 4 filas a 1 s en 4,5 s de sesión.
        self.assertEqual(rate["records"], 4)
        self.assertEqual(rate["interval_ms"]["median"], 1000)
        self.assertAlmostEqual(rate["records_per_second"], 4 / 4.5)

    def test_events_reach_meta_but_never_input_or_target(self):
        annotations = (
            synth.ann("a", "G1", "PA", synth.labels(0.5)),
            synth.ann("b", "G1", "PB", synth.labels(0.5)),
        )
        event = {"at_relative_us": 1_500_000, "label": "giro", "source": "volume_key"}
        marked = self.rows_of(synth.write_export(
            self.root / "marked", "S0000000000000001", records=4,
            segments=(("G1", 0, 4_500_000),), annotations=annotations, events=(event,),
        ))
        plain = self.rows_of(self.export_with("plain2", annotations))
        for m, p in zip(marked, plain):
            validate_row(m)
            for key in ("input", "target", "sample_weight", "split", "cv_fold"):
                self.assertEqual(m[key], p[key])
            self.assertEqual(m["meta"]["segment_events"], [{"at_relative_us": 1_500_000, "label": "giro"}])
            self.assertEqual(p["meta"]["segment_events"], [])


if __name__ == "__main__":
    unittest.main()
