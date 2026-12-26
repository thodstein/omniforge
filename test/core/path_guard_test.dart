import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/security/path_guard.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory sandbox;
  late Directory allowed;
  late Directory outside;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_guard_test_');
    allowed = Directory(p.join(sandbox.path, 'allowed'))
      ..createSync(recursive: true);
    outside = Directory(p.join(sandbox.path, 'outside'))
      ..createSync(recursive: true);
    File(p.join(allowed.path, 'doc.txt')).writeAsStringSync('ok');
    File(p.join(outside.path, 'secret.txt')).writeAsStringSync('secret');
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  group('PathGuard', () {
    test('пропускает пути внутри разрешённого каталога', () {
      final guard = PathGuard(<String>[allowed.path]);
      final inside = p.join(allowed.path, 'doc.txt');
      expect(guard.validate(inside), p.normalize(inside));
      final nestedNew = p.join(allowed.path, 'sub', 'new-file.pdf');
      expect(guard.validate(nestedNew), p.normalize(nestedNew));
      expect(guard.validate(allowed.path), p.normalize(allowed.path));
    });

    test('отклоняет выход за пределы через ..', () {
      final guard = PathGuard(<String>[allowed.path]);
      expect(
        () =>
            guard.validate(p.join(allowed.path, '..', 'outside', 'secret.txt')),
        throwsA(isA<PathNotAllowedException>()),
      );
      expect(
        () => guard.validate(
          '${allowed.path}${Platform.pathSeparator}..${Platform.pathSeparator}outside${Platform.pathSeparator}secret.txt',
        ),
        throwsA(isA<PathNotAllowedException>()),
      );
    });

    test('отклоняет чужой каталог и соседний с общим префиксом', () {
      final guard = PathGuard(<String>[allowed.path]);
      expect(
        () => guard.validate(p.join(outside.path, 'secret.txt')),
        throwsA(isA<PathNotAllowedException>()),
      );
      final siblingPrefix = '${allowed.path}2';
      Directory(siblingPrefix).createSync();
      expect(
        () => guard.validate(p.join(siblingPrefix, 'x.txt')),
        throwsA(isA<PathNotAllowedException>()),
      );
    });

    test('отклоняет пустой путь, нулевой байт и пустой allowlist', () {
      final guard = PathGuard(<String>[allowed.path]);
      expect(() => guard.validate(''), throwsA(isA<PathNotAllowedException>()));
      expect(
        () => guard.validate('   '),
        throwsA(isA<PathNotAllowedException>()),
      );
      expect(
        () => guard.validate('${allowed.path}\u0000x'),
        throwsA(isA<PathNotAllowedException>()),
      );
      final empty = PathGuard(const <String>[]);
      expect(
        () => empty.validate(p.join(allowed.path, 'doc.txt')),
        throwsA(isA<PathNotAllowedException>()),
      );
    });

    test('поддерживает несколько корней', () {
      final guard = PathGuard(<String>[allowed.path, outside.path]);
      expect(
        guard.validate(p.join(outside.path, 'secret.txt')),
        p.normalize(p.join(outside.path, 'secret.txt')),
      );
      expect(guard.allowedRoots, hasLength(2));
    });

    test('isInside корректно сравнивает канонические пути', () {
      expect(
        PathGuard.isInside(allowed.path, p.join(allowed.path, 'doc.txt')),
        isTrue,
      );
      expect(PathGuard.isInside(allowed.path, allowed.path), isTrue);
      expect(
        PathGuard.isInside(allowed.path, p.join(outside.path, 'secret.txt')),
        isFalse,
      );
    });
  });
}
