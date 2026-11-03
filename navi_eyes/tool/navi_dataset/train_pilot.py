"""Entrenamiento PILOTO del modelo de pesos: compara baselines, no despliega nada.

Validación por grupos: leave-one-group-out (GroupKFold de 10 pliegues con más de
10 grupos). En cada pliegue el escalado, las medias y la selección de alpha
(validación interna anidada) usan SOLO los grupos de entrenamiento.

Modelos (sin MLP):
  B0  media de cada target
  B1  mediana de cada target
  B2  Ridge con las 175 entradas de máscaras y estados
  BH  heurística de la política (no se entrena)
  B3  Ridge con las 308 entradas

Con --labels weak (plan B) se entrena con reglas débiles en los grupos de
entrenamiento y se evalúa SIEMPRE contra etiquetas humanas de grupos excluidos.
Protocolo e interpretación en `docs/FUSION_PILOT_TRAINING.md`.
"""
from __future__ import annotations

import csv
import itertools
import json
import platform
import sys
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path

import numpy as np

from . import heuristic_baseline, weak_labels
from .builder import verify_dataset
from .common import (
    DISCREPANCY_THRESHOLD,
    EPSILON,
    FEATURE_COUNT,
    INPUT_COUNT,
    SOURCES,
    STATUS_COUNT,
    TARGETS,
    USABLE_STATUSES,
    STATUSES,
    DatasetError,
    read_jsonl,
)

ALGORITHM = "navi_pilot_training_v1"
HUMAN = "human"
ALPHAS = (0.01, 0.1, 1.0, 10.0, 100.0, 1000.0, 10000.0)
MODELS = ("B0", "B1", "B2", "BH", "B3")
MODEL_NAMES = {
    "B0": "media",
    "B1": "mediana",
    "B2": "Ridge (175 máscaras y estados)",
    "BH": "heurística",
    "B3": "Ridge (308 entradas)",
}
MASKS_AND_STATES = slice(FEATURE_COUNT, INPUT_COUNT)
MAX_LOGO_GROUPS = 10
SOURCE_ORDER = ["YOLO", "objeto de referencia", "color", "depth", "SegFormer", "GPS", "navegación", "edades",
                "máscaras", "estados"]


@dataclass
class Data:
    x: np.ndarray
    y: np.ndarray
    w: np.ndarray
    groups: np.ndarray
    scenarios: np.ndarray
    segments: np.ndarray
    row_ids: list
    rows: list
    manifest: dict = field(default_factory=dict)


def load_dataset(path) -> Data:
    """Filas verificadas del dataset. Los targets son los del consenso humano."""
    manifest = verify_dataset(path)
    rows = [r for name in sorted(manifest["files"]) if name.startswith("rows/") for r in read_jsonl(Path(path) / name)]
    if not rows:
        raise DatasetError("0 filas: no hay nada que entrenar.")
    return Data(
        x=np.array([r["input"] for r in rows], float),
        y=np.array([r["target"] for r in rows], float),
        w=np.array([r["sample_weight"] for r in rows], float),
        groups=np.array([r["meta"]["leakage_group_id"] for r in rows]),
        scenarios=np.array([r["meta"]["scenario_id"] for r in rows]),
        segments=np.array([f"{r['meta']['session_pseudonym']}:{r['meta']['segment_id']}" for r in rows]),
        row_ids=[r["row_id"] for r in rows],
        rows=rows,
        manifest=manifest,
    )


def make_folds(groups) -> list:
    """Lista de conjuntos de grupos de prueba, cada grupo en exactamente uno."""
    names, counts = np.unique(groups, return_counts=True)
    if len(names) < 3:
        raise DatasetError(f"Se necesitan al menos 3 leakage groups; hay {len(names)}.")
    if len(names) <= MAX_LOGO_GROUPS:
        return [{str(n)} for n in names]
    # GroupKFold determinista: el grupo mayor va al pliegue con menos filas.
    folds = [set() for _ in range(MAX_LOGO_GROUPS)]
    loads = [0] * MAX_LOGO_GROUPS
    for count, name in sorted(zip(counts.tolist(), names.tolist()), key=lambda c: (-c[0], c[1])):
        i = loads.index(min(loads))
        folds[i].add(name)
        loads[i] += count
    return folds


