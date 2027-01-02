# **СПЕЦИФИКАЦИЯ ИНТЕГРАЦИИ: OmniForge Integration & Ecosystem API**

# **1\. Назначение интеграционного слоя**

OmniForge проектируется не только как самостоятельное настольное или мобильное приложение, но и как **единый локальный движок обработки документов (Document Processing Hub)** для персональной экосистемы пользователя на платформах Windows и Android.

Целевая среда включает смежные личные сервисы:

* Архивы персональных документов и трекеры сроков действия (паспорта, полисы, лицензии, договоры).  
* Локальные синхронизаторы каталогов ПК ↔ мобильное устройство (Syncthing, FolderSync, adb-скрипты).  
* Персональные базы знаний и заметочники (Obsidian, Logseq, Notion Local).  
* Скрипты автоматизации рабочих процессов (PowerShell, Bash, Tasker, Termux).

Архитектура строится на принципе **Offline-First / LAN-ready**: вся функциональность выполняется строго локально на вычислительных ресурсах пользователя без отправки файлов или телеметрии во внешние облачные сервисы.

# **2\. Механизмы интеграции**

## **2.1. Локальный REST API и WebSocket-сервер (Windows и Android)**

### **Сетевой контур и безопасность**

* **Loopback Mode (по умолчанию)**: Сервер слушает интерфейс `http://127.0.0.1:48920`. Внешние подключения по локальной сети заблокированы.  
* **LAN Server Mode**: Опциональный режим с привязкой к `0.0.0.0:48920` или выделенному VPN-интерфейсу (Tailscale/WireGuard). Требует авторизацию через заголовок `Authorization: Bearer <TOKEN>`. Токены генерируются в настройках OmniForge с гранулярными правами (Scope-based) и экспортируются через QR-код. Поддерживается генерация локального самоподписанного TLS-сертификата (`https://`). Режим позволяет мобильным клиентам делегировать ресурсоёмкие операции (LibreOffice Conversion, PaddleOCR, инференс больших моделей) на мощный ПК.

### **Реестр эндпоинтов**

| Метод | Путь | Описание | Формат тела / параметров |
| :---- | :---- | :---- | :---- |
| `GET` | `/api/v1/health` | Проверка доступности, версий движков (OCR, FFmpeg, LibreOffice) | Отсутствует |
| `GET` | `/api/v1/presets` | Список доступных сохранённых пайплайнов обработки | Отсутствует |
| `POST` | `/api/v1/jobs/ocr` | Запуск задачи распознавания текста | `multipart/form-data или JSON с локальным путём` |
| `POST` | `/api/v1/jobs/convert` | Конвертация документа в целевой формат | Параметры качества, DPI, профиля PDF/A |
| `POST` | `/api/v1/jobs/pipeline/{preset_id}` | Исполнение составной цепочки обработки над набором файлов | Список файлов/URI \+ параметры переопределения |
| `POST` | `/api/v1/jobs/diff` | Сравнение двух документов (структурное и визуальное) | Пути к файлам base и target |
| `POST` | `/api/v1/jobs/redact` | Санитизация конфиденциальных данных (PII) | Правила маскирования или координаты регионов |
| `GET` | `/api/v1/jobs/{job_id}` | Опрос статуса, прогресса и результирующих путей | URL-параметр job\_id |
| `WS` | `/api/v1/events` | Полнодуплексный канал системных событий и прогресса задач | WebSocket Handshake |

| `POST` | `/api/v1/jobs/transcribe` | Офлайн-транскрибация аудио/видео через whisper.cpp | Путь к медиафайлу, модель (small/medium), язык (ru/auto), формат (txt/md/srt) |
| :---- | :---- | :---- | :---- |
| `POST` | `/api/v1/jobs/verify-signature` | Инспекция ЭП (.sig/.p7s/PDF) и проверка целостности | Путь к документу и (опционально) файлу откреплённой подписи, флаг apply\_stamp |
| `POST` | `/api/v1/jobs/mail-merge` | Пакетная генерация PDF по шаблону и таблице данных | Путь к шаблону (docx/pdf), путь к xlsx/csv, маска имени файла |
| `GET` | `/api/v1/search` | Полнотекстовый поиск по локальному индексу SQLite FTS5 | Query-параметры: q, date\_from, date\_to, limit (параметр `category` не поддерживается — 400 `unsupported_filter`) |
| `POST` | `/api/v1/lan-drop/share` | Создание одноразовой локальной сессии Instant LAN Drop (QR) | Путь к файлу, TTL (сек), одноразовый PIN/токен |
| `POST` | `/api/v1/mcp` | Локальный MCP-сервер (JSON-RPC 2.0, Streamable HTTP): `initialize`, `tools/list`, `tools/call` | JSON-RPC-запрос; требуется токен со scope `jobs:all` (или основной) |

