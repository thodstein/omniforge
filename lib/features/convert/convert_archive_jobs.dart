part of 'convert_jobs.dart';

/* ---------------------------------------------------------- archive jobs */

Future<JobOutcome> _archiveCreate(
  JobRunContext context,
  ArchiveEngine engine,
) async {
  context.cancel.throwIfCancelled();
  final rawInputs = context.input['inputs'];
  if (rawInputs is! List) {
    throw const EngineException(
      'Не передан список файлов и папок для архивации (inputs).',
    );
  }
  final paths = rawInputs
      .map((item) => item == null ? '' : '$item'.trim())
      .where((item) => item.isNotEmpty)
      .toList(growable: false);
  if (paths.isEmpty) {
    throw const EngineException(
      'Не передан список файлов и папок для архивации (inputs).',
    );
  }
  final entities = <FileSystemEntity>[];
  for (final path in paths) {
    final type = await FileSystemEntity.type(path);
    if (type == FileSystemEntityType.notFound) {
      throw EngineException('Исходный путь не найден: $path');
    }
    if (type == FileSystemEntityType.directory) {
      entities.add(Directory(path));
    } else {
      entities.add(File(path));
    }
  }
  if (!engine.isInstalled) {
    throw const EngineException(
      'Архивный движок 7-Zip CLI недоступен: 7z.exe/7z.dll не найдены '
      '(scripts/fetch_engines.ps1).',
    );
  }
  final formatRaw = context.stringOption('format') ?? '7z';
  final ArchiveFormat? parsedFormat = archiveFormatFromCliType(formatRaw);
  if (parsedFormat == null) {
    throw EngineException(
      'Неизвестный формат архива «$formatRaw» '
      '(допустимо: zip, 7z, tar, gz, bz2, xz; rar и zst — только чтение).',
    );
  }
  final format = parsedFormat;
  final password = context.stringOption('password');
  final encryptHeaders = context.boolOption('encryptHeaders');
  final compressionLevel = context.intOption('compressionLevel') ?? 5;
  if (compressionLevel < 1 || compressionLevel > 9) {
    throw EngineException(
      'Уровень сжатия должен быть в диапазоне 1..9 '
      '(получено $compressionLevel).',
    );
  }
  final volumeMb = _optionalDouble(context, 'volumeMb', label: 'volumeMb');
  int? volumeBytes;
  if (volumeMb != null) {
    if (volumeMb < 0) {
      throw const EngineException(
        'Размер тома (volumeMb) не может быть отрицательным.',
      );
    }
    if (volumeMb > 0) {
      volumeBytes = (volumeMb * 1024 * 1024).round();
      if (volumeBytes < 1024) {
        throw const EngineException(
          'Размер тома слишком мал: минимум 1024 байта.',
        );
      }
    }
  }
  final options = ArchiveCreateOptions(
    format: format,
    compressionLevel: compressionLevel,
    password: password,
    encryptHeaders: encryptHeaders,
    splitVolumeBytes: volumeBytes,
    overwrite: false,
  );
  try {
    options.validate();
  } on ArchiveException catch (error) {
    throw EngineException(error.message, cause: error);
  }
  final batchPerInput = context.boolOption('batchPerInput');
  if (batchPerInput && format.supportsSingleFileOnly) {
    for (final entity in entities) {
      if (entity is Directory) {
        throw EngineException(
          'Формат ${format.displayName} поддерживает архивацию только одного '
          'файла и не принимает папки: «${p.basename(entity.path)}».',
        );
      }
    }
  }
  var bytesIn = 0;
  for (final entity in entities) {
    bytesIn += await _entityBytes(context, entity);
  }
  final outputDir = context.stringOption('outputDir');
  final formatExt = format.extension;
  if (batchPerInput) {
    final note =
        'сжатие $compressionLevel'
        '${password != null ? ', с паролем' : ''}'
        '${encryptHeaders ? ', шифрование заголовков' : ''}'
        '${volumeBytes != null ? ', том $volumeMb МБ' : ''}';
    return _createArchivesBatch(
      context,
      engine: engine,
      entities: entities,
      format: format,
      options: options,
      outputDir: outputDir,
      note: note,
      bytesIn: bytesIn,
    );
  }
  final stagedArchive = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'archive$formatExt',
    ),
  );
  await stagedArchive.parent.create(recursive: true);
  context.log(
    'info',
    'Создание архива ${format.displayName}: объектов ${entities.length}, '
        'сжатие $compressionLevel'
        '${password != null ? ', с паролем' : ''}'
        '${encryptHeaders ? ', шифрование заголовков' : ''}'
        '${volumeBytes != null ? ', том $volumeMb МБ' : ''}',
  );
  context.progress(0.05, stage: 'Подготовка архива');
  final ArchiveCreateResult creation;
  try {
    creation = await engine.create(
      entities,
      stagedArchive,
      options: options,
      cancel: context.cancel,
      onProgress: (fraction, stage) => _mapEngineProgress(
        context,
        fraction,
        stage,
        start: 0.1,
        end: 0.85,
        fallbackStage: 'Создание архива',
      ),
    );
  } on ArchiveException catch (error) {
    throw EngineException(error.message, cause: error);
  }
  context.cancel.throwIfCancelled();
  if (creation.files.isEmpty) {
    throw const EngineException('Движок не создал файл архива.');
  }
  for (final file in creation.files) {
    await _ensureFileExists(file, 'создание архива');
  }
  final baseTarget = planOutputPath(
    sourcePath: p.normalize(paths.first),
    outputDir: outputDir,
    extension: formatExt,
    suffix: '',
  );
  context.progress(0.88, stage: 'Сохранение архива');
  final outputs = <String>[];
  if (creation.files.length == 1) {
    outputs.add(
      await _commitResult(
        context,
        staged: creation.files.first,
        targetPath: baseTarget,
      ),
    );
  } else {
    final uniqueBase = _uniqueVolumeBase(baseTarget, creation.files.length);
    for (var i = 0; i < creation.files.length; i++) {
      context.cancel.throwIfCancelled();
      final volumeSuffix = '.${(i + 1).toString().padLeft(3, '0')}';
      final targetPath = '$uniqueBase$volumeSuffix';
      outputs.add(
        await _commitResult(
          context,
          staged: creation.files[i],
          targetPath: targetPath,
        ),
      );
      context.progress(
        0.88 + 0.1 * ((i + 1) / creation.files.length),
        stage: 'Сохранение тома ${i + 1}/${creation.files.length}',
      );
    }
  }
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await _totalBytes(outputs);
  context.log(
    'info',
    'Архив создан: ${p.basename(outputs.first)}'
        '${outputs.length > 1 ? ' (томов: ${outputs.length})' : ''}, '
        'размер $bytesOut Б',
  );
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'format': format.cliType,
      'volumes': outputs.length,
      'encrypted': creation.encrypted,
      'encrypt_headers': creation.encryptHeaders,
      'entries': entities.length,
    },
  );
}

