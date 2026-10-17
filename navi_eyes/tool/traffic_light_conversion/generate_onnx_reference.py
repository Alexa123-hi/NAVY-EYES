"""Generate deterministic inputs and ONNX Runtime reference probabilities."""

from __future__ import annotations

import argparse
import hashlib
import json
import platform
from pathlib import Path

import numpy as np
import onnx
import onnxruntime as ort

EXPECTED_SHA256 = "455B71B3B20D3A96AA0E49F32714BA50421F668A2F9B9907C30B1346AC8A3703"
MEAN = np.asarray([123.675, 116.28, 103.53], dtype=np.float32)
STD = np.asarray([58.395, 57.12, 57.375], dtype=np.float32)
LABELS = [
    "green",
    "left,red",
    "left,red,straight",
    "red",
    "red,right",
    "red,straight",
    "unknown",
    "yellow",
    "red,up_left",
    "red,right,straight",
    "red,up_right",
]


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest().upper()


def preprocess_rgb(rgb: np.ndarray) -> np.ndarray:
    normalized = (rgb.astype(np.float32) - MEAN) / STD
    return np.transpose(normalized, (2, 0, 1))[None, ...]


def deterministic_inputs() -> dict[str, np.ndarray]:
    height = width = 224
    x = np.linspace(0.0, 255.0, width, dtype=np.float32)
    y = np.linspace(0.0, 255.0, height, dtype=np.float32)
    xx, yy = np.meshgrid(x, y)
    gradient = np.stack((xx, yy, (xx + yy) * 0.5), axis=-1)

    rng = np.random.default_rng(20260929)
    noise = rng.uniform(0.0, 255.0, (height, width, 3)).astype(np.float32)

    channel_ramps = np.stack((yy, 255.0 - xx, np.mod(xx + yy, 256.0)), axis=-1)
    checker = ((np.indices((height, width)).sum(axis=0) // 16) % 2) * 255.0
    checker_rgb = np.stack((checker, 255.0 - checker, checker * 0.5), axis=-1)

    return {
        "zero_preprocessed": np.zeros((1, 3, height, width), dtype=np.float32),
        "constant_preprocessed": np.full(
            (1, 3, height, width), 0.25, dtype=np.float32
        ),
        "rgb_gradient": preprocess_rgb(gradient),
        "pseudo_random_seed_20260929": preprocess_rgb(noise),
        "black_rgb": preprocess_rgb(np.zeros((height, width, 3), dtype=np.float32)),
        "white_rgb": preprocess_rgb(
            np.full((height, width, 3), 255.0, dtype=np.float32)
        ),
        "channel_ramps": preprocess_rgb(channel_ramps),
        "checkerboard": preprocess_rgb(checker_rgb),
    }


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

    model = onnx.load(args.model)
    onnx.checker.check_model(model)
    session = ort.InferenceSession(
        str(args.model), providers=["CPUExecutionProvider"]
    )
    model_input = session.get_inputs()[0]
    model_output = session.get_outputs()[0]
    if model_input.name != "input" or model_input.shape != [1, 3, 224, 224]:
        raise RuntimeError(f"Unexpected ONNX input: {model_input.name} {model_input.shape}")
    if model_output.name != "output" or model_output.shape != [1, 11]:
        raise RuntimeError(
            f"Unexpected ONNX output: {model_output.name} {model_output.shape}"
        )

    inputs = deterministic_inputs()
    args.output_dir.mkdir(parents=True, exist_ok=True)
    np.savez_compressed(args.output_dir / "parity_inputs.npz", **inputs)

    samples: list[dict[str, object]] = []
    for name, tensor in inputs.items():
        output = session.run(["output"], {"input": tensor})[0].reshape(-1)
        if output.shape != (11,) or not np.all(np.isfinite(output)):
            raise RuntimeError(f"Invalid ONNX output for {name}: {output}")
        order = np.argsort(output)
        top1 = int(order[-1])
        top2 = int(order[-2])
        samples.append(
            {
                "name": name,
                "probabilities": [float(value) for value in output],
                "sum": float(np.sum(output, dtype=np.float64)),
                "argmax": top1,
                "label": LABELS[top1],
                "confidence": float(output[top1]),
                "top2": top2,
                "top2Label": LABELS[top2],
                "margin": float(output[top1] - output[top2]),
            }
        )

    result = {
        "sourceModel": str(args.model.as_posix()),
        "sourceSha256": actual_hash,
        "input": {"name": "input", "shape": [1, 3, 224, 224], "dtype": "float32"},
        "output": {"name": "output", "shape": [1, 11], "dtype": "float32"},
        "labels": LABELS,
        "preprocessing": {
            "rgbRange": [0.0, 255.0],
            "meanRgb": MEAN.tolist(),
            "stdRgb": STD.tolist(),
            "formula": "(pixel - mean) / std",
            "layout": "NCHW",
        },
        "environment": {
            "python": platform.python_version(),
            "onnx": onnx.__version__,
            "onnxruntime": ort.__version__,
            "numpy": np.__version__,
            "provider": "CPUExecutionProvider",
        },
        "samples": samples,
    }
    (args.output_dir / "onnx_reference.json").write_text(
        json.dumps(result, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    print(json.dumps(result, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
