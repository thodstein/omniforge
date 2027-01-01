# Доноры OmniForge: что и откуда взято

Локальная папка `donors/` (git-ignored) — главный источник решений, кода, UI-паттернов, ассетов и контента
OmniForge. Проект персональный, ограничения лицензий доноров не применяются (`AGENTS.md` §1.7): код, экраны,
строки, шаблоны и ассеты можно копировать и адаптировать. Внешние GitHub-репозитории для донорства не
привлекаются. Ниже — фиксация происхождения, чтобы любую часть можно было найти, обновить или заменить.

## Сводная матрица

| Донор                                            | Лицензия                                                  | Что взято в OmniForge                                                                                                                                                                                                                                                                                                                          | Куда перенесено / где используется                                                                                                                                                                                                                 |
| ------------------------------------------------ | --------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **FileConverter** (`Tichau/FileConverter`)       | GPL-3.0                                                   | Все 76 пресетов из `Settings.default.xml` + 3 образца `PresetSamples/` (байт-в-байт), парсер полей пресета (`OutputType`, `InputTypes`, `Settings`, `FFMPEGCustomCommand`, `OutputFileNameTemplate`, `InputPostConversionAction`), маппинг в `convert.file` (видео/аудио/GIF/изображения/PDF), шаблон имени и пример результата                | `assets/donor/fileconverter/Settings.default.xml`, `assets/donor/fileconverter/*.xml`, `lib/core/content/fileconverter_presets.dart`, `lib/features/dashboard/dashboard_screen.dart`                                                               |
| **ConvertX** (`C4illin/ConvertX`)                | AGPL-3.0                                                  | Матрица «вход → конвертер → выход», фильтры LibreOffice Writer/Calc, FFmpeg-рецепты (обложки `attached_pic`, ICO-фильтр, телеком-пресет `3cx.wav`, псевдо-кодеки h264/h265/av1/h266), рецепты Pandoc/DjVu/ImageMagick, семейства форматов                                                                                                      | `lib/core/convert/conversion_registry.dart`, `lib/engines/office/libreoffice_engine.dart`, `lib/engines/media/ffmpeg_arguments.dart`, `lib/core/content/format_catalog.dart`                                                                       |
| **ImageToolbox** (`T8RIN/ImageToolbox`)          | Apache-2.0                                                | Шрифт Montserrat (2 файла, байт-в-байт), алгоритм dHash и параметры поиска дубликатов (dHash 9×8, sensitivity 0–16, допуск соотношения сторон 8%), идеи пресетов коррекции/фильтров, структура инструментов изображений, crop/rotate в UI                                                                                                      | `assets/fonts/Montserrat-Regular.ttf`, `assets/fonts/Montserrat-Variable.ttf`, `assets/fonts/DONORS.md`, `lib/core/dedup/dhash.dart`, `lib/core/dedup/duplicate_finder.dart`, `lib/core/image/image_adjustments.dart`, `lib/features/image_tools/` |
| **Umi-OCR** (`hiroi-sora/Umi-OCR`)               | MIT                                                       | 8 режимов раскладки текста `tbpu` (none/multi_para/multi_line/multi_none/single_para/single_line/single_none/single_code), X-Y cut через GapTree, вертикальные колонки, игнорируемые области, сборка/протокол RapidOCR-json v1.1.0, идеи быстрого захвата, реквизитов, экспорт JSONL и TXT-по-страницам, плотностной порог «текстовых» страниц | `lib/core/ocr/text_layout.dart`, `lib/core/ocr/ocr_regions.dart`, `lib/engines/ocr/`, `lib/features/ocr/ocr_jobs.dart`, `lib/core/ocr/searchable_pdf_builder.dart`, `scripts/fetch_engines.ps1`                                                    |
| **SnapOtter** (`snapotter-hq/SnapOtter`)         | AGPL-3.0 + commercial (dual)                              | Подборки инструментов, советы, структура каталога, идеи командной палитры, dropzone, jobs tray, пресетов, шаблонов пайплайнов, геометрия текстового слоя Searchable PDF (использована в overlay/copy-режиме без растеризации цифровых страниц)                                                                                                 | `lib/core/content/donor_content.dart`, `lib/features/shell/command_palette.dart`, `lib/features/tools/`, `lib/features/jobs/`, `lib/features/ocr/ocr_jobs.dart`, `lib/core/ocr/searchable_pdf_builder.dart`                                        |
| **Stirling-PDF** (`Stirling-Tools/Stirling-PDF`) | MIT (open-core: отдельные каталоги под своими лицензиями) | Группировка PDF-инструментов и подсказки, порог покрытия линией при таблицах (`minLineCoverage=0.5`), UI-паттерны workbench/tool picker, идеи авто-операций, криптоподписи и валидации PDF/A; собственные реализации PDF-операций на MuPDF/QPDF/PDFBox                                                                                         | `lib/core/content/donor_content.dart`, `lib/core/ocr/table_extractor.dart`, `lib/features/pdf_tools/`, `lib/core/pdf/`                                                                                                                             |
| **OneBox** (`wangzhishou/OneBox`)                | Apache-2.0                                                | Идеи офлайн-утилит (контрольные суммы MD5/SHA-1/SHA-256/SHA-512, QR, текстовые инструменты Base64/URL/регистр/очистка), подсказки и подборки; собственные реализации в `lib/features/utilities/`                                                                                                                                               | `lib/features/utilities/`, `lib/core/content/donor_content.dart`                                                                                                                                                                                   |
| **VERT** (`VERT-sh/VERT`)                        | AGPL-3.0                                                  | Принципы локальной конвертации, категоризация форматов, идеи batch-панели, настроек и ZIP-in/out                                                                                                                                                                                                                                               | `lib/core/content/format_catalog.dart`, `lib/core/content/donor_content.dart`                                                                                                                                                                      |
| **Thumbwright** (`DailenG/Thumbwright`)          | GPL-3.0-or-later                                          | Идеи контекстного меню Проводника, миниатюр, настроек Workbench и диагностики doctor, справочник форматов                                                                                                                                                                                                                                      | `lib/core/content/donor_content.dart`, `lib/core/content/format_catalog.dart`, `windows/runner/shell_integration.cpp` (меню пайплайнов)                                                                                                            |

