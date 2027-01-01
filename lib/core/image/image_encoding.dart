import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../error/app_exception.dart';

/// Качество кодирования по умолчанию для JPEG/WebP.
const int defaultImageEncodeQuality = 90;

/// Форматы, которые умеет кодировать `package:image` (канонические имена).
const Set<String> kEncodableImageFormats = <String>{
  'jpg',
  'png',
  'webp',
  'bmp',
  'gif',
  'tiff',
};

/// Форматы, явно допустимые в параметре `format` заданий и задач.
///
/// `keep` сохраняет исходное расширение (если пакет умеет его кодировать),
/// поэтому сюда также попадают bmp/gif/tiff только через `keep`.
const Set<String> kSelectableImageOutputFormats = <String>{
  'jpg',
  'png',
  'webp',
};

/// Канонический формат кодировщика и расширение итогового файла.
class ResolvedImageFormat {
  const ResolvedImageFormat({required this.format, required this.extension});

  /// Каноническое имя формата: `jpg`, `png`, `webp`, `bmp`, `gif`, `tiff`.
  final String format;

  /// Расширение файла без точки (для `keep` сохраняется расширение исходника).
  final String extension;
}

/// Приводит расширение/имя формата к каноническому виду (`jpeg` → `jpg`).
String normalizeImageExtension(String raw) {
  final value = _rawExtension(raw);
  switch (value) {
    case 'jpeg':
    case 'jpe':
    case 'jfif':
      return 'jpg';
    case 'tif':
      return 'tiff';
    default:
      return value;
  }
}

String _rawExtension(String raw) {
  var value = raw.trim().toLowerCase();
  if (value.startsWith('.')) value = value.substring(1);
  return value;
}

/// Определяет формат кодировщика и расширение результата.
///
/// [requested] — `keep`/пусто (взять из [sourceExtension]), либо `jpg`, `png`,
/// `webp` (допускается `jpeg`). Для `keep` исходные bmp/gif/tiff тоже
/// поддерживаются, если пакет умеет их кодировать; иначе — русская ошибка.
ResolvedImageFormat resolveImageOutputFormat({
  required String sourceExtension,
  String? requested,
}) {
  final raw = (requested ?? '').trim().toLowerCase();
  if (raw.isEmpty || raw == 'keep') {
    final ext = _rawExtension(sourceExtension);
    if (ext.isEmpty) {
      throw const EngineException(
        'Не удалось определить формат исходного изображения. '
        'Укажите формат результата: jpg, png или webp.',
      );
    }
    final canonical = normalizeImageExtension(ext);
    if (!kEncodableImageFormats.contains(canonical)) {
      throw EngineException(
        'Формат исходного изображения «$ext» не поддерживается для '
        'кодирования. Доступны: jpg, png, webp, bmp, gif, tiff.',
      );
    }
    return ResolvedImageFormat(format: canonical, extension: ext);
  }
  final canonical = normalizeImageExtension(raw);
  if (!kSelectableImageOutputFormats.contains(canonical)) {
    throw EngineException(
      'Формат «$raw» не поддерживается. Доступны: keep, jpg, png, webp.',
    );
  }
  return ResolvedImageFormat(format: canonical, extension: canonical);
}

/// Проверяет качество кодирования (1..100, если задано).
void validateImageEncodeQuality(int? quality) {
  if (quality != null && (quality < 1 || quality > 100)) {
    throw const EngineException('Качество должно быть в диапазоне 1–100.');
  }
}

/// Декодирует байты изображения через `package:image`.
///
/// EXIF-ориентация применяется к пикселям ([img.bakeOrientation]) до
/// дальнейшей обработки: результат всегда «прямой», тег Orientation
/// сбрасывается и не вызывает повторного поворота. Остальные EXIF-поля,
/// прочитанные декодером, остаются прикреплёнными к [img.Image];
/// кодировщики JPEG/WebP записывают их обратно (PNG/GIF/BMP/TIFF EXIF
/// не переносят). Для форматов, где декодер уже применил ориентацию
/// (JPEG), [img.bakeOrientation] — идемпотентный проход без поворота.
img.Image decodeImageBytes(List<int> bytes) {
  if (bytes.isEmpty) {
    throw const EngineException('Файл изображения пуст.');
  }
  final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  img.Image? decoded;
  try {
    decoded = img.decodeImage(data);
  } on Object catch (error) {
    throw EngineException(
      'Не удалось декодировать изображение: файл повреждён или формат '
      'не поддерживается.',
      cause: error,
    );
  }
  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
    throw const EngineException(
      'Не удалось декодировать изображение: файл повреждён или формат '
      'не поддерживается.',
    );
  }
  final orientation = decoded.hasExif
      ? decoded.exif.imageIfd.orientation
      : null;
  if (orientation == null || orientation == 1) {
    return decoded;
  }
  try {
    return img.bakeOrientation(decoded);
  } on Object catch (error) {
    throw EngineException(
      'Не удалось применить EXIF-ориентацию изображения: $error',
      cause: error,
    );
  }
}

/// Кодирует изображение в указанный формат (`package:image`).
Uint8List encodeImageOutput(
  img.Image image, {
  required String format,
  int? quality,
}) {
  final canonical = normalizeImageExtension(format);
  validateImageEncodeQuality(quality);
  final effectiveQuality = quality ?? defaultImageEncodeQuality;
  try {
    switch (canonical) {
      case 'jpg':
        return img.encodeJpg(image, quality: effectiveQuality);
      case 'png':
        return img.encodePng(image);
      case 'webp':
        return img.encodeWebP(
          image,
          lossless: false,
          quality: effectiveQuality,
        );
      case 'bmp':
        return img.encodeBmp(image);
      case 'gif':
        return img.encodeGif(image);
      case 'tiff':
        return img.encodeTiff(image);
      default:
        throw EngineException(
          'Формат «$format» не поддерживается кодировщиком.',
        );
    }
  } on EngineException {
    rethrow;
  } on Object catch (error) {
    throw EngineException(
      'Не удалось закодировать изображение в формате «$canonical»: $error',
      cause: error,
    );
  }
}