/// Создаёт по отдельному архиву для каждого элемента `inputs`
/// (`batchPerInput: true`): каждый архив содержит только свой элемент,
/// имя — по базовому имени файла или папки, сохранение штатное (SHA-256,
/// без перезаписи). Многотомность, пароль и шифрование заголовков
/// применяются к каждому архиву.
Future<JobOutcome> _createArchivesBatch(
  JobRunContext context, {
  required ArchiveEngine engine,
  required List<FileSystemEntity> entities,
  required ArchiveFormat format,
  required ArchiveCreateOptions options,
  required String? outputDir,
  required String note,
  required int bytesIn,
}) async {
  final total = entities.length;
  final formatExt = format.extension;
  final outputs = <String>[];
  ArchiveCreateResult? lastCreation;
  for (var index = 0; index < total; index++) {
    context.cancel.throwIfCancelled();
    final entity = entities[index];
    final label = p.basename(entity.path);
    final segmentStart = 0.05 + 0.85 * (index / total);
    final segmentEnd = 0.05 + 0.85 * ((index + 1) / total);
    final stagedArchive = File(
      context.workspace.resolveInside(
        context.workspace.outputDir,
        'archive_${index + 1}$formatExt',
      ),
    );
    await stagedArchive.parent.create(recursive: true);
    context.log(
      'info',
      'Создание архива ${format.displayName} ${index + 1}/$total '
          '«$label»: объектов 1, $note',
    );
    context.progress(segmentStart, stage: 'Подготовка архива: $label');
    final ArchiveCreateResult creation;
    try {
      creation = await engine.create(
        <FileSystemEntity>[entity],
        stagedArchive,
        options: options,
        cancel: context.cancel,
        onProgress: (fraction, stage) => _mapEngineProgress(
          context,
          fraction,
          stage,
          start: segmentStart + (segmentEnd - segmentStart) * 0.1,
          end: segmentEnd - (segmentEnd - segmentStart) * 0.1,
          fallbackStage: 'Создание архива: $label',
        ),
      );
    } on ArchiveException catch (error) {
      throw EngineException(error.message, cause: error);
    }
    context.cancel.throwIfCancelled();
    if (creation.files.isEmpty) {
      throw EngineException('Движок не создал файл архива для «$label».');
    }
    for (final file in creation.files) {
      await _ensureFileExists(file, 'создание архива');
    }
    final baseTarget = _batchArchiveTarget(
      entity: entity,
      outputDir: outputDir,
      extension: formatExt,
    );
    context.progress(
      segmentStart + (segmentEnd - segmentStart) * 0.9,
      stage: 'Сохранение архива: $label',
    );
    outputs.addAll(
      await _commitArchiveCreation(
        context,
        creation: creation,
        baseTarget: baseTarget,
      ),
    );
    lastCreation = creation;
    context.progress(segmentEnd, stage: 'Архив ${index + 1}/$total готов');
  }
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await _totalBytes(outputs);
  context.log(
    'info',
    'Архивы созданы: $total (${format.displayName}), '
        'файлов ${outputs.length}, размер $bytesOut Б',
  );
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'format': format.cliType,
      'volumes': outputs.length,
      'encrypted': lastCreation?.encrypted ?? false,
      'encrypt_headers': lastCreation?.encryptHeaders ?? false,
      'entries': entities.length,
      'archives': total,
      'batch': true,
    },
  );
}

