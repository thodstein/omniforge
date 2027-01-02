# OmniForge

Персональный локальный кроссплатформенный комбайн для работы с документами, OCR, изображениями, медиа и архивами.

- **Платформы:** Windows 10/11 x64 и Android (API 26+).
- **Стек:** Flutter 3.50.3 / Dart 3.14.3 (Material 3, Riverpod 3, Drift 2.36 + SQLCipher), нативные движки-сайдкары на
  Windows (`engines/`), Kotlin/JNI на Android. **100% Offline-First.** Python — только в сервисных инструментах
  (`tools/`, `assets/python/`): обновление донорского контента и необязательные локальные сайдкары (векторная
  печать, SLANet-таблицы, SVG-векторизация); рантайм приложения — Dart/Kotlin/C++/Rust.
- **Документация:** [`SPEC.md`](SPEC.md) — полное ТЗ; [`INTEGRATION_API.md`](INTEGRATION_API.md) — REST/WS/CLI/Android
  IPC и контракт `.omniforge.json`; [`AGENT_PLAYBOOK.md`](AGENT_PLAYBOOK.md) — манифест движков, доноры и чек-листы
  этапов; [`ARCHITECTURE.md`](ARCHITECTURE.md) — архитектура; [`PROGRESS.md`](PROGRESS.md) — статус этапов;
  [`docs/09_DONORS.md`](docs/09_DONORS.md) — матрица использования локальных доноров; [`AGENTS.md`](AGENTS.md) —
  правила для AI-агентов.

## Возможности (по этапам ТЗ)

| Этап | Содержание                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| ---- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1    | Каркас Win + Android, Riverpod, Drift/SQLCipher, `ProcessingEngineAdapter`, ProcessRunner, TempFileManager, биометрия/PIN, MD3 UI, обновления по кнопке                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| 2    | ✅ Изображения (ImageMagick + нативные кодеки Android), сжатие до целевого веса, разрезание на сетку (`image.split`, доли строк/колонок), коррекция и 14 фильтров (`image.adjust`), EXIF/GPS (чтение/редактирование/удаление/JSON), мобильный сканер CameraX (границы, перспектива, фильтры, PDF)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| 3    | ✅ PDF-студия: MuPDF + QPDF (Windows) / PDFBox-Android + PdfRenderer (Android): merge/split (диапазоны, шаг, закладки, белые листы, размер), визуальный редактор страниц, N-up/буклет/развороты, сжатие до веса, AES-256 и права, True Redaction + PII, водяные знаки/номера/Бейтс/штампы ЭП и факсимиле, Diff, структурный PDF/A + проверка, AcroForm + зашифрованные карточки, инспектор `.sig`/`.p7s`/PDF-подписей, QR-разделители, восстановление и линеаризация, чтение/редактирование метаданных Info+XMP (`pdf.metadata`), экспорт страниц в PNG/JPG (`pdf.toImages`), объединение/удаление аннотаций и AcroForm (`pdf.flatten`)                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| 4    | ✅ Офлайн OCR: RapidOCR-json v1.1.0 (Windows) / ONNX Runtime Android, нормализатор омоглифов и CER-фикстуры, TXT/Markdown/таблицы XLSX+CSV, 8 режимов раскладки текста Umi-OCR (одна/несколько колонок, абзацы/строки/код), игнорируемые области (полосы и JSON-прямоугольники), Searchable PDF (невидимый слой), реквизиты `.omniforge.json`, FTS5-поиск, dHash-дубликаты, быстрый захват экрана/буфера Windows (сборки/тесты; smoke на Android и интерактивный захват — `BLOCKED`)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| 5    | ✅ Документы, медиа и архивы: реестр конвертаций (LibreOffice 26.8.4 Headless/Pandoc/DjVuLibre, книги EPUB/FB2/MOBI/AZW3/KF8→MD/TXT/PDF, качественная конвертация **в/из Markdown** (HTML/DOCX/PPTX/XLSX/CSV/TSV/JSON/YAML/XML/PDF/EPUB/FB2/EML/MSG → MD и MD → HTML/PDF/DOCX/PPTX/EPUB/FB2/XLSX/CSV/TSV), PDF→TXT/MD/HTML, **изображения→PDF** чистым Dart, **конвертер изображений** JPG/PNG/WebP/AVIF/TIFF/BMP/GIF/ICO/JXL/HEIC с качеством/размером/очисткой EXIF, расширенные медиа-контейнеры и опции FFmpeg — видеокодек/аудиокодек/CRF/пресет/масштаб/битрейт/копирование потоков/Fast Start/фрагмент), JSON↔YAML↔XML↔CSV↔TSV↔XLSX, кодировки CP1251/CP866/KOI8-R/ISO-8859-5, шаблонное переименование, EML/MSG→PDF/HTML/TXT/Markdown+вложения (вложенные письма и RTF-тело), VCF/ICS→таблицы, FFmpeg (перекодирование, H.264/H.265/H.266 VVC/AV1, stream-copy trim, EBU R128, 2-pass до веса, кадры/обложки), 7-Zip 26.06 (ZIP/7Z/TAR/GZ/BZ2/XZ, чтение RAR/ZSTD, AES-256, тома), whisper.cpp (авто-16 кГц WAV через FFmpeg, TXT/SRT/VTT/MD), XLSX/CSV/TSV Diff/Merge, Mail Merge DOCX |
| 6    | ✅ Пайплайны (визуальный конструктор графа, 5 шаблонов, дублирование, защита несохранённых изменений, автогенерация id узлов, `pipeline.run`, новые операции PDF/изображений/OCR/медиа), статистика задач, горячие папки (debounce, `.omniforge.json`), перенос профиля `.omniforge-config.json` (транзакционный импорт, секреты исключены), контекстное меню Windows `HKCU` (топ-5 избранных) и трей, Android Foreground Service + плитка Quick Settings (OCR/Intent/FGS/ContentProvider проверены на эмуляторе; интерактив Windows-трея/меню — `BLOCKED`)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| 7    | ✅ Локальный REST + WebSocket API (loopback/LAN-токен, scoped-токены + QR, опциональный HTTPS с самоподписанным сертификатом, локальные webhooks с HMAC, allowlist каталогов, анти-обход путей, кэш `/health`, аудит с троттлингом), CLI `omniforge-cli` (`--json`, 12 команд, AOT exe), Android Custom Intents + deep links + read-only ContentProvider (`signature`), Instant LAN Drop (QR/TTL), Safe Preview, PDF-массовая экстракция, стресс-тесты (10 000 файлов; PDF 1200 стр.), Zero Telemetry аудит, **UI: командная палитра Ctrl+K и Ctrl+1…4, хаб инструментов с поиском/категориями/избранным/недавними, быстрые действия файлов на главной, улучшенный экран задач (поиск, фильтры, ETA, отмена/повтор, копирование путей/логов, подтверждение очистки)**, Windows ZIP + установщик Inno Setup, Android APK universal + `arm64-v8a`/`armeabi-v7a`/`x86_64` + AAB                                                                                                                                                                                                                    |

