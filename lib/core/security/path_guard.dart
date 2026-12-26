import 'dart:io';

import 'package:path/path.dart' as p;

import '../error/app_exception.dart';

/// Защита от path traversal: каноникализирует пути и проверяет, что они
/// находятся внутри разрешённых каталогов (allowlist).
///
/// Используется в интеграционном слое (REST/CLI/Intent) и при сохранении
/// результатов, чтобы внешний запрос не мог прочитать/записать файл вне
/// выбранных пользователем директорий.
class PathGuard {
  PathGuard(Iterable<String> allowedRoots)
    : allowedRoots = List<String>.unmodifiable(
        allowedRoots
            .map((root) => _canonicalize(root))
            .where((root) => root.isNotEmpty),
      );

  /// Каноникализированные абсолютные пути разрешённых корней.
  final List<String> allowedRoots;

  bool get hasRoots => allowedRoots.isNotEmpty;

  /// Проверяет [path] на вхождение в allowlist и возвращает канонический путь.
  ///
  /// Бросает [PathNotAllowedException], если путь пуст, содержит нулевой
  /// символ, выходит за пределы разрешённых каталогов или (для
  /// несуществующего пути) его каталог не удаётся разрешить.
  String validate(String path) {
    if (path.trim().isEmpty) {
      throw const PathNotAllowedException('Путь не указан.');
    }
    if (path.contains('\u0000')) {
      throw const PathNotAllowedException(
        'Путь содержит недопустимые символы.',
      );
    }
    if (allowedRoots.isEmpty) {
      throw const PathNotAllowedException(
        'Каталоги для доступа не настроены (allowlist пуст).',
      );
    }
    final canonical = _canonicalize(path);
    if (canonical.isEmpty) {
      throw PathNotAllowedException('Некорректный путь: $path');
    }
    final allowed = allowedRoots.any(
      (root) => p.equals(root, canonical) || p.isWithin(root, canonical),
    );
    if (!allowed) {
      throw PathNotAllowedException(
        'Доступ к пути запрещён (вне разрешённых каталогов): $path',
      );
    }
    return canonical;
  }

  /// Проверяет, что [child] находится внутри [parent] (оба каноникализируются).
  static bool isInside(String parent, String child) {
    final root = _canonicalize(parent);
    final target = _canonicalize(child);
    if (root.isEmpty || target.isEmpty) return false;
    return p.equals(root, target) || p.isWithin(root, target);
  }

  /// Каноникализирует путь: раскрывает символические ссылки у существующей
  /// части пути и нормализует `..`/`.`.
  static String _canonicalize(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    var absolute = p.normalize(p.absolute(trimmed));
    try {
      final type = FileSystemEntity.typeSync(absolute, followLinks: false);
      if (type != FileSystemEntityType.notFound) {
        final resolved = File(absolute).resolveSymbolicLinksSync();
        return p.normalize(resolved);
      }
      // Путь ещё не существует: раскрываем ближайшего существующего предка.
      final missing = <String>[];
      var current = absolute;
      while (true) {
        final parent = p.dirname(current);
        if (parent == current) break;
        missing.add(p.basename(current));
        current = parent;
        if (FileSystemEntity.typeSync(current, followLinks: false) !=
            FileSystemEntityType.notFound) {
          break;
        }
      }
      var resolved = current;
      try {
        resolved = Directory(current).resolveSymbolicLinksSync();
      } on FileSystemException {
        resolved = current;
      }
      final rebuilt = p.normalize(
        p.joinAll(<String>[resolved, ...missing.reversed]),
      );
      absolute = rebuilt;
    } on FileSystemException {
      // Оставляем нормализованный абсолютный путь.
    }
    return absolute;
  }
}