/// Целевой путь архива для элемента в режиме `batchPerInput`.
///
/// Для файла используется базовое имя без расширения; для папки — полное
/// имя папки (включая точки). `planOutputPath` не перезаписывает
/// существующие файлы и подбирает суффикс `_2`, `_3`, ….
String _batchArchiveTarget({
  required FileSystemEntity entity,
  required String? outputDir,
  required String extension,
}) {
  final sourcePath = entity is Directory
      ? p.join(p.dirname(entity.path), '${p.basename(entity.path)}.dir')
      : entity.path;
  return planOutputPath(
    sourcePath: p.normalize(sourcePath),
    outputDir: outputDir,
    extension: extension,
    suffix: '',
  );
}

/// Переносит созданный архив (один файл или тома `.001`, `.002`, …) в
/// целевой путь без перезаписи.
Future<List<String>> _commitArchiveCreation(
  JobRunContext context, {
  required ArchiveCreateResult creation,
  required String baseTarget,
}) async {
  final committed = <String>[];
  if (creation.files.length == 1) {
    committed.add(
      await _commitResult(
        context,
        staged: creation.files.first,
        targetPath: baseTarget,
      ),
    );
    return committed;
  }
  final uniqueBase = _uniqueVolumeBase(baseTarget, creation.files.length);
  for (var i = 0; i < creation.files.length; i++) {
    context.cancel.throwIfCancelled();
    final volumeSuffix = '.${(i + 1).toString().padLeft(3, '0')}';
    committed.add(
      await _commitResult(
        context,
        staged: creation.files[i],
        targetPath: '$uniqueBase$volumeSuffix',
      ),
    );
  }
  return committed;
}

Future<int> _entityBytes(JobRunContext context, FileSystemEntity entity) async {
  try {
    if (entity is File) return await entity.length();
    if (entity is Directory) {
      var total = 0;
      await for (final child in entity.list(
        recursive: true,
        followLinks: false,
      )) {
        if (child is File) total += await child.length();
      }
      return total;
    }
  } on FileSystemException catch (error) {
    context.log(
      'warn',
      'Не удалось подсчитать размер «${entity.path}»: ${error.message}',
    );
  }
  return 0;
}

String _uniqueVolumeBase(String baseTarget, int volumeCount) {
  bool available(String base) {
    if (_pathExists(base)) return false;
    for (var i = 1; i <= volumeCount; i++) {
      final volume = '$base.${i.toString().padLeft(3, '0')}';
      if (_pathExists(volume)) return false;
    }
    return true;
  }

  if (available(baseTarget)) return baseTarget;
  final dir = p.dirname(baseTarget);
  final ext = p.extension(baseTarget);
  final stem = p.basenameWithoutExtension(baseTarget);
  for (var counter = 2; counter <= 9999; counter++) {
    final candidate = p.join(dir, '${stem}_$counter$ext');
    if (available(candidate)) return candidate;
  }
  throw const EngineException(
    'Не удалось подобрать свободное имя для многотомного архива.',
  );
}

