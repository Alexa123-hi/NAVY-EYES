"""Pipeline del piloto, de punta a punta, con Python 3.10 (numpy + matplotlib).

adb export → verify-export → grupos → build → verify-dataset → report →
train-pilot → copia a results/pilot_<fecha>/.

Se detiene con un mensaje claro si: no hay teléfono, hay sesiones sin sellar, hay
segmentos sin anotación completa, hay menos de 3 leakage groups o el manifest
cambió respecto al build congelado (docs/PILOT_FROZEN_BUILD.md).

Uso, desde navi_eyes/:
    py -3.10 tool/pilot_pipeline.py
    py -3.10 tool/pilot_pipeline.py --exports CARPETA   (sin teléfono)
"""
from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import subprocess
import sys
import tarfile
from datetime import date
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from navi_dataset.builder import build_dataset, verify_dataset  # noqa: E402
from navi_dataset.common import DatasetError  # noqa: E402
from navi_dataset.export_reader import MANIFEST_FILE, load_export  # noqa: E402
from navi_dataset.pilot import (  # noqa: E402
    FREQUENCY_PREFIX,
    check_manifest_unchanged,
    groups_document,
    incomplete_segments,
    load_frozen,
    scenario_prefix,
    select,
)
from navi_dataset.report import capture_rate, quality_report, write_report_tables  # noqa: E402
from navi_dataset.train_pilot import train_pilot  # noqa: E402

PACKAGE = "com.navieyes.navi_eyes"
ROOT = HERE.parent


class PipelineStop(Exception):
    """El pipeline no debe seguir; el mensaje dice qué hacer."""


def run_adb(*args) -> subprocess.CompletedProcess:
    return subprocess.run(["adb", *args], capture_output=True)


def check_phone(adb=run_adb) -> None:
    try:
        listed = adb("devices").stdout.decode("utf-8", "replace")
    except FileNotFoundError as error:
        raise PipelineStop("No encuentro adb: instala platform-tools o añádelo al PATH.") from error
    devices = [line for line in listed.splitlines()[1:] if line.strip().endswith("device")]
    if not devices:
        raise PipelineStop("No hay teléfono conectado: conecta el S24 FE con depuración USB y autorízalo.")


def session_files(adb=run_adb) -> list:
    out = adb("exec-out", "run-as", PACKAGE, "find", "no_backup/fusion_research", "-maxdepth", "2", "-type", "f")
    return [line.strip() for line in out.stdout.decode("utf-8", "replace").splitlines() if line.strip()]


def unsealed_sessions(files) -> list:
    """Sesiones con captura pero sin closure.json."""
    by_session = {}
    for path in files:
        parts = path.split("/")
        if len(parts) == 4:
            by_session.setdefault(parts[2], set()).add(parts[3])
    return sorted(s for s, names in by_session.items() if "capture.jsonl" in names and "closure.json" not in names)


def sealed_sessions(files) -> list:
    return sorted(p.split("/")[2] for p in files if p.endswith("/closure.json"))


def session_pseudonym(session_id: str) -> str:
    # Igual que sessionPseudonym() en research_export.dart.
    digest = hashlib.sha256(f"navi_session_pseudonym_v1:{session_id}".encode()).hexdigest()
    return f"S{digest[:16]}"


def pull_exports(work: Path, adb=run_adb) -> Path:
    """Copia no_backup/fusion_exports del teléfono a work/exports."""
    result = adb("exec-out", "run-as", PACKAGE, "tar", "-c", "no_backup/fusion_exports")
    tar_path = work / "exports.tar"
    tar_path.write_bytes(result.stdout)
    target = work / "exports"
    if target.exists():
        shutil.rmtree(target)
    target.mkdir(parents=True)
    try:
        with tarfile.open(tar_path) as tar:
            if hasattr(tarfile, "data_filter"):
                tar.extractall(target, filter="data")
            else:
                # Python 3.10 < 3.10.12 no tiene filter: solo archivos y carpetas
                # con rutas relativas que queden dentro de target.
                root = target.resolve()
                for member in tar.getmembers():
                    inside = (root / member.name).resolve()
                    if not (member.isfile() or member.isdir()) or root not in (inside, *inside.parents):
                        raise PipelineStop(f"Exportación con una entrada no permitida: {member.name}")
                tar.extractall(target)
    except tarfile.TarError as error:
        raise PipelineStop("No hay exportaciones en el teléfono: usa «Exportar todas las sesiones selladas».") from error
    return target


def find_exports(folder: Path) -> list:
    return sorted(p.parent for p in Path(folder).rglob(MANIFEST_FILE))


def split_exports(paths, frozen, log=print) -> tuple:
    """Carga y clasifica las exportaciones. Devuelve (entran, todas)."""
    selections = [select(load_export(p), frozen) for p in paths]
    if not selections:
        raise PipelineStop("No hay exportaciones: usa «Exportar todas las sesiones selladas» en la app.")
    for s in selections:
        if not s.included:
            log(f"AVISO excluida {s.export.session.get('scenario_id')} ({s.export.pseudonym}): {s.reason}.")
    return [s for s in selections if s.included], selections


