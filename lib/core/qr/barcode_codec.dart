import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_zxing/core.dart' as zxing;

/// Ошибка распознавания штрихкодов с понятным пользователю сообщением.
class BarcodeDecodeException implements Exception {
  const BarcodeDecodeException(this.message, {this.cause});

  /// Русское сообщение для пользователя.
  final String message;

  /// Исходная ошибка (zxing-cpp, ввод-вывод), если есть.
  final Object? cause;

  @override
  String toString() => message;
}

/// Описание поддерживаемого формата штрихкода.
class BarcodeFormatInfo {
  const BarcodeFormatInfo({required this.id, required this.labelEn});

  /// Стабильный идентификатор формата (как имя перечисления zxing-cpp).
  final String id;

  /// Человекочитаемое английское название формата (как в zxing-cpp).
  final String labelEn;

  @override
  String toString() => labelEn;
}

/// Распознанный штрихкод.
class ScannedBarcode {
  const ScannedBarcode({
    required this.text,
    required this.formatId,
    this.formatLabel,
    this.bytes,
    this.points,
  });

  /// Текст (для бинарных данных — экранированное представление zxing-cpp).
  final String text;

  /// Канонический идентификатор формата из [BarcodeCodec.supportedFormats].
  final String formatId;

  /// Отображаемое название формата (например, «QR Code»).
  final String? formatLabel;

  /// Сырые байты полезной нагрузки.
  final Uint8List? bytes;

  /// Четыре угла символа в пикселях изображения:
  /// верхний левый, верхний правый, нижний правый, нижний левый.
  final List<(double, double)>? points;

  /// Представление для JSON-результата задания `ocr.barcodes`.
  Map<String, Object?> toJobJson() => <String, Object?>{
    'text': text,
    'format': formatId,
    'points': <List<double>>[
      for (final point in points ?? const <(double, double)>[])
        <double>[point.$1, point.$2],
    ],
  };

  @override
  String toString() => 'ScannedBarcode($formatId: "$text")';
}

class _FormatSpec {
  const _FormatSpec(this.info, this.format);

  final BarcodeFormatInfo info;
  final zxing.BarcodeFormat format;
}

/// Обёртка над flutter_zxing (zxing-cpp 3.x): чтение штрихкодов всех
/// поддерживаемых форматов офлайн, без сетевых зависимостей.
///
/// Использует новые API пакета (`BarcodeReader`), а не устаревший `zx`
/// (3.x), чтобы сохранять актуальность после 5.0.
abstract final class BarcodeCodec {
  /// Максимальный размер файла/буфера изображения — 64 МБ.
  static const int maxImageBytes = 64 * 1024 * 1024;

