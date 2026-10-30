"""Pruebas del evaluador del semáforo congelado.

Usa los 12 recortes reales de `test/fixtures/semaforo` con las salidas que
dio el cuaderno (las mismas que verifica la prueba Dart de la app). Las listas
de etiquetas de `MetricsTest` son SINTÉTICAS: solo comprueban la aritmética.

Desde navi_eyes/:  python -m unittest discover -s training/traffic_light/tests
"""
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

import evaluate  # noqa: E402
from PIL import Image  # noqa: E402

FIXTURES = HERE.parents[2] / "test" / "fixtures" / "semaforo"
EXPECTED = json.loads((FIXTURES / "esperado.json").read_text(encoding="utf-8"))


class SameInferenceAsAppTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.model = evaluate.FrozenModel()

    def test_features_and_probabilities_match_the_notebook(self):
        for case in EXPECTED:
            with self.subTest(case["archivo"]), Image.open(FIXTURES / case["archivo"]) as image:
                features = self.model.extract(image.convert("RGB"))
                self.assertEqual(len(features), 395)
                for got, want in zip(features, case["caracteristicas"]):
                    self.assertAlmostEqual(got, want, places=6)
                p = self.model.probabilities(image)
                for got, want in zip(p, case["probabilidades"]):
                    self.assertAlmostEqual(float(got), want, places=6)

    def test_threshold_gives_unknown(self):
        self.assertEqual(evaluate.decide([0.39, 0.1, 0, 0, 0, 0]), (evaluate.UNKNOWN, 0.39))
        self.assertEqual(evaluate.decide([0.1, 0.4, 0, 0, 0, 0])[0], "amarillo")


class MetricsTest(unittest.TestCase):
    """Listas SINTÉTICAS de etiquetas: no son resultados."""

    def test_unknown_counts_as_error_and_critical_confusions(self):
        real = ["rojo", "rojo", "verde", "peatonal_rojo", "peatonal_verde", "apagado"]
        pred = ["rojo", "desconocido", "rojo", "rojo", "peatonal_verde", "apagado"]
        argmax = ["rojo", "rojo", "rojo", "rojo", "peatonal_verde", "apagado"]
        m = evaluate.compute_metrics(real, pred, argmax)
        self.assertEqual(m["n"], 6)
        self.assertAlmostEqual(m["accuracy"], 3 / 6)
        self.assertAlmostEqual(m["accuracy_argmax_sin_umbral"], 4 / 6)
        self.assertAlmostEqual(m["unknown_rate"], 1 / 6)
        self.assertAlmostEqual(m["accuracy_excluding_unknown"], 3 / 5)
        self.assertEqual(m["critical_confusions"]["red_green"]["indices"], [2])
        self.assertEqual(m["critical_confusions"]["pedestrian_vehicular"]["indices"], [3])
        self.assertEqual(m["confusion_matrix"]["values"][0][6], 1)  # rojo → desconocido
        self.assertAlmostEqual(m["per_class"]["rojo"]["precision"], 1 / 3)
        self.assertAlmostEqual(m["per_class"]["rojo"]["recall"], 1 / 2)


class EndToEndTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def test_folder_by_class_produces_all_outputs(self):
        data = self.tmp / "recortes"
        for case in EXPECTED:
            (data / case["clase"]).mkdir(parents=True, exist_ok=True)
            shutil.copy(FIXTURES / case["archivo"], data / case["clase"] / case["archivo"])
        log = self.tmp / "recortes.csv"
        log.write_text("archivo,prediccion\nrojo_0.png,rojo\nverde_4.png,amarillo\n", encoding="utf-8")
        m = evaluate.evaluate(data, self.tmp / "out", app_log=log)
        self.assertEqual(m["n"], 12)
        self.assertEqual(m["accuracy"], 1.0)
        self.assertEqual(m["model_sha256"], evaluate.sha256(evaluate.APP_MODEL))
        self.assertEqual(m["app_parity"], {"compared": 2, "same_prediction": 1})
        self.assertTrue((self.tmp / "out" / "predictions.csv").exists())
        self.assertTrue((self.tmp / "out" / "metrics.json").exists())
        self.assertEqual(m["confusion_matrix_png"], (self.tmp / "out" / "confusion_matrix.png").exists())

    def test_empty_folder_is_rejected(self):
        with self.assertRaises(SystemExit):
            evaluate.evaluate(self.tmp, self.tmp / "out")


if __name__ == "__main__":
    unittest.main()