def weighted_median(values, weights) -> float:
    order = np.argsort(values, kind="stable")
    v, w = np.asarray(values)[order], np.asarray(weights)[order]
    return float(v[np.searchsorted(np.cumsum(w), w.sum() / 2)])


class Scaler:
    """Media y desviación ponderadas, ajustadas solo con los datos que recibe."""

    def __init__(self, x, w):
        total = w.sum()
        self.mean = (x * w[:, None]).sum(axis=0) / total
        variance = (((x - self.mean) ** 2) * w[:, None]).sum(axis=0) / total
        self.std = np.sqrt(variance)
        self.std[self.std < 1e-12] = 1.0

    def __call__(self, x):
        return (x - self.mean) / self.std


class Ridge:
    """Ridge multi-salida ponderado (forma cerrada) sobre entradas estandarizadas."""

    def __init__(self, x, y, w, alpha):
        self.scaler = Scaler(x, w)
        z = self.scaler(x)
        weights = w / w.mean()
        self.intercept = (y * weights[:, None]).sum(axis=0) / weights.sum()
        a = (z * weights[:, None]).T @ z + alpha * np.eye(z.shape[1])
        self.coef = np.linalg.solve(a, (z * weights[:, None]).T @ (y - self.intercept))
        self.alpha = alpha

    def predict(self, x):
        return np.clip(self.scaler(x) @ self.coef + self.intercept, 0, 1)


def select_alpha(x, y, w, groups) -> float:
    """Validación interna: solo recibe datos de los grupos de entrenamiento."""
    names = np.unique(groups)
    if len(names) < 2:
        return 1.0
    best, best_score = ALPHAS[0], np.inf
    for alpha in ALPHAS:
        errors, weights = [], []
        for name in names:
            test = groups == name
            prediction = Ridge(x[~test], y[~test], w[~test], alpha).predict(x[test])
            errors.append((np.abs(prediction - y[test]).mean(axis=1) * w[test]).sum())
            weights.append(w[test].sum())
        score = sum(errors) / sum(weights)
        if score < best_score - 1e-12:
            best, best_score = alpha, score
    return best


def train_fold(x, y, w, groups) -> dict:
    """Ajusta todos los modelos con los datos de entrenamiento de un pliegue."""
    alpha_b2 = select_alpha(x[:, MASKS_AND_STATES], y, w, groups)
    alpha_b3 = select_alpha(x, y, w, groups)
    return {
        "B0": (y * w[:, None]).sum(axis=0) / w.sum(),
        "B1": np.array([weighted_median(y[:, t], w) for t in range(y.shape[1])]),
        "B2": Ridge(x[:, MASKS_AND_STATES], y, w, alpha_b2),
        "B3": Ridge(x, y, w, alpha_b3),
    }


def predict_fold(models: dict, x) -> dict:
    n = len(x)
    return {
        "B0": np.tile(models["B0"], (n, 1)),
        "B1": np.tile(models["B1"], (n, 1)),
        "B2": models["B2"].predict(x[:, MASKS_AND_STATES]),
        "BH": heuristic_baseline.predict(x),
        "B3": models["B3"].predict(x),
    }