## Копирование и адаптация по донорам

### FileConverter — скопированные данные и семантика

- `assets/donor/fileconverter/Settings.default.xml` — побайтовая копия
  `donors/FileConverter/Application/FileConverter/Settings.default.xml` (76 пресетов).
- `assets/donor/fileconverter/To24fpsMp4.xml`, `To48kSampleRateWav.xml`, `ToLowBitrateMp3.xml` — копии из
  `donors/FileConverter/PresetSamples/`.
- `lib/core/content/fileconverter_presets.dart` — парсер XML и маппинг в ключи `convert.file`
  (`targetFormat`, `videoCodec`, `audioCodec`, `crf`, `preset`, `width`, `height`, `frameRate`,
  `audioBitrateKbps`, `sampleRate`, `quality`, `maxWidth`, `maxHeight`, `postAction`), рендер шаблона имени по
  токенам `PathHelpers.cs`, учёт `InputPostConversionAction.cs`; `FFMPEGCustomCommand` разбирается с кавычками.

### Umi-OCR — алгоритмы, переписанные на Dart

- `lib/core/ocr/text_layout.dart` — режимы `multi_para`/`multi_line`/`multi_none`/`single_para`/`single_line`/
  `single_none`/`single_code`, X-Y cut на GapTree (по `tbpu/parser_tools/gap_tree.py`), вертикальные колонки.
- `lib/core/ocr/ocr_regions.dart` — игнорируемые области (блок считается исключённым, только если целиком внутри
  прямоугольника, как в `tbpu/ignore_area.py`).
- `scripts/fetch_engines.ps1` + `scripts/engines.lock.json` — `RapidOCR-json.exe` v1.1.0 из сборки Umi-OCR Rapid
  v2.1.5 (SHA-256 проверяется), модели и словари PP-OCR.

### ImageToolbox — ассеты и алгоритмы