### Документы, медиа и архивы (Этап 5)

- **Документы и данные** («Инструменты → Документы и данные»): универсальная конвертация по курируемому реестру
  (LibreOffice Headless при наличии `soffice.exe`, Pandoc, DjVuLibre, книги EPUB/FB2/MOBI/AZW3/KF8 →
  Markdown/TXT/HTML/PDF, **PDF → TXT/MD/HTML** через PDF-движок, **изображения
  JPEG/PNG/WebP/BMP/TIFF/GIF → одностраничный PDF** (`image-pdf`, чистый Dart), PDF-массовая экстракция в
  PDF-студии: текст TXT+MD, таблицы CSV, изображения (`mutool extract` на Windows, PDFBox-Android) и вложения
  (`qpdf` на Windows, PDFBox-Android), JSON↔YAML↔XML↔CSV↔TSV↔XLSX), EML/MSG → PDF/HTML/TXT/Markdown с шапкой и
  вложениями (включая вложенные письма `.eml`/`msg/rfc822` и RTF-тело MSG), VCF/ICS → CSV/XLSX, перекодировка
  текста (UTF-8/UTF-8 BOM/UTF-16/Windows-1251/CP866/KOI8-R/ISO-8859-5) с LF/CRLF, переименование по шаблону
  (`{date}`, `{counter:03d}`, `{orig_name}`, regex, транслитерация ГОСТ 7.79-2000) с предпросмотром и
  подтверждением, Mail Merge DOCX по таблице XLSX, сравнение и объединение таблиц **XLSX/CSV/TSV**. Текстовые
  результаты конвертаций и извлечённый текст PDF автоматически индексируются в FTS5.
- **Markdown в обе стороны:** чистый Dart-конвертер (`markdown` + `html` пакеты, `lib/core/markdown/`):
  **в MD** — HTML (DOM→GFM: заголовки, списки, цитаты, код, ссылки, таблицы с выравниванием), DOCX, PPTX, XLSX,
  CSV/TSV, JSON/YAML/XML, TXT, EML/MSG (шапка, тело, вложения, вложенные письма), PDF, EPUB/FB2/MOBI/AZW3;
  **из MD** — HTML, TXT, PDF (Roboto, заголовки/списки/таблицы/код), DOCX (OOXML со стилями, списками,
  гиперссылками и таблицами), PPTX (слайды по `h1`/`h2`, маркеры, таблицы, гиперссылки), EPUB 3, FB2, XLSX
  (GFM-таблицы → листы), CSV/TSV. На Windows дополнительно работают маршруты Pandoc (`-t gfm` для .md: DOCX/ODT/
  RTF/EPUB/FB2/HTML/PPTX/TeX/…) и LibreOffice для устаревших `.doc/.odt/.ods/.odp/.wps/...` → промежуточный
  HTML/XLSX/PPTX → Markdown.
- **Книги:** ридеры EPUB, FB2 и MOBI/AZW3/KF8 (`MobiReader`): PalmDOC LZ77 + HUFF/CDIC, EXTH-метаданные,
  обложки/изображения, KF8 SKEL/FRAG/INDX/FDST, DRM-файлы отклоняются понятной ошибкой.
- **Медиа** («Инструменты → Медиа»): FFmpeg/FFprobe — перекодирование аудио/видео (включая H.264/H.265,
  **H.266/VVC** (`h266.mp4`/`h266.mkv`, `libvvenc`: 10-бит yuv420p10le, пресеты faster…slower, качество через
  `-qp`) и AV1, пресет 3CX `3cx.wav`), извлечение аудио и обложек, stream-copy обрезка без пережатия, нормализация
  громкости EBU R128, 2-pass сжатие видео/аудио до целевого размера, извлечение кадров; транскрибация whisper.cpp
  (`models/whisper/ggml-small-q5_1.bin`): автоматическая подготовка 16 кГц mono PCM WAV через FFmpeg, выбор модели
  (`--model small|medium` / `--model-path`), форматы TXT/SRT/VTT/Markdown.
- **PDF-студия:** добавлены извлечение данных (`pdf.extract`), N-up до 16 страниц на листе (4×4), QPDF-проверка
  структуры, **универсальное объединение в один PDF** (PDF + DOCX/XLSX/PPTX/ODT/EPUB/FB2/DjVu/изображения и др.
  автоматически конвертируются через `convert.file` перед склейкой), **метаданные Info+XMP** (`pdf.metadata`:
  чтение/запись/очистка/удаление вложений), **PDF → PNG/JPG** (`pdf.toImages`: диапазоны страниц, DPI 72–600,
  качество, оттенки серого, лимиты 1000 стр./80 Мп) и **flatten** аннотаций/AcroForm (`pdf.flatten`, также
  удаление обычных аннотаций), а также прежние инструменты merge/split/compress/encrypt/decrypt/editor/redaction/
  PDF/A/формы/подписи/сравнение/печать/QR/восстановление.