def run_cv(data: Data, labels=HUMAN, extra_x=None, extra_groups=None) -> dict:
    """Devuelve predicciones por modelo (cada fila una vez) y detalle por pliegue."""
    folds = make_folds(data.groups)
    predictions = {m: np.zeros_like(data.y) for m in MODELS}
    fold_of = np.full(len(data.y), -1)
    details = []
    weak_all = weak_labels.weak_targets(data.x) if labels == "weak" else None
    for i, test_groups in enumerate(folds):
        test = np.isin(data.groups, list(test_groups))
        train = ~test
        if set(data.groups[train].tolist()) & test_groups:
            raise DatasetError("Un grupo quedó en entrenamiento y prueba.")
        x, w, groups = data.x[train], data.w[train], data.groups[train]
        if labels == "weak":
            y = weak_all[train]
            if extra_x is not None and len(extra_x):
                keep = ~np.isin(extra_groups, list(test_groups))
                x = np.vstack([x, extra_x[keep]])
                y = np.vstack([y, weak_labels.weak_targets(extra_x[keep])])
                w = np.concatenate([w, np.full(keep.sum(), np.median(data.w))])
                groups = np.concatenate([groups, extra_groups[keep]])
        else:
            y = data.y[train]
        models = train_fold(x, y, w, groups)
        predicted = predict_fold(models, data.x[test])
        for m in MODELS:
            predictions[m][test] = predicted[m]
        fold_of[test] = i
        details.append({
            "fold": i,
            "test_groups": sorted(test_groups),
            "train_groups": sorted(set(groups.tolist())),
            "n_train_rows": int(len(x)),
            "n_test_rows": int(test.sum()),
            "alpha_B2": models["B2"].alpha,
            "alpha_B3": models["B3"].alpha,
            "metrics": {m: errors(data.y[test], predictions[m][test], data.w[test]) for m in MODELS},
            "_models": models,
        })
    return {"predictions": predictions, "fold_of": fold_of, "folds": details, "weak": weak_all}


def errors(y, prediction, w) -> dict:
    """MAE y RMSE ponderados por target y su promedio."""
    e = prediction - y
    total = w.sum()
    mae = (np.abs(e) * w[:, None]).sum(axis=0) / total
    rmse = np.sqrt(((e**2) * w[:, None]).sum(axis=0) / total)
    return {
        "mae": dict(zip(TARGETS, mae.tolist())),
        "rmse": dict(zip(TARGETS, rmse.tolist())),
        "mae_mean": float(mae.mean()),
        "rmse_mean": float(rmse.mean()),
    }


def bootstrap_ci(y, prediction, w, groups, seed, reps) -> dict:
    """IC 95 % remuestreando grupos completos (no filas)."""
    names = np.unique(groups)
    e = prediction - y
    abs_sum = np.array([(np.abs(e[groups == g]) * w[groups == g, None]).sum(axis=0) for g in names])
    sq_sum = np.array([((e[groups == g] ** 2) * w[groups == g, None]).sum(axis=0) for g in names])
    weight = np.array([w[groups == g].sum() for g in names])
    rng = np.random.default_rng(seed)
    picks = rng.integers(0, len(names), size=(reps, len(names)))
    totals = weight[picks].sum(axis=1)[:, None]
    mae = abs_sum[picks].sum(axis=1) / totals
    rmse = np.sqrt(sq_sum[picks].sum(axis=1) / totals)

    def interval(v):
        return [float(np.percentile(v, 2.5)), float(np.percentile(v, 97.5))]

    return {
        "mae": {t: interval(mae[:, i]) for i, t in enumerate(TARGETS)},
        "rmse": {t: interval(rmse[:, i]) for i, t in enumerate(TARGETS)},
        "mae_mean": interval(mae.mean(axis=1)),
        "rmse_mean": interval(rmse.mean(axis=1)),
    }


def agreement(data: Data) -> dict:
    """Acuerdo entre anotadores por target, una vez por segmento."""
    seen = {}
    for r in data.rows:
        key = (r["meta"]["session_pseudonym"], r["meta"]["segment_id"])
        seen.setdefault(key, r["meta"])
    diffs = {t: [] for t in TARGETS}
    methods = {}
    for meta in seen.values():
        methods[meta["target_method"]] = methods.get(meta["target_method"], 0) + 1
        for a, b in itertools.combinations(meta["annotations"], 2):
            for t, va, vb in zip(TARGETS, a["values"], b["values"]):
                diffs[t].append(abs(va - vb))
    per_target = {
        t: {
            "pairs": len(d),
            "mae": float(np.mean(d)) if d else None,
            "within_025": float(np.mean(np.array(d) <= DISCREPANCY_THRESHOLD + EPSILON)) if d else None,
        }
        for t, d in diffs.items()
    }
    return {"per_target": per_target, "segments_by_method": methods, "adjudications": methods.get("adjudicated", 0)}


