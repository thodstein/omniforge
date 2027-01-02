# PROGRESS.md — OmniForge

> Журнал выполнения этапов ТЗ. Каждая запись содержит дату, что сделано, команды проверки и их результаты
> (PASS / FAIL / BLOCKED / SKIP). Этап закрывается только при 100% выполнении чек-листа `AGENT_PLAYBOOK.md` §5.

## Сводка

| Этап                                                 | Статус                                                       | Комментарий                                                                                                                                           |
| ---------------------------------------------------- | ------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------- |
| 0. Подготовка репозитория, обвязки, CI и обновлений  | ✅ выполнено                                                 | См. журнал ниже                                                                                                                                       |
| 1. Архитектурный каркас, движки-раннер, безопасность | ✅ выполнено (честный CI, Release v0.1.0, 97 тестов)         | См. чек-лист этапа 1                                                                                                                                  |
| 2. Изображения, камера и мобильный сканер            | ✅ выполнено (проверки локально; см. журнал и CI)            | 152 Flutter-теста, Kotlin-тесты, сборки Win/Android                                                                                                   |
| 3. PDF-студия                                        | ✅ выполнено (286 Flutter + 58 Kotlin, CI green, build 10)   | См. журнал и чек-лист этапа 3                                                                                                                         |
| 4. Офлайн OCR и извлечение данных                    | ✅ выполнено (510 Flutter + 103 Kotlin, CI green, build 12)  | См. журнал и чек-лист этапа 4; runtime-smoke Android/захвата — `BLOCKED`                                                                              |
| 5. Конвертация, медиа, архивы                        | ✅ выполнено (903 Flutter + 103 Kotlin, CI green, build 13)  | См. журнал и чек-лист этапа 5; LibreOffice runtime — `BLOCKED`                                                                                        |
| 6. Пайплайны, автоматизация, UX                      | ✅ выполнено (1192 Flutter + 170 Kotlin, CI green, build 15) | Конструктор графа (секреты замаскированы), горячие папки, профиль `.omniforge-config.json`, Windows shell, Android FGS/плитка + runtime smoke         |
| 7. Интеграция, стресс-тесты, релиз                   | ✅ выполнено (1192 Flutter + 170 Kotlin, CI green, build 15) | REST/WS API (allowlist, анти-обход), CLI, Android Intents/ContentProvider, LAN Drop, Safe Preview, PDF extract, стресс-тесты, установщик, ZIP/APK/AAB |

## План дальнейших работ (обновлён 2026-12-27)

### Этап 3 — закрытие

- **Закрыт.** Реализация в `95e63c3`, фикс R8 `2adad35`; локально: 286 Flutter-тестов, 58 Kotlin-тестов,
  `flutter analyze` 0, guard 6/6, Windows release + smoke, Android debug APK и release split APK. CI run
  [51967956756](https://github.com/thodstein/omniforge/actions/runs/51967956756) — **success** (guards 33 с,
  flutter analyze/tests 1m43s, Windows 3m30s, Android universal+split 10m19s, publish 1m1s) → Release
  `auto-latest` build 10 (версия 0.1.0, `omniforge_update.json` format 2). Первый прогон `51966044451` упал на
  R8 из-за опционального `com.gemalto.jp2` в PDFBox-Android; исправлено `android/app/proguard-rules.pro`
  (`-dontwarn com.gemalto.jp2.**`, коммит `2adad35`). Этап 4 — следующий.

### Этап 4 — офлайн OCR, реквизиты, Searchable PDF, поиск и дедупликация

- **Закрыт.** Реализация и доказательства — в журнале «2026-12-27 — Этап 4. Офлайн OCR…»: Windows
  `RapidOCR-json.exe` v1.1.0 (work-loop, `ScriptNormalizer`, CER-фикстуры), Android `onnxruntime-android:1.32.0`
  и Kotlin `OcrController`/DBNet/CTC, экспорт TXT/Markdown/XLSX/CSV, Searchable PDF, реквизиты `.omniforge.json`,
  Drift v2 + FTS5 + dHash, Win32 Screen OCR/буфер, OCR-студия и хаб. Локально: 510 Flutter-тестов, 103
  Kotlin-теста, `flutter analyze` 0, guard 6/6, Windows release + smoke, Android release split (R8 + ONNX + модели).
  CI run [51981219780](https://github.com/thodstein/omniforge/actions/runs/51981219780) — **success** (guards 34 с,
  flutter tests 2m47s, Windows 4m3s, Android 9m6s, publish 1m54s) → Release `auto-latest` **build 12** (версия
  0.1.0, `omniforge_update.json` format 2): universal APK 230 896 885 Б (13 частей CDN), split arm64 101 134 170 Б
  (6 частей) / armeabi-v7a 88 795 600 Б (5 частей), Windows ZIP 18 148 465 Б. Первый прогон `51980628011` упал
  на `windows_ocr_engine_test` (проверка формата до доступности Windows-движка) — исправлено `b4a8237`. Ниже
  сохранены решения исследования (Rust-OCR доноры, протоколы, ограничения) как справка для этапов 5–7.

- **Движок OCR.** Windows: `OcrEngine` поверх `RapidOCR-json.exe` (v1.1.0, уже установлен; протокол проверен:
  `--models=engines/models --det=ch_PP-OCRv4_det_infer.onnx --cls=ch_ppocr_mobile_v2.0_cls_infer.onnx
--rec=rec_cyrillic_PP-OCRv3_infer.onnx --keys=dict_cyrillic.txt --image_path=... --ensureAscii=1
--ensureLogger=0` → строки `RapidOCR-json v1.1.0`, `OCR init completed.`, JSON
  `{"code":100,"data":[{"box":[[x,y]×4],"score":..,"text":"..."}]}`; ~0.7 с/кадр). Языковые профили RU/EN
  (модели `models/`/`engines/models/`), параметры `maxSideLen/padding/boxScoreThresh/boxThresh/unClipRatio/
doAngle/numThread`; work-loop stdin/stdout для пакетов (уточняется исследованием Umi-OCR).
- **Rust-OCR доноры (оценка 2026-12-27, GitHub):**
  - `robertknight/ocrs` (Apache-2.0, ~1.9k★, активен): зрелый pure-Rust OCR (CLI `--json`/`--png`/`--clipboard`,
    C API, unit+E2E, RTen), но **только латиница** — не заменяет RU-движок; брать идеи CLI/JSON/word-layout и как
    возможный EN-only бенчмарк.
  - `byrizki/rusto-rs` (MIT, ~167★, v0.4.1, активен): pure-Rust MNN/RTen runtime, CLI (2.9 МБ), Android AAR и
    Flutter-плагин; PP-OCRv6 tiny (латиница/CJK, ~6 МБ) по умолчанию, кириллица — региональный пак PP-OCRv5
    (~8,1 МБ `.rten` из `byrizki/rusto-models`), UVDoc-unwarp/reading order; OmniDocBench 1-NED 46,5% (base) /
    62,7% (full) на tiny — уровень PaddleOCR/RapidOCR, но **нет замера на русском** и молодой собственный runtime.
    Кандидат №1 на пилот как альтернативный `OcrEngine` (особенно Android), только после CER-бенчмарка на наших
    RU/EN фикстурах; модели — в `fetch_engines`/`fetch_android_models` с SHA-256, без автоскачивания.
  - `siska-tech/pure-onnx-ocr` (25★, `tract-onnx`, PP-OCRv5/v6, паритет с OpenVINO, WASM): в `Cargo.toml`
    указан Apache-2.0, но **файла LICENSE в репозитории нет** и нет готового Windows CLI — код не копировать до
    прояснения лицензии; только ориентир по tiling/бенчмаркам.
  - `deeplabua/deepocr` (MIT/Apache, 1★, v0.1 на `ocrs`, латиница): ценен алгоритмом Searchable PDF (невидимый
    слой render mode 3, glyphless font, `hayro`-рендер, deskew, пропуск страниц с текстом, `--sidecar/--optimize/
--recursive`) — берём идеи для Dart-слоя, не движок.
  - `jswysnemc/mark-shot` (MIT/Apache, ~585★, активен 2026-12-25): Rust-инструмент скриншотов/OCR для Windows/
    Linux — Windows Graphics Capture + GDI fallback, глобальные хоткеи, трей, локальный MNN PP-OCRv5 с пакетами
    Latin/Cyrillic/…, табличная сетка и экспорт TSV/CSV/Markdown/HTML/LaTeX, окно результата; сильный донор для
    Screen OCR/UX этапа 4 и Win32-паттернов; облачные DeepSeek API/перевод не брать.
  - Вывод: основной Windows-бэкенд — проверенный `RapidOCR-json.exe`; RustO! — кандидат на пилот (сначала
    сравнить PP-OCRv5-cyrillic с текущей PP-OCRv3-cyrillic по CER/омоглифам), `mark-shot`/`deepocr`/`ocrs` — идеи
    и UX; тяжёлые Rust VLM-OCR (`deepseek-ocr.rs`, `glm-ocr-rs`, `oar-ocr`, `franken_ocr`, 3B-модели) для
    CPU/Android-ядра не подходят.
- **Смешанный RU/EN.** Кириллическая rec-модель путает латинские омоглифы (`Привет→pиBeT`, `ИНН→иHH`,
  `НДС→HдC`, `Сумма→CyMMa`, `руб.→py6.`); нужна детерминированная пост-коррекция омоглифов по контексту слова
  (маппинги из Umi-OCR/OneBox + словарь частых реквизитов), метрика CER на фикстурах RU/EN/смешанных.
- **Предобработка:** deskew (Радон/Хаф, ±45°), dewarp/разворот книги, ориентация 0/90/180/270° по классификатору
  углов/текстовым блокам, адаптивная бинаризация (Sauvola/Оцу), подавление теней/просвечивания.
- **Экспорт:** TXT со склейкой переносов и абзацами; Markdown (h1–h4/списки/цитаты/таблицы); таблицы в XLSX/CSV
  (структура из bbox/линий; `slanet_plus.onnx` — если будет ONNX-инференс без Python, иначе эвристика + честное
  ограничение); двухслойный Searchable PDF (оригинальный скан + невидимый позиционированный текстовый слой;
  проверить `pdf` 3.14 `PdfTextRenderingMode`/прозрачный текст, шрифт Roboto).
- **Реквизиты:** `.omniforge.json` — даты (ISO/русские текстовые), номера договоров/актов/приказов/счетов,
  суммы/НДС/валюты, ИНН/ОГРН/СНИЛС/КПП/БИК/расчётные счета (с контрольными суммами), ФИО/организации
  (ООО/АО/ИП); расширить существующий `PiiDetector` или отдельный `RequisiteExtractor`.
- **Быстрый захват:** OCR из буфера обмена и Screen OCR по глобальному хоткею на Windows (Win32 hotkey + оверлей
  выделения области; проверить реализуемость через FFI/runner, иначе честно `BLOCKED` с ручным выбором области).
- **Поиск и дедупликация:** Drift-миграция + SQLite FTS5 (индексация распознанного текста/PDF/офисных
  документов, поиск <100 мс) и SHA-256 + dHash (визуальные дубликаты сканов).
- **Android:** `onnxruntime-android`/JNI или PDFBox-Android-совместимый мост по образцу OneBox; модели в
  `android/app/src/main/assets/models` (CI-шаг генерации ассетов — см. память), иначе явное ограничение.
- **UI:** OCR-студия в хабе «Инструменты» (язык RU/EN/смешанный, предобработка, режимы экспорта, превью
  блоков/таблиц, пакетный запуск через `JobQueueService`, состояния загрузки/ошибок).

**Уточнённые решения исследования (2026-12-27):**

- **RapidOCR-json:** установлен v1.1.0 (SHA-256 `616bd43a…`, тот же exe в Umi-OCR 2.1.5; `fetch_engines` тянет
  старый v0.2.0 — закрепить v1.1.0 + MIT). Два режима: одноразовый `--image_path` и work-loop (JSON-строки
  stdin `image_path`/`image_base64` → одна JSON-строка, `100`/`101`, ошибки `200–203/299/300`); **EOF stdin не
  завершает процесс** — обязателен kill дерева, per-request таймаут; `--version` пуст, `--help` содержит
  `--ensureLogger`/`--GPU`; модели брать из канонического `models/` (`det v4` + `cls` + `rec cyrillic v3` /
  `en v4`), `maxSideLen=2048/4096`, `--ensureAscii=1 --ensureLogger=0`; PP-OCRv5 rec в v1.1.0 падает
  `0xC0000409` — не использовать; словари содержат обе азбуки → нужен собственный `ScriptNormalizer` (омоглифы
  - цифробуквенные вставки) и CER-фикстуры; Umi-OCR плагин `rapidocr.py` — протокол/коды.
- **Searchable PDF:** Dart `pdf` 3.14 `PdfTextRenderingMode.invisible` (`3 Tr`) + `PdfTtfFont(Roboto)` subset/
  ToUnicode + `PdfImage.file` JPEG passthrough (`/DCTDecode`) — проверено `mutool -F stext.json`; эталон
  SnapOtter `ocr_pdf_layer.py` (scale 72/dpi, font `min(h*0.85, w/natural)`, baseline) и Umi PyMuPDF
  (`insert_text opacity=0`); в `mutool run` JS метода вставки текста нет — строим на Dart `pdf`.
- **Таблицы/XLSX:** эвристика сетки (проекции линий/bbox OCR, пороги Stirling `RULE_COVERAGE=0.5`, `minRows/Cols=2`,
  отсев прозы, кроп ячеек с padding/upscale) + контракт `slanet_plus.onnx` (вход `[1,3,488,488]`, выходы
  `scale_0 [1,40,8]`, `scale_1 [1,40,50]`, 48 токенов metadata `character`; без ORT в Dart — эвристика);
  XLSX вручную через `archive 4.8` + `xml 7.4` (пакет `excel` конфликтует по версиям), CSV RFC4180 UTF-8 BOM.
- **Реквизиты:** своих парсеров в донорах нет; вынести валидаторы (`rf_validators.dart`) из `PiiDetector`,
  добавить ИНН/ОГРН (первая цифра), СНИЛС, КПП (формат `NNNNPPXXX`, без контрольной суммы), БИК `04…`, ключ
  20-значного счёта по БИК (ЦБ РФ №515: веса `7,1,3` на 23 позициях, РКЦ — разряды 5–6 с ведущим нулём,
  407/408 — разряды 7–9), даты ISO/русские, номера договоров/актов/приказов/счетов, суммы/НДС/валюты, ООО/АО/ИП
  и ФИО по якорям; `.omniforge.json` по `INTEGRATION_API.md`.
- **FTS5/dHash:** FTS5 в SQLCipher-сборке есть (`ENABLE_FTS5`, `SQLITE_DQS=0` → raw SQL в одинарных кавычках),
  русского стеммера нет (`unicode61 remove_diacritics 2`, prefix `2 3`, нормализация `lower/ё→е`, свои стемы
  позже); Drift `schemaVersion=2`: `ocr_documents/pages/blocks/entities`, внешний `ocr_fts` + триггеры; dHash 9×8
  64-бит (ImageToolbox: серый 299/587/114, hamming, sensitivity 0–16 default 6, aspect 8%).
- **Screen OCR/буфер:** нативный C++ в `windows/runner` — `RegisterHotKey`/`WM_HOTKEY`, `BitBlt`+topmost-оверлей
  (`WS_POPUP|WS_EX_TOPMOST|WS_EX_LAYERED`), буфер `CF_DIBV5`/`CF_HDROP` + `AddClipboardFormatListener`; Dart —
  `QrCodec`, OCR, `Clipboard.setData`, temp-wipe; UI хоткеев с ошибкой конфликта. Реальный захват — ручной smoke
  (`BLOCKED` в CI без интерактивного десктопа).
- **Android OCR:** OneBox использует LiteRT/`.tflite` и облачную загрузку моделей → только справочник
  пре/постобработки (det/CTC/180°/кроп); правильный путь — `com.microsoft.onnxruntime:onnxruntime-android:1.32.0`
  - Kotlin `OcrController` по образцу `PdfToolsController` + те же ONNX-модели из `assets/models` (копировать
    в `filesDir`), keep-rule R8; пайплайн постобработки/реквизитов — в Dart; CI android-job должен получать модели
    (`fetch_android_models.sh`), иначе OCR в APK недоступен; runtime на устройстве — `BLOCKED`.
- **Фикстуры/CER:** синтетические `test/fixtures/ocr/*` (ImageMagick + Roboto; mixed RU/EN, реквизиты, таблица
  3×4, skew/quality/empty) + `scripts/make_ocr_fixtures.ps1` (UTF-8 BOM) + README; CER = `(S+D+I)/N` по рунам до и
  после нормализатора; `<100 мс` поиск FTS5 на синтетическом корпусе; `.omniforge.json` — настройка/предупреждение
  о приватности (пишется рядом в открытом виде).

### Этап 5 — конвертация, книги, медиа, архивы