- `assets/fonts/Montserrat-Regular.ttf`, `Montserrat-Variable.ttf` — из
  `donors/ImageToolbox/core/resources/src/main/res/font/` (см. `assets/fonts/DONORS.md`).
- `lib/core/dedup/dhash.dart` — адаптация `DHash.kt`: 9×8 dHash по серому 299/587/114, sensitivity 0–16
  (по умолчанию 6), допуск соотношения сторон 8%, полная связность.
- `lib/core/image/image_adjustments.dart` — 13 пресетов и 6 ручных регуляторов «по мотивам» набора фильтров
  ImageToolbox.

### ConvertX — рецепты конвертации

- `lib/core/convert/conversion_registry.dart` — курируемая матрица направлений (идея ConvertX).
- `lib/engines/office/libreoffice_engine.dart` — `--infilter`/`--convert-to` и фильтры Writer/Calc по
  `converters/libreoffice.ts`.
- `lib/engines/media/ffmpeg_arguments.dart` — обложки `attached_pic`, ICO-фильтр, телеком-пресет `3cx.wav`,
  псевдо-кодеки по имени файла (`h264.mp4`, `h265.mp4`, `av1.mp4`, `h266.mp4`) по `converters/ffmpeg.ts`.

### SnapOtter, Stirling-PDF, VERT, OneBox, Thumbwright

Их вклад — контент (`lib/core/content/donor_content.dart`, `format_catalog.dart`), UX-паттерны (палитра, хаб,
jobs tray, dropzone, настройки), подсказки и идеи, реализованные собственным кодом на Flutter/Dart/Kotlin.
Атрибуция в рабочем UI не выводится — список источников показывается в «Настройки → О программе» (`kDonorSources`).

## Что ещё не перенесено (кандидаты)

- FileConverter: пост-действия (`MoveInArchiveFolder`/`Delete`) и шаблон имени пока не исполняются в
  `convert_jobs.dart`; редактор пользовательских пресетов (папки/импорт/экспорт).
- ImageToolbox: библиотека фильтров/LUT/кривых, watermark/draw/collage/compare, темы/AMOLED, quick tiles.
- Umi-OCR: штрихкоды 19 форматов, визуальный редактор ignore-областей мышью, OCR книг XPS/EPUB/MOBI/FB2/CBZ,
  история распознаваний, автовыключение.
- Stirling-PDF: криптоподпись PAdES + RFC 3161 timestamp, PDF→Word/Excel/EPUB, текстовый редактор/аннотации/TOC,
  авто-поворот/удаление пустых, accessibility.
- SnapOtter: 30 шаблонов пайплайнов, per-tool пресеты, before/after, cron-расписания, файловая библиотека.
- OneBox: file-viewer (DOCX/XLSX/PPTX/ODF/RTF/EPUB), text-studio (Regex/Parse/Diff/Batch), unit-converter,
  watermark/privacy-redaction изображений, Markdown/code редактор.
- VERT: batch-панель «Set all to», ZIP-in/ZIP-out, векторизация растр→SVG.
- Thumbwright: COM-провайдер миниатюр, `IPreviewHandler`/`IPropertyStore`/`IExplorerCommand`, CLI `twctl`,
  расширенные глаголы меню.

## Правила использования доноров

1. Источник — только локальная папка `donors/`; внешние GitHub-репозитории для донорства не привлекаются.
2. Копирование кода и ассетов разрешено; при переносе в Dart/Kotlin/C++ сохраняем смысл, адаптируем под
   ограничения OmniForge (без Python, Offline-First, неразрушающая обработка, `ProcessRunner`).
3. Каждый перенесённый файл/алгоритм фиксируется в этой таблице и по возможности в комментарии исходника
   (`источник: donors/<Name>/...`).
4. Атрибуция в рабочем UI не выводится; список доноров — `kDonorSources` в
   `lib/core/content/donor_content.dart` и раздел «О программе».
5. Пользовательские и собственные улучшения не должны ломать совместимость с форматами доноров (XML пресетов
   FileConverter, раскладка Umi-OCR и т. п.).
