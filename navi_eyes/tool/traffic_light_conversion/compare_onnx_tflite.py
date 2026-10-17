"""Compare ONNX Runtime and LiteRT outputs on identical deterministic inputs."""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import math
import platform
from pathlib import Path

import numpy as np
import onnxruntime as ort
import tensorflow as tf
from ai_edge_litert.interpreter import Interpreter
from tensorflow.lite.python import schema_py_generated as schema_fb

SOURCE_SHA256 = "455B71B3B20D3A96AA0E49F32714BA50421F668A2F9B9907C30B1346AC8A3703"
MAX_ABSOLUTE_ERROR_LIMIT = 1e-4
MEAN_ABSOLUTE_ERROR_LIMIT = 1e-5


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest().upper()


def builtin_operator_names(model_path: Path) -> list[str]:
    model_bytes = model_path.read_bytes()
    model = schema_fb.Model.GetRootAsModel(model_bytes, 0)
    names = {
        value: name
        for name, value in vars(schema_fb.BuiltinOperator).items()
        if name.isupper() and isinstance(value, int)
    }
    operators: list[str] = []
    for subgraph_index in range(model.SubgraphsLength()):
        subgraph = model.Subgraphs(subgraph_index)
        for operator_index in range(subgraph.OperatorsLength()):
            operator = subgraph.Operators(operator_index)
            opcode = model.OperatorCodes(operator.OpcodeIndex())
            operators.append(names.get(opcode.BuiltinCode(), str(opcode.BuiltinCode())))
    return operators


def cosine_similarity(left: np.ndarray, right: np.ndarray) -> float:
    denominator = float(np.linalg.norm(left) * np.linalg.norm(right))
    if denominator == 0.0:
        return 1.0 if np.array_equal(left, right) else 0.0
    return float(np.dot(left, right) / denominator)


