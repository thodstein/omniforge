#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Распознавание структуры таблиц моделью SLANet-plus (ONNX Runtime).

Протокол сайдкара: ``--input <json> --output <json>``.
Входной JSON:
  * ``{"probe": true, "model": "<путь>"}`` — проверка onnxruntime/OpenCV и модели;
  * ``{"model": "<путь>", "image": "<путь>"}`` — разбор структуры таблицы.

Модель ``slanet_plus.onnx`` (PaddleOCR/PaddleX) ожидает вход ``x`` формы
``[1, 3, 488, 488]`` (BGR, ImageNet-нормализация, resize по длинной стороне
488 и дополнение нулями до 488×488) и возвращает два выхода:
  * ``loc_preds`` ``[1, T, 8]`` — сигмоида, четыре точки четырёхугольника
    ячейки (xyxyxyxy) в координатах дополненного изображения;
  * ``structure_probs`` ``[1, T, 50]`` — softmax по словарю
    ``["<sos>"] + character(48) + ["<eos>"]``.

Декодер повторяет PaddleOCR ``TableLabelDecode``: пропускает ``<sos>``,
останавливается на ``<eos>``, координаты масштабирует в пиксели исходного
изображения и восстанавливает строки/колонки/span-атрибуты.
"""

import argparse
import json
import os
import re
from typing import Any, Dict, List, Optional, Tuple

MODEL_MAX_SIDE = 488.0
IMAGE_MEAN = (0.485, 0.456, 0.406)
IMAGE_STD = (0.229, 0.224, 0.225)
CELL_TOKENS = ("<td", "<td>", "<td></td>")


def _write_json(path: str, payload: Dict[str, Any]) -> None:
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(payload, handle, ensure_ascii=False)


def _imports():
    import numpy as np
    import cv2
    import onnxruntime as ort

    return np, cv2, ort


def _model_error(model_path: Optional[str]) -> Optional[str]:
    if not model_path:
        return "Не задан путь к модели SLANet."
    if not os.path.isfile(str(model_path)):
        return f"Файл модели SLANet не найден: {model_path}"
    return None


def _probe(model_path: Optional[str]) -> Dict[str, Any]:
    np, cv2, ort = _imports()  # noqa: F841
    error = _model_error(model_path)
    if error:
        return {
            "ok": False,
            "unavailable": True,
            "engine": "slanet_plus",
            "error": error,
        }
    try:
        session = ort.InferenceSession(
            str(model_path), providers=["CPUExecutionProvider"]
        )
    except Exception as exc:
        return {
            "ok": False,
            "unavailable": True,
            "engine": "slanet_plus",
            "error": f"Не удалось загрузить модель SLANet: {exc}",
        }
    inputs = session.get_inputs()
    if not inputs:
        return {
            "ok": False,
            "unavailable": True,
            "engine": "slanet_plus",
            "error": "Модель SLANet не содержит входных тензоров.",
        }
    return {
        "ok": True,
        "available": True,
        "engine": "slanet_plus",
        "onnxruntime": getattr(ort, "__version__", ""),
        "opencv": getattr(cv2, "__version__", ""),
        "input": str(inputs[0].name),
    }


def _decode_quad(
    values,
    width: int,
    height: int,
    ratio: float,
    np,
) -> List[float]:
    coords: List[float] = []
    for position in range(8):
        value = float(values[position])
        coordinate = value * MODEL_MAX_SIDE / ratio
        if position % 2 == 0:
            coordinate = min(max(coordinate, 0.0), float(width))
        else:
            coordinate = min(max(coordinate, 0.0), float(height))
        coords.append(round(coordinate, 2))
    return coords


def _decode_tokens(struct_probs, loc_preds, chars: List[str], width: int, height: int, ratio: float, np):
    vocab = ["<sos>"] + chars + ["<eos>"]
    if struct_probs.shape[-1] != len(vocab):
        raise ValueError(
            "Число классов модели SLANet не совпадает со словарём character "
            f"({struct_probs.shape[-1]} против {len(vocab)})."
        )
    probs = np.asarray(struct_probs[0], dtype="float32")
    locs = np.asarray(loc_preds[0], dtype="float32")
    eos_index = len(vocab) - 1
    tokens: List[Dict[str, Any]] = []
    for step in range(probs.shape[0]):
        row = probs[step]
        best = int(np.argmax(row))
        score = float(row[best])
        if step > 0 and best == eos_index:
            break
        if best == 0:
            continue
        token = vocab[best]
        item: Dict[str, Any] = {
            "token": token,
            "confidence": round(score, 4),
            "step": step,
        }
        if token in CELL_TOKENS:
            item["quad"] = _decode_quad(locs[step], width, height, ratio, np)
        tokens.append(item)
    return tokens


def _table_html(cells: List[Dict[str, Any]], header_flags: List[bool], row_count: int) -> str:
    parts = ['<table border="1">']
    by_row: Dict[int, List[Dict[str, Any]]] = {}
    for cell in cells:
        by_row.setdefault(int(cell["row"]), []).append(cell)
    header_set = {row for row in range(row_count) if row < len(header_flags) and header_flags[row]}
    body_rows = [row for row in range(row_count) if row not in header_set]

    def row_html(row_index: int) -> str:
        row_parts = ["<tr>"]
        for cell in sorted(by_row.get(row_index, []), key=lambda item: item["col"]):
            attrs = ""
            if int(cell["colspan"]) > 1:
                attrs += f' colspan="{int(cell["colspan"])}"'
            if int(cell["rowspan"]) > 1:
                attrs += f' rowspan="{int(cell["rowspan"])}"'
            row_parts.append(f"<td{attrs}></td>")
        row_parts.append("</tr>")
        return "".join(row_parts)

    if header_set:
        parts.append("<thead>")
        for row in sorted(header_set):
            parts.append(row_html(row))
        parts.append("</thead>")
    if body_rows:
        parts.append("<tbody>")
        for row in body_rows:
            parts.append(row_html(row))
        parts.append("</tbody>")
    parts.append("</table>")
    return "".join(parts)


def _parse_table(tokens: List[Dict[str, Any]], width: int, height: int) -> Optional[Dict[str, Any]]:
    rows: List[Dict[str, Any]] = []
    cells: List[Dict[str, Any]] = []
    occupied = set()
    state = {"section": None, "row": None}
    index = 0
    token_count = len(tokens)

    def start_row(header: bool) -> None:
        rows.append({"index": len(rows), "header": header})
        state["row"] = len(rows) - 1

    def add_cell(item: Dict[str, Any], colspan: int, rowspan: int, header: bool) -> None:
        if state["row"] is None:
            start_row(header)
        row_index = int(state["row"])
        col = 0
        while (row_index, col) in occupied:
            col += 1
        quad = item.get("quad") or [0.0] * 8
        xs = [float(value) for value in quad[0::2]]
        ys = [float(value) for value in quad[1::2]]
        left = min(max(0.0, min(xs)), float(width))
        right = min(max(0.0, max(xs)), float(width))
        top = min(max(0.0, min(ys)), float(height))
        bottom = min(max(0.0, max(ys)), float(height))
        if right < left:
            left, right = right, left
        if bottom < top:
            top, bottom = bottom, top
        rowspan = max(1, min(20, int(rowspan)))
        colspan = max(1, min(20, int(colspan)))
        for row_offset in range(rowspan):
            for col_offset in range(colspan):
                occupied.add((row_index + row_offset, col + col_offset))
        cell = {
            "row": row_index,
            "col": col,
            "rowspan": rowspan,
            "colspan": colspan,
            "bbox": [
                round(left, 2),
                round(top, 2),
                round(right, 2),
                round(bottom, 2),
            ],
            "quad": [round(float(value), 2) for value in quad],
            "header": bool(header),
            "confidence": float(item.get("confidence", 0.0)),
        }
        cells.append(cell)

    while index < token_count:
        item = tokens[index]
        token = str(item.get("token", ""))
        if token == "<thead>":
            state["section"] = "thead"
        elif token == "<tbody>":
            state["section"] = "tbody"
        elif token in ("</thead>", "</tbody>"):
            state["section"] = None
        elif token == "<tr>":
            start_row(state["section"] == "thead")
        elif token == "</tr>":
            state["row"] = None
        elif token == "</td>":
            pass
        elif token in ("<td", "<td>"):
            colspan = 1
            rowspan = 1
            look = index + 1
            limit = min(token_count, index + 8)
            while look < limit:
                nxt = str(tokens[look].get("token", ""))
                if nxt == ">":
                    look += 1
                    break
                column_match = re.match(r'^\s*colspan="(\d+)"$', nxt)
                if column_match:
                    colspan = int(column_match.group(1))
                    look += 1
                    continue
                row_match = re.match(r'^\s*rowspan="(\d+)"$', nxt)
                if row_match:
                    rowspan = int(row_match.group(1))
                    look += 1
                    continue
                if nxt in (
                    "<td",
                    "<td>",
                    "<td></td>",
                    "</td>",
                    "</tr>",
                    "<tr>",
                    "<thead>",
                    "</thead>",
                    "<tbody>",
                    "</tbody>",
                ):
                    break
                look += 1
            add_cell(item, colspan, rowspan, state["section"] == "thead")
            index = look
            continue
        elif token == "<td></td>":
            add_cell(item, 1, 1, state["section"] == "thead")
        index += 1

    if not cells:
        return None
    row_count = max(
        [len(rows)] + [int(cell["row"]) + int(cell["rowspan"]) for cell in cells]
    )
    col_count = max(int(cell["col"]) + int(cell["colspan"]) for cell in cells)
    header_flags = [
        bool(rows[row]["header"]) if row < len(rows) else False
        for row in range(row_count)
    ]
    left = min(float(cell["bbox"][0]) for cell in cells)
    top = min(float(cell["bbox"][1]) for cell in cells)
    right = max(float(cell["bbox"][2]) for cell in cells)
    bottom = max(float(cell["bbox"][3]) for cell in cells)
    confidence = sum(float(cell["confidence"]) for cell in cells) / len(cells)
    return {
        "bbox": [round(left, 2), round(top, 2), round(right, 2), round(bottom, 2)],
        "rows": row_count,
        "cols": col_count,
        "cells": cells,
        "html": _table_html(cells, header_flags, row_count),
        "confidence": round(confidence, 4),
    }


def _recognize(model_path: Optional[str], image_path: Optional[str]) -> Dict[str, Any]:
    np, cv2, ort = _imports()
    error = _model_error(model_path)
    if error:
        return {
            "ok": False,
            "unavailable": True,
            "engine": "slanet_plus",
            "error": error,
        }
    if not image_path or not os.path.isfile(str(image_path)):
        return {
            "ok": False,
            "engine": "slanet_plus",
            "error": "Файл изображения не найден.",
        }
    try:
        data = np.fromfile(str(image_path), dtype=np.uint8)
        image = cv2.imdecode(data, cv2.IMREAD_COLOR)
    except Exception as exc:
        return {
            "ok": False,
            "engine": "slanet_plus",
            "error": f"Не удалось прочитать изображение: {exc}",
        }
    if image is None:
        return {
            "ok": False,
            "engine": "slanet_plus",
            "error": "Не удалось декодировать изображение.",
        }
    height = int(image.shape[0])
    width = int(image.shape[1])
    if height <= 0 or width <= 0:
        return {
            "ok": False,
            "engine": "slanet_plus",
            "error": "Изображение имеет нулевой размер.",
        }
    ratio = MODEL_MAX_SIDE / float(max(height, width))
    resize_h = max(1, int(height * ratio))
    resize_w = max(1, int(width * ratio))
    resized = cv2.resize(image, (resize_w, resize_h))
    normalized = resized.astype("float32") / 255.0
    mean = np.array(IMAGE_MEAN, dtype="float32")
    std = np.array(IMAGE_STD, dtype="float32")
    normalized = (normalized - mean) / std
    padded = np.zeros((int(MODEL_MAX_SIDE), int(MODEL_MAX_SIDE), 3), dtype="float32")
    padded[:resize_h, :resize_w, :] = normalized
    tensor = padded.transpose(2, 0, 1)[None, ...]
    tensor = np.ascontiguousarray(tensor, dtype="float32")
    try:
        ort.set_default_logger_severity(3)
    except Exception:
        pass
    try:
        session = ort.InferenceSession(
            str(model_path), providers=["CPUExecutionProvider"]
        )
        input_name = session.get_inputs()[0].name
        outputs = session.run(None, {input_name: tensor})
    except Exception as exc:
        return {
            "ok": False,
            "unavailable": True,
            "engine": "slanet_plus",
            "error": f"Ошибка инференса SLANet: {exc}",
        }
    loc = None
    struct = None
    for output in outputs:
        array = np.asarray(output)
        if array.ndim != 3:
            continue
        if array.shape[-1] == 8:
            loc = array
        elif array.shape[-1] > 8:
            struct = array
    if loc is None or struct is None:
        return {
            "ok": False,
            "engine": "slanet_plus",
            "error": "Модель SLANet вернула неожиданный набор выходов.",
        }
    metadata = session.get_modelmeta().custom_metadata_map or {}
    raw_chars = str(metadata.get("character", ""))
    chars = [line.rstrip("\r") for line in raw_chars.split("\n")]
    while chars and chars[-1] == "":
        chars.pop()
    if not chars:
        return {
            "ok": False,
            "engine": "slanet_plus",
            "error": "В метаданных модели SLANet отсутствует словарь character.",
        }
    try:
        tokens = _decode_tokens(struct, loc, chars, width, height, ratio, np)
    except Exception as exc:
        return {
            "ok": False,
            "engine": "slanet_plus",
            "error": str(exc),
        }
    table = _parse_table(tokens, width, height)
    tables = [table] if table is not None else []
    sequence = [str(item["token"]) for item in tokens]
    confidence = (
        sum(float(item["confidence"]) for item in tokens) / len(tokens)
        if tokens
        else 0.0
    )
    return {
        "ok": True,
        "engine": "slanet_plus",
        "width": width,
        "height": height,
        "sequence": sequence,
        "confidence": round(confidence, 4),
        "tables": tables,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Распознавание таблиц SLANet-plus")
    parser.add_argument("--input", required=True)
    parser.add_argument("--output", required=True)
    args = parser.parse_args()
    try:
        with open(args.input, "r", encoding="utf-8") as handle:
            payload = json.load(handle)
    except Exception as exc:
        _write_json(
            args.output,
            {"ok": False, "error": f"Не удалось прочитать входные данные: {exc}"},
        )
        return 0
    if not isinstance(payload, dict):
        _write_json(
            args.output,
            {"ok": False, "error": "Входные данные должны быть JSON-объектом."},
        )
        return 0
    try:
        _imports()
    except Exception as exc:
        _write_json(
            args.output,
            {
                "ok": False,
                "unavailable": True,
                "engine": "slanet_plus",
                "error": f"Модули onnxruntime/OpenCV/NumPy недоступны: {exc}",
            },
        )
        return 0
    try:
        if payload.get("probe"):
            response = _probe(payload.get("model"))
        else:
            response = _recognize(payload.get("model"), payload.get("image"))
    except Exception as exc:
        _write_json(
            args.output,
            {
                "ok": False,
                "engine": "slanet_plus",
                "error": str(exc) or type(exc).__name__,
            },
        )
        return 0
    _write_json(args.output, response)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
