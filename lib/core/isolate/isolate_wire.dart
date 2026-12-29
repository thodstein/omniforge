import 'dart:isolate';
import 'dart:typed_data';

import '../books/book_document.dart';
import '../data/structured_exception.dart';
import '../data/text_encoding.dart';
import '../error/app_exception.dart';
import '../image/image_pdf.dart';
import '../mail/eml_parser.dart';
import '../mail/msg_parser.dart';
import '../spreadsheet/xlsx_table.dart';

/// Порог, начиная с которого байты передаются через [TransferableTypedData]
/// (без промежуточного копирования между изолятами).
const int binaryTransferThreshold = 64 * 1024;

/// Упаковывает байты для передачи через границу изолята.
///
/// Крупные буферы (≥ [binaryTransferThreshold]) передаются как
/// [TransferableTypedData], мелкие — как обычный `Uint8List`.
Object? packIsolateBytes(Uint8List bytes) {
  if (bytes.lengthInBytes >= binaryTransferThreshold) {
    return TransferableTypedData.fromList(<TypedData>[bytes]);
  }
  return bytes;
}

/// Извлекает байты из аргумента/результата задачи, упакованного
/// [packIsolateBytes] (или переданного как `Uint8List` / `List<int>`).
Uint8List unpackIsolateBytes(Object? value, {String name = 'bytes'}) {
  if (value is Uint8List) return value;
  if (value is TransferableTypedData) {
    return value.materialize().asUint8List();
  }
  if (value is ByteBuffer) return value.asUint8List();
  if (value is List<int>) return Uint8List.fromList(value);
  if (value is List) {
    return Uint8List.fromList(
      value.map((item) => (item as num).toInt()).toList(),
    );
  }
  throw ArgumentError('Поле «$name» должно содержать байты.');
}

/// Ошибка фоновой задачи, тип которой неизвестен вызывающему изоляту.
class IsolateTaskException implements Exception {
  const IsolateTaskException({
    required this.task,
    required this.remoteType,
    required this.message,
    this.remoteStackTrace,
  });

  final String task;
  final String remoteType;
  final String message;
  final String? remoteStackTrace;

  @override
  String toString() => message;
}

/// Сериализованное описание ошибки, пересекающее границу изолята.
class IsolateErrorInfo {
  const IsolateErrorInfo({
    required this.kind,
    required this.message,
    required this.stack,
    this.exitCode,
  });

  final String kind;
  final String message;
  final String stack;
  final int? exitCode;
}

/// Преобразует исключение в sendable-описание для ответа из воркера.
IsolateErrorInfo serializeIsolateError(Object error, StackTrace stack) {
  final stackText = stack.toString();
  if (error is CancelledException) {
    return IsolateErrorInfo(
      kind: 'CancelledException',
      message: error.message,
      stack: stackText,
    );
  }
  if (error is EngineException) {
    return IsolateErrorInfo(
      kind: 'EngineException',
      message: error.message,
      stack: stackText,
      exitCode: error.exitCode,
    );
  }
  if (error is ProcessTimeoutException) {
    return IsolateErrorInfo(
      kind: 'ProcessTimeoutException',
      message: error.message,
      stack: stackText,
    );
  }
  if (error is PathNotAllowedException) {
    return IsolateErrorInfo(
      kind: 'PathNotAllowedException',
      message: error.message,
      stack: stackText,
    );
  }
  if (error is TempFileException) {
    return IsolateErrorInfo(
      kind: 'TempFileException',
      message: error.message,
      stack: stackText,
    );
  }
  if (error is StructuredDataException) {
    return IsolateErrorInfo(
      kind: 'StructuredDataException',
      message: error.message,
      stack: stackText,
    );
  }
  if (error is TextEncodingException) {
    return IsolateErrorInfo(
      kind: 'TextEncodingException',
      message: error.message,
      stack: stackText,
    );
  }
  if (error is SpreadsheetException) {
    return IsolateErrorInfo(
      kind: 'SpreadsheetException',
      message: error.message,
      stack: stackText,
    );
  }
  if (error is ImagePdfException) {
    return IsolateErrorInfo(
      kind: 'ImagePdfException',
      message: error.message,
      stack: stackText,
    );
  }
  if (error is BookFormatException) {
    return IsolateErrorInfo(
      kind: 'BookFormatException',
      message: error.message,
      stack: stackText,
    );
  }
  if (error is EmailParseException) {
    return IsolateErrorInfo(
      kind: 'EmailParseException',
      message: error.message,
      stack: stackText,
    );
  }
  if (error is MsgParseException) {
    return IsolateErrorInfo(
      kind: 'MsgParseException',
      message: error.message,
      stack: stackText,
    );
  }
  if (error is CfbFormatException) {
    return IsolateErrorInfo(
      kind: 'CfbFormatException',
      message: error.message,
      stack: stackText,
    );
  }
  if (error is FormatException) {
    final rawMessage = error.message;
    return IsolateErrorInfo(
      kind: 'FormatException',
      message: rawMessage.isEmpty ? error.toString() : rawMessage,
      stack: stackText,
    );
  }
  if (error is ArgumentError) {
    final rawMessage = error.message;
    return IsolateErrorInfo(
      kind: 'ArgumentError',
      message: rawMessage == null ? error.toString() : '$rawMessage',
      stack: stackText,
    );
  }
  if (error is StateError) {
    return IsolateErrorInfo(
      kind: 'StateError',
      message: error.message,
      stack: stackText,
    );
  }
  return IsolateErrorInfo(
    kind: error.runtimeType.toString(),
    message: '$error',
    stack: stackText,
  );
}

/// Восстанавливает исключение в вызывающем изоляте.
Object restoreIsolateError(String task, IsolateErrorInfo info) {
  switch (info.kind) {
    case 'CancelledException':
      return CancelledException(info.message);
    case 'EngineException':
      return EngineException(info.message, exitCode: info.exitCode);
    case 'ProcessTimeoutException':
      return ProcessTimeoutException(info.message);
    case 'PathNotAllowedException':
      return PathNotAllowedException(info.message);
    case 'TempFileException':
      return TempFileException(info.message);
    case 'StructuredDataException':
      return StructuredDataException(info.message);
    case 'TextEncodingException':
      return TextEncodingException(info.message);
    case 'SpreadsheetException':
      return SpreadsheetException(info.message);
    case 'ImagePdfException':
      return ImagePdfException(info.message);
    case 'BookFormatException':
      return BookFormatException(info.message);
    case 'EmailParseException':
      return EmailParseException(info.message);
    case 'MsgParseException':
      return MsgParseException(info.message);
    case 'CfbFormatException':
      return CfbFormatException(info.message);
    case 'FormatException':
      return FormatException(info.message);
    case 'ArgumentError':
      return ArgumentError(info.message);
    case 'StateError':
      return StateError(info.message);
    default:
      return IsolateTaskException(
        task: task,
        remoteType: info.kind,
        message: 'Ошибка фоновой задачи «$task»: ${info.message}',
        remoteStackTrace: info.stack,
      );
  }
}

/// Восстанавливает удалённый стек (если он передан) для `completeError`.
StackTrace restoreIsolateStackTrace(IsolateErrorInfo info) {
  if (info.stack.trim().isEmpty) return StackTrace.current;
  return StackTrace.fromString(info.stack);
}