- **Изображения:** разрезание на сетку (`image.split`: строки/колонки 1–20, доли строк/колонок, форматы
  keep/JPG/PNG/WebP с качеством) и коррекция/фильтры (`image.adjust`: 14 пресетов — оттенки серого, сепия,
  размытие, пикселизация, виньетка, контуры, рельеф, автоконтраст и др., ручные яркость/контраст/насыщенность/
  гамма/экспозиция/оттенок) через IsolatePool.
- **OCR:** 8 режимов раскладки текста (как в Umi-OCR: одна/несколько колонок, абзацы/строки/без переносов/код) и
  игнорируемые области (верхняя/нижняя полосы 0–40% и прямоугольники JSON `[[x0,y0,x1,y1], …]`), единые для
  распознавания, Searchable PDF, таблиц и реквизитов; фильтр применяется до раскладки/реквизитов/FTS.
- **Медиа:** опции конвертации видео/аудио — `videoCodec` (H.264/H.265/AV1/VP8/VP9/H.266), `audioCodec`, `crf`,
  `preset`, ширина/высота, битрейт аудио, копирование видео/аудио без пережатия, Fast Start, обрезка фрагмента
  (`startSeconds`/`durationSeconds`), а также новые контейнеры (MTS/M2TS/3G2/TS/OGV/WMV/FLV/M4V/MPG/MPEG/3GP,
  AIFF/OGA/WMA/AMR).
- **Архивы** («Инструменты → Архивы»): 7-Zip 26.06 CLI (`7z.exe` + `7z.dll`) — создание/распаковка/просмотр
  ZIP, 7Z, TAR, GZ, BZ2, XZ, **чтение RAR/RAR5 и ZSTD** (`.zst`, `.zstd`, `.tar.zst`, `.tar.zstd`, `.tzst`),
  AES-256 для ZIP/7Z, шифрование заголовков 7z (`-mhe=on`), многотомные архивы заданного размера, безопасная
  проверка путей (path traversal/симлинки/бомбы). Создание RAR/ZSTD официальным 7-Zip не поддерживается —
  понятная ошибка «только на чтение».
- **Движки:** `ffmpeg.exe`, `ffprobe.exe`, `7z.exe`+`7z.dll`, `pandoc.exe`, `ddjvu.exe`, `whisper-cli.exe` и
  модель Whisper скачиваются `scripts/fetch_engines.ps1` (7-Zip 26.06 ставится из официального установщика с
  проверкой SHA-256). LibreOffice 26.8.4 ставится скриптом
  `powershell -ExecutionPolicy Bypass -File scripts/install_libreoffice.ps1` (проверка SHA-256 MSI, распаковка
  административным `msiexec /a` в `engines/LibreOfficePortable/program/soffice.exe` без прав администратора; также
  поддерживаются `OMNIFORGE_SOFFICE`/PATH). На Android работают чистый Dart (Markdown в/из и все его конвертеры,
  данные, кодировки, книги EPUB/FB2/MOBI/AZW3, почта, VCF/ICS, XLSX/Mail Merge, переименование, OCR ONNX,
  PDFBox/PDF, включая `pdf.extract` text/tables/images/attachments), а sidecar-инструменты
  (LibreOffice/Pandoc/FFmpeg/7-Zip/Whisper) доступны только в Windows-версии.

### Пайплайны, горячие папки и профиль (Этап 6)

- **Пайплайны** («Инструменты → Пайплайны»): визуальный конструктор графа с узлами-инструментами (вход, OCR,
  конвертация, изображения, PDF, архивы, медиа, транскрибация, условия, выход), ветвлениями `true`/`false`,
  параметрами, валидацией и сохранением в Drift. 5 шаблонов: OCR → Searchable PDF, PDF → 5 МБ, PDF/A, ZIP,
  транскрибация. Запуск ставит `pipeline.run` в очередь; каждый вход исполняется изолированно, результаты
  коммитятся через `.omniforge/temp/` + SHA-256; узел `output.manifest` пишет `.omniforge.json`.
- **Очередь, Isolate-пул и пошаговая пауза** («Задачи» → «Пауза очереди» / «Продолжить очередь»): пауза не
  запускает новые задания, а исполняющийся пайплайн ждёт между узлами до возобновления или отмены
  (`PipelineExecutor` слушает `JobQueueService.isPaused`; текущий запущенный процесс не прерывается). CPU-тяжёлые
  чистые Dart-операции (structured data, XLSX diff/merge, image-pdf, книги md/txt/html, EML/MSG-разбор, image diff,
  N-up/буклет, pdf.tables, text.diff) выполняются в переиспользуемом `IsolatePool` (`min(ядра-1, 4)` воркеров,
  `TransferableTypedData`, отмена с kill/пересозданием воркера, типизированные ошибки через границу изолята).
- **Горячие папки** («Настройки → Горячие папки»): правило `источник → пайплайн → каталог результатов`, фильтр
  расширений, debounce `settleMs`, переключатель и статусы; новые файлы автоматически отправляются в пайплайн,
  результаты в `destDir` и `.omniforge` игнорируются.
- **Профиль** («Настройки → Профиль и перенос»): экспорт/импорт `.omniforge-config.json` (настройки, пайплайны,
  профили сжатия, горячие папки) между Windows и Android; секреты, токены, PIN, `ENC:`-значения и настройки
  безопасности/сети (`api.*`, `integration.*`, `security.*`, `update.*`, включая секреты webhooks) исключаются.