def check_ready(included, allow_incomplete=False, log=print, single_annotator=False) -> None:
    if not included:
        raise PipelineStop("Ninguna sesión es del build congelado: no hay nada para el dataset.")
    problems = []
    for s in included:
        scenario = s.export.session.get("scenario_id")
        if not s.export.segments:
            problems.append(f"{scenario}: sin segmentos")
        problems += [
            f"{scenario}: segmento {seg} en {status}"
            for seg, status in incomplete_segments(s.export, single_annotator)
        ]
    if problems:
        text = "\n  - ".join(problems)
        if not allow_incomplete:
            raise PipelineStop(
                "Hay segmentos sin anotación FINAL completa:\n  - " + text +
                "\nTermina de anotar o adjudicar y vuelve a exportar (la exportación es una foto: lo "
                "anotado después no está en ella)."
            )
        log(f"AVISO se ignoran segmentos incompletos:\n  - {text}")
    groups = {s.group for s in included}
    if len(groups) < 3:
        raise PipelineStop(f"Hay {len(groups)} leakage group(s): se necesitan al menos 3 escenarios distintos.")


def write_groups(path: Path, included) -> None:
    existing = json.loads(path.read_text(encoding="utf-8")) if path.exists() else None
    path.write_text(json.dumps(groups_document(included, existing), indent=2, ensure_ascii=False) + "\n",
                    encoding="utf-8")


def frequency_report(selections, out: Path) -> dict:
    rates = {
        s.export.session.get("scenario_id"): capture_rate(s.export)
        for s in selections
        if scenario_prefix(s.export.session.get("scenario_id")) == FREQUENCY_PREFIX
    }
    if rates:
        (out / "capture_rate.json").write_text(json.dumps(rates, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return rates


def run(args, adb=run_adb, log=print) -> Path:
    frozen = load_frozen(args.frozen)
    check_manifest_unchanged(frozen)
    work = Path(args.work)
    work.mkdir(parents=True, exist_ok=True)
    if args.exports:
        exports_dir = Path(args.exports)
    else:
        check_phone(adb)
        files = session_files(adb)
        open_sessions = unsealed_sessions(files)
        if open_sessions and not args.allow_unsealed:
            raise PipelineStop(
                f"Sesiones sin sellar: {open_sessions}. Revisa esas capturas; para seguir sin ellas usa "
                "--allow-unsealed."
            )
        exports_dir = pull_exports(work, adb)
        exported = {p.name for p in find_exports(exports_dir)}
        missing = [s for s in sealed_sessions(files) if session_pseudonym(s) not in exported]
        if missing:
            log(f"AVISO {len(missing)} sesión(es) sellada(s) sin exportar: usa «Exportar todas las sesiones selladas».")
    log("verify-export…")
    included, selections = split_exports(find_exports(exports_dir), frozen, log)
    if args.single_annotator:
        log("AVISO modo de un solo anotador: el acuerdo entre anotadores no se mide.")
    check_ready(included, args.allow_incomplete, log, args.single_annotator)
    groups_path = work / "leakage_groups.json"
    write_groups(groups_path, included)
    dataset = work / f"dataset_{args.date}"
    if dataset.exists():
        shutil.rmtree(dataset)
    log("build…")
    paths = [s.export.path for s in included]
    build_dataset(paths, groups_path, dataset, no_split=True, require_extractor_sha256=frozen["extractor_sha256"],
                  single_annotator=args.single_annotator)
    log("verify-dataset…")
    verify_dataset(dataset)
    results = Path(args.results) / f"pilot_{args.date}"
    results.mkdir(parents=True, exist_ok=True)
    log("report…")
    exports = [s.export for s in included]
    report = quality_report(exports, {s.export.pseudonym: s.group for s in included}, single_annotator=args.single_annotator)
    (results / "quality_report.json").write_text(json.dumps(report, indent=2, ensure_ascii=False, default=str) + "\n",
                                                 encoding="utf-8")
    write_report_tables(report, exports, results / "tables")
    frequency_report(selections, results)
    log(f"train-pilot (--labels {args.labels})…")
    metrics = train_pilot(dataset, results, labels=args.labels, seed=args.seed, command=" ".join(sys.argv))
    (results / "excluded_sessions.json").write_text(
        json.dumps(
            [{"scenario_id": s.export.session.get("scenario_id"), "reason": s.reason} for s in selections if not s.included],
            indent=2, ensure_ascii=False,
        ) + "\n",
        encoding="utf-8",
    )
    log(f"LISTO: {metrics['n_segments_human']} segmentos humanos, {metrics['n_rows']} filas, "
        f"{metrics['n_groups']} grupos. Resultados en {results}.")
    return results


def main(argv=None) -> int:
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8")
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    parser.add_argument("--exports", type=Path, help="usar esta carpeta en vez de copiar del teléfono")
    parser.add_argument("--work", type=Path, default=ROOT / "pilot_work", help="datos privados de trabajo")
    parser.add_argument("--results", type=Path, default=ROOT / "results")
    parser.add_argument("--frozen", type=Path, default=ROOT / "docs" / "PILOT_FROZEN_BUILD.md")
    parser.add_argument("--labels", choices=["human", "weak"], default="human")
    parser.add_argument("--seed", type=int, default=20261030)
    parser.add_argument("--date", default=date.today().isoformat())
    parser.add_argument("--allow-unsealed", action="store_true")
    parser.add_argument("--allow-incomplete", action="store_true")
    parser.add_argument("--single-annotator", action="store_true",
                        help="aceptar una sola FINAL por segmento (el acuerdo entre anotadores no se mide)")
    args = parser.parse_args(argv)
    try:
        run(args)
        return 0
    except PipelineStop as stop:
        print(f"DETENIDO: {stop}", file=sys.stderr)
        return 2
    except DatasetError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
