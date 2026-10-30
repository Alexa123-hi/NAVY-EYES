"""Evalúa el clasificador de semáforos CONGELADO de la app sobre una carpeta de
recortes ya etiquetados por una persona.

La carpeta debe tener una subcarpeta por clase (las que falten se ignoran):
    rojo/ amarillo/ verde/ apagado/ peatonal_rojo/ peatonal_verde/

Ruta de inferencia igual a la de la app (`TrafficLightClassifier.classify`):
las 395 características se calculan con la celda del cuaderno que define
`extraer_caracteristicas` (se ejecuta tal cual, así no hay una segunda copia del
código), se normalizan con `media`/`desviacion` del JSON, se promedian las 5
redes sobre el recorte y su espejo, se elige la salida mayor y, si es menor que
0,4, la predicción es «desconocido». Los pesos son los del asset
(`assets/models/semaforo_colombia.json`); nunca se modifican.

Salidas en --out: predictions.csv, metrics.json y confusion_matrix.png.

Uso:
    python training/traffic_light/evaluate.py CARPETA --out SALIDA [--app-log recortes.csv]
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import json
import platform
import sys
from datetime import datetime, timezone
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

HERE = Path(__file__).resolve().parent
NOTEBOOK = HERE / "RedNeuronal_Semaforos_colombia.ipynb"
APP_MODEL = HERE.parents[1] / "assets" / "models" / "semaforo_colombia.json"
CLASSES = ["rojo", "amarillo", "verde", "apagado", "peatonal_rojo", "peatonal_verde"]
UNKNOWN = "desconocido"
THRESHOLD = 0.4  # TrafficLightClassifier.minimumProbability
EXTENSIONS = {".png", ".jpg", ".jpeg"}
COLOR = {"rojo": "rojo", "peatonal_rojo": "rojo", "verde": "verde", "peatonal_verde": "verde",
         "amarillo": "amarillo", "apagado": "apagado"}
PEDESTRIAN = {"peatonal_rojo", "peatonal_verde"}
LIT = {"rojo", "amarillo", "verde", "peatonal_rojo", "peatonal_verde"}


def sha256(path: Path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def notebook_feature_extractor():
    """`extraer_caracteristicas` del cuaderno, ejecutando su propia celda."""
    cells = json.loads(NOTEBOOK.read_text(encoding="utf-8"))["cells"]
    for cell in cells:
        source = "".join(cell["source"])
        if cell["cell_type"] == "code" and "def extraer_caracteristicas" in source:
            namespace = {}
            exec(compile(source, "<celda de características>", "exec"), namespace)
            return namespace["extraer_caracteristicas"]
    raise RuntimeError("El cuaderno no define extraer_caracteristicas.")


class FrozenModel:
    """Las 5 redes del asset, con la misma aritmética que la app."""

    def __init__(self, path: Path = APP_MODEL):
        m = json.loads(Path(path).read_text(encoding="utf-8"))
        if m["clases"] != CLASSES:
            raise ValueError(f"Clases del modelo inesperadas: {m['clases']}")
        self.path = Path(path)
        self.w1 = np.asarray(m["W1"], float)
        self.w2 = np.asarray(m["W2"], float)
        self.b1 = np.asarray(m["Wb1"], float)
        self.b2 = np.asarray(m["Wb2"], float)
        self.bias = float(m["sesgo"])
        self.mean = np.asarray(m["media"], float)
        self.std = np.asarray(m["desviacion"], float)
        self.extract = notebook_feature_extractor()

    @staticmethod
    def _sigmoid(z):
        return 1 / (1 + np.exp(-np.clip(z, -50, 50)))

    def predict_features(self, features) -> np.ndarray:
        x = (np.asarray(features, float) - self.mean) / self.std
        outputs = [
            self._sigmoid(self.bias * b2 + self._sigmoid(self.bias * b1 + x @ w1) @ w2)
            for w1, w2, b1, b2 in zip(self.w1, self.w2, self.b1, self.b2)
        ]
        return np.mean(outputs, axis=0)

    def probabilities(self, image: Image.Image) -> np.ndarray:
        image = image.convert("RGB")
        a = self.predict_features(self.extract(image))
        b = self.predict_features(self.extract(ImageOps.mirror(image)))
        return (a + b) / 2


def decide(probabilities) -> tuple[str, float]:
    best = int(np.argmax(probabilities))
    p = float(probabilities[best])
    return (CLASSES[best] if p >= THRESHOLD else UNKNOWN), p


def labelled_images(folder: Path) -> list[tuple[Path, str]]:
    items = []
    for label in CLASSES:
        directory = folder / label
        if directory.is_dir():
            items += [(p, label) for p in sorted(directory.iterdir()) if p.suffix.lower() in EXTENSIONS]
    return items


def compute_metrics(real: list[str], predicted: list[str], argmax_predicted: list[str]) -> dict:
    """Métricas con «desconocido» como error (la app no anuncia un color)."""
    n = len(real)
    columns = CLASSES + [UNKNOWN]
    matrix = [[sum(1 for r, p in zip(real, predicted) if r == rc and p == pc) for pc in columns] for rc in CLASSES]
    per_class = {}
    for i, c in enumerate(CLASSES):
        tp = matrix[i][i]
        support = sum(matrix[i])
        predicted_c = sum(row[i] for row in matrix)
        precision = tp / predicted_c if predicted_c else None
        recall = tp / support if support else None
        f1 = (2 * precision * recall / (precision + recall)) if precision and recall else (0.0 if support else None)
        per_class[c] = {"n": support, "precision": precision, "recall": recall, "f1": f1}
    f1s = [v["f1"] for v in per_class.values() if v["n"]]
    known = [(r, p) for r, p in zip(real, predicted) if p != UNKNOWN]
    red_green = [i for i, (r, p) in enumerate(zip(real, predicted))
                 if p != UNKNOWN and {COLOR[r], COLOR[p]} == {"rojo", "verde"}]
    ped_veh = [i for i, (r, p) in enumerate(zip(real, predicted))
               if r in LIT and p in LIT and (r in PEDESTRIAN) != (p in PEDESTRIAN)]
    return {
        "n": n,
        "accuracy": sum(r == p for r, p in zip(real, predicted)) / n if n else None,
        "accuracy_argmax_sin_umbral": sum(r == p for r, p in zip(real, argmax_predicted)) / n if n else None,
        "unknown_rate": sum(p == UNKNOWN for p in predicted) / n if n else None,
        "accuracy_excluding_unknown": sum(r == p for r, p in known) / len(known) if known else None,
        "color_correct": sum(p != UNKNOWN and COLOR[r] == COLOR[p] for r, p in zip(real, predicted)) / n if n else None,
        "macro_f1": sum(f1s) / len(f1s) if f1s else None,
        "per_class": per_class,
        "critical_confusions": {
            "red_green": {"count": len(red_green), "indices": red_green},
            "pedestrian_vehicular": {"count": len(ped_veh), "indices": ped_veh},
        },
        "confusion_matrix": {"rows_real": CLASSES, "columns_predicted": columns, "values": matrix},
    }


def plot_confusion(metrics: dict, path: Path, title: str) -> bool:
    try:
        import matplotlib

        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
    except ImportError:
        return False
    m = np.asarray(metrics["confusion_matrix"]["values"])
    fig, ax = plt.subplots(figsize=(8, 6))
    ax.imshow(m, cmap="Blues")
    ax.set_xticks(range(m.shape[1]), metrics["confusion_matrix"]["columns_predicted"], rotation=45, ha="right")
    ax.set_yticks(range(m.shape[0]), metrics["confusion_matrix"]["rows_real"])
    ax.set_xlabel("Predicción (umbral 0,4)")
    ax.set_ylabel("Real (etiqueta humana)")
    ax.set_title(title)
    for i in range(m.shape[0]):
        for j in range(m.shape[1]):
            ax.text(j, i, int(m[i, j]), ha="center", va="center", color="white" if m[i, j] > m.max() / 2 else "black")
    fig.tight_layout()
    fig.savefig(path, dpi=120)
    plt.close(fig)
    return True


def _shown(path: Path) -> str:
    """Ruta relativa a navi_eyes/ si está dentro del repo (no expone carpetas personales)."""
    resolved = Path(path).resolve()
    try:
        return resolved.relative_to(HERE.parents[1]).as_posix()
    except ValueError:
        return resolved.name


def read_app_log(path: Path) -> dict:
    """recortes.csv del teléfono: archivo → predicción que dio la app."""
    with open(path, encoding="utf-8", newline="") as f:
        return {row["archivo"]: row for row in csv.DictReader(f)}


def evaluate(folder: Path, out: Path, model_path: Path = APP_MODEL, app_log: Path | None = None,
             command: str | None = None) -> dict:
    folder, out = Path(folder), Path(out)
    items = labelled_images(folder)
    if not items:
        raise SystemExit(f"No hay imágenes en subcarpetas de clase dentro de {folder}.")
    model = FrozenModel(model_path)
    app = read_app_log(app_log) if app_log else {}
    rows, real, predicted, argmaxes = [], [], [], []
    for path, label in items:
        with Image.open(path) as image:
            p = model.probabilities(image)
        decision, prob = decide(p)
        row = {
            "archivo": path.relative_to(folder).as_posix(),
            "real": label,
            "predicha": decision,
            "prob_max": round(prob, 6),
            **{c: round(float(v), 6) for c, v in zip(CLASSES, p)},
        }
        if app:
            logged = app.get(path.name)
            row["predicha_app"] = logged["prediccion"] if logged else ""
        rows.append(row)
        real.append(label)
        predicted.append(decision)
        argmaxes.append(CLASSES[int(np.argmax(p))])
    out.mkdir(parents=True, exist_ok=True)
    with open(out / "predictions.csv", "w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)
    metrics = compute_metrics(real, predicted, argmaxes)
    for key in ("red_green", "pedestrian_vehicular"):
        block = metrics["critical_confusions"][key]
        block["files"] = [rows[i]["archivo"] for i in block.pop("indices")]
    if app:
        compared = [r for r in rows if r.get("predicha_app")]
        metrics["app_parity"] = {
            "compared": len(compared),
            "same_prediction": sum(r["predicha_app"] == r["predicha"] for r in compared),
        }
    import PIL

    metrics.update({
        "dataset_folder": _shown(folder),
        "model_path": _shown(model_path),
        "model_sha256": sha256(model_path),
        "notebook_sha256": sha256(NOTEBOOK),
        "threshold": THRESHOLD,
        "date_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "command": command or " ".join(sys.argv),
        "environment": {"python": platform.python_version(), "numpy": np.__version__, "pillow": PIL.__version__},
        "note": "Etiquetas reales asignadas por personas (subcarpetas). «desconocido» cuenta como error.",
    })
    metrics["confusion_matrix_png"] = plot_confusion(metrics, out / "confusion_matrix.png", f"Semáforos — {folder.name} (n={len(rows)})")
    (out / "metrics.json").write_text(json.dumps(metrics, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return metrics


def main(argv=None) -> int:
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8")
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    parser.add_argument("folder", type=Path, help="carpeta con subcarpetas por clase")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--model", type=Path, default=APP_MODEL)
    parser.add_argument("--app-log", type=Path, help="recortes.csv de la prueba de campo (paridad con el teléfono)")
    args = parser.parse_args(argv)
    m = evaluate(args.folder, args.out, args.model, args.app_log,
                 command=" ".join([Path(sys.executable).name, *sys.argv]))
    print(f"n={m['n']}  accuracy={m['accuracy']:.4f}  macro-F1={m['macro_f1']:.4f}  "
          f"desconocido={m['unknown_rate']:.4f}  rojo↔verde={m['critical_confusions']['red_green']['count']}  "
          f"peatonal↔vehicular={m['critical_confusions']['pedestrian_vehicular']['count']}")
    print(f"Resultados en {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
