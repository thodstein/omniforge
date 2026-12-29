import 'dart:io';

import '../../core/error/app_exception.dart';
import '../../core/process/cancellation.dart';
import '../base_engine.dart';

/// Поддерживаемые форматы архивов (7-Zip CLI 26.06, `7z.exe` + `7z.dll`).
///
/// RAR (RAR4/RAR5) и ZSTD поддерживаются только на чтение (список, проверка
/// целостности, распаковка): официальный 7-Zip 26.06 умеет распаковывать эти
/// форматы, но не создаёт их. Попытка создания отклоняется
/// [ArchiveException] с понятным сообщением.
enum ArchiveFormat { zip, sevenZip, tar, gzip, bzip2, xz, rar, zstd }

extension ArchiveFormatInfo on ArchiveFormat {
  /// Имя типа для `7z -t<type>`.
  String get cliType {
    switch (this) {
      case ArchiveFormat.zip:
        return 'zip';
      case ArchiveFormat.sevenZip:
        return '7z';
      case ArchiveFormat.tar:
        return 'tar';
      case ArchiveFormat.gzip:
        return 'gzip';
      case ArchiveFormat.bzip2:
        return 'bzip2';
      case ArchiveFormat.xz:
        return 'xz';
      case ArchiveFormat.rar:
        return 'rar';
      case ArchiveFormat.zstd:
        return 'zstd';
    }
  }

  /// Основное расширение формата с точкой.
  String get extension {
    switch (this) {
      case ArchiveFormat.zip:
        return '.zip';
      case ArchiveFormat.sevenZip:
        return '.7z';
      case ArchiveFormat.tar:
        return '.tar';
      case ArchiveFormat.gzip:
        return '.gz';
      case ArchiveFormat.bzip2:
        return '.bz2';
      case ArchiveFormat.xz:
        return '.xz';
      case ArchiveFormat.rar:
        return '.rar';
      case ArchiveFormat.zstd:
        return '.zst';
    }
  }

  String get displayName {
    switch (this) {
      case ArchiveFormat.zip:
        return 'ZIP';
      case ArchiveFormat.sevenZip:
        return '7Z';
      case ArchiveFormat.tar:
        return 'TAR';
      case ArchiveFormat.gzip:
        return 'GZIP';
      case ArchiveFormat.bzip2:
        return 'BZIP2';
      case ArchiveFormat.xz:
        return 'XZ';
      case ArchiveFormat.rar:
        return 'RAR';
      case ArchiveFormat.zstd:
        return 'ZSTD';
    }
  }

  /// Поддерживается ли создание архива этим форматом.
  ///
  /// Официальный 7-Zip 26.06 читает RAR и ZSTD, но не умеет их создавать.
  bool get supportsCreate =>
      this != ArchiveFormat.rar && this != ArchiveFormat.zstd;

  /// GZIP/BZIP2/XZ/ZSTD сжимают только один файл (не каталог и не несколько
  /// входов).
  bool get supportsSingleFileOnly =>
      this == ArchiveFormat.gzip ||
      this == ArchiveFormat.bzip2 ||
      this == ArchiveFormat.xz ||
      this == ArchiveFormat.zstd;

  /// Многотомные архивы (`-v<size>b`) поддерживаются для ZIP и 7Z.
  bool get supportsSplitVolumes =>
      this == ArchiveFormat.zip || this == ArchiveFormat.sevenZip;
}

/// Понятное сообщение об отказе создания формата, доступного только на чтение.
String archiveReadOnlyCreateMessage(ArchiveFormat format) {
  switch (format) {
    case ArchiveFormat.rar:
      return 'Создание RAR-архивов не поддерживается: 7-Zip работает с RAR '
          'только на чтение (список, проверка целостности и распаковка).';
    case ArchiveFormat.zstd:
      return 'Создание архивов ZSTD не поддерживается установленным 7-Zip: '
          'ZSTD поддерживается только на чтение (список, проверка целостности '
          'и распаковка).';
    default:
      return 'Формат ${format.displayName} не поддерживает создание архивов.';
  }
}

/// Определяет формат по строке из опций/`options['format']`.
ArchiveFormat? archiveFormatFromCliType(String raw) {
  switch (raw.trim().toLowerCase()) {
    case 'zip':
      return ArchiveFormat.zip;
    case '7z':
    case '7zip':
    case 'sevenzip':
    case 'seven_zip':
    case 'seven-zip':
      return ArchiveFormat.sevenZip;
    case 'tar':
      return ArchiveFormat.tar;
    case 'gzip':
    case 'gz':
      return ArchiveFormat.gzip;
    case 'bzip2':
    case 'bz2':
      return ArchiveFormat.bzip2;
    case 'xz':
      return ArchiveFormat.xz;
    case 'rar':
    case 'rar5':
      return ArchiveFormat.rar;
    case 'zstd':
    case 'zst':
      return ArchiveFormat.zstd;
    default:
      return null;
  }
}

