# OmniForge

Персональный локальный кроссплатформенный комбайн для работы с документами, OCR, изображениями, медиа и архивами.

- **Платформы:** Windows 10/11 x64 и Android (API 26+).
- **Стек:** Flutter 3.50.3 / Dart 3.14.3 (Material 3, Riverpod 3, Drift 2.36 + SQLCipher), нативные движки-сайдкары на
  Windows (`engines/`), Kotlin/JNI на Android. **Без Python. 100% Offline-First.**
- **Документация:** [`SPEC.md`](SPEC.md) — полное ТЗ; [`INTEGRATION_API.md`](INTEGRATION_API.md) — REST/WS/CLI/Android
  IPC и контракт `.omniforge.json`; [`AGENT_PLAYBOOK.md`](AGENT_PLAYBOOK.md) — манифест движков, доноры и чек-листы
  этапов; [`ARCHITECTURE.md`](ARCHITECTURE.md) — архитектура; [`PROGRESS.md`](PROGRESS.md) — статус этапов;
  [`AGENTS.md`](AGENTS.md) — правила для AI-агентов.

## Возможности (по этапам ТЗ)

| Этап | Содержание                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| ---- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1    | Каркас Win + Android, Riverpod, Drift/SQLCipher, `ProcessingEngineAdapter`, ProcessRunner, TempFileManager, биометрия/PIN, MD3 UI, обновления по кнопке                                                                                                                                                                                                                                                                                                              |
| 2    | ✅ Изображения (ImageMagick + нативные кодеки Android), сжатие до целевого веса, EXIF/GPS (чтение/редактирование/удаление/JSON), мобильный сканер CameraX (границы, перспектива, фильтры, PDF)                                                                                                                                                                                                                                                                       |
| 3    | ✅ PDF-студия: MuPDF + QPDF (Windows) / PDFBox-Android + PdfRenderer (Android): merge/split (диапазоны, шаг, закладки, белые листы, размер), визуальный редактор страниц, N-up/буклет/развороты, сжатие до веса, AES-256 и права, True Redaction + PII, водяные знаки/номера/Бейтс/штампы ЭП и факсимиле, Diff, структурный PDF/A + проверка, AcroForm + зашифрованные карточки, инспектор `.sig`/`.p7s`/PDF-подписей, QR-разделители, восстановление и линеаризация |
| 4    | ✅ Офлайн OCR: RapidOCR-json v1.1.0 (Windows) / ONNX Runtime Android, нормализатор омоглифов и CER-фикстуры, TXT/Markdown/таблицы XLSX+CSV, Searchable PDF (невидимый слой), реквизиты `.omniforge.json`, FTS5-поиск, dHash-дубликаты, быстрый захват экрана/буфера Windows (сборки/тесты; smoke на Android и интерактивный захват — `BLOCKED`)                                                                                                                      |
| 5    | ✅ Документы, медиа и архивы: реестр конвертаций (LibreOffice/Pandoc/DjVuLibre, книги EPUB/FB2→MD/TXT/PDF), JSON↔YAML↔XML↔CSV↔TSV↔XLSX, кодировки CP1251/CP866/KOI8-R/ISO-8859-5, шаблонное переименование, EML/MSG→PDF+вложения, VCF/ICS→таблицы, FFmpeg (перекодирование, stream-copy trim, EBU R128, 2-pass до веса, кадры/обложки), 7-Zip (ZIP/7Z/TAR/GZ/BZ2/XZ, AES-256, тома), whisper.cpp, XLSX Diff/Merge, Mail Merge DOCX                                   |
| 6    | ✅ Пайплайны (визуальный конструктор графа, 5 шаблонов, `pipeline.run`), статистика задач, горячие папки (debounce, `.omniforge.json`), перенос профиля `.omniforge-config.json`, контекстное меню Windows `HKCU` (топ-5 избранных) и трей, Android Foreground Service + плитка Quick Settings (runtime smoke — `BLOCKED`)                                                                                                                                           |
| 7    | ✅ Локальный REST + WebSocket API (loopback/LAN-токен, аудит), CLI `omniforge-cli` (`--json`, 13 команд, AOT exe), Android Custom Intents + read-only ContentProvider, Instant LAN Drop (QR/TTL), Safe Preview, стресс-тесты (10 000 файлов; PDF 1200 стр.), Zero Telemetry аудит, Windows ZIP + установщик Inno Setup, Android APK universal + `arm64-v8a`/`armeabi-v7a`/`x86_64` (Android runtime smoke — `BLOCKED`)                                               |

### Документы, медиа и архивы (Этап 5)

