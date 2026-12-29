import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/process/cancellation.dart';
import '../../core/process/process_runner.dart';
import '../sidecar/sidecar_paths.dart';

/// Вложение (embedded file), найденное в PDF (`qpdf --list-attachments` на
/// Windows или дерево имён `/EmbeddedFiles` на Android через PDFBox-Android).
class PdfAttachmentEntry {
  const PdfAttachmentEntry({required this.key});

  /// Ключ вложения для `qpdf --show-attachment=<key>` / поиска в PDFBox.
  final String key;
}

/// Извлечённое из PDF изображение (файл во временном каталоге задания).
class PdfExtractedImage {
  const PdfExtractedImage({required this.file, required this.sourceName});

  final File file;

  /// Имя файла, которое выдал движок (`image-0007.png`).
  final String sourceName;

  /// Расширение с точкой в нижнем регистре (`.png`, `.jpg`, ...).
  String get extension => p.extension(sourceName).toLowerCase();
}

/// Сервис массового извлечения внедрённых ресурсов PDF:
/// на Windows — `mutool.exe extract` и `qpdf.exe --list-attachments` /
/// `--show-attachment`; на Android — PDFBox-Android через MethodChannel
/// `com.thodstein.omniforge/pdf_tools` (`extractImages`, `listAttachments`,
/// `extractAttachment`). Тексты и таблицы извлекаются через [PdfEngine] и в
/// этот сервис не входят.
///
/// Все подпроцессы Windows запускаются только через [ProcessRunner] (аргументы
/// списком, без shell, отмена/таймаут, бинарный stdout вложения пишется в
/// файл). Пароль передаётся аргументом процесса/канала, но никогда не
/// логируется и не попадает в текст ошибок.
class PdfExtractionService {
  PdfExtractionService({
    SidecarPaths? paths,
    this.runner = const ProcessRunner(),
    this.timeout = const Duration(minutes: 2),
    this.maxAttachmentBytes = 128 * 1024 * 1024,
    MethodChannel? channel,
    bool? isAndroidOverride,
  }) : paths = paths ?? SidecarPaths.locate(),
       _channel = channel ?? const MethodChannel(androidChannelName),
       _isAndroid = isAndroidOverride ?? Platform.isAndroid {
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(
        timeout,
        'timeout',
        'Таймаут извлечения должен быть положительным',
      );
    }
    if (maxAttachmentBytes <= 0) {
      throw ArgumentError.value(
        maxAttachmentBytes,
        'maxAttachmentBytes',
        'Лимит размера вложения должен быть положительным',
      );
    }
  }

  static const String androidChannelName = 'com.thodstein.omniforge/pdf_tools';

  final SidecarPaths paths;
  final ProcessRunner runner;
  final Duration timeout;
  final int maxAttachmentBytes;

  final MethodChannel _channel;
  final bool _isAndroid;
  int _tokenCounter = 0;

  static const Set<String> _imageExtensions = <String>{
    '.png',
    '.jpg',
    '.jpeg',
    '.jpx',
    '.jp2',
    '.j2k',
    '.jb2',
    '.jbig2',
    '.tif',
    '.tiff',
    '.bmp',
    '.gif',
    '.webp',
  };

  /// Путь к `mutool.exe` в каталоге движков (Windows).
  String get mutoolPath => paths.executablePath('mutool.exe');

  /// Путь к `qpdf.exe` в каталоге движков (Windows).
  String get qpdfPath => paths.executablePath('qpdf.exe');

  /// Доступно ли извлечение изображений (`mutool extract` / PDFBox-Android).
  bool get imagesAvailable =>
      _isAndroid || (Platform.isWindows && File(mutoolPath).existsSync());

  /// Доступно ли извлечение вложений (`qpdf --show-attachment` / PDFBox-Android).
  bool get attachmentsAvailable =>
      _isAndroid || (Platform.isWindows && File(qpdfPath).existsSync());

  /// Понятное русское объяснение недоступности извлечения изображений.
  String get imagesUnavailableReason {
    if (_isAndroid) return '';
    if (!Platform.isWindows) {
      return 'Извлечение изображений из PDF доступно в Windows-версии '
          '(mutool.exe) и на Android.';
    }
    return 'Не найден mutool.exe ($mutoolPath); запустите scripts/fetch_engines.ps1.';
  }

  /// Понятное русское объяснение недоступности извлечения вложений.
  String get attachmentsUnavailableReason {
    if (_isAndroid) return '';
    if (!Platform.isWindows) {
      return 'Извлечение вложений из PDF доступно в Windows-версии '
          '(qpdf.exe) и на Android.';
    }
    return 'Не найден qpdf.exe ($qpdfPath); запустите scripts/fetch_engines.ps1.';
  }

  /// Извлекает все внедрённые изображения PDF в исходном разрешении.
  ///
  /// На Windows `mutool extract -a` запускается с рабочим каталогом —
  /// отдельным подкаталогом [workDir]; на Android изображения пишутся
  /// PDFBox-Android в подкаталог [workDir]. Сервис возвращает только файлы
  /// изображений (`image-*` с расширением изображения), шрифты и прочие
  /// объекты игнорируются. Файлы остаются на диске до зачистки [workDir]
  /// вызывающей стороной (в заданиях — `TempFileManager.wipeJob`).
  Future<List<PdfExtractedImage>> extractImages(
    File source, {
    required Directory workDir,
    String? password,
    CancellationToken? cancel,
  }) async {
    if (!imagesAvailable) {
      throw EngineException(imagesUnavailableReason);
    }
    if (!await source.exists()) {
      throw EngineException('PDF-файл не найден: ${source.path}');
    }
    cancel?.throwIfCancelled();
    await workDir.create(recursive: true);
    final outDir = Directory(
      p.join(workDir.path, 'images_${DateTime.now().microsecondsSinceEpoch}'),
    );
    await outDir.create(recursive: true);
    if (_isAndroid) {
      return _extractImagesAndroid(source, outDir, password, cancel);
    }
    final result = await runner.run(
      ProcessRequest(
        executable: mutoolPath,
        arguments: <String>[
          'extract',
          '-a',
          if (password != null && password.isNotEmpty) ...<String>[
            '-p',
            password,
          ],
          source.absolute.path,
        ],
        workingDirectory: outDir.path,
        timeout: timeout,
        maxOutputBytes: 4 * 1024 * 1024,
      ),
      cancel: cancel,
    );
    if (!result.success) {
      throw EngineException(
        'mutool extract завершился с кодом ${result.exitCode}'
        '${_tail(result.stderr.isNotEmpty ? result.stderr : result.stdout)}',
        exitCode: result.exitCode,
      );
    }
    final images = <PdfExtractedImage>[];
    final entities = await outDir.list(followLinks: false).toList();
    for (final entity in entities) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.toLowerCase().startsWith('image-')) continue;
      if (!_imageExtensions.contains(p.extension(name).toLowerCase())) continue;
      final size = await entity.length();
      if (size <= 0) {
        AppLogger.debug('pdf', 'Пропущен пустой извлечённый файл $name');
        continue;
      }
      images.add(PdfExtractedImage(file: entity, sourceName: name));
    }
    images.sort((a, b) => a.sourceName.compareTo(b.sourceName));
    return List<PdfExtractedImage>.unmodifiable(images);
  }

  Future<List<PdfExtractedImage>> _extractImagesAndroid(
    File source,
    Directory outDir,
    String? password,
    CancellationToken? cancel,
  ) async {
    final raw = await _callAndroid<List<Object?>>(
      'extractImages',
      <String, Object?>{
        'path': source.absolute.path,
        'outDir': outDir.absolute.path,
        if (password != null && password.isNotEmpty) 'password': password,
      },
      cancel: cancel,
    );
    final images = <PdfExtractedImage>[];
    for (final item in raw) {
      final name = item is String ? item.trim() : '';
      if (name.isEmpty || p.basename(name) != name) continue;
      if (!_imageExtensions.contains(p.extension(name).toLowerCase())) continue;
      final file = File(p.join(outDir.path, name));
      if (!await file.exists()) continue;
      final size = await file.length();
      if (size <= 0) {
        AppLogger.debug(
          'pdf',
          'Пропущен пустой файл, извлечённый Android-движком: $name',
        );
        continue;
      }
      images.add(PdfExtractedImage(file: file, sourceName: name));
    }
    images.sort((a, b) => a.sourceName.compareTo(b.sourceName));
    return List<PdfExtractedImage>.unmodifiable(images);
  }

  /// Список вложений PDF по `qpdf --list-attachments` (Windows) или дереву
  /// имён `/EmbeddedFiles` (Android).
  ///
  /// Формат строк вывода qpdf: `<key> -> <obj>,<gen>`; при отсутствии
  /// вложений qpdf печатает `<file> has no embedded files` — такие строки
  /// пропускаются.
  Future<List<PdfAttachmentEntry>> listAttachments(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    if (!attachmentsAvailable) {
      throw EngineException(attachmentsUnavailableReason);
    }
    if (!await source.exists()) {
      throw EngineException('PDF-файл не найден: ${source.path}');
    }
    cancel?.throwIfCancelled();
    if (_isAndroid) {
      final raw = await _callAndroid<List<Object?>>(
        'listAttachments',
        <String, Object?>{
          'path': source.absolute.path,
          if (password != null && password.isNotEmpty) 'password': password,
        },
        cancel: cancel,
      );
      final entries = <PdfAttachmentEntry>[];
      final seen = <String>{};
      for (final item in raw) {
        if (item is! String) continue;
        final key = item.trim();
        if (key.isEmpty || !seen.add(key)) continue;
        entries.add(PdfAttachmentEntry(key: key));
      }
      return List<PdfAttachmentEntry>.unmodifiable(entries);
    }
    final result = await runner.run(
      ProcessRequest(
        executable: qpdfPath,
        arguments: <String>[
          '--list-attachments',
          if (password != null && password.isNotEmpty) '--password=$password',
          source.absolute.path,
        ],
        timeout: timeout,
        maxOutputBytes: 8 * 1024 * 1024,
      ),
      cancel: cancel,
    );
    if (result.exitCode != 0 && result.exitCode != 3) {
      throw EngineException(
        'qpdf не смог прочитать список вложений (код ${result.exitCode})'
        '${_tail(result.stderr.isNotEmpty ? result.stderr : result.stdout)}',
        exitCode: result.exitCode,
      );
    }
    final entries = <PdfAttachmentEntry>[];
    final seen = <String>{};
    for (final rawLine in const LineSplitter().convert(result.stdout)) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final match = RegExp(r'^(.+)\s+->\s+\d+,\d+$').firstMatch(line);
      if (match == null) continue;
      final key = match.group(1)?.trim() ?? '';
      if (key.isEmpty || !seen.add(key)) continue;
      entries.add(PdfAttachmentEntry(key: key));
    }
    return List<PdfAttachmentEntry>.unmodifiable(entries);
  }

  /// Извлекает одно вложение [key] в [target].
  ///
  /// На Windows — бинарный stdout qpdf; на Android — поток PDFBox-Android.
  /// Возвращает размер в байтах. При ошибке/превышении лимита частично
  /// записанный [target] удаляется. Перезапись исходного PDF запрещена.
  Future<int> extractAttachment(
    File source,
    String key,
    File target, {
    String? password,
    CancellationToken? cancel,
  }) async {
    if (!attachmentsAvailable) {
      throw EngineException(attachmentsUnavailableReason);
    }
    if (key.trim().isEmpty || key.contains('\u0000')) {
      throw const EngineException('Некорректный ключ вложения PDF.');
    }
    if (!await source.exists()) {
      throw EngineException('PDF-файл не найден: ${source.path}');
    }
    cancel?.throwIfCancelled();
    final sourcePath = p.normalize(source.absolute.path);
    final targetPath = p.normalize(target.absolute.path);
    final samePath = Platform.isWindows
        ? sourcePath.toLowerCase() == targetPath.toLowerCase()
        : sourcePath == targetPath;
    if (samePath) {
      throw const EngineException(
        'Целевой файл совпадает с исходным — перезапись исходника запрещена.',
      );
    }
    await target.parent.create(recursive: true);
    if (_isAndroid) {
      try {
        final size = await _callAndroid<int>(
          'extractAttachment',
          <String, Object?>{
            'path': source.absolute.path,
            'key': key,
            'target': target.absolute.path,
            'maxAttachmentBytes': maxAttachmentBytes,
            if (password != null && password.isNotEmpty) 'password': password,
          },
          cancel: cancel,
        );
        if (size < 0) {
          throw const EngineException(
            'Android-движок вернул некорректный размер вложения.',
          );
        }
        if (!await target.exists()) {
          throw EngineException(
            'Android-движок не создал файл вложения «$key».',
          );
        }
        return size;
      } on Object {
        try {
          if (await target.exists()) await target.delete();
        } on Object catch (error) {
          AppLogger.debug('pdf', 'Удаление частичного файла вложения: $error');
        }
        rethrow;
      }
    }
    try {
      final result = await runner.run(
        ProcessRequest(
          executable: qpdfPath,
          arguments: <String>[
            if (password != null && password.isNotEmpty) '--password=$password',
            '--show-attachment=$key',
            source.absolute.path,
          ],
          timeout: timeout,
          stdoutFile: target,
          maxStdoutFileBytes: maxAttachmentBytes,
          maxOutputBytes: 512 * 1024,
        ),
        cancel: cancel,
      );
      if (result.exitCode != 0 && result.exitCode != 3) {
        throw EngineException(
          'qpdf не смог извлечь вложение «$key» (код ${result.exitCode})'
          '${_tail(result.stderr.isNotEmpty ? result.stderr : result.stdout)}',
          exitCode: result.exitCode,
        );
      }
      if (!await target.exists()) {
        throw EngineException('qpdf не создал файл вложения «$key».');
      }
      return await target.length();
    } on Object {
      try {
        if (await target.exists()) await target.delete();
      } on Object catch (error) {
        AppLogger.debug('pdf', 'Удаление частичного файла вложения: $error');
      }
      rethrow;
    }
  }

  Future<T> _callAndroid<T>(
    String method,
    Map<String, Object?> arguments, {
    CancellationToken? cancel,
  }) async {
    if (!_isAndroid) {
      throw const EngineException(
        'Нативный PDF-канал Android недоступен на этой платформе.',
      );
    }
    cancel?.throwIfCancelled();
    final token =
        'pdf_extract_${DateTime.now().microsecondsSinceEpoch}_${_tokenCounter++}';
    void onCancel() {
      unawaited(_sendCancel(token));
    }

    cancel?.onCancel(onCancel);
    try {
      final result = await _channel
          .invokeMethod<T>(method, <String, Object?>{
            'token': token,
            ...arguments,
          })
          .timeout(timeout);
      cancel?.throwIfCancelled();
      if (result == null) {
        throw EngineException(
          'Нативный PDF-движок не вернул результат ($method).',
        );
      }
      return result;
    } on TimeoutException {
      unawaited(_sendCancel(token));
      throw EngineException(
        'Превышен таймаут извлечения из PDF (${timeout.inSeconds} с).',
      );
    } on PlatformException catch (error) {
      if (error.code == 'CANCELLED') {
        throw CancelledException(cancel?.reason ?? 'Операция отменена.');
      }
      throw EngineException(
        error.message ?? 'Ошибка PDF-движка Android: ${error.code}',
        cause: error,
      );
    } on MissingPluginException catch (error) {
      throw EngineException(
        'Нативный PDF-канал Android недоступен: $error',
        cause: error,
      );
    } finally {
      cancel?.removeOnCancel(onCancel);
    }
  }

  Future<void> _sendCancel(String token) async {
    try {
      await _channel.invokeMethod<void>('cancel', <String, Object?>{
        'token': token,
      });
    } on Object catch (error) {
      AppLogger.debug('pdf', 'Отмена Android PDF-операции: $error');
    }
  }

  String _tail(String text, {int lines = 4}) {
    final all = text
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    if (all.isEmpty) return '';
    final start = all.length > lines ? all.length - lines : 0;
    return ': ${all.sublist(start).join(' | ')}';
  }
}
