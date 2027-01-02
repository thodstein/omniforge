import 'dart:convert';

/// Протокольные константы и чистые помощники MCP-сервера OmniForge.
///
/// MCP (Model Context Protocol) — JSON-RPC 2.0 поверх локального
/// `POST /api/v1/mcp` (Streamable HTTP, `application/json`). Сервер офлайн:
/// никаких внешних вызовов, доступ только к локальным заданиям и данным
/// с той же авторизацией и аудитом, что и остальной локальный API.

/// Имя сервера в ответе `initialize`.
const String kMcpServerName = 'OmniForge';

/// Последняя поддерживаемая ревизия протокола MCP.
const String kMcpLatestProtocolVersion = '2025-03-26';

/// Поддерживаемые ревизии (в порядке приоритета).
const List<String> kMcpSupportedProtocolVersions = <String>[
  '2025-03-26',
  '2024-11-05',
];

/// Согласует версию протокола: если клиент просит поддерживаемую — отвечаем
/// ею, иначе — последней поддерживаемой.
String negotiateMcpProtocolVersion(String? requested) {
  final value = (requested ?? '').trim();
  if (kMcpSupportedProtocolVersions.contains(value)) return value;
  return kMcpLatestProtocolVersion;
}

/// Успешный JSON-RPC-ответ.
Map<String, Object?> mcpResult(Object? id, Object? result) {
  return <String, Object?>{'jsonrpc': '2.0', 'id': id, 'result': result};
}

/// JSON-RPC-ошибка.
Map<String, Object?> mcpError(
  Object? id,
  int code,
  String message, {
  Object? data,
}) {
  return <String, Object?>{
    'jsonrpc': '2.0',
    'id': id,
    'error': <String, Object?>{'code': code, 'message': message, 'data': ?data},
  };
}

/// Результат `tools/call`: текстовый блок с JSON-полезной нагрузкой.
Map<String, Object?> mcpToolCallResult(
  Object? payload, {
  bool isError = false,
}) {
  final text = payload is String ? payload : jsonEncode(payload);
  return <String, Object?>{
    'content': <Map<String, Object?>>[
      <String, Object?>{'type': 'text', 'text': text},
    ],
    'isError': isError,
  };
}

Map<String, Object?> _tool(
  String name,
  String description, {
  Map<String, Object?> properties = const <String, Object?>{},
  List<String> required = const <String>[],
  bool additionalProperties = false,
}) {
  return <String, Object?>{
    'name': name,
    'description': description,
    'inputSchema': <String, Object?>{
      'type': 'object',
      'properties': properties,
      'required': required,
      'additionalProperties': additionalProperties,
    },
  };
}

Map<String, Object?> _str(String description) => <String, Object?>{
  'type': 'string',
  'description': description,
};

Map<String, Object?> _int(String description, {int? minimum, int? maximum}) {
  return <String, Object?>{
    'type': 'integer',
    'description': description,
    'minimum': ?minimum,
    'maximum': ?maximum,
  };
}

Map<String, Object?> _bool(String description) => <String, Object?>{
  'type': 'boolean',
  'description': description,
};

Map<String, Object?> _strList(String description) => <String, Object?>{
  'type': 'array',
  'items': <String, Object?>{'type': 'string'},
  'description': description,
};

/// Каталог инструментов MCP (`tools/list`).
///
/// Возвращает новые копии карт, чтобы вызывающий код не мог случайно
/// изменить статический шаблон.
List<Map<String, Object?>> mcpToolDefinitions() {
  return <Map<String, Object?>>[
    _tool(
      'omniforge_health',
      'Состояние локального API и движков OmniForge (без раскрытия путей).',
    ),
    _tool(
      'omniforge_list_presets',
      'Список пресетов пайплайнов и конвертации OmniForge.',
    ),
    _tool(
      'omniforge_search',
      'Полнотекстовый поиск по проиндексированным OCR-документам.',
      properties: <String, Object?>{
        'q': _str('Поисковый запрос (обязателен).'),
        'limit': _int(
          'Размер страницы, 1..100 (по умолчанию 20).',
          minimum: 1,
          maximum: 100,
        ),
        'offset': _int('Смещение, 0..10000.', minimum: 0, maximum: 10000),
        'date_from': _str('Начало периода (ISO-8601 или epoch).'),
        'date_to': _str('Конец периода (ISO-8601 или epoch).'),
      },
      required: <String>['q'],
    ),
    _tool(
      'omniforge_get_job',
      'Статус и прогресс задания по идентификатору.',
      properties: <String, Object?>{'id': _str('Идентификатор задания.')},
      required: <String>['id'],
    ),
    _tool(
      'omniforge_run_job',
      'Универсальное задание OmniForge: kind из белого списка локального API '
          'и параметры (пути — внутри разрешённых каталогов).',
      properties: <String, Object?>{
        'kind': _str('Тип задания (например, image.resize, pdf.compress).'),
        'input': <String, Object?>{
          'type': 'object',
          'description': 'Параметры задания.',
        },
      },
      required: <String>['kind'],
      additionalProperties: true,
    ),
    _tool(
      'omniforge_ocr',
      'Распознавание текста/таблиц или Searchable PDF для файла.',
      properties: <String, Object?>{
        'source_path': _str('Путь к изображению/PDF в разрешённых каталогах.'),
        'languages': _str('Языки: ru, en, mixed (или массив).'),
        'output_format': _str('text | md | searchable_pdf | tables.'),
        'output_dir': _str('Каталог результата (в разрешённых каталогах).'),
        'extract_entities': _bool('Извлекать реквизиты.'),
        'options': <String, Object?>{
          'type': 'object',
          'description': 'Опции OCR.',
        },
      },
      required: <String>['source_path'],
      additionalProperties: true,
    ),
    _tool(
      'omniforge_convert',
      'Конвертация файла в целевой формат (реестр конвертаций OmniForge).',
      properties: <String, Object?>{
        'source_path': _str('Путь к исходному файлу.'),
        'target_format': _str('Целевой формат, например docx, epub, mp4.'),
        'output_dir': _str('Каталог результата.'),
      },
      required: <String>['source_path', 'target_format'],
      additionalProperties: true,
    ),
    _tool(
      'omniforge_compress',
      'Сжатие PDF до пресета или целевого размера.',
      properties: <String, Object?>{
        'source_path': _str('Путь к PDF.'),
        'output_dir': _str('Каталог результата.'),
        'preset': _str('Пресет сжатия (screen | ebook | office | print).'),
        'target_size_kb': _int('Целевой размер в КБ.'),
      },
      required: <String>['source_path'],
      additionalProperties: true,
    ),
    _tool(
      'omniforge_merge',
      'Объединение PDF и документов в один PDF.',
      properties: <String, Object?>{
        'source_paths': _strList('Массив путей к файлам.'),
        'output_dir': _str('Каталог результата.'),
      },
      additionalProperties: true,
    ),
    _tool(
      'omniforge_redact',
      'True Redaction PDF (PII/шаблоны) с растрированием выбранных страниц.',
      properties: <String, Object?>{
        'source_path': _str('Путь к PDF.'),
        'output_dir': _str('Каталог результата.'),
      },
      required: <String>['source_path'],
      additionalProperties: true,
    ),
  ];
}