- **Язык интерфейса** («Настройки → Оформление»): переключатель Русский / English (`ui.locale`, применяется сразу
  и сохраняется в Drift; словари ru/en синхронны — см. `test/core/l10n_test.dart`).
- **Статистика задач**: обработано/ошибки/отменено/очередь, байты и экономия, средние длительность/скорость.
- **Системная интеграция:** Windows — подменю «OmniForge» в контекстном меню Проводника (`HKCU`, без прав
  администратора, топ-5 избранных пайплайнов, запуск `--pipeline`), сворачивание в трей, **single-instance mutex**
  (`Local\OmniForge.SingleInstance`): повторный запуск (в т.ч. из контекстного меню) пересылает командную строку
  уже работающему окну через `WM_COPYDATA` (`onStartupArgs` → `WindowsShell.startupArgsEvents` →
  `IntegrationBootstrap`) и ставит пайплайн без второго экземпляра; Android — Foreground Service (`dataSync`) для
  фоновой очереди и плитка Quick Settings «Сканер OCR».

### Интеграция: API, CLI, LAN Drop и Safe Preview (Этап 7)

- **Локальный API** («Настройки → Локальный API»): REST + WebSocket на `127.0.0.1:48920` (настраиваемый порт),
  опциональный LAN-режим только с токеном, `Authorization: Bearer`/`X-API-Token`, журнал запросов в `audit_logs`.
  **Allowlist каталогов** (`api.allowedRoots`): файловые эндпоинты и `output_dir` разрешены только внутри выбранных
  в настройках каталогов (пустой список → 403 `path_not_allowed`); путь канонизируется, двойные слэши/`..`/
  закодированные разделители отклоняются до проверки токена. `/health` не раскрывает пути и кэширует probe
  движков; аудит различает `REST`/`CLI`/`INTENT`/`PROVIDER` и ограничивает размер/частоту записей. Эндпоинты:
  `health`, `presets`, `search` (`date_from`/`date_to`), `jobs/{ocr,convert,pipeline,diff,redact,transcribe,
mail-merge,verify-signature,merge,compress}`, `jobs/{id}`, `lan-drop/share`, `WS /api/v1/events`. Поддержаны
  `options.deskew`/`enhance_contrast`/`detect_tables`, `pdfa_level`/`target_size_kb`, `model`/`model_path` и
  `format(s)` включая `md`, а также `rules.custom_regex` (до 32 регулярных выражений ≤512 символов). Токен хранится
  в защищённом хранилище (KeyStore), не логируется и не экспортируется профилем; ответы постановки задания содержат
  `estimated_duration_sec`.
- **HTTPS для локального API** («Настройки → Локальный API → Шифровать локальный API (HTTPS)»): самоподписанный
  X.509 v3 сертификат RSA-2048 генерируется локально (без сети) с SAN `localhost`, `127.0.0.1`, `::1` и адресов
  локальных интерфейсов; хранится в KeyStore, показывается SHA-256 отпечаток, SAN, срок и PEM для копирования;
  сервер слушает `https://` (`HttpServer.bindSecure`), переключатель и перегенерация перезапускают API. Клиенты
  используют доверие к PEM (CLI `--ca-cert`), для отладки — явный `--insecure`. Instant LAN Drop при включённом
  HTTPS использует тот же самоподписанный сертификат (`https://`-ссылки и QR); если HTTPS недоступен/сертификат
  не загрузился, передача не стартует с понятной ошибкой (без молчаливого перехода на HTTP); без HTTPS — HTTP в
  доверенной сети.
- **Scoped-токены и QR** («Настройки → Локальный API → Токены с ограниченными правами»): основной токен — админ
  (`jobs:all`), дополнительные именованные токены получают только выбранные области (`read:presets`, `jobs:ocr`,
  `jobs:redact`, `jobs:all`), хранятся в KeyStore, отзываются мгновенно с перезапуском сервера; нехватка области →
  `403 insufficient_scope` (с аудитом), опрос статуса задания/события WebSocket доступен любому валидному токену.
  Для каждого токена показывается QR с JSON `{"url": "...", "token": "..."}` для LAN-клиентов.
- **Локальные webhooks** («Настройки → Локальные webhooks»): при завершении задания (`done`/`failed`/`cancelled`)
  отправляется `POST` с JSON-метаданными (`schema_version 1.0`, `job_id`, `status`, `kind`, `source`/`output`,
  `outputs`, `metrics`, без входных секретов) строго на loopback (`127.0.0.1`, `::1`, `localhost`) с явным портом;
  внешние адреса и редиректы запрещены. Необязательный секрет даёт заголовок `X-OmniForge-Signature:
sha256=<HMAC-SHA256>`; сбой доставки только логируется и не влияет на очередь.
- **CLI** `omniforge-cli.exe` (входит в Windows ZIP и установщик): `health`, `search`, `ocr`, `convert`,
  `compress`, `merge`, `pipeline`, `transcribe`, `diff`, `redact`, `mail-merge`, `verify-signature`; `--json`,
  `--api-url`, `--token` (или `OMNIFORGE_API_URL`/`OMNIFORGE_API_TOKEN`), `--ca-cert`/`OMNIFORGE_API_CA_CERT`
  (PEM самоподписанного HTTPS API), `--insecure` (не проверять сертификат своего сервера), `--async`, `--timeout`,
  `--out` (алиас `--out-dir`), `--stamp-out`, `--model`/`--model-path`, `--threads`, `--pdfa-level`
  (`--to pdfa|pdf/a`). Пути
  нормализуются в абсолютные до проверки/отправки; заголовок `X-OmniForge-Client: cli` отличает CLI в аудите. Коды
  выхода: `0` успех, `1` сеть/IO, `2` ошибка задания, `3` таймаут, `4` аргументы/HTTP 4xx. Примеры:

  ```powershell
  .\omniforge-cli.exe health --json
  .\omniforge-cli.exe ocr --input scan.pdf --lang ru,en --searchable-pdf --out-dir out --json
  .\omniforge-cli.exe convert --input scan.pdf --to pdfa --pdfa-level 2b --out-dir out --json
  .\omniforge-cli.exe compress --input doc.pdf --max-size 5MB --out-dir out --json
  .\omniforge-cli.exe pipeline --preset ocr-searchable-pdf --input scan.pdf --out-dir out --json
  ```

  Перед файловыми командами добавьте нужные каталоги в «Настройки → Локальный API → Разрешённые каталоги».

