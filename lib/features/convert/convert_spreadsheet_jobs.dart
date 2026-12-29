part of 'convert_jobs.dart';

/* ----------------------------------------------------- spreadsheet jobs */

Future<File> _asXlsxInput(
  JobRunContext context,
  File source,
  String slot,
) async {
  final ext = p.extension(source.path).toLowerCase();
  if (ext == '.xlsx') return source;
  if (ext != '.csv' && ext != '.tsv') {
    throw EngineException(
      'Формат «${ext.isEmpty ? p.basename(source.path) : ext}» не '
      'поддерживается: ожидается XLSX, CSV или TSV.',
    );
  }
  try {
    final bytes = await source.readAsBytes();
    final converted = await OffloadTasks.structuredConvert(
      context.offload,
      bytes: bytes,
      from: StructuredFormat.fromExtension(ext),
      to: StructuredFormat.xlsx,
      cancel: context.cancel,
    );
    final dir = Directory(
      context.workspace.resolveInside(
        context.workspace.workDir,
        'spreadsheet_inputs',
      ),
    );
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, '$slot.xlsx'));
    await file.writeAsBytes(converted, flush: true);
    return file;
  } on StructuredDataException catch (error) {
    throw EngineException(
      'Не удалось прочитать таблицу ${p.basename(source.path)}: '
      '${error.message}',
      cause: error,
    );
  } on FileSystemException catch (error) {
    throw EngineException(
      'Не удалось подготовить таблицу ${p.basename(source.path)}: '
      '${error.message}',
      cause: error,
    );
  }
}

Future<List<int>> _readXlsxBytesForOffload(File file) async {
  try {
    return await file.readAsBytes();
  } on FileSystemException catch (error) {
    throw SpreadsheetException(
      'Не удалось прочитать файл XLSX «${file.path}»: ${error.message}',
      cause: error,
    );
  }
}

Future<JobOutcome> _spreadsheetDiff(JobRunContext context) async {
  context.cancel.throwIfCancelled();
  final left = await _requireNamedFile(
    context.stringOption('left'),
    'левый файл таблицы (left)',
  );
  final right = await _requireNamedFile(
    context.stringOption('right'),
    'правый файл таблицы (right)',
  );
  final outputDir = context.stringOption('outputDir');
  final bytesIn = await left.length() + await right.length();
  context.log(
    'info',
    'Сравнение таблиц: ${p.basename(left.path)} ↔ ${p.basename(right.path)}',
  );
  context.progress(0.1, stage: 'Сравнение таблиц');
  final XlsxDiffResult diff;
  try {
    final leftXlsx = await _asXlsxInput(context, left, 'left');
    final rightXlsx = await _asXlsxInput(context, right, 'right');
    context.cancel.throwIfCancelled();
    final leftBytes = await _readXlsxBytesForOffload(leftXlsx);
    final rightBytes = await _readXlsxBytesForOffload(rightXlsx);
    context.cancel.throwIfCancelled();
    diff = await OffloadTasks.xlsxDiff(
      context.offload,
      left: leftBytes,
      right: rightBytes,
      cancel: context.cancel,
    );
  } on SpreadsheetException catch (error) {
    throw EngineException(error.message, cause: error);
  }
  context.cancel.throwIfCancelled();
  context.progress(0.6, stage: 'Формирование отчётов');
  final xlsxBytes = diff.toXlsxBytes();
  final csvRows = diff
      .toCsvRows()
      .map(
        (row) =>
            row.map((cell) => cell?.toString() ?? '').toList(growable: false),
      )
      .toList(growable: false);
  final csvBytes = CsvWriter.write(csvRows);
  final xlsxStaged = await _stageBytes(context, 'diff.xlsx', xlsxBytes);
  final csvStaged = await _stageBytes(context, 'diff.csv', csvBytes);
  final xlsxTarget = planOutputPath(
    sourcePath: left.path,
    outputDir: outputDir,
    extension: '.xlsx',
    suffix: '_diff',
  );
  final csvTarget = planOutputPath(
    sourcePath: left.path,
    outputDir: outputDir,
    extension: '.csv',
    suffix: '_diff',
  );
  context.progress(0.8, stage: 'Сохранение результата');
  final outputs = <String>[
    await _commitResult(context, staged: xlsxStaged, targetPath: xlsxTarget),
    await _commitResult(context, staged: csvStaged, targetPath: csvTarget),
  ];
  final changedSheets = diff.sheets
      .where((sheet) => sheet.hasChanges)
      .toList(growable: false);
  context.log(
    'info',
    'XLSX-сравнение завершено: листов ${diff.sheets.length}, '
        'изменённых ${changedSheets.length}, изменений ${diff.totalChanges}',
  );
  for (final sheet in changedSheets) {
    context.log(
      'info',
      'Лист «${sheet.sheetName}»: ${sheet.statusLabel}, '
          'изменений ${sheet.changes.length}',
    );
  }
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await _totalBytes(outputs);
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'total_changes': diff.totalChanges,
      'has_changes': diff.hasChanges,
      'sheets': diff.sheets
          .map((sheet) => sheet.sheetName)
          .toList(growable: false),
      'sheet_count': diff.sheets.length,
    },
  );
}

