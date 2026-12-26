import 'package:flutter/services.dart';

import '../core/app_config.dart';
import '../core/logging/app_logger.dart';

/// Приём файлов из Android Share Intent (`ACTION_SEND` / `ACTION_SEND_MULTIPLE`).
///
/// На Android `MainActivity` копирует входящие `content://` потоки в кэш
/// приложения (`shared_inbox/`) и возвращает пути через MethodChannel.
/// На других платформах возвращает пустой список.
class SharedInbox {
  SharedInbox._();

  static const MethodChannel _channel = MethodChannel(AppConfig.shareChannel);

  /// Забирает пути файлов, переданных в приложение через «Поделиться».
  static Future<List<String>> takeSharedFiles() async {
    try {
      final result = await _channel.invokeMethod<List<Object?>>(
        'takeSharedFiles',
      );
      if (result == null) return const <String>[];
      return result
          .map((item) => item?.toString() ?? '')
          .where((item) => item.isNotEmpty)
          .toList(growable: false);
    } on MissingPluginException {
      return const <String>[];
    } on PlatformException catch (error) {
      AppLogger.warn('share', 'Не удалось получить общие файлы: ${error.code}');
      return const <String>[];
    }
  }
}
