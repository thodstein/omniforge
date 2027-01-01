import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/pdf/android_pdf_engine.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.thodstein.omniforge/pdf_tools');
  late Directory sandbox;
  late List<MethodCall> calls;
  late AndroidPdfEngine engine;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('of_android_pdf_test_');
    calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          final args =
              (call.arguments as Map?)?.cast<String, Object?>() ??
              const <String, Object?>{};
          switch (call.method) {
            case 'ping':
              return <String, Object?>{
                'version': '2.0.27.0',
                'engine': 'PDFBox-Android',
              };
            case 'info':
              expect(args['password'], 'secret');
              return <String, Object?>{
                'pageCount': 3,
                'encrypted': true,
                'version': '1.7',
                'metadata': <String, Object?>{
                  'title': 'Договор',
                  'author': ' ',
                },
              };
            case 'pageGeometries':
              return <Map<String, Object?>>[
                <String, Object?>{
                  'width': 595.28,
                  'height': 841.89,
                  'rotation': 0,
                  'mediaBox': <double>[0, 0, 595.28, 841.89],
                  'cropBox': null,
                },
                <String, Object?>{
                  'width': 841.89,
                  'height': 595.28,
                  'rotation': 90,
                  'mediaBox': <double>[0, 0, 595.28, 841.89],
                  'cropBox': <double>[0, 0, 595.28, 841.89],
                },
              ];
            case 'renderPage':
              final target = File(args['target']! as String);
              await target.writeAsBytes(<int>[137, 80, 78, 71]);
              return target.path;
            case 'extractText':
              return 'Текст страницы ${args['pageIndex'] ?? 'все'}';
            case 'extractStructured':
              return jsonEncode(<String, Object?>{
                'pages': <Map<String, Object?>>[
                  <String, Object?>{
                    'width': 595.28,
                    'height': 841.89,
                    'lines': <Map<String, Object?>>[
                      <String, Object?>{
                        'text': 'Первая строка',
                        'x': 40.0,
                        'y': 50.0,
                        'width': 200.0,
                        'height': 12.0,
                        'fontSize': 10.0,
                      },
                      <String, Object?>{
                        'text': '',
                        'x': 0,
                        'y': 0,
                        'width': 0,
                        'height': 0,
                      },
                    ],
                  },
                ],
              });
            case 'outlines':
              return jsonEncode(<Object?>[
                <String, Object?>{
                  'title': 'Глава 1',
                  'pageIndex': 0,
                  'children': <Object?>[
                    <String, Object?>{'title': 'Раздел 1.1', 'pageIndex': 1},
                  ],
                },
                <String, Object?>{'title': 'Глава 2', 'pageIndex': null},
              ]);
            case 'readMetadata':
              expect(args['password'], 'secret');
              return <String, Object?>{
                'metadata': <String, Object?>{
                  'title': 'Договор',
                  'author': 'Иван Петров',
                  'keywords': 'альфа, бета',
                  'creationDate': 'D:20260101000000Z',
                  'empty': ' ',
                },
                'hasXmp': true,
                'pdfaPart': 2,
                'pdfaConformance': 'B',
              };
            case 'merge':
            case 'extractPages':
            case 'applyPagePlan':
            case 'encrypt':
            case 'decrypt':
            case 'redact':
            case 'overlay':
            case 'sanitizeMetadata':
            case 'linearize':
            case 'repair':
            case 'fillForm':
            case 'updateMetadata':
            case 'flattenPdf':
              final target = File(args['target']! as String);
              await target.writeAsBytes(utf8.encode('%PDF-1.7 mock'));
              return target.path;
            case 'compressOnce':
              final target = File(args['target']! as String);
              final quality = args['quality']! as int;
              final dpi = args['dpi']! as int;
              await target.writeAsBytes(Uint8List(quality * 100 + dpi * 50));
              return target.path;
            case 'validate':
              return true;
            case 'convertToPdfA':
              final target = File(args['target']! as String);
              await target.writeAsBytes(utf8.encode('%PDF-1.7 pdfa'));
              return target.path;
            case 'formFields':
              return jsonEncode(<Map<String, Object?>>[
                <String, Object?>{
                  'name': 'full_name',
                  'type': 'text',
                  'value': 'Иван',
                  'pageIndex': 0,
                  'rect': <double>[72, 700, 300, 730],
                  'options': <String>[],
                  'readOnly': false,
                },
                <String, Object?>{
                  'name': 'plan',
                  'type': 'choice',
                  'value': 'Pro',
                  'pageIndex': 0,
                  'rect': <double>[72, 600, 200, 630],
                  'options': <String>['Base', 'Pro'],
                  'readOnly': true,
                },
              ]);
            case 'cancel':
              return null;
            default:
              throw MissingPluginException('Нет метода ${call.method}');
          }
        });
    engine = AndroidPdfEngine(channel: channel, isAndroidOverride: true);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  test('probe, info, геометрия, рендер и текст', () async {
    final health = await engine.probe();
    expect(health.available, isTrue);
    expect(health.version, '2.0.27.0');
    expect(engine.isInstalled, isTrue);

    final pdf = File('${sandbox.path}/doc.pdf')
      ..writeAsBytesSync(utf8.encode('%PDF-1.7'));
    final info = await engine.info(pdf, password: 'secret');
    expect(info.pageCount, 3);
    expect(info.encrypted, isTrue);
    expect(info.version, '1.7');
    expect(info.metadata, <String, String>{'title': 'Договор'});
    expect(info.fileSize, greaterThan(0));

    final geometries = await engine.pageGeometries(pdf, password: 'secret');
    expect(geometries, hasLength(2));
    expect(geometries[0].mediaBox, <double>[0, 0, 595.28, 841.89]);
    expect(geometries[0].cropBox, isNull);
    expect(geometries[1].rotation, 90);
    expect(geometries[1].width, 841.89);
    expect(geometries[1].cropBox, isNotNull);

    final png = File('${sandbox.path}/page.png');
    await engine.renderPage(pdf, 1, png, dpi: 144, password: 'secret');
    expect(png.existsSync(), isTrue);
    expect(png.lengthSync(), 4);
    final renderCall = calls.lastWhere((c) => c.method == 'renderPage');
    expect((renderCall.arguments as Map)['dpi'], 144);
    expect((renderCall.arguments as Map)['pageIndex'], 1);

    expect(
      await engine.extractText(pdf, pageIndex: 2, password: 'secret'),
      'Текст страницы 2',
    );
    final structured = await engine.extractStructured(pdf, password: 'secret');
    expect(structured.pages, hasLength(1));
    expect(structured.pages.single.width, 595.28);
    expect(structured.pages.single.lines, hasLength(1));
    final line = structured.pages.single.lines.single;
    expect(line.text, 'Первая строка');
    expect(line.x, 40);
    expect(line.y, 50);
    expect(line.fontSize, 10);
  });

  test('оглавление, формы, валидация и ошибки канала', () async {
    final pdf = File('${sandbox.path}/doc.pdf')
      ..writeAsBytesSync(utf8.encode('%PDF-1.7'));
    final outlines = await engine.outlines(pdf);
    expect(outlines, hasLength(2));
    expect(outlines.first.title, 'Глава 1');
    expect(outlines.first.children.single.pageIndex, 1);
    expect(outlines[1].pageIndex, isNull);

    final fields = await engine.formFields(pdf);
    expect(fields, hasLength(2));
    expect(fields[0].name, 'full_name');
    expect(fields[0].type, 'text');
    expect(fields[0].value, 'Иван');
    expect(fields[0].rect, <double>[72, 700, 300, 730]);
    expect(fields[1].type, 'choice');
    expect(fields[1].options, <String>['Base', 'Pro']);
    expect(fields[1].readOnly, isTrue);

    expect(await engine.validate(pdf), isTrue);
    expect(await engine.validate(File('${sandbox.path}/missing.pdf')), isFalse);

    // Ошибка PlatformException преобразуется в EngineException.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'extractText') {
            throw PlatformException(
              code: 'ENGINE_ERROR',
              message: 'Нет пароля',
            );
          }
          if (call.method == 'cancel') return null;
          throw MissingPluginException('Нет метода ${call.method}');
        });
    await expectLater(
      engine.extractText(pdf),
      throwsA(
        isA<EngineException>().having(
          (e) => e.message,
          'message',
          'Нет пароля',
        ),
      ),
    );
  });

  test('отмена операции по PlatformException(CANCELLED)', () async {
    final pdf = File('${sandbox.path}/doc.pdf')
      ..writeAsBytesSync(utf8.encode('%PDF-1.7'));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'cancel') return null;
          throw PlatformException(code: 'CANCELLED');
        });
    await expectLater(
      engine.extractText(pdf),
      throwsA(isA<CancelledException>()),
    );
  });

  test(
    'merge, extractPages, applyPagePlan, шифрование, редакция, overlay',
    () async {
      final a = File('${sandbox.path}/a.pdf')
        ..writeAsBytesSync(utf8.encode('%PDF-1.7 a'));
      final b = File('${sandbox.path}/b.pdf')
        ..writeAsBytesSync(utf8.encode('%PDF-1.7 b'));
      final target = File('${sandbox.path}/out.pdf');
      await engine.merge(<File>[a, b], target);
      final mergeArgs =
          calls.lastWhere((c) => c.method == 'merge').arguments as Map;
      expect(mergeArgs['inputs'], <String>[a.path, b.path]);
      expect(target.existsSync(), isTrue);

      final extracted = File('${sandbox.path}/part.pdf');
      await engine.extractPages(a, <int>[2, 0], extracted, password: 'p');
      final extractArgs =
          calls.lastWhere((c) => c.method == 'extractPages').arguments as Map;
      expect(extractArgs['pages'], <int>[2, 0]);

      final planned = File('${sandbox.path}/planned.pdf');
      await engine.applyPagePlan(a, planned, const <PdfPagePlanItem>[
        PdfPagePlanItem.source(1, rotation: 90, crop: PdfMargins(left: 10)),
        PdfPagePlanItem.blank(
          size: PdfTargetSize(612, 792),
          background: PdfBackgroundStyle.ruled,
        ),
        PdfPagePlanItem.source(
          0,
          autoTrim: true,
          normalize: PdfTargetSize.a4Portrait,
        ),
      ]);
      final planArgs =
          calls.lastWhere((c) => c.method == 'applyPagePlan').arguments as Map;
      final plan = planArgs['plan'] as List;
      expect(plan, hasLength(3));
      expect((plan[0] as Map)['sourcePage'], 1);
      expect((plan[0] as Map)['rotation'], 90);
      expect(((plan[0] as Map)['crop'] as Map)['left'], 10);
      expect((plan[1] as Map)['sourcePage'], isNull);
      expect((plan[1] as Map)['background'], 'ruled');
      expect(((plan[1] as Map)['blankSize'] as Map)['width'], 612);
      expect((plan[2] as Map)['autoTrim'], isTrue);
      expect(((plan[2] as Map)['normalize'] as Map)['height'], 841.89);

      final encrypted = File('${sandbox.path}/enc.pdf');
      await engine.encrypt(
        a,
        encrypted,
        const PdfEncryptOptions(
          userPassword: 'u',
          ownerPassword: 'o',
          permissions: PdfPermissions(print: false, copy: false),
        ),
      );
      final encArgs =
          calls.lastWhere((c) => c.method == 'encrypt').arguments as Map;
      expect(encArgs['userPassword'], 'u');
      expect(encArgs['ownerPassword'], 'o');
      expect((encArgs['permissions'] as Map)['print'], isFalse);
      expect((encArgs['permissions'] as Map)['copy'], isFalse);
      expect((encArgs['permissions'] as Map)['modify'], isTrue);

      final decrypted = File('${sandbox.path}/dec.pdf');
      await engine.decrypt(encrypted, decrypted, password: 'u');
      expect(
        (calls.lastWhere((c) => c.method == 'decrypt').arguments
            as Map)['password'],
        'u',
      );

      final redacted = File('${sandbox.path}/red.pdf');
      await engine.redact(a, redacted, const <PdfRedactionRegion>[
        PdfRedactionRegion(
          pageIndex: 0,
          left: 0.1,
          top: 0.2,
          right: 0.4,
          bottom: 0.3,
        ),
      ]);
      final redArgs =
          calls.lastWhere((c) => c.method == 'redact').arguments as Map;
      final region = (redArgs['regions'] as List).single as Map;
      expect(region['pageIndex'], 0);
      expect(region['left'], closeTo(0.1, 1e-9));
      expect(region['bottom'], closeTo(0.3, 1e-9));

      final overlaid = File('${sandbox.path}/ov.pdf');
      await engine.overlay(
        a,
        b,
        overlaid,
        underlay: true,
        fromPage: 1,
        toPage: 2,
        password: 'pw',
      );
      final ovArgs =
          calls.lastWhere((c) => c.method == 'overlay').arguments as Map;
      expect(ovArgs['underlay'], isTrue);
      expect(ovArgs['fromPage'], 1);
      expect(ovArgs['toPage'], 2);
      expect(ovArgs['password'], 'pw');
    },
  );

  test('compress: пресет и подбор под целевой вес', () async {
    final source = File('${sandbox.path}/src.pdf')
      ..writeAsBytesSync(Uint8List(50000));
    final target = File('${sandbox.path}/compressed.pdf');
    final progress = <double>[];
    final outcome = await engine.compress(
      source,
      target,
      const PdfCompressOptions(preset: PdfCompressionPreset.screen),
      onProgress: (fraction, stage) => progress.add(fraction),
    );
    expect(outcome.attempts, 1);
    expect(outcome.quality, 55);
    expect(outcome.dpi, 72);
    // 55*100 + 72*50 = 9100 байт.
    expect(outcome.outputBytes, 9100);
    expect(outcome.withinTarget, isTrue);
    expect(progress, contains(1.0));

    final targetBytes = 12000;
    final sized = File('${sandbox.path}/sized.pdf');
    final sizedOutcome = await engine.compress(
      source,
      sized,
      PdfCompressOptions(
        preset: PdfCompressionPreset.office,
        targetBytes: targetBytes,
        bitonalOptimize: true,
      ),
      onProgress: (fraction, stage) => progress.add(fraction),
    );
    expect(sizedOutcome.withinTarget, isTrue);
    expect(sizedOutcome.outputBytes, lessThanOrEqualTo(targetBytes));
    expect(
      sizedOutcome.outputBytes,
      greaterThanOrEqualTo((targetBytes * 0.95).floor()),
    );
    expect(sizedOutcome.attempts, greaterThan(1));
    expect(sizedOutcome.dpi, 150);
    expect(sizedOutcome.quality, lessThanOrEqualTo(92));
    final compressCalls = calls
        .where((c) => c.method == 'compressOnce')
        .toList();
    expect(
      compressCalls.map((c) => (c.arguments as Map)['preset']).toSet(),
      <String>{'screen', 'office'},
    );
    expect(
      compressCalls.any((c) => (c.arguments as Map)['bitonalOptimize'] == true),
      isTrue,
    );

    final impossible = File('${sandbox.path}/impossible.pdf');
    await expectLater(
      engine.compress(
        source,
        impossible,
        const PdfCompressOptions(targetBytes: 512),
      ),
      throwsA(isA<EngineException>()),
    );
    final tooSmall = File('${sandbox.path}/tiny.pdf');
    await expectLater(
      engine.compress(
        source,
        tooSmall,
        const PdfCompressOptions(targetBytes: 500),
      ),
      throwsA(isA<EngineException>()),
    );
  });

  test('платформенные ограничения Android: редакция и линеаризация', () async {
    expect(engine.redactionRasterizes, isTrue);
    expect(engine.supportsLinearize, isFalse);
    final pdf = File('${sandbox.path}/doc.pdf')
      ..writeAsBytesSync(utf8.encode('%PDF-1.7'));
    final target = File('${sandbox.path}/linearized.pdf');
    await expectLater(
      engine.linearize(pdf, target),
      throwsA(
        isA<EngineException>().having(
          (error) => error.message,
          'message',
          contains('не поддерживается на Android'),
        ),
      ),
    );
    expect(calls.where((call) => call.method == 'linearize'), isEmpty);
    expect(target.existsSync(), isFalse);
  });

  test(
    'fillFormWithReport читает отчёт о незаполненных полях из канала',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'cancel') return null;
            if (call.method == 'fillForm') {
              final args = (call.arguments as Map).cast<String, Object?>();
              final target = File(args['target']! as String);
              await target.writeAsBytes(utf8.encode('%PDF-1.7 filled'));
              return <String, Object?>{
                'filledFields': <String>['full_name'],
                'unfilledFields': <String>['reference'],
                'radioFields': <String>['color_pick'],
              };
            }
            throw MissingPluginException('Нет метода ${call.method}');
          });
      final source = File('${sandbox.path}/form.pdf')
        ..writeAsBytesSync(utf8.encode('%PDF-1.7'));
      final target = File('${sandbox.path}/filled_report.pdf');
      final report = await engine.fillFormWithReport(
        source,
        target,
        const <String, String>{
          'full_name': 'Иван',
          'reference': 'HACK',
          'color_pick': 'Purple',
        },
      );
      expect(report.filledFields, <String>['full_name']);
      expect(report.unfilledFields, <String>['reference']);
      expect(report.radioFields, <String>['color_pick']);
      expect(await target.exists(), isTrue);
    },
  );

  test('AcroForm fillForm и convertToPdfA передают аргументы', () async {
    final source = File('${sandbox.path}/form.pdf')
      ..writeAsBytesSync(utf8.encode('%PDF-1.7'));
    final filled = File('${sandbox.path}/filled.pdf');
    await engine.fillForm(
      source,
      filled,
      const <String, String>{'full_name': 'Пётр', 'subscribed': 'true'},
      flatten: true,
      password: 'p',
    );
    final fillArgs =
        calls.lastWhere((c) => c.method == 'fillForm').arguments as Map;
    expect(fillArgs['values'], <String, String>{
      'full_name': 'Пётр',
      'subscribed': 'true',
    });
    expect(fillArgs['flatten'], isTrue);
    expect(fillArgs['password'], 'p');

    final icc = File('${sandbox.path}/srgb.icc')
      ..writeAsBytesSync(<int>[1, 2, 3, 4]);
    final pdfa = File('${sandbox.path}/out_pdfa.pdf');
    await engine.convertToPdfA(
      source,
      pdfa,
      conformance: '2u',
      iccProfile: icc,
    );
    final pdfaArgs =
        calls.lastWhere((c) => c.method == 'convertToPdfA').arguments as Map;
    expect(pdfaArgs['conformance'], '2u');
    expect(pdfaArgs['iccBytesBase64'], base64Encode(<int>[1, 2, 3, 4]));

    await expectLater(
      engine.convertToPdfA(source, pdfa, conformance: '9x', iccProfile: icc),
      throwsA(isA<EngineException>()),
    );
    await expectLater(
      engine.convertToPdfA(source, pdfa, iccProfile: null),
      throwsA(isA<EngineException>()),
    );
  });

  test(
    'readMetadata, updateMetadata и flatten передают контракт канала',
    () async {
      final source = File('${sandbox.path}/meta.pdf')
        ..writeAsBytesSync(utf8.encode('%PDF-1.7'));
      final metadata = await engine.readMetadata(source, password: 'secret');
      expect(metadata.title, 'Договор');
      expect(metadata.author, 'Иван Петров');
      expect(metadata.keywords, 'альфа, бета');
      expect(metadata.keywordList, <String>['альфа', 'бета']);
      expect(metadata.creationDate, 'D:20260101000000Z');
      expect(metadata.subject, isNull);
      expect(metadata.hasXmp, isTrue);
      expect(metadata.pdfaPart, 2);
      expect(metadata.pdfaConformance, 'b');
      expect(metadata.hasPdfaMarker, isTrue);
      final readArgs =
          calls.lastWhere((c) => c.method == 'readMetadata').arguments as Map;
      expect(readArgs['path'], source.path);
      expect(readArgs['password'], 'secret');

      final updated = File('${sandbox.path}/meta_updated.pdf');
      final progress = <double>[];
      await engine.updateMetadata(
        source,
        updated,
        update: const PdfMetadataUpdate(
          title: 'Новый',
          author: '',
          keywords: 'раз, два',
          creator: 'OmniForge',
          stripAll: true,
          removeAttachments: true,
        ),
        password: 'secret',
        onProgress: (fraction, stage) => progress.add(fraction),
      );
      expect(updated.existsSync(), isTrue);
      final updateArgs =
          calls.lastWhere((c) => c.method == 'updateMetadata').arguments as Map;
      expect(updateArgs['source'], source.path);
      expect(updateArgs['target'], updated.path);
      expect(updateArgs['password'], 'secret');
      expect(updateArgs['stripAll'], isTrue);
      expect(updateArgs['removeAttachments'], isTrue);
      expect(updateArgs['fields'], <String, String>{
        'title': 'Новый',
        'author': '',
        'keywords': 'раз, два',
        'creator': 'OmniForge',
      });
      expect(progress, contains(1.0));

      await expectLater(
        engine.updateMetadata(
          source,
          File('${sandbox.path}/meta_noop.pdf'),
          update: const PdfMetadataUpdate(),
        ),
        throwsA(isA<EngineException>()),
      );

      final flat = File('${sandbox.path}/flat.pdf');
      await engine.flatten(
        source,
        flat,
        annotations: false,
        forms: true,
        removeAnnotations: true,
        password: 'secret',
      );
      expect(flat.existsSync(), isTrue);
      final flatArgs =
          calls.lastWhere((c) => c.method == 'flattenPdf').arguments as Map;
      expect(flatArgs['source'], source.path);
      expect(flatArgs['target'], flat.path);
      expect(flatArgs['annotations'], isFalse);
      expect(flatArgs['forms'], isTrue);
      expect(flatArgs['removeAnnotations'], isTrue);
      expect(flatArgs['password'], 'secret');

      await expectLater(
        engine.flatten(
          source,
          File('${sandbox.path}/flat_none.pdf'),
          annotations: false,
          forms: false,
        ),
        throwsA(isA<EngineException>()),
      );
    },
  );

  test('не-Android движок недоступен и execute не поддерживается', () async {
    final desktop = AndroidPdfEngine(
      channel: channel,
      isAndroidOverride: false,
    );
    expect(desktop.isInstalled, isFalse);
    final health = await desktop.probe();
    expect(health.available, isFalse);
    final pdf = File('${sandbox.path}/x.pdf')..writeAsBytesSync(<int>[1]);
    await expectLater(desktop.info(pdf), throwsA(isA<EngineException>()));
    await expectLater(
      engine.execute(
        const EngineRequest(operation: 'merge'),
        cancel: CancellationToken(),
      ),
      throwsA(isA<EngineException>()),
    );
  });
}
