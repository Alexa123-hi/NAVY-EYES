"""Guarded, reproducible ONNX-to-TFLite FP32 conversion."""

from __future__ import annotations

import argparse
import hashlib
import shutil
import subprocess
import sys
from pathlib import Path

import numpy as np

EXPECTED_SHA256 = "455B71B3B20D3A96AA0E49F32714BA50421F668A2F9B9907C30B1346AC8A3703"
OUTPUT_NAME = "traffic_light_classifier_mobilenetv2_batch_1_fp32.tflite"


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest().upper()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    args = parser.parse_args()

    actual_hash = sha256(args.model)
    if actual_hash != EXPECTED_SHA256:
        raise SystemExit(
            f"SHA-256 mismatch: {actual_hash}; expected {EXPECTED_SHA256}"
        )

    args.output_dir.mkdir(parents=True, exist_ok=True)
    converted_dir = args.output_dir / "onnx2tf_saved_model"
    converted_dir.mkdir(parents=True, exist_ok=True)
    disposable_input = converted_dir / "conversion_input.onnx"
    shutil.copyfile(args.model, disposable_input)
    # onnx2tf 1.28.8 always requests this sample for its internal comparison.
    # It does not affect conversion or weights. Supplying a deterministic local
    # tensor removes an otherwise mutable network dependency.
    internal_sample = converted_dir / (
        "calibration_image_sample_data_20x128x128x3_float32.npy"
    )
    np.save(
        internal_sample,
        np.zeros((20, 128, 128, 3), dtype=np.float32),
        allow_pickle=False,
    )
    converter = Path(sys.executable).parent / "onnx2tf.exe"
    command = [
        str(converter),
        "-i",
        str(disposable_input.resolve()),
        "-o",
        str(converted_dir.resolve()),
        "-nuo",
        "-v",
        "info",
    ]
    print("COMMAND:", subprocess.list2cmdline(command))
    subprocess.run(command, check=True, cwd=converted_dir)
    if sha256(args.model) != EXPECTED_SHA256:
        raise RuntimeError("The guarded source ONNX was modified during conversion")

    generated = converted_dir / f"{disposable_input.stem}_float32.tflite"
    if not generated.is_file():
        raise FileNotFoundError(f"onnx2tf did not produce {generated}")
    final_model = args.output_dir / OUTPUT_NAME
    shutil.copyfile(generated, final_model)
    print(f"TFLITE={final_model}")
    print(f"SHA256={sha256(final_model)}")
    print(f"BYTES={final_model.stat().st_size}")
    shutil.rmtree(converted_dir)


if __name__ == "__main__":
    main()