### **Спецификация контрактов эндпоинтов**

#### **GET /api/v1/health**

Ответ сервера:

```
{
  "status": "ready",
  "version": "1.4.0",
  "host_platform": "windows-x64",
  "engines": {
    "ocr": { "name": "PP-OCRv5", "available": true, "acceleration": "CUDA" },
    "pdf": { "name": "PDFium", "available": true },
    "office": { "name": "LibreOffice", "available": true, "version": "24.2.1" },
    "media": { "name": "FFmpeg", "available": true }
  },
  "max_concurrent_jobs": 4
}
```

#### **POST /api/v1/jobs/ocr**

Тело запроса:

```
{
  "source_path": "C:\\Users\\User\\Documents\\Scan_2024.pdf",
  "languages": ["ru", "en"],
  "output_format": "searchable_pdf",
  "extract_entities": true,
  "options": {
    "deskew": true,
    "enhance_contrast": true,
    "detect_tables": true
  }
}
```

Ответ сервера:

```
{
  "job_id": "job_9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d",
  "status": "queued",
  "created_at": "2024-10-24T14:30:00Z",
  "estimated_duration_sec": 4.5
}
```

#### **POST /api/v1/jobs/convert**

Тело запроса:

```
{
  "source_path": "C:\\Users\\User\\Downloads\\Technical_Spec.docx",
  "target_format": "pdf",
  "pdfa_level": "PDF/A-2b",
  "target_size_kb": 2048,
  "rasterize_fallback_dpi": 300
}
```

#### **POST /api/v1/jobs/diff**

Тело запроса:

```
{
  "source_path_original": "C:\\Docs\\Agreement_v1.pdf",
  "source_path_modified": "C:\\Docs\\Agreement_v2.pdf",
  "granularity": "word",
  "render_visual_overlay": true
}
```

Ответ сервера:

```
{
  "job_id": "job_diff_c81f72",
  "status": "processing",
  "output_diff_pdf": "C:\\Docs\\Agreement_diff_visual.pdf",
  "output_report_json": "C:\\Docs\\Agreement_diff_report.json"
}
```

#### **POST /api/v1/jobs/redact**

Тело запроса:

```
{
  "source_path": "C:\\Docs\\Tax_Declaration.pdf",
  "rules": {
    "redact_inn": true,
    "redact_snils": true,
    "redact_passport": true,
    "custom_regex": ["\\b4[0-9]{12}(?:[0-9]{3})?\\b"]
  },
  "manual_regions": [
    { "page": 1, "x": 120, "y": 450, "width": 200, "height": 30 }
  ],
  "fill_color": "#000000"
}
```

#### **WS /api/v1/events**

Поток сообщений в канале:

```
{
  "event": "job.progress",
  "timestamp": "2024-10-24T14:30:02Z",
  "payload": {
    "job_id": "job_9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d",
    "percentage": 65,
    "current_stage": "ocr_page_recognition",
    "current_page": 2,
    "total_pages": 3
  }
}
```

### **MCP-сервер (Model Context Protocol, офлайн)**

Локальный API отдаёт MCP-сервер на `POST /api/v1/mcp` (JSON-RPC 2.0 поверх Streamable HTTP,
`Content-Type: application/json`): внешние сети не используются, авторизация и аудит — общие с остальным API
(`Authorization: Bearer <token>` или `X-API-Token`, scope `jobs:all`/основной токен; отсутствие токена — 401,
недостаточный scope — 403 `insufficient_scope`; запросы пишутся в `audit_logs` как `REST`). Уведомления
(`notifications/initialized`) возвращают `202 Accepted`, `GET` запрещён (`405`).

