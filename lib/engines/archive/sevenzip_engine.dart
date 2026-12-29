import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/process/cancellation.dart';
import '../../core/process/process_runner.dart';
import '../base_engine.dart';
import '../sidecar/sidecar_paths.dart';
import 'archive_engine.dart';
import 'sevenzip_support.dart';

export 'archive_engine.dart';
export 'sevenzip_support.dart';

/// Архивный движок на 7-Zip CLI (`7z.exe` + `7z.dll` 26.06): ZIP, 7Z, TAR,
/// GZIP, BZIP2, XZ, AES-256 для 7Z/ZIP, шифрование заголовков 7Z (`-mhe=on`),
/// многотомные ZIP/7Z. Чтение (список, проверка целостности, распаковка) RAR
/// (RAR4/RAR5) и ZSTD (`.zst`/`.zstd`/`.tar.zst`/`.tzst`); создание RAR и ZSTD
/// официальным 7-Zip 26.06 не поддерживается и отклоняется с русским сообщением.
///
/// Все подпроцессы — через [ProcessRunner]; пароль никогда не логируется и
/// вычищается из сообщений об ошибках. Пути записей архивов проверяются на
/// path traversal/абсолютные пути/символические ссылки.
class SevenZipEngine implements ArchiveEngine {
  SevenZipEngine({
    required this.paths,
    this.runner = const ProcessRunner(),
    this.timeout = const Duration(minutes: 10),
  });

  final SidecarPaths paths;
  final ProcessRunner runner;
  final Duration timeout;

  String get executable => paths.executablePath('7z.exe');

  /// Библиотека кодеков/форматов, без которой `7z.exe` не работает.
  String get library => paths.executablePath('7z.dll');

  @override
  String get id => '7zip';

  @override
  String get displayName => '7-Zip CLI';

  @override
  EngineKind get kind => EngineKind.archive;

  @override
  bool get isInstalled =>
      Platform.isWindows &&
      File(executable).existsSync() &&
      File(library).existsSync();

  @override
  Future<void> dispose() async {
    AppLogger.debug('archive', 'Адаптер 7zip освобождён');
  }

  void _ensureAvailable() {
    if (!Platform.isWindows) {
      throw const ArchiveException(
        'Движок 7-Zip CLI доступен только на Windows.',
      );
    }
    if (!File(executable).existsSync()) {
      throw EngineNotFoundException(id, path: executable);
    }
    if (!File(library).existsSync()) {
      throw EngineNotFoundException(id, path: library);
    }
  }

  /* --------------------------------------------------------------- health */

  @override
  Future<EngineHealth> probe() async {
    if (!Platform.isWindows) {
      return EngineHealth.unavailable(
        id,
        message: '7-Zip CLI доступен только на Windows',
      );
    }
    final file = File(executable);
    final missing = <String>[
      if (!file.existsSync()) '7z.exe',
      if (!File(library).existsSync()) '7z.dll',
    ];
    if (missing.isNotEmpty) {
      return EngineHealth.unavailable(
        id,
        message:
            'Не найдены бинарники: ${missing.join(', ')} '
            '(${paths.enginesDir.path}; scripts/fetch_engines.ps1)',
        path: file.path,
      );
    }
    try {
      final result = await runner.run(
        ProcessRequest(
          executable: executable,
          arguments: const <String>['i'],
          timeout: const Duration(seconds: 20),
        ),
      );
      final output = '${result.stdout}\n${result.stderr}';
      final match = RegExp(r'7-Zip[^\d]*(\d+\.\d+)').firstMatch(output);
      if (result.exitCode != 0 && match == null) {
        return EngineHealth.unavailable(
          id,
          message:
              'Проверка версии 7-Zip завершилась с кодом ${result.exitCode}',
          path: file.path,
        );
      }
      return EngineHealth(
        engineId: id,
        available: true,
        version: match?.group(1) ?? 'unknown',
        path: file.path,
        message: 'готов',
        details: const <String, Object?>{
          'executable': '7z.exe',
          'library': '7z.dll',
        },
      );
    } on AppException catch (error) {
      return EngineHealth.unavailable(
        id,
        message: error.message,
        path: file.path,
      );
    }
  }

