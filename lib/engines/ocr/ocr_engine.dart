import 'dart:io';
import 'dart:math' as math;

import '../../core/error/app_exception.dart';
import '../../core/ocr/ocr_models.dart';
import '../../core/process/cancellation.dart';
import '../base_engine.dart';

/// Языковой профиль распознавания OCR.
enum OcrLanguage {
  /// Кириллица (русский документ).
  cyrillic,

  /// Латиница (английский документ).
  english,

  /// Смешанный русско-английский документ: кириллическая модель распознавания
  /// + пост-нормализация омоглифов.
  mixed,

  /// Пользовательская ONNX-модель распознавания (PP-OCR rec) и словарь TXT.
  custom,
}

/// Параметры распознавания изображения.
class OcrOptions {
  const OcrOptions({
    this.language = OcrLanguage.mixed,
    this.maxSideLen = 2048,
    this.numThread,
    this.doAngle = false,
    this.padding = 50,
    this.boxScoreThresh = 0.5,
    this.boxThresh = 0.3,
    this.unClipRatio = 1.6,
    this.timeout = const Duration(seconds: 30),
    this.customModelPath,
    this.customKeysPath,
  });

  /// Языковой профиль (выбор rec-модели и нормализации).
  final OcrLanguage language;

  /// Путь к пользовательской ONNX-модели распознавания (для
  /// [OcrLanguage.custom]).
  final String? customModelPath;

  /// Путь к словарю символов пользовательской модели (TXT, для
  /// [OcrLanguage.custom]).
  final String? customKeysPath;

  /// Максимальная длина стороны изображения для детектора (по умолчанию 2048,
  /// чтобы не резать A4 300 dpi; для плотных таблиц можно 4096).
  final int maxSideLen;

  /// Число потоков ONNX Runtime; `null` — [defaultNumThread].
  final int? numThread;

  /// Включать Angle Net (поворот текста). По умолчанию выключен.
  final bool doAngle;

  /// Отступ вокруг найденных областей текста (px).
  final int padding;

  /// Порог уверенности детектора.
  final double boxScoreThresh;

  /// Порог бинаризации детектора.
  final double boxThresh;

  /// Коэффициент расширения рамки текста.
  final double unClipRatio;

  /// Таймаут одного запроса распознавания.
  final Duration timeout;

  /// Число потоков по умолчанию: `min(4, число ядер)`, но не меньше 1.
  static int defaultNumThread() {
    final cores = Platform.numberOfProcessors;
    if (cores <= 0) return 1;
    return math.min(4, cores);
  }

  /// Фактическое число потоков с учётом значения по умолчанию.
  int get effectiveNumThread => numThread ?? defaultNumThread();

  OcrOptions copyWith({
    OcrLanguage? language,
    int? maxSideLen,
    int? numThread,
    bool? doAngle,
    int? padding,
    double? boxScoreThresh,
    double? boxThresh,
    double? unClipRatio,
    Duration? timeout,
    String? customModelPath,
    String? customKeysPath,
  }) {
    return OcrOptions(
      language: language ?? this.language,
      maxSideLen: maxSideLen ?? this.maxSideLen,
      numThread: numThread ?? this.numThread,
      doAngle: doAngle ?? this.doAngle,
      padding: padding ?? this.padding,
      boxScoreThresh: boxScoreThresh ?? this.boxScoreThresh,
      boxThresh: boxThresh ?? this.boxThresh,
      unClipRatio: unClipRatio ?? this.unClipRatio,
      timeout: timeout ?? this.timeout,
      customModelPath: customModelPath ?? this.customModelPath,
      customKeysPath: customKeysPath ?? this.customKeysPath,
    );
  }

  /// Проверяет диапазоны параметров; при ошибке бросает [EngineException].
  void validate() {
    if (maxSideLen <= 0 || maxSideLen > 16384) {
      throw EngineException(
        'Недопустимый параметр maxSideLen=$maxSideLen: ожидается 1..16384.',
      );
    }
    final threads = numThread;
    if (threads != null && (threads < 1 || threads > 64)) {
      throw EngineException(
        'Недопустимый параметр numThread=$threads: ожидается 1..64.',
      );
    }
    if (padding < 0 || padding > 1000) {
      throw EngineException(
        'Недопустимый параметр padding=$padding: ожидается 0..1000.',
      );
    }
    if (boxScoreThresh < 0 || boxScoreThresh > 1) {
      throw EngineException(
        'Недопустимый параметр boxScoreThresh=$boxScoreThresh: ожидается 0..1.',
      );
    }
    if (boxThresh < 0 || boxThresh > 1) {
      throw EngineException(
        'Недопустимый параметр boxThresh=$boxThresh: ожидается 0..1.',
      );
    }
    if (unClipRatio <= 0 || unClipRatio > 20) {
      throw EngineException(
        'Недопустимый параметр unClipRatio=$unClipRatio: ожидается (0..20].',
      );
    }
    if (timeout <= Duration.zero) {
      throw const EngineException(
        'Недопустимый параметр timeout: ожидается положительная длительность.',
      );
    }
    if (language == OcrLanguage.custom) {
      final model = customModelPath?.trim() ?? '';
      final keys = customKeysPath?.trim() ?? '';
      if (model.isEmpty || keys.isEmpty) {
        throw const EngineException(
          'Для пользовательской OCR-модели укажите ONNX-модель и словарь TXT.',
        );
      }
    }
  }
}

/// Контракт OCR-движка OmniForge.
abstract class OcrEngine implements ProcessingEngineAdapter {
  /// Установлен ли движок вместе с моделями на текущей платформе.
  bool get isInstalled;

  /// Распознаёт текст на одном изображении.
  Future<OcrPageResult> recognizeImage(
    File image, {
    OcrOptions options = const OcrOptions(),
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  });
}