Поддерживаемые методы: `initialize` (согласование `protocolVersion`: `2025-03-26`/`2024-11-05`, `capabilities.tools`),
`ping`, `tools/list`, `tools/call`. Инструменты: `omniforge_health`, `omniforge_list_presets`,
`omniforge_search` (`q`, `limit`, `offset`, `date_from`, `date_to`), `omniforge_get_job` (`id`),
`omniforge_run_job` (`kind` из белого списка локального API + параметры), `omniforge_ocr` (`source_path`,
`languages`, `output_format`, `output_dir`, `extract_entities`, `options`), `omniforge_convert` (`source_path`,
`target_format`, `output_dir`), `omniforge_compress` (`source_path`, `preset`, `target_size_kb`, `output_dir`),
`omniforge_merge` (`source_paths`, `output_dir`), `omniforge_redact` (`source_path`, `output_dir`). Пути — только из
разрешённых каталогов (`api.allowedRoots`), как и у REST. Ошибки инструментов возвращаются в `result` с
`isError: true` и JSON-полезной нагрузкой; протокольные ошибки — JSON-RPC `error` (`-32600`, `-32601`, `-32602`,
`-32603`).

```json
{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"omniforge_ocr","arguments":{"source_path":"C:/scan.pdf","output_format":"searchable_pdf"}}}
```

## **2.2. Интерфейс командной строки — CLI (Windows)**

Для скриптовой интеграции поставляется автономный исполняемый модуль `omniforge-cli.exe`. Поддерживается флаг `--json`, переводящий вывод в строгий машиночитаемый JSON в поток `stdout`. Любые информационные логи при этом перенаправляются в `stderr`.

### **Коды возврата (Exit Codes)**

* `0`: Успешное выполнение операции.  
* `1`: Ошибка чтения/записи исходного файла или неверные пути.  
* `2`: Сбой системного движка (ошибка инференса OCR, падение LibreOffice).  
* `3`: Превышение таймаута выполнения задачи (Watchdog Timeout).  
* `4`: Невалидные аргументы командной строки или схема параметров.

### **Примеры использования CLI**

```
# OCR с генерацией Searchable PDF и извлечением сущностей
omniforge-cli.exe ocr `
  --input "C:\Inbox\Scan_Passport.pdf" `
  --lang ru,en `
  --searchable-pdf `
  --extract-meta `
  --out-dir "C:\Archive\Processed" `
  --json

# Пакетное исполнение именованного пайплайна
omniforge-cli.exe pipeline `
  --preset "archive_doc_3mb" `
  --input "C:\Scans\Batch01\page-001.jpg" `
  --threads 4 `
  --json

# Интеллектуальное сжатие PDF до заданного размера
omniforge-cli.exe compress `
  --input "C:\Reports\Quarterly.pdf" `
  --max-size 2MB `
  --out-dir "C:\Reports\Quarterly_small" `
  --json

# Прямая конвертация PDF в стандарт долгосрочного хранения PDF/A
omniforge-cli.exe convert `
  --input "C:\Contracts\Draft.pdf" `
  --to pdfa `
  --pdfa-level 2b `
  --out-dir "C:\Contracts\out" `
  --json
# (для .docx сначала выполните convert --to pdf, затем convert --to pdfa)


# Офлайн-транскрибация аудио/видео
omniforge-cli.exe transcribe `
  --input "meeting.m4a" `
  --model medium `
  --lang ru `
  --format md,srt `
  --json

# Инспекция и проверка электронной подписи с простановкой штампа
omniforge-cli.exe verify-sig `
  --input "contract.pdf" `
  --sig "contract.pdf.sig" `
  --stamp-out "C:\Contracts\out\contract_stamped.pdf" `
  --json
# имя результата — <имя>_stamp.pdf в каталоге из --stamp-out

# Пакетная генерация документов по шаблону и реестру
omniforge-cli.exe mail-merge `
  --template "act_template.docx" `
  --data "registry.xlsx" `
  --out-dir "./acts" `
  --json
```

## **2.3. Android Intents, Deep Links и ContentProvider**

Межпроцессное взаимодействие (IPC) на платформе Android организуется через стандартные компоненты системы с минимальной задержкой.

### **Пользовательские Intent Actions**