  static const List<_FormatSpec> _specs = <_FormatSpec>[
    _FormatSpec(
      BarcodeFormatInfo(id: 'qrCode', labelEn: 'QR Code'),
      zxing.BarcodeFormat.qrCode,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'microQrCode', labelEn: 'Micro QR Code'),
      zxing.BarcodeFormat.microQrCode,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'rmqrCode', labelEn: 'rMQR Code'),
      zxing.BarcodeFormat.rmqrCode,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'aztec', labelEn: 'Aztec'),
      zxing.BarcodeFormat.aztec,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'aztecRune', labelEn: 'Aztec Rune'),
      zxing.BarcodeFormat.aztecRune,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'dataMatrix', labelEn: 'Data Matrix'),
      zxing.BarcodeFormat.dataMatrix,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'pdf417', labelEn: 'PDF417'),
      zxing.BarcodeFormat.pdf417,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'compactPdf417', labelEn: 'Compact PDF417'),
      zxing.BarcodeFormat.compactPdf417,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'microPdf417', labelEn: 'MicroPDF417'),
      zxing.BarcodeFormat.microPdf417,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'maxiCode', labelEn: 'MaxiCode'),
      zxing.BarcodeFormat.maxiCode,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'code128', labelEn: 'Code 128'),
      zxing.BarcodeFormat.code128,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'code39', labelEn: 'Code 39'),
      zxing.BarcodeFormat.code39,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'code39Extended', labelEn: 'Code 39 Extended'),
      zxing.BarcodeFormat.code39Extended,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'code93', labelEn: 'Code 93'),
      zxing.BarcodeFormat.code93,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'codabar', labelEn: 'Codabar'),
      zxing.BarcodeFormat.codabar,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'code32', labelEn: 'Code 32'),
      zxing.BarcodeFormat.code32,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'pzn', labelEn: 'Pharmazentralnummer'),
      zxing.BarcodeFormat.pzn,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'itf', labelEn: 'ITF'),
      zxing.BarcodeFormat.itf,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'ean13', labelEn: 'EAN-13'),
      zxing.BarcodeFormat.ean13,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'ean8', labelEn: 'EAN-8'),
      zxing.BarcodeFormat.ean8,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'upcA', labelEn: 'UPC-A'),
      zxing.BarcodeFormat.upcA,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'upcE', labelEn: 'UPC-E'),
      zxing.BarcodeFormat.upcE,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'dataBar', labelEn: 'DataBar'),
      zxing.BarcodeFormat.dataBar,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'dataBarExpanded', labelEn: 'DataBar Expanded'),
      zxing.BarcodeFormat.dataBarExpanded,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'dataBarLimited', labelEn: 'DataBar Limited'),
      zxing.BarcodeFormat.dataBarLimited,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'dataBarStacked', labelEn: 'DataBar Stacked'),
      zxing.BarcodeFormat.dataBarStacked,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'telepen', labelEn: 'Telepen'),
      zxing.BarcodeFormat.telepen,
    ),
    _FormatSpec(
      BarcodeFormatInfo(id: 'dxFilmEdge', labelEn: 'DX Film Edge'),
      zxing.BarcodeFormat.dxFilmEdge,
    ),
  ];

  static const Map<String, String> _aliases = <String, String>{
    'qrcode': 'qrCode',
    'microqr': 'microQrCode',
    'rmqr': 'rmqrCode',
    'azteccode': 'aztec',
    'aztecrun': 'aztecRune',
    'databaromni': 'dataBar',
    'databarexpandedstacked': 'dataBarExpanded',
    'databarstackedomni': 'dataBarStacked',
    'itf14': 'itf',
    'code39standard': 'code39',
    'code39ext': 'code39Extended',
    'telepenalpha': 'telepen',
    'telepennumeric': 'telepen',
    'compactpdf': 'compactPdf417',
    'micropdf': 'microPdf417',
  };

  static final List<BarcodeFormatInfo> _supported =
      List<BarcodeFormatInfo>.unmodifiable(_specs.map((spec) => spec.info));

  static final Map<String, _FormatSpec> _byKey = _buildIndex();
  static final Map<String, _FormatSpec> _byId = <String, _FormatSpec>{
    for (final spec in _specs) spec.info.id: spec,
  };

  /// Поддерживаемые форматы (отфильтрованы по `BarcodeFormat.canRead`).
  static List<BarcodeFormatInfo> get supportedFormats => _supported;

  static String _key(String raw) =>
      raw.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  static Map<String, _FormatSpec> _buildIndex() {
    final index = <String, _FormatSpec>{};
    for (final spec in _specs) {
      index[_key(spec.info.id)] = spec;
      index[_key(spec.info.labelEn)] = spec;
    }
    for (final alias in _aliases.entries) {
      final target = _byId[alias.value];
      if (target != null) index.putIfAbsent(_key(alias.key), () => target);
    }
    return index;
  }

  /// Возвращает канонический идентификатор формата для [raw] (id, английское
  /// название или псевдоним) либо `null`, если формат не поддерживается.
  static String? canonicalFormatId(String raw) => _byKey[_key(raw)]?.info.id;

  /// Нормализует список форматов в канонические id; неизвестный формат,
  /// пустой список или пустые элементы — ошибка [BarcodeDecodeException].
  static Set<String> normalizeFormatIds(Iterable<String> raw) {
    final result = <String>{};
    final invalid = <String>[];
    for (final item in raw) {
      final trimmed = item.trim();
      if (trimmed.isEmpty) continue;
      final id = canonicalFormatId(trimmed);
      if (id == null) {
        invalid.add(trimmed);
      } else {
        result.add(id);
      }
    }
    if (invalid.isNotEmpty) {
      throw BarcodeDecodeException(
        'Неизвестный формат штрихкода: ${invalid.map((item) => '«$item»').join(', ')}. '
        'Поддерживаются: ${_supported.map((info) => info.id).join(', ')}.',
      );
    }
    if (result.isEmpty) {
      throw const BarcodeDecodeException('Список форматов штрихкодов пуст.');
    }
    return result;
  }

  /// Разбирает параметр задания `formats`: строка через запятую/точку с
  /// запятой, JSON-массив или список значений. `null`/пустая строка — все
  /// форматы.
  static Set<String>? parseFormatsOption(Object? raw) {
    if (raw == null) return null;
    final tokens = <String>[];
    if (raw is String) {
      final text = raw.trim();
      if (text.isEmpty) return null;
      if (text.startsWith('[')) {
        Object? decoded;
        var parsed = false;
        try {
          decoded = jsonDecode(text);
          parsed = true;
        } on FormatException {
          parsed = false;
        }
        if (parsed) {
          if (decoded is! List) {
            throw const BarcodeDecodeException(
              'Параметр formats должен быть списком форматов или строкой '
              'через запятую.',
            );
          }
          for (final item in decoded) {
            if (item != null) tokens.add(item.toString());
          }
        } else {
          tokens.addAll(text.split(RegExp(r'[,;]')));
        }
      } else {
        tokens.addAll(text.split(RegExp(r'[,;]')));
      }
    } else if (raw is Iterable) {
      for (final item in raw) {
        if (item != null) tokens.add(item.toString());
      }
    } else {
      throw BarcodeDecodeException(
        'Параметр formats должен быть строкой через запятую или списком '
        'форматов (получено: $raw).',
      );
    }
    final cleaned = tokens
        .map((token) => token.trim())
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
    if (cleaned.isEmpty) {
      throw const BarcodeDecodeException(
        'Параметр formats не содержит ни одного формата штрихкода.',
      );
    }
    return normalizeFormatIds(cleaned);
  }

  static String _resultFormatId(zxing.BarcodeFormat format) {
    final base = switch (format) {
      zxing.BarcodeFormat.qrCodeModel1 ||
      zxing.BarcodeFormat.qrCodeModel2 => zxing.BarcodeFormat.qrCode,
      zxing.BarcodeFormat.aztecCode ||
      zxing.BarcodeFormat.aztecRune => zxing.BarcodeFormat.aztec,
      zxing.BarcodeFormat.code39Standard => zxing.BarcodeFormat.code39,
      zxing.BarcodeFormat.dataBarOmni => zxing.BarcodeFormat.dataBar,
      zxing.BarcodeFormat.dataBarStackedOmni =>
        zxing.BarcodeFormat.dataBarStacked,
      zxing.BarcodeFormat.itf14 => zxing.BarcodeFormat.itf,
      zxing.BarcodeFormat.compactPdf417 => zxing.BarcodeFormat.pdf417,
      zxing.BarcodeFormat.telepenAlpha ||
      zxing.BarcodeFormat.telepenNumeric => zxing.BarcodeFormat.telepen,
      zxing.BarcodeFormat.unknown => zxing.BarcodeFormat.unknown,
      _ => format,
    };
    if (base == zxing.BarcodeFormat.unknown) return 'unknown';
    for (final spec in _specs) {
      if (spec.format == base) return spec.info.id;
    }
    return base.name;
  }

  static ScannedBarcode _fromEngineBarcode(zxing.Barcode barcode) {
    final corners = barcode.position.corners;
    return ScannedBarcode(
      text: barcode.text,
      formatId: _resultFormatId(barcode.format),
      formatLabel: barcode.format.displayName,
      bytes: barcode.bytes,
      points: <(double, double)>[
        for (final corner in corners) (corner.dx, corner.dy),
      ],
    );
  }

  /// Декодирует все штрихкоды изображения (PNG/JPEG/GIF/BMP/WebP и др.).
  ///
  /// [formats] — необязательный фильтр форматов (id, английские названия или
  /// псевдонимы, см. [supportedFormats]); `null` — все поддерживаемые форматы.
  /// Если кодов не найдено, возвращается пустой список.
  ///
  /// Ошибки декодирования изображения/движка/аргументов оборачиваются в
  /// [BarcodeDecodeException] с русским сообщением.
  static Future<List<ScannedBarcode>> decodeAll(
    Uint8List imageBytes, {
    Set<String>? formats,
    int? maxBarcodes,
  }) async {
    if (imageBytes.isEmpty) {
      throw const BarcodeDecodeException(
        'Файл изображения пуст — распознавание штрихкодов невозможно.',
      );
    }
    if (imageBytes.length > maxImageBytes) {
      throw const BarcodeDecodeException(
        'Изображение превышает лимит 64 МБ — распознавание штрихкодов '
        'невозможно.',
      );
    }
    if (maxBarcodes != null && maxBarcodes < 1) {
      throw BarcodeDecodeException(
        'Лимит количества штрихкодов должен быть не меньше 1, '
        'получено: $maxBarcodes.',
      );
    }
    final Set<zxing.BarcodeFormat>? readerFormats;
    if (formats == null) {
      readerFormats = null;
    } else {
      final ids = normalizeFormatIds(formats);
      readerFormats = <zxing.BarcodeFormat>{
        for (final id in ids) _byId[id]!.format,
      };
    }
    final reader = zxing.BarcodeReader(formats: readerFormats);
    try {
      final found = await reader.readAll(imageBytes, maxBarcodes: maxBarcodes);
      final result = <ScannedBarcode>[];
      for (final barcode in found) {
        if (!barcode.isValid) continue;
        result.add(_fromEngineBarcode(barcode));
      }
      return result;
    } on zxing.ImageDecodeException catch (error) {
      throw BarcodeDecodeException(
        'Не удалось декодировать изображение для распознавания штрихкодов: '
        '${error.message}',
        cause: error,
      );
    } on zxing.EngineException catch (error) {
      throw BarcodeDecodeException(
        'Движок распознавания штрихкодов (zxing-cpp) недоступен: '
        '${error.message}',
        cause: error,
      );
    } on zxing.ZxingException catch (error) {
      throw BarcodeDecodeException(
        'Ошибка распознавания штрихкодов: ${error.message}',
        cause: error,
      );
    } on ArgumentError catch (error) {
      throw BarcodeDecodeException(
        'Некорректные параметры распознавания штрихкодов: '
        '${error.message ?? error}',
        cause: error,
      );
    }
  }

  /// Читает файл изображения (лимит 64 МБ) и декодирует штрихкоды.
  static Future<List<ScannedBarcode>> decodeFile(
    File file, {
    Set<String>? formats,
    int? maxBarcodes,
  }) async {
    final FileStat stat;
    try {
      stat = await file.stat();
    } on FileSystemException catch (error) {
      throw BarcodeDecodeException(
        'Не удалось проверить файл «${file.path}»: ${error.message}',
        cause: error,
      );
    }
    if (stat.type == FileSystemEntityType.notFound) {
      throw BarcodeDecodeException('Файл не найден: ${file.path}');
    }
    if (stat.type != FileSystemEntityType.file) {
      throw BarcodeDecodeException(
        'Ожидается файл изображения, а не каталог: ${file.path}',
      );
    }
    if (stat.size <= 0) {
      throw BarcodeDecodeException('Файл изображения пуст: ${file.path}');
    }
    if (stat.size > maxImageBytes) {
      throw BarcodeDecodeException(
        'Файл «${file.path}» превышает лимит 64 МБ (${stat.size} байт).',
      );
    }
    final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } on FileSystemException catch (error) {
      throw BarcodeDecodeException(
        'Не удалось прочитать файл «${file.path}»: ${error.message}',
        cause: error,
      );
    }
    return decodeAll(bytes, formats: formats, maxBarcodes: maxBarcodes);
  }
}