  /* -------------------------------------------------------------- process */

  String _redact(String text, String? password) {
    if (password == null || password.isEmpty) return text;
    return text.replaceAll(password, '***');
  }

  String _tail(String text, {int lines = 4}) {
    final all = text
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    if (all.isEmpty) return '';
    final start = all.length > lines ? all.length - lines : 0;
    return all.sublist(start).join(' | ');
  }

  String _cleanOutput(ProcessResult result, String? password) {
    return _redact('${result.stdout}\n${result.stderr}', password);
  }

  bool _looksLikePasswordError(String lower) {
    return lower.contains('wrong password') ||
        lower.contains('can not open encrypted archive') ||
        lower.contains('encrypted archive');
  }

  bool _looksLikeCorruption(String lower) {
    return lower.contains('cannot open the file as') ||
        lower.contains("can't open as archive") ||
        lower.contains('can not open file as archive') ||
        lower.contains('unexpected end of archive') ||
        lower.contains('unexpected end of data') ||
        lower.contains('data error') ||
        lower.contains('crc failed') ||
        lower.contains('headers error') ||
        lower.contains('is not archive') ||
        lower.contains('can not open as archive');
  }

  Never _throwForResult(
    ProcessResult result, {
    required String action,
    String? password,
  }) {
    final output = _cleanOutput(result, password);
    final lower = output.toLowerCase();
    final tail = _tail(output);
    final suffix = tail.isEmpty ? '' : ': $tail';
    if (_looksLikePasswordError(lower)) {
      throw ArchivePasswordException(
        'Неверный пароль или архив защищён паролем ($action).',
        exitCode: result.exitCode,
      );
    }
    if (_looksLikeCorruption(lower)) {
      throw ArchiveCorruptedException(
        'Архив повреждён или не является архивом ($action)$suffix.',
        exitCode: result.exitCode,
      );
    }
    throw ArchiveException(
      '7-Zip завершился с кодом ${result.exitCode} ($action)$suffix.',
      exitCode: result.exitCode,
    );
  }

  Future<ProcessResult> _run(
    List<String> arguments, {
    required String action,
    CancellationToken? cancel,
    String? password,
    String? workingDirectory,
    Duration? timeoutOverride,
  }) async {
    _ensureAvailable();
    cancel?.throwIfCancelled();
    final result = await runner.run(
      ProcessRequest(
        executable: executable,
        arguments: arguments,
        workingDirectory: workingDirectory,
        timeout: timeoutOverride ?? timeout,
        maxOutputBytes: 16 * 1024 * 1024,
      ),
      cancel: cancel,
    );
    if (result.exitCode != 0) {
      _throwForResult(result, action: action, password: password);
    }
    return result;
  }

  /* ----------------------------------------------------------------- list */

  @override
  Future<ArchiveListResult> listArchive(
    File archive, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _ensureAvailable();
    cancel?.throwIfCancelled();
    if (!await archive.exists()) {
      throw ArchiveException('Архив не найден: ${archive.path}');
    }
    final result = await _run(
      buildSevenZipListArgs(archive, password: password),
      action: 'чтение списка',
      cancel: cancel,
      password: password,
    );
    return parseSevenZipListOutput(result.stdout, archivePath: archive.path);
  }

  @override
  Future<List<ArchiveEntryInfo>> list(
    File archive, {
    String? password,
    CancellationToken? cancel,
  }) async {
    final result = await listArchive(
      archive,
      password: password,
      cancel: cancel,
    );
    return result.entries;
  }

  /* --------------------------------------------------------------- create */