- **Android:** Custom Intents `com.thodstein.omniforge.action.RUN_PIPELINE`/`.CONVERT`/`.OCR` (`pipeline_id`/
  `pipeline_name`, `input_paths`/`EXTRA_STREAM`, `target_format`, `output_format`, `output_dir`, `languages` —
  строка `ru,en` или массив), legacy-действия `com.omniforge.action.OCR|RUN_PIPELINE|SCAN_DOCUMENT` и legacy-extras
  (`extra_preset_id`, `extra_stream_list`, `extra_lang`, `extra_output_mode`, `extra_return_text`), deep links
  `omniforge://pipeline/<id|name>?input=...&output=...`, `ACTION_VIEW` файлов; **ActivityResult** для внешних
  действий через прозрачный `ExternalActionActivity` (стандартный launchMode): при запуске через
  `startActivityForResult` возвращаются `extra_extracted_text`, `extra_meta_json`, `EXTRA_STREAM` (URI через
  `FileProvider` `com.thodstein.omniforge.fileprovider`, каталог `cache/result_inbox/`, `FLAG_GRANT_READ_URI_PERMISSION`)
  или `RESULT_CANCELED` с `extra_error`; read-only ContentProvider
  `com.thodstein.omniforge.provider` (permission `READ_RESULTS` с `protectionLevel="signature"`: `health`, `jobs`,
  `jobs/<id>`, `presets`, `search`), разбор через Dart-мост и `JobQueueService`. Внешние Intent ограничены белым
  списком extras, лимитами 256 МиБ/100 файлов и фоновым копированием; `allowBackup=false`; `POST_NOTIFICATIONS`;
  FGS `dataSync` + плитка Quick Settings; аудит `INTENT`/`PROVIDER`. Runtime-smoke на эмуляторе android-36 x86_64:
  OCR (ONNX, `languages=ru,en`), CONVERT CSV→XLSX, legacy Intents, deep link, `SCAN_DOCUMENT`, FGS start/stop,
  ContentProvider с подписанным helper-приложением — PASS.
- **Instant LAN Drop** («Задачи» → кнопка QR у завершённой задачи): одноразовая ссылка + QR для передачи файлов
  на телефон/ПК по локальной сети (TTL, лимит скачиваний, без интернета и облаков). При включённом HTTPS API
  использует тот же локальный самоподписанный сертификат (`https://`-ссылки и QR); без HTTPS — HTTP в доверенной
  сети.
- **Safe Preview** («Инструменты → Безопасный просмотр»): просмотр PDF/DOCX/EML/MSG без выполнения макросов,
  скриптов, ссылок и сети; предупреждения и список вложений без открытия. DOCX читается через безопасный
  ZIP-preflight (центральный каталог, запрет symlink/ZIP64/шифрования, потоковый лимит распаковки).
- **Гигиена данных и следов:** `AppLogger` пишет `logs/app.log` с ротацией 5×10 МиБ; `job_logs`/`audit_logs`/
  `file_hashes` ограничены (50 000/5000/5000) и чистятся при старте; плановый выход вызывает `sweepStale()`.
- **Надёжность:** стресс-тесты `test/stress/stress_test.dart` (10 000 файлов; PDF 1200 страниц, 300/600 DPI) и
  аудит Zero Telemetry `test/security/offline_zero_telemetry_audit_test.dart` (сетевые клиенты Dart ограничены:
  CLI к локальному API и webhooks строго на loopback без редиректов).
- **Честные ограничения:** пользовательская OCR-модель должна быть совместима с PP-OCR rec (вход/выход CTC и
  формат словаря), реальный инференс пользовательской модели на Android-устройстве не запускался; AAB собирается,
  но автообновление по умолчанию использует universal APK (AAB не устанавливается напрямую); физическое
  Android-устройство и интерактивный Windows-трей/меню недоступны (single-instance/аргументы и ActivityResult-
  строитель проверены тестами/запуском exe); RAR/ZSTD в архивах — только чтение; реальные Outlook MSG и
  MOBI/AZW3-файлы не проверялись (синтетические CFB/MOBI/KF8-тесты; DRM не поддерживается, RTF-картинки/таблицы и
  часть KF8 CSS/SVG/fixed-layout не рендерятся); JPX/JPEG2000 в PDF на Android пропускается (нет gemalto);
  PDF/A — структурный экспорт без сертификации veraPDF; `bundle_engines=true` проверен в CI (run `52522031836`:
  Windows ZIP с движками 469 699 808 Б, установщик 331 699 913 Б, все SHA-256 сверены).

## Компоненты из нашего репозитория (зависимости)

«Настройки → Компоненты»: 9 нейтральных по названию пакетов (`archive`, `pdf`, `graphics`, `media`, `documents`,
`markup`, `djvu`, `ocr`, `speech`) с кнопками **«Установить»** у каждого и **«Установить все»**. Установщик
(`lib/core/deps/`) работает только с нашим репозиторием и его зеркалами (`github.com`, `raw.githubusercontent.com`,
`raw.githack.com`, `cdn.jsdelivr.net`, `release-assets.githubusercontent.com`, `objects.githubusercontent.com`),
проверяет размер и SHA-256 каждого архива `of-dep-<id>.zip`, безопасно
распаковывает только `engines/` и `models/` (отказ при path traversal/symlink/неподдерживаемом корне) и пишет
маркер `.omni-deps/<id>.json`. Сеть используется только по явному нажатию кнопки. В UI и подсказках нет брендов
сторонних движков — только нейтральные названия и роли компонентов (ru/en).

