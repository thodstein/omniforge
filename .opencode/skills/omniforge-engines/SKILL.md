---
name: "OmniForge engines and sidecars"
description: "Движки OmniForge: манифест движков/моделей, скрипты fetch_engines/fetch_android_models, engines.lock.json, адаптеры ProcessingEngineAdapter, ProcessRunner, проекты-доноры"
---

# Движки OmniForge и sidecar-обвязка

## Манифест (Windows x64 → `engines/`, модели → `models/`)

| Компонент            | Бинарник/файл                           | Актуальный источник (2026-12-26)                                                                           | Примечание                                                                      |
| -------------------- | --------------------------------------- | ---------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------- |
| 7-Zip CLI            | `7z.exe` + `7z.dll`                     | `https://www.7-zip.org/a/7z2606-x64.exe` (26.06; bootstrap `7zr.exe`)                                      | RAR/ZSTD только чтение; нужен для распаковки `.7z` (ImageMagick, RapidOCR-json) |
| MuPDF                | `mutool.exe` (+ dll)                    | `https://casper.mupdf.com/downloads/archive/mupdf-1.28.5-windows.zip`                                      | 1.24.4 из `FETCH_SCRIPTS.md` — 404                                              |
| QPDF                 | `qpdf.exe` + dll                        | GitHub `qpdf/qpdf` latest `*-msvc64.zip` (12.4.4)                                                          | `bin/*` из архива                                                               |
| FFmpeg/FFprobe       | `ffmpeg.exe`, `ffprobe.exe`             | `BtbN/FFmpeg-Builds` latest `ffmpeg-master-latest-win64-gpl.zip`                                           | gpl-сборка; H.266/VVC: `libvvenc` + декодер `vvc`                               |
| ImageMagick          | `magick.exe` + Portable                 | GitHub `ImageMagick/ImageMagick` latest `ImageMagick-*-portable-Q16-x64.7z` (7.1.2-39)                     | Только `.7z`, распаковка `7za.exe`                                              |
| Pandoc               | `pandoc.exe`                            | GitHub `jgm/pandoc` latest `*windows-x86_64.zip` (3.15)                                                    |                                                                                 |
| DjVuLibre            | `ddjvu.exe` + dll                       | `https://downloads.sourceforge.net/project/djvu/DjVuLibre_Windows/3.5.27/djvulibre-win64-3.5.27.zip`       | может быть медленно                                                             |
| RapidOCR-json        | `RapidOCR-json.exe` + `onnxruntime.dll` | GitHub `hiroi-sora/RapidOCR-json` v0.2.0 `RapidOCR-json_v0.2.0.7z`                                         | только `.7z`; zip v0.2.0 — 404                                                  |
| whisper.cpp          | `whisper-cli.exe` + dll                 | GitHub `ggml-org/whisper.cpp` (или `ggerganov/whisper.cpp`) latest `*bin-x64.zip` (b5907)                  |                                                                                 |
| Whisper-модель       | `models/whisper/ggml-small-q5_1.bin`    | `https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin`                            | 190 085 487 байт; зеркало `hf-mirror.com`                                       |
| ONNX-модели PP-OCRv4 | `models/*.onnx`                         | `https://huggingface.co/SWHL/RapidOCR` (PP-OCRv4), `ph99/rapidocr-ppocrv4-mobile`, `ml-resources/RapidOCR` | `monomers/RapidOCR` — 401; точные имена/словари уточнять у RapidOCR-json        |

- Точные URL, размеры и SHA-256 фиксируются в `scripts/engines.lock.json` (режим `-UpdateLock`). Для FFmpeg,
  QPDF, ImageMagick, Pandoc и whisper.cpp используются immutable-URL конкретных релизов/autobuild (не `latest`):
  изменяемый `latest` ломает сверку SHA-256 на свежей установке/CI.
- 7-Zip 26.06: создание ZIP/7Z/TAR/GZ/BZ2/XZ, чтение RAR/RAR5 и ZSTD (`.zst`/`.zstd`/`.tar.zst`/`.tzst`);
  создание RAR/ZSTD официальным 7-Zip не поддерживается (понятная ошибка).
- FFmpeg (сборка BtbN): `h266.mp4`/`h266.mkv` кодируются `libvvenc` (`-pix_fmt yuv420p10le`, пресеты
  faster/fast/medium/slow/slower или 0..4, качество через `-qp` 0..63 — `-crf` не используется).
- `scripts/fetch_engines.ps1` (PowerShell 5.1-совместимый, UTF-8 с BOM): ретраи, резервные зеркала, проверка SHA-256,
  smoke-тесты (`-SkipSmokeTest`), опции `-Force`, `-UpdateLock`, `-Proxy`.
- `scripts/fetch_android_models.sh`: копирует/скачивает ONNX-модели в `android/app/src/main/assets/models/`, формирует
  `manifest.json` и `models.sha256` (`--reuse-local`, `--update-lock`, `--force`, `--with-opencv`, `--with-whisper`).
- Дефект исходных скриптов из `FETCH_SCRIPTS.md`: `ConvertFrom-Json -AsHashtable` недоступен в PowerShell 5.1; скрипт
  переписан на совместимый разбор JSON.

## Доноры (`donors/`, git-ignored)

`scripts/fetch_donors.ps1` / `.sh` — shallow clone 9 репозиториев: `T8RIN/ImageToolbox`,
`Stirling-Tools/Stirling-PDF`, `hiroi-sora/Umi-OCR`, `wangzhishou/OneBox`, `DailenG/Thumbwright`,
`Tichau/FileConverter`, `snapotter-hq/SnapOtter`, `VERT-sh/VERT`, `C4illin/ConvertX`.
Что брать: ImageToolbox — сжатие до веса/EXIF/UX; Stirling-PDF — PDF-операции; Umi-OCR — протокол RapidOCR-json и
Searchable PDF; OneBox — Android ONNX; FileConverter — пакетные пресеты; SnapOtter — граф пайплайнов; VERT/ConvertX —
матрица форматов и CLI-маппинг.

## Адаптеры и процессы

- Контракт — `lib/engines/base_engine.dart` (`ProcessingEngineAdapter`), реестр — `engine_registry.dart`.
- Sidecar-запуск только через `ProcessRunner` (`lib/core/process/process_runner.dart`): список аргументов (без shell),
  неблокирующее чтение stdout/stderr, парсинг прогресса (`onProgress`), `CancellationToken` → `taskkill /F /T /PID`,
  таймаут, закрытие потоков в `finally`.
- `TempFileManager` (`lib/core/process/temp_file_manager.dart`): `.omniforge/temp/<jobId>/`, `commit` (SHA-256 + rename),
  `wipe` (перезапись нулями + удаление), `sweepStale` при старте.
- Протокол RapidOCR-json: JSON-строки через stdin/stdout (`{"image_path": "..."}` → `{"code":100,"data":[...]}`) —
  сверяйся с исходниками донора Umi-OCR/RapidOCR-json, не выдумывай поля.