/// Определяет формат архива по расширению пути (`zip`, `7z`, `tar`, `gz`/`tgz`,
/// `bz2`/`tbz2`, `xz`/`txz`, `rar`, `zst`/`zstd`/`tzst`). Возвращает `null`,
/// если расширение неизвестно.
ArchiveFormat? archiveFormatFromPath(String path) {
  final lower = path.trim().toLowerCase();
  if (lower.isEmpty) return null;
  if (lower.endsWith('.tar.gz') || lower.endsWith('.tgz')) {
    return ArchiveFormat.gzip;
  }
  if (lower.endsWith('.tar.bz2') || lower.endsWith('.tbz2')) {
    return ArchiveFormat.bzip2;
  }
  if (lower.endsWith('.tar.xz') || lower.endsWith('.txz')) {
    return ArchiveFormat.xz;
  }
  if (lower.endsWith('.tar.zst') ||
      lower.endsWith('.tar.zstd') ||
      lower.endsWith('.tzst')) {
    return ArchiveFormat.zstd;
  }
  if (lower.endsWith('.zip')) return ArchiveFormat.zip;
  if (lower.endsWith('.7z')) return ArchiveFormat.sevenZip;
  if (lower.endsWith('.tar')) return ArchiveFormat.tar;
  if (lower.endsWith('.gz')) return ArchiveFormat.gzip;
  if (lower.endsWith('.bz2')) return ArchiveFormat.bzip2;
  if (lower.endsWith('.xz')) return ArchiveFormat.xz;
  if (lower.endsWith('.rar')) return ArchiveFormat.rar;
  if (lower.endsWith('.zst') || lower.endsWith('.zstd')) {
    return ArchiveFormat.zstd;
  }
  return null;
}

/// Путь с расширением ZSTD (`.zst`, `.zstd`, `.tzst`, `.tar.zst`).
bool isZstdArchivePath(String path) {
  final lower = path.trim().toLowerCase();
  return lower.endsWith('.zst') ||
      lower.endsWith('.zstd') ||
      lower.endsWith('.tzst');
}

/// Ошибка архивного движка.
class ArchiveException extends EngineException {
  const ArchiveException(super.message, {super.cause, super.exitCode});
}

/// Архив повреждён, усечён или не является архивом.
class ArchiveCorruptedException extends ArchiveException {
  const ArchiveCorruptedException(super.message, {super.cause, super.exitCode});
}

/// Неверный пароль либо архив защищён паролем.
class ArchivePasswordException extends ArchiveException {
  const ArchivePasswordException(super.message, {super.cause, super.exitCode});
}

/// Небезопасный путь в архиве (path traversal, абсолютный путь, ссылка).
class ArchivePathException extends ArchiveException {
  const ArchivePathException(super.message, {super.cause});
}

/// Описание записи архива (файл или каталог).
class ArchiveEntryInfo {
  const ArchiveEntryInfo({
    required this.path,
    this.isDirectory = false,
    this.size = 0,
    this.packedSize,
    this.encrypted = false,
    this.isSymlink = false,
    this.attributes,
    this.method,
    this.modified,
    this.crc,
  });

  /// Нормализованный путь внутри архива (разделители — `/`).
  final String path;
  final bool isDirectory;

  /// Распакованный размер в байтах (для каталога — 0).
  final int size;

  /// Упакованный размер (может отсутствовать в solid-архивах).
  final int? packedSize;
  final bool encrypted;
  final bool isSymlink;

  /// Строка атрибутов 7-Zip (`D....`, `....A`, ...).
  final String? attributes;

  /// Метод сжатия/шифрования из `7z l -slt` (`LZMA:16 7zAES:19`, `AES-256 Deflate`, ...).
  final String? method;
  final DateTime? modified;
  final String? crc;

  bool get isFile => !isDirectory;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'is_directory': isDirectory,
    'size': size,
    if (packedSize != null) 'packed_size': packedSize,
    'encrypted': encrypted,
    'is_symlink': isSymlink,
    if (attributes != null) 'attributes': attributes,
    if (method != null) 'method': method,
    if (modified != null) 'modified': modified!.toIso8601String(),
    if (crc != null) 'crc': crc,
  };

  @override
  String toString() =>
      'ArchiveEntryInfo($path, dir: $isDirectory, size: $size, '
      'encrypted: $encrypted)';
}

/// Результат чтения списка архива (заголовок + записи).
class ArchiveListResult {
  const ArchiveListResult({
    required this.entries,
    this.formatType,
    this.physicalSize,
    this.method,
    this.solid = false,
    this.archivePath,
  });

  final List<ArchiveEntryInfo> entries;

  /// Тип архива из заголовка `7z l -slt` (`7z`, `zip`, `tar`, `gzip`, `Rar5`, `zstd`, ...).
  final String? formatType;
  final int? physicalSize;
  final String? method;
  final bool solid;
  final String? archivePath;

