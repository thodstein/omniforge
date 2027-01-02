#!/usr/bin/env python3
"""Синхронизация скопированных донорских материалов OmniForge.

Инструмент обслуживает только репозиторий: держит в актуальном состоянии
файлы, скопированные из локальных репозиториев-доноров (`donors/`), и
манифест `assets/donor/sync_manifest.json` с SHA-256 и размерами целевых
файлов. Рантайм приложения о донорах не знает; манифест и этот скрипт —
внутренние инструменты разработки.

Зависимости: только стандартная библиотека Python 3.11+.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterable

FORMAT = 1
TOOL = "donor_sync"
VERSION = "1.0.0"
MANIFEST_REL = "assets/donor/sync_manifest.json"
DEFAULT_SOURCE = "donors"
SOURCE_PREFIX = "donors/"
_CHUNK_SIZE = 1024 * 1024
_HEX64 = re.compile(r"^[0-9a-f]{64}$")
_HEX_COMMIT = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")

# Канонический список синхронизируемых файлов. Порядок задаёт порядок записей
# в манифесте и делает `manifest`/`update` детерминированными.
ENTRY_SPECS: tuple[dict[str, str], ...] = (
    {
        "id": "fileconverter-settings-default",
        "kind": "file",
        "target": "assets/donor/fileconverter/Settings.default.xml",
        "source": "donors/FileConverter/Application/FileConverter/Settings.default.xml",
    },
    {
        "id": "fileconverter-preset-to24fpsmp4",
        "kind": "file",
        "target": "assets/donor/fileconverter/To24fpsMp4.xml",
        "source": "donors/FileConverter/PresetSamples/To24fpsMp4.xml",
    },
    {
        "id": "fileconverter-preset-to48ksampleratewav",
        "kind": "file",
        "target": "assets/donor/fileconverter/To48kSampleRateWav.xml",
        "source": "donors/FileConverter/PresetSamples/To48kSampleRateWav.xml",
    },
    {
        "id": "fileconverter-preset-tolowbitratemp3",
        "kind": "file",
        "target": "assets/donor/fileconverter/ToLowBitrateMp3.xml",
        "source": "donors/FileConverter/PresetSamples/ToLowBitrateMp3.xml",
    },
    {
        "id": "imagetoolbox-montserrat-regular",
        "kind": "file",
        "target": "assets/fonts/Montserrat-Regular.ttf",
        "source": "donors/ImageToolbox/core/resources/src/main/res/font/montserrat_regular.ttf",
    },
    {
        "id": "imagetoolbox-montserrat-variable",
        "kind": "file",
        "target": "assets/fonts/Montserrat-Variable.ttf",
        "source": "donors/ImageToolbox/core/resources/src/main/res/font/montserrat_variable.ttf",
    },
)

# Перенесённые в код идеи доноров: справочная трассировка без копирования и
# без проверки по хешам (код развивается независимо от исходных файлов).
PORT_ENTRIES: tuple[dict[str, Any], ...] = (
    {
        "id": "fileconverter-presets",
        "donor": "FileConverter",
        "source": "donors/FileConverter/Application/FileConverter/Settings.default.xml",
        "targets": ["lib/core/content/fileconverter_presets.dart"],
        "description": "Разбор XML-пресетов File Converter и сопоставление параметров с convert.file.",
    },
    {
        "id": "fileconverter-path-helpers",
        "donor": "FileConverter",
        "source": "donors/FileConverter/Application/FileConverter/PathHelpers.cs",
        "targets": ["lib/core/content/fileconverter_presets.dart"],
        "description": "Шаблоны имён выходных файлов и пост-действия над исходником.",
    },
    {
        "id": "imagetoolbox-dhash",
        "donor": "ImageToolbox",
        "source": (
            "donors/ImageToolbox/feature/duplicate-finder/src/main/java/com/t8rin/"
            "imagetoolbox/feature/duplicate_finder/domain/helper/DHash.kt"
        ),
        "targets": ["lib/core/dedup/dhash.dart"],
        "description": "dHash 9×8 и порог похожести из ImageToolbox.",
    },
    {
        "id": "convertx-recipes",
        "donor": "ConvertX",
        "source": "donors/ConvertX/src/converters/libreoffice.ts",
        "targets": [
            "lib/core/convert/conversion_registry.dart",
            "lib/engines/office/libreoffice_engine.dart",
            "lib/engines/media/ffmpeg_arguments.dart",
        ],
        "description": "Матрица форматов, фильтры LibreOffice/FFmpeg/Pandoc/DjVu/ImageMagick.",
    },
    {
        "id": "umiocr-text-layout",
        "donor": "Umi-OCR",
        "source": "donors/Umi-OCR/UmiOCR-data/py_src/ocr/tbpu/parser_tools/gap_tree.py",
        "targets": [
            "lib/core/ocr/text_layout.dart",
            "lib/core/ocr/ocr_regions.dart",
        ],
        "description": "Режимы раскладки текста (X-Y cut/GapTree) и игнорируемые области.",
    },
)

STATE_IDENTICAL = "identical"
STATE_OUTDATED = "outdated (source changed)"
STATE_MODIFIED = "modified (target drift)"
STATE_MISSING_TARGET = "missing-target"
STATE_MISSING_SOURCE = "missing-source"
STATE_SOURCE_MISSING = "source-missing"


class DonorSyncError(Exception):
    """Ошибка инструмента синхронизации донорских материалов."""


class ManifestError(DonorSyncError):
    """Ошибка структуры/чтения манифеста или путей."""


@dataclass
class CheckRow:
    entry_id: str
    target: str
    ok: bool
    detail: str
    sha256: str | None = None
    size: int | None = None


@dataclass
class CheckOutcome:
    rows: list[CheckRow] = field(default_factory=list)

    @property
    def ok(self) -> bool:
        return all(row.ok for row in self.rows)

    @property
    def failures(self) -> list[CheckRow]:
        return [row for row in self.rows if not row.ok]


@dataclass
class StatusRow:
    entry_id: str
    state: str
    target: str
    source: str
    detail: str
    target_sha256: str | None = None
    manifest_sha256: str = ""
    source_sha256: str | None = None


@dataclass
class UpdateOutcome:
    changes: list[dict[str, Any]] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    discrepancies: list[str] = field(default_factory=list)
    manifest_changed: bool = False
    manifest_would_change: bool = False
    pending: bool = False
    dry_run: bool = False
    check_only: bool = False
    entries_total: int = 0
    exit_code: int = 0


@dataclass
class VerifyOutcome:
    ok: bool
    errors: int
    warnings: int
    lines: list[str] = field(default_factory=list)


def manifest_path(root: os.PathLike[str] | str) -> Path:
    """Путь к манифесту относительно корня репозитория."""
    return Path(root) / MANIFEST_REL


def validate_relative_path(value: Any, field_name: str) -> str:
    """Проверяет, что путь относительный, POSIX-подобный и без выхода вверх."""
    if not isinstance(value, str) or not value:
        raise ManifestError(f"{field_name}: ожидается непустая строка пути")
    if "\x00" in value:
        raise ManifestError(f"{field_name}: нулевой байт в пути запрещён")
    if "\\" in value:
        raise ManifestError(f"{field_name}: обратные слэши запрещены ({value!r})")
    if ":" in value:
        raise ManifestError(f"{field_name}: абсолютные пути и буквы диска запрещены ({value!r})")
    if value.startswith("/"):
        raise ManifestError(f"{field_name}: абсолютный путь запрещён ({value!r})")
    parts = value.split("/")
    if any(part in ("", ".", "..") for part in parts):
        raise ManifestError(f"{field_name}: недопустимый сегмент пути ({value!r})")
    return value


def safe_join(base: Path, relative: str, field_name: str = "path") -> Path:
    """Безопасно присоединяет относительный путь к каталогу и не выпускает наружу."""
    validate_relative_path(relative, field_name)
    base_resolved = base.resolve()
    candidate = (base_resolved / relative).resolve()
    try:
        candidate.relative_to(base_resolved)
    except ValueError as exc:
        raise ManifestError(
            f"{field_name}: путь выходит за пределы каталога ({relative!r})"
        ) from exc
    return candidate


def file_digest(path: Path) -> tuple[str, int]:
    """Возвращает (sha256 hex, размер в байтах) файла."""
    digest = hashlib.sha256()
    size = 0
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(_CHUNK_SIZE)
            if not chunk:
                break
            digest.update(chunk)
            size += len(chunk)
    return digest.hexdigest(), size


def _atomic_write_bytes(path: Path, data: bytes, mode_from: Path | None = None) -> None:
    """Атомарно пишет байты: временный файл в том же каталоге + os.replace."""
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent)
    )
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        if mode_from is not None and mode_from.is_file():
            shutil.copymode(mode_from, tmp_path)
        os.replace(tmp_path, path)
    except BaseException:
        try:
            tmp_path.unlink()
        except FileNotFoundError:
            pass
        raise


def _resolve_root(root: os.PathLike[str] | str) -> Path:
    root_path = Path(root)
    if not root_path.is_dir():
        raise DonorSyncError(f"корень репозитория не найден: {root_path}")
    return root_path.resolve()


def _resolve_source_root(root_path: Path, source_root: os.PathLike[str] | str | None) -> Path:
    if source_root is None:
        return (root_path / DEFAULT_SOURCE).resolve()
    candidate = Path(source_root)
    if not candidate.is_absolute():
        candidate = root_path / candidate
    return candidate.resolve()


def _source_path(source_root: Path, source_rel: str) -> Path:
    validate_relative_path(source_rel, "source")
    if not source_rel.startswith(SOURCE_PREFIX):
        raise ManifestError(
            f"source: путь должен начинаться с '{SOURCE_PREFIX}': {source_rel!r}"
        )
    inner = source_rel[len(SOURCE_PREFIX) :]
    return safe_join(source_root, inner, "source")


def _read_git_commit(repo_dir: Path) -> str | None:
    """Читает SHA коммита HEAD из файлов .git без запуска внешних процессов."""
    git_path = repo_dir / ".git"
    if git_path.is_dir():
        git_dir = git_path
    elif git_path.is_file():
        try:
            marker = git_path.read_text(encoding="utf-8", errors="replace").strip()
        except OSError:
            return None
        if not marker.startswith("gitdir:"):
            return None
        target = marker[len("gitdir:") :].strip()
        if not target:
            return None
        git_dir = Path(target)
        if not git_dir.is_absolute():
            git_dir = (repo_dir / git_dir).resolve()
    else:
        return None
    head_file = git_dir / "HEAD"
    if not head_file.is_file():
        return None
    try:
        head = head_file.read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        return None
    commit: str | None = None
    if head.startswith("ref:"):
        ref = head[len("ref:") :].strip()
        if not ref:
            return None
        ref_file = git_dir / ref
        if ref_file.is_file():
            try:
                commit = ref_file.read_text(encoding="utf-8", errors="replace").strip()
            except OSError:
                return None
        else:
            packed = git_dir / "packed-refs"
            if packed.is_file():
                try:
                    packed_text = packed.read_text(encoding="utf-8", errors="replace")
                except OSError:
                    return None
                for line in packed_text.splitlines():
                    stripped = line.strip()
                    if not stripped or stripped.startswith("#") or stripped.startswith("^"):
                        continue
                    parts = stripped.split()
                    if len(parts) >= 2 and parts[1] == ref:
                        commit = parts[0]
                        break
    elif _HEX_COMMIT.match(head):
        commit = head
    if commit is None or not _HEX_COMMIT.match(commit):
        return None
    return commit


def _source_commit_for(source_root: Path, source_rel: str) -> str | None:
    try:
        validate_relative_path(source_rel, "source")
    except ManifestError:
        return None
    if not source_rel.startswith(SOURCE_PREFIX):
        return None
    inner = source_rel[len(SOURCE_PREFIX) :]
    donor_name = inner.split("/", 1)[0]
    donor_dir = source_root / donor_name
    if not donor_dir.is_dir():
        return None
    return _read_git_commit(donor_dir)


def validate_manifest(manifest: Any) -> dict[str, Any]:
    """Проверяет схему манифеста и безопасность путей, возвращает словарь."""
    if not isinstance(manifest, dict):
        raise ManifestError("манифест должен быть JSON-объектом")
    if manifest.get("format") != FORMAT or isinstance(manifest.get("format"), bool):
        raise ManifestError(f"неподдерживаемый format манифеста: {manifest.get('format')!r}")
    if manifest.get("tool") != TOOL:
        raise ManifestError(f"неожиданный tool манифеста: {manifest.get('tool')!r}")
    version = manifest.get("version")
    if not isinstance(version, str) or not version.strip():
        raise ManifestError("в манифесте отсутствует version")
    entries = manifest.get("entries")
    if not isinstance(entries, list) or not entries:
        raise ManifestError("в манифесте отсутствует непустой список entries")
    seen_ids: set[str] = set()
    for index, entry in enumerate(entries):
        prefix = f"entries[{index}]"
        if not isinstance(entry, dict):
            raise ManifestError(f"{prefix}: ожидается объект")
        entry_id = entry.get("id")
        if not isinstance(entry_id, str) or not entry_id.strip():
            raise ManifestError(f"{prefix}: ожидается непустой id")
        if entry_id in seen_ids:
            raise ManifestError(f"{prefix}: повторяющийся id {entry_id!r}")
        seen_ids.add(entry_id)
        kind = entry.get("kind")
        if not isinstance(kind, str) or not kind.strip():
            raise ManifestError(f"{prefix}: ожидается непустой kind")
        validate_relative_path(entry.get("target"), f"{prefix}.target")
        source = validate_relative_path(entry.get("source"), f"{prefix}.source")
        if not source.startswith(SOURCE_PREFIX):
            raise ManifestError(
                f"{prefix}.source: путь должен начинаться с '{SOURCE_PREFIX}': {source!r}"
            )
        sha256 = entry.get("sha256")
        if not isinstance(sha256, str) or not _HEX64.match(sha256):
            raise ManifestError(f"{prefix}.sha256: ожидается sha256 в нижнем регистре (64 hex)")
        size = entry.get("size")
        if isinstance(size, bool) or not isinstance(size, int) or size < 0:
            raise ManifestError(f"{prefix}.size: ожидается целое неотрицательное число")
        if "source_commit" in entry:
            commit = entry["source_commit"]
            if not isinstance(commit, str) or not _HEX_COMMIT.match(commit):
                raise ManifestError(
                    f"{prefix}.source_commit: ожидается git-хеш (40/64 hex в нижнем регистре)"
                )
    ports = manifest.get("ports")
    if ports is not None:
        if not isinstance(ports, list):
            raise ManifestError("ports: ожидается список")
        seen_ports: set[str] = set()
        for index, port in enumerate(ports):
            prefix = f"ports[{index}]"
            if not isinstance(port, dict):
                raise ManifestError(f"{prefix}: ожидается объект")
            port_id = port.get("id")
            if not isinstance(port_id, str) or not port_id.strip():
                raise ManifestError(f"{prefix}: ожидается непустой id")
            if port_id in seen_ports:
                raise ManifestError(f"{prefix}: повторяющийся id {port_id!r}")
            seen_ports.add(port_id)
            donor = port.get("donor")
            if not isinstance(donor, str) or not donor.strip():
                raise ManifestError(f"{prefix}.donor: ожидается непустая строка")
            source = validate_relative_path(port.get("source"), f"{prefix}.source")
            if not source.startswith(SOURCE_PREFIX):
                raise ManifestError(
                    f"{prefix}.source: путь должен начинаться с '{SOURCE_PREFIX}': {source!r}"
                )
            targets = port.get("targets")
            if not isinstance(targets, list) or not targets:
                raise ManifestError(f"{prefix}.targets: ожидается непустой список путей")
            for target_index, target in enumerate(targets):
                validate_relative_path(target, f"{prefix}.targets[{target_index}]")
            description = port.get("description")
            if not isinstance(description, str) or not description.strip():
                raise ManifestError(f"{prefix}.description: ожидается непустое описание")
    return manifest


def serialize_manifest(manifest: dict[str, Any]) -> str:
    """Детерминированная сериализация: sort_keys, indent=2, UTF-8, trailing newline."""
    return json.dumps(manifest, ensure_ascii=False, sort_keys=True, indent=2) + "\n"


def load_manifest(root: os.PathLike[str] | str) -> dict[str, Any]:
    """Загружает и валидирует манифест; при отсутствии/повреждении — ManifestError."""
    root_path = Path(root)
    path = manifest_path(root_path)
    if not path.is_file():
        raise ManifestError(f"манифест не найден: {MANIFEST_REL} (корень: {root_path})")
    try:
        raw = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        raise ManifestError(f"не удалось прочитать манифест {MANIFEST_REL}: {exc}") from exc
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise ManifestError(f"некорректный JSON в {MANIFEST_REL}: {exc}") from exc
    return validate_manifest(data)


def write_manifest(root: os.PathLike[str] | str, manifest: dict[str, Any]) -> bool:
    """Пишет манифест атомарно, только если байты изменились. Возвращает факт записи."""
    validate_manifest(manifest)
    path = manifest_path(root)
    data = serialize_manifest(manifest).encode("utf-8")
    if path.is_file():
        try:
            existing = path.read_bytes()
        except OSError as exc:
            raise DonorSyncError(f"не удалось прочитать манифест {MANIFEST_REL}: {exc}") from exc
        if existing == data:
            return False
    _atomic_write_bytes(path, data, mode_from=path if path.is_file() else None)
    return True


def build_manifest(
    root: os.PathLike[str] | str,
    source_root: os.PathLike[str] | str | None = None,
) -> dict[str, Any]:
    """Строит манифест по текущим target-файлам (target не изменяются)."""
    root_path = _resolve_root(root)
    source_path = _resolve_source_root(root_path, source_root)
    entries: list[dict[str, Any]] = []
    for spec in ENTRY_SPECS:
        target_path = safe_join(root_path, spec["target"], "target")
        if not target_path.is_file():
            raise DonorSyncError(
                f"target не найден для записи {spec['id']}: {spec['target']}"
            )
        sha256, size = file_digest(target_path)
        entry: dict[str, Any] = {
            "id": spec["id"],
            "kind": spec["kind"],
            "target": spec["target"],
            "source": spec["source"],
            "sha256": sha256,
            "size": size,
        }
        commit = _source_commit_for(source_path, spec["source"])
        if commit is not None:
            entry["source_commit"] = commit
        entries.append(entry)
    manifest: dict[str, Any] = {
        "format": FORMAT,
        "tool": TOOL,
        "version": VERSION,
        "entries": entries,
        "ports": [dict(port, targets=list(port["targets"])) for port in PORT_ENTRIES],
    }
    return validate_manifest(manifest)


def _check_manifest_entries(root_path: Path, manifest: dict[str, Any]) -> list[CheckRow]:
    rows: list[CheckRow] = []
    for entry in manifest["entries"]:
        target_path = safe_join(root_path, entry["target"], "target")
        if not target_path.is_file():
            rows.append(
                CheckRow(entry["id"], entry["target"], False, "target не найден")
            )
            continue
        sha256, size = file_digest(target_path)
        if sha256 == entry["sha256"] and size == entry["size"]:
            rows.append(
                CheckRow(
                    entry["id"],
                    entry["target"],
                    True,
                    f"sha256 {sha256[:16]}…, {size} Б",
                    sha256,
                    size,
                )
            )
        else:
            rows.append(
                CheckRow(
                    entry["id"],
                    entry["target"],
                    False,
                    (
                        f"sha256 {sha256[:16]}…/{size} Б ≠ манифест "
                        f"{entry['sha256'][:16]}…/{entry['size']} Б"
                    ),
                    sha256,
                    size,
                )
            )
    return rows


def check(root: os.PathLike[str] | str) -> CheckOutcome:
    """Проверяет целостность target-файлов по манифесту (доноры не нужны)."""
    root_path = _resolve_root(root)
    manifest = load_manifest(root_path)
    return CheckOutcome(_check_manifest_entries(root_path, manifest))


def status(
    root: os.PathLike[str] | str,
    source_root: os.PathLike[str] | str | None = None,
) -> list[StatusRow]:
    """Сравнивает target ↔ манифест ↔ источник; возвращает статус по записям."""
    root_path = _resolve_root(root)
    manifest = load_manifest(root_path)
    source_path = _resolve_source_root(root_path, source_root)
    source_available = source_path.is_dir()
    rows: list[StatusRow] = []
    for entry in manifest["entries"]:
        target_path = safe_join(root_path, entry["target"], "target")
        source_file = (
            _source_path(source_path, entry["source"])
            if source_available
            else None
        )
        manifest_sha = entry["sha256"]
        if not target_path.is_file():
            rows.append(
                StatusRow(
                    entry_id=entry["id"],
                    state=STATE_MISSING_TARGET,
                    target=entry["target"],
                    source=entry["source"],
                    detail="target не найден",
                    manifest_sha256=manifest_sha,
                )
            )
            continue
        target_sha, target_size = file_digest(target_path)
        if target_sha != manifest_sha or target_size != entry["size"]:
            detail = (
                f"target {target_sha[:12]}…/{target_size} Б ≠ манифест "
                f"{manifest_sha[:12]}…/{entry['size']} Б"
            )
            if source_file is not None and source_file.is_file():
                source_sha, source_size = file_digest(source_file)
                if (source_sha, source_size) == (target_sha, target_size):
                    detail += "; target совпадает с источником — устарел манифест"
            rows.append(
                StatusRow(
                    entry_id=entry["id"],
                    state=STATE_MODIFIED,
                    target=entry["target"],
                    source=entry["source"],
                    detail=detail,
                    target_sha256=target_sha,
                    manifest_sha256=manifest_sha,
                )
            )
            continue
        if not source_available or source_file is None:
            rows.append(
                StatusRow(
                    entry_id=entry["id"],
                    state=STATE_SOURCE_MISSING,
                    target=entry["target"],
                    source=entry["source"],
                    detail="каталог источников недоступен — проверена только целостность по манифесту",
                    target_sha256=target_sha,
                    manifest_sha256=manifest_sha,
                )
            )
            continue
        if not source_file.is_file():
            rows.append(
                StatusRow(
                    entry_id=entry["id"],
                    state=STATE_MISSING_SOURCE,
                    target=entry["target"],
                    source=entry["source"],
                    detail="файл источника отсутствует",
                    target_sha256=target_sha,
                    manifest_sha256=manifest_sha,
                )
            )
            continue
        source_sha, source_size = file_digest(source_file)
        if (source_sha, source_size) == (target_sha, target_size):
            rows.append(
                StatusRow(
                    entry_id=entry["id"],
                    state=STATE_IDENTICAL,
                    target=entry["target"],
                    source=entry["source"],
                    detail="target, манифест и источник совпадают",
                    target_sha256=target_sha,
                    manifest_sha256=manifest_sha,
                    source_sha256=source_sha,
                )
            )
        else:
            rows.append(
                StatusRow(
                    entry_id=entry["id"],
                    state=STATE_OUTDATED,
                    target=entry["target"],
                    source=entry["source"],
                    detail=(
                        f"источник {source_sha[:12]}…/{source_size} Б ≠ target "
                        f"{target_sha[:12]}…/{target_size} Б"
                    ),
                    target_sha256=target_sha,
                    manifest_sha256=manifest_sha,
                    source_sha256=source_sha,
                )
            )
    return rows


def update(
    root: os.PathLike[str] | str,
    source_root: os.PathLike[str] | str | None = None,
    *,
    dry_run: bool = False,
    check_only: bool = False,
) -> UpdateOutcome:
    """Копирует изменившиеся источники в target и обновляет манифест.

    Повторный запуск без изменений ничего не пишет. При `check_only` любые
    требуемые изменения дают exit_code=1 и не применяются. При `dry_run`
    изменения только перечисляются.
    """
    root_path = _resolve_root(root)
    source_path = _resolve_source_root(root_path, source_root)
    manifest_file = manifest_path(root_path)
    manifest_exists = manifest_file.is_file()
    if manifest_exists:
        manifest = load_manifest(root_path)
        base_entries: list[dict[str, Any]] = [dict(entry) for entry in manifest["entries"]]
        old_manifest_bytes: bytes | None = manifest_file.read_bytes()
    else:
        manifest = {
            "format": FORMAT,
            "tool": TOOL,
            "version": VERSION,
            "entries": [],
            "ports": [dict(port, targets=list(port["targets"])) for port in PORT_ENTRIES],
        }
        base_entries = [dict(spec) for spec in ENTRY_SPECS]
        old_manifest_bytes = None
    outcome = UpdateOutcome(dry_run=dry_run, check_only=check_only)
    new_entries: list[dict[str, Any]] = []
    for raw_entry in base_entries:
        entry = dict(raw_entry)
        entry_id = entry.get("id")
        if not isinstance(entry_id, str) or not entry_id:
            raise ManifestError("entries: отсутствует id")
        target_rel = entry.get("target")
        source_rel = entry.get("source")
        target_path = safe_join(root_path, target_rel, "target")
        source_file = _source_path(source_path, source_rel)
        fresh_entry = "sha256" not in entry or "size" not in entry
        source_exists = source_file.is_file()
        target_exists = target_path.is_file()
        if source_exists:
            try:
                source_bytes = source_file.read_bytes()
            except OSError as exc:
                raise DonorSyncError(f"не удалось прочитать источник {source_rel}: {exc}") from exc
            source_sha = hashlib.sha256(source_bytes).hexdigest()
            source_size = len(source_bytes)
            target_bytes: bytes | None = None
            if target_exists:
                try:
                    target_bytes = target_path.read_bytes()
                except OSError as exc:
                    raise DonorSyncError(
                        f"не удалось прочитать target {target_rel}: {exc}"
                    ) from exc
            need_copy = target_bytes != source_bytes
            if need_copy:
                action = "update" if target_exists else "create"
                old_sha: str | None = None
                if target_bytes is not None:
                    old_sha = hashlib.sha256(target_bytes).hexdigest()
                outcome.changes.append(
                    {
                        "id": entry_id,
                        "action": action,
                        "target": target_rel,
                        "source": source_rel,
                        "old_sha256": old_sha,
                        "new_sha256": source_sha,
                        "new_size": source_size,
                    }
                )
                if not dry_run and not check_only:
                    _atomic_write_bytes(
                        target_path,
                        source_bytes,
                        mode_from=target_path if target_exists else source_file,
                    )
                entry["sha256"] = source_sha
                entry["size"] = source_size
                commit = _source_commit_for(source_path, source_rel)
                if commit is not None:
                    entry["source_commit"] = commit
                else:
                    entry.pop("source_commit", None)
            else:
                entry["sha256"] = source_sha
                entry["size"] = source_size
                if fresh_entry:
                    commit = _source_commit_for(source_path, source_rel)
                    if commit is not None:
                        entry["source_commit"] = commit
                    else:
                        entry.pop("source_commit", None)
            new_entries.append(entry)
        else:
            if target_exists:
                target_sha, target_size = file_digest(target_path)
                warning = (
                    f"{entry_id}: источник недоступен ({source_rel}) — "
                    "target оставлен без изменений"
                )
                if fresh_entry:
                    entry["sha256"] = target_sha
                    entry["size"] = target_size
                elif (
                    target_sha != entry["sha256"] or target_size != entry["size"]
                ):
                    warning += (
                        f"; при этом target отличается от манифеста "
                        f"({target_sha[:12]}…/{target_size} Б ≠ "
                        f"{entry['sha256'][:12]}…/{entry['size']} Б)"
                    )
                    outcome.discrepancies.append(
                        f"{entry_id}: target отличается от манифеста, "
                        f"источник недоступен ({source_rel})"
                    )
                outcome.warnings.append(warning)
                new_entries.append(entry)
            else:
                if manifest_exists:
                    outcome.warnings.append(
                        f"{entry_id}: нет ни источника ({source_rel}), ни target "
                        f"({target_rel}) — запись сохранена без изменений"
                    )
                    outcome.discrepancies.append(
                        f"{entry_id}: target отсутствует ({target_rel}), "
                        f"источник недоступен ({source_rel})"
                    )
                    new_entries.append(entry)
                else:
                    outcome.warnings.append(
                        f"{entry_id}: нет ни источника ({source_rel}), ни target "
                        f"({target_rel}) — запись пропущена"
                    )
    manifest_out = dict(manifest)
    manifest_out["entries"] = new_entries
    validate_manifest(manifest_out)
    new_manifest_bytes = serialize_manifest(manifest_out).encode("utf-8")
    outcome.manifest_would_change = old_manifest_bytes != new_manifest_bytes
    outcome.pending = bool(outcome.changes) or outcome.manifest_would_change
    outcome.entries_total = len(new_entries)
    if outcome.manifest_would_change and not dry_run and not check_only:
        _atomic_write_bytes(
            manifest_file,
            new_manifest_bytes,
            mode_from=manifest_file if manifest_exists else None,
        )
        outcome.manifest_changed = True
    has_discrepancies = outcome.pending or bool(outcome.discrepancies)
    if check_only and has_discrepancies:
        outcome.exit_code = 1
    else:
        outcome.exit_code = 0
    return outcome


def verify(
    root: os.PathLike[str] | str,
    source_root: os.PathLike[str] | str | None = None,
) -> VerifyOutcome:
    """Алиас check + сверка с источником, если каталог доноров доступен."""
    root_path = _resolve_root(root)
    manifest = load_manifest(root_path)
    source_path = _resolve_source_root(root_path, source_root)
    lines: list[str] = []
    errors = 0
    warnings = 0
    for row in _check_manifest_entries(root_path, manifest):
        if row.ok:
            lines.append(f"[OK]   {row.entry_id}: {row.target} ({row.detail})")
        else:
            errors += 1
            lines.append(f"[FAIL] {row.entry_id}: {row.target} — {row.detail}")
    if not source_path.is_dir():
        lines.append(
            f"Источник недоступен ({source_path}) — сверка с донорами пропущена, "
            "проверена только целостность по манифесту."
        )
        return VerifyOutcome(errors == 0, errors, warnings, lines)
    for entry in manifest["entries"]:
        source_file = _source_path(source_path, entry["source"])
        if not source_file.is_file():
            warnings += 1
            lines.append(
                f"[WARN] {entry['id']}: файл источника отсутствует — {entry['source']}"
            )
            continue
        target_path = safe_join(root_path, entry["target"], "target")
        if not target_path.is_file():
            continue
        source_sha, source_size = file_digest(source_file)
        target_sha, target_size = file_digest(target_path)
        if (source_sha, source_size) == (target_sha, target_size):
            lines.append(f"[OK]   {entry['id']}: источник совпадает с target")
        else:
            errors += 1
            lines.append(
                f"[FAIL] {entry['id']}: источник отличается от target "
                f"(source {source_sha[:12]}…/{source_size} Б ≠ target "
                f"{target_sha[:12]}…/{target_size} Б) — требуется update"
            )
    return VerifyOutcome(errors == 0, errors, warnings, lines)


def _source_consistency_warnings(
    root_path: Path, manifest: dict[str, Any], source_root: Path
) -> list[str]:
    warnings: list[str] = []
    if not source_root.is_dir():
        warnings.append(
            f"каталог источников недоступен ({source_root}) — source_commit не записан"
        )
        return warnings
    for entry in manifest["entries"]:
        source_file = _source_path(source_root, entry["source"])
        target_path = safe_join(root_path, entry["target"], "target")
        if not source_file.is_file():
            warnings.append(f"{entry['id']}: файл источника отсутствует — {entry['source']}")
            continue
        if not target_path.is_file():
            warnings.append(f"{entry['id']}: target отсутствует — {entry['target']}")
            continue
        source_sha, source_size = file_digest(source_file)
        target_sha, target_size = file_digest(target_path)
        if (source_sha, source_size) != (target_sha, target_size):
            warnings.append(
                f"{entry['id']}: источник отличается от target — запустите update"
            )
    return warnings


def _out(message: str = "") -> None:
    print(message, file=sys.stdout)


def _err(message: str) -> None:
    print(message, file=sys.stderr)


def _cmd_check(args: argparse.Namespace) -> int:
    outcome = check(args.root)
    for row in outcome.rows:
        if row.ok:
            _out(f"[OK]   {row.entry_id}: {row.target} ({row.detail})")
        else:
            _out(f"[FAIL] {row.entry_id}: {row.target} — {row.detail}")
    failures = outcome.failures
    if failures:
        _out(
            f"Проверка не пройдена: {len(failures)} из {len(outcome.rows)} записей."
        )
        return 1
    _out(f"Проверка пройдена: {len(outcome.rows)} записей.")
    return 0


def _cmd_status(args: argparse.Namespace) -> int:
    rows = status(args.root, args.source)
    counts: dict[str, int] = {}
    for row in rows:
        counts[row.state] = counts.get(row.state, 0) + 1
        _out(f"[{row.state}] {row.entry_id}: {row.target} — {row.detail}")
    summary = ", ".join(
        f"{state}: {count}" for state, count in sorted(counts.items())
    )
    _out(f"Итого: {summary}.")
    return 0


def _cmd_update(args: argparse.Namespace) -> int:
    outcome = update(
        args.root,
        args.source,
        dry_run=args.dry_run,
        check_only=args.check,
    )
    for warning in outcome.warnings:
        _err(f"Предупреждение: {warning}")
    for change in outcome.changes:
        if args.check:
            prefix = "[проверка] требуется"
        elif args.dry_run:
            prefix = "[dry-run] будет"
        else:
            prefix = "выполнено:"
        action = "создать" if change["action"] == "create" else "обновить"
        old_sha = change["old_sha256"]
        old_label = old_sha[:12] + "…" if isinstance(old_sha, str) else "—"
        _out(
            f"{prefix} {action}: {change['target']} "
            f"(sha256 {old_label} → {change['new_sha256'][:12]}…, "
            f"{change['new_size']} Б)"
        )
    if outcome.manifest_would_change:
        if args.check:
            _out(
                f"[проверка] требуется обновить манифест: {MANIFEST_REL}"
            )
        elif args.dry_run:
            _out(f"[dry-run] будет обновлён манифест: {MANIFEST_REL}")
        else:
            _out(f"манифест обновлён: {MANIFEST_REL}")
    else:
        _out(f"манифест без изменений: {MANIFEST_REL}")
    if args.check:
        for discrepancy in outcome.discrepancies:
            _out(f"[проверка] расхождение: {discrepancy}")
        if outcome.pending or outcome.discrepancies:
            _out(
                f"Обнаружены расхождения: изменений файлов {len(outcome.changes)}, "
                f"манифест {'требует обновления' if outcome.manifest_would_change else 'актуален'}, "
                f"неустранимых расхождений {len(outcome.discrepancies)}. "
                "Ничего не изменено (--check)."
            )
        else:
            _out(f"Расхождений нет: записей {outcome.entries_total}.")
    elif args.dry_run:
        _out(
            f"Изменений: {len(outcome.changes)} "
            f"(dry-run, ничего не записано; записей {outcome.entries_total})."
        )
    else:
        _out(
            f"Изменений: {len(outcome.changes)} "
            f"(записей {outcome.entries_total}, предупреждений {len(outcome.warnings)})."
        )
    return outcome.exit_code


def _cmd_verify(args: argparse.Namespace) -> int:
    outcome = verify(args.root, args.source)
    for line in outcome.lines:
        _out(line)
    if outcome.ok:
        _out(
            f"Проверка и сверка с источником пройдены "
            f"(предупреждений: {outcome.warnings})."
        )
    else:
        _out(
            f"Проверка не пройдена: ошибок {outcome.errors}, "
            f"предупреждений {outcome.warnings}."
        )
    return 0 if outcome.ok else 1


def _cmd_manifest(args: argparse.Namespace) -> int:
    root_path = _resolve_root(args.root)
    source_path = _resolve_source_root(root_path, args.source)
    manifest = build_manifest(root_path, source_path)
    warnings = _source_consistency_warnings(root_path, manifest, source_path)
    for warning in warnings:
        _err(f"Предупреждение: {warning}")
    changed = write_manifest(root_path, manifest)
    state = "обновлён" if changed else "без изменений"
    _out(
        f"Манифест: {MANIFEST_REL} (записей: {len(manifest['entries'])}, "
        f"портов: {len(manifest.get('ports', []))}) — {state}."
    )
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="donor_sync.py",
        description=(
            "Синхронизация донорских материалов OmniForge: манифест SHA-256, "
            "проверка целостности, обновление из donors/."
        ),
    )
    parser.add_argument(
        "--version",
        action="version",
        version=f"%(prog)s {VERSION}",
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    root_help = "корень репозитория (по умолчанию текущий каталог)"
    source_help = "каталог доноров (по умолчанию donors относительно корня)"

    check_parser = subparsers.add_parser(
        "check", help="проверить target-файлы по манифесту (доноры не нужны)"
    )
    check_parser.add_argument("--root", default=".", help=root_help)
    check_parser.set_defaults(handler=_cmd_check)

    status_parser = subparsers.add_parser(
        "status", help="сравнить target ↔ манифест ↔ источник (информационно)"
    )
    status_parser.add_argument("--root", default=".", help=root_help)
    status_parser.add_argument("--source", default=DEFAULT_SOURCE, help=source_help)
    status_parser.set_defaults(handler=_cmd_status)

    update_parser = subparsers.add_parser(
        "update", help="обновить target-файлы и манифест из источников"
    )
    update_parser.add_argument("--root", default=".", help=root_help)
    update_parser.add_argument("--source", default=DEFAULT_SOURCE, help=source_help)
    update_parser.add_argument(
        "--dry-run",
        action="store_true",
        help="показать будущие изменения, ничего не записывая",
    )
    update_parser.add_argument(
        "--check",
        action="store_true",
        help="только проверить наличие расхождений (exit 1) и ничего не менять",
    )
    update_parser.set_defaults(handler=_cmd_update)

    verify_parser = subparsers.add_parser(
        "verify", help="check + сверка с источником, если доноры доступны"
    )
    verify_parser.add_argument("--root", default=".", help=root_help)
    verify_parser.add_argument("--source", default=DEFAULT_SOURCE, help=source_help)
    verify_parser.set_defaults(handler=_cmd_verify)

    manifest_parser = subparsers.add_parser(
        "manifest",
        help="сгенерировать/обновить манифест по текущим target-файлам (target не меняются)",
    )
    manifest_parser.add_argument("--root", default=".", help=root_help)
    manifest_parser.add_argument("--source", default=DEFAULT_SOURCE, help=source_help)
    manifest_parser.set_defaults(handler=_cmd_manifest)

    return parser


def main(argv: Iterable[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(list(argv) if argv is not None else None)
    try:
        return int(args.handler(args))
    except DonorSyncError as exc:
        _err(f"Ошибка: {exc}")
        return 1


if __name__ == "__main__":
    for _stream in (sys.stdout, sys.stderr):
        reconfigure = getattr(_stream, "reconfigure", None)
        if reconfigure is not None:
            try:
                reconfigure(encoding="utf-8", errors="backslashreplace")
            except (OSError, ValueError):
                pass
    sys.exit(main())