def top_values(output: np.ndarray) -> tuple[int, int, float]:
    order = np.argsort(output)
    top1 = int(order[-1])
    top2 = int(order[-2])
    return top1, top2, float(output[top1] - output[top2])


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--onnx", required=True, type=Path)
    parser.add_argument("--tflite", required=True, type=Path)
    parser.add_argument("--inputs", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    args = parser.parse_args()

    if sha256(args.onnx) != SOURCE_SHA256:
        raise SystemExit("ONNX source hash mismatch")

    session = ort.InferenceSession(
        str(args.onnx), providers=["CPUExecutionProvider"]
    )
    interpreter = Interpreter(model_path=str(args.tflite))
    interpreter.allocate_tensors()
    input_detail = interpreter.get_input_details()[0]
    output_detail = interpreter.get_output_details()[0]
    input_shape = input_detail["shape"].tolist()
    output_shape = output_detail["shape"].tolist()
    if output_shape != [1, 11] or output_detail["dtype"] != np.float32:
        raise RuntimeError(f"Unexpected TFLite output: {output_detail}")
    if input_detail["dtype"] != np.float32:
        raise RuntimeError(f"Unexpected TFLite input dtype: {input_detail}")

    if input_shape == [1, 224, 224, 3]:
        tflite_layout = "NHWC"
    elif input_shape == [1, 3, 224, 224]:
        tflite_layout = "NCHW"
    else:
        raise RuntimeError(f"Unexpected TFLite input shape: {input_shape}")

    operators = builtin_operator_names(args.tflite)
    softmax_present = "SOFTMAX" in operators
    if not softmax_present:
        raise RuntimeError("TFLite graph has no SOFTMAX operator")

    arrays = np.load(args.inputs)
    rows: list[dict[str, object]] = []
    all_onnx: list[np.ndarray] = []
    all_tflite: list[np.ndarray] = []
    all_argmax_match = True
    all_finite = True
    all_probabilities_valid = True

    for name in arrays.files:
        onnx_input = arrays[name].astype(np.float32, copy=False)
        onnx_output = session.run(["output"], {"input": onnx_input})[0].reshape(-1)
        tflite_input = (
            np.transpose(onnx_input, (0, 2, 3, 1))
            if tflite_layout == "NHWC"
            else onnx_input
        )
        interpreter.set_tensor(input_detail["index"], tflite_input)
        interpreter.invoke()
        tflite_output = interpreter.get_tensor(output_detail["index"]).reshape(-1)

        finite = bool(
            np.all(np.isfinite(onnx_output)) and np.all(np.isfinite(tflite_output))
        )
        probability_valid = bool(
            np.all(onnx_output >= -1e-6)
            and np.all(onnx_output <= 1.0 + 1e-6)
            and np.all(tflite_output >= -1e-6)
            and np.all(tflite_output <= 1.0 + 1e-6)
        )
        difference = np.abs(onnx_output.astype(np.float64) - tflite_output)
        onnx_top1, onnx_top2, onnx_margin = top_values(onnx_output)
        tflite_top1, tflite_top2, tflite_margin = top_values(tflite_output)
        argmax_match = onnx_top1 == tflite_top1
        row = {
            "sample": name,
            "maxAbsoluteError": float(np.max(difference)),
            "meanAbsoluteError": float(np.mean(difference)),
            "rmse": float(np.sqrt(np.mean(np.square(difference)))),
            "cosineSimilarity": cosine_similarity(onnx_output, tflite_output),
            "onnxArgmax": onnx_top1,
            "tfliteArgmax": tflite_top1,
            "argmaxMatch": argmax_match,
            "onnxConfidence": float(onnx_output[onnx_top1]),
            "tfliteConfidence": float(tflite_output[tflite_top1]),
            "confidenceDifference": float(
                abs(onnx_output[onnx_top1] - tflite_output[tflite_top1])
            ),
            "onnxProbabilitySum": float(np.sum(onnx_output, dtype=np.float64)),
            "tfliteProbabilitySum": float(np.sum(tflite_output, dtype=np.float64)),
            "onnxTop2": onnx_top2,
            "tfliteTop2": tflite_top2,
            "onnxMargin": onnx_margin,
            "tfliteMargin": tflite_margin,
            "finite": finite,
            "probabilitiesValid": probability_valid,
            "onnxProbabilities": [float(value) for value in onnx_output],
            "tfliteProbabilities": [float(value) for value in tflite_output],
        }
        rows.append(row)
        all_onnx.append(onnx_output.astype(np.float64))
        all_tflite.append(tflite_output.astype(np.float64))
        all_argmax_match = all_argmax_match and argmax_match
        all_finite = all_finite and finite
        all_probabilities_valid = all_probabilities_valid and probability_valid

    flat_onnx = np.concatenate(all_onnx)
    flat_tflite = np.concatenate(all_tflite)
    flat_difference = np.abs(flat_onnx - flat_tflite)
    sums_close = all(
        abs(float(row["onnxProbabilitySum"]) - 1.0) <= 1e-5
        and abs(float(row["tfliteProbabilitySum"]) - 1.0) <= 1e-5
        for row in rows
    )
    global_metrics = {
        "sampleCount": len(rows),
        "valueCount": int(flat_difference.size),
        "maxAbsoluteError": float(np.max(flat_difference)),
        "meanAbsoluteError": float(np.mean(flat_difference)),
        "rmse": float(np.sqrt(np.mean(np.square(flat_difference)))),
        "cosineSimilarity": cosine_similarity(flat_onnx, flat_tflite),
        "argmaxMatches": int(sum(bool(row["argmaxMatch"]) for row in rows)),
        "allArgmaxMatch": all_argmax_match,
        "allFinite": all_finite,
        "allProbabilitiesValid": all_probabilities_valid,
        "allProbabilitySumsCloseToOne": sums_close,
    }
    criteria_met = bool(
        all_finite
        and all_probabilities_valid
        and sums_close
        and all_argmax_match
        and global_metrics["maxAbsoluteError"] <= MAX_ABSOLUTE_ERROR_LIMIT
        and global_metrics["meanAbsoluteError"] <= MEAN_ABSOLUTE_ERROR_LIMIT
    )
    worst = max(rows, key=lambda row: float(row["maxAbsoluteError"]))
    result = {
        "sourceOnnx": {
            "path": str(args.onnx.as_posix()),
            "sha256": sha256(args.onnx),
            "input": {"name": "input", "shape": [1, 3, 224, 224], "dtype": "float32"},
            "output": {"name": "output", "shape": [1, 11], "dtype": "float32"},
        },
        "tflite": {
            "path": str(args.tflite.as_posix()),
            "sha256": sha256(args.tflite),
            "bytes": args.tflite.stat().st_size,
            "input": {
                "name": input_detail["name"],
                "shape": input_shape,
                "dtype": str(input_detail["dtype"]),
                "layout": tflite_layout,
            },
            "output": {
                "name": output_detail["name"],
                "shape": output_shape,
                "dtype": str(output_detail["dtype"]),
            },
            "operators": operators,
            "softmaxPresent": softmax_present,
        },
        "environment": {
            "python": platform.python_version(),
            "onnxruntime": ort.__version__,
            "tensorflow": tf.__version__,
            "numpy": np.__version__,
            "liteRtPython": "2.1.5",
        },
        "thresholds": {
            "maxAbsoluteError": MAX_ABSOLUTE_ERROR_LIMIT,
            "meanAbsoluteError": MEAN_ABSOLUTE_ERROR_LIMIT,
            "probabilitySumTolerance": 1e-5,
        },
        "global": global_metrics,
        "worstSample": worst["sample"],
        "criteriaMet": criteria_met,
        "samples": rows,
    }

    args.output_dir.mkdir(parents=True, exist_ok=True)
    (args.output_dir / "parity_results.json").write_text(
        json.dumps(result, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    csv_fields = [
        key
        for key in rows[0]
        if key not in {"onnxProbabilities", "tfliteProbabilities"}
    ]
    with (args.output_dir / "parity_results.csv").open(
        "w", newline="", encoding="utf-8"
    ) as stream:
        writer = csv.DictWriter(stream, fieldnames=csv_fields)
        writer.writeheader()
        writer.writerows(
            {key: row[key] for key in csv_fields}
            for row in rows
        )
    (args.output_dir / "tflite_contract.json").write_text(
        json.dumps(result["tflite"], indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    print(json.dumps(result, indent=2, ensure_ascii=False))
    if not criteria_met:
        raise SystemExit(2)


if __name__ == "__main__":
    main()