- **Документы и данные** («Инструменты → Документы и данные»): универсальная конвертация по курируемому реестру
  (LibreOffice Headless при наличии `soffice.exe`, Pandoc, DjVuLibre, книги EPUB/FB2 → Markdown/TXT/HTML/PDF,
  JSON↔YAML↔XML↔CSV↔TSV↔XLSX), EML/MSG → PDF с шапкой и вложениями (или HTML/TXT), VCF/ICS → CSV/XLSX,
  перекодировка текста (UTF-8/UTF-8 BOM/UTF-16/Windows-1251/CP866/KOI8-R/ISO-8859-5) с LF/CRLF, переименование по
  шаблону (`{date}`, `{counter:03d}`, `{orig_name}`, regex, транслитерация ГОСТ 7.79-2000) с предпросмотром и
  подтверждением, Mail Merge DOCX по таблице XLSX, сравнение и объединение книг XLSX.
- **Медиа** («Инструменты → Медиа»): FFmpeg/FFprobe — перекодирование аудио/видео (включая H.264/H.265/AV1 и
  пресет 3CX `3cx.wav`), извлечение аудио и обложек, stream-copy обрезка без пережатия, нормализация громкости
  EBU R128, 2-pass сжатие видео/аудио до целевого размера, извлечение кадров; транскрибация whisper.cpp
  (`models/whisper/ggml-small-q5_1.bin`) в TXT/SRT/VTT.
- **Архивы** («Инструменты → Архивы»): 7-Zip CLI — создание/распаковка/просмотр ZIP, 7Z, TAR, GZ, BZ2, XZ,
  AES-256 для ZIP/7Z, шифрование заголовков 7z (`-mhe=on`), многотомные архивы заданного размера, безопасная
  проверка путей. ZSTD и RAR установленным `7za 9.20` не поддерживаются (честное ограничение).
- **Движки:** `ffmpeg.exe`, `ffprobe.exe`, `7za.exe`, `pandoc.exe`, `ddjvu.exe`, `whisper-cli.exe` и модель
  Whisper скачиваются `scripts/fetch_engines.ps1`. LibreOffice Headless опционален: положите портативный
  `soffice.exe` в `engines/LibreOfficePortable/program/` (или задайте `OMNIFORGE_SOFFICE`/PATH). На Android
  работают чистый Dart (данные, кодировки, книги EPUB/FB2, почта, VCF/ICS, XLSX/Mail Merge, переименование),
  а sidecar-инструменты (LibreOffice/Pandoc/FFmpeg/7-Zip/Whisper) доступны только в Windows-версии.

### Пайплайны, горячие папки и профиль (Этап 6)

- **Пайплайны** («Инструменты → Пайплайны»): визуальный конструктор графа с узлами-инструментами (вход, OCR,
  конвертация, изображения, PDF, архивы, медиа, транскрибация, условия, выход), ветвлениями `true`/`false`,
  параметрами, валидацией и сохранением в Drift. 5 шаблонов: OCR → Searchable PDF, PDF → 5 МБ, PDF/A, ZIP,
  транскрибация. Запуск ставит `pipeline.run` в очередь; каждый вход исполняется изолированно, результаты
  коммитятся через `.omniforge/temp/` + SHA-256; узел `output.manifest` пишет `.omniforge.json`.
- **Горячие папки** («Настройки → Горячие папки»): правило `источник → пайплайн → каталог результатов`, фильтр
  расширений, debounce `settleMs`, переключатель и статусы; новые файлы автоматически отправляются в пайплайн,
  результаты в `destDir` и `.omniforge` игнорируются.
- **Профиль** («Настройки → Профиль и перенос»): экспорт/импорт `.omniforge-config.json` (настройки, пайплайны,
  профили сжатия, горячие папки) между Windows и Android; секреты, токены, PIN и `ENC:`-значения исключаются.
- **Статистика задач**: обработано/ошибки/отменено/очередь, байты и экономия, средние длительность/скорость.
- **Системная интеграция:** Windows — подменю «OmniForge» в контекстном меню Проводника (`HKCU`, без прав
  администратора, топ-5 избранных пайплайнов, запуск `--pipeline`), сворачивание в трей; Android — Foreground
  Service (`dataSync`) для фоновой очереди и плитка Quick Settings «Сканер OCR».

### Интеграция: API, CLI, LAN Drop и Safe Preview (Этап 7)

- **Локальный API** («Настройки → Локальный API»): REST + WebSocket на `127.0.0.1:48920` (настраиваемый порт),
  опциональный LAN-режим только с токеном, `Authorization: Bearer`/`X-API-Token`, журнал запросов в `audit_logs`.
  Эндпоинты: `health`, `presets`, `search`, `jobs/{ocr,convert,pipeline,diff,redact,transcribe,mail-merge,
verify-signature,merge,compress}`, `jobs/{id}`, `lan-drop/share`, `WS /api/v1/events`. Токен хранится в
  защищённом хранилище (KeyStore) и не логируется.