#### **com.omniforge.action.OCR**

Вызывает модуль распознавания без отображения UI либо с показом минималистичного Bottom Sheet.

* **Входные Extras**:  
  * `android.intent.extra.STREAM` (`Uri`): URI исходного файла через `content://`.  
  * `extra_lang` (`String[]`): Массив кодов языков (например, `["ru", "en"]`).  
  * `extra_output_mode` (`String`): Режимы `"SEARCHABLE_PDF"`, `"PLAIN_TEXT"`, `"STRUCTURED_JSON"`.  
  * `extra_return_text` (`boolean`): Необходимость возврата текстового блока прямо в объекте Intent.  
* **Результат (`ActivityResult`)**:  
  * `EXTRA_STREAM` (`Uri`): Доступ к обработанному файлу через защищённый `FileProvider` (`com.thodstein.omniforge.fileprovider`, каталог `cache/result_inbox/`, `FLAG_GRANT_READ_URI_PERMISSION`).  
  * `extra_extracted_text` (`String`): Полный распознанный текст.  
  * `extra_meta_json` (`String`): Сериализованный блок метаданных.  
  * `extra_error` (`String`, при ошибке/отмене): причина; результат — `RESULT_CANCELED`.  
  * Реализация: прозрачный `ExternalActionActivity` (стандартный launch mode) принимает действия `OCR`/`CONVERT`/`RUN_PIPELINE` (текущие и legacy), передаёт intent в `MainActivity` с внутренним `request_id` и возвращает `ActivityResult` после завершения задания; обычный запуск без ожидания результата не требует `startActivityForResult`.

#### **com.omniforge.action.RUN\_PIPELINE**

* **Входные Extras**:  
  * `extra_preset_id` (`String`): Идентификатор пайплайна (например, `"compress_and_sign"`).  
  * `extra_stream_list` (`ArrayList<Uri>`): Список обрабатываемых документов.

#### **com.omniforge.action.SCAN\_DOCUMENT**

Запускает камеру OmniForge с автоопределением границ, выравниванием перспективы и нормализацией контраста. Возвращает Searchable PDF и распознанный текст без необходимости внедрения OCR-библиотек в вызывающее приложение.

### **Схема Deep Links**

Для вызова из веб\-компонентов, заметочников и PWA поддерживается кастомная схема URL:t  
omniforge://pipeline/archive\_document?uri=content%3A%2F%2Fcom.myapp%2Ffiles%2Fdoc.pdf\&callback=myapp%3A%2F%2Fprocessed

````

#### Защищённый ContentProvider
* **Authority**: `com.omniforge.provider.ecosystem`
* **Доступ**: Чтение статусов задач, истории документов и списка пресетов. Защищается проверкой цифровой подписи вызывающего пакета (`android:protectionLevel="signature"`) или кастомным permission с подтверждением доверия пользователем в UI OmniForge:
```xml
<permission
    android:name="com.omniforge.permission.READ_DOCUMENT_HUB"
    android:protectionLevel="dangerous" />
````

## **2.4. Горячие папки (Watch Folders) и файловая шина**

Режим файловой шины оптимизирован для работы в фоне совместно с локальными демонами синхронизации каталогов (Syncthing, Nextcloud Desktop).

### **Логика работы**

1. **Правила обработки**: Каждая связь задаётся кортежем:  
   `Source Directory` \$\\rightarrow\$ `Extension Filter (*.pdf, *.jpg)` \$\\rightarrow\$ `Pipeline ID` \$\\rightarrow\$ `Destination Directory`.  
2. **Атомарная фиксация файлов**:  
   * Входные файлы считываются только после прекращения изменения размера (File Lock / Settle Time).  
   * Результирующий файл в целевом каталоге формируется с промежуточным расширением:  
     `<filename>.pdf.tmp_<uuid>`  
   * После 100% завершения записи и валидации контрольной суммы файл атомарно переименовывается в финальное имя `<filename>.pdf`. Внешние трекеры не получают доступ к частично записанным данным.  
3. **Sidecar-метаданные**: В момент переименования основного файла рядом создаётся файл схемы `<filename>.omniforge.json`.

## **2.5. Локальные Webhooks (Callback URL)**

При завершении асинхронных операций OmniForge отправляет HTTP POST запрос на локальные сервисы пользователя:

* **Формат вызова**: `POST http://127.0.0.1:<PORT>/<USER_PATH>`  
* **Заголовки**:  
  * `Content-Type: application/json`  
  * `X-OmniForge-Signature: sha256=<HMAC_SECRET>` (опционально, если задан секрет)  
