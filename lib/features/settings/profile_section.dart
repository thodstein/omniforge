import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/config/profile_codec.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/logging/app_logger.dart';
import '../../core/providers.dart';
import '../../core/watch/watch_folder_providers.dart';
import '../../core/widgets/status_views.dart';
import '../../integration/api/api_providers.dart';
import 'settings_controller.dart';

/// Максимальный размер файла профиля при импорте (защита от огромных файлов).
const int kProfileImportMaxBytes = 8 * 1024 * 1024;

/// Секция настроек «Профиль и перенос»: экспорт/импорт `.omniforge-config.json`
/// (настройки без секретов, пайплайны, профили сжатия и горячие папки).
///
/// [saveFile] и [pickFile] — точки подмены системных диалогов в тестах:
/// `saveFile(fileName, bytes)` сохраняет файл и возвращает его путь/URI
/// (`null` — отмена); `pickFile()` возвращает путь выбранного файла (`null` —
/// отмена). По умолчанию используются диалоги [FilePicker].
class ProfileSection extends ConsumerStatefulWidget {
  const ProfileSection({super.key, this.saveFile, this.pickFile});

  final Future<String?> Function(String fileName, List<int> bytes)? saveFile;
  final Future<String?> Function()? pickFile;

  @override
  ConsumerState<ProfileSection> createState() => _ProfileSectionState();
}

class _ProfileSectionState extends ConsumerState<ProfileSection> {
  bool _busy = false;
  String? _error;
  String? _exportedPath;
  ProfileImportResult? _lastImport;

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _describeError(Object error) {
    if (error is ProfileCodecException) return error.message;
    if (error is FileSystemException) {
      final message = error.message.trim();
      final os = error.osError?.message.trim() ?? '';
      final details = <String>[
        if (message.isNotEmpty) message,
        if (os.isNotEmpty) os,
      ].join(': ');
      return details.isEmpty ? 'ошибка файловой системы' : details;
    }
    final text = '$error'.trim();
    return text.isEmpty ? 'неизвестная ошибка' : text;
  }

  String _exportFileName() {
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    return 'omniforge-$stamp${ProfileCodec.fileExtension}';
  }

  Future<String?> _defaultSave(
    String fileName,
    List<int> bytes,
    String dialogTitle,
  ) async {
    final uri = await FilePicker.saveFile(
      fileName: fileName,
      bytes: Uint8List.fromList(bytes),
      mimeType: 'application/json',
      dialogTitle: dialogTitle,
    );
    if (uri == null) return null;
    return uri.scheme == 'file' ? uri.toFilePath() : uri.toString();
  }

  Future<String?> _defaultPick(String dialogTitle) async {
    final selected = await FilePicker.pickFiles(
      dialogTitle: dialogTitle,
      type: FileType.any,
    );
    if (selected.isEmpty) return null;
    return selected.first.path;
  }

