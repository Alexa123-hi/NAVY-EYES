"""CLI: python -m navi_dataset <comando> (desde navi_eyes/tool).

  verify-export  EXPORT...                         verifica exportaciones
  init-groups    --out groups.json EXPORT...       plantilla privada de grupos
  report         [--out report.json] EXPORT...     reporte descriptivo (0 real samples si no hay)
  build          --groups G --out DIR EXPORT...    dataset + split + reporte + manifest
  verify-dataset DIR                               verifica un dataset construido
  seal-test      --dataset DIR --name N --out F    congela los grupos de TEST
  train-pilot    DATASET --out DIR [--labels human|weak]   PILOTO: baselines y Ridge
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from .builder import build_dataset, load_exports, verify_dataset
from .common import DatasetError, canonical_json
from .groups import write_template
from .report import quality_report
from .split import seal_test


def main(argv=None) -> int:
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8")
    parser = argparse.ArgumentParser(prog="navi_dataset", description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("verify-export", "init-groups", "report", "build"):
        p = sub.add_parser(name)
        p.add_argument("exports", nargs="*", type=Path)
        p.add_argument("--allow-mixed-model-versions", action="store_true")
        p.add_argument("--require-extractor-sha256")
        if name in ("init-groups", "report", "build"):
            p.add_argument("--out", type=Path, required=name != "report")
        if name == "build":
            p.add_argument("--groups", type=Path, required=True)
            p.add_argument("--seed", type=int, default=20261029)
            p.add_argument("--test-fraction", type=float, default=0.2)
            p.add_argument("--validation-fraction", type=float, default=0.2)
            p.add_argument("--folds", type=int, default=5)
            p.add_argument("--sealed-test", type=Path)
            p.add_argument("--no-split", action="store_true", help="solo inspección: sin train/validation/test")
    p = sub.add_parser("train-pilot", help="PILOTO: baselines y Ridge con validación por grupos")
    p.add_argument("dataset", type=Path)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--labels", choices=["human", "weak"], default="human")
    p.add_argument("--seed", type=int, default=20261030)
    p.add_argument("--bootstrap", type=int, default=2000)
    p.add_argument("--weak-exports", nargs="*", type=Path, default=[], help="plan B: filas sin anotar para entrenar")
    p.add_argument("--groups", type=Path)
    p = sub.add_parser("verify-dataset")
    p.add_argument("dataset", type=Path)
    p = sub.add_parser("seal-test")
    p.add_argument("--dataset", type=Path, required=True)
    p.add_argument("--name", required=True)
    p.add_argument("--out", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        if args.command == "verify-dataset":
            m = verify_dataset(args.dataset)
            print(f"OK: {m['counts']['rows']} filas, content_sha256={m['content_sha256']}")
            return 0
        if args.command == "seal-test":
            m = verify_dataset(args.dataset)
            if not m["split"]:
                raise DatasetError("el dataset no tiene split: no hay test que sellar.")
            sealed = seal_test(m["split"], m["content_sha256"], args.name, args.out)
            print(f"Test sellado: {len(sealed['test_groups'])} grupos, seal_sha256={sealed['seal_sha256']}")
            return 0
        if args.command == "train-pilot":
            from .train_pilot import train_pilot

            m = train_pilot(args.dataset, args.out, labels=args.labels, seed=args.seed, reps=args.bootstrap,
                            weak_exports=args.weak_exports, groups_path=args.groups)
            print(f"{m['stage']}: {m['n_segments_human']} segmentos humanos, {m['n_groups']} grupos, "
                  f"label_source={m['label_source']}. Resultados en {args.out}")
            return 0
        exports = load_exports(args.exports, args.allow_mixed_model_versions, args.require_extractor_sha256)
        if args.command == "verify-export":
            for e in exports:
                print(f"OK {e.pseudonym}: {len(e.records)} registros, export_manifest_sha256={e.manifest_sha256}")
            if not exports:
                print("0 real samples: no se indicó ninguna exportación.")
        elif args.command == "init-groups":
            write_template(exports, args.out)
            print(f"Plantilla de grupos (privada) escrita en {args.out}: revísala antes de construir.")
        elif args.command == "report":
            report = quality_report(exports)
            text = json.dumps(report, indent=2, ensure_ascii=False)
            if args.out:
                args.out.write_text(text + "\n", encoding="utf-8")
            print(text)
        else:
            m = build_dataset(
                args.exports,
                args.groups,
                args.out,
                seed=args.seed,
                test_fraction=args.test_fraction,
                validation_fraction=args.validation_fraction,
                folds=args.folds,
                sealed_test_path=args.sealed_test,
                no_split=args.no_split,
                allow_mixed_model_versions=args.allow_mixed_model_versions,
                require_extractor_sha256=args.require_extractor_sha256,
            )
            print(canonical_json(m["counts"]))
            print(f"content_sha256={m['content_sha256']}")
        return 0
    except DatasetError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