  List<File> _findVolumeFiles(File archive) {
    final dir = archive.parent;
    if (!dir.existsSync()) return const <File>[];
    final base = p.basename(archive.path);
    final pattern = RegExp(r'^\.(\d{3,})$');
    final volumes = <File>[];
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.startsWith('$base.')) continue;
      final suffix = name.substring(base.length + 1);
      if (pattern.hasMatch('.$suffix')) volumes.add(entity);
    }
    volumes.sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
    return volumes;
  }

  List<File> _existingArtifacts(File archive) {
    final artifacts = <File>[];
    if (archive.existsSync()) artifacts.add(archive);
    artifacts.addAll(_findVolumeFiles(archive));
    return artifacts;
  }

  Future<void> _deleteArtifacts(File archive) async {
    for (final file in _existingArtifacts(archive)) {
      try {
        if (await file.exists()) await file.delete();
      } on FileSystemException catch (error) {
        AppLogger.debug(
          'archive',
          'Не удалось удалить артефакт архива: $error',
        );
      }
    }
  }

  Future<List<File>> _collectCreatedFiles(File archive) async {
    if (archive.existsSync()) return <File>[archive];
    final volumes = _findVolumeFiles(archive);
    if (volumes.isEmpty) {
      throw ArchiveException(
        '7-Zip не создал архив или тома архива: ${p.basename(archive.path)}.',
      );
    }
    return volumes;
  }

  @override
  Future<ArchiveCreateResult> create(
    List<FileSystemEntity> inputs,
    File archive, {
    ArchiveCreateOptions options = const ArchiveCreateOptions(),
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    _ensureAvailable();
    cancel?.throwIfCancelled();
    options.validate();
    final targetFormat = archiveFormatFromPath(archive.path);
    if (targetFormat == null) {
      throw ArchiveException(
        'Не удалось определить формат архива по расширению файла '
        '«${p.basename(archive.path)}» (поддерживаются .zip, .7z, .tar, .gz/.tgz, '
        '.bz2/.tbz2, .xz/.txz, .rar, .zst/.zstd/.tzst; создание .rar и .zst '
        'недоступно).',
      );
    }
    if (!targetFormat.supportsCreate) {
      throw ArchiveException(archiveReadOnlyCreateMessage(targetFormat));
    }
    if (targetFormat != options.format) {
      throw ArchiveException(
        'Расширение «${p.basename(archive.path)}» не соответствует выбранному '
        'формату ${options.format.displayName}.',
      );
    }
    if (options.format.supportsSingleFileOnly) {
      if (inputs.length != 1 ||
          inputs.isEmpty ||
          !FileSystemEntity.isFileSync(inputs.first.path)) {
        throw ArchiveException(
          'Формат ${options.format.displayName} поддерживает архивацию только '
          'одного файла.',
        );
      }
    }
    final plan = planArchiveInputs(inputs);
    if (options.format.supportsSingleFileOnly &&
        plan.relativePaths.length != 1) {
      throw ArchiveException(
        'Формат ${options.format.displayName} поддерживает архивацию только '
        'одного файла.',
      );
    }

    final existing = _existingArtifacts(archive);
    if (existing.isNotEmpty && !options.overwrite) {
      throw ArchiveException(
        'Целевой архив уже существует: ${existing.first.path}',
      );
    }
    if (existing.isNotEmpty && options.overwrite) {
      await _deleteArtifacts(archive);
    }
    await archive.parent.create(recursive: true);

    try {
      onProgress?.call(0, 'Создание архива');
      final absoluteArchive = p.normalize(p.absolute(archive.path));
      final arguments = buildSevenZipCreateArgs(
        archivePath: absoluteArchive,
        relativeInputs: plan.relativePaths,
        options: options,
      );
      await _run(
        arguments,
        action: 'создание архива',
        cancel: cancel,
        password: options.password,
        workingDirectory: plan.workingDirectory,
      );
      final files = await _collectCreatedFiles(archive);
      onProgress?.call(1.0, 'Готово');
      return ArchiveCreateResult(
        files: files,
        format: options.format,
        volumeCount: files.length,
        encrypted: options.password != null,
        encryptHeaders: options.encryptHeaders,
      );
    } on Object {
      await _deleteArtifacts(archive);
      rethrow;
    }
  }

  /* -------------------------------------------------------------- extract */

  Future<bool> _fileOrLinkExists(String path) async {
    final type = await FileSystemEntity.type(path, followLinks: false);
    return type != FileSystemEntityType.notFound;
  }

  Future<void> _assertInsideOutput(String outputAbs, String filePath) async {
    final root = p.normalize(p.absolute(outputAbs));
    final target = p.normalize(p.absolute(filePath));
    final rootKey = Platform.isWindows ? root.toLowerCase() : root;
    final targetKey = Platform.isWindows ? target.toLowerCase() : target;
    final prefix = rootKey.endsWith(p.separator)
        ? rootKey
        : '$rootKey${p.separator}';
    if (targetKey != rootKey && !targetKey.startsWith(prefix)) {
      throw ArchivePathException(
        'Распакованный файл оказался вне каталога распаковки: '
        '${p.basename(filePath)}',
      );
    }
    if (!await _fileOrLinkExists(filePath)) return;
    final resolvedRoot = await Directory(outputAbs).resolveSymbolicLinks();
    final resolvedTarget = await File(filePath).resolveSymbolicLinks();
    final resolvedRootKey = Platform.isWindows
        ? resolvedRoot.toLowerCase()
        : resolvedRoot;
    final resolvedTargetKey = Platform.isWindows
        ? resolvedTarget.toLowerCase()
        : resolvedTarget;
    final resolvedPrefix = resolvedRootKey.endsWith(p.separator)
        ? resolvedRootKey
        : '$resolvedRootKey${p.separator}';
    if (resolvedTargetKey != resolvedRootKey &&
        !resolvedTargetKey.startsWith(resolvedPrefix)) {
      throw ArchivePathException(
        'Распакованный файл оказался вне каталога распаковки: '
        '${p.basename(filePath)}',
      );
    }
  }

  @override
  Future<List<String>> extract(
    File archive,
    Directory outputDir, {
    List<String>? entries,
    String? password,
    bool overwrite = true,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    _ensureAvailable();
    cancel?.throwIfCancelled();
    if (!await archive.exists()) {
      throw ArchiveException('Архив не найден: ${archive.path}');
    }
    final listing = await listArchive(
      archive,
      password: password,
      cancel: cancel,
    );

    // Все пути архива проверяются на безопасность до запуска распаковки.
    for (final entry in listing.entries) {
      validateArchiveEntryPath(entry.path);
    }

    List<ArchiveEntryInfo> selected;
    List<String>? normalizedEntries;
    if (entries == null) {
      selected = listing.entries;
    } else {
      if (entries.isEmpty) {
        throw const ArchiveException('Не указаны файлы для извлечения.');
      }
      normalizedEntries = <String>[];
      for (final raw in entries) {
        validateArchiveEntryPath(raw);
        final normalized = normalizeArchiveSelection(raw);
        final exists = listing.entries.any(
          (entry) =>
              entry.path == normalized || entry.path.startsWith('$normalized/'),
        );
        if (!exists) {
          throw ArchiveException('Указанная запись отсутствует в архиве: $raw');
        }
        normalizedEntries.add(normalized);
      }
      final wanted = normalizedEntries.toSet();
      selected = listing.entries
          .where(
            (entry) =>
                wanted.contains(entry.path) ||
                wanted.any((prefix) => entry.path.startsWith('$prefix/')),
          )
          .toList(growable: false);
    }

    final symlinks = selected.where((entry) => entry.isSymlink).toList();
    if (symlinks.isNotEmpty) {
      throw ArchivePathException(
        'Архив содержит символические ссылки, распаковка небезопасна: '
        '${symlinks.first.path}',
      );
    }

    final outputAbs = p.normalize(p.absolute(outputDir.path));
    final expectedFiles = <String>[];
    for (final entry in selected) {
      if (entry.isDirectory) continue;
      expectedFiles.add(resolveInsideDirectory(outputAbs, entry.path));
    }

    if (!overwrite) {
      for (final filePath in expectedFiles) {
        if (await _fileOrLinkExists(filePath)) {
          throw ArchiveException('Файл уже существует: $filePath');
        }
      }
    }

    final existedBefore = await outputDir.exists();
    await outputDir.create(recursive: true);
    final arguments = buildSevenZipExtractArgs(
      archivePath: p.normalize(p.absolute(archive.path)),
      outputDirPath: outputAbs,
      entries: normalizedEntries,
      password: password,
    );
    try {
      onProgress?.call(0, 'Распаковка');
      await _run(
        arguments,
        action: 'распаковка',
        cancel: cancel,
        password: password,
      );
    } on Object {
      if (!existedBefore && await outputDir.exists()) {
        try {
          await outputDir.delete(recursive: true);
        } on FileSystemException catch (error) {
          AppLogger.debug(
            'archive',
            'Не удалось очистить каталог распаковки: $error',
          );
        }
      }
      rethrow;
    }

    for (final filePath in expectedFiles) {
      if (!await _fileOrLinkExists(filePath)) {
        throw ArchiveCorruptedException(
          'Запись не была извлечена из архива: ${p.basename(filePath)}',
        );
      }
      await _assertInsideOutput(outputAbs, filePath);
    }
    onProgress?.call(1.0, 'Готово');
    return expectedFiles;
  }

  /* ----------------------------------------------------------------- test */

  @override
  Future<bool> test(
    File archive, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _ensureAvailable();
    cancel?.throwIfCancelled();
    if (!await archive.exists()) {
      throw ArchiveException('Архив не найден: ${archive.path}');
    }
    final result = await runner.run(
      ProcessRequest(
        executable: executable,
        arguments: buildSevenZipTestArgs(archive, password: password),
        timeout: timeout,
        maxOutputBytes: 16 * 1024 * 1024,
      ),
      cancel: cancel,
    );
    if (result.exitCode == 0) return true;
    final output = _cleanOutput(result, password);
    final lower = output.toLowerCase();
    if (_looksLikePasswordError(lower)) {
      throw ArchivePasswordException(
        'Неверный пароль или архив защищён паролем (проверка целостности).',
        exitCode: result.exitCode,
      );
    }
    if (_looksLikeCorruption(lower)) return false;
    final tail = _tail(output);
    throw ArchiveException(
      '7-Zip завершился с кодом ${result.exitCode} (проверка целостности)'
      '${tail.isEmpty ? '' : ': $tail'}.',
      exitCode: result.exitCode,
    );
  }

  /* -------------------------------------------------------------- execute */

  String _resolveArchiveTargetPath(
    EngineRequest request, {
    required String operation,
  }) {
    final raw = request.options['target'] ?? request.options['archive'];
    if (raw is String && raw.trim().isNotEmpty) return raw.trim();
    final outputDir = request.outputDir;
    if (outputDir == null || outputDir.trim().isEmpty) {
      throw ArchiveException(
        'Для операции «$operation» не указан целевой архив '
        '(options["target"] или outputDir + archive_name).',
      );
    }
    final name =
        request.options['archive_name'] ?? request.options['output_name'];
    if (name is! String || name.trim().isEmpty) {
      throw ArchiveException(
        'Для операции «$operation» не указано имя архива (options["archive_name"]).',
      );
    }
    return p.join(outputDir, name.trim());
  }

  int? _intOption(Map<String, Object?> options, String key) {
    final value = options[key];
    if (value is int) return value;
    if (value is num) return value.round();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async {
    cancel.throwIfCancelled();
    _ensureAvailable();
    final options = request.options;
    final files = request.inputs.map(File.new).toList(growable: false);

    void report(double fraction, String? stage) {
      onProgress?.call(
        EngineProgress(
          percent: (fraction * 100).clamp(0, 100).toDouble(),
          stage: stage,
        ),
      );
    }

    switch (request.operation) {
      case 'list':
        if (files.isEmpty) {
          throw const ArchiveException(
            'Операция «list» требует путь к архиву.',
          );
        }
        final result = await listArchive(
          files.first,
          password: options['password'] as String?,
          cancel: cancel,
        );
        return EngineResult(
          exitCode: 0,
          metadata: <String, Object?>{
            'engine': id,
            'operation': 'list',
            'archive': files.first.path,
            'format': result.formatType,
            'physical_size': result.physicalSize,
            'solid': result.solid,
            'count': result.entries.length,
            'entries': result.entries
                .map((entry) => entry.toJson())
                .toList(growable: false),
          },
        );
      case 'create':
        if (files.isEmpty) {
          throw const ArchiveException(
            'Операция «create» требует входные файлы или каталоги.',
          );
        }
        final targetPath = _resolveArchiveTargetPath(
          request,
          operation: 'create',
        );
        final target = File(targetPath);
        final rawFormat = options['format'];
        ArchiveFormat? format;
        if (rawFormat is ArchiveFormat) {
          format = rawFormat;
        } else if (rawFormat is String && rawFormat.trim().isNotEmpty) {
          format = archiveFormatFromCliType(rawFormat);
          if (format == null) {
            throw ArchiveException(
              'Неизвестный формат архива «$rawFormat» '
              '(поддерживаются zip, 7z, tar, gzip, bzip2, xz, rar, zstd).',
            );
          }
        }
        format ??= archiveFormatFromPath(targetPath);
        if (format == null) {
          throw ArchiveException(
            'Не удалось определить формат архива для «${p.basename(targetPath)}» '
            '(укажите options["format"]).',
          );
        }
        final inputs = <FileSystemEntity>[];
        for (final path in request.inputs) {
          if (FileSystemEntity.isDirectorySync(path)) {
            inputs.add(Directory(path));
          } else {
            inputs.add(File(path));
          }
        }
        final created = await create(
          inputs,
          target,
          options: ArchiveCreateOptions(
            format: format,
            compressionLevel: _intOption(options, 'compression_level') ?? 5,
            password: options['password'] as String?,
            encryptHeaders: options['encrypt_headers'] == true,
            splitVolumeBytes: _intOption(options, 'split_volume_bytes'),
            overwrite: options['overwrite'] == true,
          ),
          cancel: cancel,
          onProgress: report,
        );
        return EngineResult(
          exitCode: 0,
          outputs: created.files
              .map((file) => file.path)
              .toList(growable: false),
          metadata: <String, Object?>{
            'engine': id,
            'operation': 'create',
            'format': created.format.cliType,
            'volume_count': created.volumeCount,
            'encrypted': created.encrypted,
            'encrypt_headers': created.encryptHeaders,
          },
        );
      case 'extract':
        if (files.isEmpty) {
          throw const ArchiveException(
            'Операция «extract» требует путь к архиву.',
          );
        }
        final outputDir = request.outputDir;
        if (outputDir == null || outputDir.trim().isEmpty) {
          throw const ArchiveException(
            'Для операции «extract» не указан каталог распаковки (outputDir).',
          );
        }
        final rawEntries = options['entries'];
        final entries = rawEntries is List
            ? rawEntries.map((entry) => '$entry').toList(growable: false)
            : null;
        final extracted = await extract(
          files.first,
          Directory(outputDir),
          entries: entries,
          password: options['password'] as String?,
          overwrite: options['overwrite'] != false,
          cancel: cancel,
          onProgress: report,
        );
        return EngineResult(
          exitCode: 0,
          outputs: extracted,
          metadata: <String, Object?>{
            'engine': id,
            'operation': 'extract',
            'count': extracted.length,
          },
        );
      case 'test':
        if (files.isEmpty) {
          throw const ArchiveException(
            'Операция «test» требует путь к архиву.',
          );
        }
        final valid = await test(
          files.first,
          password: options['password'] as String?,
          cancel: cancel,
        );
        return EngineResult(
          exitCode: 0,
          metadata: <String, Object?>{
            'engine': id,
            'operation': 'test',
            'valid': valid,
          },
        );
      default:
        throw ArchiveException(
          'Операция «${request.operation}» не поддерживается движком 7-Zip.',
        );
    }
  }
}
