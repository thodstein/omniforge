import 'package:flutter/foundation.dart';

import '../../core/error/app_exception.dart';
import 'update_manifest.dart';
import 'update_service.dart';

/// Фазы явного обновления по кнопке.
enum UpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  done,
  error,
}

/// Состояние UI для секции «Обновления» (кнопка «Проверить обновления»).
class UpdateController extends ChangeNotifier {
  UpdateController({required this.service});

  final UpdateService service;

  UpdatePhase phase = UpdatePhase.idle;
  UpdateManifest? manifest;
  String? manifestSource;
  String? message;
  double? progress;
  DownloadOutcome? outcome;

  bool get busy =>
      phase == UpdatePhase.checking || phase == UpdatePhase.downloading;

  Future<void> checkForUpdates() async {
    if (busy) return;
    phase = UpdatePhase.checking;
    message = null;
    outcome = null;
    progress = null;
    notifyListeners();
    try {
      final result = await service.checkForUpdates();
      if (!result.ok) {
        phase = UpdatePhase.error;
        message = result.error ?? 'Не удалось проверить обновления.';
      } else {
        manifest = result.manifest;
        manifestSource = result.sourceUrl;
        if (result.updateAvailable) {
          phase = UpdatePhase.available;
          message = 'Доступна версия ${result.manifest!.displayVersion}.';
        } else {
          phase = UpdatePhase.upToDate;
          message = 'Установлена последняя версия.';
        }
      }
    } on Object catch (error) {
      phase = UpdatePhase.error;
      message = 'Ошибка проверки обновлений: $error';
    }
    notifyListeners();
  }

  Future<void> downloadAndInstall() async {
    final current = manifest;
    if (current == null || busy) return;
    phase = UpdatePhase.downloading;
    message = null;
    progress = 0;
    notifyListeners();
    try {
      outcome = await service.downloadAndInstall(
        current,
        onProgress: (received, total) {
          if (total != null && total > 0) {
            progress = (received / total).clamp(0.0, 1.0);
            notifyListeners();
          }
        },
      );
      phase = UpdatePhase.done;
      progress = 1;
      message = outcome!.install.message;
      if (outcome!.usedMirror) {
        message = '$message\n(Загрузка выполнена через зеркало.)';
      }
    } on Object catch (error) {
      phase = UpdatePhase.error;
      message = error is AppException
          ? error.message
          : 'Ошибка загрузки обновления: $error';
    }
    notifyListeners();
  }

  void reset() {
    phase = UpdatePhase.idle;
    manifest = null;
    manifestSource = null;
    message = null;
    progress = null;
    outcome = null;
    notifyListeners();
  }
}
