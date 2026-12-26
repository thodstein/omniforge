/// Доменные ошибки OmniForge.
///
/// Все сообщения — на русском, пригодны для показа пользователю.
sealed class AppException implements Exception {
  const AppException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Операция отменена пользователем через [CancellationToken].
class CancelledException extends AppException {
  const CancelledException([super.message = 'Операция отменена.']);
}

/// Превышен таймаут выполнения операции или подпроцесса.
class ProcessTimeoutException extends AppException {
  const ProcessTimeoutException(super.message, {super.cause});
}

/// Ошибка запуска или выполнения внешнего движка.
class EngineException extends AppException {
  const EngineException(super.message, {super.cause, this.exitCode});

  final int? exitCode;
}

/// Движок не установлен или его бинарник не найден.
class EngineNotFoundException extends EngineException {
  const EngineNotFoundException(this.engineId, {String? path})
    : super(
        path == null
            ? 'Движок «$engineId» не установлен: запустите scripts/fetch_engines.ps1.'
            : 'Движок «$engineId» не найден по пути $path.',
      );

  final String engineId;
}

/// Путь выходит за пределы разрешённых каталогов (path traversal protection).
class PathNotAllowedException extends AppException {
  const PathNotAllowedException(super.message);
}

/// Ошибка работы с временным каталогом задания.
class TempFileException extends AppException {
  const TempFileException(super.message, {super.cause});
}

/// Не удалось подтвердить шифрование базы данных (SQLCipher недоступен).
class DatabaseEncryptionException extends AppException {
  const DatabaseEncryptionException(super.message, {super.cause});
}

/// Ошибка проверки/загрузки обновления.
class UpdateException extends AppException {
  const UpdateException(super.message, {super.cause});
}

/// Ошибка настройки или проверки PIN/биометрии.
class AuthException extends AppException {
  const AuthException(super.message, {super.cause});
}
