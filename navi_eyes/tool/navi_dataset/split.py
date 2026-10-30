"""Split reproducible por leakage_group_id y test sellado.

`navi_group_hash_split_v1`: cada grupo se ordena por
SHA-256("navi_split_v1:<seed>:<grupo>"); los primeros ~20 % son TEST, de los
restantes los primeros ~validation_fraction son VALIDATION y el resto TRAIN.
Sobre TRAIN+VALIDATION se asignan pliegues (GroupKFold) por el mismo orden.
Nunca se usan filas ni etiquetas: solo los ids de grupo y la semilla.

Test sellado (`navi_sealed_test_v1`): congela los grupos de TEST de un dataset
oficial. Con él, los grupos sellados siempre son TEST, los nuevos nunca lo
son, y si falta un grupo sellado la regeneración se rechaza.
"""
from __future__ import annotations

import hashlib
import json
from pathlib import Path

from .common import DatasetError, canonical_json, sha256_bytes

SPLIT_ALGORITHM = "navi_group_hash_split_v1"
SEALED_FORMAT = "navi_sealed_test_v1"
SPLITS = ("train", "validation", "test")


def _order(groups, seed):
    return sorted(groups, key=lambda g: hashlib.sha256(f"navi_split_v1:{seed}:{g}".encode()).hexdigest())


def make_split(groups, seed=20261029, test_fraction=0.2, validation_fraction=0.2, folds=5, sealed=None) -> dict:
    groups = sorted(set(groups))
    if not 0 < test_fraction < 1 or not 0 < validation_fraction < 1 or folds < 2:
        raise DatasetError("Configuración de split inválida.")
    ordered = _order(groups, seed)
    if sealed is not None:
        test = sorted(sealed["test_groups"])
        missing = sorted(set(test) - set(groups))
        if missing:
            raise DatasetError(
                f"Regeneración incompatible con el test sellado: faltan sus grupos {missing}."
            )
        remaining = [g for g in ordered if g not in set(test)]
    else:
        if len(groups) < 3:
            raise DatasetError(
                f"Se necesitan al menos 3 leakage groups para train/validation/test; hay {len(groups)}."
            )
        n_test = max(1, round(test_fraction * len(groups)))
        test = sorted(ordered[:n_test])
        remaining = ordered[n_test:]
    if len(remaining) < 2:
        raise DatasetError("No quedan grupos suficientes para train y validation.")
    n_validation = min(len(remaining) - 1, max(1, round(validation_fraction * len(remaining))))
    validation = sorted(remaining[:n_validation])
    train = sorted(remaining[n_validation:])
    k = min(folds, len(remaining))
    cv_folds = {g: i % k for i, g in enumerate(remaining)}
    split = {
        "split_algorithm": SPLIT_ALGORITHM,
        "seed": seed,
        "test_fraction": test_fraction,
        "validation_fraction": validation_fraction,
        "folds": k,
        "groups": {"train": train, "validation": validation, "test": test},
        "cv_folds": dict(sorted(cv_folds.items())),
        "sealed_test": None if sealed is None else {"seal_sha256": sealed["seal_sha256"]},
    }
    check_disjoint(split)
    return split


def check_disjoint(split):
    sets = {name: set(split["groups"][name]) for name in SPLITS}
    for i, a in enumerate(SPLITS):
        for b in SPLITS[i + 1 :]:
            common = sets[a] & sets[b]
            if common:
                raise DatasetError(f"Leakage: grupos {sorted(common)} en {a} y {b}.")
    if set(split["cv_folds"]) != sets["train"] | sets["validation"]:
        raise DatasetError("Los pliegues no cubren exactamente train+validation.")


def split_sha256(split) -> str:
    return sha256_bytes(canonical_json(split).encode("utf-8"))


def _seal_content(data):
    return {k: v for k, v in data.items() if k != "seal_sha256"}


def seal_test(split, dataset_content_sha256, name, path) -> dict:
    """Escribe el test sellado de un dataset oficial. No sobrescribe."""
    path = Path(path)
    if path.exists():
        raise DatasetError(f"{path} ya existe: un test sellado no se reemplaza.")
    data = {
        "format": SEALED_FORMAT,
        "name": name,
        "split_algorithm": split["split_algorithm"],
        "seed": split["seed"],
        "test_groups": sorted(split["groups"]["test"]),
        "sealed_from_dataset_content_sha256": dataset_content_sha256,
        "sealed_from_split_sha256": split_sha256(split),
    }
    data["seal_sha256"] = sha256_bytes(canonical_json(_seal_content(data)).encode("utf-8"))
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return data


def load_sealed(path) -> dict:
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    if data.get("format") != SEALED_FORMAT or data.get("split_algorithm") != SPLIT_ALGORITHM:
        raise DatasetError(f"{path}: test sellado de otro formato o algoritmo.")
    expected = sha256_bytes(canonical_json(_seal_content(data)).encode("utf-8"))
    if data.get("seal_sha256") != expected:
        raise DatasetError(f"{path}: el test sellado fue modificado (seal_sha256 discordante).")
    return data