Future<JobOutcome> _spreadsheetMerge(JobRunContext context) async {
  context.cancel.throwIfCancelled();
  final paths = _stringList(context.input['inputs']);
  if (paths.length < 2) {
    throw const EngineException(
      'Для объединения XLSX нужно не менее двух файлов (inputs).',
    );
  }
  final files = <File>[];
  var bytesIn = 0;
  for (final path in paths) {
    final file = await _requireFilePath(path, 'файл XLSX для объединения');
    files.add(file);
    bytesIn += await file.length();
  }
  final baseRaw = context.stringOption('base');
  File? baseFile;
  if (baseRaw != null) {
    baseFile = await _requireFilePath(baseRaw, 'базовый файл XLSX (base)');
    bytesIn += await baseFile.length();
  }
  final strategyRaw = context.stringOption('strategy') ?? 'appendRows';
  final XlsxMergeStrategy strategy = switch (strategyRaw.toLowerCase()) {
    'appendrows' || 'append_rows' || 'append' => XlsxMergeStrategy.appendRows,
    'separatesheets' ||
    'separate_sheets' ||
    'separate' => XlsxMergeStrategy.separateSheets,
    'replace' => XlsxMergeStrategy.replace,
    _ => throw EngineException(
      'Неизвестная стратегия объединения XLSX «$strategyRaw» '
      '(допустимо: appendRows, separateSheets, replace).',
    ),
  };
  final outputDir = context.stringOption('outputDir');
  context.log(
    'info',
    'Объединение таблиц: файлов ${files.length}'
        '${baseFile != null ? ', с базовой таблицей' : ''}, '
        'стратегия ${strategy.name}',
  );
  context.progress(0.1, stage: 'Чтение и объединение таблиц');
  final XlsxMergeResult result;
  try {
    final xlsxInputs = <File>[];
    for (var i = 0; i < files.length; i++) {
      xlsxInputs.add(await _asXlsxInput(context, files[i], 'input_$i'));
    }
    final baseXlsx = baseFile == null
        ? null
        : await _asXlsxInput(context, baseFile, 'base');
    context.cancel.throwIfCancelled();
    final inputBytes = <List<int>>[
      for (final file in xlsxInputs) await _readXlsxBytesForOffload(file),
    ];
    final baseBytes = baseXlsx == null
        ? null
        : await _readXlsxBytesForOffload(baseXlsx);
    context.cancel.throwIfCancelled();
    result = await OffloadTasks.xlsxMerge(
      context.offload,
      inputs: inputBytes,
      base: baseBytes,
      strategy: strategy,
      cancel: context.cancel,
    );
  } on SpreadsheetException catch (error) {
    throw EngineException(error.message, cause: error);
  }
  context.cancel.throwIfCancelled();
  context.progress(0.65, stage: 'Сохранение результата');
  final staged = await _stageBytes(
    context,
    'merged.xlsx',
    result.toXlsxBytes(),
  );
  final targetPath = planOutputPath(
    sourcePath: files.first.path,
    outputDir: outputDir,
    extension: '.xlsx',
    suffix: '_merged',
  );
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  for (final warning in result.warnings) {
    context.log('warn', warning);
  }
  context.log(
    'info',
    'Объединено листов: ${result.sheets.length}, '
        'строк: ${result.rowCount}, предупреждений: ${result.warnings.length}',
  );
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await File(committed).length();
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'sheets': result.sheets.length,
      'rows': result.rowCount,
      'warnings': result.warnings.length,
      'strategy': strategy.name,
    },
  );
}

