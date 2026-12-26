import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../settings/settings_controller.dart';

/// Контроллер блокировки приложения (PIN/биометрия).
///
/// Состояние `true` — приложение разблокировано, `false` — требуется вход.
/// Если PIN не задан или «Запрашивать PIN при запуске» выключено, приложение
/// сразу разблокировано.
class AppLockController extends AsyncNotifier<bool> {
  @override
  Future<bool> build() async {
    final auth = ref.watch(authServiceProvider);
    final hasPin = await auth.isPinConfigured();
    if (!hasPin) return true;
    final settings = await ref.watch(settingsProvider.future);
    return !settings.requirePinOnStart;
  }

  Future<bool> unlockWithPin(String pin) async {
    final auth = ref.read(authServiceProvider);
    final ok = await auth.verifyPin(pin);
    if (ok) {
      state = const AsyncData<bool>(true);
    }
    return ok;
  }

  Future<bool> unlockWithBiometrics() async {
    final auth = ref.read(authServiceProvider);
    final ok = await auth.authenticateWithBiometrics(
      'Подтвердите вход в OmniForge',
    );
    if (ok) {
      state = const AsyncData<bool>(true);
    }
    return ok;
  }

  /// Заблокировать приложение вручную (например, при сворачивании).
  void lock() {
    state = const AsyncData<bool>(false);
  }

  /// Перечитать состояние (после смены/удаления PIN или настройки).
  Future<void> refresh() async {
    ref.invalidateSelf();
    await future;
  }
}

final appLockProvider = AsyncNotifierProvider<AppLockController, bool>(
  AppLockController.new,
);
