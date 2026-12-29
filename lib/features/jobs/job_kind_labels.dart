import '../../core/l10n/app_localizations.dart';

/// Локализованное человекочитаемое имя типа задания.
///
/// Неизвестные/тестовые типы возвращаются как есть, чтобы история не теряла
/// информацию о нестандартном обработчике.
String localizedJobKind(String kind, AppLocalizations l10n) {
  final normalized = switch (kind) {
    'ocr' => 'ocr_recognize',
    'convert' => 'convert_file',
    'transcribe' => 'speech_transcribe',
    _ => kind.replaceAll('.', '_'),
  };
  final key = 'jobs.kind.$normalized';
  final value = l10n.tr(key);
  return value == key ? kind : value;
}