Future<JobOutcome> _spreadsheetMailMerge(JobRunContext context) async {
  context.cancel.throwIfCancelled();
  final template = await _requireNamedFile(
    context.stringOption('template'),
    'шаблон DOCX (template)',
  );
  final data = await _requireNamedFile(
    context.stringOption('data'),
    'файл данных XLSX (data)',
  );
  final bytesIn = await template.length() + await data.length();
  final outputDir = context.stringOption('outputDir');
  final fileNameTemplate = context.stringOption('fileNameTemplate');
  final sheetName = context.stringOption('sheetName');
  final stagingDir = Directory(
    context.workspace.resolveInside(context.workspace.workDir, 'mailmerge'),
  );
  await stagingDir.create(recursive: true);
  context.log(
    'info',
    'Mail Merge: шаблон ${p.basename(template.path)}, '
        'данные ${p.basename(data.path)}',
  );
  context.progress(0.05, stage: 'Генерация документов Mail Merge');
  final MailMergeResult result;
  try {
    result = await MailMerge.run(
      templateDocx: template,
      dataXlsx: data,
      outputDir: stagingDir,
      fileNameTemplate: fileNameTemplate,
      sheetName: sheetName,
      overwrite: false,
    );
  } on SpreadsheetException catch (error) {
    throw EngineException(error.message, cause: error);
  }
  context.cancel.throwIfCancelled();
  final targetDir = outputDir != null && outputDir.isNotEmpty
      ? Directory(outputDir).absolute.path
      : p.join(
          p.dirname(template.absolute.path),
          '${p.basenameWithoutExtension(template.path)}_mailmerge',
        );
  try {
    await Directory(targetDir).create(recursive: true);
  } on FileSystemException catch (error) {
    throw EngineException(
      'Не удалось создать каталог результатов Mail Merge «$targetDir»: '
      '${error.message}',
      cause: error,
    );
  }
  final files = result.files;
  final outputs = <String>[];
  for (var i = 0; i < files.length; i++) {
    context.cancel.throwIfCancelled();
    final file = files[i];
    await _ensureFileExists(file, 'документ Mail Merge');
    final name = p.basename(file.path);
    final targetPath = _uniquePath(
      targetDir,
      p.basenameWithoutExtension(name),
      p.extension(name),
    );
    context.progress(
      0.15 + 0.8 * ((i + 1) / (files.isEmpty ? 1 : files.length)),
      stage: 'Сохранение ${i + 1}/${files.length}',
    );
    outputs.add(
      await _commitResult(context, staged: file, targetPath: targetPath),
    );
  }
  for (final warning in result.warnings) {
    context.log('warn', warning);
  }
  context.log(
    'info',
    'Mail Merge завершён: документов ${outputs.length}, '
        'строк данных ${result.rowCount}, предупреждений ${result.warnings.length}',
  );
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await _totalBytes(outputs);
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'rows': result.rowCount,
      'files': outputs.length,
      'warnings': result.warnings.length,
    },
  );
}
