"""Inspect basic TensorFlow Lite tensor contracts without loading a runtime."""

from __future__ import annotations

import json
import struct
import sys
import zipfile
from pathlib import Path


TENSOR_TYPES = {
    0: "FLOAT32",
    1: "FLOAT16",
    2: "INT32",
    3: "UINT8",
    4: "INT64",
    5: "STRING",
    6: "BOOL",
    7: "INT16",
    8: "COMPLEX64",
    9: "INT8",
    10: "FLOAT64",
    11: "COMPLEX128",
    12: "UINT64",
    13: "RESOURCE",
    14: "VARIANT",
    15: "UINT32",
    16: "UINT16",
    17: "INT4",
    18: "BFLOAT16",
}


class FlatBuffer:
    def __init__(self, data: bytes) -> None:
        self.data = data

    def u8(self, offset: int) -> int:
        return self.data[offset]

    def u16(self, offset: int) -> int:
        return struct.unpack_from("<H", self.data, offset)[0]

    def u32(self, offset: int) -> int:
        return struct.unpack_from("<I", self.data, offset)[0]

    def i32(self, offset: int) -> int:
        return struct.unpack_from("<i", self.data, offset)[0]

    def i64(self, offset: int) -> int:
        return struct.unpack_from("<q", self.data, offset)[0]

    def u64(self, offset: int) -> int:
        return struct.unpack_from("<Q", self.data, offset)[0]

    def f32(self, offset: int) -> float:
        return struct.unpack_from("<f", self.data, offset)[0]

    def field(self, table: int, index: int) -> int | None:
        vtable = table - self.i32(table)
        entry = vtable + 4 + index * 2
        if entry + 2 > vtable + self.u16(vtable):
            return None
        relative = self.u16(entry)
        return table + relative if relative else None

    def indirect(self, offset: int) -> int:
        return offset + self.u32(offset)

    def vector(self, table: int, index: int) -> tuple[int, int] | None:
        field = self.field(table, index)
        if field is None:
            return None
        vector = self.indirect(field)
        return vector + 4, self.u32(vector)

    def table_vector(self, table: int, index: int) -> list[int]:
        vector = self.vector(table, index)
        if vector is None:
            return []
        start, length = vector
        return [self.indirect(start + item * 4) for item in range(length)]

    def int_vector(self, table: int, index: int) -> list[int]:
        vector = self.vector(table, index)
        if vector is None:
            return []
        start, length = vector
        return [self.i32(start + item * 4) for item in range(length)]

    def float_vector(self, table: int, index: int) -> list[float]:
        vector = self.vector(table, index)
        if vector is None:
            return []
        start, length = vector
        return [self.f32(start + item * 4) for item in range(length)]

    def long_vector(self, table: int, index: int) -> list[int]:
        vector = self.vector(table, index)
        if vector is None:
            return []
        start, length = vector
        return [self.i64(start + item * 8) for item in range(length)]

    def string(self, table: int, index: int) -> str | None:
        field = self.field(table, index)
        if field is None:
            return None
        value = self.indirect(field)
        length = self.u32(value)
        return self.data[value + 4 : value + 4 + length].decode(
            "utf-8", errors="replace"
        )


def tensor_contract(buffer: FlatBuffer, tensor: int) -> dict[str, object]:
    type_field = buffer.field(tensor, 1)
    quantization_field = buffer.field(tensor, 4)
    scales: list[float] = []
    zero_points: list[int] = []
    quantized_dimension: int | None = None
    if quantization_field is not None:
        quantization = buffer.indirect(quantization_field)
        scales = buffer.float_vector(quantization, 2)
        zero_points = buffer.long_vector(quantization, 3)
        dimension_field = buffer.field(quantization, 6)
        quantized_dimension = (
            buffer.i32(dimension_field) if dimension_field is not None else 0
        )
    buffer_field = buffer.field(tensor, 2)
    variable_field = buffer.field(tensor, 5)
    return {
        "name": buffer.string(tensor, 3),
        "shape": buffer.int_vector(tensor, 0),
        "shapeSignature": buffer.int_vector(tensor, 7),
        "type": TENSOR_TYPES.get(
            buffer.u8(type_field) if type_field is not None else 0, "UNKNOWN"
        ),
        "bufferIndex": buffer.u32(buffer_field) if buffer_field is not None else 0,
        "isVariable": bool(buffer.u8(variable_field)) if variable_field is not None else False,
        "quantization": {
            "scales": scales,
            "zeroPoints": zero_points,
            "quantizedDimension": quantized_dimension,
        },
    }


