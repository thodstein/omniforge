import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/logging/app_logger.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory sandbox;

  setUp(() async {
    AppLogger.resetFileLoggingForTests();
    AppLogger.clear();
    sandbox = await Directory.systemTemp.createTemp('omniforge_logger_rot_');
  });

  tearDown(() async {
    AppLogger.resetFileLoggingForTests();
    AppLogger.clear();
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  test('константы ротации: 5 файлов по 10 МиБ', () {
    expect(AppLogger.defaultMaxFileCount, 5);
    expect(AppLogger.defaultMaxFileBytes, 10 * 1024 * 1024);
  });

  test('пишет журнал и циклически ротирует файлы без превышения лимитов', () {
    final dir = Directory(p.join(sandbox.path, 'logs'));
    // ~120 байт на запись; лимит 420 байт → 3 записи на файл.
    AppLogger.configureFileLogging(dir, maxFileBytes: 420, maxFileCount: 3);
    final marker = String.fromCharCodes(List<int>.filled(80, 0x41));
    for (var i = 0; i < 10; i++) {
      AppLogger.info('test', 'msg-$i-$marker');
    }
    final files = dir
        .listSync()
        .whereType<File>()
        .map((file) => p.basename(file.path))
        .toSet();
    expect(files, <String>{'app.log', 'app.1.log', 'app.2.log'});
    expect(files.contains('app.3.log'), isFalse);
    for (final name in files) {
      final size = File(p.join(dir.path, name)).lengthSync();
      expect(size, lessThanOrEqualTo(420), reason: name);
    }
    final active = File(p.join(dir.path, 'app.log')).readAsStringSync();
    expect(active, contains('msg-9-'));
    final combined = files
        .map((name) => File(p.join(dir.path, name)).readAsStringSync())
        .join();
    expect(combined, contains('msg-9-'));
    expect(combined, isNot(contains('msg-0-')));
    expect(AppLogger.recent, hasLength(10));
  });

  test('повторная настройка перенаправляет журнал в новый каталог', () {
    final first = Directory(p.join(sandbox.path, 'first'));
    final second = Directory(p.join(sandbox.path, 'second'));
    AppLogger.configureFileLogging(first, maxFileBytes: 4096, maxFileCount: 2);
    AppLogger.info('test', 'first-entry');
    AppLogger.configureFileLogging(second, maxFileBytes: 4096, maxFileCount: 2);
    AppLogger.warn('test', 'second-entry');
    expect(
      File(p.join(first.path, 'app.log')).readAsStringSync(),
      contains('first-entry'),
    );
    final secondText = File(p.join(second.path, 'app.log')).readAsStringSync();
    expect(secondText, contains('second-entry'));
    expect(secondText, isNot(contains('first-entry')));
  });

  test('ошибка файловой системы не ломает логирование в память', () {
    // Родитель — файл, поэтому создать каталог журнала нельзя.
    final blocker = File(p.join(sandbox.path, 'blocker'))
      ..writeAsStringSync('x');
    AppLogger.configureFileLogging(Directory(p.join(blocker.path, 'logs')));
    AppLogger.error('test', 'important', error: StateError('boom'));
    expect(AppLogger.recent.single.message, contains('important'));
  });
}