- **Закрыт.** Реализация и доказательства — в журнале «2026-12-27 — Этап 5…»: реестр конвертаций, движки
  LibreOffice/Pandoc/DjVuLibre, книги EPUB/FB2→MD/TXT/HTML/PDF, структурированные данные и кодировки, шаблонное
  переименование, EML/MSG→PDF+вложения, VCF/ICS, FFmpeg-медиа, 7-Zip-архивы, whisper.cpp, XLSX Diff/Merge,
  Mail Merge, 14 обработчиков заданий и 3 экрана с карточками хаба. Локально: 903 Flutter-теста (+393), analyze 0,
  guard 6/6, Windows release + smoke, Android release split; реальные тесты FFmpeg/7za/Pandoc/ddjvu/whisper
  пройдены. CI run [51993571129](https://github.com/thodstein/omniforge/actions/runs/51993571129) — **success**
  (guards 32 с, flutter tests 2m23s, Windows 5m, Android 10m, publish 2m7s) → Release `auto-latest` **build 13**
  (0.1.0, format 2): universal APK 235 649 585 Б (13 частей CDN), split arm64 102 642 838 Б (
  6 частей) / armeabi-v7a 90 533 644 Б (5 частей), Windows ZIP 18 886 384 Б. Ниже сохранены исходные решения
  исследования.

- **Матрица конвертаций по мотивам ConvertX (`donors/ConvertX`, AGPL-3.0, `4f74327`/0.20.0):** декларативный
  реестр `input ext → converter → targets` с категориями, алиасами (`jpg/jfif→jpeg`, `md→markdown`, `glb2→glb`)
  и составными расширениями (`.nii.gz`, `.3cx.wav`), курируемые только проверенные пары (не 166k объявленных),
  приоритет движков и fallback при строгом отказе. Идеи UX: поиск по целевым форматам, URL-пресет
  `?to=&converter=`, блокировка запуска до готовности, «numbered siblings» (`doc-1.csv`, `doc-2.csv`) в
  `output_planner`/`PathGuard`.
- **LibreOffice headless:** `soffice --headless [--infilter=<f>] --convert-to <ext>[:<filter>] --outdir <dir> <in>`
  (Writer/Calc фильтры из ConvertX; для PDF фильтры не передаются; `.wps` — только авто/null; добавить Impress
  PPTX/PPT/ODP → PDF с собственными фильтрами; изолированный профиль `-env:UserInstallation`, таймауты,
  проверка результата; зафиксировать LibreOffice Portable в `scripts/engines.lock.json`).
- **Pandoc:** `pandoc in -f <from> -t <to> -o out` без XeLaTeX/TeX Live; PDF для офисных форматов — через
  LibreOffice. **Книги/данные:** `ddjvu.exe` (уже установлен; конвертация DjVu→PDF/TIFF), Calibre — только
  осознанно; структурированные данные JSON/YAML/XML/CSV/TSV (YAML/XML-пакеты Dart), VCF→CSV; EML/MSG-парсеры на
  Dart без Perl/Python. `markitdown`, `msgconvert`, OnlyOffice/x2t, `texlive` не добавлять.
- **FFmpeg-рецепты из ConvertX:** псевдо-цели `h264.mp4/h265.mkv/av1.mp4/h266.mp4` (проверить `libx266` в
  текущем `ffmpeg.exe`), обложки для `m4a/m4b/mp3/flac/ogg` (`-map 0:a -map 0:v:disp:attached_pic? -c:v copy
-disposition:v attached_pic`), `-vn` для `wav/aac`, `-an` для извлечения обложки, `ico` до 256×256,
  `3cx.wav` (`-ac 1 -ar 8000 -c:a pcm_s16le`). Дополнительно реализовать отсутствующее в ConvertX: 2-pass
  сжатие видео до точного веса, stream-copy trim, EBU R128/normalize, извлечение аудио/кадров.
- **Архивы:** 7-Zip CLI (`7za.exe`) ZIP/7Z, AES-256, потоковая упаковка/распаковка, `ArchiveCorruptedException`;
  **whisper.cpp** — офлайн-транскрибация (TXT/SRT), **Mail Merge** XLSX→DOCX/PDF, **XLSX Diff**.

### Этап 6 — пайплайны и автоматизация (закрыт)

- **Закрыт.** Визуальный конструктор графа (`PipelineCatalog` 32 операции, `PipelineValidator`, 5 шаблонов,
  `PipelineExecutor` поверх `JobQueueService.runInline`, `output.save`/`output.manifest` → `.omniforge.json`),
  сохранение пресетов в Drift schema v2 (`pipelines`, `watch_folders`), `pipeline.run`; горячие папки
  (`WatchFolderService`: рекурсивный watcher, фильтр, debounce, игнор `destDir/.omniforge`, статусы/ошибки);
  профиль `.omniforge-config.json` (`ProfileCodec` + `ProfileSection` в настройках); контекстное меню Windows
  `HKCU\Software\Classes\*\shell\OmniForge` и трей; Android `ForegroundService` (`dataSync`) и Quick Settings Tile;
  статистика задач; drag-and-drop каталогов в Dashboard; история/прогресс очереди. Локально: **1181**
  Flutter-тест (2 stress-skip) + **154** Kotlin-теста, `flutter analyze` 0, guard 6/6, Windows release + установщик
  Inno Setup (тихая установка/запуск/удаление), Android release split/universal. CI run
  [52013389892](https://github.com/thodstein/omniforge/actions/runs/52013389892) — **success**, `auto-latest`
  **build 14** (см. «Журнал CI/CD» ниже); интерактивный Windows-трей/меню и Android FGS/плитка на устройстве —
  `BLOCKED`.

### Этап 7 — интеграция и релиз (закрыт)

- **Закрыт.** Локальный REST + WebSocket на `dart:io` (`LocalApiServer`, loopback/LAN + Bearer/`X-API-Token`, аудит,
  `POST /jobs/{ocr,convert,pipeline,diff,redact,transcribe,mail-merge,verify-signature,merge,compress}`,
  `/lan-drop/share`, `/events`), `ApiServerController`/`ApiSection`; CLI `omniforge-cli` (13 команд, `--json`,
  коды 0–4, AOT exe через `tool/omniforge_cli_entry.dart`); Android Custom Intents и read-only ContentProvider
  (`READ_RESULTS`, `health/jobs/presets/search`) с Dart-мостами; Instant LAN Drop (QR, TTL, лимит скачиваний);
  Safe Preview (PDF/DOCX/EML/MSG); bootstrap (`--pipeline`, watch-папки, Windows tray/menu, API, Android FGS/Intents/
  ContentProvider); стресс-тесты (10 000 файлов; PDF 1200 страниц при 300/600 DPI); Zero Telemetry аудит;
  Windows ZIP + установщик Inno Setup; Android APK universal + `arm64-v8a`/`armeabi-v7a`/`x86_64`. Локально:
  **1181** Flutter-тест (2 stress-skip; отдельный прогон stress — 2/2 PASS) + 154 Kotlin-теста, analyze 0,
  guard 6/6, реальный CLI ↔ API E2E; Android runtime smoke — `BLOCKED`. CI run
  [52013389892](https://github.com/thodstein/omniforge/actions/runs/52013389892) — **success** (guards 31 с,
  flutter 3m25s, Windows 5m8s, Android 8m57s, publish 1m50s) → `auto-latest` **build 14**: universal APK
  239 223 965 Б, arm64 103 776 006 Б, armeabi-v7a 91 824 268 Б, x86_64 114 900 731 Б, Windows ZIP 22 451 294 Б,
  установщик 17 621 918 Б.

## Журнал

### 2026-12-26 — Этап 0. Подготовка и Этап 1. Ядро (реализация)

**Анализ и подготовка**

- Проанализированы `SPEC.md`, `INTEGRATION_API.md`, `AGENT_PLAYBOOK.md`, `FETCH_SCRIPTS.md`; изучены соседние проекты
  (`D:\OmniCinema`, `D:\NahemShare`, `D:\BodyBuildHealth`, `D:\NahemVPN`, `D:\doctracker`) — обвязка `.opencode`, guard
  CLI на Rust, CI/CD и механизм обновлений по кнопке с зеркалами.
- Созданы канонические документы (`SPEC.md`, `INTEGRATION_API.md`, `AGENT_PLAYBOOK.md`, `FETCH_SCRIPTS.md`, копии в
  `docs/01..04`), `ARCHITECTURE.md`, `AGENTS.md`, `README.md`, `docs/AGENTS-MEMORY.md`, `docs/07_AGENT_TOOLING.md`,
  `docs/08_UPDATES.md`.
- Настроена обвязка `.opencode/`: 13 навыков (`omniforge-*`, `flutter-quality`, `orchestration`, `max-execution`,
  `self-learning`, `web-research`, `ci-triage`), 8 агентов, 11 команд, 3 плагина (`omniforge-tools.ts` с
  `project_status/route/verify` и SearXNG-fallback, `learning.ts`, `keep-awake.ts`), `plugin-syntax-check.cjs`.
- Rust guard CLI `tools/of-guard` (`all`, `structure`, `no-python`, `stubs`, `secrets`, `skills`, `docs`) + лаунчер
  `scripts/of-guard.mjs` + `package.json`; все 6 проверок зелёные.
- Создан публичный репозиторий `https://github.com/thodstein/omniforge` (ветка `main`).
- Сгенерирован постоянный ключ подписи Android (RSA-2048, alias `omniforge`), бэкап в
  `C:\Users\thods\.config\omniforge\` (вне git); секреты `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`,
  `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` заданы в репозитории.
- CI `.github/workflows/build.yml`: кнопка **Run workflow** (`workflow_dispatch`, `publish=true` по умолчанию,
  опциональный `bundle_engines`), push в `main`/теги `v*`; job'ы `meta`, `guards`, `flutter-test`, `android`
  (universal + split APK с подписью и `apksigner verify`), `windows` (ZIP), `publish` (GitHub Release `auto-latest` /
  `vX.Y.Z`, `omniforge_update.json`, `SHA256SUMS.txt`, ветка `updates`, purge jsDelivr).

**Доноры и движки**

- `scripts/fetch_donors.ps1` / `.sh`: загружены все 9 доноров в `donors/` (ImageToolbox, Stirling-PDF, Umi-OCR, OneBox,
  Thumbwright, FileConverter, SnapOtter, VERT, ConvertX) — shallow clone.
- `scripts/fetch_engines.ps1 -UpdateLock` (обновлённые источники, PowerShell 5.1-совместимый, `.7z` через `7za.exe`):
  - установлены: `7za.exe` (9.20), `mutool.exe` (MuPDF 1.28.5), `qpdf.exe` 12.4.4, `ffmpeg.exe`/`ffprobe.exe`
    (BtbN gpl, N-130772), ImageMagick 7.1.2-39 portable, Pandoc 3.15, `RapidOCR-json.exe` v0.2.0 (в комплекте
    `onnxruntime.dll`, модели в `engines/models/`), `whisper-cli.exe` (b5907), модель Whisper `ggml-small-q5_1.bin`
    (190 085 487 байт) в `models/whisper/`;
  - загружены ONNX-модели в `models/`: `ch_PP-OCRv4_det_infer.onnx`, `ch_ppocr_mobile_v2.0_cls_infer.onnx`,
    `cyrillic_PP-OCRv3_rec_infer.onnx` (ml-resources/RapidOCR, onnx), `en_PP-OCRv4_rec_infer.onnx`
    (ml-resources/RapidOCR, onnx), `slanet_plus.onnx` (opticsWolf/slanet-plus-onnx), словари `cyrillic_dict.txt`,
    `en_dict.txt`, `ppocr_keys_v1.txt`;
  - **не установлены**: `ddjvu.exe` (SourceForge 404 — зеркало/альтернатива на этапе 5), LibreOffice
    (опционально, этап 5);
  - SHA-256 и источники зафиксированы в `scripts/engines.lock.json`.
- `scripts/fetch_android_models.sh` создан и проверен (`--reuse-local --update-lock` → 8 файлов, 28 МБ в
  `android/app/src/main/assets/models/`, `manifest.json`, `models.sha256`; каталог ассетов git-ignored).
- `scripts/fetch_engines.ps1` (verify-режим) подтвердил SHA-256 всех 17 записей `engines.lock.json`, включая новые модели.

**Flutter-приложение (Этап 1)**

- `flutter create` (Windows + Android, org `com.thodstein`, проект `omniforge`), зависимости зафиксированы в
  `pubspec.yaml`: `material_ui 1.14.0`, `flutter_riverpod 3.5.0`, `drift 2.36.0`, `sqlite3 3.9.4` (SQLCipher через
  `hooks.user_defines.sqlite3.source: sqlcipher`), `crypto`, `http`, `flutter_secure_storage`, `local_auth`,
  `desktop_drop 0.8.4` (совместимость с `file_picker 13.x`), `file_picker 13.6.3`, `url_launcher`, `package_info_plus`,
  `shared_preferences`, `uuid`, `intl`, `path_provider`, `path`, `drift_dev`, `build_runner`, `flutter_lints`.
- Ядро: `lib/core/` — `AppConfig` (источники манифеста и зеркала), `AppVersion`, доменные ошибки, `AppLogger`, Drift
  `AppDatabase` (9 таблиц, внешние ключи, SQLCipher `PRAGMA key`, проверка `cipher_version`), `AuthService`
  (PBKDF2-HMAC-SHA256 210 000 итераций, постоянное время, ключ БД 32 байта в защищённом хранилище, биометрия через
  `local_auth`), `PathGuard` (каноникализация + allowlist), `CancellationToken`, `ProcessRunner` (неблокирующее чтение
  stdout/stderr, парсер прогресса `Stream<double>`, `onLine`, таймаут, отмена с `taskkill /F /T /PID`), `TempFileManager`
  (`.omniforge/temp/<job>/`, SHA-256, атомарный `commitFile`, затирание `wipeJob`/`sweepStale`, `writeTextAtomically`).
- Движки: `ProcessingEngineAdapter`, `EngineRegistry` (9 sidecar-адаптеров с реальным `probe()`), `SidecarCliEngine`
  (`execute` с аргументами, прогрессом, логом и ошибками), `SidecarPaths`, `FfmpegProgressParser`, контракт
  `TaskPipeline`/`PipelineGraph` (JSON, валидация).
- Обновления по кнопке: `UpdateManifest`/`UpdateAsset` (кандидаты URL: основной → зеркала → шаблоны `{url}`),
  `UpdateService` (параллельный опрос 4 источников, выбор самого свежего, потоковая загрузка на диск с SHA-256 и
  проверкой размера, перебор зеркал, таймауты), `UpdateController`, `UpdateSection`; `IoUpdateInstaller` — Android
  MethodChannel `com.thodstein.omniforge/updater` (FileProvider + системный установщик), Windows — сохранение в
  «Загрузки» и открытие в Проводнике. Никаких фоновых проверок (подтверждено widget-тестом: 0 запросов до нажатия).
- UI: Material 3 (`material_ui`), светлая/тёмная темы из seed `#2456D6`, адаптивный `AppShell`
  (`NavigationRail` ≥ 760/1080 px ↔ `NavigationBar`), русская локализация с архитектурной поддержкой i18n
  (`AppLocalizations`, словари ru/en — 100% совпадение ключей), рабочая область с drag-and-drop (`desktop_drop`),
  выбором файлов/папок (`file_picker 13`), очередью импорта; история задач из Drift (очистка завершённых, детали с
  журналом); настройки: тема, обновления, движки (health-check), безопасность (PIN, запрос PIN при запуске, биометрия),
  обслуживание (очистка `.omniforge/temp`, «О программе»); экран блокировки (PIN + биометрия, задержка после 3 попыток).
- Android native: `MainActivity.kt` (FlutterFragmentActivity) — MethodChannel установки APK (проверка пути внутри
  `cache/updates`, разрешение «Установка неизвестных приложений», автопродолжение в `onResume`, FileProvider), приём
  Share Intent (`ACTION_SEND`/`ACTION_SEND_MULTIPLE`) с копированием в `cache/shared_inbox` и выдачей путей в Dart;
  `AndroidManifest.xml` (INTERNET, REQUEST_INSTALL_PACKAGES, FileProvider, intent-filter'ы, queries), `res/xml/file_paths.xml`,
  `android/app/build.gradle.kts` (compileSdk 37, minSdk 26, targetSdk 36, подпись из `android/key.properties`,
  fallback на debug), `androidx.core:core:1.20.0`.
- Тесты: 93 теста (`test/core`, `test/engines`, `test/features/updates`, `test/widget`) — unit, widget и интеграционные с
  реальными движками (если установлены), SQLCipher (in-memory + файл, неверный ключ), ProcessRunner (отмена/таймаут/
  большой вывод), обновления (MockClient: параллельные источники, таймаут, зеркала, SHA-256/размер, Android/Windows
  ассеты), widget-тесты (адаптивность, обновления по кнопке, блокировка PIN, задачи).

**Проверки (локально, 2026-12-26)**

| Проверка              | Команда                                                                                                      | Результат                                                                                                                                                                                                 |
| --------------------- | ------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Guard CLI             | `node scripts/of-guard.mjs all`                                                                              | PASS (6/6: structure, no-python, stubs, secrets, skills, docs)                                                                                                                                            |
| Синтаксис плагинов    | `node .opencode/plugin-syntax-check.cjs .opencode/plugins/*.ts`                                              | PASS (3/3)                                                                                                                                                                                                |
| Prettier              | `npx --yes prettier@3 --check ".opencode/**" "docs/**/*.md" AGENTS.md ARCHITECTURE.md PROGRESS.md README.md` | PASS                                                                                                                                                                                                      |
| Форматирование Dart   | `dart format lib test --output=none --set-exit-if-changed`                                                   | PASS                                                                                                                                                                                                      |
| Статический анализ    | `flutter analyze --no-pub`                                                                                   | PASS (No issues found)                                                                                                                                                                                    |
| Тесты                 | `flutter test --no-pub`                                                                                      | PASS (93/93)                                                                                                                                                                                              |
| Windows release       | `flutter build windows --release`                                                                            | PASS (68,9 с; `Release\omniforge.exe`, `sqlcipher4.dll`, плагины)                                                                                                                                         |
| Smoketest Windows exe | запуск `omniforge.exe` 6 с                                                                                   | PASS: процесс жив; создана зашифрованная `%APPDATA%\com.thodstein\omniforge\omniforge\omniforge.sqlite` (90 112 Б, заголовок не `SQLite format 3`), записан `flutter_secure_storage.dat`                  |
| Android debug APK     | `flutter build apk --debug --no-pub`                                                                         | PASS локально (132,4 с, `app-debug.apk`); Android release — PASS локально (174,1 с, `app-release.apk` 97,5 МБ, подпись release-ключом) и в CI                                                             |
| CI `Build & Release`  | `gh run list -R thodstein/omniforge`                                                                         | PASS: run 51928571402 (7м46с) и run 51930015306 — все job'ы зелёные, Release `auto-latest` (APK universal/arm64/armv7, Windows ZIP, манифест, SHA256SUMS) опубликован, ветки `updates` и `dist` обновлены |

**Локальные патчи Windows-плагинов (в `packages/`, через `dependency_overrides`)**

- `flutter_secure_storage_windows 4.2.2`: upstream требует ATL (`atlstr.h`), которого нет в VS Build Tools 2022 →
  `CA2W/CW2A` заменены на `MultiByteToWideChar/WideCharToMultiByte` (`OMNIFORGE_PATCH.md`).
- `local_auth_windows 2.0.2`: в VS 2026 на GitHub `windows-latest` `<experimental/coroutine>` + `/await` даёт ошибку
  C2338 → добавлен макрос `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS` в `CMakeLists.txt`.
- Вендорные копии лежат в `packages/` (лицензии сохранены), подключены через `dependency_overrides` в `pubspec.yaml`.

### Чек-лист Этапа 1 (`AGENT_PLAYBOOK.md` §5)

| Критерий                                                                                                | Статус          | Доказательство                                                                                                                                |
| ------------------------------------------------------------------------------------------------------- | --------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| `flutter build windows` без ворнингов; `flutter build apk --debug`                                      | PASS            | локальные сборки Windows (68,9 с) и Android debug/release; CI run 51928571402 / 51930015306                                                   |
| `fetch_engines.ps1` и `fetch_android_models.sh` отрабатывают, проверяют SHA-256                         | PASS            | `scripts/engines.lock.json` (17 записей, verify-режим OK); `android/app/src/main/assets/models/` (8 файлов, `manifest.json`, `models.sha256`) |
| `ProcessRunner`: изоляция CLI, прогресс через `Stream<double>`, уничтожение дерева процессов при отмене | PASS            | `test/core/process_runner_test.dart`                                                                                                          |
| Тест сбоя: временные файлы в `.omniforge/temp/` зачищаются, целевой файл не тронут                      | PASS            | `test/core/temp_file_manager_test.dart`                                                                                                       |
| Drift инициализируется, миграции без падений, сохраняет очереди и логи                                  | PASS (схема v1) | `test/core/database_test.dart`                                                                                                                |
| Обновления по кнопке с зеркалами (все версии) + CI-кнопка и релиз                                       | PASS            | `test/features/updates/update_service_test.dart` (включая chunked-загрузку из CDN); Release `auto-latest`, ветки `updates`/`dist` проверены   |

### Журнал CI/CD (GitHub Actions, репозиторий `thodstein/omniforge`)

| Run           | Коммит                   | Итог                                                                             | Что проверено                                                                                                                                                                                                                                                                        |
| ------------- | ------------------------ | -------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `51927888829` | `4229923`                | отменён после диагностики                                                        | guards PASS; flutter-test: 1 падение (POSIX-цикл теста вывода); windows: ошибка C2338 `local_auth_windows` в VS 2026                                                                                                                                                                 |
| `51928571402` | `987ac46`                | ✅ success (7м46с)                                                               | guards, flutter-test (ubuntu, 90+ тестов, SQLCipher hooks), android (universal+split APK, apksigner), windows (ZIP), publish: Release `auto-latest` + `omniforge_update.json` + ветка `updates` + purge jsDelivr                                                                     |
| `51930015306` | `82cc591`                | ✅ success                                                                       | повторная полная сборка с обновлёнными зеркалами; манифест в `updates` (build 3, 4 зеркала) — raw 200; jsDelivr в run обновился с задержкой (purge добавлен с ретраями)                                                                                                              |
| `51932637843` | `3ad8467`                | ✅ success (8м1с)                                                                | манифест format 2 (build 4): `android` — 4 части по 18 МиБ (`parts[]` с SHA-256 и 3 CDN URL), `windows` — 7 зеркал (первое — jsDelivr `@dist`); publish пушит ветки `updates` и `dist`, purge jsDelivr манифеста и файлов `dist`                                                     |
| `51935034318` | `fecbf8d`                | ✅ success                                                                       | main: сборка build 6 (auto-latest), CDN-ветка `dist` и `updates` обновлены                                                                                                                                                                                                           |
| `51935044271` | тег `v0.1.0` (`fecbf8d`) | ✅ success (7м51с + повтор publish 40с)                                          | стабильный Release `v0.1.0` (`Latest`): все ассеты + манифест build 7 (format 2, tag `v0.1.0`); повторный запуск publish-job после main-рана вернул `updates`/`dist` на build 7 (source of truth — GitHub API: `updates` build 7 tag v0.1.0, `dist` последний коммит v0.1.0 build 7) |
| `51933647181` | тег `v0.1.0` (первый)    | ✅ success                                                                       | первичная проверка тега; выявила отставание jsDelivr branch-alias кэша → порядок источников изменён на raw.githack → raw → jsDelivr                                                                                                                                                  |
| `51950369269` | `134a9d0` (Этап 2)       | ✅ success (guards 35с, flutter 1м26с, windows 3м0с, android 7м45с, publish 46с) | guards 6/6; `flutter analyze` + 152 теста; Kotlin `:app:testDebugUnitTest` (3/3 детектор) и сборка universal/split APK с подписью; Windows ZIP; publish: Release `auto-latest` build 8 (коммит `134a9d0`), `updates`/`dist` обновлены                                                |

**Проверка релиза `auto-latest` (run 51928571402/51930015306):** ассеты `OmniForge-android-universal.apk` (70,1 МБ),
`OmniForge-android-arm64-v8a.apk` (24,6 МБ), `OmniForge-android-armeabi-v7a.apk` (21,4 МБ),
`OmniForge-windows-x64.zip` (15,3 МБ), `omniforge_update.json`, `SHA256SUMS.txt`; манифест с jsDelivr и raw
(`@updates`) — 200; зеркала `gh-proxy.com`/`ghproxy.net` (HEAD 200, размер совпадает).

**CDN-зеркало без VPN (format 2, ветка `dist`):** после анализа (jsDelivr: 17 МиБ — 200, 24 МиБ — 403;
raw.githack и raw.githubusercontent отдают 24 МиБ; публичные gh-прокси для больших файлов деградируют) генератор
разрезает файлы > 19 МиБ на части по 18 МиБ (`parts[]` с SHA-256), кладёт целые файлы ≤ 19 МиБ и части в ветку `dist`;
клиент `_downloadChunked` качает части с фолбэком jsDelivr → raw.githack → raw.githubusercontent, проверяет каждую
часть и итоговый SHA-256. Покрыто тестами `UpdateService.downloadAndInstall` (chunked: фолбэк, ошибка части, ошибка
сборки, очистка temp).

**Фактическая проверка загрузки без VPN (run 51932637843, build 4):**

| Файл                                                    | Источник                                                 | Результат                                          |
| ------------------------------------------------------- | -------------------------------------------------------- | -------------------------------------------------- |
| `OmniForge-windows-x64.zip` (15 326 433 Б)              | `cdn.jsdelivr.net/gh/thodstein/omniforge@dist/...`       | PASS: 4,0 с, размер и SHA-256 совпали с манифестом |
| `OmniForge-android-universal.apk.part01` (18 874 368 Б) | `cdn.jsdelivr.net/gh/thodstein/omniforge@dist/...part01` | PASS: 10,4 с, размер и SHA-256 совпали             |
| `OmniForge-android-universal.apk.part04` (13 556 657 Б) | `raw.githack.com/thodstein/omniforge/dist/...part04`     | PASS: 8,8 с, размер и SHA-256 совпали              |
| `omniforge_update.json`                                 | jsDelivr `@updates` и raw `updates`                      | PASS: оба отдают build 4 (format 2)                |

**Финальная end-to-end проверка без VPN (релиз `v0.1.0`, build 7, `fecbf8d`):**

- манифест `releases/latest/download/omniforge_update.json` — 200, `format=2`, `version=0.1.0`, `build=7`, `tag=v0.1.0`;
- `OmniForge-windows-x64.zip` (15 326 393 Б) скачан через `raw.githack.com/.../dist/...` (первое зеркало манифеста) —
  размер и SHA-256 совпали;
- все 4 части `OmniForge-android-universal.apk` (18 874 368 + 18 874 368 + 18 874 368 + 13 556 657 Б) скачаны через
  `raw.githack.com` — размер и SHA-256 каждой части совпали; локальная сборка дала файл 70 179 761 Б с SHA-256,
  совпавшим с манифестом (суммарно 31,4 с без VPN);
- источник истины GitHub API: ветка `updates` — build 7 (`tag=v0.1.0`), ветка `dist` — последний коммит
  `chore(dist): v0.1.0 0.1.0 build 7`; `raw.githubusercontent`/`raw.githack`/jsDelivr могут отдавать закэшированные
  версии в течение нескольких минут (клиент опрашивает все источники параллельно и берёт самый свежий валидный).

### 2026-12-26 — Этап 2. Изображения, мобильный сканер и предобработка (реализация)

**Что реализовано**

- **Контракт и адаптеры изображений.** `ImageEngine` (`lib/engines/image/image_engine.dart`) + `ImageMagickEngine`
  (Windows, `magick.exe` 7.1.2-39: 314 форматов, Lanczos-3, resize Fit/Fill/Pad/percent, crop `+repage`, rotate,
  strip, deskew, binarize, stitch/contactSheet) и `AndroidImageCodecEngine` (MethodChannel
  `com.thodstein.omniforge/image_tools` → Kotlin `NativeImageProcessor.kt`: BitmapFactory/Bitmap/ExifInterface,
  JPEG/PNG/WebP encode, HEIC/BMP/GIF/WebP decode, EXIF-ориентация, deskew по проекционному профилю, адаптивная
  бинаризация, стриминговая отмена по токену, лимит 80 Мп). Выбор адаптера по `Platform.isAndroid`.
- **Сжатие до целевого веса.** Бинарный подбор качества по фактическому размеру файла с проверкой каждого
  кандидата (JPEG 4:2:0/4:4:4, WebP method=6, PNG level=9, AVIF) + пропорциональное уменьшение габаритов при
  недостижимости `minQuality` (8 раундов, минимум 32 px), строгий контроль `size <= maxBytes`.
- **Метаданные EXIF/GPS.** Чистый Dart-редактор `JpegExifEditor` (без перекодирования JPEG: правит IFD0/GPS в
  TIFF-блоке APP1, затирает старые значения/GPS/старый IFD0 нулями, удаляет устаревшие XMP/APP13; поддержка
  кириллицы в UTF-8; чтение через `readTextTags` для обхода искажения `%[EXIF:*]` в ImageMagick). Экспорт JSON в
  UI, редактирование и удаление GPS в диалоге метаданных, полное удаление `image.stripMetadata` (`-strip`/
  `+profile '*'`, на Android — перекодирование без EXIF).
- **Очередь заданий.** `JobQueueService` (`lib/core/jobs/job_queue.dart`): пул воркеров `N = CPU − 1`, приоритеты
  High/Normal/Low, пауза/возобновление, отмена ожидающих и выполняющихся через `CancellationToken`, изоляция сбоев,
  логи и прогресс в Drift, `jobSummary`, `recoverInterrupted`; временный каталог задания затирается **до** записи
  терминального статуса. `OutputPlanner` не перезаписывает файлы (`_2`, `_3`, …). Обработчики: `image.convert`,
  `image.toSize`, `image.resize`, `image.crop`, `image.rotate`, `image.stripMetadata`, `image.updateMetadata`,
  `image.identify`, `image.deskew`, `image.binarize`, `image.preprocess`, `image.stitch`, `image.contactSheet`.
- **UI.** Хаб «Инструменты» (`NavigationBar`/`NavigationRail` вкладка) → экран «Изображения»: выбор файлов/папки
  (рекурсивный обход), drag-and-drop через общую рабочую область, список файлов, 7 режимов обработки, папка
  результатов, диалог метаданных (теги, GPS-предупреждение, экспорт JSON, редактирование EXIF с валидацией,
  удаление), постановка заданий в очередь, состояния загрузки/ошибок/пустого списка, русские строки (+ en) в
  `strings_ru.dart`/`strings_en.dart`.
- **Мобильный сканер Android.** CameraX 1.6.2 (`Preview`+`ImageAnalysis`+`ImageCapture`), PlatformView
  `omniforge/scanner_view` и каналы `…/scanner`, `…/scanner_events`; детектор `DocumentEdgeDetector` (Оцу + связная
  компонента + выпуклая оболочка Виcвалингейма + подтверждение градиентом Собеля), оверлей `ScanOverlayView`,
  автозахват при стабильности ≥700 мс, перспективная коррекция `Matrix.setPolyToPoly` (≤2200 px), разворот книги с
  делением по центру и обрезкой полей, фильтры Original / Magic Color (растяжка каналов + насыщенность) / Ч-Б
  (локальный адаптивный порог), сборка PDF через `PdfDocument` (A4, поля 24 pt, путь в `scanner/pages` проверяется).
  Flutter-экран сканера: разрешение камеры (нативный запрос + настройки), превью, чипы фильтров/книги/автоспуска,
  ручной захват, лента страниц, удаление/очистка, экспорт PDF; на Windows — экран-объяснение.
- **Android-сборка/манифест/CI.** Зависимости CameraX 1.6.2, ExifInterface 1.4.2, JUnit 4.13.2; `CAMERA` и
  `uses-feature camera.any required=false`; в CI android-джобу добавлен шаг `./gradlew :app:testDebugUnitTest`.
- **Документация:** `ARCHITECTURE.md` §9 (контракт, адаптеры, EXIF, сканер, ограничения), README (статус этапа 2,
  команды), `PROGRESS.md`, `test/fixtures/README.md`.

**Проверки (локально, 2026-12-26)**

| Проверка               | Команда                                                          | Результат                                                                                     |
| ---------------------- | ---------------------------------------------------------------- | --------------------------------------------------------------------------------------------- |
| Форматирование Dart    | `dart format lib test`                                           | PASS (0 changed)                                                                              |
| Статический анализ     | `flutter analyze --no-pub`                                       | PASS (No issues found)                                                                        |
| Flutter-тесты          | `flutter test --no-pub`                                          | PASS (152/152; вкл. реальный ImageMagick 7 тестов, EXIF/GPS, очередь, UI, хабы, сканер-экран) |
| Kotlin JVM-тесты       | `cd android && ./gradlew :app:testDebugUnitTest --console=plain` | PASS (BUILD SUCCESSFUL; 3/3 `DocumentEdgeDetectorTest`, компиляция Kotlin)                    |
| Guard-проверки         | `node scripts/of-guard.mjs all`                                  | PASS (6/6: structure, no-python, stubs, secrets, skills, docs)                                |
| Сборка Windows release | `flutter build windows --release`                                | PASS (129,9 с; `build\windows\x64\runner\Release\omniforge.exe` 92 160 Б)                     |
| Smoke-тест Windows exe | запуск `omniforge.exe`, 8 с                                      | PASS (процесс жив; завершён вручную)                                                          |
| Сборка Android debug   | `flutter build apk --debug --no-pub`                             | PASS (63,1 с; `app-debug.apk` 265 091 846 Б, Kotlin/CameraX скомпилированы)                   |

**Чек-лист Этапа 2 (SPEC §7 Этап 2 + Модуль 3, Модуль 5 «Изображения и сканы»)**

| Критерий                                                                                                             | Статус     | Доказательство                                                                                                      |
| -------------------------------------------------------------------------------------------------------------------- | ---------- | ------------------------------------------------------------------------------------------------------------------- |
| ImageMagick (Windows) и нативные кодеки (Android): 50+ форматов, Lanczos, ресайз Fit/Fill/Pad/проценты, crop, rotate | PASS       | `test/engines/imagemagick_engine_test.dart` (8 форматов вывода, fit/fill/pad/percent, crop/rotate); сборка APK      |
| Сжатие до строгого лимита веса (JPEG/WebP и др.) с автоматическим подбором качества                                  | PASS       | реальные тесты ImageMagick (150 КБ JPEG, 80 КБ WebP, ошибка лимита 512 Б) + job- и UI-тесты сжатия                  |
| Чтение, редактирование (включая кириллицу), удаление EXIF/GPS и экспорт JSON                                         | PASS       | `test/core/jpeg_exif_editor_test.dart` (7 тестов), метаданные в `imagemagick_engine_test.dart`, widget-тест диалога |
| Склейка кадров и контактные листы                                                                                    | PASS       | `imagemagick_engine_test.dart` (stitch/contactSheet), `image_jobs_test.dart`                                        |
| Пакетный режим и многопоточная очередь (приоритеты, пауза, отмена, изоляция сбоев, статистика)                       | PASS       | `test/core/job_queue_test.dart` (7 тестов), выбор папки с рекурсивным обходом в UI                                  |
| Android-сканер: CameraX, детекция контура (Оцу + Собель), автозахват, гомография, разворот книги, фильтры, PDF       | PASS (код) | `DocumentEdgeDetectorTest` 3/3, сборка APK, `scanner_bridge_test.dart` (4 теста), widget-тест экрана на Windows     |
| Runtime-проверка камеры сканера на устройстве/эмуляторе Android                                                      | BLOCKED    | физическое устройство/эмулятор в окружении не запускались; требуется ручная проверка на устройстве                  |

**Ограничения этапа**

- Редактирование EXIF — только JPEG (APP1); для PNG/WebP доступны чтение и полное удаление метаданных.
- Android-кодирование — JPEG/PNG/WebP; HEIC/BMP/GIF декодируются и при обработке сохраняются в кодируемый формат.
- ImageMagick не читает PDF (нужен Ghostscript) — PDF-операции относятся к этапу 3 (`mutool`/`qpdf`).
- Проверка камеры на реальном Android-устройстве остаётся `BLOCKED` до появления устройства/эмулятора; логика
  детектора и сборка покрыты тестами.

### 2026-12-27 — Этап 3. PDF-студия (реализация)

**Что реализовано**

- **Контракт `PdfEngine` и адаптеры.** `lib/engines/pdf/pdf_engine.dart` (информация, геометрия, рендер PNG,
  текст/структурированный текст, оглавление, merge/extractPages, план страниц, сжатие, шифрование AES-256 и
  права, True Redaction, оверлеи, очистка метаданных, линеаризация, восстановление, валидация, AcroForm,
  структурный PDF/A). Windows: `WindowsPdfEngine` (MuPDF 1.28.5 `mutool` + QPDF 12.4.4, `ProcessRunner`, JS
  `mutool run`); Android: `AndroidPdfEngine` (MethodChannel `com.thodstein.omniforge/pdf_tools` →
  `PdfToolsController`, PDFBox-Android 2.0.27.0 + `PdfRenderer`). Выбор адаптера — `pdfEngineProvider`.
- **Слияние и разбиение.** `pdf.merge`; `pdf.split` по диапазонам (`1-3, 5, 8-`), фиксированному числу страниц,
  закладкам (объединение закладок на одну страницу без дублирования страниц), белым листам-разделителям
  (детекция по тексту/рендеру 48 DPI, исключение разделителей), максимальному размеру части (бинарный поиск по
  числу страниц). Все результаты — отдельные PDF с уникальными именами; исходники не изменяются.
- **Визуальный редактор страниц (`pdf.pagePlan`).** Порядок, удаление, дубликаты, поворот на 90°, обрезка полей
  (pt), автообрезка по контенту (72 DPI bbox), нормализация к формату с сохранением векторов (матрица `cm` +
  `q/Q` + clip, удаление старых боксов), пустые листы A4/Letter с подложкой white/grid/ruled. На Windows
  исправлена ошибка дубликатов `rearrangePages` (общие объекты страниц) через `graftPage` в новый документ.
  UI: лента миниатюр, выбор страницы, поворот, перемещение, дублирование, удаление, диалог обрезки, автообрезка,
  нормализация A4, добавление пустых листов.
- **Печатные модули (`pdf.print`).** N-up 2/4/6/9 на A4 (портрет/альбом, поля/зазоры/рамки, рендер 96 DPI),
  буклетный спуск полос (дополнение до 4, лицевая/оборотная стороны, линия сгиба), разделение разворотов пополам
  с сохранением векторного текста (CropBox через план страниц).
- **Сжатие.** `pdf.compress`: пресеты Screen (72 DPI/55), Office/Ebook (150/75), Print/Prepress (300/88),
  переопределение качества/DPI, пересжатие цветных/серых изображений JPEG с bicubic-субдискретизацией, опция
  битональной переупаковки (MuPDF `jbig2` — фактический кодек зависит от сборки), линеаризация qpdf, точный
  целевой вес (лестница DPI + бинарный поиск качества 20…92, ≤28 попыток, строгий контроль `size ≤ target`).
- **Безопасность.** `pdf.encrypt` — AES-256 (qpdf на Windows, `StandardProtectionPolicy` на Android), пароли
  пользователя/владельца, права печати/копирования/изменения/аннотаций/форм/сборки/доступности, режим «Только
  просмотр»; `pdf.decrypt` — снятие пароля/ограничений; неверный/пустой пароль — ошибка задания.
- **True Redaction + PII.** `PiiDetector` (e-mail, телефон РФ, СНИЛС, ИНН 10/12, ОГРН 13/15, карты Луна, счёт 20,
  паспорт РФ; контрольные суммы/границы/приоритет пересечений), `PdfRedactionPlanner` (совпадения текстового
  слоя → нормированные области, фильтр типов); `pdf.redact` поддерживает автопоиск и ручные области. Windows:
  MuPDF `Redact`-аннотации + `applyRedactions(true)` физически удаляют текст/графику (проверено на обычной и
  повёрнутой странице), остальной текст сохраняется; Android: страницы с областями растрируются в 200 DPI JPEG
  с чёрными прямоугольниками, остальные копируются векторно; метаданные/XMP/вложения/JS очищаются.
- **Метаданные и PDF/A.** `pdf.sanitizeMetadata` (Info/XMP/вложения), `pdf.toPdfA` (проверка встроенности
  шрифтов, XMP `pdfaid:part/conformance`, `OutputIntent /GTS_PDFA1` + ICC `assets/icc/sRGB2014.icc`),
  `PdfAValidator` + `pdf.validatePdfA` (XMP, OutputIntent, ICC, шифрование, валидность PDF; текстовый отчёт).
  Экспорт структурный, без сертификации veraPDF (`certified: false`).
- **Водяные знаки, нумерация, Бейтс, штампы ЭП и факсимиле.** `PdfOverlayBuilder`: водяной знак (центр/плитка,
  прозрачность, угол, цвет), номера страниц (`{page}/{total}`, старт, выравнивание, отступ), Бейтс
  (`prefix+digits+suffix`), штамп ЭП (синяя рамка + реквизиты, произвольное размещение, одна страница или все),
  штамп-изображение с удалением белого фона (`StampImageProcessor` → PNG RGBA, обрезка полей), текстовый оверлей.
  Многостраничные оверлеи накладываются последовательно/циклично, одностраничные повторяются.
- **Сравнение версий (`pdf.diff`).** Текстовый Diff (Майерс, слова/символы) + визуальный Diff рендеров страниц
  (до/после, удалённое/добавленное цветом), отчёт и PNG-разницы; UI-режимы text/visual/both.
- **ЭП и подписи.** `CmsInspector` (CMS SignedData detached/attached, DER/PEM, signedAttrs, RSA PKCS#1/PSS,
  ECDSA, несколько подписантов, X.509 реквизиты/отпечатки; ГОСТ → `unsupported`) + `PdfSignatureExtractor`
  (`/ByteRange` + `/Contents`, проверка встроенных подписей PDF; фикстура `signed.pdf`). UI инспектора показывает
  подписантов/сертификаты и переносит реквизиты в штамп ЭП. Ограничения: без цепочки доверия/CRL/OCSP/меток
  времени; штамп — графический.
- **AcroForm и защищённые карточки.** `pdf.fillForm`: чтение/заполнение текстовых, чекбоксов, списков/radio,
  read-only пропускаются, `flatten` через qpdf/PDFBox; кириллица (Roboto на Windows, LiberationSans на Android).
  `SecureCardsService` — карточки реквизитов AES-256-GCM (ключ из ключа SQLCipher-БД, AAD по id), экран CRUD
  (`SecureCardsScreen`), выбор карточки и подстановка значений в форму.
- **QR-разделители.** `QrCodec` (`zxing2 0.2.4`, исправление кириллицы через `byteSegments`), генерация
  QR-листов (`pdf.qrSheets`) и автоматическое разделение пачек сканов (`pdf.qrSplit`, рендер 120–144 DPI, текст
  QR → имя части, листы-разделители исключаются; поддержаны разделители до/после пачки).
- **Восстановление и линеаризация.** `pdf.repair` (qpdf на временной копии, исходник не изменяется) и
  `pdf.linearize` (qpdf `--linearize`; Android — чистая копия без Fast Web View, ограничение зафиксировано).
- **Задания и UI.** `pdf_jobs.dart` (25 обработчиков, SHA-256 + атомарный коммит через `TempFileManager`,
  очистка `.omniforge/temp/<job>` до терминального статуса); `PdfToolsScreen` — 15 инструментов, адаптивный
  список/выпадающий выбор, выбор файлов/папки результатов, общий пароль исходного PDF, русские строки (+en),
  состояния загрузки/ошибок/валидации, переход к очереди; карточка «PDF-студия» в хабе «Инструменты».
- **Документация:** `ARCHITECTURE.md` §10, README (статус этапа 3, команды), `PROGRESS.md`,
  `test/fixtures/signature/README.md`, `assets/icc/README.md`.

**Проверки (локально, 2026-12-27)**

| Проверка               | Команда                                                                            | Результат                                                                                  |
| ---------------------- | ---------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------ |
| Форматирование Dart    | `dart format lib test`                                                             | PASS (0 changed)                                                                           |
| Статический анализ     | `flutter analyze --no-pub`                                                         | PASS (No issues found)                                                                     |
| Flutter-тесты          | `flutter test --no-pub`                                                            | PASS (286/286; вкл. реальные `mutool`/`qpdf` engine/jobs, PDF/A, redaction, формы, QR, UI) |
| Kotlin JVM-тесты       | `cd android && ./gradlew :app:testDebugUnitTest --console=plain`                   | PASS (BUILD SUCCESSFUL; **58/58**: 55 PDF + 3 сканера)                                     |
| Guard-проверки         | `node scripts/of-guard.mjs all`                                                    | PASS (6/6)                                                                                 |
| Синтаксис плагинов     | `node .opencode/plugin-syntax-check.cjs .opencode/plugins/*.ts`                    | PASS (`keep-awake.ts`, `learning.ts`, `omniforge-tools.ts`)                                |
| Prettier               | `npx prettier@3 --check ...`                                                       | PASS                                                                                       |
| Сборка Windows release | `flutter build windows --release`                                                  | PASS (63,2 с; `omniforge.exe` 92 160 Б; ассеты Roboto и sRGB2014 в bundle)                 |
| Smoke-тест Windows exe | запуск `omniforge.exe`, 8 с                                                        | PASS (процесс жив; завершён)                                                               |
| Сборка Android debug   | `flutter build apk --debug --no-pub`                                               | PASS (41,2 с; `app-debug.apk` 273 235 325 Б; PDFBox-Android/BouncyCastle скомпилированы)   |
| Сборка Android release | `flutter build apk --release --no-pub --split-per-abi`                             | PASS (160,2 с; 3 split APK 61,6/63,6/66,1 МБ; R8 с `proguard-rules.pro`)                   |
| CI GitHub Actions      | run [51967956756](https://github.com/thodstein/omniforge/actions/runs/51967956756) | PASS: guards 33 с, tests 1m43s, Windows 3m30s, Android 10m19s, publish 1m1s → build 10     |

**CI-сборка и релиз (push `2adad35`, 2026-12-26):** первый прогон `51966044451` упал на `minifyReleaseWithR8`
(опциональные `com.gemalto.jp2.JP2Decoder/JP2Encoder` в PDFBox-Android); добавлен `android/app/proguard-rules.pro`
(`-dontwarn com.gemalto.jp2.**`; JPEG2000/JPX в PDF на Android не поддерживаются — ограничение зафиксировано).
Повторный run `51967956756` — **success**, опубликован `auto-latest` **build 10** (версия 0.1.0,
`omniforge_update.json` format 2): универсальный APK 92 836 227 Б, split APK `arm64-v8a` 36 261 162 Б /
`armeabi-v7a` 34 195 352 Б, Windows ZIP 17 623 434 Б, манифест продублирован в ветки `updates` и `dist`.

**Чек-лист Этапа 3 (SPEC §7 Этап 3 + чек-лист AGENT_PLAYBOOK §5)**

| Критерий                                                                                                       | Статус  | Доказательство                                                                                                         |
| -------------------------------------------------------------------------------------------------------------- | ------- | ---------------------------------------------------------------------------------------------------------------------- |
| MuPDF + QPDF (Windows) и PDFBox-Android + PdfRenderer (Android): 100+ страниц и тяжёлые файлы без переполнения | PASS    | `windows_pdf_engine_test.dart` (14), `pdf_jobs_test.dart` (120 стр. merge/split), CLI-потоковость qpdf/mutool          |
| Слияние и разбиение по диапазонам, шагу, закладкам, белым листам и размеру                                     | PASS    | `pdf_jobs_test.dart` (реальные `mutool`/`qpdf`), `pdf_plan_codec_test.dart` (8)                                        |
| Визуальный редактор страниц: порядок, поворот, обрезка, нормализация A4, пустые листы                          | PASS    | engine/job тесты (`graftPage`, CropBox, wrap) + widget-тест редактора миниатюр                                         |
| Печатные модули: N-up, буклет, разделение разворотов                                                           | PASS    | `pdf_print_layout_test.dart` (5), `booklet_planner_test.dart` (4), `pdf_jobs_test.dart`, widget-тест                   |
| Сжатие: пресеты Screen/Office/Print (≥30% на скане) и точный целевой вес                                       | PASS    | `windows_pdf_engine_test.dart` (Screen −92%, цель 220 КБ), `pdf_jobs_test.dart` (цель/битонал)                         |
| AES-256 + права; открытие только с паролем; снятие пароля                                                      | PASS    | `windows_pdf_engine_test.dart` (`AESv3`, `extract/print not allowed`, неверный пароль), `pdf_jobs_test.dart`           |
| True Redaction: физическое удаление текста (не находится `mutool -F txt`), остальной текст сохраняется         | PASS    | `windows_pdf_engine_test.dart` (обычная и повёрнутая страница), `pdf_jobs_test.dart` (PII/ручные области)              |
| Восстановление повреждённого XRef (`qpdf`) без изменения исходника                                             | PASS    | `windows_pdf_engine_test.dart` (повреждённый `startxref`), `pdf_jobs_test.dart` (repair/linearize)                     |
| `.sig`/`.p7s` и встроенные подписи PDF: разбор CMS/X.509, проверка, графический штамп ЭП                       | PASS    | `cms_inspector_test.dart` (29), `pdf_signature_extractor_test.dart` (4, `signed.pdf`), `pdf_jobs_test.dart`, UI-тест   |
| AcroForm + защищённые карточки реквизитов                                                                      | PASS    | `windows_pdf_engine_test.dart`, `pdf_jobs_test.dart` (карточка → поля), `secure_cards_service_test.dart` (3), UI-тесты |
| QR-разделители: генерация листов и авторазделение пачек сканов                                                 | PASS    | `qr_codec_test.dart` (11), `pdf_jobs_test.dart` (реальные QR-листы → 2 пачки), UI-тест                                 |
| PDF/A экспорт и валидация (структурно, без сертификации)                                                       | PASS    | `pdfa_validator_test.dart` (5), `windows_pdf_engine_test.dart`, `pdf_jobs_test.dart`, UI-тест                          |
| Текстовый и визуальный Diff                                                                                    | PASS    | `text_diff_test.dart`, `image_diff_test.dart`, `pdf_jobs_test.dart`, UI-тест                                           |
| Runtime-проверка Android PDF-движка на физическом устройстве/эмуляторе                                         | BLOCKED | устройство/эмулятор не запускались; JVM-интеграционные тесты PDFBox-Android и mocked-channel тесты Dart-адаптера       |

**Ограничения этапа**

- PDF/A — структурный экспорт (XMP, OutputIntent GTS_PDFA1, ICC, проверка встроенности шрифтов) без сертификации
  veraPDF; цветовые пространства/прозрачность/структурные теги не проверяются.
- JBIG2: MuPDF принимает `--bitonal-image-recompress-method jbig2`, но внешний энкодер не поставляется; итоговый
  битональный кодек зависит от сборки (CCITT/Flate).
- Android: True Redaction растрирует только страницы с областями (200 DPI JPEG, до 8000 px) и собирает новый
  `PDDocument` (закладки/ссылки/AcroForm/JS/вложения не переносятся, метаданные чистятся намеренно); `linearize` —
  чистая копия без Fast Web View; `repair` — ленивое чтение/сохранение PDFBox; overlay масштабирует страницы через
  `ScaledOverlay` с временными одностраничными документами (последовательное/циклическое наложение).
- Android-сжатие `compressOnce` пересжимает только XObject-изображения (inline-изображения, ImageMask и маски
  `/SMask`/`/Mask` пропускаются; цветовые профили теряются при перекодировании в RGB; битонал — Оцу + CCITT G4
  для 1-битных/одноканальных); `renderPage` для зашифрованных PDF на API 26–34 использует PDFBox `PDFRenderer`
  (PdfRenderer с паролем — только API 35+). JVM-тестами не покрыты Bitmap/PdfRenderer- и шрифтовые AcroForm-пути
  (нужен smoke на устройстве).
- AcroForm: radio-группы на Windows не выбираются (MuPDF JS), read-only поля не изменяются; на Android
  кириллица в appearance обеспечивается LiberationSans, на Windows — Roboto/MuPDF.
- Подписи: проверка криптографической целостности и соответствия сертификату из CMS; без доверия/CRL/OCSP/TSA;
  ГОСТ-алгоритмы → `unsupported`; штамп ЭП/факсимиле — графический оверлей.
- QR — только QR-код (zxing2); N-up/буклет — растровые листы (96 DPI), разделение разворотов — векторное.
- Runtime-проверка Android PDF-движка на устройстве/эмуляторе остаётся `BLOCKED`.

### 2026-12-27 — Этап 4. Офлайн OCR и извлечение структурированных данных (реализация)

**Что реализовано**

- **Контракт OCR и модели.** `lib/core/ocr/ocr_models.dart` (`OcrPoint`, `OcrTextBlock`, `OcrPageResult`,
  `OcrDocumentResult`), `lib/engines/ocr/ocr_engine.dart` (`OcrLanguage {cyrillic,english,mixed}`, `OcrOptions`,
  `OcrEngine implements ProcessingEngineAdapter`). `ocrEngineProvider` — `WindowsOcrEngine` / `AndroidOcrEngine`,
  `engineRegistryProvider` включает платформенный OCR-адаптер вместо generic sidecar.
- **Windows RapidOCR-json v1.1.0.** `lib/core/process/process_runner.dart` — сессионный API (`openSession`,
  `ProcessSession`: построчные потоки, `writeLine/waitForStdoutLine`, per-wait timeout/cancel, kill дерева
  процессов вкл. `taskkill /F /T /PID`, EOF stdin не завершает процесс). `lib/engines/ocr/rapidocr_protocol.dart`,
  `rapidocr_session.dart`, `windows_ocr_engine.dart`: work-loop JSON-строки stdin (`image_path`/`image_base64`),
  коды 100/101/200–203/299/300 → `EngineException`, handshake `OCR init completed.`, профили cyrillic/english/mixed,
  сериализация запросов, таймаут/отмена/`dispose()`. `lib/core/ocr/script_normalizer.dart` — контекстная
  коррекция омоглифов латиница↔кириллица (`ИНН`/`НДС`/`руб.`, числоподобные реквизиты, бренды/английские строки
  не портятся). CER-инструменты (`test/support/ocr_cer.dart`) и синтетические фикстуры
  `test/fixtures/ocr/*` (`scripts/make_ocr_fixtures.ps1`, UTF-8 BOM): `mixed_ru_en.png` (CER 0,0973 после
  нормализатора против 0,2886 до), `requisites_doc.png`, `table_3x4.png`, `skew_2deg.jpg`, `low_quality.jpg`,
  `empty.png`. `scripts/fetch_engines.ps1` и `scripts/engines.lock.json` закрепляют v1.1.0 из Umi-OCR Rapid 2.1.5
  (exe SHA-256 `616bd43a…` проверяется после распаковки SFX-архива `659c5589…`).
- **Android ONNX Runtime.** `onnxruntime-android:1.32.0`; `OcrController` (канал
  `com.thodstein.omniforge/ocr`: `ping`, `recognize`, `cancel`; фоновый поток, токены отмены), `OcrPipeline`
  (EXIF-ориентации 1–8, downscale ≤4096, DBNet det v4 BGR+ImageNet, маски/выпуклая оболочка/minAreaRect/unclip,
  cls 180° по `doAngle`, rec cyrillic PP-OCRv3/en PP-OCRv4 h=48 ширина ≤960, CTC greedy, вертикальные строки),
  `OcrModels` (ленивое копирование `assets/models` → `filesDir/ocr_models` с SHA-256, сессии ORT, потоки,
  `ORT_DISABLE_TELEMETRY=1`/`setTelemetry(false)`), чистые Kotlin-помощники (`OcrGeometry`, `OcrPreprocessMath`,
  `CtcDecoder`, `OcrJson`, `OcrModelManifest`). `AndroidManifest.xml` удаляет телеметрию ORT
  (`ai.onnxruntime.TelemetryInitializer`) и `ACCESS_NETWORK_STATE`; `proguard-rules.pro` хранит `ai.onnxruntime.**`
  и native-методы. `lib/engines/ocr/android_ocr_engine.dart` — Dart-адаптер (JSON → `OcrPageResult`,
  `ScriptNormalizer`, ошибки/отмена). CI job `android` запускает `scripts/fetch_android_models.sh --update-lock`
  и проверяет наличие обязательных моделей/словарей/manifest; fallback HF-источников дополнен `hf-mirror.com`.
- **Экспорт.** `lib/core/ocr/text_layout.dart` (reflow абзацев, склейка `-`-переносов с сохранением составных
  слов/заглавных/цифровых, списки, пробелы); `markdown_writer.dart` (h1–h4, списки, цитаты, pipe-таблицы);
  `table_extractor.dart` (сетка по проекциям тёмных пикселей + безлинейная кластеризация bbox, деление таблиц,
  отсев прозы, минимум 2×2); `xlsx_writer.dart` (OOXML вручную: workbook/styles/sheets, `inlineStr`, ZIP через
  `archive`); `csv_writer.dart` (RFC 4180, UTF-8 BOM, CRLF); `searchable_pdf_builder.dart` (Dart `pdf 3.14`:
  JPEG passthrough `/DCTDecode`, `PdfTtfFont(Roboto)`, `PdfTextRenderingMode.invisible`, кегль
  `max(2, min(h*0.85, w/natural))`, baseline, многострочные блоки, валидация/`skippedBlocks`).
- **Реквизиты и `.omniforge.json`.** `lib/core/extract/rf_validators.dart` (ИНН 10/12, ОГРН 13/15, СНИЛС,
  Луна/карты, паспорт РФ, телефон, КПП `NNNNPPSSS` без контрольной суммы, БИК `04\d{7}`, контрольный ключ
  20-значного счёта по БИК — ЦБ РФ №515: веса `7,1,3`, РКЦ vs банк); `pii_detector.dart` делегирует проверки.
  `requisites_extractor.dart` — даты ISO/русские/slash, номера договоров/актов/приказов/счетов/накладных/
  доверенностей/полисов, суммы/валюты/НДС (итог, НДС, ставка/сумма), банковские реквизиты/счета, организации
  (ООО/АО/ИП…), ФИО, категория, ключевые слова, плоские `entities`; `metadata_writer.dart` — контракт
  `INTEGRATION_API.md` (`$schema`, `schema_version`, `job_id`, `processed_at`, `pipeline_used`, `source`,
  `output`, `ocr`, `extracted_entities` + аддитивные секции), атомарная запись UTF-8.
- **Drift v2 / FTS5 / дедупликация.** `app_database.dart` (+`.g.dart`): `schemaVersion=2`, `ocr_documents`,
  `ocr_pages`, `ocr_blocks`, `ocr_entities`, внешний `ocr_fts` (`unicode61 remove_diacritics 2`, prefix `2 3`) с
  триггерами AI/AD/AU, реальная миграция v1→v2, `PRAGMA foreign_keys=ON`; API `upsertOcrDocument`,
  `searchOcrDocuments` (snippet/bm25), `listOcrEntities`, `deleteOcrDocument`, `putCachedHash/cachedHash/
saveFileDHash`. `ru_text_normalizer.dart` (lower, `ё→е`, токены-префиксы), `lib/core/dedup/dhash.dart`
  (9×8→64 бит, Hamming, aspect 8%, кластеры) и `duplicate_finder.dart`. Бенчмарк: 1000 документов — индексация
  934 мс, поиск 3 мс; миграция проверена на зашифрованном файле.
- **Быстрый захват Windows.** `windows/runner/quick_capture.{h,cpp}` + правки `flutter_window`/`win32_window`/
  `CMakeLists`: `RegisterHotKey`/`WM_HOTKEY` (`screenOcr`/`clipboardOcr`), `AddClipboardFormatListener`, GDI
  `BitBlt` всего виртуального экрана до показа topmost layered-оверлея (затемнение 35%, оригинал в выделении,
  рамка 2 px, multi-monitor/DPI, ESC/ПКМ/потеря фокуса/<4×4 px → отмена), возврат BMP 24-бит; чтение буфера
  (`CF_DIBV5`/`CF_DIB` BI_RGB 8/16/24/32, BI_BITFIELDS, top-down/bottom-up, заголовки 40/108/124; сжатые форматы →
  `UNSUPPORTED_CLIPBOARD_IMAGE`; `CF_HDROP`, `CF_UNICODETEXT`, `clipboardFormats`), RAII-очистка, `BUSY`.
  `lib/platform/windows_quick_capture.dart` — `QuickCaptureHotkey.parse/displayLabel`, `QuickCapturedImage.toPng()`,
  `WindowsQuickCapture`, `QuickCaptureException`; политика non-Windows.
- **Задания и OCR-студия.** `lib/features/ocr/ocr_jobs.dart`: `registerOcrJobHandlers` —
  `ocr.recognize` (TXT + Markdown + опционально `.omniforge.json`/FTS5-индекс), `ocr.searchablePdf`
  (двухслойный PDF, опционально sidecar/индекс), `ocr.tables` (XLSX все таблицы + CSV), `ocr.requisites`
  (sidecar); PDF selective OCR через `PdfEngine.extractStructured` (страницы с ≥20 символов слоя пропускают OCR,
  строки масштабируются в пиксельные блоки по dpi/геометрии); всё через `.omniforge/temp/<job>/` + SHA-256
  commit, прогресс/логи/отмена. `lib/features/ocr/ocr_tools_screen.dart` — 6 режимов, выбор изображений/PDF,
  язык/maxSideLen/doAngle/предобработка/sidecar/индексация/DPI/папка результатов, баннер недоступного движка,
  пакетная постановка в очередь, FTS5-поиск со сниппетами, dHash-дубликаты с чувствительностью 0–16 и
  сохранением SHA-256+dHash в `file_hashes`, раскрываемый «Быстрый захват» (кнопки, хоткеи, ошибка конфликта,
  диалог результата с копированием, обработка `onHotkey`). Карточка «OCR и реквизиты» в хабе «Инструменты»;
  строки в `strings_ru.dart`/`strings_en.dart`.
- **Документация/память:** `ARCHITECTURE.md` §4 (Drift v2/FTS5), §6 (скрипты), §11 (OCR-этап 4);
  `README.md` (возможности, OCR-студия, команды Android-моделей); `docs/AGENTS-MEMORY.md` (Android-мост,
  selective OCR/dHash, CI-модели, тестовые ловушки); `test/fixtures/ocr/README.md`.

**Проверки (локально, 2026-12-27)**

| Проверка               | Команда                                                                                       | Результат                                                                                                                                                                                                                           |
| ---------------------- | --------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Форматирование Dart    | `dart format --output=none --set-exit-if-changed lib test`                                    | PASS (163 файла, 0 changed)                                                                                                                                                                                                         |
| Статический анализ     | `flutter analyze --no-pub`                                                                    | PASS (No issues found)                                                                                                                                                                                                              |
| Flutter-тесты          | `flutter test --no-pub`                                                                       | PASS (**510/510**; +224 к этапу 3: OCR-движки/экспорт/реквизиты/FTS5/dHash/быстрый захват/OCR-студия/Android-адаптер)                                                                                                               |
| Kotlin JVM-тесты       | `cd android && ./gradlew :app:testDebugUnitTest --console=plain --rerun-tasks`                | PASS (BUILD SUCCESSFUL, **103/103** в 12 классах: +45 OCR-мост/геометрия/CTC/JSON/манифест)                                                                                                                                         |
| Guard-проверки         | `node scripts/of-guard.mjs all`                                                               | PASS (6/6; 2 ожидаемых WARN о локальных keystore в `.gitignore`)                                                                                                                                                                    |
| Синтаксис плагинов     | `node .opencode/plugin-syntax-check.cjs .opencode/plugins/*.ts`                               | PASS (`keep-awake.ts`, `learning.ts`, `omniforge-tools.ts`)                                                                                                                                                                         |
| Prettier               | `npx --yes prettier@3 --write "docs/**/*.md" AGENTS.md ARCHITECTURE.md PROGRESS.md README.md` | PASS (без изменений после форматирования)                                                                                                                                                                                           |
| Windows release        | `flutter build windows --release --no-pub`                                                    | PASS (79,0 с; `omniforge.exe` 192 512 Б; quick_capture.cpp скомпилирован MSVC)                                                                                                                                                      |
| Smoke Windows exe      | запуск `omniforge.exe`, 8 с                                                                   | PASS (процесс жив; завершён)                                                                                                                                                                                                        |
| Android release split  | `flutter build apk --release --no-pub --split-per-abi`                                        | PASS (229,7 с; R8 + ONNX Runtime + модели: 84,7 / 96,4 / 107,0 МБ для armeabi-v7a/arm64-v8a/x86_64)                                                                                                                                 |
| Android-модели в APK   | `android/app/src/main/assets/models`                                                          | 10 файлов, 29 743 065 Б (8 ONNX/словарей + manifest/models.sha256); в CI скачиваются и проверяются шагом job `android`                                                                                                              |
| Содержимое release APK | `7za l`, `aapt2 dump permissions/xmltree`                                                     | PASS: модели (10) и `libonnxruntime.so` 36 307 776 Б в arm64 APK; разрешения только `INTERNET`, `REQUEST_INSTALL_PACKAGES`, `CAMERA`, `USE_BIOMETRIC`, `USE_FINGERPRINT`; `TelemetryInitializer`/`ACCESS_NETWORK_STATE` отсутствуют |
| CI GitHub Actions      | run [51981219780](https://github.com/thodstein/omniforge/actions/runs/51981219780)            | PASS: success; guards 34 с, flutter tests 2m47s, Windows 4m3s, Android 9m6s, publish 1m54s → `auto-latest` build 12                                                                                                                 |

**CI-сборка и релиз (push `b4a8237`, 2026-12-27):** первый прогон `51980628011` упал на `flutter-test`:
`windows_ocr_engine_test` проверял сообщение о неверном формате на Linux-раннере, где движок недоступен
(`WindowsOcrEngine` вызывал `_ensureAvailable()` раньше валидации входа); исправлено `b4a8237` (валидация
опций/файла до проверки доступности движка), прогон отменён. Повторный run `51981219780` — **success**,
опубликован `auto-latest` **build 12** (версия 0.1.0, `omniforge_update.json` format 2): universal APK
230 896 885 Б (13 частей CDN по 18 МиБ), split APK `arm64-v8a` 101 134 170 Б (6 частей) / `armeabi-v7a`
88 795 600 Б (5 частей), Windows ZIP 18 148 465 Б, манифест продублирован в ветки `updates` и `dist`.

**Чек-лист Этапа 4 (SPEC §7 Этап 4)**

| Критерий                                                                         | Статус          | Доказательство                                                                                                                                                                                                   |
| -------------------------------------------------------------------------------- | --------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| ONNX Runtime (Windows native / `onnxruntime-android`) и модели PP-OCRv4/v5 RU/EN | PASS            | `windows_ocr_engine_test.dart` (21, реальный exe + модели, CER 0,0973), `rapidocr_protocol_test.dart` (16), Android `OcrEngine` + 45 JVM; PP-OCRv5 rec в v1.1.0 падает — используются v4/v3 (ограничение)        |
| Предобработка: deskew, ориентация, бинаризация                                   | PASS (частично) | `preprocess`: ImageEngine deskew + бинаризация; `doAngle`: cls 0/180 (Windows/Android); деварпинг и авто-90/270 не реализованы (ограничение)                                                                     |
| Текст с нормализацией переносов, таблицы XLSX/CSV, Markdown                      | PASS            | `ocr_text_layout_test.dart`, `ocr_markdown_writer_test.dart`, `ocr_table_extractor_test.dart`, `ocr_xlsx_writer_test.dart`, `ocr_csv_writer_test.dart`, `ocr_jobs_test.dart` (XLSX ZIP, CSV BOM/CRLF), UI-режимы |
| Двухслойный Searchable PDF (невидимый слой)                                      | PASS            | `ocr_searchable_pdf_builder_test.dart` (извлечение текста `mutool -F stext.json`, `/DCTDecode`, bbox), `ocr_jobs_test.dart` (JPEG passthrough, PDF selective OCR), UI-режим                                      |
| Извлечение реквизитов и `.omniforge.json`                                        | PASS            | `rf_validators_test.dart` (49 суммарно с extractor/metadata), `requisites_extractor_test.dart`, `metadata_writer_test.dart`, `ocr_jobs_test.dart` (sidecar/сущности), UI-режим                                   |
| Быстрый захват: Screen OCR по хоткею и буфер обмена (Windows)                    | PASS / BLOCKED  | C++ `/W4 /WX` компиляция, `windows_quick_capture_test.dart` (29), `ocr_tools_test.dart` (захват/хоткей-конфликт/буфер); реальный интерактивный smoke — `BLOCKED`                                                 |
| FTS5-поиск и дедупликация SHA-256 + dHash                                        | PASS            | `fts_search_test.dart`, `ru_text_normalizer_test.dart`, `dhash_test.dart`, миграция v1→v2 (`database_test.dart`), бенчмарк 1000 док./3 мс, `ocr_tools_test.dart` (поиск/дубликаты/`phash`)                       |
| Задания `ocr.*`, пакетный запуск, адаптивные состояния UI                        | PASS            | `ocr_jobs_test.dart` (8: recognize/requisites/tables/searchable/PDF selective/валидация), `ocr_tools_test.dart` (7), хаб/`app_test.dart`, `strings_ru/en` паритет                                                |

**Ограничения этапа**

- **Предобработка:** deskew + бинаризация + классификатор 180° (`doAngle`); деварпинг/разворот книг и
  авто-ориентация 90°/270° не реализованы (ручной поворот — в «Изображениях»); бинаризация этапа 2 без
  адаптивной Sauvola/подавления теней.
- **Модели/нормализация:** PP-OCRv4 det + cls + cyrillic PP-OCRv3 rec + en PP-OCRv4 rec; PP-OCRv5 rec в
  RapidOCR-json v1.1.0 падает `0xC0000409`; `ScriptNormalizer` эвристический (без словаря) — CER ~0,10 на
  фикстуре. Rust-OCR (`rusto-rs`) — кандидат на пилот после RU-CER-бенчмарка, не интегрирован.
- **Таблицы:** эвристика сетки/bbox без `slanet_plus.onnx` (объединённые ячейки/наклонные линии/сложные
  безлинейные таблицы — возможны неточности); XLSX только значения (`inlineStr`), без стилей/формул.
- **Searchable PDF:** только JPEG-фон (PNG перекодируется q85), шрифт Roboto (кириллица/латиница; символы вне
  шрифта пропускаются — `skippedBlocks`), многострочный блок делится по высоте равномерно.
- **FTS5:** без русского стеммера; нормализация lower/`ё→е`, префикс 2–3; `bm25`-ранжирование.
- **Зашифрованные PDF в OCR:** API заданий принимает `password`, UI OCR-студии поле пароля не показывает —
  зашифрованный PDF нужно сначала расшифровать в PDF-студии.
- **Android OCR:** сборка/тесты/JVM-мост проходят; реальный инференс ONNX Runtime, качество детекции/CTC,
  EXIF-повороты, память на 4096 px и распаковка моделей — smoke на устройстве `BLOCKED`; rec-ширина ≤960 без
  нарезки длинных строк; отмена прерывает между стадиями/строками, не внутри `OrtSession.run`.
- **Размер APK:** ONNX Runtime AAR + модели (~29,7 МБ) увеличили split release APK до 84,7–107,0 МБ (было
  34–36 МБ без них), universal APK — до 230,9 МБ (13 частей CDN по 18 МиБ; в CI build 12); `libonnxruntime.so`
  хранится в APK несжатым (36,3 МБ на arm64). In-app обновление скачивает universal APK частями.
- **Быстрый захват:** только Windows; читаются DIB без сжатия (альфа отбрасывается); защищённые рабочие столы/UAC
  могут дать чёрный кадр; интерактивный smoke — `BLOCKED`.
- **Реквизиты:** без реестров ФНС (КПП `NNNN` не сверяется), только перечисленные форматы дат/ОПФ; отрицательные
  суммы/иные падежи месяцев не поддерживаются; sidecar `.omniforge.json` пишется рядом с файлом в открытом виде
  по явному действию пользователя.

### 2026-12-27 — Этап 5. Конвертация документов, книги, медиа и архивы (реализация)

**Что реализовано**

- **Реестр конвертаций и диспетчер.** `lib/core/convert/conversion_registry.dart`: 7 категорий
  (`office/document/book/data/media/email/contacts`), 9 идентификаторов конвертеров, курируемые маршруты
  `input→converter→target` с приоритетом/fallback, алиасы (`jpeg→jpg`, `tif→tiff`, `htm/xhtml→html`, `yml→yaml`,
  `markdown→md`, `text→txt`), составные псевдо-цели (`3cx.wav`, `h264.mp4`, `h265.mp4`, `h265.mkv`, `av1.mp4`),
  без H.266. `convert.file` выбирает первый доступный маршрут (LibreOffice/Pandoc/DjVuLibre/FFmpeg — по
  `isInstalled`/`supportsTarget`, чистый Dart — всегда), коммитит через `.omniforge/temp/<job>/` + SHA-256.
- **Офисные движки.** `DocumentConvertEngine` (`lib/engines/office/office_models.dart`);
  `LibreOfficeEngine` — поиск `engines/LibreOfficePortable/program/soffice.exe` → `engines/soffice.exe` →
  `OMNIFORGE_SOFFICE` → PATH, headless-конвертация с изолированным `-env:UserInstallation` во временном каталоге,
  фильтры Writer/Calc/Impress из ConvertX (`.wps` авто, PDF без фильтра), очистка профиля в `finally`,
  проверка/поиск результата; `PandocEngine` — `-f/-t/-o` + `--standalone`, алиасы форматов, цель PDF запрещена
  (нет XeLaTeX); `DjvuEngine` — `ddjvu -format=pdf|tiff`, probe по баннеру `--help` (код 1 допустим).
- **Книги.** `lib/core/books/`: `BookDocument`/`BookChapter`/`BookAsset` (`toPlainText/toMarkdown/toHtml`),
  `BookHtml` (HTML→Markdown/TXT), `EpubReader` (ZIP/container.xml/OPF spine/NAV/NCX/главы/активы), `Fb2Reader`
  (UTF-8/UTF-16 BOM/windows-1251, секции/эпиграфы/стихи), `BookPdfWriter` (A4, Roboto через `PdfFonts`,
  авто-переносы/пагинация).
- **Данные, кодировки, переименование.** `lib/core/data/`: `StructuredDataCodec`/`StructuredDataConverter`
  (JSON↔YAML↔XML↔CSV↔TSV↔XLSX; свой YAML-кодек block/flow, типизированный XML `<data type="…">`, строгий
  RFC 4180 CSV/TSV, XLSX-ридер sharedStrings/inlineStr/rich text/числа/bool/cached-формулы/листы и запись через
  `XlsxWriter`); `TextEncodingKind` + полные таблицы CP1251/CP866/KOI8-R/ISO-8859-5, BOM/эвристическая детекция,
  `decodeBytes`/`encodeText`/`convertBytes`, LF/CRLF-нормализация; `RenameTemplate` (`{date}`, `{year}`,
  `{counter:03d}`, `{orig_name}`, `{ext}`, `{doc_type}`, `{regex_match:N}`, metadata, транслитерация
  ГОСТ 7.79-2000 система Б, санитизация Windows, план с коллизиями `_2`, `apply` с откатом).
- **Почта, контакты, календарь.** `lib/core/mail/`: `EmlParser` (RFC 5322, encoded-words B/Q, адреса, даты,
  multipart mixed/alternative/related/signed, base64/QP, RFC 2231/5987, charset UTF-8/ASCII/CP1251/1252/KOI8-R/
  ISO-8859-1/5/UTF-16), `CfbReader` + `MsgParser` (MAPI-свойства писем/получателей/вложений), `EmailHtmlParser`,
  `buildEmailPdf` (шапка От/Кому/Копия/Дата/Тема, HTML/plain тело, список вложений, страницы); `saveAttachments`
  с безопасными именами и уникализацией. `lib/core/comm/vcf_ics.dart`: `VcfParser`/`IcsParser` → CSV/XLSX
  (контакты/события, folded строки, QP, несколько карточек/событий).
- **Медиа (FFmpeg).** `MediaEngine`/`FfmpegMediaEngine` (`probeMedia`, `convert`, `extractAudio(codec:)`, `trim`,
  `normalizeLoudness`, `compressToSize`, `extractFrames`, `extractCover`), `ffmpeg_arguments.dart`:
  рецепты ConvertX (аудио-обложки, `-vn`, `-an`, ico ≤256, `3cx.wav` pcm_s16le 8кГц mono, псевдо-кодеки
  h264/h265/av1, h266 → понятная ошибка), 2-pass libx264 до целевого веса с очисткой passlog, stream-copy trim
  и точное перекодирование, EBU R128 `loudnorm`, кадры/обложка, временный intermediate + атомарная подмена.
- **Архивы (7-Zip).** `ArchiveEngine`/`SevenZipEngine`: `listArchive`/`list` (парсер `l -slt`, кириллица
  `-sccUTF-8`), `create` (ZIP/7Z/TAR/GZ/BZ2/XZ, уровень 1–9, пароль, AES-256 для ZIP `-mem=AES256`, 7Z +
  `-mhe=on`, многотомность `-v<bytes>b`, `overwrite=false`), `extract` (выборочно, проверка path traversal/
  симлинков/вхождения в outputDir), `test`; пароли вычищаются из логов/ошибок.
- **Whisper.** `WhisperEngine` (`whisper-cli.exe` + `models/whisper/ggml-small-q5_1.bin` / `OMNIFORGE_WHISPER_MODEL`):
  `WhisperOptions` (язык/потоки/translate/txt/srt/vtt/модель/таймаут), `transcribe` с `-osrt -pp`, парсингом SRT
  и прогресса, очисткой временного каталога; `execute('transcribe')`.
- **XLSX Diff/Merge и Mail Merge.** `XlsxWorkbook.read` (sharedStrings/inlineStr/числа/bool/cached-формулы),
  `XlsxDiff.compare` (позиционный Diff листов/ячеек, отчёт XLSX «Изменения»/«Сводка» + CSV),
  `XlsxMerger.merge` (appendRows по заголовкам / separateSheets / replace), `MailMerge.run` (XLSX + DOCX:
  `{{поле}}`/`{поле}` через склейку `<w:t>`-ранов, XML-экранирование, уникальные имена, предупреждения).
- **Задания.** `lib/features/convert/convert_jobs.dart` + `convert_media_jobs.dart` + `convert_spreadsheet_jobs.dart`
  - `convert_archive_jobs.dart`: `registerStage5JobHandlers` — `convert.file`, `text.encoding`,
    `media.{extractAudio,trim,normalize,compress,frames,cover}`, `speech.transcribe`,
    `spreadsheet.{diff,merge,mailMerge}`, `archive.{create,extract}`; всё через `TempFileManager`/SHA-256/commit,
    пароли не логируются, temp зачищается очередью.
- **Провайдеры и реестр движков.** `lib/core/providers.dart`: `libreOfficeEngineProvider`, `pandocEngineProvider`,
  `djvuEngineProvider`, `mediaEngineProvider`, `archiveEngineProvider`, `whisperEngineProvider`; заменяют generic
  sidecar-спеки в `engineRegistryProvider`, `registerStage5JobHandlers` подключён в `jobQueueProvider`.
- **UI.** `lib/features/convert/document_tools_screen.dart` («Документы и данные», 8 режимов: конвертация по
  реестру с общими целями и проверкой доступности, почта, VCF/ICS, кодировки/переводы строк, переименование с
  предпросмотром/подтверждением, Mail Merge, XLSX Diff/Merge); `lib/features/media_tools/media_tools_screen.dart`
  («Медиа», 8 режимов + баннеры FFmpeg/Whisper); `lib/features/archive_tools/archive_tools_screen.dart` («Архивы»:
  создание/распаковка/просмотр списка с лимитом 200). Хаб «Инструменты» — карточки «Медиа», «Архивы»,
  «Документы и данные»; l10n ru/en (+~214 ключей, паритет), кнопки 48 dp, статичные индикаторы, снекбары.
- **Документация/память:** `ARCHITECTURE.md` §12, `README.md` (возможности/команды/движки), этот журнал,
  `docs/AGENTS-MEMORY.md` (FFmpeg/7za, офис/книги, тестовые ловушки/контракты заданий).

**Проверки (локально, 2026-12-27)**

| Проверка                 | Команда                                                                                                                        | Результат                                                                                                                                   |
| ------------------------ | ------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------- |
| Форматирование Dart      | `dart format --output=none --set-exit-if-changed lib test`                                                                     | PASS (247 файлов, 0 changed)                                                                                                                |
| Статический анализ       | `flutter analyze --no-pub`                                                                                                     | PASS (No issues found)                                                                                                                      |
| Flutter-тесты            | `flutter test --no-pub`                                                                                                        | PASS (**903/903**; +393 к этапу 4: A 81, B 86, C 70, D 48, E 41, F 42, G 18, реестр 7)                                                      |
| Реальные движки в тестах | `flutter test --no-pub test/engines/{media_ffmpeg,archive_sevenzip,office_pandoc,office_djvu,speech_whisper}_engine_test.dart` | PASS локально: FFmpeg/FFprobe 14, 7-Zip 11, Pandoc 3.15 (md→html/docx), ddjvu probe, whisper-cli 1.9.6 (1 с WAV ~8,8 с); на Linux CI — skip |
| Kotlin JVM-тесты         | не изменялись (нативный слой Android без правок)                                                                               | 103/103 по этапу 4                                                                                                                          |
| Guard-проверки           | `node scripts/of-guard.mjs all`                                                                                                | PASS (6/6)                                                                                                                                  |
| Синтаксис плагинов       | `node .opencode/plugin-syntax-check.cjs .opencode/plugins/*.ts`                                                                | PASS                                                                                                                                        |
| Prettier                 | `npx --yes prettier@3 --check ".opencode/**" "docs/**/*.md" AGENTS.md ARCHITECTURE.md PROGRESS.md README.md`                   | PASS                                                                                                                                        |
| Windows release          | `flutter build windows --release --no-pub`                                                                                     | PASS (69,1 с; `omniforge.exe` 192 512 Б)                                                                                                    |
| Smoke Windows exe        | запуск `omniforge.exe`, 8 с                                                                                                    | PASS (процесс жив; завершён)                                                                                                                |
| Android release split    | `flutter build apk --release --no-pub --split-per-abi`                                                                         | PASS (100,8 с; 86,3 / 97,9 / 108,4 МБ = 90 533 772 / 102 642 966 / 113 702 155 Б для armeabi-v7a / arm64-v8a / x86_64)                      |
| CI GitHub Actions        | run [51993571129](https://github.com/thodstein/omniforge/actions/runs/51993571129)                                             | PASS: success; guards 32 с, flutter tests 2m23s, Windows 5m, Android 10m, publish 2m7s → `auto-latest` build 13                             |

**CI-сборка и релиз (push `2457916`, 2026-12-27):** run `51993571129` — **success**, опубликован `auto-latest`
**build 13** (версия 0.1.0, `omniforge_update.json` format 2): universal APK 235 649 585 Б (13 частей CDN по
18 МиБ), split APK `arm64-v8a` 102 642 838 Б (6 частей) / `armeabi-v7a` 90 533 644 Б (5 частей), Windows ZIP
18 886 384 Б, манифест продублирован в ветки `updates` и `dist`.

**Чек-лист Этапа 5 (SPEC §7 Этап 5 + план)**

| Критерий                                                                                                                              | Статус         | Доказательство                                                                                                                                                             |
| ------------------------------------------------------------------------------------------------------------------------------------- | -------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Курируемый реестр конвертаций (ConvertX-идеи), алиасы, composite-цели, приоритет/fallback                                             | PASS           | `test/core/convert/conversion_registry_test.dart` (7), `convert_jobs_test.dart` (выбор маршрута/fallback/ошибки)                                                           |
| Офисные документы DOCX/DOC/ODT/RTF/PPTX/XLSX → PDF/офисные (LibreOffice headless, изолированный профиль, фильтры Writer/Calc/Impress) | PASS / BLOCKED | `office_libreoffice_engine_test.dart` (фильтры/аргументы/ошибки/очистка на fake-runner); реальный LibreOffice локально не установлен — runtime `BLOCKED`                   |
| Лёгкая разметка и офисные тексты через Pandoc (без TeX/PDF)                                                                           | PASS           | `office_pandoc_engine_test.dart`; реальная конвертация markdown→html/docx на pandoc 3.15                                                                                   |
| Книги EPUB/FB2 → Markdown/TXT/HTML/PDF; DjVu → PDF/TIFF                                                                               | PASS           | `books_*_test.dart` (4 файла), `office_djvu_engine_test.dart` (probe/аргументы; реальная конвертация DjVu без фикстуры не запускалась)                                     |
| Данные JSON↔YAML↔XML↔CSV↔TSV↔XLSX; кодировки UTF-8/CP1251/CP866/KOI8-R/ISO-8859-5; LF/CRLF                                            | PASS           | `data_*_test.dart` (6 файлов, 70 тестов), `convert_jobs_test.dart` (encoding/data jobs)                                                                                    |
| Шаблонное переименование (переменные, regex, ГОСТ 7.79-2000, санитизация, коллизии, откат)                                            | PASS           | `data_rename_template_test.dart`, `document_tools_test.dart` (preview/подтверждение/переименование temp-файлов)                                                            |
| Почта EML/MSG → PDF с шапкой/телом/вложениями, HTML/TXT                                                                               | PASS           | `mail_*_test.dart` (4 файла + CFB-синтетика MSG), `comm_vcf_ics_test.dart`, `convert_jobs_test.dart` (PDF+вложения; ручная проверка PDF через mutool)                      |
| VCF/ICS → CSV/XLSX                                                                                                                    | PASS           | `comm_vcf_ics_test.dart`, `convert_jobs_test.dart`                                                                                                                         |
| FFmpeg: перекодирование/кодеки/обложки/3CX, stream-copy trim, извлечение аудио, EBU R128, 2-pass до веса, кадры/обложка               | PASS           | `media_engine_test.dart` (42 чистых), `media_ffmpeg_engine_test.dart` (14 реальных), `media_jobs_test.dart`, `media_tools_test.dart`                                       |
| Архивы ZIP/7Z/TAR/GZ/BZ2/XZ, AES-256, шифрование заголовков 7z, тома, list/extract/test, path traversal                               | PASS           | `archive_engine_test.dart` (19), `archive_sevenzip_engine_test.dart` (11 реальных), `archive_jobs_test.dart`, `archive_tools_test.dart`                                    |
| whisper.cpp: TXT/SRT/VTT, язык/потоки/перевод                                                                                         | PASS           | `speech_whisper_engine_test.dart` (реальные probe + transcribe 1 с WAV), `media_jobs_test.dart` (fake), `media_tools_test.dart`                                            |
| XLSX Diff/Merge, Mail Merge DOCX                                                                                                      | PASS           | `spreadsheet_xlsx_{table,diff,merge}_test.dart`, `spreadsheet_mail_merge_test.dart`, `spreadsheet_jobs_test.dart`, `document_tools_test.dart`                              |
| Задания очереди и UI (3 экрана + хаб + l10n ru/en)                                                                                    | PASS           | `convert_jobs_test.dart`/`media_jobs_test.dart`/`spreadsheet_jobs_test.dart`/`archive_jobs_test.dart` (42), `document/media/archive_tools_test.dart` (18), `app_test.dart` |

**Ограничения этапа**

- **LibreOffice:** локально не установлен — реальная офисная конвертация в PDF не проверялась (`BLOCKED`);
  требуется портативный LibreOffice в `engines/LibreOfficePortable/program/` (или `OMNIFORGE_SOFFICE`/PATH) для
  smoke. На Linux CI/Android движок недоступен; Pandoc покрывает docx/odt/rtf → md/html/txt/json и разметку.
- **Книги:** EPUB/FB2 → MD/TXT/HTML/PDF; вложения EPUB в пакет не извлекаются; MOBI/AZW3 (KF8) и Calibre не
  поддерживаются; DjVu — probe/аргументы/`ddjvu -format=pdf|tiff`, реальная конвертация без фикстуры не проверена.
- **Данные/кодовые страницы:** YAML — подмножество без якорей/тегов/нескольких документов; XML — собственная
  типизированная схема; XLSX-ридер не вычисляет формулы/стили/даты; экспорт XLSX без стилей/формул; KOI8-R не
  содержит `№` (→ `?`, strict → ошибка); детекция однобайтовых кодировок эвристическая.
- **Почта:** MSG проверен на синтетическом CFB, реальный Outlook-файл не проверялся; RTF-тело и встроенные
  MSG-вложения (`AttachMethod=5`) пропускаются; HTML→PDF — без изображений/CSS/кликабельных ссылок.
- **Медиа:** H.266/libx266 отсутствует (понятная ошибка); AV1-псевдо-цель покрыта тестами аргументов (реальное
  кодирование в тестах — h264/h265/аудио); trim stream copy зависит от ключевых кадров; 2-pass `compressToSize`
  поддерживает mp4/mov/mkv/m4v и аудио mp3/m4a/m4b/aac/ogg/oga/opus; lossless/3cx отклоняются; большие файлы не
  профилировались.
- **Архивы:** `7za 9.20` не поддерживает ZSTD и RAR в контракте (`.zst/.zstd` отклоняются); тома только ZIP/7Z,
  gzip/bzip2/xz — один файл; пароль передаётся аргументом `-p` (вычищается из логов, но виден в списке процессов);
  симлинки отклоняются.
- **Whisper:** Windows-only sidecar; модель ~190 МБ не коммитится; реальный smoke 1 с WAV ~8,8 с локально; качество
  текста/галлюцинации на тишине не оценивались.
- **XLSX/Smail Merge:** Diff позиционный; Merge не сохраняет стили/формулы; Mail Merge только DOCX (PDF не
  генерируется), раны сворачиваются в первый `<w:t>`, открытие в Microsoft Word не проверялось (ZIP/XML проверены).
- **Android:** чистый Dart (данные, кодировки, EPUB/FB2, почта, VCF/ICS, XLSX/Mail Merge, переименование) работает;
  sidecar-инструменты (LibreOffice/Pandoc/DjVuLibre/FFmpeg/7-Zip/Whisper) на Android недоступны — UI показывает
  баннеры; runtime на устройстве не проверялся.

### 2026-12-27 — Этап 6. Пайплайны, автоматизация и системная интеграция (реализация)

**Что реализовано**

- **Каталог, модель и валидатор графа.** `lib/core/pipeline/pipeline_catalog.dart`: 32 операции пяти типов узлов
  (`input`/`transform`/`intelligent`/`condition`/`output`), `PipelineParamSpec` (string/text/int/double/bool/enum,
  default/min/max/required), `PipelineNodeTypes`, операции `input.files|directory`, `ocr.recognize|searchablePdf|
tables|requisites`, `convert.file`, `text.encoding`, `image.toSize|resize|convert|preprocess|stripMetadata`,
  `pdf.compress|toPdfA|redact|encrypt|sanitizeMetadata|linearize`, `archive.create|extract`,
  `media.compress|extractAudio|normalize`, `speech.transcribe`, `condition.fileSize|extensionIn|nameMatches|
variableEquals|hasTextLayer`, `output.save|manifest`. `PipelineGraph`/`PipelineNode`/`PipelineEdge` (JSON,
  ветвления `true`/`false`), `PipelineValidator.validate` (дубли id, циклы/петли, достижимость, параметры, связи),
  `PipelineTemplates.all` — 5 шаблонов (`ocr-searchable-pdf`, `pdf-compress-5mb`, `convert-to-pdfa`, `archive-zip`,
  `transcribe-txt-srt`).
- **Исполнитель и задание `pipeline.run`.** `PipelineExecutor` (`lib/core/pipeline/pipeline_executor.dart`):
  последовательное исполнение узлов поверх `JobQueueService.runInline` (изолированный workspace + отмена +
  прогресс/журнал дочернего обработчика), ветвления условий, `output.save` через `TempFileManager.commitFile`
  (SHA-256 + атомарный перенос), `output.manifest` (sidecar `<файл>.omniforge.json`), `variables`/`extracted`
  реквизиты, `stopOnError`, метрики. `lib/features/pipelines/pipeline_jobs.dart`:
  `registerPipelineJobHandlers(queue, pdfEngine: ...)`; вход `pipelineId`/`graph`, `inputs`/`inputPaths`/`source`,
  обязательный `outputDir`, `variables`, `baseDir`, `stopOnError`; ошибка одного входа не валит пакет, пока есть
  успешные; `JobQueueService.runInline` добавлен в ядро очереди; `registerPipelineJobHandlers` подключён в
  `jobQueueProvider`.
- **Drift/БД.** `pipelines` и `watch_folders` (schema v2): `savePipeline`, `pipelineById`, `listPipelines`,
  `deletePipeline`, `setPipelineFavorite`, `favoritePipelines(limit: 5)`, `upsertWatchFolder`, `listWatchFolders`,
  `deleteWatchFolder`, `jobStatistics()` (`lib/core/jobs/job_statistics.dart` — done/failed/cancelled/queued/running,
  вход/выход/экономия, средние длительность/скорость, success rate).
- **UI пайплайнов и статистики.** `lib/features/pipelines/pipelines_screen.dart` (поиск, избранное, CRUD,
  шаблоны, запуск), `pipeline_editor_screen.dart` (canvas с узлами/рёбрами `CustomPainter`, перетаскивание,
  добавление/удаление узлов и связей с валидацией, инспектор параметров, «Проверить»/«Сохранить»/«Запустить»),
  `pipeline_run_dialog.dart` (входы/каталог, `pipeline.run`, снекбар «Открыть задачи», `initialRunFiles`/
  `initialRunOutputDir` для тестов), карточка «Пайплайны» в хабе; `JobStatsHeader` в «Задачах» с автообновлением;
  l10n ru/en (~150 ключей).
- **Горячие папки.** `lib/core/watch/watch_folder_service.dart` + `watch_folder_providers.dart`
  (`watchFolderServiceProvider`): рекурсивный watcher, фильтр расширений, debounce/стабилизация размера
  (`settleMs`), игнор `destDir` и `.omniforge`, постановка `pipeline.run` (`inputs:[path]`, `outputDir: destDir`,
  `watchFolderId`), `lastEventAt`, статусы/ошибки правил, serial-очередь операций, `reload()`/`dispose()`.
  `WatchFoldersSection`/`WatchFolderDialog` (CRUD, папки через FilePicker, dropdown пайплайна, фильтр, settleMs,
  переключатель enabled, статусы/ошибки, reload; без правил сервис не стартует).
- **Профиль `.omniforge-config.json`.** `lib/core/config/profile_codec.dart` (`format: omniforge-profile`,
  `version: 1`, экспорт/импорт настроек с фильтром секретов/`ENC:`, пайплайнов, профилей сжатия, горячих папок;
  атомарная запись; `ProfileImportResult` с предупреждениями; пропуск watch_folder с несуществующим pipeline).
  `ProfileSection` (`lib/features/settings/profile_section.dart`): экспорт (`ProfileCodec.encodeProfile` +
  `FilePicker.saveFile`, имя `omniforge-<timestamp>.omniforge-config.json`), импорт с подтверждением/лимитом 8 МБ/
  сводкой/предупреждениями, инвалидация `settingsProvider`/`apiServerControllerProvider`, `reload()` горячих папок;
  колбэки `saveFile`/`pickFile` для тестов; подключена в `SettingsScreen`.
- **Windows.** `windows/runner/shell_integration.{h,cpp}` + `flutter_window`/`CMakeLists.txt` (сборка `/W4 /WX`):
  запись `HKCU\Software\Classes\*\shell\OmniForge` (каскад, `--pipeline "<id>" "%1"`, топ-5 избранных,
  `SHChangeNotify`), трей (иконка/меню «Показать/Выйти», сворачивание в трей по настройке); канал
  `com.thodstein.omniforge/windows_shell`; Dart `lib/platform/windows_shell.dart` (`WindowsShell`,
  `PipelineMenuItem`, `WindowsShellException`); `IntegrationSection` (тумблеры контекстного меню/трея, настройки
  `integration.contextMenu`/`integration.tray`, «Обновить меню из избранного», русские ошибки); восстановление в
  `IntegrationBootstrap` при старте только при сохранённых `true`.
- **Android.** `ForegroundService.kt` (`dataSync`, `startForeground`/`start`/`update`/`stop`, уведомление),
  `NotificationState.kt`, `ScannerTileService.kt` (QS Tile «Сканер OCR», `OPEN_SCANNER`),
  `lib/platform/android_foreground_service.dart` (канал `com.thodstein.omniforge/foreground`, `openScanner`),
  `MainActivity`/`AndroidManifest.xml` (FGS permissions/services, tile), sync очереди в bootstrap; 8 JVM-тестов
  (`NotificationStateTest` и др.).
- **Документация/память:** `ARCHITECTURE.md` §13, этот журнал, `README.md`, факты в `docs/AGENTS-MEMORY.md`.

**Проверки этапа 6 (локально, 2026-12-27)**

| Проверка                | Команда                                                                                           | Результат                                                                                              |
| ----------------------- | ------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------ |
| Форматирование Dart     | `dart format --output=none --set-exit-if-changed lib test bin tool`                               | PASS (313 файлов, 0 changed)                                                                           |
| Статический анализ      | `flutter analyze --no-pub`                                                                        | PASS (No issues found)                                                                                 |
| Flutter-тесты           | `flutter test --no-pub`                                                                           | PASS (1181 passed, 2 skipped — stress-тесты)                                                           |
| Ядро пайплайнов         | `flutter test --no-pub test/core/pipeline_*_test.dart`                                            | PASS (каталог/валидатор/БД/исполнитель/inline/шаблоны — 48 тестов H)                                   |
| Горячие папки + профиль | `test/core/watch_folder_service_test.dart`, `profile_codec_test.dart`                             | PASS (19 тестов I: watcher/debounce/игнор destDir/reload; экспорт/импорт/секреты/FK)                   |
| UI пайплайнов/настроек  | `test/widget/{pipelines,watch_folders,settings_integration,jobs_stats,profile_section}_test.dart` | PASS (конструктор, CRUD/запуск, watch CRUD, Windows-канал с mocked MethodChannel, статистика, профиль) |
| Windows shell/трей      | `test/platform/windows_shell_test.dart`                                                           | PASS (21)                                                                                              |
| Android FGS             | `test/platform/android_foreground_service_test.dart`                                              | PASS (14 Dart) + 8 Kotlin JVM                                                                          |
| Kotlin JVM-тесты        | `gradlew :app:testDebugUnitTest`                                                                  | PASS (**154/154**, 16 suites, 0 ошибок)                                                                |
| Guard-проверки          | `node scripts/of-guard.mjs all`                                                                   | PASS (6/6)                                                                                             |
| Синтаксис плагинов      | `node .opencode/plugin-syntax-check.cjs .opencode/plugins/*.ts`                                   | PASS                                                                                                   |
| Windows release         | `flutter build windows --release --no-pub`                                                        | PASS (exe 222 208 Б; 23 файла, 46 080 456 Б; процесс жив после запуска 8 с)                            |
| Установщик Inno Setup   | `ISCC.exe` + `/VERYSILENT` установка/запуск/удаление                                              | PASS (см. этап 7: сборка, установка, CLI `--version`, запуск, удаление)                                |

**Чек-лист этапа 6 (SPEC §7 Этап 6 + §5)**

| Критерий                                                                                    | Статус         | Доказательство                                                                                                                                              |
| ------------------------------------------------------------------------------------------- | -------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Графический конструктор пайплайнов (узлы, ветвления/условия, параметры, сохранение, запуск) | PASS           | `pipeline_catalog_test`/`pipeline_validator_test`/`pipeline_executor_test`/`pipeline_database_test`, `pipelines_test` (редактор/запуск)                     |
| Сохранение пресетов в Drift и запуск через `JobQueueService` (`pipeline.run`, `runInline`)  | PASS           | `pipeline_inline_test`, `pipeline_database_test`, `pipelines_test`, `lib/features/pipelines/pipeline_jobs.dart`                                             |
| Watch Folders: debounce, фильтр, автоматический запуск и `.omniforge.json`                  | PASS           | `watch_folder_service_test.dart`, `watch_folders_test.dart`, `output.manifest` в `pipeline_executor`/каталоге                                               |
| Многопоточная очередь с изоляцией ошибок и прогрессом                                       | PASS           | `JobQueueService` (Stage 1/2) + `runInline`, ошибки по входам в `pipeline_executor_test`, `JobStatsHeader`/`jobs_stats_test`                                |
| Windows: контекстное меню HKCU (топ-5 избранных) и сворачивание в трей                      | PASS / BLOCKED | `windows_shell_test` (mock-канал, HKCU/топ-5/ошибки), `settings_integration_test`, Windows release PASS; интерактивная проверка Проводника/трея — `BLOCKED` |
| Android: Foreground Service и Quick Settings Tile                                           | PASS / BLOCKED | `android_foreground_service_test` (14), `NotificationStateTest` + Kotlin-тесты 154/154, merged manifest/компиляция; runtime на устройстве — `BLOCKED`       |
| Профиль `.omniforge-config.json` (экспорт/импорт без секретов)                              | PASS           | `profile_codec_test` (9), `profile_section_test` (4), UI в настройках                                                                                       |

**Ограничения этапа 6**

- Пайплайны исполняют узлы последовательно для каждого входа; мультифайловые операции (`pdf.merge`,
  `spreadsheet.merge`, `image.stitch`, `spreadsheet.mailMerge`) в граф не включены; параллельные ветви одного
  графа не выполняются одновременно.
- Позиции узлов на canvas локальны для редактора; drag мышью реализован, но не автоматизирован в тестах;
  FilePicker-диалоги в widget-тестах не вызываются (пути подставляются/вводятся вручную).
- Windows: single-instance mutex нет; drag-and-drop на иконку трея и Win11 top-меню не реализованы;
  интерактивная работа контекстного меню/трея в Проводнике не проверялась (`BLOCKED`), проверены mock-канал,
  запись/очистка логики и сборка runner.
- Android: FGS-уведомление, плитка Quick Settings, синхронизация очереди и канал `openScanner` проверены
  JVM/Dart-тестами и компиляцией; runtime на устройстве/эмуляторе — `BLOCKED`.
- `WatchFolderService` опирается на `Directory.watch`; сетевые/экзотические ФС могут терять события (помогает
  `reload()`), debounce по размеру/времени не гарантирует целостность файла, который пишется очень медленно
  дольше `settleMs`.
- Профиль не переносит секреты, токен API, PIN, защищённые карточки, журналы, кэши; шаблоны переименования не
  хранятся в БД отдельными сущностями (остаются полем формы).

### 2026-12-27 — Этап 7. Интеграционный слой, стресс-тесты и релиз (реализация)

**Что реализовано**

- **REST/WebSocket API.** `lib/integration/api/{api_config,api_models,local_api_server}.dart` на `dart:io`
  (`HttpServer`/`WebSocketTransformer`, без внешних зависимостей): loopback `127.0.0.1:48920`, LAN-режим
  `0.0.0.0` только с непустым токеном, `Authorization: Bearer`/`X-API-Token`, health открыт, аудит в
  `audit_logs`, лимит тела 1 МиБ, `PathGuard` при `allowedRoots`. Эндпоинты: `GET /health`, `/presets`, `/search`,
  `/jobs/<id>`; `POST /jobs/ocr`, `/convert`, `/pipeline/<id|name>`, `/diff`, `/redact`, `/transcribe`,
  `/mail-merge`, `/verify-signature`, `/merge` (`pdf.merge`), `/compress` (`pdf.compress`, пресеты
  `screen|office|ebook|print|prepress`, `max_size_bytes`/`target_size_kb`, `jpeg_quality`, `dpi`,
  `bitonal_optimize`, `linearize`), `/lan-drop/share`; `WS /events`. 42 теста `api_local_api_server_test` +
  `api_extra_jobs_test` (2: merge/compress).
- **Контроллер и настройки API.** `ApiServerController`/`apiServerControllerProvider`
  (`lib/integration/api/api_providers.dart`): настройки `api.enabled`/`api.allowLan`/`api.port`, токен в `KeyStore`
  (`omniforge.api.token`, генерация `generateApiToken()` при отсутствии, никогда не логируется), последовательный
  перезапуск/остановка, ошибки bind в состоянии, `lanDropShareHandler`, `onDispose → stop()`. `ApiSection`
  (`lib/features/settings/api_section.dart`): статус/адреса/порт/переключатели/токен (SelectableText,
  копирование, регенерация с подтверждением)/обновление/предупреждение об отсутствии TLS; 2 widget-теста с
  реальным bind/занятым портом/регенерацией.
- **CLI.** `lib/integration/cli/{omniforge_cli,cli_api_client,cli_size_parser}.dart` + `bin/omniforge_cli.dart` +
  `tool/omniforge_cli_entry.dart`: команды `health`, `search`, `ocr`, `convert`, `compress`, `merge`, `pipeline`,
  `transcribe`, `diff`, `redact`, `mail-merge`, `verify-signature` (`verify-sig`); флаги `--json`, `--api-url`/
  `OMNIFORGE_API_URL`, `--token`/`OMNIFORGE_API_TOKEN`, `--async`, `--timeout`, `--help`, `--version`; коды 0/1/2/3/4;
  токен не выводится, LAN-URL без токена отклоняется; AOT-сборка через `tool/omniforge_cli_entry.dart` (обход
  build hooks `sqlite3`/`objective_c` в `bin/`): `build/omniforge-cli.exe` **7 038 464 Б**, `--version`/`--help`
  exit 0. 35 CLI-тестов + сквозной `cli_real_api_e2e_test` (3).
- **Android Custom Intents и ContentProvider.** `MainActivity.kt` (каналы `external` и `provider`, копирование
  `content://` в `cache/external_inbox`, очистка), `ExternalIntentParser.kt`, `MiniJson.kt`,
  `ProviderContract.kt`, `ProviderCursorMapper.kt`, `OmniForgeContentProvider.kt` (read-only, permission
  `READ_RESULTS`, `health/jobs/jobs/<id>/presets/search`), манифест (intent-filter
  `RUN_PIPELINE`/`CONVERT`/`OCR`, provider, permission); Dart-обёртки `AndroidExternalIntents`/
  `AndroidContentProviderBridge`; обработка в `IntegrationBootstrap` (`dispatchExternalIntent`,
  `handleContentProviderQuery`/`buildProviderRows`); 43 JVM-теста Q + 24 Dart-теста; merged manifest проверен.
- **LAN Drop и Safe Preview.** `lib/integration/lan_drop/lan_drop_service.dart` (случайный токен ≥256 бит, TTL по
  умолчанию 10 мин, лимит скачиваний 1, `/d/<token>`, `/s/<token>`, отмена/истечение, локальный HTTP-сервер) и
  `lib/features/lan_drop/lan_drop_dialog.dart` (URL-ы, QR `QrCodec.encodePng`, копирование, отмена при закрытии;
  кнопка в «Задачах» для `done`-задач с выходами). `lib/core/preview/safe_preview_service.dart` +
  `SafePreviewScreen` (PDF-страницы через `PdfEngine`, DOCX ZIP/XML, EML/MSG парсеры, предупреждения/вложения,
  без выполнения макросов/ссылок/сети); карточка «Безопасный просмотр» в хабе.
- **Bootstrap/запуск.** `lib/features/integration/app_bootstrap.dart`: `parseStartupArgs` (`--pipeline <id|name>`,
  `--out-dir`, позиционные файлы; Windows runner передаёт `main(List<String> args)`), `dispatchStartupPipeline`,
  `dispatchExternalIntent`, `buildProviderRows`/`handleContentProviderQuery`, `IntegrationBootstrap` вокруг
  `AppShell` в `app.dart`; изолированные шаги (startup args, горячие папки, Windows tray/menu, API если
  `api.enabled=true`, Android FGS sync + `openScanner` → `ScannerScreen`, внешние Intents, ContentProvider-мост);
  ошибки только в `AppLogger`; освобождение подписок/сервисов.
- **Стресс-тесты и аудит.** `test/stress/stress_test.dart` (10 000 файлов и PDF 1200 страниц; запуск
  `OMNIFORGE_STRESS=1 flutter test --no-pub test/stress/stress_test.dart`, иначе skip);
  `test/security/offline_zero_telemetry_audit_test.dart` (5 тестов: зависимости, сетевые клиенты, хосты, домены
  телеметрии, AndroidManifest); чистый след — `temp_file_manager_test.dart` (затирание + удаление, `sweepStale`).
- **Сборки/релиз.** Windows ZIP + установщик Inno Setup `installer/omniforge.iss` (per-user, без UAC, русский
  язык, `lzma2/max`, ярлыки, uninstall); шаги CI: `Build omniforge-cli.exe`, `Ensure Inno Setup`,
  `Build Windows installer (Inno Setup)`, копирование `x86_64` APK; `scripts/generate_update_manifest.mjs`
  дополняет `SHA256SUMS.txt` установщиком и x86_64 APK (вне манифеста автообновления). Локально: `OmniForge-setup-0.1.0.exe`
  **17 625 425 Б** (сборка после финального кода), тихая установка (`/VERYSILENT`), запуск
  `omniforge.exe`/`omniforge-cli.exe --version`, тихое удаление (`unins000.exe`) — PASS.
- **Документация/память:** `ARCHITECTURE.md` §14, `README.md`, этот журнал, `docs/AGENTS-MEMORY.md`.

**Проверки этапа 7 (локально, 2026-12-27)**

| Проверка                   | Команда                                                                                                                        | Результат                                                                                                                                                                                                          |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Форматирование Dart        | `dart format --output=none --set-exit-if-changed lib test bin tool`                                                            | PASS (313 файлов, 0 changed)                                                                                                                                                                                       |
| Статический анализ         | `flutter analyze --no-pub`                                                                                                     | PASS (No issues found)                                                                                                                                                                                             |
| Flutter-тесты              | `flutter test --no-pub`                                                                                                        | PASS (**1181 passed, 2 skipped** — stress; ~4 мин)                                                                                                                                                                 |
| API                        | `flutter test --no-pub test/integration/api_*_test.dart`                                                                       | PASS (config/сервер/merge/compress)                                                                                                                                                                                |
| CLI                        | `flutter test --no-pub test/integration/cli_*_test.dart`                                                                       | PASS (35 + 3 E2E против реального `LocalApiServer`)                                                                                                                                                                |
| Android Intents/Provider   | `flutter test --no-pub test/platform/android_{external_intents,content_provider}_test.dart` + `gradlew :app:testDebugUnitTest` | PASS (24 Dart; 43 JVM Q; всего Kotlin **154/154**)                                                                                                                                                                 |
| Safe Preview / LAN Drop    | `test/core/preview_safe_preview_service_test.dart`, `test/widget/{safe_preview,lan_drop}_test.dart`                            | PASS (14 + 5 + 4)                                                                                                                                                                                                  |
| Bootstrap                  | `test/features/integration/app_bootstrap_test.dart`                                                                            | PASS (14: startup args, external intents, provider rows, dispatch)                                                                                                                                                 |
| Настройки API / профиль    | `test/widget/{api_settings,profile_section}_test.dart`                                                                         | PASS (2 + 4; реальный bind/порт/токен; экспорт/импорт/ошибки/предупреждения)                                                                                                                                       |
| Zero Telemetry аудит       | `flutter test --no-pub test/security/offline_zero_telemetry_audit_test.dart`                                                   | PASS (5/5)                                                                                                                                                                                                         |
| Стресс 10 000 файлов       | `OMNIFORGE_STRESS=1 flutter test --no-pub test/stress/stress_test.dart`                                                        | PASS: создание 2 238 мс, постановка 9 646 мс, обработка 31 714 мс (~315 файлов/с), 10 000 done / 0 ошибок, RSS 215→265 МБ, temp пуст                                                                               |
| Стресс PDF 1200 стр.       | то же                                                                                                                          | PASS: PDF 852 КБ, `info` 78 мс, `pageGeometries` 42 мс, рендер стр. 1 300/600 DPI 165/578 мс, `extractText` последней стр. (1200), RSS 289→290 МБ; все 1200 стр. не рендерились (только метаданные/геометрии)      |
| Guard / плагины / Prettier | `node scripts/of-guard.mjs all`, `plugin-syntax-check.cjs`, `prettier@3 --check …`                                             | PASS (6/6; см. ниже)                                                                                                                                                                                               |
| Windows release            | `flutter build windows --release --no-pub --build-name=0.1.0 --build-number=14`                                                | PASS (exe 222 208 Б, 23 файла, 46 080 456 Б; запуск — жив 8 с)                                                                                                                                                     |
| Установщик Inno Setup      | `ISCC.exe` → `OmniForge-setup-0.1.0.exe`; `/VERYSILENT` install → launch → `unins000.exe`                                      | PASS (17 625 425 Б; install exit 0, CLI `omniforge-cli 0.1.0`, app жив 6 с, uninstall exit 0, каталог удалён)                                                                                                      |
| Android release split      | `flutter build apk --release --no-pub --split-per-abi`                                                                         | PASS (570,2 с: armeabi-v7a 91 814 396 Б, arm64-v8a 103 776 130 Б, x86_64 114 900 855 Б)                                                                                                                            |
| Android release universal  | `flutter build apk --release --no-pub`                                                                                         | PASS (259,3 с: 239 224 093 Б)                                                                                                                                                                                      |
| CLI AOT                    | `dart compile exe tool/omniforge_cli_entry.dart -o build/omniforge-cli.exe`                                                    | PASS (7 038 464 Б; `--version`/`--help` exit 0, 44 строки справки)                                                                                                                                                 |
| CI GitHub Actions          | `.github/workflows/build.yml` (guards + flutter + android + windows + publish)                                                 | PASS: run [52013389892](https://github.com/thodstein/omniforge/actions/runs/52013389892) — success (meta 6 с, guards 31 с, flutter 3m25s, Windows 5m8s, Android 8m57s, publish 1m50s) → `auto-latest` **build 14** |

**Чек-лист этапа 7 (SPEC §7 Этап 7 + §5)**

| Критерий                                                                | Статус         | Доказательство                                                                                                                                                                                               |
| ----------------------------------------------------------------------- | -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Local REST API (HTTP) и WebSocket на Windows, loopback/LAN-токен, аудит | PASS           | `api_local_api_server_test` (42), `api_extra_jobs_test` (2), `cli_real_api_e2e_test` (3); `LocalApiServer`/`ApiServerController`; `api_settings_test` (2)                                                    |
| CLI `--json` с выполнением сохранённых пресетов                         | PASS           | `cli_omniforge_cli_test` (33) + `cli_size_parser_test` (2), `cli_real_api_e2e_test` (3), AOT exe собран; `pipeline --preset id\|name`, коды 0–4                                                              |
| Android Custom Intents (`RUN_PIPELINE`/`CONVERT`/`OCR`)                 | PASS / BLOCKED | `ExternalIntentParserTest` (16 JVM), `android_external_intents_test` (13 Dart), `app_bootstrap_test`, merged manifest/compile; межпроцессный smoke на устройстве — `BLOCKED`                                 |
| Android read-only ContentProvider (`READ_RESULTS`)                      | PASS / BLOCKED | `ProviderContractTest` (11), `ProviderCursorMapperTest` (16), `android_content_provider_test` (11), `handleContentProviderQuery` tests; binder/device smoke — `BLOCKED`                                      |
| Instant LAN Drop (QR, TTL, лимит скачиваний)                            | PASS           | `lan_drop_service_test` (часть 22 M), `lan_drop_test` (4), `api_local_api_server_test` (`/lan-drop/share`), QR `QrCodec.encodePng`                                                                           |
| Safe Preview (PDF/DOCX/EML/MSG, без выполнения макросов/ссылок/сети)    | PASS           | `preview_safe_preview_service_test` (14), `safe_preview_test` (5), карточка хаба и l10n                                                                                                                      |
| Нагрузочное стресс-тестирование 10 000+ файлов                          | PASS           | `stress_test.dart` (10 000 файлов, 0 ошибок, temp пуст, RSS 265 МБ)                                                                                                                                          |
| Стресс PDF 1000+ страниц 300–600 DPI с мониторингом памяти              | PASS           | `stress_test.dart` (PDF 1200 стр., info/geometries всех страниц, рендер стр. 1 в 300/600 DPI, текст стр. 1200; RSS ~290 МБ)                                                                                  |
| Аудит безопасности: «Чистый след» и Zero Telemetry                      | PASS           | `temp_file_manager_test` (затирание/удаление, `sweepStale`), `offline_zero_telemetry_audit_test` (5/5), guard secrets/no-python/stubs 6/6                                                                    |
| Релиз Windows: Portable ZIP + автономный установщик (Inno Setup)        | PASS           | CI run 52013389892: ZIP `OmniForge-windows-x64.zip` 22 451 294 Б (2 CDN-части), установщик `OmniForge-setup-0.1.0.exe` 17 621 918 Б; локально тихая установка/запуск/uninstall PASS                          |
| Релиз Android: APK universal + arm64-v8a, armeabi-v7a, x86_64           | PASS           | CI run 52013389892: universal 239 223 965 Б (13 частей), arm64 103 776 006 Б (6), armeabi-v7a 91 824 268 Б (5), x86_64 114 900 731 Б; `apksigner verify` PASS; AAB не собирается                             |
| Проверка обновлений и релиз                                             | PASS           | `gh release view auto-latest`: манифест format 2, version 0.1.0, build 14 (обновлённые ассеты + parts); ветки `updates`/`dist` опубликованы publish-job'ом; механизм кнопки — Stage 1 (`docs/08_UPDATES.md`) |

**Ограничения этапа 7**

- **Android runtime smoke — `BLOCKED`:** реальные межпроцессные Intents/ContentProvider через binder, FGS-уведомление
  и плитка Quick Settings, LAN Drop-скачивание с телефона на устройстве/эмуляторе не проверялись (только
  JVM/Dart-тесты, merged manifest, компиляция и сборка APK).
- **Windows интерактив — `BLOCKED`:** контекстное меню Проводника и иконка трея проверены unit/mock-тестами,
  сборкой runner и запуском приложения, но без ручного клика в Проводнике/трее; single-instance нет.
- **API/LAN Drop без TLS:** осознанно для доверенной локальной сети; LAN-режим слушает `0.0.0.0` с Bearer-токеном,
  LAN Drop — одноразовые ссылки с TTL/лимитом без шифрования. `shelf` не добавлялся — сервер на `dart:io`
  (`HttpServer`/`WebSocketTransformer`) с сопоставимым контрактом эндпоинтов/ошибок.
- **CLI:** требует запущенный локальный API приложения; AOT-сборка идёт через `tool/omniforge_cli_entry.dart`
  (обёртка над `bin/omniforge_cli.dart`); `verify-signature` с `valid:false` — успешный результат проверки (exit 0);
  справка `--help --json` остаётся текстовой.
- **Установщик:** per-user установка без UAC; по умолчанию в CI `bundle_engines=false` — движки/модели в
  установщик и ZIP попадают только при `bundle_engines=true` (скачивание ~500 МБ + модели Whisper вручную);
  интерактивная установка мышью не проверялась (проверен `/VERYSILENT`).
- **Стресс-тест PDF:** проверяет метаданные/геометрию всех 1200 страниц, рендер первой страницы в 300/600 DPI и
  извлечение текста последней страницы; полный рендер всех 1200 страниц не выполнялся (время/память).
- **CLI/UI-тесты с реальными сокетами:** занимают эфемерный порт loopback (`port: 0`), в CI на Linux могут иметь
  другую скорость; в `test/` по умолчанию 2 stress-теста пропускаются (нужен `OMNIFORGE_STRESS=1`).
- **AAB** не собирается: SPEC §7 Этап 7 п.4 требует APK-архитектуры; universal APK используется автообновлением,
  split APK (`arm64-v8a`, `armeabi-v7a`, `x86_64`) — для ручной установки.

### 2026-12-27 — Этап 6–7. CI green и релиз `auto-latest` build 14

- **Push:** `6b4a410` (`feat(integration): stages 6-7 pipelines, automation, local API/CLI, LAN Drop and release`);
  workflow run [52013389892](https://github.com/thodstein/omniforge/actions/runs/52013389892) — **success** за
  11m16s (2026-12-26 21:46:52Z → 21:58:08Z).
- **Джобы:** meta 6 с; guards 31 с (guard 6/6, синтаксис плагинов, prettier); Flutter analyze & tests 3m25s
  (`analyze` 0, **1181 passed / 2 stress skipped** на Linux); Windows x64 5m8s (release, AOT `omniforge-cli.exe`,
  ZIP с CLI, установщик Inno Setup); Android APK 8m57s (OCR-модели, split по ABI + universal, JVM-тесты,
  `apksigner verify`); Publish 1m50s (Release, манифест, ветки `updates`/`dist`).
- **Release `auto-latest` (build 14, версия 0.1.0, `omniforge_update.json` format 2):** universal APK
  239 223 965 Б (13 частей CDN), `arm64-v8a` 103 776 006 Б (6), `armeabi-v7a` 91 824 268 Б (5), `x86_64`
  114 900 731 Б; Windows ZIP 22 451 294 Б (2 части); установщик `OmniForge-setup-0.1.0.exe` 17 621 918 Б;
  `SHA256SUMS.txt` 575 Б (включает установщик и x86_64 APK, не входящие в манифест автообновления).
- **Ограничения CI-прогона:** Android runtime (Intents/ContentProvider/FGS/плитка) и интерактивный Windows
  shell (трей/контекстное меню) в CI не проверяются; `bundle_engines=true`/модели Whisper в CI не собирались;
  Inno Setup ставится шагом `Ensure Inno Setup` (`choco install innosetup`), если `ISCC.exe` отсутствует.

### 2026-12-27 — Финальная доводка /max: LibreOffice, Android runtime, hardening и AAB

**Что сделано**

- **LibreOffice 26.8.4 реально установлен и проверен.** `scripts/install_libreoffice.ps1` (SHA-256 MSI
  `ee44cbdb…`, `msiexec /a` → `engines/LibreOfficePortable`, без прав администратора); исправлен
  `LibreOfficeEngine.probe()` — консольный `soffice.com` + `--headless --norestore --nolockcheck
--nofirststartwizard -env:UserInstallation=<temp> --version` с очисткой профиля (старый `soffice.exe --version`
  без headless открывал GUI и зависал). Реальный тест `office_libreoffice_real_test.dart`: probe 26.8.4,
  DOCX→PDF, CSV→XLSX→PDF, PPTX (Pandoc)→PDF — PASS (~40 с).
- **Android runtime smoke на эмуляторе** (AVD `lansync36`, android-36 default x86_64, `adb root`, release APK
  `app-release.apk`, build 15):
  - OCR Custom Intent с `--es languages ru,en` (строка, не массив) → `ocr.recognize` done: ONNX Runtime Android,
    confidence 0.8704, 303 символа, 14 блоков, 5 реквизитов, FTS doc #1; файлы `mixed_ru_en_ocr.txt/.md`,
    `.omniforge.json`; `dumpsys` подтверждает `ForegroundService isForeground=true`, `types=0x1` (dataSync),
    после задания сервис остановлен.
  - Legacy Intent `com.omniforge.action.OCR` + `extra_lang=ru` + `extra_output_mode=PLAIN_TEXT` → `language=cyrillic`,
    выходы TXT/MD/JSON (443/448/3390 Б); `CONVERT` CSV→XLSX → `table.xlsx` 2129 Б (converter `data`).
  - Deep link `omniforge://pipeline/missing-preset?...` обработан без падения: в логе
    «Пайплайн «missing-preset» не найден»; `SCAN_DOCUMENT` доставлен; приложение живо.
  - ContentProvider: подписанный тем же release-ключом helper-APK (`READ_RESULTS` `signature`) получил
    `health {status: ok, version: 0.1.0}`, `jobs` (4 задания с `outputs_json`/метриками), `presets` (0),
    `search` (0 строк); shell без permission получает `SecurityException`.
  - Остаточный warning Android 16 `ForegroundServiceTypeLoggerModule` на `startService/stopService` — шум
    фреймворка (тип в `dumpsys` установлен); `extra_return_text` не возвращает ActivityResult (ограничение
    архитектуры, результат доступен через очередь/ContentProvider).
- **API/CLI security & контракт:** строгая канонизация пути до auth (устранён обход `POST /api//v1/jobs/pipeline/...`
  и `GET /api//v1/jobs/...`; `%2F`/`%5C`/`.`/`..`/`\` → 400); обязательный allowlist `api.allowedRoots` для всех
  файловых запросов и `output_dir` (пустой → 403 `path_not_allowed`), UI-секция «Разрешённые каталоги»; кэш
  `/health` (TTL 30 с, single-flight) без `message`/путей; троттлинг 401-аудита, интерфейсы `REST`/`CLI`/`INTENT`/
  `PROVIDER`; закрыта гонка stop/start контроллера; поддержаны `options.deskew/enhance_contrast/detect_tables`,
  `pdfa_level/target_size_kb/rasterize_fallback_dpi` (PDF/A/compress), `date_from/date_to`, `model/model_path` и
  `format(s)` включая `md`, `rules.custom_regex` (32×512, `PdfRedactionPlanner.fromCustomPatterns`); лимиты
  размеров mail-merge/подписей; CLI нормализует пути в абсолютные, добавлены `--out`, `--stamp-out`,
  `--model`, `--model-path`, `--threads`, `--pdfa-level`, `--to pdfa|pdf/a`; `X-OmniForge-Client: cli`.
- **Секреты и профиль:** `PipelineParamSpec.secret`, `PipelineCatalog.redactSecretParamsInGraphJson` (маскирование
  в `/api/v1/presets`, профиле, ContentProvider; `obscureText` в редакторе); транзакционный импорт профиля с
  откатом при ошибке; импорт не применяет `api.*`/`integration.*`/`security.*`/`update.*` (предупреждения).
- **Android hardening:** `READ_RESULTS` → `signature`; `allowBackup=false`/`fullBackupContent=false` +
  `data_extraction_rules.xml`; `POST_NOTIFICATIONS`; `languages` строкой с разделителями; legacy-actions
  (`com.omniforge.action.*`, `SCAN_DOCUMENT`), legacy-extras, deep links `omniforge://pipeline/...`, `ACTION_VIEW`
  файлов; чтение только известных extras с `try/catch Throwable`; фоновое копирование `content://` с лимитами
  (external 200 МиБ/файл, 256 МиБ/итого, ≤100 файлов; share 128 МиБ/файл, 256 МиБ/итого), очистка inbox >24 ч;
  `stop` FGS через `stopService`, `onTaskRemoved`, typed `startForeground`; сериализованный `_applyForeground`;
  `takePending` без потери буфера; аудит `INTENT`/`PROVIDER`; 170 Kotlin JVM-тестов (19 suites).
- **Безопасность документов:** `lib/core/archive/zip_preflight.dart` (central directory preflight: лимиты,
  symlink/ZIP64/encryption → отказ; потоковый `ZLibDecoder(raw:true)` с лимитом) в `SafePreviewService` и
  `MailMerge._loadDocxTemplate`; лимиты файлов шаблонов/подписей; `AppLogger` ротация 5×10 МиБ (`app.log` +
  `app.1..4.log`); `AppDatabase` автоограничение `job_logs` 50k / `audit_logs` 5k / `file_hashes` 5k;
  `AppLifecycleListener.onExitRequested` → `sweepStale()`.
- **PDF/конвертация/аудио/UI:** `ConverterIds.pdfText` (`pdf→txt|md|html`), задание `pdf.extract`
  (`text`/`tables`/`images`/`attachments`, `mutool extract` + `qpdf --list-attachments/--show-attachment` с
  бинарным `ProcessRequest.stdoutFile`, Windows; text/tables на всех платформах) + UI-режим «Извлечение данных»
  с FilterChip-частями; N-up 16 (4×4); CSV/TSV Diff & Merge (предконвертация в XLSX) + UI/подсказки;
  автоиндексация текстовых результатов `convert.file` и `pdf.extract` в FTS5; Whisper — FFmpeg 16 кГц mono PCM WAV,
  `md`, `model`/`modelPath`; Quick Capture декодирует QR до OCR; Windows `WriteContextMenu` пишет пункты в
  `OmniForge\shell\<id>` (каскад Проводника) и очищает default.
- **Сборки/релиз:** Windows release (203 с, `omniforge.exe` 222 208 Б, 22 файла, 46 293 404 Б), CLI AOT
  `omniforge-cli.exe` 7 100 928 Б, установщик `OmniForge-setup-0.1.0.exe` 17 696 331 Б — тихая установка/запуск/
  удаление PASS; Android x64 release APK 177 719 351 Б, **AAB** `app-release.aab` 212 568 711 Б; CI workflow
  дополнен сборкой AAB (`OmniForge-android-universal.aab`, 3 попытки) и checksum в `SHA256SUMS.txt`.

**Проверки (локально, 2026-12-27)**

| Проверка                   | Команда/охват                                                                                                     | Результат                                                                                                                                                                                                                                           |
| -------------------------- | ----------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Форматирование/анализ      | `dart format --output=none --set-exit-if-changed lib test bin tool`; `flutter analyze --no-pub`                   | PASS: 328 файлов, 0 изменений; **No issues found**                                                                                                                                                                                                  |
| Flutter-тесты              | все `test/{core,engines,features,integration,platform,security,widget}` батчами `-j 1`; stress отдельно; CI Linux | PASS: все батчи зелёные (124 API/CLI/профиль/секреты, 71 PDF/convert, 61 LibreOffice/LAN/SafePreview/MailMerge, 95 platform+audit, 25 UI PDF/safe/pipeline, 63 Android bootstrap); CI — **1192 passed, 93 skipped** (Windows/Android-only + stress) |
| Стресс 10 000 файлов       | `OMNIFORGE_STRESS=1 flutter test --no-pub -j 1 test/stress/stress_test.dart`                                      | PASS: создание 5 187 мс, постановка 32 267 мс, обработка 67 189 мс (149 файлов/с), 10 000 done / 0 ошибок, RSS 148.5→200.3 МБ, temp пуст                                                                                                            |
| Стресс PDF 1200 стр.       | то же                                                                                                             | PASS: 851.8 КБ, `info` 263 мс, геометрии 99 мс, рендер 300/600 DPI 345/1219 мс, `extractText` стр. 1200, RSS 147–178 МБ                                                                                                                             |
| Kotlin JVM                 | `gradlew :app:testDebugUnitTest :app:compileReleaseKotlin --max-workers=1`                                        | PASS: 170 тестов / 19 suites, 0 ошибок; release-Kotlin компилируется                                                                                                                                                                                |
| LibreOffice real           | `office_libreoffice_real_test.dart`                                                                               | PASS: probe 26.8.4, DOCX→PDF, CSV→XLSX→PDF, PPTX→PDF                                                                                                                                                                                                |
| Whisper real               | `speech_whisper_engine_test.dart`                                                                                 | PASS: 22 теста; MP3→FFmpeg 16 кГц WAV→whisper→TXT/SRT/MD (реально)                                                                                                                                                                                  |
| Android runtime (эмулятор) | release APK на `emulator-5554` (android-36 x86_64)                                                                | PASS: OCR/legacy/CONVERT/deep link/SCAN_DOCUMENT/FGS/ContentProvider (helper с тем же ключом); см. выше                                                                                                                                             |
| Windows release + setup    | `flutter build windows --release`, `ISCC.exe`, `/VERYSILENT` install/launch/uninstall                             | PASS: exe 222 208 Б, 22 файла; setup 17 696 331 Б; CLI 7 100 928 Б; silent install/launch/uninstall PASS                                                                                                                                            |
| Android AAB/APK            | `flutter build appbundle --release`, `flutter build apk --release --target-platform android-x64`                  | PASS: AAB 212 568 711 Б (202.7 МБ); x64 APK 177 719 351 Б                                                                                                                                                                                           |
| Guard                      | `node scripts/of-guard.mjs all`                                                                                   | PASS 6/6                                                                                                                                                                                                                                            |
| CI GitHub Actions          | run [52072705254](https://github.com/thodstein/omniforge/actions/runs/52072705254)                                | PASS: **success** (14m18s): guards 31 с, Flutter 3m48s (0 issues, 1192 passed / 93 skipped), Windows 4m15s, Android 11m41s (APK+AAB), publish 2m10s → `auto-latest` build 15                                                                        |

**CI и релиз `auto-latest` build 15 (push `ee84d91`, 2026-12-27):** workflow run
[52072705254](https://github.com/thodstein/omniforge/actions/runs/52072705254) — **success** за 14m18s
(2026-12-27T07:05:07Z → 07:19:25Z): Version metadata 4 с; Guards 31 с; Flutter analyze & tests 3m48s
(`analyze` 0, **1192 tests passed, 93 skipped** на Linux — платформенные/движковые skip); Windows x64 4m15s
(release, AOT `omniforge-cli.exe`, ZIP, `Ensure Inno Setup`, установщик); Android APK 11m41s (OCR-модели,
split по ABI + universal + **AAB**, `testDebugUnitTest`, `apksigner verify`); Publish 2m10s (Release, манифест
format 2, ветки `updates`/`dist`). Артефакты `auto-latest` build 15 (0.1.0): universal APK **239 683 969 Б**
(13 частей), `arm64-v8a` **103 924 710 Б** (6), `armeabi-v7a` **92 012 124 Б** (5), `x86_64` **115 049 435 Б**,
**AAB `OmniForge-android-universal.aab` 212 536 775 Б**, Windows ZIP **22 561 005 Б** (2 части), установщик
**`OmniForge-setup-0.1.0.exe` 17 694 172 Б**, `SHA256SUMS.txt` 673 Б (установщик, x86_64 APK и AAB входят в
контрольные суммы, но не в манифест автообновления).

**Ограничения финальной доводки (честно)**

- Интерактивное контекстное меню/трей Windows мышью не проверялись (исправлен ключ реестра `shell\<id>`,
  сборка/юнит-тесты/запуск PASS); Android проверен на эмуляторе, не на физическом устройстве.
- `images`/`attachments` в `pdf.extract` доступны только в Windows-версии (`mutool`/`qpdf`); на Android — text/tables.
- Универсальное слияние не-PDF (DOCX/XLSX/PPTX/изображения) в один PDF не реализовано.
- Scope-токены и webhooks из `INTEGRATION_API.md` не реализованы: один общий Bearer-токен + allowlist каталогов;
  аудит локальный; LAN API/LAN Drop без TLS (доверенная сеть).
- Кастомные ONNX-модели OCR сверх cyrillic/en/mixed через UI не подключаются; очередь без пошаговой паузы и
  Isolate-пула; AAB собирается, но автообновление использует universal APK; `xml`/YAML/архивы сохраняют
  задокументированные ранее ограничения (ZSTD/RAR, H.266, MOBI/AZW3, MSG и т.д.).

## Второй проход /max (2026-12-28)

**Что сделано**

- **Язык интерфейса (ru/en).** `AppSettings.languageCode` (`ui.locale`, нормализация к `ru` при неизвестном
  значении), `SettingsController.setLanguage`, `MaterialApp(locale: Locale(settings.languageCode))`, переключатель
  «Русский/English» в «Настройки → Оформление» (`settings-language`), локализованный `app.startupError`; словари
  `strings_ru.dart`/`strings_en.dart` синхронны (`test/core/l10n_test.dart`), контроллер покрыт тестами.
- **Изображения → PDF.** `ImagePdfWriter.imageBytesToPdf` (`lib/core/image/image_pdf.dart`) и конвертер
  `ConverterIds.imagePdf = 'image-pdf'` (JPEG/PNG/WebP/BMP/TIFF/GIF → одностраничный PDF A4, чистый Dart, работает
  на Windows и Android); UI-подпись и список чистых конвертеров обновлены; тесты `image_pdf_convert_test.dart`.
- **Универсальное объединение в PDF.** `pdf.merge` принимает PDF и не-PDF (DOCX/XLSX/PPTX/ODT/EPUB/FB2/DjVu/
  изображения и др.): не-PDF конвертируются inline через `convert.file` в `_merge_converted` внутри workspace,
  затем склеиваются движком; метрики `inputs`/`converted`/`pages`; `PdfToolsScreen` разрешает выбор этих типов
  в режиме объединения; тексты `pdf.action.merge`/`pdf.tool.merge.desc` обновлены; тест `pdf.merge` с изображением.
- **Scope-based токены API (`INTEGRATION_API.md` § scopes).** `api_tokens.dart` (`ApiScopes`, `ApiScopedToken`,
  нормализация/JSON/лимит 32), `ApiConfig.scopedTokens` + `resolveScopes` (constant-time, основной токен = `jobs:all`),
  проверка области в `LocalApiServer` до диспетчеризации (`403 insufficient_scope`, аудит), статус задания и
  WebSocket доступны любому валидному токену; KeyStore-ключ `omniforge.api.scopedTokens`; создание/отзыв в
  `ApiServerController` с перезапуском; UI в `ApiSection` (список, диалог создания со scope-чекбоксами, отзыв,
  QR-диалог через `QrCodec` для основного и дополнительных токенов).
- **Локальные webhooks (`INTEGRATION_API.md` §2.5).** `webhooks.dart`: `WebhookSubscription`, строгая проверка URL
  (только loopback `127.0.0.1`/`::1`/`localhost` + порт, без userinfo/фрагмента), JSON-настройка `api.webhooks`
  (до 16, секрет ≥ 8 символов), HMAC-SHA256 `X-OmniForge-Signature: sha256=…`, `X-OmniForge-Event`,
  `followRedirects=false`; `JobQueueService.terminalJobs` (broadcast) + `WebhookDispatcher` с последовательной
  доставкой/таймаутом/логированием ошибок без влияния на очередь; JSON-метаданные без входных секретов; старт
  диспетчера в `IntegrationBootstrap` только при наличии подписок и при первом сохранении из UI
  `WebhooksSection` (секция «Настройки → Локальные webhooks»).
- **Оценка времени API.** `estimated_duration_sec` в ответах постановки заданий (`_enqueue`, штамп ЭП) по типу
  задания и размеру первого файла (0.5–600 с).
- **Профиль.** `ProfileCodec.exportProfile` исключает `api.*`/`integration.*`/`security.*`/`update.*` (включая
  секреты webhooks) даже при `extraSettingsWhitelist`; тест на отсутствие `api.webhooks` и секрета в экспорте.
- **Аудит Zero Telemetry.** Разрешённый список HTTP-клиентов Dart дополнен `lib/integration/api/webhooks.dart`
  с обоснованием (только loopback, без редиректов) и тестами валидации.

**Проверки (локально, 2026-12-28)**

| Проверка                      | Команда/охват                                                                                       | Результат                                                                                                                                                                      |
| ----------------------------- | --------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Форматирование/анализ         | `dart format lib test`; `flutter analyze --no-pub`                                                  | PASS: 334 файла, 0 изменений; **No issues found**                                                                                                                              |
| Core + security               | `flutter test --no-pub -j 1 test/core test/security`                                                | PASS: core зелёный; security 5/5 после добавления webhooks в обоснованный allowlist HTTP-клиентов                                                                              |
| Engines                       | `flutter test --no-pub -j 1 test/engines`                                                           | PASS: 267 тестов (реальные Windows-движки)                                                                                                                                     |
| Features + integration        | `flutter test --no-pub -j 1 test/features`; `test/integration`                                      | PASS: 164 + 119 тестов (включая settings, image→PDF, universal merge, scoped tokens, webhooks, controller restart)                                                             |
| Platform + widget             | `flutter test --no-pub -j 1 test/platform`; `test/widget/*` по файлам (малые батчи)                 | PASS: 90 + 79 тестов (api_settings с QR/webhooks, app, document/pdf/media/image/archive/ocr/pipelines/profile/safe_preview/settings_integration/watch_folders/lan_drop)        |
| Стресс (`OMNIFORGE_STRESS=1`) | `flutter test --no-pub -j 1 test/stress/stress_test.dart`                                           | PASS: 2/2 (10 000 файлов; PDF 1200 стр., RSS пик ~220 МБ)                                                                                                                      |
| Kotlin JVM / release-Kotlin   | `gradlew :app:testDebugUnitTest :app:compileReleaseKotlin --max-workers=1`                          | PASS: `BUILD SUCCESSFUL in 6m 2s`                                                                                                                                              |
| Windows release + CLI         | `flutter build windows --release`; `dart compile exe tool/omniforge_cli_entry.dart`                 | PASS: exe 222 208 Б, 22 файла/46 392 108 Б; `omniforge-cli.exe` 7 100 928 Б; `--version` → `omniforge-cli 0.1.0`                                                               |
| Установщик Inno Setup         | `ISCC.exe /DAppBuild=16`; `/VERYSILENT` install → проверка файлов/CLI → uninstall                   | PASS: `OmniForge-setup-0.1.0.exe` 17 730 462 Б; install/uninstall exit 0, каталог удалён                                                                                       |
| Android x64 APK               | `flutter build apk --release --no-pub --target-platform android-x64`                                | PASS: `app-release.apk` 177 850 711 Б (169.6 МБ)                                                                                                                               |
| CI GitHub Actions             | run [52174760174](https://github.com/thodstein/omniforge/actions/runs/52174760174) (push `60fdd3f`) | PASS: **success** 12m34s; guards 37 с, Flutter 3m46s (0 issues, **1210 passed / 94 skipped**), Windows 5m07s, Android 10m15s (APK+AAB), Publish 1m42s → `auto-latest` build 16 |

**CI и релиз `auto-latest` build 16 (push `60fdd3f`, 2026-12-27T21:33:25Z → 21:45:59Z):** workflow run
[52174760174](https://github.com/thodstein/omniforge/actions/runs/52174760174) — **success** за 12m34s:
Version metadata 7 с; Guards 37 с; Flutter analyze & tests 3m46s (`No issues found`, **1210 tests passed, 94 skipped**
на Linux); Windows x64 5m07s (release, AOT `omniforge-cli.exe`, ZIP, установщик Inno Setup); Android 10m15s (APK split

- universal + AAB, JVM-тесты, `apksigner`); Publish 1m42s. Артефакты `auto-latest` build 16 (0.1.0): universal APK
  **240 061 085 Б**, `arm64-v8a` **104 056 070 Б**, `armeabi-v7a` **92 127 100 Б**, `x86_64` **115 180 795 Б**,
  **AAB `OmniForge-android-universal.aab` 212 793 200 Б**, Windows ZIP **22 602 049 Б**, установщик
  **`OmniForge-setup-0.1.0.exe` 17 728 436 Б**, `SHA256SUMS.txt` 673 Б; манифест format 2, build 16.

**Ограничения после второго прохода (честно)**

- Интерактивные контекстное меню/трей Windows и физическое Android-устройство недоступны для проверки (эмулятор и
  юнит/сборки — PASS); LAN API/Drop без TLS (доверенная сеть/VPN).
- Кастомные ONNX-модели OCR сверх cyrillic/en/mixed не подключаются через UI; очередь без пошаговой паузы и
  Isolate-пула; `images`/`attachments` в `pdf.extract` только Windows; AAB не используется автообновлением.
- `bundle_engines=true` в CI не запускался (ветка workflow и скрипт проверены статически); `extra_return_text`
  остаётся без ActivityResult (результат через очередь/ContentProvider).
- Унаследованные ограничения движков: ZSTD/RAR в 7za 9.20, H.266, MOBI/AZW3/KF8, MSG без вложений-конвертеров и
  прочие задокументированные ранее пункты.

## Третий проход /max (2026-12-29)

**Что сделано**

- **Опциональный HTTPS для локального API (закрыто ограничение «LAN API без TLS»).** `api_tls.dart`: собственный
  X.509 v3 RSA-2048 билдер (`pointycastle/asn1` + `CryptoUtils.rsaSign`, `Isolate.run`), SAN DNS (`0x82`) и IP
  (`0x87`), KeyUsage/EKU/BasicConstraints/SAN, SHA-256 отпечаток DER; штатный `basic_utils`-генератор не подошёл
  из-за отказа BoringSSL в разборе его расширений и неверного типа IP-SAN. Сертификат/ключ — в KeyStore
  (`omniforge.api.tlsCertificate`), настройка `api.tlsEnabled`; `ApiConfig.securityContext`, `LocalApiServer`
  (`HttpServer.bindSecure`, `https://` в `loopbackUrl`/`lanUrls`), `ApiServerController.setTlsEnabled` /
  `regenerateTlsCertificate` / автоSAN по интерфейсам, `ApiSection` (переключатель, отпечаток, SAN, срок, копирование
  PEM, перегенерация с подтверждением). CLI: `--ca-cert`/`OMNIFORGE_API_CA_CERT`, `--insecure`, HTTPS-проверка.
- **Single-instance Windows (закрыто ограничение «single-instance mutex нет»).** `main.cpp`: mutex
  `Local\OmniForge.SingleInstance`; повторный запуск пересылает `GetCommandLineW()` в `WM_COPYDATA` (`0x4F463031`)
  первому окну, показывает его и завершается; `ShellIntegration::HandleSecondInstanceCommandLine`
  (`CommandLineToArgvW`, до 64 аргументов) → `onStartupArgs` → `WindowsShell.startupArgsEvents` (фильтрация/лимит)
  → `IntegrationBootstrap` ставит `pipeline.run` (в т.ч. из контекстного меню Проводника) без второго экземпляра.
  Реальная проверка release exe: первый процесс жив, второй завершился с кодом 0, в `app.log` зафиксировано, что
  Dart-обработчик получил пересланные аргументы.
- **Прочее:** `pointycastle` закреплён прямой зависимостью (4.0.0, уже был транзитивным), `android/build/` добавлен в
  `.gitignore`, обновлены README/ARCHITECTURE/память, новые тесты TLS/CLI/UI/controller/single-instance/bootstrap.

**Проверки (локально, 2026-12-29)**

| Проверка                | Команда/охват                                                                                              | Результат                                                                                                                                                                     |
| ----------------------- | ---------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Форматирование/анализ   | `dart format lib test`; `flutter analyze --no-pub`                                                         | PASS: 336 файлов, 0 изменений; **No issues found**                                                                                                                            |
| Core + security         | `flutter test --no-pub -j 1 test/core test/security`                                                       | PASS: **583** теста                                                                                                                                                           |
| Features + integration  | `flutter test --no-pub -j 1 test/features test/integration`                                                | PASS: **289** тестов (включая TLS/HTTPS, CLI `--ca-cert`/`--insecure`, controller, webhooks, app bootstrap)                                                                   |
| API/CLI точечно         | `api_tls`, `api_scoped_tokens`, `api_controller`, `api_config`, `api_local_api_server`, CLI, app_bootstrap | PASS: 65 + 62 теста                                                                                                                                                           |
| Widget + platform       | `test/widget/{app,api_settings,settings_integration,profile_section}`; `test/platform`                     | PASS: **113** тестов (включая HTTPS-переключатель и отображение сертификата)                                                                                                  |
| Windows release + CLI   | `flutter build windows --release`; `dart compile exe tool/omniforge_cli_entry.dart`                        | PASS: exe 224 256 Б, 23 файла/46 476 256 Б; `omniforge-cli.exe` 7 104 512 Б; `--help` содержит TLS-флаги                                                                      |
| Single-instance runtime | два запуска release `omniforge.exe`; второй с `--pipeline`                                                 | PASS: p1 жив, p2 exit 0, в `app.log` — `Аргументы запуска (повторный запуск): Флаг --pipeline требует значение.`                                                              |
| Android x64 APK         | `flutter build apk --release --no-pub --target-platform android-x64`                                       | PASS: `app-release.apk` 177 916 247 Б (169.7 МБ); первый прогон упал из-за повреждённого кэша Gradle transforms, после очистки кэша — PASS                                    |
| Установщик Inno Setup   | `ISCC.exe /DAppBuild=17`; `/VERYSILENT` install → проверка exe/CLI → uninstall                             | PASS: локальный `OmniForge-setup-0.1.0.exe` 17 762 341 Б; install/uninstall exit 0, каталог удалён                                                                            |
| CI GitHub Actions       | run [52339755574](https://github.com/thodstein/omniforge/actions/runs/52339755574) (push `ba8c233`)        | PASS: **success** 12m26s; guards 29 с, Flutter 4m09s (0 issues, **1219 passed / 94 skipped**), Windows 5m24s, Android 8m52s (APK+AAB), Publish 2m47s → `auto-latest` build 17 |

**CI и релиз `auto-latest` build 17 (push `ba8c233`, 2026-12-28T16:44:00Z → 16:56:26Z):** workflow run
[52339755574](https://github.com/thodstein/omniforge/actions/runs/52339755574) — **success** за 12m26s:
Version metadata 5 с; Guards 29 с; Flutter analyze & tests 4m09s (`No issues found`, **1219 tests passed, 94 skipped**
на Linux); Windows x64 5m24s (release, AOT `omniforge-cli.exe`, ZIP, установщик Inno Setup); Android 8m52s (APK split

- universal + AAB, JVM-тесты, `apksigner`); Publish 2m47s. Артефакты `auto-latest` build 17 (0.1.0): universal APK
  **240 274 077 Б**, `arm64-v8a` **104 121 606 Б**, `armeabi-v7a` **92 209 020 Б**, `x86_64` **115 246 331 Б**,
  **AAB `OmniForge-android-universal.aab` 212 996 474 Б**, Windows ZIP **22 651 378 Б**, установщик
  **`OmniForge-setup-0.1.0.exe` 17 757 410 Б**, `SHA256SUMS.txt` 673 Б; манифест format 2, build 17 (в `updates`/raw;
  кэш raw.githack/jsDelivr может отдавать build 16 до обновления).

**Ограничения после третьего прохода (честно)**

- Интерактивные контекстное меню/трей Windows мышью и физическое Android-устройство недоступны; single-instance и
  доставка аргументов проверены реальным запуском release exe, эмулятор в этом проходе не перезапускался.
- LAN Drop остаётся одноразовым HTTP в доверенной сети (HTTPS реализован для LAN/localhost API; LAN Drop идёт на
  отдельном эфемерном порту). Клиенты без `--ca-cert` могут использовать только явный `--insecure`.
- Кастомные ONNX-модели OCR сверх cyrillic/en/mixed через UI не подключаются; очередь без пошаговой паузы и
  Isolate-пула; `images`/`attachments` в `pdf.extract` только Windows; AAB не используется автообновлением.
- `bundle_engines=true` в CI не запускался; `extra_return_text` без ActivityResult; унаследованные ограничения
  движков (ZSTD/RAR, H.266, MOBI/AZW3/KF8, MSG и т.д.) без изменений.

## Четвёртый проход /max (2026-12-29): LAN Drop TLS, пауза конвейера и свои ONNX-модели OCR

**Что сделано**

- **TLS для Instant LAN Drop (закрыто ограничение «LAN Drop остаётся HTTP»).** `ApiTlsCertificate`/`ApiTlsKeys`
  перенесены в `lib/core/security/api_tls.dart`; `LanDropService(tlsContextLoader:)` при включённом HTTPS API
  поднимает `HttpServer.bindSecure` и выдаёт `https://`-ссылки/QR (тот же самоподписанный сертификат), иначе HTTP;
  `invalidateTls()` вызывается при переключении/перегенерации сертификата и перезапускает LAN Drop при следующем
  share. Провайдер `lanDropServiceProvider` читает настройку и KeyStore-сертификат; тест проверяет HTTPS handshake,
  доверие и переключение на HTTP.
- **Пошаговая пауза конвейера + UI очереди (закрыто «очередь без пошаговой паузы»).**
  `PipelineExecutor._waitIfQueuePaused()` перед каждым узлом ждёт снятия `JobQueueService.isPaused` через listener
  и `CancellationToken.whenCancelled` (текущий процесс не прерывается, отмена на паузе бросает
  `CancelledException`). В `JobsScreen` добавлена кнопка «Пауза очереди» / «Продолжить очередь»
  (`jobs-pause-queue-button`), не инициализирующая очередь до нажатия. Тесты: `pipeline_executor_test.dart`
  (пауза между шагами, отмена на паузе), `jobs_stats_test.dart` (UI).
- **Пользовательские ONNX-модели OCR (закрыто «кастомные ONNX-модели OCR через UI не подключаются»).**
  `OcrLanguage.custom` + `OcrOptions.customModelPath/customKeysPath`; UI OCR-студии позволяет выбрать `.onnx`
  (PP-OCR rec, ≤512 МБ) и `.txt`-словарь (≤10 МБ), файлы атомарно копируются в `appData/custom_ocr/` (исходники не
  меняются), job input получает `customModel`/`customKeys`. Windows `WindowsOcrEngine` делает staging-каталог
  (`det.onnx`/`cls.onnx` из models + `rec.onnx`/`keys.txt` пользователя, переиспользование по mtime/size, отдельная
  `RapidOcrSession`, очистка в `dispose`); проверено реальным распознаванием с cyrillic-моделью как custom.
  Android: `OcrLanguage.CUSTOM`, `OcrOptions.custom*`, `OcrController` валидирует аргументы, `OcrPipeline`
  использует пользовательские rec/словарь с базовыми det/cls, `OcrModelStore.loadDictionaryFile` читает TXT без
  копирования в assets-store, `OcrEngine.recSession` кеширует custom-сессии по пути и закрывает их в `close()`.
  Модель должна быть совместима с PP-OCR rec (CTC-выход/словарь).

**Проверки (локально, 2026-12-29)**

| Проверка                      | Команда/охват                                                                                       | Результат                                                                                                                                                                        |
| ----------------------------- | --------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Форматирование/анализ         | `dart format lib test`; `flutter analyze --no-pub`                                                  | PASS: 336 файлов, 0 изменений; **No issues found**                                                                                                                               |
| Core + security               | `flutter test --no-pub -j 1 test/core test/security`                                                | PASS: **585** тестов (включая паузу конвейера, отмену на паузе, l10n)                                                                                                            |
| Features + integration        | `flutter test --no-pub -j 1 test/features test/integration`                                         | PASS: **291** тест (OCR custom в job, LAN Drop HTTPS, TLS API, webhooks, app bootstrap)                                                                                          |
| Engines                       | `flutter test --no-pub -j 1 test/engines`                                                           | PASS: **269** тестов (включая реальный Windows custom OCR через staging)                                                                                                         |
| Widget + platform             | `test/widget/{jobs_stats,ocr_tools,api_settings,app,profile_section}`; `test/platform`              | PASS: **120** тестов (кнопка паузы очереди, OCR-студия, HTTPS API, app, platform)                                                                                                |
| Стресс (`OMNIFORGE_STRESS=1`) | `flutter test --no-pub -j 1 test/stress/stress_test.dart`                                           | PASS: 2/2 (10 000 файлов; PDF 1200 стр.)                                                                                                                                         |
| Kotlin compile + JVM          | `gradlew :app:compileReleaseKotlin :app:testDebugUnitTest --max-workers=1`                          | PASS: `BUILD SUCCESSFUL in 14m 18s` (новый custom-OCR код Android компилируется, тесты зелёные)                                                                                  |
| Windows release               | `flutter build windows --release`                                                                   | PASS: `omniforge.exe` 224 256 Б                                                                                                                                                  |
| CI GitHub Actions             | run [52364974957](https://github.com/thodstein/omniforge/actions/runs/52364974957) (push `dba471b`) | PASS: **success** 12m14s; guards 39 с, Flutter 3m40s (0 issues, **1225 passed / 95 skipped**), Windows 5m13s, Android 9m48s (APK+AAB+JVM), Publish 2m1s → `auto-latest` build 18 |

**CI и релиз `auto-latest` build 18 (push `dba471b`, 2026-12-28T19:06:48Z → 19:19:02Z):** workflow run
[52364974957](https://github.com/thodstein/omniforge/actions/runs/52364974957) — **success** за 12m14s:
Version metadata 4 с; Guards 39 с; Flutter analyze & tests 3m40s (`No issues found`, **1225 tests passed, 95 skipped**
на Linux); Windows x64 5m13s (release, AOT `omniforge-cli.exe`, ZIP, установщик Inno Setup); Android 9m48s (APK split

- universal + AAB, JVM-тесты, `apksigner`); Publish 2m1s. Артефакты `auto-latest` build 18 (0.1.0): universal APK
  **240 356 029 Б**, `arm64-v8a` **104 121 638 Б**, `armeabi-v7a` **92 225 436 Б**, `x86_64` **115 311 899 Б**,
  **AAB `OmniForge-android-universal.aab` 213 067 099 Б**, Windows ZIP **22 672 955 Б**, установщик
  **`OmniForge-setup-0.1.0.exe` 17 769 013 Б**, `SHA256SUMS.txt` 673 Б; манифест format 2, build 18.

**Ограничения после четвёртого прохода (честно)**

- Пользовательская OCR-модель должна быть совместима с PP-OCR rec (вход/выход CTC и формат словаря);
  Android-реализация custom-модели проверена компиляцией/каналом-моком и JVM-тестами, реальный инференс
  пользовательской модели на устройстве/эмуляторе не запускался.
- Очередь без Isolate-пула; `images`/`attachments` в `pdf.extract` только Windows; AAB не используется
  автообновлением; `bundle_engines=true` в CI не запускался; `extra_return_text` без ActivityResult.
- Физическое Android-устройство и интерактивный Windows-трей/меню недоступны; унаследованные ограничения движков
  (ZSTD/RAR, H.266, MOBI/AZW3/KF8, MSG и т.д.) без изменений.

## Пятый проход /max (2026-12-29): Markdown, движки, Android-resources/ActivityResult, Isolate-пул

**Что сделано**

- **Markdown в обе стороны (чистый Dart + Pandoc/LibreOffice на Windows).** Добавлены зависимости `markdown ^7.4.0`
  и `html ^0.15.6`, пакет `lib/core/markdown/` (`HtmlToMarkdown`, `MarkdownConverter`, `MarkdownTables`,
  `DocxToMarkdown`, `PptxToMarkdown`, `MarkdownDocxWriter`, `MarkdownPptxWriter`, `MarkdownEpubWriter`,
  `MarkdownFb2Writer`, `MarkdownPdfWriter`). В MD: HTML, DOCX, PPTX, XLSX, CSV/TSV, JSON/YAML/XML, TXT,
  EML/MSG (шапка/тело/вложения/вложенные письма), PDF, EPUB/FB2/MOBI/AZW3; из MD: HTML, TXT, PDF (Roboto),
  DOCX, PPTX, EPUB 3, FB2, XLSX, CSV/TSV. `ConversionRegistry`: конвертеры `markdown` и `libreoffice-md`
  (промежуточный HTML/XLSX/PPTX для `.doc/.odt/.ods/.odp/.wps/...`), Pandoc-маршруты `pptx/xlsx/tsv/txt → md`,
  `md → pptx`, для `.md` Pandoc пишет `gfm`; `BookHtml._renderTable` исправлен на GFM-раздел.
  UI: почта → Markdown; подписи конвертеров ru/en. `convert.file`: Markdown-ветки, почтовый HTML через
  `EmailHtmlBuilder.build`, книга `md/txt/html` через `OffloadTasks.booksConvert`.
- **MOBI/AZW3/KF8.** `lib/core/books/mobi_reader.dart` (`MobiReader`): PDB/MOBI6 (PalmDOC LZ77, HUFF/CDIC,
  EXTH/обложка/картинки, cp1252/UTF-8/cp1251), KF8/AZW3 (BOUNDARY/FDST/INDX-TAGX skeleton+fragments, pure KF8 и
  комбинированные, fallback на MOBI6), DRM → `BookFormatException`. Маршруты `mobi/azw3/azw/prc → md/txt/html/pdf`,
  `booksConvert` и PDF-ветка `convert_jobs` подключены.
- **Почта: встроенные MSG/EML и RTF.** `msg_parser.dart` рекурсивно разбирает встроенные MSG (`AttachMethod=5`,
  CFB-подхранилища, лимиты 5/100/циклы) в `embeddedMessages` + `.eml`-вложение; `eml_parser.dart` рекурсивно
  разбирает `message/rfc822`/`message/global` (5/8 МиБ/50); `mail_rtf.dart` (LZFu/MELA + RTF→текст/HTML) подключён
  к MSG-телу `0x1009`; `EmailHtmlBuilder.build`/`buildEmailPdf` рендерят вложенные письма (5/20) и
  `displayAttachments`; `emailMessageToEml`; Markdown-письмо рекурсивно выводит вложенные письма.
- **H.266/VVC и 7-Zip 26.06.** Включён `libvvenc` (h266/vvc/libx266/libvvenc → `libvvenc`; `-pix_fmt yuv420p10le`,
  пресеты faster…slower/0..4, `-qp` 0..63 без `-crf`); псевдо-цели `h266.mp4`/`h266.mkv` в реестре/аргументах;
  реальные тесты FFmpeg/ffprobe (`codec_name=vvc`) и декодирование. `fetch_engines.ps1`/`engines.lock.json`:
  7-Zip 26.06 (официальный установщик `7z2606-x64.exe`, bootstrap `7zr.exe`, `7z.exe` + `7z.dll`, SHA-256);
  `SevenZipEngine`: RAR/RAR5 и ZSTD (`.zst/.zstd/.tar.zst/.tar.zstd/.tzst`) — list/test/extract только чтение,
  создание отклоняется понятной ошибкой; `engine_registry`, l10n и archive jobs/UI обновлены (`7z.exe`).
- **Android `pdf.extract` images/attachments.** `PdfToolsController.kt`: `extractImages`, `listAttachments`,
  `extractAttachment` на PDFBox-Android (XObjects/вложенные формы, JPEG passthrough/PNG/JPEG, дедуп, пропуск
  JPX/ImageMask, дерево `/EmbeddedFiles`, лимиты/отмена/запрет перезаписи исходника); `PdfExtractionService` —
  Android-ветка через MethodChannel (`isAndroidOverride` для тестов), на Android `imagesAvailable/attachmentsAvailable`
  = true; `pdf.extract` в UI на Android получает outputDir по умолчанию, `pdf.extract.hint` обновлён.
- **Android ActivityResult для внешних действий (`extra_return_text`).** `ExternalActionActivity` (exported,
  standard, прозрачный трамплин) с intent-filter `RUN_PIPELINE/CONVERT/OCR` (+legacy), `ExternalRequestBridge`,
  `ExternalResultBuilder` (`extra_extracted_text`, `extra_meta_json`, `EXTRA_STREAM` через FileProvider
  `result_inbox/`, `FLAG_GRANT_READ_URI_PERMISSION`/ClipData, `extra_error`+`RESULT_CANCELED`); `MainActivity`
  метод `completeExternalAction`; `ExternalIntentParser`/`ExternalIntent` — `request_id`/`return_text`; Dart
  `handleExternalIntentRequest` ждёт `terminalJobs`, читает текст/sidecar/основной output и вызывает канал.
- **Isolate-пул очереди.** `lib/core/isolate/` (`IsolatePool`, `InlineCpuExecutor`, `isolate_wire`, `isolate_tasks`);
  `JobQueueService(cpuExecutor:)` + `JobRunContext.offloadTask`; `jobQueueProvider` передаёт реальный пул и
  освобождает его. Подключено: `convert.file` (structured data, книги md/txt/html, email parse, image-pdf),
  `convert_spreadsheet_jobs` (structured/xlsx diff/merge), `pdf_jobs` (text.diff, image.diff, pdf.tables,
  N-up/буклет). Отмена убивает воркер и пересоздаёт его; ошибки восстанавливаются с типами; крупные байты через
  `TransferableTypedData`.

**Проверки (локально, 2026-12-29)**

| Проверка                      | Команда/охват                                                              | Результат                                                                                                     |
| ----------------------------- | -------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| Форматирование/анализ         | `dart format lib test`; `flutter analyze --no-pub`                         | PASS: 361 файл, 0 изменений; **No issues found**                                                              |
| Core + security               | `flutter test --no-pub -j 1 test/core test/security`                       | PASS: **654** теста (Markdown core 17, MOBI 17, RTF/EML/MSG/письма, isolate pool, Android external intents)   |
| Features + integration        | `flutter test --no-pub -j 1 test/features test/integration`                | PASS: **312** тестов (Markdown-конвертация, реальные Pandoc/LibreOffice, PDF-extract Android, ActivityResult) |
| Engines                       | `flutter test --no-pub -j 1 test/engines`                                  | PASS: **275** тестов (H.266 реальный FFmpeg/ffprobe, 7-Zip 26.06 RAR/ZSTD, Pandoc GFM)                        |
| Widget + platform             | `flutter test --no-pub -j 1 test/widget test/platform`                     | PASS: **177** тестов (архивы 7z.exe, почта Markdown, PDF-студия, app bootstrap)                               |
| Стресс (`OMNIFORGE_STRESS=1`) | `flutter test --no-pub -j 1 test/stress/stress_test.dart`                  | PASS: 2/2 (10 000 файлов; PDF 1200 стр.)                                                                      |
| Kotlin compile + JVM          | `gradlew :app:compileReleaseKotlin :app:testDebugUnitTest --max-workers=1` | PASS: `BUILD SUCCESSFUL in 48s`; **184 JVM-теста**, 0 failures (20 классов)                                   |
| Windows release               | `flutter build windows --release`                                          | PASS: `omniforge.exe` 224 256 Б (151 с)                                                                       |
| Guard/обвязка                 | `node scripts/of-guard.mjs all`; plugin-syntax; prettier --check           | PASS: 6/6; 3 плагина OK; форматирование OK                                                                    |

**CI и релиз `auto-latest` build 25 (push `115d140`, 2026-12-29T12:36:22Z → 12:51:21Z):** workflow run
[52521968393](https://github.com/thodstein/omniforge/actions/runs/52521968393) — **success** за 14m59s:
Version metadata 7 с; Guards 36 с; Flutter analyze & tests 3m58s (`No issues found`, **1321 tests passed, 99 skipped**
на Linux); Windows x64 4m04s (release, AOT `omniforge-cli.exe`, ZIP, установщик Inno Setup); Android 11m51s (APK
split + universal + AAB, JVM-тесты, `apksigner`); Publish 2m28s. Артефакты `auto-latest` build 25 (0.1.0):
universal APK **244 484 893 Б**, `arm64-v8a` **105 432 450 Б**, `armeabi-v7a` **93 732 856 Б**, `x86_64`
**116 622 711 Б**, **AAB `OmniForge-android-universal.aab` 216 830 406 Б**, Windows ZIP **23 306 314 Б**,
установщик **`OmniForge-setup-0.1.0.exe` 18 216 446 Б**, `SHA256SUMS.txt` 673 Б; манифест format 2, build 25,
`released_at` 2026-12-29T13:08:18Z (после восстановления `auto-latest` перезапуском publish-job'а).

**Путь к зелёному CI и проверка `bundle_engines=true`.** Первый run `52515370367` упал на Linux-специфичном
ожидании `7z.exe` в `archive_engine_test` (исправлено `e45f339`); run `52517339273` прошёл (build 23). Отдельный
`workflow_dispatch` с `bundle_engines=true,publish=false` (run `52517375645`) упал на шаге загрузки FFmpeg:
URL `BtbN/FFmpeg-Builds/.../latest/...` меняется, SHA-256 в lock устарел. В `115d140` источники FFmpeg (immutable
`autobuild-2026-12-25-12-42/ffmpeg-N-130772-g8f210b5753-win64-gpl.zip`, SHA-256 `77e31547…`, 207 974 042 Б),
QPDF v12.4.4, ImageMagick 7.1.2-39, Pandoc 3.15 и whisper.cpp b5907 закреплены на неизменяемых релизных ассетах
(lock синхронизирован). Повторный `bundle_engines=true` run
[52522031836](https://github.com/thodstein/omniforge/actions/runs/52522031836) — **success** (Windows x64 11m09s:
`Fetch portable engines` + release + ZIP + Inno Setup; Flutter 1321 passed / 99 skipped, Guards, Android — PASS):
движки скачаны с проверкой SHA-256, Windows ZIP с движками **469 699 808 Б**, установщик **331 699 913 Б**,
манифест format 2 с частями. `gh workflow run -f publish=false` передал строку `'false'`, которую условие
`inputs.publish` считало истиной, поэтому этот прогон случайно опубликовал экспериментальный build 26; условие
workflow исправлено на явное `== true || == 'true'` (и для `bundle_engines`), а `auto-latest` восстановлен на
build 25 перезапуском publish-job'а run `52521968393`. Итог: `bundle_engines=true` в CI проверен успешно.

**Ограничения после пятого прохода (честно)**

- Пользовательская OCR-модель должна быть совместима с PP-OCR rec; реальный инференс пользовательской модели на
  Android-устройстве не запускался. Android-изменения (PDFBox `pdf.extract`, `ExternalActionActivity`/ActivityResult)
  проверены компиляцией `compileReleaseKotlin`, 184 JVM-тестами PDFBox/Intent/Manifest и Dart-моками канала;
  реальный запуск на физическом устройстве/эмуляторе в этом проходе не выполнялся (ActivityResult на устройстве —
  `BLOCKED`). JPX/JPEG2000 в PDF на Android не поддерживается (PDFBox-Android без gemalto) — пропускается.
- AAB собирается и публикуется, но автообновление по-прежнему использует universal/split APK (AAB не
  устанавливается напрямую — осознанное решение, не ограничение).
- RAR и ZSTD только на чтение (официальный 7-Zip 26.06 не создаёт их); размер распакованного `zst` в `7z l -slt`
  пуст (`size == 0`); `.tar.zst`/`.tar.gz` распаковываются в два шага. H.266 воспроизводится плеерами с VVC.
- Реальные Outlook MSG и MOBI/AZW3-файлы не проверялись: только синтетические CFB/MOBI6/KF8-фикстуры. DRM Amazon
  не поддерживается; RTF-картинки/таблицы/формулы/цвета не рендерятся; в KF8 не экспортируются CSS/SVG-ассеты,
  fixed-layout/`CRES`/page-map/аудио-видео пропускаются; вложенные MSG/EML ограничены глубиной 5 (MSG — 100 писем,
  EML — 8 МиБ/50), рендер вложенных в PDF/HTML — 20 писем. Вложенные письма сохраняются как `.eml`.
- Markdown: сложные DOCX/PPTX (SmartArt, диаграммы, формулы, сноски, многоколоночная вёрстка, картинки) переносятся
  текстом/таблицами без бинарных медиа; изображения в MD остаются ссылками; GFM-таблицы без объединённых ячеек
  (colspan разворачивается пустыми); PDF→MD остаётся текстовым экспортом с разделителями страниц. На Android
  доступны Dart-маршруты (md→pptx есть), на Windows дополнительно Pandoc/LibreOffice.
- Физическое Android-устройство и интерактивный Windows-трей/меню недоступны для ручной проверки; PDF/A остаётся
  структурным экспортом без сертификации veraPDF.

## Шестой проход /max (2026-12-30): PDF-свойства/экспорт/flatten, изображения, OCR-раскладка, медиа-опции, UI-кластер

**Что сделано**

- **PDF-студия — новые возможности движка и заданий.**
  - `PdfEngine`: модели `PdfMetadata`/`PdfMetadataUpdate`, методы `readMetadata`, `updateMetadata`, `flatten`;
    `PdfInfo.metadata`. Windows (`windows_pdf_engine.dart`): чтение Info (`mutool show trailer/Info` + проверка пароля
    `qpdf`), согласованная запись Info + XMP через `mutool run` (`newString`, ASCII-entity XMP), удаление вложений
    `qpdf`, `flatten` через `doc.bake(annots, widgets)` + удаление не-виджет аннотаций. Android
    (`android_pdf_engine.dart` + `PdfToolsController.kt`): каналы `readMetadata`/`updateMetadata`/`flattenPdf` на
    PDFBox `PDDocumentInformation`/XMP, `PDAcroForm.flatten` + `refreshAppearances`, ручное объединение аннотаций
    через appearance-потоки (BBox/Matrix/Rect), удаление не-виджет аннотаций; XFA → `UNSUPPORTED`.
  - Задания: `pdf.metadata` (поля `title/author/subject/keywords/creator/producer/creationDate/modDate` на верхнем
    уровне или в `fields`; `readOnly` → метаданные в `metrics`; `stripAll`, `removeAttachments`; результат
    `*_metadata.pdf`), `pdf.toImages` (`pages` `1-3,5`/`all`, `dpi` 72–600, `format png|jpg`, `quality`, `grayscale`;
    `<base>-page-NNN.<ext>` без перезаписи; лимиты 1000 стр./80 Мп, PNG passthrough), `pdf.flatten`
    (`annotations`, `forms`, `removeAnnotations`; `*_flattened.pdf`). UI PDF-студии: режимы «Метаданные документа»
    (8 полей, очистка Info/XMP, удаление вложений), «PDF → изображения» (страницы/формат/DPI/качество/серый),
    «Объединить аннотации и формы» (3 флага + валидация); подписи ru/en, `job_kind_labels`, `PipelineCatalog` с
    секретным `password`.
- **Изображения: `image.split` и `image.adjust`.** Новые `lib/core/image/image_encoding.dart` (общий разбор
  `keep/jpg/png/webp`, качество, `package:image`), `image_grid_splitter.dart` (равномерные/процентные доли строк и
  колонок без потери пикселей, `_split_rR_cC`), `image_adjustments.dart` (14 пресетов + brightness/contrast/
  saturation/gamma/exposure/hue, порядок «пресет → ручные»). `OffloadTasks.imageSplit`/`imageAdjust` в
  `IsolatePool` (`TransferableTypedData`, отмена kill/пересоздание); обработчики `image.split`/`image.adjust`
  валидируют до чтения и коммитят результаты через SHA-256. UI `ImageToolsScreen`: режимы «Разрезать» (сетка
  1–20, доли, формат/качество) и «Коррекция и фильтры» (пресет, формат, 6 параметров); каталог пайплайнов
  (`image.split` — multiOutput, `image.adjust` с валидатором).
- **OCR: раскладка текста Umi-OCR и игнорируемые области.** `OcrTextLayoutMode` (`none`, `multi_para/line/none`,
  `single_para/line/none`, `single_code`; `auto` → `singlePara`) в `text_layout.dart`: X-Y cut (`GapTree`), учёт
  повёрнутых `polygon`, `reflowWithMode`/`layoutGroups`; `MarkdownWriter` учитывает режим (колонки, строки,
  fenced-код, без переносов). `lib/core/ocr/ocr_regions.dart`: `OcrIgnoreRegion` (валидация 0..1),
  `parseOcrIgnoreRegions` (list/map/JSON), `parseOcrIgnorePercent` 0..40, `buildOcrIgnoreRegions`; фильтр блоков в
  `ocr_jobs.dart` до раскладки/таблиц/реквизитов/FTS/searchable PDF (`ignored_blocks` в метриках). Поля `layout`,
  `ignoreRegions`, `ignoreTopPercent`, `ignoreBottomPercent` — во всех 4 OCR-задачах, `PipelineCatalog` и UI
  OCR-студии (селектор раскладки, поля полос и JSON-областей, валидация).
- **Конвертер: изображения и расширенные медиа-опции.** `ConversionRegistry`: `ConversionCategory.image`,
  `ConverterIds.image`, алиас `aif→aiff`, маршруты изображений (`jpg/png/webp/bmp/tiff/gif/avif/heic/heif/jxl/ico/
tga/ppm/pgm/pbm` → `jpg/png/webp/avif/tiff/bmp/gif/ico/jxl`), новые медиа-контейнеры (`mts/m2ts/3g2/ogv/wmv/
flv/ts/m4v/mpg/mpeg/3gp`, аудио `oga/aiff/wma/amr`) и AMR-ветка FFmpeg (mono 8 кГц, `libopencore_amrnb`,
  5–13 кбит/с). `convert.file`: образные опции `quality`, `maxWidth`/`maxHeight` (алиасы), `stripMetadata`,
  `grayscale`, `autoOrient` через `ImageEngine`; медиа-опции `videoCodec`, `audioCodec`, `crf`, `preset`, `width`,
  `height`, `audioBitrateKbps`, `copyVideo`, `copyAudio`, `fastStart`, `startSeconds`, `durationSeconds` с
  валидацией конфликтов до движка. UI: `DocumentToolsScreen` (движок изображений, поля параметров, валидация),
  `MediaToolsScreen` (секции Видео/Аудио, видеокодек/аудиокодек, пресет, CRF, размеры, битрейт, копирование
  потоков, Fast Start, фрагмент, AMR-подсказка); `PipelineCatalog` дополнен параметрами.
- **UI-кластер (палитра, хаб, задачи, пайплайны).**
  - `tool_catalog.dart` — единый реестр инструментов (id, иконка, ru/en-ключи, категория, ключевые слова);
    `ToolsHomeScreen` — поиск по названию/описанию/ключам, категории-чипы, избранное и недавние в Drift
    (`ui.favoriteTools`/`ui.recentTools`, переход без ожидания записи), бейдж «Только Android» у сканера.
  - `command_palette.dart` + `AppShell`: `Ctrl+K` открывает палитру (вкладки и инструменты, поиск, Enter, Esc),
    `Ctrl+1…4` переключают вкладки, кнопки палитры в rail/хабе/главной.
  - `DashboardScreen`: меню «Открыть в…» для каждого элемента рабочей области (изображения, PDF, OCR, медиа,
    архивы, документы, безопасный просмотр по расширению) и блок «Как начать».
  - `JobsScreen`: локализованные типы заданий (`job_kind_labels.dart`, ru/en), поиск и фильтры (все/активные/
    готовые/ошибки), ETA по прогрессу, отмена/повтор задания, копирование путей/ошибки/лога, подтверждение очистки,
    кнопка паузы очереди.
  - `PipelineEditorScreen`: PopScope-guard несохранённых изменений (сохранить/не сохранять/отмена) + автогенерация
    уникального id узла по операции; `PipelinesScreen`: дублирование пайплайна (`<id>-copy`, «(копия)»).
  - L10n ru/en синхронно расширены; новые ключи покрыты тестом паритета.

**Проверки (локально, 2026-12-30)**

| Проверка                      | Команда/охват                                                                          | Результат                                                                                                                                                         |
| ----------------------------- | -------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Форматирование/анализ         | `dart format lib test`; `flutter analyze --no-pub`                                     | PASS: 374 файла, 0 изменений; **No issues found**                                                                                                                 |
| Core + security               | `flutter test --no-pub -j 1 test/core test/security`                                   | PASS: **724** теста (image split/adjust, OCR layout/regions, PDF catalog, l10n parity; аудит разрешает `ns.adobe.com` как XMP-неймспейс)                          |
| Features + integration        | `flutter test --no-pub -j 1 test/features test/integration`                            | PASS: **339** тестов (конвертер изображений/медиа-опции, PDF jobs metadata/toImages/flatten, OCR, image split/adjust)                                             |
| Engines                       | `flutter test --no-pub -j 1 test/engines`                                              | PASS: **280** тестов (Windows PDF metadata/XMP/flatten, Android-каналы, FFmpeg/7-Zip/Pandoc)                                                                      |
| Widget + platform             | `flutter test --no-pub -j 1 test/widget test/platform`                                 | PASS: **187** тестов (палитра команд, хаб с поиском/категориями/избранным, новые режимы PDF/изображений/OCR/медиа/документов, дублирование пайплайнов, app shell) |
| Стресс (`OMNIFORGE_STRESS=1`) | `flutter test --no-pub -j 1 test/stress/stress_test.dart`                              | PASS: 2/2 (10 000 файлов, 0 ошибок; PDF 1200 стр., рендер 300/600 DPI)                                                                                            |
| Kotlin compile + JVM          | `gradlew :app:compileReleaseKotlin :app:testDebugUnitTest --max-workers=1 --no-daemon` | PASS: `BUILD SUCCESSFUL in 5m37s`; **187 JVM-тестов**, 0 failures/errors (20 классов; +3 PDF metadata/flatten)                                                    |
| Windows release               | `flutter build windows --release`                                                      | PASS: `omniforge.exe` 224 256 Б (132 с; Dart-ассеты обновлены 01:07)                                                                                              |
| Guard/обвязка                 | `node scripts/of-guard.mjs all`; plugin-syntax; prettier --check                       | PASS: 6/6; 3 плагина OK; prettier — All matched files use Prettier code style                                                                                     |

**CI и релиз `auto-latest` build 27 (push `5da36ab`, 2026-12-29T15:10:06Z → 15:25:36Z):** workflow run
[52549107813](https://github.com/thodstein/omniforge/actions/runs/52549107813) — **success** за 15m30s:
Version metadata 5 с; Guards & harness checks 37 с; Flutter analyze & tests 249 с (`No issues found`,
**1428 tests passed, 104 skipped** на Linux); Windows x64 330 с (release, AOT `omniforge-cli.exe`, ZIP
**23 684 189 Б**, установщик **`OmniForge-setup-0.1.0.exe` 18 486 980 Б**); Android 704 с (universal APK
**247 189 005 Б** — 14 частей CDN, `arm64-v8a` **106 219 634 Б**, `armeabi-v7a` **94 798 568 Б**, `x86_64`
**117 475 431 Б**, **AAB `OmniForge-android-universal.aab` 219 223 363 Б**, JVM-тесты, `apksigner`); Publish 198 с.
Артефакты `auto-latest` build 27 (версия 0.1.0, коммит `5da36ab`): `omniforge_update.json` format 2, build 27,
`released_at` 2026-12-29T15:23:00Z, SHA-256 Windows ZIP `341094b9…`, universal APK `ff2e2e49…`; манифест в ветке
`updates` и на `raw.githubusercontent.com/.../updates/omniforge_update.json` — build 27; ветка `dist` содержит
части (`OmniForge-windows-x64.zip.part01` 18 874 368 Б, `OmniForge-android-universal.apk.part14` 1 822 221 Б).

**Ограничения после шестого прохода (честно)**

- Android-изменения (`readMetadata`/`updateMetadata`/`flattenPdf` в `PdfToolsController.kt`) проверены компиляцией
  Gradle/JVM-тестами и Dart-моками; реальное устройство/эмулятор не запускались. AcroForm-часть Android-flatten на
  JVM не тестируется из-за AFM-ассетов (проверка на устройстве — `BLOCKED`); XFA не поддерживается.
- Windows-метаданные зашифрованного PDF сохраняют результат без шифрования (как и другие трансформации); при
  обновлении XMP маркеры PDF/A `pdfaid` не сохраняются; Windows-flatten удаляет аннотации без appearance; запись
  дат — как передано в PDF-строке. `pdf.toImages` только PNG/JPG; лимиты 1000 стр./80 Мп на страницу.
- `image.split`/`image.adjust` не переносят EXIF/ориентацию (чистый decode/encode `package:image`); `format: keep`
  кодирует только jpg/jpeg/png/webp/bmp/gif/tiff, явный формат — jpg/png/webp; анимированные GIF/WebP обрабатываются
  пофреймово, тестами покрыты статические; `image.split` держит все фрагменты в памяти (до 20×20).
- OCR-игнор удаляет блок только целиком внутри области (частичное пересечение сохраняет строку); поворот
  учитывается при polygon-боксах; `single_none`/`multi_none` склеивают строки через разделитель (как в Umi-OCR),
  сырые блоки — режим `none`.
- Медиа: `ogv`/`mpg`/`mpeg` с явным CRF/пресетом ограничены возможностями `libtheora`/MPEG-PS; образные цели
  `avif/jxl/ico` доступны только если `ImageEngine.canEncode` (на Android реально jpg/png/webp); RAR/ZSTD только
  чтение; реальные Outlook MSG и MOBI/AZW3, Android runtime и интерактивный Windows-трей/меню — как в пятом проходе.

## Седьмой проход /max (2026-12-31): компоненты из нашего репозитория, дизайн-система, контент доноров, утилиты, PDF/OCR/медиа/архив/API-доводка

**Что сделано**

- **Компоненты (зависимости) из нашего репозитория.** `lib/core/deps/dependency_catalog.dart` — 9 нейтральных
  пакетов (`archive`, `pdf`, `graphics`, `media`, `documents`, `markup`, `djvu`, `ocr`, `speech`) с нейтральными
  названиями (без брендов сторонних движков); `dependency_manifest.dart` (format 1, проверка
  id/version/sha256/size/имён/URL) и `dependency_installer.dart`: манифест и архивы только с доменов нашего
  репозитория (`github.com`, `raw.githubusercontent.com`, `raw.githack.com`, `cdn.jsdelivr.net`,
  `release-assets.githubusercontent.com`, `objects.githubusercontent.com`), потоковая загрузка с проверкой размера и
  SHA-256, безопасная распаковка только в `engines/` и `models/` (отказ при path traversal, абсолютных путях,
  symlink/не-файлах, пустом архиве, неподдерживаемом корне), маркеры `.omni-deps/<id>.json`, стадии
  manifest/download/verify/extract/done, `installAll` с частичными ошибками. `AppConfig.dependencyManifestUrls`
  (`deps`/`deps-latest`); `dependencyInstallerProvider` в `providers.dart`. `engines_section.dart` переписан:
  «Компоненты», кнопки «Установить» у каждого отсутствующего компонента и «Установить все», прогресс/этапы/проценты,
  ошибки, SnackBar, обновление `engineHealthProvider`; бренды сторонних движков убраны из всех видимых строк UI
  (компоненты, конвертеры, OCR/медиа/архивы/PDF-подсказки) в ru/en. `scripts/pack_dependencies.ps1` пакует
  `of-dep-<id>.zip` и `dependencies.json`, `.github/workflows/publish-deps.yml` (workflow_dispatch) публикует
  Release `deps-latest` и манифест в ветку `deps`. Zero Telemetry аудит: `dependency_installer.dart` добавлен в
  разрешённые HTTP-импортёры (сеть только по явной кнопке, только наши хосты); манифест-URL перенесены в
  `AppConfig`. `mime: ^2.0.0` — прямой зависимостью (для multipart API).
- **Дизайн-система «рабочий стол мастера» и редизайн UI.** `lib/core/theme/app_theme.dart`: `AppTheme`,
  `OmniTokens`/`OmniSpace` (`ThemeExtension`), прохладная бумажная поверхность, индиго-чернила, янтарный сигнал,
  бирюза, светлая/тёмная темы; Montserrat (заголовки, `assets/fonts/`, происхождение — `assets/fonts/DONORS.md`) +
  Roboto. `lib/core/widgets/omni_components.dart`: `WorkspaceHeader`, `SurfacePanel`/`SurfaceTone`,
  `StatusPill`/`PillTone`, `IconTile`/`IconTileTone`, `SectionTitle`, `EmptyHint`, `MetricTile`, `ActionTile`,
  `OmniBrandMark`, `KeyboardHint`. `AppShell`: расширенный rail 232 px с брендом, кнопкой палитры (`Ctrl+K`) и
  блоком «Локальный режим»/версией; компактный rail и `NavigationBar` на узких сохранены (`Ctrl+1…4`,
  `IndexedStack`). `DashboardScreen`: hero-панель с CTA «Добавить файлы», drop-зона, очередь, «Быстрые пресеты»
  (карточки из XML File Converter → `convert.file`), «Подборки», «Совет», «Форматы» (шторка-справочник
  `format_catalog_sheet.dart` с поиском/семействами), «Быстрые инструменты». `ToolsHomeScreen`: подборки,
  счётчики, поиск/фильтры/сброс; `tool_catalog.dart`: категория `utilities` (`checksum`, `qr`, `text`).
  `JobsScreen`: `StatusPill`, поиск/фильтры, ETA, открытие папки результата (Windows `explorer.exe /select`,
  fallback), «Изменение размера» (`formatJobSizeChange`), метрика «Доля экономии» (`JobStatsHeader`).
  `SettingsScreen`: адаптивная навигация по разделам с якорной прокруткой. Тесты: `test/widget/redesign_test.dart`
  (hero/пресеты/подборки/советы/форматы/ошибка загрузки/задачи/адаптивность 430/1000/1200).
- **Контент доноров как реальные данные.** `lib/core/content/donor_content.dart` (`kDonorSources`,
  `kToolCollections`, `kDonorTips`, `donorLanguage`), `fileconverter_presets.dart` (`FileConverterPresetCatalog`,
  разбор XML из `assets/donor/fileconverter/` в параметры `convert.file`, фильтрация по расширениям),
  `format_catalog.dart` (`kFormatFamilies`, каталог расширений ConvertX/VERT). `assets/donor/fileconverter/*.xml`,
  `assets/fonts/Montserrat-*.ttf`, `assets/fonts/DONORS.md` — происхождение и лицензии зафиксированы.
- **Офлайн-утилиты.** `lib/features/utilities/`: контрольные суммы MD5/SHA-1/SHA-256/SHA-512 для текста и файла
  (чанками), шестнадцатеричное сравнение и копирование; QR — генерация PNG с настройками коррекции/масштаба,
  распознавание изображения, вставка из буфера, сохранение и ошибки; текстовые инструменты — статистика
  символов/слов/строк/UTF-8 байт, регистр, очистка строк (пустые/пробелы/дубликаты/сортировка), Base64 и URL
  encode/decode, обмен ввода/вывода. 6 widget-тестов.
- **PDF-студия.** `parsePdfPageRanges` понимает `End/end/конец` и открытые диапазоны (`7-End`, `8-`); `pdf.split`
  получил `bookmarkDepth` 1..6 (0/нет — все уровни) в задании, `PipelineCatalog` и UI
  (`pdf-split-bookmark-depth`); редактор страниц переведён на `ReorderableListView` с drag-handle
  (`ReorderableDragStartListener`, `editor-page-item-<id>`).
- **OCR.** `ocr.recognize` параметр `docx` (bool, по умолчанию false) → `<base>_ocr.docx` через
  `MarkdownConverter.toDocx`/`MarkdownDocxWriter` с SHA-256-коммитом и sidecar `docx_file_path`, переключатель
  `ocr-export-docx`; `PipelineCatalog` — `docx`. Реквизиты: падежи месяцев, суффиксы дней, однозначные даты,
  валюты, НДС в скобках.
- **Медиа и изображения.** `ffmpeg_arguments.dart`/`ffmpeg_media_engine.dart`/`MediaEngine`: `frameRate` (1..240) и
  `sampleRate` (8000..192000) в `convert.file` и `MediaConvertTuningSupport.convertWithTuning` (+ UI
  «Частота кадров»/«Частота дискретизации» с валидацией); `image_engine.dart` (`kImageResizeModes`,
  `computeSideResizeTarget`), ImageMagick/Android-кодеки, `image_jobs.dart` и UI: режимы «По длинной/короткой
  стороне» (`longSide`/`shortSide`).
- **Архивы и каталог пайплайнов.** `archive.create` `batchPerInput: true` — отдельный архив на каждый элемент
  (файл/папка), уникализация имён через `planOutputPath`, тома/пароль/шифрование заголовков, GZ/BZ2/XZ; UI
  `SwitchListTile` («Каждый элемент в отдельный архив») и валидация. `PipelineCatalog` закрывает все
  зарегистрированные обработчики заданий: PDF (merge/split/decrypt/watermark/pageNumbers/bates/signatureStamp/
  fillForm/diff/print/qrSplit/qrSheets/repair/extract/validatePdfA/pagePlan), изображения (crop/rotate/identify/
  deskew/binarize/updateMetadata/stitch/contactSheet), медиа (trim/frames/cover), речь (`md`/`modelPath`), таблицы
  (diff/merge/mailMerge), архив (`batchPerInput`), `multiOutput`/`passInputsList`, валидаторы и секретные пароли.
- **Локальный API.** `api_multipart.dart`/`api_job_form.dart`: потоковый `multipart/form-data` для всех
  job-эндпоинтов и универсального `POST /api/v1/jobs` (JSON и multipart; `kind` + нормализация snake_case,
  allowlist безопасных job-kind, проверка путей/allowlist каталогов, лимиты 512 МиБ на файл/1 ГиБ на запрос,
  очистка имён от traversal/зарезервированных имён, временный каталог `api_uploads/upl_<uuid>`, очистка после
  терминального статуса/TTL/ошибки/старта). WebSocket дополнительно эмитит алиасы `JOB_STARTED`,
  `PROGRESS_UPDATED`, `JOB_COMPLETED`, `JOB_FAILED`, `JOB_CANCELLED` с тем же payload/timestamp.
- **Тесты и локализация.** ru/en синхронно пополнены (компоненты, OCR DOCX, PDF-закладки, медиа-частоты,
  resize-стороны, архивный batch, utilities, редизайн); обновлены ожидания виджет-тестов под нейтральные названия;
  `test/core/dependencies_test.dart`, `test/widget/engines_section_test.dart`, `test/widget/redesign_test.dart`,
  `test/widget/utilities_tools_test.dart`, `test/core/pdf_plan_codec_test.dart`,
  `test/features/convert/archive_batch_test.dart`, `test/integration/api_multipart_test.dart`,
  `test/integration/api_generic_jobs_test.dart` и расширенные существующие тесты.

**Проверки (локально, 2026-12-31)**

| Проверка                      | Команда/охват                                                              | Результат                                                                                                 |
| ----------------------------- | -------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- |
| Зависимости                   | `scripts/flutter_pub_get.ps1`                                              | PASS: `mime 2.1.0` прямой, 9/9 Windows plugin junctions                                                   |
| Форматирование/анализ         | `dart format lib test`; `flutter analyze --no-pub`                         | PASS: 396 файлов, 0 изменений; **No issues found!** (16.9 с)                                              |
| Core + security               | `flutter test --no-pub --no-test-assets -j 1 test/core test/security`      | PASS: **745** тестов (deps/манифест/установка/traversal/пресеты/форматы, PDF-план, l10n parity, аудит)    |
| Engines                       | `flutter test --no-pub --no-test-assets -j 1 test/engines`                 | PASS: **283** теста                                                                                       |
| Features                      | `flutter test --no-pub --no-test-assets -j 1 test/features`                | PASS: **229** тестов (медиа frameRate/sampleRate, image long/short, OCR DOCX/реквизиты, PDF, архив batch) |
| Integration                   | `flutter test --no-pub --no-test-assets -j 1 test/integration`             | PASS: **138** тестов (API multipart/generic/WS-алиасы, CLI, LAN Drop, webhooks)                           |
| Platform + widget             | `flutter test ... test/platform`; `... test/widget`                        | PASS: platform **96**; widget **108** (`ocr_tools_test` 9/9 дважды после стабилизации)                    |
| Стресс (`OMNIFORGE_STRESS=1`) | `flutter test --no-pub --no-test-assets -j 1 test/stress/stress_test.dart` | PASS: 2/2 (10 000 файлов; PDF 1200 стр., 300/600 DPI)                                                     |
| Windows release               | `flutter build windows --release`                                          | PASS: `data/app.so` 21 218 264 Б обновлён (256.7 с), `omniforge.exe` 224 256 Б                            |
| Guard/обвязка                 | `node scripts/of-guard.mjs all`                                            | PASS: 6/6 OK (+2 WARN локальные ключи в `.gitignore`)                                                     |
| Kotlin/Gradle                 | не запускался в этом проходе                                               | N/A: `android/` не менялся (CI Android-джоба зелёная; локально в прошлом проходе 187 JVM-тестов PASS)     |

**CI и релиз `auto-latest` build 28 (push `14f2273`, 2026-12-30T16:43:53Z → 16:56:15Z):** workflow run
[52794586932](https://github.com/thodstein/omniforge/actions/runs/52794586932) — **success** за 12m22s:
Version metadata 5 с; Guards & harness checks 32 с; Flutter analyze & tests 233 с (`No issues found` + все
Linux-тесты зелёные); Windows x64 392 с (release, AOT `omniforge-cli.exe`, ZIP **24 255 880 Б**, установщик
`OmniForge-setup-0.1.0.exe` **18 863 673 Б**); Android 545 с (universal APK **249 806 158 Б**, `arm64-v8a`
**107 198 387 Б**, `armeabi-v7a` **95 973 929 Б**, `x86_64` **118 454 184 Б**, AAB **221 360 867 Б**,
Kotlin/JVM-тесты, `apksigner`); Publish 161 с. Артефакты `auto-latest` build 28 (0.1.0, `released_at`
2026-12-30T16:53:49Z): `omniforge_update.json` format 2, Windows SHA-256 `e05293da…`, universal APK `9b54f6f1…`,
arm64 `242bc13b…`, armv7 `0fc77af8…`.

**Публикация компонентов (`deps-latest` + ветка `deps`, run
[52796976479](https://github.com/thodstein/omniforge/actions/runs/52796976479), 6m9s — success):**
Release `deps-latest` (**Pre-release**, `Latest` остался `v0.1.0`): 9 архивов `of-dep-<id>.zip` + `dependencies.json`;
ветка `deps` — манифест format 1 (9 пакетов): `archive` 1 159 932 Б, `pdf` 36 015 225 Б, `graphics` 14 612 489 Б,
`media` 140 836 313 Б, `documents` 532 430 708 Б, `markup` 46 141 266 Б, `djvu` 1 052 061 Б, `ocr` 33 901 972 Б,
`speech` 189 940 465 Б. Манифест отдаётся через raw.githack/raw.githubusercontent/jsDelivr (одинаковые 9 пакетов и
SHA-256) и GitHub Release; проверены скачиванием `of-dep-archive.zip`, `of-dep-djvu.zip`, `of-dep-speech.zip`
(размер и SHA-256 совпали с манифестом; внутри только `engines/` и `models/`, в speech/djvu — runtime DLL
`msvcp140`/`vcruntime140*`). Первый запуск `52794625643` упал на публикации: в pwsh `try/catch` не ловил
non-zero exit `gh release view`, из-за чего `gh release upload` шёл в несуществующий релиз; исправлено проверкой
`$LASTEXITCODE`, `--prerelease`, проверками обязательных файлов в `pack_dependencies.ps1` и добавлением runtime DLL
(`vcomp140` для graphics, `msvcp140`/`vcruntime140*` для speech/pdf/djvu).

**Ограничения седьмого прохода (честно)**

- Компоненты опубликованы (`deps-latest`, ветка `deps`), манифест/архивы и SHA-256 проверены; реальная установка
  крупных пакетов (`documents` 532 МБ, `media` 141 МБ, `speech` 190 МБ) через кнопки UI на рабочем столе/устройстве
  не выполнялась (сетевой путь и UI покрыты тестами с `MockClient`, архив `speech` скачан и сверён вручную);
  загрузка `documents` требует времени и свободного места (~1,6 ГБ после распаковки).
- Android-рантайм и интерактивный Windows-трей/Explorer по-прежнему недоступны локально (`BLOCKED`); Android-код
  в этом проходе не менялся.
- UI-проверка выполнена widget-тестами (430/1000/1200 px, ru/en, состояния загрузки/пусто/ошибка) и сборкой
  Windows release; ручной визуальный аудит на реальном устройстве/рабочем столе не выполнялся.
- `PipelineCatalog` описывает списочные/объектные параметры (`sources`, `inputs`, `parts`, `plan`, `values`)
  multiline-строками — конструктор графа не поддерживает JSON-типы параметров; `passInputsList` передаёт входящие
  файлы по одному, многофайловая группировка в пайплайне остаётся ограничением.

## Восьмой проход /max (2027-01-01): P0-исправления по аудиту, донорские пресеты, редизайн рабочего пространства

**Что сделано**

- **P0-безопасность/данные.** PII/кастомная редакция PDF — вся строка (`pdf_redaction_planner.dart`); подписи PDF
  без окна ±8 КБ (`pdf_signature_extractor.dart`: hex любой длины, literal-строки, ObjStm, несколько подписей);
  API-allowlist закрывает `customModel`/`customKeys` и path-параметры inline-графа `pipeline.run`, проверяет
  `outputDir`/`variables`, троттлит `invalid_path`, ограничивает `offset` ≤ 10000, отклоняет `target_size_kb` +
  PDF/A (`local_api_server.dart`, `api_job_form.dart`); `TempFileManager.sweepStale` защищает активные задания,
  `api_uploads`, `updates`; fan-in многофайловых узлов пайплайна (`pipeline_executor.dart`), валидаторы минимума
  (`pipeline_catalog.dart`), `pdf.metadata readOnly` через `allowNoOutputs`; `profile_codec.dart` валидирует графы
  и `params_json`; `DependencyInstaller` — лимиты распаковки/zip-bomb, staging в `tempDir`, запрет `.omni-deps`/
  скрытых путей, откат, проверка редиректов, лимиты манифеста, исправленные `readRecords`/`isPackageInstalled`;
  `UpdateManifest`/`UpdateService` — строгий format 2, обязательные size>0/sha256, удаление temp, фактический
  `usedMirror`.
- **P0-движки.** Android: честная ошибка `linearize`, `compressOnce` сохраняет метаданные/вложения, radio по
  export value с ошибкой, XMP-слияние с `pdfaid`; `NativeImageProcessor` без даунсэмплинга >4096 px (`maxLongSide=0`,
  `targetWidth/Height`, OOM-ошибка, `ImageDecodeMath`); Windows PDF: radio заполняются, `fillFormWithReport`
  (`fields_unfilled`), XMP-слияние и `pdfaid`, `nonEmbeddedFonts`; PDF/A-валидатор без ложных срабатываний,
  `structuralOnly/certified:false`; печатные раскладки 200 DPI (72–600); `image_encoding.dart` — EXIF-ориентация
  (bakeOrientation), `image_jobs` — `canEncode`/JPEG-only `updateMetadata`; `ConversionRegistry` + `format_catalog`
  синхронизированы (RAW/XCF/SVG/PSD); `media.trim` `durationSeconds` — длительность; H.266 probe `libvvenc`;
  `app_bootstrap` CONVERT Intent — все пути + `pdfa`; LAN Drop — без молчаливой деградации HTTPS→HTTP
  (`LanDropTlsUnavailableException`, `providers.dart`); OCR — плотностной порог текстовых страниц +
  `forceOcr`/`skipPagesWithText`, Searchable PDF copy/overlay/raster без растеризации цифровых страниц, JSONL,
  TXT-по-страницам, вертикальные колонки, честные метрики таблиц.
- **Доноры.** Скопированы все 76 пресетов FileConverter (`assets/donor/fileconverter/Settings.default.xml`) + 3
  образца; парсер/маппер расширен (`OutputFileNameTemplate` с рендером примера, `InputPostConversionAction`,
  `FFMPEGCustomCommand`, параметры видео/аудио/GIF/изображений) — 79 пресетов; матрица `docs/09_DONORS.md`;
  исправлены `kDonorSources`; атрибуция перенесена в «О программе», из рабочего UI удалена.
- **UI/UX.** Roboto как UI-шрифт (400/700), Montserrat — заголовки; контраст AA, `outline`-рамки, адаптивная
  плотность; `OmniPageScaffold`/`WorkspaceScaffold`/`HoverSurface`/`OmniSemantics`; палитра с полной клавиатурой,
  действиями и недавними; глобальные `Ctrl+K`/`Ctrl+1…4`; SafeArea; бейдж активных задач; дашборд-рабочий стол
  (виртуализированная очередь 5000+, контекстные операции, предпросмотр файлов, 79 пресетов с поиском/категориями/
  счётчиком, «Недавние результаты»/«Недавние файлы», Drift v3 `recent_files`); задачи — компактная статистика,
  одна основная кнопка + overflow, пакетные действия, лист результата; хаб — категории по задачам, поиск `ё→е`,
  бейджи готовности, 4 колонки; настройки master-detail + поиск + «О программе»; `EnginesSection` — активный
  прогресс, очередь, отмена, локализованные ошибки; утилиты — единый заголовок; справочник форматов — диалог.
- **Фичи.** UI обрезки/поворота изображений (`image.crop`/`image.rotate`), OCR-переключатели
  (`forceOcr`/`skipPagesWithText`/`jsonl`/`txtPerFile`, сводка Searchable PDF).

**Проверки (локально, 2027-01-01)**

| Проверка                      | Команда/охват                                                                          | Результат                                                                                                                                                 |
| ----------------------------- | -------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Форматирование/анализ         | `dart format lib test`; `flutter analyze --no-pub`                                     | PASS: 415 файлов, 0 изменений; **No issues found!**                                                                                                       |
| Core + security               | `flutter test --no-pub --no-test-assets -j 1 test/core test/security`                  | PASS: **818** тестов                                                                                                                                      |
| Engines                       | `flutter test --no-pub --no-test-assets -j 1 test/engines`                             | PASS: **293** теста                                                                                                                                       |
| Features                      | `flutter test --no-pub --no-test-assets -j 1 test/features`                            | PASS: **251** тест                                                                                                                                        |
| Integration                   | `flutter test --no-pub --no-test-assets -j 1 test/integration`                         | PASS: **142** теста                                                                                                                                       |
| Platform                      | `flutter test --no-pub --no-test-assets -j 1 test/platform`                            | PASS: **96** тестов (стресс 2 skip по умолчанию)                                                                                                          |
| Widget                        | `flutter test --no-pub --no-test-assets -j 1 test/widget`                              | PASS: **165** тестов                                                                                                                                      |
| Стресс (`OMNIFORGE_STRESS=1`) | `flutter test --no-pub --no-test-assets -j 1 test/stress`                              | PASS: **2/2** (10 000 файлов; PDF 1200 стр.)                                                                                                              |
| Kotlin/Gradle                 | `gradlew :app:compileReleaseKotlin :app:testDebugUnitTest --max-workers=1 --no-daemon` | PASS: `BUILD SUCCESSFUL in 2m 58s`; 21 testsuite, 0 failures (25 PDF + 3 ImageDecodeMath и др.; повторный прогон — `BUILD SUCCESSFUL in 30s`, up-to-date) |
| Guard                         | `node scripts/of-guard.mjs all`                                                        | PASS: 6/6 OK                                                                                                                                              |
| Windows release               | `flutter build windows --release`                                                      | PASS: 181.4 с, `data/app.so` 21 758 936 Б, `omniforge.exe` 224 256 Б                                                                                      |

**CI и релиз `auto-latest` build 29 (push `2b84842`, 2027-01-01T03:06:43Z → 03:22:22Z):** workflow run
[53079992536](https://github.com/thodstein/omniforge/actions/runs/53079992536) — **success** за 15m39s:
Guards & harness checks 37 с; Flutter analyze & tests 356 с (`No issues found`, все Linux-тесты зелёные);
Windows x64 313 с (release, AOT CLI, ZIP **24 486 468 Б**, установщик `OmniForge-setup-0.1.0.exe` **19 017 842 Б**);
Android 728 с (universal APK **251 284 561 Б**, `arm64-v8a` **107 677 370 Б**, `armeabi-v7a` **96 534 828 Б**,
`x86_64` **118 933 167 Б**, AAB **222 671 101 Б**, Kotlin/JVM-тесты, `apksigner`); Publish 158 с. Артефакты
`auto-latest` build 29 (0.1.0, `released_at` 2027-01-01T03:20:37Z): `omniforge_update.json` format 2, Windows
SHA-256 `1ae42915…`, universal APK `9eb08464…`, arm64 `5339aeb2…`, armv7 `cb4d85e7…`; `Publish Dependencies` не
перезапускался (пакеты `deps-latest`/ветка `deps` не менялись с предыдущего прохода).

**Ограничения восьмого прохода (честно)**

- Перенесены не все фичи доноров (подробный список — `docs/09_DONORS.md`): не реализованы криптоподпись
  PAdES/RFC 3161, PDF→Word/Excel/EPUB, OCR штрихкодов 19 форматов и книг, COM-миниатюры/`IExplorerCommand`,
  30 шаблонов SnapOtter, text-studio/file-viewer OneBox, визуальный редактор ignore-областей, watermark/коллажи
  изображений, скриншот-студия с аннотациями, документная библиотека, cron-расписания. Реализация
  `OutputFileNameTemplate`/`postAction` в самих заданиях `convert.file` не завершена (парсер отдаёт поля, но
  `convert_jobs`/`planOutputPath` их не применяют).
- Android runtime/эмулятор не запускался; JVM-тесты покрывают PDFBox/XMP/radio/compress/linearize и
  `ImageDecodeMath`, реальное декодирование `BitmapFactory` и рендер `PdfRenderer` — только smoke на устройстве
  (`BLOCKED` локально). Android-редакция PDF остаётся растровой (200 DPI JPEG, метрика `redaction_rasterized`).
- PDF/A — структурная проверка без сертификации ISO/veraPDF; XMP-слияние сохраняет корректный XML, при
  повреждённом XMP Android откатывается к пересборке из Info.
- OCR: порог «текстовой» страницы эвристический; overlay Searchable PDF проверен unit-тестами с FakePdfEngine,
  реальный smoke на Windows/Android не запускался; таблицы — эвристика без SLANet; вертикальные колонки — только
  для `reflow`/`single_para`.
- API/пайплайны: `PipelineCatalog` списочные параметры — multiline-строки; `pdf.print` уже 200 DPI, векторная компоновка не
  сделана; `pdf_signature_extractor` не проверялся на реальных подписанных PDF (только синтетические CMS-фикстуры).
- Ручной визуальный аудит UI не выполнялся (widget-тесты, textScale 1.5/2.0, 430/1000/1200+ px; golden-тесты не
  добавлялись). Внешние GitHub-доноры не использовались — только локальные `donors/`.

## Девятый проход /max (2027-01-02): остаток ТЗ, полная интеграция доноров и обновление контента

**Разрешения пользователя.** Python разрешён (guard `no-python` обновлён: `tools/`, `assets/python/`,
`lib/core/python/` и явные ссылки на них; остальной рантайм без Python); разрешено копировать любые ресурсы.
Внешняя сеть рантайма по-прежнему запрещена (только явные кнопки/локальные сервисы), заглушки запрещены.

**Что сделано**

- **Скрытая интеграция доноров.** Из `about_section.dart` удалены донорские карточки/`kDonorSources`-атрибуция,
  из поисковых подсказок настроек — слова «доноры/лицензии»; атрибуция — только `docs/09_DONORS.md`.
- **Обновление донорского контента.** `tools/donor_sync/donor_sync.py`, `assets/donor/sync_manifest.json`
  (6 записей: 4 XML FileConverter + 2 шрифта Montserrat; SHA-256/size/source_commit), README и 21 unittest
  (`python -m unittest discover -s tools/donor_sync/tests -v`). `check`/`status`/`update [--dry-run] [--check]`/
  `verify`/`manifest`, атомарная запись, идемпотентность (0 изменений при повторе).
- **PDF (`pdf_jobs.dart`, `lib/core/pdf/*`).** `pdf.sign` (PAdES detached CMS SHA-256 RSA, PEM/DER/PKCS#12,
  инкрементальное обновление `/Prev`, AcroForm/SigFlags, повторная подпись, самопроверка `CmsInspector`);
  RFC 3161 `TimestampClient` (nonce/imprint, сеть только при явном `timestampUrl`); `pdf.accessibility`
  (структурный отчёт 0–100 + JSON); `pdf.removeBlank`; `pdf.autoRotate` (вертикальные строки); векторный
  `pdf.print` N-up/буклет через `PdfPrintVector` (PyMuPDF-сайдкар) с растровым фолбэком (`print_engine`, `vector`);
  PDF→DOCX/XLSX/EPUB в ConversionRegistry + `convert_jobs` (маршрут `pdf-text`).
- **Изображения (`image_jobs.dart`, `lib/core/image/*`).** `image.watermark`, `image.collage`, `image.compare`,
  `image.curves`, `image.lut` (`.cube` 3D-LUT), `image.filter` (14 пресетов), `image.privacyRedact`,
  `image.idPhoto` (5 форматов), `image.vectorize` (OpenCV-сайдкар, `registerVectorizeJobHandlers` в providers);
  «Скриншот-студия» (`lib/features/screenshot/*`, `image_annotations.dart`): захват/буфер/файл, фигуры/стрелки/
  текст/выделение/blur/pixelate/обрезка, undo/redo, экспорт PNG через Canvas, передача в OCR; инструмент добавлен
  в `ToolCatalog` (`screenshot`).
- **OCR (`ocr_jobs.dart`, `lib/core/qr/barcode_codec.dart`, `lib/core/ocr/*`, `lib/core/power/*`).**
  `flutter_zxing 4.2.0` (zxing-cpp 3.2.1 офлайн), 28 форматов, `ocr.barcodes` (изображения/PDF → JSON+TXT);
  `BookImageExtractor` + `ocr.books` (CBZ/ZIP, EPUB, FB2, MOBI, XPS; zip-preflight); `OcrHistoryStore`
  (`ocr.history`, 50 записей, запись из recognize/searchablePdf/books); `AutoShutdownService`; `SlanetTables`
  (ONNX-сайдкар `models/slanet_plus.onnx`, декодер структуры — ядро готово).
- **Конвертация (`convert_jobs.dart`, `lib/core/convert/*`).** `OutputFileNameTemplate` (рендер, безопасность,
  уникальность), `postAction` (MoveInArchiveFolder/Delete после успеха), `convert.zip` (ZIP-in/ZIP-out, лимиты,
  счётчики), панель «Применить формат ко всем» и ZIP-режим в `document_tools_screen.dart`; `UserPresetStore`
  (settings `convert.userPresets`, импорт XML/JSON, экспорт JSON, слияние с 79 встроенными пресетами в дашборде).
- **SnapOtter (`pipeline_templates_extended.dart`, `lib/core/schedule/*`, `lib/features/library/*`,
  `lib/core/content/tool_preset_store.dart`).** 30 новых шаблонов (всего 35, валидируются `PipelineValidator`);
  cron 5-полей (`CronSchedule`), `PipelineScheduleStore` (`schedules.pipelines`), `PipelineScheduler` (DI таймера/
  часов), экран «Расписания» (+кнопка из пайплайнов, запись `schedules` в ToolCatalog); «Библиотека»
  (recent_files + OCR-документы + результаты заданий; поиск/фильтры/предпросмотр/папка; запись `library`);
  `BeforeAfterView` в листе результата; `ToolPresetStore` (`tool.presets`).
- **OneBox (`lib/core/preview/*`, `lib/core/markdown/{rtf,odf}_reader.dart`, `lib/core/text/*`,
  `lib/features/utilities/*`).** File viewer: XLSX/PPTX/ODF/RTF/EPUB (+прежние PDF/DOCX/EML/MSG); text-studio:
  regex find/replace, JSON/YAML/XML pretty/validate/конвертация, построчный diff; конвертер единиц (8 категорий,
  44 единицы) — запись `unit-converter`; Markdown-редактор с предпросмотром — запись `markdown-editor`; l10n ru/en.
- **Native (Thumbwright/ImageToolbox).** `windows/shell_ext/` C++17 COM DLL (`IExplorerCommand` +
  `IEnumExplorerCommand`, `IThumbnailProvider` + `IInitializeWithStream` WIC/EXIF ≤256 px; экспорты
  `DllGetClassObject`/`DllCanUnloadNow`), CMake-интеграция/копирование в bundle, установщик HKCU (`InstallPath`,
  CLSIDs, `ExplorerCommandHandler`, thumbnail-хендлеры), статические глаголы в `shell_integration.cpp`;
  `--action ocr|compress|topdf` + `AndroidQuickActions` в `app_bootstrap.dart`; `thumbnail_service.dart`,
  `twctl` (`bin/twctl.dart`, `lib/integration/cli/twctl.dart`); Android: `QuickActions.kt`, `QuickToolsTileService.kt`,
  `shortcuts.xml`, manifest/strings/иконки.
- **MCP/тема/каталоги.** `POST /api/v1/mcp` (JSON-RPC 2.0: `initialize`, `ping`, `tools/list`, `tools/call`,
  10 инструментов `omniforge_*`, `notifications/*` → 202, аудит/скоуп `jobs:all`) — `mcp_protocol.dart` +
  `local_api_server.dart`, тест `mcp_server_test.dart`; тема-студия: 6 акцентов + AMOLED (`theme_studio.dart`,
  `OmniTokens.amoled`, `ui.accent`/`ui.amoled`, контролы «Оформление»), тест `theme_studio_test.dart`;
  `pipeline_catalog.dart` +19 операций, `_genericJobKinds` API + проверка путей `certPath`/`keyPath`/`lutPath`/
  `watermarkImage`/`compareWith`, `ToolCatalog` +5 записей, l10n ru/en синхронно (включая `jobs.kind.*`).

**Проверки (локально, 2027-01-02; после восстановления исполнения через прямой запуск процессов)**

| Проверка                      | Команда/охват                                                                                       | Результат                                                                                                                       |
| ----------------------------- | --------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| Форматирование                | `dart format lib test bin tool`; `--set-exit-if-changed`                                            | PASS: 515 файлов, 0 изменений                                                                                                   |
| Статический анализ            | `flutter analyze --no-pub`                                                                          | PASS: **No issues found!** (21.0 с)                                                                                             |
| Core + security               | `flutter test --no-pub --no-test-assets --concurrency=1 test/core test/security`                    | PASS: все тесты (1123 + исправленный `pipeline_catalog_test` 16, повторный прогон 17 PASS, остаток 103 PASS; всего 1124+)       |
| Engines                       | `--timeout=120s test/engines`                                                                       | PASS: **293** теста (включая реальные ImageMagick/LibreOffice/7-Zip/PDF)                                                        |
| Features                      | `--timeout=120s` по `test/features/*`                                                               | PASS: **343** теста (convert 71 + `markdown_real_convert` 1 + остальные 271)                                                    |
| Integration                   | `--timeout=120s test/integration`                                                                   | PASS: **144** теста (включая MCP 2)                                                                                             |
| Platform                      | `--timeout=120s test/platform`                                                                      | PASS: **96** тестов                                                                                                             |
| Widget                        | `--timeout=120s test/widget`                                                                        | PASS: **201** тест (включая screenshot, schedules, library, text_studio, unit_converter, markdown_editor, document_tools_batch) |
| Стресс (`OMNIFORGE_STRESS=1`) | `test/stress`                                                                                       | PASS: **2/2**                                                                                                                   |
| Python `donor_sync`           | `python -m unittest discover -s tools/donor_sync/tests -v`; `donor_sync.py check`                   | PASS: 21 тест; 6 записей, CHECK OK                                                                                              |
| Python-сайдкары               | прямые прогоны `pdf_nup.py`/`slanet_tables.py`/`vectorize_svg.py` + Dart-тесты (8+6+4+4)            | PASS: N-up 2×2 → 2 листа (`images=0`), SLANet 3×2 confidence 0.9977, SVG paths 2/1; 22 теста PASS                               |
| Kotlin/Gradle                 | `gradlew :app:compileDebugKotlin :app:testDebugUnitTest --max-workers=1 --no-daemon`                | PASS: `BUILD SUCCESSFUL in 13m 1s`, 212 задач (205 выполнено), JVM-тесты прошли                                                 |
| Windows release               | `flutter build windows --release` (CMake post-build DLL исправлен: перенесён в `runner/CMakeLists`) | PASS: `Built build\windows\x64\runner\Release\omniforge.exe`; `OmniForgeShellExt.dll` в каталоге Release                        |
| Guard                         | `node scripts/of-guard.mjs all`                                                                     | PASS: 6/6 OK (no-python — с исключением; удалён `android/hs_err_pid*.log`, исправлен ложный секрет в тесте)                     |
| Prettier / plugin syntax      | `prettier --write` по `.opencode/**`, `docs/**/*.md`, корневым MD; `plugin-syntax-check.cjs`        | PASS: все файлы unchanged; `OK keep-awake.ts`, `learning.ts`, `omniforge-tools.ts`                                              |

**Процесс проверок:** примерно с 06:57 упала оболочка/`shell`-инструмент (процессы PowerShell не запускались,
сервер перезапускался); проверки выполнены через прямой запуск `dart.exe`/`flutter_tools.snapshot` и
`cmd.exe` (bridge). Попутно устранены: устаревший список kind в `pipeline_catalog_test`, гонка temp в
`ocr_tools_test`, `tool-text` в `command_palette_test` (теперь последний инструмент каталога), прокрутка
ListView в `pipelines_test`, `TextEditingController` в диалоге скриншот-студии, координаты канваса и
`didUpdateWidget`, CMake-копирование COM DLL (только `runner/CMakeLists.txt`), таймауты реальных тестов
(`--timeout=120s`), ложный секрет в `mcp_server_test`, `lib/core/pdf/pdf_timestamp.dart` в allowlist
аудита сетевых импортёров.

**CI и релиз `auto-latest` build 30 (push `87c3449`, run
[53232751213](https://github.com/thodstein/omniforge/actions/runs/53232751213), 2027-01-02T01:58:54Z →
02:11:50Z, success за 12m56s):** Guards & harness checks 39 с; Flutter analyze & tests 439 с (Linux);
Windows x64 359 с (release с `OmniForgeShellExt.dll`, AOT CLI, ZIP **26 321 459 Б**, установщик
`OmniForge-setup-0.1.0.exe` **20 244 528 Б**); Android 632 с (universal APK **261 368 500 Б**, `arm64-v8a`
**111 109 268 Б**, `armeabi-v7a` **99 983 108 Б**, `x86_64` **122 512 518 Б**, AAB **233 145 160 Б**, JVM-тесты,
`apksigner`); Publish 130 с. Манифест `updates/omniforge_update.json`: build 30, version 0.1.0, `released_at`
2027-01-02T02:09:56Z; SHA-256 Windows `2be6bf79…`, universal APK `d833ef84…`, arm64 `b3ad6379…`, armv7
`8c5f383d…`; `Publish Dependencies` не перезапускался (пакеты `deps-latest`/ветка `deps` не менялись).

**Что осталось из объёма девятого прохода**

- UI-режимы для новых заданий не добавлены в экраны `ocr_tools_screen` (штрихкоды/книги/история/визуальный
  редактор ignore-областей/автовыключение), `pdf_tools_screen` (PAdES-подпись, accessibility, removeBlank,
  autoRotate), `image_tools_screen` (8 новых операций + vectorize) — задания доступны через пайплайны, очереди
  API и универсальный `POST /api/v1/jobs`. Редактор пользовательских пресетов (UI) не сделан — есть хранилище,
  импорт XML/JSON и слияние в дашборде.
- SLANet-ядро не подключено к `ocr.tables` (таблицы пока эвристика `TableExtractor`, метрика
  `table_engine: heuristic`); `IPreviewHandler`/`IPropertyStore` не реализованы (только `IExplorerCommand` +
  `IThumbnailProvider`). Автозапуск планировщика расписаний при старте приложения не подключён к bootstrap
  (планировщик стартует при открытии экрана/чтении провайдера).
- AOT-сборка `twctl` не проверялась; Android runtime/эмулятор не запускался (JVM-тесты Gradle — PASS).