Публикация пакетов: кнопка **Run workflow** → `Publish Dependencies` (`.github/workflows/publish-deps.yml`)
загружает движки/модели, собирает `scripts/pack_dependencies.ps1` (`build/deps/of-dep-*.zip` +
`dependencies.json`), публикует Release **`deps-latest`** и манифест в ветку **`deps`**. Локально:
`powershell -ExecutionPolicy Bypass -File scripts/pack_dependencies.ps1`.

## Седьмой проход /max (2026-12-31): дизайн-система, донор-контент, утилиты и доводка

- **Дизайн-система «рабочий стол мастера»:** `AppTheme`/`OmniTokens`/`OmniSpace` (прохладная бумажная
  поверхность, индиго-чернила, янтарный сигнал, бирюза), Montserrat для заголовков (донор ImageToolbox,
  происхождение — `assets/fonts/DONORS.md`) + Roboto; общие компоненты `lib/core/widgets/omni_components.dart`.
  Редизайн: `AppShell` (расширенный rail с брендом, палитрой и «Локальным режимом»), `DashboardScreen` (hero,
  drop-зона, «Быстрые пресеты», «Подборки», «Совет», справочник форматов, быстрые инструменты),
  `ToolsHomeScreen` (подборки/поиск/фильтры), `JobsScreen`/`JobStatsHeader` (плитки статусов, изменение размера,
  доля экономии, открытие папки результата), `SettingsScreen` (навигация по разделам).
- **Контент доноров как данные:** XML-пресеты File Converter (`assets/donor/fileconverter/` →
  `FileConverterPresetCatalog` → задания `convert.file`), каталог семейств форматов (`kFormatFamilies`),
  тематические подборки инструментов и советы (`lib/core/content/`).
- **Офлайн-утилиты** («Инструменты → Утилиты»): контрольные суммы MD5/SHA-1/SHA-256/SHA-512 (текст и файл
  чанками), генерация/распознавание QR с сохранением PNG и буфером обмена, текстовые инструменты (статистика,
  регистр, очистка строк, Base64/URL).
- **PDF:** диапазоны `End`/открытые (`7-End`, `8-`), глубина закладок при разбиении (`bookmarkDepth` 1..6),
  редактор страниц с drag-and-drop (`ReorderableListView`).
- **OCR:** экспорт результата в DOCX (`docx: true` → `<base>_ocr.docx`), доработанные реквизиты (падежи месяцев,
  суффиксы дней, валюты, НДС в скобках).
- **Медиа/изображения:** `frameRate` (1..240) и `sampleRate` (8000..192000) в `convert.file`; режимы ресайза
  «по длинной/короткой стороне» (`longSide`/`shortSide`) в ImageMagick/Android/UI.
- **Архивы/пайплайны:** `archive.create` `batchPerInput` (отдельный архив на каждый файл/папку); `PipelineCatalog`
  покрывает все зарегистрированные обработчики заданий с параметрами/валидаторами.
- **Локальный API:** потоковый `multipart/form-data` для всех job-эндпоинтов, универсальный `POST /api/v1/jobs`
  (JSON и multipart, allowlist job-kind и каталогов, лимиты 512 МиБ/файл и 1 ГиБ/запрос, очистка загрузок),
  WebSocket-алиасы `JOB_STARTED`/`PROGRESS_UPDATED`/`JOB_COMPLETED`/`JOB_FAILED`/`JOB_CANCELLED`.

## Восьмой проход /max (2027-01-01): P0-исправления, донорские пресеты, редизайн рабочего пространства

- **Безопасность и честность данных.** PII/кастомная редакция PDF расширена на всю строку (нет утечки при
  пропорциональном шрифте); извлечение подписей PDF без окна ±8 КБ (hex любого размера, литеральные строки,
  ObjStm); API-allowlist закрывает `customModel`/`customKeys` и path-параметры inline-графа `pipeline.run`;
  `sweepStale` не трогает активные задания, `api_uploads` и `updates`; многофайловые операции пайплайна
  (stitch/contactSheet/spreadsheet.merge/pdf.merge/diff) получают все входящие файлы (fan-in); `pdf.metadata`
  `readOnly` работает в пайплайне; профиль валидирует графы через `PipelineValidator`; `DependencyInstaller` —
  лимиты распаковки/zip-bomb, `tempDir`, запрет `.omni-deps`/скрытых путей, откат, проверка редиректов; обновления
  требуют format 2, size>0 и SHA-256 (64 hex), чистят temp; Android PDF: честная ошибка линеаризации, compress
  сохраняет метаданные/вложения, XMP-слияние с сохранением неизвестных свойств и `pdfaid`, заполнение radio
  AcroForm; Android-изображения не уменьшаются молча (>4096 px), `convert/crop/rotate/strip/stitch` — полное
  разрешение; `image.split`/`adjust` учитывают EXIF-ориентацию; `image.updateMetadata` валидирует JPEG;
  AcroForm radio (Windows) заполняется с отчётом `fields_unfilled`; PDF/A — честный структурный анализ без
  ложных срабатываний (не заявляет ISO-сертификацию); печатные раскладки — 200 DPI по умолчанию (72–600);
  Searchable PDF: цифровые страницы не растрируются (copy/overlay, raster только при повороте/ошибке с
  предупреждением); selective OCR по плотности текста + `forceOcr`/`skipPagesWithText`, экспорт JSONL и TXT по
  страницам, вертикальные колонки; `media.trim` `durationSeconds` — длительность; H.266 проверяет наличие
  `libvvenc` в FFmpeg; LAN Drop не деградирует молча HTTPS→HTTP; Android CONVERT Intent обрабатывает все пути и
  `pdfa`; формат-каталог синхронизирован с RAW/XCF/SVG/PSD.