  int get fileCount => entries.where((entry) => entry.isFile).length;
  int get directoryCount => entries.where((entry) => entry.isDirectory).length;
  int get totalSize => entries.fold<int>(
    0,
    (sum, entry) => sum + (entry.isDirectory ? 0 : entry.size),
  );
  bool get hasEncryptedEntries => entries.any((entry) => entry.encrypted);

  Map<String, Object?> toJson() => <String, Object?>{
    if (formatType != null) 'format': formatType,
    if (physicalSize != null) 'physical_size': physicalSize,
    if (method != null) 'method': method,
    'solid': solid,
    'count': entries.length,
    'entries': entries.map((entry) => entry.toJson()).toList(growable: false),
  };
}

/// Параметры создания архива.
class ArchiveCreateOptions {
  const ArchiveCreateOptions({
    this.format = ArchiveFormat.sevenZip,
    this.compressionLevel = 5,
    this.password,
    this.encryptHeaders = false,
    this.splitVolumeBytes,
    this.overwrite = false,
  });

  final ArchiveFormat format;

  /// Уровень сжатия 1..9 (`-mx=<level>`).
  final int compressionLevel;

  /// Пароль (`-p<pwd>`); для ZIP включается AES-256 (`-mem=AES256`).
  final String? password;

  /// Шифрование заголовков 7Z (`-mhe=on`).
  final bool encryptHeaders;

  /// Размер тома в байтах (`-v<bytes>b`) для ZIP/7Z.
  final int? splitVolumeBytes;

  /// Перезаписывать существующий архив (по умолчанию запрещено).
  final bool overwrite;

  /// Проверяет параметры; бросает [ArchiveException] с русским сообщением.
  void validate() {
    if (!format.supportsCreate) {
      throw ArchiveException(archiveReadOnlyCreateMessage(format));
    }
    if (compressionLevel < 1 || compressionLevel > 9) {
      throw ArchiveException(
        'Уровень сжатия должен быть в диапазоне 1..9 '
        '(получено $compressionLevel).',
      );
    }
    if (password != null && password!.isEmpty) {
      throw const ArchiveException('Пароль не может быть пустой строкой.');
    }
    if (encryptHeaders) {
      if (password == null) {
        throw const ArchiveException(
          'Для шифрования заголовков (-mhe=on) требуется пароль.',
        );
      }
      if (format != ArchiveFormat.sevenZip) {
        throw ArchiveException(
          'Шифрование заголовков поддерживается только для формата 7Z '
          '(выбран ${format.displayName}).',
        );
      }
    }
    final volume = splitVolumeBytes;
    if (volume != null) {
      if (volume < 1024) {
        throw ArchiveException(
          'Размер тома должен быть не меньше 1024 байт (получено $volume).',
        );
      }
      if (!format.supportsSplitVolumes) {
        throw ArchiveException(
          'Многотомные архивы поддерживаются только для ZIP и 7Z '
          '(выбран ${format.displayName}).',
        );
      }
    }
  }
}

/// Результат создания архива (один файл либо список томов по порядку).
class ArchiveCreateResult {
  const ArchiveCreateResult({
    required this.files,
    required this.format,
    required this.volumeCount,
    required this.encrypted,
    required this.encryptHeaders,
  });

  final List<File> files;
  final ArchiveFormat format;
  final int volumeCount;
  final bool encrypted;
  final bool encryptHeaders;

  /// Первый (или единственный) файл архива.
  File get primary => files.first;
}

/// Контракт архивного движка.
///
/// Все операции читают исходные файлы только на чтение; создание и распаковка
/// пишут в явно указанные цели. Пути внутри архивов проверяются на path
/// traversal, абсолютные пути и символические ссылки.
abstract class ArchiveEngine implements ProcessingEngineAdapter {
  bool get isInstalled;

  /// Читает список архива с метаданными заголовка.
  Future<ArchiveListResult> listArchive(
    File archive, {
    String? password,
    CancellationToken? cancel,
  });

  /// Список записей архива (упрощённая форма [listArchive]).
  Future<List<ArchiveEntryInfo>> list(
    File archive, {
    String? password,
    CancellationToken? cancel,
  });

  /// Создаёт архив из файлов/каталогов.
  Future<ArchiveCreateResult> create(
    List<FileSystemEntity> inputs,
    File archive, {
    ArchiveCreateOptions options = const ArchiveCreateOptions(),
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  });

  /// Распаковывает весь архив или выбранные [entries] в [outputDir].
  ///
  /// Возвращает пути извлечённых файлов.
  Future<List<String>> extract(
    File archive,
    Directory outputDir, {
    List<String>? entries,
    String? password,
    bool overwrite = true,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  });

  /// Проверяет целостность архива (`7z t`).
  ///
  /// Возвращает `false` для повреждённого архива; неверный пароль
  /// ([ArchivePasswordException]) и отсутствие файла ([ArchiveException])
  /// приводят к исключению.
  Future<bool> test(
    File archive, {
    String? password,
    CancellationToken? cancel,
  });
}
