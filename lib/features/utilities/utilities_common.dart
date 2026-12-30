import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';

/// Общие помощники офлайн-инструментов: контрольные суммы, QR-коды и
/// текстовые преобразования.

/// Форматирует размер в байтах с единицами из локализации.
String formatByteSize(BuildContext context, int bytes) {
  if (bytes < 1024) return '$bytes ${context.tr('common.unit.bytes')}';
  final kb = bytes / 1024;
  if (kb < 1024) return '${_oneDecimal(kb)} ${context.tr('common.unit.kb')}';
  final mb = kb / 1024;
  if (mb < 1024) return '${_oneDecimal(mb)} ${context.tr('common.unit.mb')}';
  final gb = mb / 1024;
  return '${_oneDecimal(gb)} ${context.tr('common.unit.gb')}';
}

String _oneDecimal(double value) {
  final text = value.toStringAsFixed(1);
  return text.endsWith('.0') ? text.substring(0, text.length - 2) : text;
}

/// Понятное пользователю описание ошибки для строк интерфейса.
String describeObjectError(AppLocalizations l10n, Object error) {
  if (error is FileSystemException) {
    final message = error.message.trim();
    final os = error.osError?.message.trim() ?? '';
    final path = error.path?.trim() ?? '';
    final parts = <String>[
      if (message.isNotEmpty) message,
      if (os.isNotEmpty) os,
      if (path.isNotEmpty) path,
    ];
    if (parts.isNotEmpty) return parts.join(': ');
  }
  if (error is ArgumentError) {
    final message = '${error.message ?? ''}'.trim();
    if (message.isNotEmpty) return message;
  }
  if (error is FormatException) {
    final message = error.message.trim();
    if (message.isNotEmpty) return message;
  }
  if (error is StateError) {
    final message = error.message.trim();
    if (message.isNotEmpty) return message;
  }
  final text = '$error'.trim();
  if (text.isNotEmpty && text != 'Instance of \'Exception\'') return text;
  return l10n.tr('utilities.unknownError');
}

/// Ошибка действия с уже локализованным сообщением (например, «файл слишком
/// большой» или «файл не выбран»).
class UtilitiesActionException implements Exception {
  const UtilitiesActionException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Сохраняет байты через системный диалог сохранения файла.
///
/// Возвращает путь/URI сохранённого файла или `null` при отмене.
Future<String?> saveBytesWithFilePicker({
  required String fileName,
  required List<int> bytes,
  required String mimeType,
  required String dialogTitle,
}) async {
  final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  final uri = await FilePicker.saveFile(
    fileName: fileName,
    bytes: data,
    mimeType: mimeType,
    dialogTitle: dialogTitle,
  );
  if (uri == null) return null;
  return uri.scheme == 'file' ? uri.toFilePath() : uri.toString();
}

/// Единый блок ошибки с опциональной кнопкой «Повторить».
class UtilitiesErrorBox extends StatelessWidget {
  const UtilitiesErrorBox({
    super.key,
    required this.message,
    this.onRetry,
    this.retryLabel,
  });

  final String message;
  final VoidCallback? onRetry;
  final String? retryLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                Icons.error_outline,
                size: 18,
                color: theme.colorScheme.onErrorContainer,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onErrorContainer,
                  ),
                ),
              ),
            ],
          ),
          if (onRetry != null) ...<Widget>[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: onRetry,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(retryLabel ?? context.tr('common.retry')),
            ),
          ],
        ],
      ),
    );
  }
}

/// Нейтральная подсказка пустого состояния внутри карточки.
class UtilitiesPlaceholder extends StatelessWidget {
  const UtilitiesPlaceholder({
    super.key,
    required this.icon,
    required this.message,
  });

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 32, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