- **Рефакторинг UI.** Зарегистрирован Roboto (400/700) как UI-шрифт (Montserrat — только крупные заголовки),
  контраст AA и границы контролов подняты, `VisualDensity.adaptivePlatformDensity`, десктопная плотность;
  `OmniPageScaffold`/`WorkspaceScaffold`/`HoverSurface`/`OmniSemantics`; командная палитра с клавиатурой
  (стрелки/Home/End/PageUp/Down), действиями (разделы настроек, пауза очереди), недавними; глобальные
  `Ctrl+K`/`Ctrl+1…4` в любом маршруте; бейдж активных заданий в rail/`NavigationBar`; SafeArea в каркасе.
- **Рабочее пространство и задачи.** Дашборд стал рабочим столом: компактный заголовок, drop-зона, виртуализированная
  очередь с выбором и контекстными операциями по типу файла, «Быстрые пресеты» с поиском/категориями/счётчиком
  совпадений (79 пресетов FileConverter), «Недавние результаты» и «Недавние файлы» (Drift v3 `recent_files`),
  встроенный предпросмотр файлов; «Задачи»: компактная статистика со сворачиванием, одна основная кнопка + overflow,
  пакетный выбор/отмена/повтор/копирование путей, лист результата задания (превью изображений/текста/PDF/архива,
  открыть/в папке/копировать/LAN Drop).
- **Хаб, настройки, утилиты.** Категории инструментов по задачам (включая «Архивы и тома»), нормализованный поиск
  (`ё→е`) с весами, компактные карточки с бейджем готовности компонента, 4 колонки на широких экранах; настройки —
  master-detail с поиском и ленивой загрузкой, раздел «О программе» с атрибуцией доноров (`kDonorSources`);
  «Компоненты» — прогресс только активного пакета, статус очереди, отмена установки, локализованные ошибки;
  утилиты — единый заголовок без дублирующего AppBar; справочник форматов — диалог с изменяемой шириной на
  десктопе, без кураторских «Источник: …» в рабочем UI.
- **Новые возможности.** Обрезка и поворот изображений в UI (`image.crop`/`image.rotate` с процентами и
  предпросмотром), OCR-переключатели (`forceOcr`, `skipPagesWithText`, JSONL, TXT-по-страницам, сводка режима
  Searchable PDF), 79 пресетов FileConverter из локального донора, обновлённые документация и матрица доноров
  (`docs/09_DONORS.md`).

## Девятый проход /max (2027-01-02): весь остаток ТЗ, полная интеграция доноров и обновление контента

- **Скрытая интеграция.** Из пользовательских поверхностей убрана донорская атрибуция (включая «О программе»);
  все возможности выглядят нативными. Внутренняя трассировка — только `docs/09_DONORS.md`.
- **Обновление донорского контента.** `tools/donor_sync/donor_sync.py` + `assets/donor/sync_manifest.json`
  (Python, только stdlib): `check`/`status`/`update [--dry-run] [--check]`/`verify`, SHA-256 и версия источника,
  атомарная запись, идемпотентность, 21 unittest. Python разрешён пользователем для `tools/`, `assets/python/`
  и моста `lib/core/python/` (guard `no-python` обновлён).
- **PDF.** `pdf.sign` (PAdES detached CMS SHA-256/RSA, PEM/DER/PKCS#12, инкрементальное обновление, RFC 3161
  timestamp по явному URL), `pdf.accessibility` (структурный отчёт 0–100 + JSON), `pdf.removeBlank`,
  `pdf.autoRotate`, PDF→DOCX/XLSX/EPUB через реестр конвертаций; векторная N-up/буклет печать через локальный
  PyMuPDF-сайдкар с растровым фолбэком (`pdf.print`, `vector`).
- **Изображения.** `image.watermark` (текст/изображение, 10 позиций, плитка, прозрачность, поворот),
  `image.collage`, `image.compare` (side-by-side/difference/blend + метрики), `image.curves`, `image.lut`
  (`.cube` 3D-LUT), `image.filter` (14 стилевых пресетов), `image.privacyRedact` (blur/pixelate/solid),
  `image.idPhoto` (5 биометрических форматов, DPI 150–600), `image.vectorize` (растр→SVG, OpenCV-сайдкар);
  «Скриншот-студия»: захват экрана/буфера, фигуры/стрелки/текст/выделение/blur/pixelate/обрезка, undo/redo,
  экспорт PNG и передача в OCR.
- **OCR.** `ocr.barcodes` — 28 форматов (zxing-cpp офлайн, `flutter_zxing`) на изображениях и PDF;
  `ocr.books` — OCR книг-изображений (CBZ/ZIP, EPUB, FB2, MOBI, XPS); история распознаваний (50 записей);
  сервис автовыключения ПК после пакета; ядро SLANet-таблиц (`lib/core/ocr/slanet_tables.dart`).
- **Конвертация (File Converter/VERT).** `convert.file` исполняет `OutputFileNameTemplate` и `postAction`
  (`MoveInArchiveFolder`/`Delete`), `convert.zip` (конвертация содержимого ZIP в новый архив), пакетная панель
  «Применить формат ко всем», пользовательские пресеты (`UserPresetStore`, импорт XML/JSON, экспорт JSON).
- **SnapOtter.** 30 новых шаблонов пайплайнов (всего 35), cron-расписания (`CronSchedule`, `PipelineScheduler`,
  экран «Расписания»), файловая библиотека (recent_files + OCR-документы + результаты заданий), «До/После» в листе
  результата, хранилище per-tool пресетов.
