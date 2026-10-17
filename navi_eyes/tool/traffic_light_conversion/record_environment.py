"""Record the exact conversion environment and artifact hashes."""

from __future__ import annotations

import argparse
import hashlib
import importlib.metadata
import json
import platform
from pathlib import Path

PACKAGES = [
    "tensorflow",
    "tf-keras",
    "onnx",
    "onnxruntime",
    "onnx2tf",
    "onnx-graphsurgeon",
    "onnxsim",
    "sng4onnx",
    "psutil",
    "ai-edge-litert",
    "numpy",
]


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest().upper()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--onnx", required=True, type=Path)
    parser.add_argument("--tflite", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()

    result = {
        "python": platform.python_version(),
        "platform": platform.platform(),
        "packages": {
            package: importlib.metadata.version(package) for package in PACKAGES
        },
        "artifacts": {
            "onnx": {
                "path": str(args.onnx.as_posix()),
                "bytes": args.onnx.stat().st_size,
                "sha256": sha256(args.onnx),
            },
            "tflite": {
                "path": str(args.tflite.as_posix()),
                "bytes": args.tflite.stat().st_size,
                "sha256": sha256(args.tflite),
            },
        },
    }
    args.output.write_text(
        json.dumps(result, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    print(json.dumps(result, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
