import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/process/cancellation.dart';
import '../../core/process/process_runner.dart';
import '../sidecar/sidecar_paths.dart';

/// Вложение (embedded file), найденное в PDF через `qpdf --list-attachments`.
class PdfAttachmentEntry {
  const PdfAttachmentEntry({required this.key});

  /// Ключ вложения для `qpdf --show-attachment=<key>`.
  final String key;
}

/// Извлечённое из PDF изображение (файл во временном каталоге задания).
class PdfExtractedImage {
  const PdfExtractedImage({required this.file, required this.sourceName});

  final File file;

  /// Имя файла, которое выдал `mutool extract` (`image-0007.png`).
  final String sourceName;

  /// Расширение с точкой в нижнем регистре (`.png`, `.jpg`, ...).
  String get extension => p.extension(sourceName).toLowerCase();
}

/// Сервис массового извлечения внедрённых ресурсов PDF (Windows sidecar):
/// изображения — `mutool.exe extract`, вложения — `qpdf.exe
/// --list-attachments` / `--show-attachment`. Тексты и таблицы извлекаются
/// через [PdfEngine] и в этот сервис не входят.
///
/// Все подпроцессы запускаются только через [ProcessRunner] (аргументы
/// списком, без shell, отмена/таймаут, бинарный stdout вложения пишется в
/// файл). Пароль передаётся аргументом процесса, но никогда не логируется и
/// не попадает в текст ошибок.
class PdfExtractionService {
  PdfExtractionService({
    SidecarPaths? paths,
    this.runner = const ProcessRunner(),
    this.timeout = const Duration(minutes: 2),
    this.maxAttachmentBytes = 128 * 1024 * 1024,
  }) : paths = paths ?? SidecarPaths.locate() {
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

  final SidecarPaths paths;
  final ProcessRunner runner;
  final Duration timeout;
  final int maxAttachmentBytes;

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

  /// Путь к `mutool.exe` в каталоге движков.
  String get mutoolPath => paths.executablePath('mutool.exe');

  /// Путь к `qpdf.exe` в каталоге движков.
  String get qpdfPath => paths.executablePath('qpdf.exe');

  /// Доступно ли извлечение изображений (`mutool extract`).
  bool get imagesAvailable =>
      Platform.isWindows && File(mutoolPath).existsSync();

  /// Доступно ли извлечение вложений (`qpdf --show-attachment`).
  bool get attachmentsAvailable =>
      Platform.isWindows && File(qpdfPath).existsSync();

  /// Понятное русское объяснение недоступности извлечения изображений.
  String get imagesUnavailableReason {
    if (!Platform.isWindows) {
      return 'Извлечение изображений из PDF доступно только в Windows-версии '
          '(mutool.exe).';
    }
    return 'Не найден mutool.exe ($mutoolPath); запустите scripts/fetch_engines.ps1.';
  }

  /// Понятное русское объяснение недоступности извлечения вложений.
  String get attachmentsUnavailableReason {
    if (!Platform.isWindows) {
      return 'Извлечение вложений из PDF доступно только в Windows-версии '
          '(qpdf.exe).';
    }
    return 'Не найден qpdf.exe ($qpdfPath); запустите scripts/fetch_engines.ps1.';
  }

  /// Извлекает все внедрённые изображения PDF в исходном разрешении.
  ///
  /// `mutool extract -a` запускается с рабочим каталогом — отдельным
  /// подкаталогом [workDir]; сервис возвращает только файлы изображений
  /// (`image-*` с расширением изображения), шрифты и прочие объекты
  /// игнорируются. Файлы остаются на диске до зачистки [workDir] вызывающей
  /// стороной (в заданиях — `TempFileManager.wipeJob`).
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

  /// Список вложений PDF по `qpdf --list-attachments`.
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

  /// Извлекает одно вложение [key] в [target] (бинарный stdout qpdf).
  ///
  /// Возвращает размер в байтах. При ошибке/превышении лимита частично
  /// записанный [target] удаляется.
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
    await target.parent.create(recursive: true);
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
