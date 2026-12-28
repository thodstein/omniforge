import 'dart:convert';

import '../../core/error/app_exception.dart';
import '../../core/ocr/ocr_models.dart';
import 'ocr_engine.dart';

/// Языковой профиль RapidOCR-json: rec-модель и словарь.
class RapidOcrProfile {
  const RapidOcrProfile({required this.recModel, required this.keysFile});

  final String recModel;
  final String keysFile;

  /// Имя пользовательских rec-модели и словаря в промежуточном каталоге.
  static const String customRecModel = 'rec.onnx';
  static const String customKeysFile = 'keys.txt';

  /// Кириллический профиль (используется для `cyrillic` и `mixed`).
  static const RapidOcrProfile cyrillic = RapidOcrProfile(
    recModel: RapidOcrProtocol.cyrillicRecModel,
    keysFile: RapidOcrProtocol.cyrillicKeys,
  );

  /// Английский профиль.
  static const RapidOcrProfile english = RapidOcrProfile(
    recModel: RapidOcrProtocol.englishRecModel,
    keysFile: RapidOcrProtocol.englishKeys,
  );

  static RapidOcrProfile forLanguage(OcrLanguage language) {
    switch (language) {
      case OcrLanguage.english:
        return english;
      case OcrLanguage.cyrillic:
      case OcrLanguage.mixed:
        return cyrillic;
      case OcrLanguage.custom:
        return const RapidOcrProfile(
          recModel: RapidOcrProfile.customRecModel,
          keysFile: RapidOcrProfile.customKeysFile,
        );
    }
  }
}

/// Конфигурация запуска процесса RapidOCR-json (аргументы CLI).
class RapidOcrConfig {
  const RapidOcrConfig({
    required this.modelsDir,
    required this.recModel,
    required this.keysFile,
    this.detModel = RapidOcrProtocol.detModel,
    this.clsModel = RapidOcrProtocol.clsModel,
    this.maxSideLen = 2048,
    this.numThread = 4,
    this.padding = 50,
    this.boxScoreThresh = 0.5,
    this.boxThresh = 0.3,
    this.unClipRatio = 1.6,
    this.doAngle = false,
    this.mostAngle = false,
    this.gpu = -1,
    this.ensureAscii = true,
    this.ensureLogger = false,
  });

  /// Собирает конфигурацию из [OcrOptions] и каталога моделей.
  factory RapidOcrConfig.fromOptions({
    required String modelsDir,
    required OcrOptions options,
  }) {
    final profile = RapidOcrProfile.forLanguage(options.language);
    return RapidOcrConfig(
      modelsDir: modelsDir,
      recModel: profile.recModel,
      keysFile: profile.keysFile,
      maxSideLen: options.maxSideLen,
      numThread: options.effectiveNumThread,
      padding: options.padding,
      boxScoreThresh: options.boxScoreThresh,
      boxThresh: options.boxThresh,
      unClipRatio: options.unClipRatio,
      doAngle: options.doAngle,
      mostAngle: options.doAngle,
    );
  }

  final String modelsDir;
  final String detModel;
  final String clsModel;
  final String recModel;
  final String keysFile;
  final int maxSideLen;
  final int numThread;
  final int padding;
  final double boxScoreThresh;
  final double boxThresh;
  final double unClipRatio;
  final bool doAngle;
  final bool mostAngle;
  final int gpu;
  final bool ensureAscii;
  final bool ensureLogger;

  /// Аргументы CLI процесса (без `--image_path` — work-loop режим).
  List<String> toArguments() => <String>[
    '--models=$modelsDir',
    '--det=$detModel',
    '--cls=$clsModel',
    '--rec=$recModel',
    '--keys=$keysFile',
    '--ensureAscii=${ensureAscii ? 1 : 0}',
    '--ensureLogger=${ensureLogger ? 1 : 0}',
    '--numThread=$numThread',
    '--padding=$padding',
    '--maxSideLen=$maxSideLen',
    '--boxScoreThresh=$boxScoreThresh',
    '--boxThresh=$boxThresh',
    '--unClipRatio=$unClipRatio',
    '--doAngle=${doAngle ? 1 : 0}',
    '--mostAngle=${mostAngle ? 1 : 0}',
    '--GPU=$gpu',
  ];

  /// Подпись конфигурации для переиспользования сессии (набор флагов CLI).
  String get signature => toArguments().join('\u0000');
}

/// Распознанный блок RapidOCR (рамка из 4 точек, уверенность, текст).
class RapidOcrBlock {
  const RapidOcrBlock({
    required this.box,
    required this.score,
    required this.text,
  });

  /// 4 точки рамки: верх-лево, верх-право, низ-право, низ-лево.
  final List<OcrPoint> box;
  final double score;
  final String text;
}

/// Разобранный ответ RapidOCR-json.
class RapidOcrResponse {
  const RapidOcrResponse({
    required this.code,
    required this.blocks,
    this.message,
  });

  /// Код ответа: `100` — текст найден, `101` — текста нет.
  final int code;
  final List<RapidOcrBlock> blocks;
  final String? message;

  bool get isEmpty => blocks.isEmpty;
}

/// Протокол RapidOCR-json v1.1.0: сборка аргументов/запросов и разбор ответов.
class RapidOcrProtocol {
  const RapidOcrProtocol._();

  static const String engineVersion = '1.1.0';
  static const String bannerPrefix = 'RapidOCR-json';
  static const String initCompletedLine = 'OCR init completed.';

