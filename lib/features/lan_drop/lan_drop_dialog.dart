import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/logging/app_logger.dart';
import '../../core/providers.dart';
import '../../core/qr/qr_codec.dart';
import '../../integration/lan_drop/lan_drop_service.dart';

/// Открывает диалог Instant LAN Drop для публикации [files] по локальной сети.
Future<void> showLanDropDialog(
  BuildContext context, {
  required List<File> files,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => LanDropDialog(files: files),
  );
}

/// Диалог LAN Drop: готовит одноразовую ссылку/QR-код, показывает адреса и
/// файлы; при закрытии отменяет только свою сессию, не затрагивая другие
/// сессии общего [LanDropService] (например, выданные через API).
class LanDropDialog extends ConsumerStatefulWidget {
  const LanDropDialog({super.key, required this.files});

  final List<File> files;

  @override
  ConsumerState<LanDropDialog> createState() => _LanDropDialogState();
}

class _LanDropDialogState extends ConsumerState<LanDropDialog> {
  static const String _logTag = 'lanDrop';

  LanDropSession? _session;
  Uint8List? _qrBytes;
  String? _error;
  bool _starting = true;
  bool _closing = false;
  bool _disposed = false;
  int _requestId = 0;
  LanDropService? _service;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_share());
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _requestId++;
    final session = _session;
    _session = null;
    if (session != null) {
      unawaited(_releaseSession(session, _service));
    }
    _service = null;
    super.dispose();
  }

  static Future<void> _cancelSessionQuietly(LanDropSession session) async {
    try {
      await session.cancel();
    } on Object catch (error) {
      AppLogger.debug(_logTag, 'Отмена сессии LAN Drop: ${error.runtimeType}');
    }
  }

  /// Отменяет сессию диалога; сервер останавливается только если других
  /// активных сессий (например, выданных через API) не осталось.
  static Future<void> _releaseSession(
    LanDropSession session,
    LanDropService? service,
  ) async {
    await _cancelSessionQuietly(session);
    if (service == null || service.sessions.isNotEmpty) return;
    try {
      await service.stop();
    } on Object catch (error) {
      AppLogger.debug(
        _logTag,
        'Остановка сервиса LAN Drop: ${error.runtimeType}',
      );
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _share() async {
    final requestId = ++_requestId;
    final previous = _session;
    if (previous != null) {
      unawaited(previous.cancel());
    }
    if (mounted) {
      setState(() {
        _starting = true;
        _error = null;
        _session = null;
        _qrBytes = null;
      });
    }
    try {
      final service = ref.read(lanDropServiceProvider);
      _service = service;
      // Для набора файлов landing-страница открывает отдельную ссылку на
      // каждый файл: базовый лимит 1 скачивание не должен блокировать второй.
      final multiFile = widget.files.length > 1;
      final session = await service.shareFiles(
        widget.files,
        maxDownloads: multiFile ? widget.files.length : null,
      );
      if (!mounted || _disposed || requestId != _requestId) {
        unawaited(session.cancel());
        return;
      }
      Uint8List? qr;
      try {
        qr = QrCodec.encodePng(session.qrPayload);
      } on Object catch (error) {
        AppLogger.warn(
          _logTag,
          'Не удалось построить QR-код: ${error.runtimeType}',
        );
      }
      if (!mounted || _disposed || requestId != _requestId) {
        unawaited(session.cancel());
        return;
      }
      setState(() {
        _starting = false;
        _session = session;
        _qrBytes = qr;
        _error = null;
      });
    } on LanDropException catch (error) {
      if (!mounted || _disposed || requestId != _requestId) return;
      setState(() {
        _starting = false;
        _error = error.message;
      });
    } on Object catch (error) {
      if (!mounted || _disposed || requestId != _requestId) return;
      final text = '$error'.trim();
      setState(() {
        _starting = false;
        _error = text.isEmpty ? 'неизвестная ошибка' : text;
      });
    }
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    _requestId++;
    final session = _session;
    _session = null;
    if (session != null) {
      await _releaseSession(session, _service);
    }
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  Future<void> _copyLink(LanDropSession session) async {
    final l10n = AppLocalizations.of(context);
    try {
      await Clipboard.setData(ClipboardData(text: session.qrPayload));
      if (!mounted) return;
      _showSnack(l10n.tr('lanDrop.copied'));
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'lanDrop.copyError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final session = _session;
    return AlertDialog(
      title: Row(
        children: <Widget>[
          Icon(Icons.wifi_tethering, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(child: Text(l10n.tr('lanDrop.title'))),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: _buildBody(context, theme, l10n, session),
          ),
        ),
      ),
      actions: _buildActions(l10n, session),
    );
  }

  Widget _buildBody(
    BuildContext context,
    ThemeData theme,
    AppLocalizations l10n,
    LanDropSession? session,
  ) {
    if (_starting) {
      return Row(
        children: <Widget>[
          const Icon(Icons.hourglass_empty, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text(l10n.tr('lanDrop.preparing'))),
        ],
      );
    }
    if (_error != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.error_outline, color: theme.colorScheme.error),
          const SizedBox(height: 8),
          Text(
            l10n.tr(
              'lanDrop.error',
              params: <String, String>{'error': _error!},
            ),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ],
      );
    }
    if (session == null) {
      return Row(
        children: <Widget>[
          const Icon(Icons.hourglass_empty, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text(l10n.tr('lanDrop.preparing'))),
        ],
      );
    }
    final qrBytes = _qrBytes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(session.title, style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        Text(
          l10n.tr('lanDrop.hint'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          l10n.tr(
            'lanDrop.expires',
            params: <String, String>{
              'time': _formatDateTime(session.expiresAt),
            },
          ),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          l10n.tr(
            'lanDrop.downloads',
            params: <String, String>{
              'used': '${session.downloads}',
              'max': '${session.maxDownloads}',
            },
          ),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (qrBytes != null) ...<Widget>[
          const SizedBox(height: 12),
          Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image.memory(
                qrBytes,
                width: 200,
                height: 200,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.none,
                semanticLabel: l10n.tr('lanDrop.qrLabel'),
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        Text(
          l10n.tr(
            'lanDrop.files',
            params: <String, String>{'count': '${session.files.length}'},
          ),
          style: theme.textTheme.labelLarge,
        ),
        const SizedBox(height: 4),
        for (final file in session.files)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.insert_drive_file_outlined,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    file.name,
                    style: theme.textTheme.bodyMedium,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _formatBytes(file.size),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 12),
        Text(l10n.tr('lanDrop.links'), style: theme.textTheme.labelLarge),
        const SizedBox(height: 6),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              for (final url in session.urls)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 1),
                  child: SelectableText(
                    url,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (session.files.length > 1) ...<Widget>[
          const SizedBox(height: 8),
          Text(l10n.tr('lanDrop.landing'), style: theme.textTheme.labelMedium),
          const SizedBox(height: 2),
          SelectableText(
            session.landingUrl,
            style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
          ),
        ],
        const SizedBox(height: 12),
        OutlinedButton.icon(
          key: const Key('lan-drop-copy-button'),
          onPressed: () => _copyLink(session),
          icon: const Icon(Icons.copy_outlined),
          label: Text(l10n.tr('lanDrop.copyLink')),
          style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
        ),
      ],
    );
  }

  List<Widget> _buildActions(AppLocalizations l10n, LanDropSession? session) {
    if (_starting) {
      return <Widget>[
        TextButton(onPressed: _close, child: Text(l10n.tr('lanDrop.close'))),
      ];
    }
    if (_error != null) {
      return <Widget>[
        TextButton(onPressed: _close, child: Text(l10n.tr('lanDrop.close'))),
        FilledButton.icon(
          key: const Key('lan-drop-retry-button'),
          onPressed: _share,
          icon: const Icon(Icons.refresh),
          label: Text(l10n.tr('common.retry')),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
        ),
      ];
    }
    return <Widget>[
      TextButton(onPressed: _close, child: Text(l10n.tr('lanDrop.close'))),
      FilledButton.icon(
        key: const Key('lan-drop-stop-button'),
        onPressed: session == null ? null : _close,
        icon: const Icon(Icons.link_off),
        label: Text(l10n.tr('lanDrop.stop')),
        style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
      ),
    ];
  }

  static String _formatDateTime(DateTime value) {
    final local = value.toLocal();
    String two(int part) => part.toString().padLeft(2, '0');
    return '${two(local.day)}.${two(local.month)}.${local.year} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes Б';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} КБ';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} ГБ';
  }
}
