"""Reproduce el entrenamiento del clasificador de semáforos y compara sus pesos
con el modelo de la app (`assets/models/semaforo_colombia.json`).

Ejecuta las celdas de código de `RedNeuronal_Semaforos_colombia.ipynb` en
orden y SIN cambiar su lógica: solo se usa el backend «Agg» de matplotlib (cada
`plt.show()` se guarda como PNG en vez de abrir una ventana) y se omite la
celda de la prueba externa si falta la carpeta `prueba_colombia/`. Después
exporta los pesos en el formato JSON de la app y los compara con el asset.
Nunca reemplaza el asset.

Uso (desde cualquier carpeta):
    python training/traffic_light/reproduce.py --out SALIDA
    python training/traffic_light/reproduce.py --out SALIDA --compare-only SALIDA/modelo_semaforos_colombia.npz
"""
from __future__ import annotations

import argparse
import contextlib
import hashlib
import io
import json
import os
import platform
import shutil
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
NOTEBOOK = HERE / "RedNeuronal_Semaforos_colombia.ipynb"
APP_MODEL = HERE.parents[1] / "assets" / "models" / "semaforo_colombia.json"
NPZ_NAME = "modelo_semaforos_colombia.npz"
# Constante fija del cuaderno (`puntaje[(tono > 0.52) & (tono < 0.85)] = 0`),
# que la app guarda en el JSON como `azul_ignorado`.
BLUE_IGNORED = [0.52, 0.85]
ARRAY_KEYS = ["W1", "W2", "Wb1", "Wb2", "media", "desviacion"]


def sha256(path: Path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


class _Tee(io.TextIOBase):
    def __init__(self, *streams):
        self.streams = streams

    def write(self, text):
        for s in self.streams:
            s.write(text)
            s.flush()
        return len(text)


def run_notebook(out: Path) -> dict:
    """Ejecuta las celdas de código en un único espacio de nombres."""
    import matplotlib

    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    figures = out / "figures"
    figures.mkdir(parents=True, exist_ok=True)
    state = {"cell": None, "count": 0}

    def show(*_args, **_kwargs):
        state["count"] += 1
        plt.savefig(figures / f"celda{state['cell']:02d}_{state['count']}.png", dpi=110, bbox_inches="tight")
        plt.close("all")

    plt.show = show
    cells = json.loads(NOTEBOOK.read_text(encoding="utf-8"))["cells"]
    namespace = {"__name__": "__main__"}
    executed, skipped = [], []
    log_path = out / "ejecucion.log"
    previous_cwd = os.getcwd()
    os.chdir(HERE)  # el cuaderno usa la ruta relativa 'dataset_semaforos_colombia'
    started = time.time()
    try:
        with open(log_path, "w", encoding="utf-8") as log, contextlib.redirect_stdout(_Tee(sys.stdout, log)):
            for index, cell in enumerate(cells):
                if cell["cell_type"] != "code":
                    continue
                source = "".join(cell["source"])
                if "prueba_colombia" in source and not (HERE / "prueba_colombia").exists():
                    skipped.append({"cell": index, "reason": "falta prueba_colombia/ (prueba externa de Wikimedia Commons)"})
                    print(f"[celda {index}] OMITIDA: falta la carpeta prueba_colombia/")
                    continue
                state["cell"], state["count"] = index, 0
                print(f"[celda {index}] ejecutando…")
                exec(compile(source, f"<celda {index}>", "exec"), namespace)
                executed.append(index)
    finally:
        os.chdir(previous_cwd)
    produced = HERE / NPZ_NAME
    shutil.move(str(produced), out / NPZ_NAME)
    return {"executed_cells": executed, "skipped_cells": skipped, "seconds": round(time.time() - started, 1)}


def npz_to_app_json(npz_path: Path) -> dict:
    """Mismo formato que `assets/models/semaforo_colombia.json`."""
    import numpy as np

    z = np.load(npz_path)
    return {
        "W1": z["W1"].tolist(),
        "W2": z["W2"].tolist(),
        "Wb1": z["Wb1"].tolist(),
        "Wb2": z["Wb2"].tolist(),
        "sesgo": float(z["sesgo"]),
        "media": z["media"].tolist(),
        "desviacion": z["desviacion"].tolist(),
        "clases": [str(c) for c in z["clases"]],
        "porcentaje_pixeles": float(z["porcentaje_pixeles"]),
        "azul_ignorado": BLUE_IGNORED,
    }


def compare(reproduced: dict, app: dict, atol: float, rtol: float) -> dict:
    import numpy as np

    arrays = {}
    for key in ARRAY_KEYS:
        a, b = np.asarray(reproduced[key], float), np.asarray(app[key], float)
        if a.shape != b.shape:
            arrays[key] = {"shape_reproduced": list(a.shape), "shape_app": list(b.shape), "match": False}
            continue
        diff = np.abs(a - b)
        arrays[key] = {
            "shape": list(a.shape),
            "max_abs_diff": float(diff.max()),
            "mean_abs_diff": float(diff.mean()),
            "match": bool(np.allclose(a, b, atol=atol, rtol=rtol)),
        }
    scalars = {
        key: {"reproduced": reproduced[key], "app": app[key], "match": reproduced[key] == app[key]}
        for key in ("sesgo", "clases", "porcentaje_pixeles", "azul_ignorado")
    }
    return {
        "tolerance": {"atol": atol, "rtol": rtol},
        "arrays": arrays,
        "scalars": scalars,
        "all_match": all(v["match"] for v in arrays.values()) and all(v["match"] for v in scalars.values()),
    }


def main(argv=None) -> int:
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8")
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    parser.add_argument("--out", type=Path, required=True, help="carpeta de salida (fuera del asset)")
    parser.add_argument("--compare-only", type=Path, help="solo compara un .npz ya entrenado")
    parser.add_argument("--atol", type=float, default=1e-9)
    parser.add_argument("--rtol", type=float, default=1e-7)
    args = parser.parse_args(argv)
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)

    import numpy
    import PIL

    try:
        import matplotlib

        matplotlib_version = matplotlib.__version__
    except ImportError:
        matplotlib_version = None
    run = None
    npz = args.compare_only
    if npz is None:
        run = run_notebook(out)
        npz = out / NPZ_NAME
    reproduced = npz_to_app_json(npz)
    (out / "semaforo_colombia_reproducido.json").write_text(json.dumps(reproduced), encoding="utf-8")
    app = json.loads(APP_MODEL.read_text(encoding="utf-8"))
    report = {
        "date_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "command": " ".join([Path(sys.executable).name, *sys.argv]),
        "environment": {
            "python": platform.python_version(),
            "numpy": numpy.__version__,
            "pillow": PIL.__version__,
            "matplotlib": matplotlib_version,
            "platform": platform.platform(),
        },
        "notebook_sha256": sha256(NOTEBOOK),
        "app_model_sha256": sha256(APP_MODEL),
        "reproduced_npz_sha256": sha256(npz),
        "run": run,
        "comparison": compare(reproduced, app, args.atol, args.rtol),
    }
    (out / "weight_comparison.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    verdict = "COINCIDEN" if report["comparison"]["all_match"] else "NO COINCIDEN"
    print(f"Pesos reproducidos vs. asset de la app: {verdict}")
    for key, value in report["comparison"]["arrays"].items():
        print(f"  {key}: max |Δ| = {value.get('max_abs_diff')}  ({'ok' if value['match'] else 'distinto'})")
    print(f"Reporte: {out / 'weight_comparison.json'}")
    return 0 if report["comparison"]["all_match"] else 1


if __name__ == "__main__":
    sys.exit(main())