- **OneBox.** File viewer: XLSX/PPTX/ODF/RTF/EPUB (плюс прежние PDF/DOCX/EML/MSG); text-studio: regex,
  JSON/YAML/XML pretty/validate/convert, построчный diff; конвертер единиц (8 категорий, 44 единицы);
  Markdown-редактор с предпросмотром.
- **Windows/Android (Thumbwright/ImageToolbox).** COM-библиотека `OmniForgeShellExt.dll` (IExplorerCommand-подменю
  OCR/PDF/в PDF/открыть, IThumbnailProvider + IInitializeWithStream на WIC с EXIF-ориентацией), расширенные
  глаголы контекстного меню, CLI `twctl` (`thumbs`/`info`), Android-ярлыки и плитка Quick Settings.
- **Платформа.** MCP-сервер `POST /api/v1/mcp` (JSON-RPC 2.0: `initialize`, `tools/list`, 10 инструментов
  `omniforge_*`, аудит/токены как у REST); тема-студия (6 акцентов, AMOLED); новые операции добавлены в
  `PipelineCatalog` и универсальный API; локализация ru/en синхронна.

## Сборка и релизы

- Кнопка **Run workflow** в GitHub Actions (`Build & Release`) собирает Windows x64 (portable ZIP +
  установщик Inno Setup `OmniForge-setup-<version>.exe`) и Android APK (universal + split
  `arm64-v8a`/`armeabi-v7a`/`x86_64`) + **AAB** (`OmniForge-android-universal.aab`), встраивает
  `omniforge-cli.exe` и публикует rolling-prerelease **`auto-latest`** с манифестом `omniforge_update.json` и
  `SHA256SUMS.txt` (включая установщик, x86_64 APK и AAB; автообновление использует universal APK).
- Push тега `vX.Y.Z` создаёт стабильный GitHub Release.
- Манифест обновлений дублируется в ветки `updates` и `dist` (raw.githack + raw.githubusercontent — свежий контент сразу;
  jsDelivr — дополнительное CDN с возможной задержкой branch-кэша, устаревшее отсеивается по SHA-256); большие APK —
  частями по 18 МиБ; публичные gh-прокси (`gh-proxy.com`, `ghproxy.net`, `gh-proxy.org`, `ghfile.geekertao.top`) —
  резерв.

## Обновление по кнопке

«Настройки → Обновления → Проверить обновления». Проверка выполняется **только по явному нажатию**, без фоновых
запросов. Подробности: [`docs/08_UPDATES.md`](docs/08_UPDATES.md).

## Локальная разработка

```powershell
flutter pub get
dart run build_runner build
dart format --output=none --set-exit-if-changed lib test bin tool
flutter analyze --no-pub
flutter test --no-pub
node scripts/of-guard.mjs all
dart compile exe tool/omniforge_cli_entry.dart -o build/omniforge-cli.exe
$env:OMNIFORGE_STRESS = "1"; flutter test --no-pub test/stress/stress_test.dart  # стресс-тесты (по умолчанию skip)
```

Android-тесты нативного слоя (сканер, геометрия, OCR ONNX-мост, PDFBox-Android, Intents/ContentProvider/FGS):
`cd android && ./gradlew :app:testDebugUnitTest`.

Установщик Windows (`installer/omniforge.iss`, Inno Setup 6): собрать `flutter build windows --release`, сложить
`build\windows\x64\runner\Release\*` и `build\omniforge-cli.exe` в `build\windows\package\OmniForge`, затем
`ISCC.exe /DAppVersion=0.1.0 /DAppBuild=25 /DStageDir=... /DOutputDir=dist installer\omniforge.iss`
(в CI шаги `Build omniforge-cli.exe`, `Ensure Inno Setup`, `Build Windows installer` выполняются автоматически).

LibreOffice 26.8.4 для реальной конвертации офисных форматов:
`powershell -ExecutionPolicy Bypass -File scripts/install_libreoffice.ps1` (скачивает MSI с проверкой SHA-256 и
распаковывает в `engines/LibreOfficePortable` без прав администратора).

Компоненты для установки из приложения: `powershell -ExecutionPolicy Bypass -File scripts/pack_dependencies.ps1`
(пакеты `build/deps/of-dep-*.zip` + `dependencies.json`); публикация — workflow `Publish Dependencies`
(`gh workflow run publish-deps.yml`) или `gh release upload deps-latest ...` + ветка `deps`.

Движки и модели (Windows): `powershell -ExecutionPolicy Bypass -File scripts/fetch_engines.ps1 -UpdateLock`.
Модели для Android APK (ONNX PP-OCRv4 в `android/app/src/main/assets/models`, каталог git-ignored):
`bash scripts/fetch_android_models.sh --reuse-local --update-lock` (в CI job `android` скачивает и проверяет их сам).
Доноры для изучения: `powershell -ExecutionPolicy Bypass -File scripts/fetch_donors.ps1`.

### OCR-студия

«Инструменты → OCR и реквизиты»: распознавание изображений и PDF с selective OCR (страницы с текстовым слоем
пропускаются), языки RU/EN/смешанный, **пользовательская ONNX-модель распознавания PP-OCR + словарь TXT**
(файлы копируются в защищённый каталог приложения; Windows — `RapidOCR-json` через staging det/cls, Android —
нативный ONNX Runtime с выбранными rec-моделью и словарём), deskew + бинаризация, защита от 180°-переворота
(`doAngle`), экспорт TXT и
Markdown с исправлением переносов, таблицы XLSX/CSV, Searchable PDF с невидимым текстовым слоем и шрифтом Roboto,
реквизиты в `.omniforge.json`, полнотекстовый поиск FTS5 и поиск визуальных дубликатов dHash. На Windows доступен
«Быстрый захват»: Screen OCR по глобальному хоткею и распознавание изображений/файлов из буфера обмена. Все
операции выполняются офлайн через очередь заданий и `.omniforge/temp/` с проверкой SHA-256.
