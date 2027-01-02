#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Векторизация растрового изображения в SVG (OpenCV + NumPy, без внешних
зависимостей кроме opencv-python и numpy).

Протокол сайдкара: ``--input <json> --output <json>``.
Входной JSON:
  * ``{"probe": true}`` — проверка OpenCV/NumPy;
  * ``{"image": "<путь>", "target": "<svg>", "colors": 8,
     "tolerance": 1.0, "transparentBackground": false}``.

Алгоритм: квантование цветов (точная палитра, если уникальных цветов не больше
заданного, иначе k-means с фиксированным seed), поиск контуров с иерархией
``RETR_CCOMP``, упрощение ``approxPolyDP``, объединение внешних контуров и
дырок в один ``<path fill-rule="evenodd">`` на цвет. Фон — прямоугольник
``<rect>`` с доминирующим цветом (если фон не прозрачный).
"""

import argparse
import json
import math
import os
from typing import Any, Dict, List, Optional, Tuple

MAX_FILE_BYTES = 20 * 1024 * 1024
MAX_DIMENSION = 4096
MIN_COLORS = 2
MAX_COLORS = 32
MAX_TOLERANCE = 10.0
KMEANS_SEED = 20260102


def _write_json(path: str, payload: Dict[str, Any]) -> None:
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(payload, handle, ensure_ascii=False)


def _imports():
    import numpy as np
    import cv2

    return np, cv2


def _probe() -> Dict[str, Any]:
    np, cv2 = _imports()
    return {
        "ok": True,
        "available": True,
        "engine": "cv2-contours",
        "opencv": getattr(cv2, "__version__", ""),
        "numpy": getattr(np, "__version__", ""),
    }


def _quantize(np, cv2, rgb, colors: int) -> Tuple[Any, Any]:
    height, width = rgb.shape[:2]
    pixels = rgb.reshape(-1, 3)
    total = int(pixels.shape[0])
    max_samples = 65536
    if total > max_samples:
        step = max(1, total // max_samples)
        sample = pixels[::step][:max_samples].astype(np.float32)
    else:
        sample = pixels.astype(np.float32)
    unique = np.unique(sample.astype(np.uint8), axis=0)
    if unique.shape[0] <= colors:
        palette = unique.astype(np.float32)
    else:
        cv2.setRNGSeed(KMEANS_SEED)
        criteria = (
            cv2.TERM_CRITERIA_EPS + cv2.TERM_CRITERIA_MAX_ITER,
            20,
            1.0,
        )
        _, _, centers = cv2.kmeans(
            sample,
            colors,
            None,
            criteria,
            1,
            cv2.KMEANS_PP_CENTERS,
        )
        palette = centers.astype(np.float32)
    luma = (
        0.299 * palette[:, 0] + 0.587 * palette[:, 1] + 0.114 * palette[:, 2]
    )
    order = np.lexsort(
        (palette[:, 2], palette[:, 1], palette[:, 0], luma)
    )
    palette = palette[order]
    palette_t = palette.astype(np.float32)
    palette_norm = (palette_t * palette_t).sum(axis=1)
    labels = np.empty(total, dtype=np.int32)
    chunk = 65536
    for start in range(0, total, chunk):
        end = min(total, start + chunk)
        block = pixels[start:end].astype(np.float32)
        distances = (
            (block * block).sum(axis=1, keepdims=True)
            - 2.0 * block.dot(palette_t.T)
            + palette_norm[None, :]
        )
        labels[start:end] = np.argmin(distances, axis=1)
    return palette, labels.reshape(height, width)


def _format_number(value: float) -> str:
    rounded = round(float(value), 1)
    if rounded == int(rounded):
        return str(int(rounded))
    text = f"{rounded:.1f}"
    return text.rstrip("0").rstrip(".")


def _contour_path(contour, tolerance: float, cv2) -> Optional[str]:
    if len(contour) < 3:
        return None
    if cv2.contourArea(contour) < 0.5:
        return None
    if tolerance > 0:
        approx = cv2.approxPolyDP(contour, float(tolerance), True)
    else:
        approx = contour
    if approx is None or len(approx) < 3:
        return None
    points = approx.reshape(-1, 2)
    parts: List[str] = []
    for index, point in enumerate(points):
        x = _format_number(float(point[0]))
        y = _format_number(float(point[1]))
        parts.append(f"{'M' if index == 0 else 'L'}{x} {y}")
    return " ".join(parts) + " Z"


def _to_hex(color) -> str:
    red = int(color[0])
    green = int(color[1])
    blue = int(color[2])
    return f"#{red:02x}{green:02x}{blue:02x}"


def _vectorize(payload: Dict[str, Any]) -> Dict[str, Any]:
    np, cv2 = _imports()
    image_path = payload.get("image")
    target_path = payload.get("target")
    if not image_path or not os.path.isfile(str(image_path)):
        raise ValueError("Файл изображения не найден.")
    if not target_path:
        raise ValueError("Не задан путь SVG-файла.")
    if os.path.getsize(str(image_path)) > MAX_FILE_BYTES:
        raise ValueError("Размер изображения превышает 20 МБ.")
    colors = int(payload.get("colors", 8))
    if colors < MIN_COLORS or colors > MAX_COLORS:
        raise ValueError("Число цветов должно быть от 2 до 32.")
    tolerance = float(payload.get("tolerance", 1.0))
    if not math.isfinite(tolerance) or tolerance < 0 or tolerance > MAX_TOLERANCE:
        raise ValueError("Допуск упрощения должен быть от 0 до 10 px.")
    transparent = bool(payload.get("transparentBackground", False))

    data = np.fromfile(str(image_path), dtype=np.uint8)
    image = cv2.imdecode(data, cv2.IMREAD_UNCHANGED)
    if image is None:
        raise ValueError("Не удалось декодировать изображение.")
    if image.ndim == 2:
        height, width = image.shape[:2]
        bgr = cv2.cvtColor(image, cv2.COLOR_GRAY2BGR)
        alpha_mask = None
    elif image.ndim == 3 and image.shape[2] == 4:
        height, width = image.shape[:2]
        bgra = image
        bgr = bgra[:, :, :3].copy()
        alpha = bgra[:, :, 3]
        if transparent:
            alpha_mask = alpha < 128
            if alpha_mask.any():
                bgr[alpha_mask] = (255, 255, 255)
        else:
            alpha_mask = None
            factor = (alpha.astype(np.float32) / 255.0)[:, :, None]
            bgr = (
                bgr.astype(np.float32) * factor + 255.0 * (1.0 - factor)
            ).astype(np.uint8)
    elif image.ndim == 3 and image.shape[2] == 3:
        height, width = image.shape[:2]
        bgr = image
        alpha_mask = None
    else:
        raise ValueError("Неподдерживаемый формат канала изображения.")
    if height <= 0 or width <= 0:
        raise ValueError("Изображение имеет нулевой размер.")
    if width > MAX_DIMENSION or height > MAX_DIMENSION:
        raise ValueError(
            f"Изображение больше {MAX_DIMENSION}×{MAX_DIMENSION} px."
        )

    rgb = cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB)
    palette, labels = _quantize(np, cv2, rgb, colors)
    palette_u8 = np.clip(np.rint(palette), 0, 255).astype(np.uint8)
    if alpha_mask is not None and bool(alpha_mask.any()):
        labels = labels.copy()
        labels[alpha_mask] = -1
    valid = labels >= 0
    palette_count = int(palette.shape[0])
    if bool(valid.any()):
        counts = np.bincount(labels[valid], minlength=palette_count)
    else:
        counts = np.zeros(palette_count, dtype=np.int64)
    background_index = int(np.argmax(counts)) if counts.sum() > 0 else 0

    background_color = None
    if transparent:
        if alpha_mask is None:
            labels = labels.copy()
            labels[labels == background_index] = -1
    else:
        background_color = palette_u8[background_index]

    paths: List[Tuple[str, str]] = []
    for palette_index in range(palette_count):
        if not transparent and palette_index == background_index:
            continue
        mask = (labels == palette_index).astype(np.uint8) * 255
        if not bool(mask.any()):
            continue
        contours, _hierarchy = cv2.findContours(
            mask, cv2.RETR_CCOMP, cv2.CHAIN_APPROX_SIMPLE
        )
        if not contours:
            continue
        subpaths: List[str] = []
        for contour in contours:
            subpath = _contour_path(contour, tolerance, cv2)
            if subpath is not None:
                subpaths.append(subpath)
        if subpaths:
            fill = _to_hex(palette_u8[palette_index])
            paths.append((fill, " ".join(subpaths)))

    lines = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" '
        f'height="{height}" viewBox="0 0 {width} {height}">'
    ]
    used_colors = 0
    if background_color is not None:
        lines.append(
            f'  <rect width="{width}" height="{height}" '
            f'fill="{_to_hex(background_color)}"/>'
        )
        used_colors += 1
    for fill, path_data in paths:
        lines.append(
            f'  <path d="{path_data}" fill="{fill}" fill-rule="evenodd"/>'
        )
        used_colors += 1
    lines.append("</svg>")
    svg_text = "\n".join(lines) + "\n"
    target = str(target_path)
    target_dir = os.path.dirname(os.path.abspath(target))
    if target_dir:
        os.makedirs(target_dir, exist_ok=True)
    with open(target, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(svg_text)
    return {
        "ok": True,
        "engine": "cv2-contours",
        "width": width,
        "height": height,
        "colors": colors,
        "used_colors": used_colors,
        "palette_colors": palette_count,
        "paths": len(paths),
        "background": background_color is not None,
        "svg_path": target,
        "bytes": len(svg_text.encode("utf-8")),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Векторизация изображения в SVG")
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
    if payload.get("probe"):
        try:
            probe_result = _probe()
        except Exception as exc:
            _write_json(
                args.output,
                {
                    "ok": False,
                    "unavailable": True,
                    "engine": "cv2-contours",
                    "error": f"Модули OpenCV/NumPy недоступны: {exc}",
                },
            )
            return 0
        _write_json(args.output, probe_result)
        return 0
    try:
        _imports()
    except Exception as exc:
        _write_json(
            args.output,
            {
                "ok": False,
                "unavailable": True,
                "engine": "cv2-contours",
                "error": f"Модули OpenCV/NumPy недоступны: {exc}",
            },
        )
        return 0
    try:
        response = _vectorize(payload)
    except Exception as exc:
        _write_json(
            args.output,
            {
                "ok": False,
                "engine": "cv2-contours",
                "error": str(exc) or type(exc).__name__,
            },
        )
        return 0
    _write_json(args.output, response)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