- **CLI** `omniforge-cli.exe` (входит в Windows ZIP и установщик): `health`, `search`, `ocr`, `convert`,
  `compress`, `merge`, `pipeline`, `transcribe`, `diff`, `redact`, `mail-merge`, `verify-signature`; `--json`,
  `--api-url`, `--token` (или `OMNIFORGE_API_URL`/`OMNIFORGE_API_TOKEN`), `--async`, `--timeout`. Коды выхода:
  `0` успех, `1` сеть/IO, `2` ошибка задания, `3` таймаут, `4` аргументы/HTTP 4xx. Примеры:

  ```powershell
  .\omniforge-cli.exe health --json
  .\omniforge-cli.exe ocr --input scan.pdf --lang ru,en --searchable-pdf --out-dir out --json
  .\omniforge-cli.exe compress --input doc.pdf --max-size 5MB --out-dir out --json
  .\omniforge-cli.exe pipeline --preset ocr-searchable-pdf --input scan.pdf --out-dir out --json
  ```

- **Android:** Custom Intents `com.thodstein.omniforge.action.RUN_PIPELINE`/`.CONVERT`/`.OCR` (`pipeline_id`/
  `pipeline_name`, `input_paths`/`EXTRA_STREAM`, `target_format`, `output_format`, `output_dir`, `languages`),
  read-only ContentProvider `com.thodstein.omniforge.provider` (permission `READ_RESULTS`: `health`, `jobs`,
  `jobs/<id>`, `presets`, `search`), разбор через Dart-мост и `JobQueueService`.
- **Instant LAN Drop** («Задачи» → кнопка QR у завершённой задачи): одноразовая ссылка + QR для передачи файлов
  на телефон/ПК по локальной сети (TTL, лимит скачиваний, без интернета и облаков; TLS не используется — только
  доверенная сеть).
- **Safe Preview** («Инструменты → Безопасный просмотр»): просмотр PDF/DOCX/EML/MSG без выполнения макросов,
  скриптов, ссылок и сети; предупреждения и список вложений без открытия.
- **Надёжность:** стресс-тесты `test/stress/stress_test.dart` (10 000 файлов; PDF 1200 страниц, 300/600 DPI) и
  аудит Zero Telemetry `test/security/offline_zero_telemetry_audit_test.dart`.

## Сборка и релизы

- Кнопка **Run workflow** в GitHub Actions (`Build & Release`) собирает Windows x64 (portable ZIP +
  установщик Inno Setup `OmniForge-setup-<version>.exe`) и Android APK (universal + split
  `arm64-v8a`/`armeabi-v7a`/`x86_64`), встраивает `omniforge-cli.exe` и публикует rolling-prerelease
  **`auto-latest`** с манифестом `omniforge_update.json` и `SHA256SUMS.txt` (включая установщик и x86_64 APK).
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
`ISCC.exe /DAppVersion=0.1.0 /DAppBuild=14 /DStageDir=... /DOutputDir=dist installer\omniforge.iss`
(в CI шаги `Build omniforge-cli.exe`, `Ensure Inno Setup`, `Build Windows installer` выполняются автоматически).

Движки и модели (Windows): `powershell -ExecutionPolicy Bypass -File scripts/fetch_engines.ps1 -UpdateLock`.
Модели для Android APK (ONNX PP-OCRv4 в `android/app/src/main/assets/models`, каталог git-ignored):
`bash scripts/fetch_android_models.sh --reuse-local --update-lock` (в CI job `android` скачивает и проверяет их сам).
Доноры для изучения: `powershell -ExecutionPolicy Bypass -File scripts/fetch_donors.ps1`.

### OCR-студия

«Инструменты → OCR и реквизиты»: распознавание изображений и PDF с selective OCR (страницы с текстовым слоем
пропускаются), языки RU/EN/смешанный, deskew + бинаризация, защита от 180°-переворота (`doAngle`), экспорт TXT и
Markdown с исправлением переносов, таблицы XLSX/CSV, Searchable PDF с невидимым текстовым слоем и шрифтом Roboto,
реквизиты в `.omniforge.json`, полнотекстовый поиск FTS5 и поиск визуальных дубликатов dHash. На Windows доступен
«Быстрый захват»: Screen OCR по глобальному хоткею и распознавание изображений/файлов из буфера обмена. Все
операции выполняются офлайн через очередь заданий и `.omniforge/temp/` с проверкой SHA-256.