String _archiveBaseName(String sourcePath) {
  var name = p.basename(sourcePath);
  final lower = name.toLowerCase();
  const compoundSuffixes = <String>[
    '.tar.gz',
    '.tar.bz2',
    '.tar.xz',
    '.tar.zst',
    '.tar.zstd',
    '.tgz',
    '.tbz2',
    '.txz',
    '.tzst',
  ];
  for (final suffix in compoundSuffixes) {
    if (lower.endsWith(suffix) && name.length > suffix.length) {
      return name.substring(0, name.length - suffix.length);
    }
  }
  final volumeMatch = RegExp(r'^(.+)\.\d{3,}$').firstMatch(name);
  if (volumeMatch != null) {
    name = volumeMatch.group(1)!;
  }
  final dot = name.lastIndexOf('.');
  if (dot > 0) {
    final ext = name.substring(dot + 1).toLowerCase();
    const singleExtensions = <String>{
      'zip',
      '7z',
      'tar',
      'gz',
      'bz2',
      'xz',
      'rar',
      'zst',
      'zstd',
      'tzst',
      'tgz',
      'tbz2',
      'txz',
    };
    if (singleExtensions.contains(ext)) {
      name = name.substring(0, dot);
    }
  }
  final trimmed = name.trim();
  return trimmed.isEmpty ? 'extracted' : trimmed;
}

Future<JobOutcome> _archiveExtract(
  JobRunContext context,
  ArchiveEngine engine,
) async {
  context.cancel.throwIfCancelled();
  final source = await _requireSourceFile(context);
  final bytesIn = await source.length();
  if (!engine.isInstalled) {
    throw const EngineException(
      'Архивный движок 7-Zip CLI недоступен: 7z.exe/7z.dll не найдены '
      '(scripts/fetch_engines.ps1).',
    );
  }
  final password = context.stringOption('password');
  final outputDir = context.stringOption('outputDir');
  final stagingDir = Directory(
    context.workspace.resolveInside(context.workspace.workDir, 'extracted'),
  );
  await stagingDir.create(recursive: true);
  context.log(
    'info',
    'Распаковка архива: ${p.basename(source.path)}'
        '${password != null ? ' (с паролем)' : ''}',
  );
  context.progress(0.05, stage: 'Распаковка архива');
  final List<String> extracted;
  try {
    extracted = await engine.extract(
      source,
      stagingDir,
      password: password,
      overwrite: true,
      cancel: context.cancel,
      onProgress: (fraction, stage) => _mapEngineProgress(
        context,
        fraction,
        stage,
        start: 0.1,
        end: 0.85,
        fallbackStage: 'Распаковка архива',
      ),
    );
  } on ArchiveException catch (error) {
    throw EngineException(error.message, cause: error);
  }
  context.cancel.throwIfCancelled();
  final targetDir = outputDir != null && outputDir.isNotEmpty
      ? Directory(outputDir).absolute.path
      : p.join(p.dirname(source.absolute.path), _archiveBaseName(source.path));
  final stagingRoot = p.normalize(p.absolute(stagingDir.path));
  final outputs = <String>[];
  final total = extracted.length;
  for (var i = 0; i < extracted.length; i++) {
    context.cancel.throwIfCancelled();
    final rawPath = extracted[i];
    final fileAbs = p.normalize(p.absolute(rawPath));
    if (!_isInsideDir(stagingRoot, fileAbs)) {
      throw EngineException(
        'Распакованный файл вне рабочего каталога: ${p.basename(rawPath)}',
      );
    }
    final type = await FileSystemEntity.type(fileAbs, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      throw EngineException(
        'Распакованный файл не найден: ${p.basename(rawPath)}',
      );
    }
    if (type != FileSystemEntityType.file) {
      throw EngineException(
        'Распакованный элемент не является обычным файлом: '
        '${p.basename(rawPath)}',
      );
    }
    final relative = p.relative(fileAbs, from: stagingRoot);
    if (relative.isEmpty ||
        relative == '.' ||
        p.split(relative).contains('..')) {
      throw EngineException(
        'Некорректный относительный путь распаковки: ${p.basename(rawPath)}',
      );
    }
    final rawTarget = p.join(targetDir, relative);
    final targetPath = _uniquePath(
      p.dirname(rawTarget),
      p.basenameWithoutExtension(rawTarget),
      p.extension(rawTarget),
    );
    context.progress(
      0.86 + (total == 0 ? 0 : 0.12 * ((i + 1) / total)),
      stage: 'Сохранение ${i + 1}/$total',
    );
    outputs.add(
      await _commitResult(
        context,
        staged: File(fileAbs),
        targetPath: targetPath,
      ),
    );
  }
  if (outputs.isEmpty) {
    context.log('info', 'Архив пуст: файлов не извлечено');
  } else {
    context.log('info', 'Распаковано файлов: ${outputs.length}');
  }
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await _totalBytes(outputs);
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'files': outputs.length,
      'archive': p.basename(source.path),
    },
  );
}