* **Тело вызова**: Полный JSON-пакет метаданных по контракту sidecar-файла.

# **3\. Единый контракт метаданных (.omniforge.json)**

Файл создаётся со строгим соблюдением спецификации JSON Schema v1.0 и кодировкой UTF-8.

```
{
  "$schema": "https://omniforge.local/schemas/metadata-v1.json",
  "schema_version": "1.0",
  "job_id": "job_e3b0c442-98fc-1c14-9afb-4c76013662d8",
  "processed_at": "2024-10-24T14:32:15.102Z",
  "pipeline_used": "receipts_and_contracts_standard",
  "source": {
    "original_filename": "IMG_20241024_173012.jpg",
    "original_size_bytes": 4823910,
    "original_sha256": "4b227777d4dd1fc61c6f884f48641d02b4d121d3fd328cb08b5531fcacdabf8a"
  },
  "output": {
    "filename": "IMG_20241024_173012.pdf",
    "path": "C:\\Archive\\2024\\Documents\\IMG_20241024_173012.pdf",
    "mime_type": "application/pdf",
    "size_bytes": 1146880,
    "sha256": "8f434346648f6b96df89dda901c5176b10a6d83961dd3c1ac88b59b2dc327aa4",
    "page_count": 1,
    "is_searchable_pdf": true,
    "is_pdfa": true
  },
  "ocr": {
    "engine": "PP-OCRv5",
    "languages": ["ru", "en"],
    "confidence_avg": 0.964,
    "text_file_path": "C:\\Archive\\2024\\Documents\\IMG_20241024_173012.txt",
    "has_tables": true,
    "full_text_snippet": "ДОГОВОР ОКАЗАНИЯ УСЛУГ № 148/24\nг. Москва, 24 октября 2024 г..."
  },
  "extracted_entities": {
    "dates_found": [
      {
        "date_iso": "2024-10-24",
        "type": "issue_date",
        "raw_text": "24 октября 2024 г.",
        "confidence": 0.98
      },
      {
        "date_iso": "2025-10-24",
        "type": "valid_until",
        "raw_text": "до 24 октября 2025 года включительно",
        "confidence": 0.92
      }
    ],
    "document_numbers": [
      {
        "category": "contract_number",
        "value": "148/24",
        "context": "ДОГОВОР ОКАЗАНИЯ УСЛУГ № 148/24"
      }
    ],
    "detected_category": "договор",
    "keywords": [
      "оказание услуг",
      "исполнитель",
      "заказчик",
      "акт приема-передачи"
    ],
    "pii_redacted": false
  }
}
```

# **4\. Сценарии интеграции**

## **Сценарий 1: Связка с личным архивом и трекером сроков документов**

Пользователь фотографирует полис ОСАГО или рабочий контракт камерой мобильного устройства:

1. Захват изображения происходит через вызов `com.omniforge.action.SCAN_DOCUMENT`.  
2. Встроенный конвейер выравнивает геометрию, компрессирует документ в PDF/A объёмом до 2 МБ и запускает OCR.  
3. Модуль экстракции сущностей фиксирует тип документа `страховой полис` и дату истечения `valid_until: 2025-11-12`.  
4. Внешний трекер сроков считывает готовый `.omniforge.json`, добавляет напоминание за 30 и 7 дней до даты окончания и помещает файл в категорию «Страхование» без ручного ввода данных.

## **Сценарий 2: Локальный синхронизатор ПК ↔ Смартфон (Distributed OCR)**

Организация конвейера распределённой обработки для экономии батареи смартфона:

1. Мобильное устройство сбрасывает необработанные фото чеков и документов в синхронизируемый каталог `Sync/Raw_Scans`.  
2. Горячая папка OmniForge на стационарном ПК перехватывает новые файлы.  
3. ПК задействует ускорение GPU для OCR высокой плотности, переводит документы в компактный векторный PDF и формирует sidecar-файлы.  
4. Готовые данные складываются в каталог `Sync/Archive_Ready`, откуда синхронизатор автоматически загружает оптимизированные файлы обратно на смартфон.

