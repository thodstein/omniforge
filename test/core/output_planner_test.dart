import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/io/output_planner.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory sandbox;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_planner_test_');
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  test('планирует результат рядом с исходником с суффиксом', () {
    final source = p.join(sandbox.path, 'photo.jpg');
    final target = planOutputPath(
      sourcePath: source,
      extension: 'png',
      suffix: '_processed',
    );
    expect(target, p.join(sandbox.path, 'photo_processed.png'));
    expect(target, isNot(source));
  });

  test('никогда не перезаписывает исходный файл даже при совпадении имени', () {
    final source = p.join(sandbox.path, 'photo_clean.jpg');
    final target = planOutputPath(
      sourcePath: source,
      extension: '.jpg',
      suffix: '_clean',
    );
    expect(p.normalize(target), isNot(p.normalize(source)));
  });

  test('добавляет счётчик при существующем целевом файле', () {
    final source = p.join(sandbox.path, 'photo.png');
    File(p.join(sandbox.path, 'photo_resized.png')).writeAsStringSync('1');
    File(p.join(sandbox.path, 'photo_resized_2.png')).writeAsStringSync('2');
    final target = planOutputPath(
      sourcePath: source,
      extension: '.png',
      suffix: '_resized',
    );
    expect(target, p.join(sandbox.path, 'photo_resized_3.png'));
  });

  test('использует outputDir и сохраняет расширение без точки', () {
    final outDir = p.join(sandbox.path, 'out');
    final target = planOutputPath(
      sourcePath: p.join(sandbox.path, 'in', 'scan.jpeg'),
      outputDir: outDir,
      extension: 'webp',
      suffix: '_compressed',
    );
    expect(
      target,
      p.join(Directory(outDir).absolute.path, 'scan_compressed.webp'),
    );
  });

  test('overwrite=true возвращает напрямую выбранное имя (но не исходник)', () {
    final source = p.join(sandbox.path, 'scan.jpg');
    File(p.join(sandbox.path, 'scan_clean.jpg')).writeAsStringSync('old');
    final target = planOutputPath(
      sourcePath: source,
      extension: 'jpg',
      suffix: '_clean',
      overwrite: true,
    );
    expect(target, p.join(sandbox.path, 'scan_clean.jpg'));
  });
}