def inspect(path: Path) -> dict[str, object]:
    data = path.read_bytes()
    buffer = FlatBuffer(data)
    model = buffer.u32(0)
    subgraphs = buffer.table_vector(model, 2)
    if not subgraphs:
        raise ValueError("The model contains no subgraphs")
    subgraph = subgraphs[0]
    tensors = buffer.table_vector(subgraph, 0)
    model_buffers = buffer.table_vector(model, 4)
    inputs = buffer.int_vector(subgraph, 1)
    outputs = buffer.int_vector(subgraph, 2)
    operators = buffer.table_vector(subgraph, 3)
    tensor_uses: dict[int, dict[str, list[int]]] = {}
    for operator_index, operator in enumerate(operators):
        for tensor_index in buffer.int_vector(operator, 1):
            if tensor_index >= 0:
                tensor_uses.setdefault(tensor_index, {"consumers": [], "producers": []})[
                    "consumers"
                ].append(operator_index)
        for tensor_index in buffer.int_vector(operator, 2):
            if tensor_index >= 0:
                tensor_uses.setdefault(tensor_index, {"consumers": [], "producers": []})[
                    "producers"
                ].append(operator_index)
    signatures = []
    for signature in buffer.table_vector(model, 7):
        signature_inputs = {}
        for tensor_map in buffer.table_vector(signature, 0):
            index_field = buffer.field(tensor_map, 1)
            signature_inputs[buffer.string(tensor_map, 0) or ""] = (
                buffer.u32(index_field) if index_field is not None else 0
            )
        signature_outputs = {}
        for tensor_map in buffer.table_vector(signature, 1):
            index_field = buffer.field(tensor_map, 1)
            signature_outputs[buffer.string(tensor_map, 0) or ""] = (
                buffer.u32(index_field) if index_field is not None else 0
            )
        subgraph_field = buffer.field(signature, 3)
        signatures.append(
            {
                "key": buffer.string(signature, 2),
                "subgraphIndex": buffer.u32(subgraph_field)
                if subgraph_field is not None
                else 0,
                "inputs": signature_inputs,
                "outputs": signature_outputs,
            }
        )
    result: dict[str, object] = {
        "path": str(path),
        "fileIdentifier": data[4:8].decode("ascii", errors="replace"),
        "tensorCount": len(tensors),
        "operatorCount": len(operators),
        "inputIndices": inputs,
        "outputIndices": outputs,
        "inputs": [tensor_contract(buffer, tensors[index]) for index in inputs],
        "outputs": [tensor_contract(buffer, tensors[index]) for index in outputs],
        "signatures": signatures,
    }
    if len(tensors) > 235:
        tensor_235 = tensor_contract(buffer, tensors[235])
        tensor_235_buffer = int(tensor_235["bufferIndex"])
        buffer_table = model_buffers[tensor_235_buffer]
        buffer_data = buffer.vector(buffer_table, 0)
        offset_field = buffer.field(buffer_table, 1)
        size_field = buffer.field(buffer_table, 2)
        result["tensor235"] = {
            **tensor_235,
            "bufferDataBytes": buffer_data[1] if buffer_data is not None else 0,
            "externalBufferOffset": buffer.u64(offset_field)
            if offset_field is not None
            else 0,
            "externalBufferSize": buffer.u64(size_field)
            if size_field is not None
            else 0,
            **tensor_uses.get(235, {"consumers": [], "producers": []}),
        }
    if zipfile.is_zipfile(path):
        with zipfile.ZipFile(path) as archive:
            result["appendedZipFiles"] = archive.namelist()
            for name in archive.namelist():
                if name.endswith("metadata.json"):
                    result["ultralyticsMetadata"] = json.loads(
                        archive.read(name).decode("utf-8")
                    )
    return result


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: inspect_tflite.py MODEL.tflite")
    print(json.dumps(inspect(Path(sys.argv[1])), indent=2, ensure_ascii=False))