## **Сценарий 3: Наполнение базы знаний (Markdown-конвейер)**

Интеграция с Obsidian и Logseq:

1. В проводнике Windows пользователь перетаскивает входящий документ (PDF со сканом, DOCX-отчёт или скриншот таблицы) на ярлык пресета «To Markdown».  
2. CLI-модуль OmniForge транскрибирует контент: распознаёт и форматирует таблицы в Markdown-разметку, сохраняет иллюстрации в каталог вложений `attachments/` и генерирует итоговый `.md`\-файл с полным текстом и Frontmatter-метаданными.  
3. Заметка сразу отображается в локальном графе заметочника и индексируется полнотекстовым поиском.

## **Сценарий 4: Встраивание без зависимостей через Android Intent**

Разработка стороннего личного приложения (например, менеджера личных финансов):

1. Разработчик исключает тяжёлые нативные библиотеки OCR (Tesseract, Paddle Lite) из сборки приложения, сокращая размер APK на десятки мегабайт.  
2. При нажатии «Сканировать чек» отправляется системный `Intent` в OmniForge.  
3. OmniForge производит захват и распознавание чека, возвращая JSON-список позиций, итоговую сумму и дату через стандартный контракт `ActivityResult`.

# **5\. Безопасность интеграционного контура**

```
+-------------------------------------------------------------------------+
|                              ВНЕШНИЙ ЗАПРОС                             |
|           (CLI Аргументы / REST API Запрос / Android Intent)            |
+-------------------------------------------------------------------------+
                                     |
                                     v
+-------------------------------------------------------------------------+
|                         УРОВЕНЬ АВТОРИЗАЦИИ                             |
|  - Bearer Token / Scope Validation (для REST / LAN)                     |
|  - Signature & Permission Check (для Android IPC)                       |
+-------------------------------------------------------------------------+
                                     |
                                     v
+-------------------------------------------------------------------------+
|                       PATH TRAVERSAL ЗАЩИТА                             |
|  - Каноникализация путей (Path Resolution)                              |
|  - Проверка вхождения в Storage Allowlist                               |
+-------------------------------------------------------------------------+
                                     |
                                     v
+-------------------------------------------------------------------------+
|                         ЯДРО ДВИЖКА OMNIFORGE                           |
|        [Обработка файлов] ---> [Генерация .omniforge.json]              |
+-------------------------------------------------------------------------+
                                     |
                                     v
+-------------------------------------------------------------------------+
|                          АУДИТ И ЛОГИРОВАНИЕ                            |
|             Запись транзакции в защищённую локальную SQLite БД          |
+-------------------------------------------------------------------------+
```

## **Белый список директорий (Path Traversal Protection)**

API и CLI-интерфейсы отклоняют любые запросы на чтение или запись, если запрашиваемый путь выходит за пределы предварительно сконфигурированных в настройках пользователя директорий (Allowlist).

* Относительные пути каноникализируются (`GetFullPath` / `realpath`) до проверки прав доступа.  
* Использование переходов `../` пресекается на этапе валидации запроса с возвратом кода ошибки HTTP 403 / Exit Code 1\.

## **Изоляция токенов доступа (Scope-based Access Control)**

Для сетевых вызовов по LAN каждый токен привязывается к ограниченному списку возможностей:

* `read:presets` — просмотр списка доступных пайплайнов.  
* `jobs:ocr` — право запуска OCR.  
* `jobs:redact` — доступ к функциям маскирования и удаления данных.  
* `jobs:all` — полный административный доступ.

Токены хранятся в зашифрованном виде с использованием Windows DPAPI (Data Protection API) на настольной платформе и Android Keystore на мобильной.

## **Локальный аудит-лог**

Все факты внешних вызовов фиксируются в системной локальной базе SQLite:

* Метка времени (ISO-8601).  
* Вызывающий интерфейс (`REST`, `CLI`, `INTENT`).  
* Идентификатор клиента / токена (или `PackageName` вызывающего Android-приложения).  
* Запрошенная операция и пути к файлам.  
* Результирующий статус операции (Success / Error Code).

