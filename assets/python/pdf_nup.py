#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Векторная печатная раскладка PDF (N-up и буклет) на PyMuPDF.

Протокол сайдкара: ``--input <json> --output <json>``.
Входной JSON:
  * ``{"probe": true}`` — проверка наличия PyMuPDF;
  * ``{"inspect": "<путь>", "password": "..."}`` — сведения о PDF;
  * ``{"mode": "nUp", ...}`` / ``{"mode": "booklet", ...}`` — сборка PDF.

Страницы исходного PDF встраиваются векторно через
``Page.show_pdf_page`` (без растеризации), с сохранением пропорций и
центрированием в ячейке — семантика совпадает с ``PdfPrintLayout``.
"""

import argparse
import json
import os
from typing import Any, Dict, List, Optional, Tuple


def _write_json(path: str, payload: Dict[str, Any]) -> None:
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(payload, handle, ensure_ascii=False)


def _import_pymupdf():
    try:
        import pymupdf  # type: ignore

        return pymupdf
    except ImportError:
        import fitz  # type: ignore

        return fitz


def _rect(value: Any, label: str) -> List[float]:
    if not isinstance(value, (list, tuple)) or len(value) != 4:
        raise ValueError(f"Некорректный прямоугольник {label}.")
    result: List[float] = []
    for item in value:
        number = float(item)
        if number != number or number in (float("inf"), float("-inf")):
            raise ValueError(f"Некорректное число в прямоугольнике {label}.")
        result.append(number)
    return result


def _color(value: Any, fallback: Tuple[float, float, float]) -> Tuple[float, float, float]:
    if not isinstance(value, (list, tuple)) or len(value) < 3:
        return fallback
    return (
        float(value[0]),
        float(value[1]),
        float(value[2]),
    )


def _open_source(pymupdf, source: str, password: Optional[str]):
    if not source or not os.path.isfile(source):
        raise ValueError(f"Исходный PDF не найден: {source}")
    doc = pymupdf.open(source)
    if password:
        if not doc.authenticate(str(password)):
            doc.close()
            raise ValueError("Неверный пароль PDF.")
    if doc.needs_pass:
        doc.close()
        raise ValueError("PDF защищён паролем — укажите пароль.")
    if doc.page_count <= 0:
        doc.close()
        raise ValueError("В PDF нет страниц.")
    return doc


def _place_page(out_page, src_doc, index: int, cell: List[float], pymupdf) -> None:
    page = src_doc.load_page(index)
    source_rect = page.rect
    if source_rect.width <= 0 or source_rect.height <= 0:
        raise ValueError(f"Страница {index + 1} имеет нулевой размер.")
    x0, y0, x1, y1 = cell
    cell_w = x1 - x0
    cell_h = y1 - y0
    if cell_w <= 0 or cell_h <= 0:
        raise ValueError("Некорректный прямоугольник ячейки раскладки.")
    scale = min(cell_w / source_rect.width, cell_h / source_rect.height)
    draw_w = source_rect.width * scale
    draw_h = source_rect.height * scale
    left = x0 + (cell_w - draw_w) / 2.0
    top = y0 + (cell_h - draw_h) / 2.0
    target = pymupdf.Rect(left, top, left + draw_w, top + draw_h)
    out_page.show_pdf_page(target, src_doc, index, keep_proportion=True)


def _sheet_size(payload: Dict[str, Any]) -> Tuple[float, float]:
    sheet = payload.get("sheet") or {}
    width = float(sheet.get("width", 0.0))
    height = float(sheet.get("height", 0.0))
    if width <= 0 or height <= 0:
        raise ValueError("Не задан размер печатного листа.")
    return width, height


def _render_n_up(pymupdf, payload: Dict[str, Any], src):
    sheet_w, sheet_h = _sheet_size(payload)
    per_sheet = int(payload.get("perSheet", 0))
    raw_cells = payload.get("cells")
    if (
        per_sheet <= 0
        or not isinstance(raw_cells, list)
        or len(raw_cells) != per_sheet
    ):
        raise ValueError("Некорректный список ячеек раскладки N-up.")
    cells = [_rect(cell, "ячейки") for cell in raw_cells]
    borders = bool(payload.get("borders", True))
    border_color = _color(payload.get("borderColor"), (0.6667, 0.6667, 0.6667))
    border_width = float(payload.get("borderWidth", 0.36))
    page_count = src.page_count
    out = pymupdf.open()
    try:
        for start in range(0, page_count, per_sheet):
            page = out.new_page(width=sheet_w, height=sheet_h)
            shape = page.new_shape() if borders and border_width > 0 else None
            for slot in range(per_sheet):
                index = start + slot
                if index >= page_count:
                    break
                cell = cells[slot]
                _place_page(page, src, index, cell, pymupdf)
                if shape is not None:
                    shape.draw_rect(
                        pymupdf.Rect(cell[0], cell[1], cell[2], cell[3])
                    )
            if shape is not None:
                shape.finish(color=border_color, width=border_width)
                shape.commit()
        stats = {
            "pages": out.page_count,
            "sheets": out.page_count,
            "source_pages": page_count,
        }
        return out, stats
    except Exception:
        out.close()
        raise


def _render_booklet(pymupdf, payload: Dict[str, Any], src):
    sheet_w, sheet_h = _sheet_size(payload)
    left_rect = _rect(payload.get("leftRect"), "левой ячейки")
    right_rect = _rect(payload.get("rightRect"), "правой ячейки")
    fold_line = _rect(payload.get("foldLine"), "линии сгиба")
    fold_color = _color(payload.get("foldColor"), (0.745, 0.745, 0.745))
    fold_width = float(payload.get("foldWidth", 0.36))
    page_count = src.page_count
    total = ((page_count + 3) // 4) * 4
    sheet_count = total // 4
    out = pymupdf.open()

    def add_side(left_index: int, right_index: int) -> None:
        page = out.new_page(width=sheet_w, height=sheet_h)
        if 0 <= left_index < page_count:
            _place_page(page, src, left_index, left_rect, pymupdf)
        if 0 <= right_index < page_count:
            _place_page(page, src, right_index, right_rect, pymupdf)
        if fold_width > 0:
            shape = page.new_shape()
            shape.draw_line(
                pymupdf.Point(fold_line[0], fold_line[1]),
                pymupdf.Point(fold_line[2], fold_line[3]),
            )
            shape.finish(color=fold_color, width=fold_width)
            shape.commit()

    try:
        for index in range(sheet_count):
            add_side(total - 1 - 2 * index, 2 * index)
            add_side(2 * index + 1, total - 2 - 2 * index)
        stats = {
            "pages": out.page_count,
            "sheets": sheet_count,
            "sides": out.page_count,
            "padded_pages": total,
            "source_pages": page_count,
        }
        return out, stats
    except Exception:
        out.close()
        raise


def _inspect(pymupdf, path: str, password: Optional[str]) -> Dict[str, Any]:
    doc = _open_source(pymupdf, path, password)
    try:
        page_list: List[Dict[str, Any]] = []
        for page in doc:
            page_list.append(
                {
                    "width": round(float(page.rect.width), 3),
                    "height": round(float(page.rect.height), 3),
                    "text": page.get_text("text"),
                    "images": len(page.get_images(full=True)),
                    "drawings": len(page.get_drawings()),
                }
            )
        return {"pages": doc.page_count, "page_list": page_list}
    finally:
        doc.close()


def _handle(pymupdf, payload: Dict[str, Any]) -> Dict[str, Any]:
    inspect_path = payload.get("inspect")
    if inspect_path:
        data = _inspect(pymupdf, str(inspect_path), payload.get("password"))
        return {"ok": True, "engine": "pymupdf", "inspect": data}
    mode = str(payload.get("mode", "nUp"))
    source = payload.get("source")
    target = payload.get("target")
    if not source or not target:
        raise ValueError("Не заданы пути source/target.")
    src = _open_source(pymupdf, str(source), payload.get("password"))
    out = None
    try:
        if mode == "nUp":
            out, stats = _render_n_up(pymupdf, payload, src)
        elif mode == "booklet":
            out, stats = _render_booklet(pymupdf, payload, src)
        else:
            raise ValueError(f"Неизвестный режим печатной раскладки: {mode}")
        target_path = str(target)
        target_dir = os.path.dirname(os.path.abspath(target_path))
        if target_dir:
            os.makedirs(target_dir, exist_ok=True)
        out.save(target_path, garbage=3, deflate=True)
        stats_out: Dict[str, Any] = {"ok": True, "engine": "pymupdf"}
        stats_out.update(stats)
        return stats_out
    finally:
        if out is not None:
            out.close()
        src.close()


def main() -> int:
    parser = argparse.ArgumentParser(description="Векторная печатная раскладка PDF")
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
            pymupdf = _import_pymupdf()
        except Exception as exc:
            _write_json(
                args.output,
                {
                    "ok": False,
                    "unavailable": True,
                    "engine": "pymupdf",
                    "error": f"Модуль PyMuPDF недоступен: {exc}",
                },
            )
            return 0
        version = getattr(pymupdf, "version", None)
        _write_json(
            args.output,
            {
                "ok": True,
                "available": True,
                "engine": "pymupdf",
                "version": str(version) if version else "",
            },
        )
        return 0
    try:
        pymupdf = _import_pymupdf()
    except Exception as exc:
        _write_json(
            args.output,
            {
                "ok": False,
                "unavailable": True,
                "engine": "pymupdf",
                "error": f"Модуль PyMuPDF недоступен: {exc}",
            },
        )
        return 0
    try:
        response = _handle(pymupdf, payload)
    except Exception as exc:
        _write_json(
            args.output,
            {
                "ok": False,
                "engine": "pymupdf",
                "error": str(exc) or type(exc).__name__,
            },
        )
        return 0
    _write_json(args.output, response)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