  static const String detModel = 'ch_PP-OCRv4_det_infer.onnx';
  static const String clsModel = 'ch_ppocr_mobile_v2.0_cls_infer.onnx';
  static const String cyrillicRecModel = 'cyrillic_PP-OCRv3_rec_infer.onnx';
  static const String cyrillicKeys = 'cyrillic_dict.txt';
  static const String englishRecModel = 'en_PP-OCRv4_rec_infer.onnx';
  static const String englishKeys = 'en_dict.txt';

  /// Файлы моделей, необходимые движку (оба языковых профиля).
  static const List<String> requiredModelFiles = <String>[
    detModel,
    clsModel,
    cyrillicRecModel,
    cyrillicKeys,
    englishRecModel,
    englishKeys,
  ];

  /// Является ли строка признаком завершения инициализации моделей.
  static bool isInitCompletedLine(String line) =>
      line.trim() == initCompletedLine;

  /// Извлекает версию из строки баннера `RapidOCR-json v1.1.0`.
  static String? parseVersionLine(String line) {
    final match = RegExp(r'RapidOCR-json\s+v?(\d+\.\d+(?:\.\d+)?)')
        .firstMatch(line);
    return match?.group(1);
  }

  /// Строка запроса с путём к изображению (work-loop stdin).
  static String buildImagePathRequest(String path) =>
      jsonEncode(<String, String>{'image_path': path});

  /// Строка запроса с изображением в base64 (work-loop stdin).
  static String buildImageBase64Request(String base64) =>
      jsonEncode(<String, String>{'image_base64': base64});

  /// Разбирает JSON-строку ответа RapidOCR.
  ///
  /// Коды: 100 — блоки, 101 — текста нет (пустой результат), 200–203/299/300 —
  /// ошибки (бросается [EngineException] с описанием из `data`).
  static RapidOcrResponse parseResponse(String rawLine) {
    final line = rawLine.trim();
    if (line.isEmpty) {
      throw const EngineException('RapidOCR вернул пустую строку вместо JSON.');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException catch (error) {
      throw EngineException(
        'Не удалось разобрать JSON ответа RapidOCR '
        '(строка повреждена или усечена): ${_truncate(line)}',
        cause: error,
      );
    }
    if (decoded is! Map<String, Object?>) {
      throw EngineException(
        'Неожиданный формат ответа RapidOCR: ожидался JSON-объект, '
        'получено ${_truncate(line)}.',
      );
    }
    final rawCode = decoded['code'];
    if (rawCode is! int) {
      throw EngineException(
        'В ответе RapidOCR отсутствует или некорректен код (code): '
        '${_truncate(line)}.',
      );
    }
    final data = decoded['data'];
    if (rawCode == 101) {
      return RapidOcrResponse(
        code: rawCode,
        blocks: const <RapidOcrBlock>[],
        message: data is String ? data : null,
      );
    }
    if (rawCode == 100) {
      if (data is! List) {
        throw const EngineException(
          'RapidOCR вернул код 100 без массива блоков data.',
        );
      }
      final blocks = <RapidOcrBlock>[];
      for (var index = 0; index < data.length; index++) {
        blocks.add(_parseBlock(data[index], index));
      }
      return RapidOcrResponse(
        code: rawCode,
        blocks: List<RapidOcrBlock>.unmodifiable(blocks),
      );
    }
    final message = data == null
        ? ''
        : data is String
        ? data
        : jsonEncode(data);
    final description = message.trim().isEmpty
        ? 'без описания'
        : message.trim();
    if ((rawCode >= 200 && rawCode <= 203) ||
        rawCode == 299 ||
        rawCode == 300) {
      throw EngineException(
        'RapidOCR сообщил об ошибке (код $rawCode): $description',
      );
    }
    throw EngineException(
      'RapidOCR вернул неизвестный код $rawCode: $description',
    );
  }

  static RapidOcrBlock _parseBlock(Object? raw, int index) {
    if (raw is! Map<String, Object?>) {
      throw EngineException(
        'Некорректный блок $index в ответе RapidOCR: ожидался объект.',
      );
    }
    final rawText = raw['text'];
    if (rawText is! String) {
      throw EngineException(
        'Некорректный блок $index в ответе RapidOCR: отсутствует строка text.',
      );
    }
    final rawScore = raw['score'];
    if (rawScore is! num || !rawScore.isFinite) {
      throw EngineException(
        'Некорректный блок $index в ответе RapidOCR: отсутствует числовой score.',
      );
    }
    final rawBox = raw['box'];
    if (rawBox is! List || rawBox.length != 4) {
      throw EngineException(
        'Некорректный блок $index в ответе RapidOCR: box должен содержать 4 точки.',
      );
    }
    final points = <OcrPoint>[];
    for (var pointIndex = 0; pointIndex < rawBox.length; pointIndex++) {
      final rawPoint = rawBox[pointIndex];
      if (rawPoint is! List || rawPoint.length != 2) {
        throw EngineException(
          'Некорректная точка $pointIndex блока $index в ответе RapidOCR: '
          'ожидалась пара координат [x, y].',
        );
      }
      final x = rawPoint[0];
      final y = rawPoint[1];
      if (x is! num || y is! num || !x.isFinite || !y.isFinite) {
        throw EngineException(
          'Некорректные координаты точки $pointIndex блока $index в ответе RapidOCR.',
        );
      }
      points.add(OcrPoint(x.toDouble(), y.toDouble()));
    }
    return RapidOcrBlock(
      box: List<OcrPoint>.unmodifiable(points),
      score: rawScore.toDouble(),
      text: rawText,
    );
  }

  static String _truncate(String value, [int maxLength = 160]) {
    final singleLine = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (singleLine.length <= maxLength) return singleLine;
    return '${singleLine.substring(0, maxLength)}…';
  }
}