def input_sources() -> list:
    """Fuente de cada una de las 308 entradas, según el manifest."""
    def source(name):
        if name.endswith("_age_norm"):
            return "edades"
        if name.startswith("yolo_"):
            return "YOLO"
        if name.startswith("ref_color_"):
            return "color"
        if name.startswith("ref_"):
            return "objeto de referencia"
        if name.startswith("depth_"):
            return "depth"
        if name.startswith("seg_"):
            return "SegFormer"
        if name.startswith("gps_"):
            return "GPS"
        return "navegación"

    return [source(n) for n in heuristic_baseline.feature_names()] + ["máscaras"] * FEATURE_COUNT + [
        "estados"
    ] * STATUS_COUNT


def source_importance(folds) -> dict:
    """% de la suma de |coef| de B3 sobre entradas estandarizadas, por fuente."""
    sources = np.array(input_sources())
    shares = []
    for fold in folds:
        weight = np.abs(fold["_models"]["B3"].coef).sum(axis=1)
        # Un pliegue con target constante no aprende nada: no reparte importancia.
        if weight.sum() > 0:
            shares.append([100 * weight[sources == s].sum() / weight.sum() for s in SOURCE_ORDER])
    shares = np.array(shares).reshape(-1, len(SOURCE_ORDER))
    if not len(shares):
        shares = np.zeros((1, len(SOURCE_ORDER)))
    return {
        s: {"mean_pct": float(shares[:, i].mean()), "std_pct": float(shares[:, i].std())}
        for i, s in enumerate(SOURCE_ORDER)
    }


def by_scenario(data: Data, predictions: dict) -> dict:
    """MAE de cada grupo cuando es el de prueba."""
    out = {}
    for group in np.unique(data.groups):
        mask = data.groups == group
        out[str(group)] = {
            "scenarios": sorted(set(data.scenarios[mask].tolist())),
            "segments": int(len(set(data.segments[mask].tolist()))),
            "rows": int(mask.sum()),
            "mae_mean": {m: errors(data.y[mask], predictions[m][mask], data.w[mask])["mae_mean"] for m in MODELS},
        }
    return out


def availability(data: Data) -> dict:
    block = data.x[:, 2 * FEATURE_COUNT :]
    usable = [STATUSES.index(s) for s in USABLE_STATUSES]
    return {
        s: float(block[:, [c * 7 + u for u in usable]].sum(axis=1).mean())
        for c, s in enumerate(SOURCES)
    }


def load_unlabeled(export_paths, groups_path, data: Data):
    """Filas sin segmento humano, para el plan B (solo entrenamiento débil)."""
    from .export_reader import load_export
    from .groups import load_groups

    exports = [load_export(p) for p in export_paths]
    mapping = load_groups(groups_path, exports)
    used = set(data.row_ids)
    x, groups = [], []
    for e in exports:
        for r in e.records:
            if f"{e.pseudonym}:{r['record_id']}" not in used:
                x.append([*r["features"], *r["availability_masks"], *r["component_status_masks"]])
                groups.append(mapping[e.pseudonym])
    return np.array(x, float).reshape(-1, INPUT_COUNT), np.array(groups)