  Future<void> _export() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final database = await ref.read(databaseProvider.future);
      final bytes = await ProfileCodec.encodeProfile(
        database,
        appVersion: ref.read(currentVersionProvider).semver,
      );
      final fileName = _exportFileName();
      final String? path;
      if (widget.saveFile != null) {
        path = await widget.saveFile!(fileName, bytes);
      } else {
        path = await _defaultSave(
          fileName,
          bytes,
          l10n.tr('settings.profile.export'),
        );
      }
      if (!mounted) return;
      if (path == null) return;
      setState(() {
        _exportedPath = path;
        _lastImport = null;
      });
      _showSnack(l10n.tr('settings.profile.exported', params: {'path': path}));
    } on Object catch (error) {
      if (!mounted) return;
      final message = l10n.tr(
        'settings.profile.exportFailed',
        params: {'error': _describeError(error)},
      );
      setState(() {
        _error = message;
      });
      _showSnack(message);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  Future<bool> _confirmImport(AppLocalizations l10n) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('settings.profile.confirmTitle')),
        content: Text(l10n.tr('settings.profile.confirmBody')),
        actions: <Widget>[
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.tr('settings.profile.cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.tr('settings.profile.confirmAction')),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _import() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final String? path;
      if (widget.pickFile != null) {
        path = await widget.pickFile!();
      } else {
        path = await _defaultPick(l10n.tr('settings.profile.import'));
      }
      if (!mounted) return;
      if (path == null) return;
      final confirmed = await _confirmImport(l10n);
      if (!mounted || !confirmed) return;

      final database = await ref.read(databaseProvider.future);
      final file = File(path);
      if (!await file.exists()) {
        throw ProfileCodecException('Файл профиля не найден: $path');
      }
      final length = await file.length();
      if (length > kProfileImportMaxBytes) {
        throw ProfileCodecException(l10n.tr('settings.profile.fileTooLarge'));
      }
      final result = await ProfileCodec.importProfileFile(database, file);
      if (!mounted) return;
      ref.invalidate(settingsProvider);
      ref.invalidate(apiServerControllerProvider);
      if (result.watchFoldersImported > 0) {
        try {
          if (!mounted) return;
          final service = await ref.read(watchFolderServiceProvider.future);
          await service.reload();
        } on Object catch (error) {
          AppLogger.error(
            'config',
            'Не удалось перезагрузить горячие папки после импорта профиля',
            error: error,
          );
        }
      }
      if (!mounted) return;
      setState(() {
        _lastImport = result;
        _exportedPath = null;
      });
      final message = _importSummary(l10n, result);
      _showSnack(message);
    } on Object catch (error) {
      if (!mounted) return;
      // Транзакция откатила БД, но на всякий случай сбрасываем кэш
      // провайдеров настроек/API, если ошибка произошла после частичного
      // обновления состояния.
      ref.invalidate(settingsProvider);
      ref.invalidate(apiServerControllerProvider);
      final message = l10n.tr(
        'settings.profile.importFailed',
        params: {'error': _describeError(error)},
      );
      setState(() {
        _error = message;
      });
      _showSnack(message);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  String _importSummary(AppLocalizations l10n, ProfileImportResult result) {
    return l10n.tr(
      'settings.profile.imported',
      params: <String, String>{
        'settings': '${result.settingsImported}',
        'pipelines': '${result.pipelinesImported}',
        'profiles': '${result.compressionProfilesImported}',
        'folders': '${result.watchFoldersImported}',
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final result = _lastImport;
    return Card(
      key: const ValueKey<String>('profile-section-card'),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              icon: Icons.import_export_outlined,
              title: l10n.tr('settings.profile.title'),
              subtitle: l10n.tr('settings.profile.subtitle'),
            ),
            const SizedBox(height: 12),
            Text(
              l10n.tr('settings.profile.description'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: <Widget>[
                FilledButton.icon(
                  key: const ValueKey<String>('profile-export-button'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  onPressed: _busy ? null : _export,
                  icon: const Icon(Icons.upload_file_outlined),
                  label: Text(l10n.tr('settings.profile.export')),
                ),
                OutlinedButton.icon(
                  key: const ValueKey<String>('profile-import-button'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  onPressed: _busy ? null : _import,
                  icon: const Icon(Icons.download_outlined),
                  label: Text(l10n.tr('settings.profile.import')),
                ),
              ],
            ),
            if (_busy) ...<Widget>[
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  const Icon(Icons.hourglass_empty, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.tr('settings.profile.busy'),
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ],
            if (_error != null) ...<Widget>[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _error!,
                  key: const ValueKey<String>('profile-error-text'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onErrorContainer,
                  ),
                ),
              ),
            ],
            if (_exportedPath != null) ...<Widget>[
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    Icons.check_circle_outline,
                    size: 18,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SelectableText(
                      l10n.tr(
                        'settings.profile.exported',
                        params: {'path': _exportedPath!},
                      ),
                      key: const ValueKey<String>('profile-export-result'),
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ],
            if (result != null) ...<Widget>[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      l10n.tr('settings.profile.resultTitle'),
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _importSummary(l10n, result),
                      key: const ValueKey<String>('profile-import-result'),
                      style: theme.textTheme.bodySmall,
                    ),
                    if (result.warnings.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 10),
                      Text(
                        l10n.tr(
                          'settings.profile.warningsTitle',
                          params: {'count': '${result.warnings.length}'},
                        ),
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 4),
                      for (final warning in result.warnings)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Text(
                            '• $warning',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            Text(
              l10n.tr('settings.profile.hint'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
