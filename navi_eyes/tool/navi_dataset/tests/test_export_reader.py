"""Verificación de exportaciones y compatibilidad (TEST DATA únicamente)."""
import json
import tempfile
import unittest
from pathlib import Path

from navi_dataset.builder import load_exports
from navi_dataset.common import LEGACY_ANNOTATION_PROTOCOL, DatasetError, feature_manifest_hash
from navi_dataset.export_reader import check_compatible, load_export

from . import synth


class ExportReaderTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def test_golden_dart_export_verifies(self):
        # Contrato entre lenguajes: lo que escribe el exportador Dart se lee aquí.
        e = load_export(synth.GOLDEN, expected_feature_manifest_hash=feature_manifest_hash())
        self.assertEqual(len(e.records), 4)
        self.assertEqual(len(e.segments), 3)
        self.assertEqual(e.manifest["capture_protocol_version"], "navi_research_capture_v2")

    def test_corrupted_file_is_rejected(self):
        out = synth.copy_golden(self.root)
        capture = out / "capture.jsonl"
        capture.write_bytes(capture.read_bytes().replace(b'"r000001"', b'"r000009"', 1))
        with self.assertRaisesRegex(DatasetError, "SHA-256 discordante: capture.jsonl"):
            load_export(out)

    def test_modified_manifest_is_rejected(self):
        out = synth.copy_golden(self.root)
        m = out / "export_manifest.json"
        m.write_bytes(m.read_bytes().replace(b'"records":4', b'"records":5'))
        with self.assertRaisesRegex(DatasetError, "manifest de exportación fue modificado"):
            load_export(out)

    def test_undeclared_file_is_rejected(self):
        out = synth.copy_golden(self.root)
        (out / "photo.jpg").write_bytes(b"x")
        with self.assertRaisesRegex(DatasetError, "no declarados"):
            load_export(out)

    def test_capture_v1_is_rejected(self):
        out = synth.write_export(self.root, manifest_overrides={"capture_protocol_version": "navi_research_capture_v1"})
        with self.assertRaisesRegex(DatasetError, "capturas v1 son históricas"):
            load_export(out)

    def test_incompatible_schema_is_rejected(self):
        out = synth.write_export(self.root, manifest_overrides={"schema_version": "3.0.0"})
        with self.assertRaisesRegex(DatasetError, "esquema"):
            load_export(out)

    def test_other_feature_manifest_is_rejected(self):
        out = synth.write_export(self.root, manifest_overrides={"feature_manifest_hash": "a" * 64})
        with self.assertRaisesRegex(DatasetError, "feature_manifest_hash no coincide"):
            load_export(out, expected_feature_manifest_hash=feature_manifest_hash())

    def test_different_extractor_is_not_mixed(self):
        a = synth.write_export(self.root / "a", "S000000000000000a")
        b = synth.write_export(self.root / "b", "S000000000000000b", manifest_overrides={"extractor_sha256": "f" * 64})
        with self.assertRaisesRegex(DatasetError, "extractor_sha256"):
            load_exports([a, b])

    def test_different_schema_version_is_not_mixed(self):
        a = load_export(synth.write_export(self.root / "a", "S000000000000000a"))
        b = load_export(synth.write_export(self.root / "b", "S000000000000000b"))
        b.manifest["schema_version"] = "2.1.0"
        with self.assertRaisesRegex(DatasetError, "schema_version"):
            check_compatible([a, b])

    def test_mixed_model_versions_need_explicit_flag(self):
        a = synth.write_export(self.root / "a", "S000000000000000a")
        models = dict(synth.TEST_MODELS, yolo="other-build")
        b = synth.write_export(self.root / "b", "S000000000000000b", manifest_overrides={"model_versions": models})
        with self.assertRaisesRegex(DatasetError, "model_versions"):
            load_exports([a, b])
        self.assertEqual(len(load_exports([a, b], allow_mixed_model_versions=True)), 2)

    def test_required_extractor_is_enforced(self):
        a = synth.write_export(self.root, "S000000000000000a")
        with self.assertRaisesRegex(DatasetError, "extractor_sha256 distinto"):
            load_exports([a], require_extractor_sha256="f" * 64)

    def test_same_session_twice_is_rejected(self):
        a = synth.write_export(self.root / "a", "S000000000000000a")
        b = synth.write_export(self.root / "b", "S000000000000000a")
        with self.assertRaisesRegex(DatasetError, "más de una vez"):
            load_exports([a, b])

    def _edit_first_record(self, change):
        out = synth.write_export(self.root)
        capture = out / "capture.jsonl"
        lines = capture.read_text(encoding="utf-8").splitlines()
        record = json.loads(lines[0])
        change(record)
        lines[0] = json.dumps(record)
        capture.write_text("\n".join(lines) + "\n", encoding="utf-8")
        synth.reseal(out)
        return out

    def test_input_must_have_308_values(self):
        out = self._edit_first_record(lambda r: r["features"].pop())
        with self.assertRaisesRegex(DatasetError, "= 308"):
            load_export(out)

    def test_nan_and_infinity_are_rejected(self):
        for bad in (float("nan"), float("inf")):
            with self.subTest(bad=bad):
                self._tmp.cleanup()
                self._tmp = tempfile.TemporaryDirectory()
                self.root = Path(self._tmp.name)
                out = self._edit_first_record(lambda r: r["features"].__setitem__(0, bad))
                with self.assertRaisesRegex(DatasetError, "no finita"):
                    load_export(out)

    def test_unavailable_feature_must_be_zero(self):
        out = self._edit_first_record(lambda r: r["features"].__setitem__(100, 0.5))
        with self.assertRaisesRegex(DatasetError, "sin disponibilidad"):
            load_export(out)

    def test_final_with_null_target_is_rejected(self):
        partial = synth.labels(0.5, navigation_urgency=None)
        out = synth.write_export(self.root, annotations=(synth.ann("a1", "G1", "PA", partial),))
        with self.assertRaisesRegex(DatasetError, "sin evaluar"):
            load_export(out)

    def test_off_scale_annotation_is_rejected(self):
        out = synth.write_export(self.root, annotations=(synth.ann("a1", "G1", "PA", synth.labels(0.3)),))
        with self.assertRaisesRegex(DatasetError, "escala"):
            load_export(out)

    def test_v2_annotation_requires_boolean_evidence_consulted(self):
        for bad in (None, 1, "true"):
            with self.subTest(bad=bad):
                out = synth.write_export(
                    self.root / repr(bad), annotations=(synth.ann("a", "G1", "PA", synth.labels(0.5), evidence_consulted=bad),)
                )
                with self.assertRaisesRegex(DatasetError, "evidence_consulted"):
                    load_export(out)

    def test_v1_annotation_keeps_evidence_consulted_unrecorded(self):
        legacy = dict(synth.ann("a", "G1", "PA", synth.labels(0.5), protocol=LEGACY_ANNOTATION_PROTOCOL))
        legacy["evidence_consulted"] = None
        e = load_export(synth.write_export(self.root / "ok", annotations=(legacy,)))
        self.assertIsNone(e.annotations[0]["evidence_consulted"])
        invented = dict(legacy, evidence_consulted=False)
        with self.assertRaisesRegex(DatasetError, "no registró evidence_consulted"):
            load_export(synth.write_export(self.root / "bad", annotations=(invented,)))

    def test_v1_manifest_does_not_accept_v2_annotations(self):
        out = synth.write_export(
            self.root,
            annotations=(synth.ann("a", "G1", "PA", synth.labels(0.5)),),
            manifest_overrides={"annotation_protocol_version": LEGACY_ANNOTATION_PROTOCOL},
        )
        with self.assertRaisesRegex(DatasetError, "protocolo de anotación inválido"):
            load_export(out)

    def test_v1_and_v2_annotation_exports_are_not_mixed(self):
        legacy = synth.write_export(
            self.root, "S0000000000000001",
            manifest_overrides={"annotation_protocol_version": LEGACY_ANNOTATION_PROTOCOL},
        )
        current = synth.write_export(self.root, "S0000000000000002")
        with self.assertRaisesRegex(DatasetError, "annotation_protocol_version"):
            check_compatible([load_export(legacy), load_export(current)])

    def _edit(self, out, name, change):
        path = out / name
        rows = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line]
        for row in rows:
            change(row)
        path.write_bytes("".join(json.dumps(r, sort_keys=True, separators=(",", ":"), ensure_ascii=False) + "\n"
                                 for r in rows).encode("utf-8"))
        synth.reseal(out)

    def test_capture_with_field_recorder_on_is_rejected(self):
        out = synth.write_export(self.root)
        self._edit(out, "closure.json", lambda r: r.update(traffic_light_field_recorder_active_at_start=True))
        with self.assertRaisesRegex(DatasetError, "grabador de recortes"):
            load_export(out)

    def test_field_recorder_flag_absent_or_false_is_accepted(self):
        out = synth.write_export(self.root)
        self.assertFalse(load_export(out).closure["traffic_light_field_recorder_active_at_start"])
        self._edit(out, "closure.json", lambda r: r.pop("traffic_light_field_recorder_active_at_start"))
        load_export(out)  # capturas anteriores a la Fase 2

    def test_segment_origin_values(self):
        out = synth.write_export(self.root)
        for value in ("proposed_accepted", "proposed_edited", "manual", None):
            self._edit(out, "segments.jsonl", lambda r, v=value: r.update(segment_origin=v))
            self.assertEqual(load_export(out).segments[0]["segment_origin"], value)
        self._edit(out, "segments.jsonl", lambda r: r.update(segment_origin="auto"))
        with self.assertRaisesRegex(DatasetError, "segment_origin"):
            load_export(out)

    def test_events_are_validated(self):
        ok = {"at_relative_us": 1_000_000, "label": "puerta", "source": "button"}
        self.assertEqual(load_export(synth.write_export(self.root / "ok", events=(ok,))).events, [ok])
        for name, bad in (
            ("label", dict(ok, label="ambulancia")),
            ("source", dict(ok, source="voz")),
            ("extra", dict(ok, lat=4.1)),
            ("time", dict(ok, at_relative_us=99_000_000)),
        ):
            with self.subTest(name), self.assertRaisesRegex(DatasetError, "marcador"):
                load_export(synth.write_export(self.root / name, events=(bad,)))

    def test_exports_without_events_file_are_still_read(self):
        out = synth.write_export(self.root)
        (out / "events.jsonl").unlink()
        synth.reseal(out)
        self.assertEqual(load_export(out).events, [])


if __name__ == "__main__":
    unittest.main()