def write_predictions(path: Path, data: Data, cv: dict, label_source: str) -> None:
    with open(path, "w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f, lineterminator="\n")
        writer.writerow(["row_id", "leakage_group_id", "scenario_id", "fold", "label_source", "model", "target",
                         "real", "predicted", "sample_weight"])
        for i, row_id in enumerate(data.row_ids):
            for m in MODELS:
                for t, target in enumerate(TARGETS):
                    writer.writerow([row_id, data.groups[i], data.scenarios[i], int(cv["fold_of"][i]), label_source, m,
                                     target, data.y[i, t], round(float(cv["predictions"][m][i, t]), 6),
                                     round(float(data.w[i]), 6)])


def train_pilot(dataset, out, labels=HUMAN, seed=20261030, reps=2000, weak_exports=(), groups_path=None,
                command=None, now=None) -> dict:
    if labels not in (HUMAN, "weak"):
        raise DatasetError(f"--labels {labels!r} desconocido.")
    data = load_dataset(dataset)
    label_source = HUMAN if labels == HUMAN else weak_labels.LABEL_SOURCE
    extra_x, extra_groups = None, None
    if labels == "weak" and weak_exports:
        if groups_path is None:
            raise DatasetError("--weak-exports necesita --groups.")
        extra_x, extra_groups = load_unlabeled(weak_exports, groups_path, data)
    cv = run_cv(data, labels, extra_x, extra_groups)
    n_segments = len(set(data.segments.tolist()))
    single_annotator = bool(data.manifest["consensus"].get("single_annotator"))
    overall = {m: errors(data.y, cv["predictions"][m], data.w) for m in MODELS}
    for offset, m in enumerate(MODELS):
        overall[m]["ci95_group_bootstrap"] = bootstrap_ci(
            data.y, cv["predictions"][m], data.w, data.groups, seed + offset, reps
        )
        overall[m]["name"] = MODEL_NAMES[m]
    metrics = {
        "algorithm": ALGORITHM,
        "stage": "PILOTO",
        "notice": (
            f"PILOTO con {n_segments} segmentos humanos: resultados exploratorios, no una estimación "
            "del rendimiento del modelo ni evidencia para desplegarlo."
            + (
                " Modo de un solo anotador: el acuerdo entre anotadores NO se midió."
                if single_annotator
                else ""
            )
        ),
        "single_annotator": single_annotator,
        "label_source": label_source,
        "evaluated_against": HUMAN,
        "dataset_content_sha256": data.manifest["content_sha256"],
        "feature_manifest_hash": data.manifest["feature_manifest_hash"],
        "seed": seed,
        "bootstrap_reps": reps,
        "environment": {"python": platform.python_version(), "numpy": np.__version__},
        "command": command or " ".join(sys.argv),
        "date_utc": (now or datetime.now(timezone.utc)).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "n_groups": int(len(np.unique(data.groups))),
        "n_segments_human": n_segments,
        "n_rows": int(len(data.y)),
        "validation": "leave-one-group-out" if len(np.unique(data.groups)) <= MAX_LOGO_GROUPS else "group-k-fold-10",
        "alphas": list(ALPHAS),
        "targets": TARGETS,
        "models": MODEL_NAMES,
        "overall": overall,
        "folds": [{k: v for k, v in f.items() if not k.startswith("_")} for f in cv["folds"]],
        "agreement": agreement(data),
        "source_importance_B3": source_importance(cv["folds"]),
        "by_scenario": by_scenario(data, cv["predictions"]),
        "source_availability": availability(data),
    }
    if labels == "weak":
        metrics["rule_fit"] = {
            "warning": "ajuste a la regla, no rendimiento",
            "mae_mean": {m: errors(cv["weak"], cv["predictions"][m], data.w)["mae_mean"] for m in MODELS},
        }
        metrics["n_unlabeled_rows"] = 0 if extra_x is None else int(len(extra_x))
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    write_predictions(out / "predictions.csv", data, cv, label_source)
    metrics["figures"] = write_figures(out, metrics, data)
    (out / "metrics.json").write_text(json.dumps(metrics, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return metrics


def write_figures(out: Path, metrics: dict, data: Data) -> list:
    try:
        import matplotlib

        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
    except ImportError:
        print("AVISO: falta matplotlib; no se generaron figuras (usa py -3.10).", file=sys.stderr)
        return []
    stamp = f"PILOTO · {metrics['n_segments_human']} segmentos humanos · etiquetas: {metrics['label_source']}"
    if metrics["single_annotator"]:
        stamp += " · 1 anotador"
    short = [t.replace("_relevance", " rel.").replace("_urgency", " urg.") for t in TARGETS]

    def save(fig, name, title):
        fig.suptitle(f"{title}\n{stamp}", fontsize=11)
        fig.tight_layout()
        fig.savefig(out / name, dpi=130)
        plt.close(fig)
        return name

    written = []
    fig, ax = plt.subplots(figsize=(10, 5))
    width = 0.16
    for k, m in enumerate(MODELS):
        values = [metrics["overall"][m]["mae"][t] for t in TARGETS]
        ax.bar(np.arange(6) + k * width, values, width, label=f"{m} {MODEL_NAMES[m]}")
    ax.set_xticks(np.arange(6) + 2 * width, short, rotation=20)
    ax.set_ylabel("MAE ponderado (menor es mejor)")
    ax.legend(fontsize=8)
    written.append(save(fig, "mae_por_target_baselines.png", "MAE por target y baseline"))

    # Con un solo anotador no hay acuerdo que dibujar: la figura se omite.
    if not metrics["single_annotator"]:
        fig, ax = plt.subplots(figsize=(9, 4.5))
        per = metrics["agreement"]["per_target"]
        ax.bar(short, [per[t]["within_025"] or 0 for t in TARGETS], label="dentro de ±0,25")
        ax.plot(short, [per[t]["mae"] or 0 for t in TARGETS], "o-", color="black", label="MAE entre anotadores")
        ax.set_ylim(0, 1)
        ax.tick_params(axis="x", rotation=20)
        ax.legend()
        written.append(save(fig, "acuerdo_anotadores.png",
                            f"Acuerdo entre anotadores ({metrics['agreement']['adjudications']} adjudicaciones)"))

    fig, axes = plt.subplots(2, 3, figsize=(10, 5.5), sharex=True, sharey=True)
    first = {s: i for i, s in reversed(list(enumerate(data.segments.tolist())))}
    per_segment = data.y[sorted(first.values())]
    for t, ax in enumerate(axes.ravel()):
        ax.hist(per_segment[:, t], bins=np.linspace(0, 1, 11))
        ax.set_title(short[t], fontsize=9)
    written.append(save(fig, "distribucion_targets.png", "Distribución de targets (por segmento)"))

    fig, ax = plt.subplots(figsize=(8, 4))
    available = metrics["source_availability"]
    ax.bar(list(available), list(available.values()))
    ax.set_ylim(0, 1)
    ax.set_ylabel("Fracción de filas con la fuente utilizable")
    written.append(save(fig, "disponibilidad_fuentes.png", "Disponibilidad de fuentes"))

    fig, ax = plt.subplots(figsize=(9, 4.5))
    importance = metrics["source_importance_B3"]
    ax.barh(SOURCE_ORDER[::-1], [importance[s]["mean_pct"] for s in SOURCE_ORDER[::-1]],
            xerr=[importance[s]["std_pct"] for s in SOURCE_ORDER[::-1]])
    ax.set_xlabel("% de la suma de |coef| de B3 (media ± desviación entre pliegues)")
    written.append(save(fig, "importancia_por_fuente.png", "Importancia por fuente de B3 (no causal)"))

    fig, ax = plt.subplots(figsize=(9, 4.5))
    scenarios = metrics["by_scenario"]
    names = list(scenarios)
    width = 0.16
    for k, m in enumerate(MODELS):
        ax.bar(np.arange(len(names)) + k * width, [scenarios[g]["mae_mean"][m] for g in names], width, label=m)
    ax.set_xticks(np.arange(len(names)) + 2 * width, names, rotation=20)
    ax.set_ylabel("MAE medio con el grupo como prueba")
    ax.legend(fontsize=8)
    written.append(save(fig, "error_por_escenario.png", "Error por escenario"))
    return written
