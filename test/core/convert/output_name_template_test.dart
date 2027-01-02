import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/convert/output_name_template.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('omniforge_tpl_test_');
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('sanitizeTemplateSegment: недопустимые и управляющие символы', () {
    expect(
      sanitizeTemplateSegment('a:b<c>d?e*f"g|h\\i/j'),
      'a_b_c_d_e_f_g_h_i_j',
    );
    expect(sanitizeTemplateSegment('имя\u0001\u0002\u007F'), 'имя');
    expect(sanitizeTemplateSegment('  хвост.. '), '  хвост');
    expect(sanitizeTemplateSegment('...'), '');
  });

  test('шаблон (p)(f) (24fps) кладёт результат рядом с исходником', () {
    final input = p.join(root.path, 'clips', 'clip.mp4');
    final result = planTemplateOutputPath(
      template: '(p)(f) (24fps)',
      inputPath: input,
      outputExtension: 'mp4',
    );
    expect(result, p.join(root.path, 'clips', 'clip (24fps).mp4'));
  });

  test('с outputDir используется только имя файла внутри каталога', () {
    final input = p.join(root.path, 'clips', 'clip.mp4');
    final outDir = p.join(root.path, 'out');
    Directory(outDir).createSync(recursive: true);
    final result = planTemplateOutputPath(
      template: '(p)(f) (720p)',
      inputPath: input,
      outputExtension: 'mp4',
      outputDir: outDir,
    );
    expect(result, p.join(outDir, 'clip (720p).mp4'));
    expect(p.isWithin(outDir, result), isTrue);
  });

  test('уникальность: _2, _3 и защита исходного файла от перезаписи', () {
    final input = p.join(root.path, 'doc.txt');
    File(input).writeAsStringSync('source');
    final outDir = p.join(root.path, 'out');
    Directory(outDir).createSync(recursive: true);
    final first = planTemplateOutputPath(
      template: '(f)',
      inputPath: input,
      outputExtension: 'pdf',
      outputDir: outDir,
    );
    expect(first, p.join(outDir, 'doc.pdf'));
    File(first).writeAsStringSync('one');
    final second = planTemplateOutputPath(
      template: '(f)',
      inputPath: input,
      outputExtension: 'pdf',
      outputDir: outDir,
    );
    expect(second, p.join(outDir, 'doc_2.pdf'));
    File(second).writeAsStringSync('two');
    final third = planTemplateOutputPath(
      template: '(f)',
      inputPath: input,
      outputExtension: 'pdf',
      outputDir: outDir,
    );
    expect(third, p.join(outDir, 'doc_3.pdf'));

    // Шаблон, совпадающий с исходником, не перезаписывает его.
    final same = planTemplateOutputPath(
      template: '(p)(f)',
      inputPath: input,
      outputExtension: 'txt',
    );
    expect(same, p.join(root.path, 'doc_2.txt'));
    expect(same, isNot(input));
  });

  test('номера (n:i)/(n:c) подставляются из параметров', () {
    final input = p.join(root.path, 'scan.pdf');
    final result = planTemplateOutputPath(
      template: '(p)(f) (n:i) of (n:c)',
      inputPath: input,
      outputExtension: 'png',
      numberIndex: 2,
      numberMax: 5,
    );
    expect(result, p.join(root.path, 'scan 2 of 5.png'));
    expect(
      () => planTemplateOutputPath(
        template: '(p)(f)',
        inputPath: input,
        outputExtension: 'png',
        numberIndex: 0,
      ),
      throwsA(isA<OutputTemplateException>()),
    );
  });

  test('запрет перехода .. в шаблоне (с outputDir и без)', () {
    final input = p.join(root.path, 'in', 'doc.txt');
    final outDir = p.join(root.path, 'out');
    for (final template in <String>[
      '../evil/(f)',
      r'..\evil\(f)',
      '(p)../x/(f)',
    ]) {
      expect(
        () => planTemplateOutputPath(
          template: template,
          inputPath: input,
          outputExtension: 'pdf',
        ),
        throwsA(isA<OutputTemplateException>()),
        reason: template,
      );
      expect(
        () => planTemplateOutputPath(
          template: template,
          inputPath: input,
          outputExtension: 'pdf',
          outputDir: outDir,
        ),
        throwsA(isA<OutputTemplateException>()),
        reason: 'outputDir: $template',
      );
    }
  });

  test('пустой шаблон и недопустимые символы имени', () {
    final input = p.join(root.path, 'in', 'doc.txt');
    expect(
      () => planTemplateOutputPath(
        template: '   ',
        inputPath: input,
        outputExtension: 'pdf',
      ),
      throwsA(isA<OutputTemplateException>()),
    );
    final outDir = p.join(root.path, 'out');
    final result = planTemplateOutputPath(
      template: '(f):<bad>?',
      inputPath: input,
      outputExtension: 'pdf',
      outputDir: outDir,
    );
    expect(p.dirname(result), p.normalize(outDir));
    expect(p.basename(result), 'doc__bad__.pdf');
    expect(p.basename(result), isNot(contains(':')));
  });

  test('относительный шаблон привязывается к каталогу исходника', () {
    final input = p.join(root.path, 'in', 'doc.txt');
    final result = planTemplateOutputPath(
      template: 'converted/(f)-out',
      inputPath: input,
      outputExtension: 'pdf',
    );
    expect(result, p.join(p.dirname(input), 'converted', 'doc-out.pdf'));
  });
}
