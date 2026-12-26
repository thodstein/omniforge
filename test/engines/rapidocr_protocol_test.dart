import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/engines/ocr/ocr_engine.dart';
import 'package:omniforge/engines/ocr/rapidocr_protocol.dart';

void main() {
  group('RapidOcrProtocol.parseResponse', () {
    test('разбирает код 100 с \\uXXXX-экранированием', () {
      const line =
          r'{"code":100,"data":[{"box":[[10,20],[110,20],[110,50],[10,50]],'
          r'"score":0.95,"text":"\u041f\u0440\u0438\u0432\u0435\u0442"}]}';
      final response = RapidOcrProtocol.parseResponse(line);
      expect(response.code, 100);
      expect(response.isEmpty, isFalse);
      expect(response.blocks, hasLength(1));
      final block = response.blocks.single;
      expect(block.text, 'Привет');
      expect(block.score, closeTo(0.95, 1e-9));
      expect(block.box, hasLength(4));
      expect(block.box[0].x, 10);
      expect(block.box[0].y, 20);
      expect(block.box[2].x, 110);
      expect(block.box[2].y, 50);
    });

    test('разбирает код 100 с сырым UTF-8 и несколькими блоками', () {
      const line =
          '{"code":100,"data":['
          '{"box":[[1,2],[3,2],[3,4],[1,4]],"score":0.8,"text":"Сумма"},'
          '{"box":[[5,6],[7,6],[7,8],[5,8]],"score":0.7,"text":"руб."}'
          ']}';
      final response = RapidOcrProtocol.parseResponse(line);
      expect(response.code, 100);
      expect(response.blocks.map((b) => b.text), <String>['Сумма', 'руб.']);
      expect(response.blocks.last.score, closeTo(0.7, 1e-9));
    });

    test('код 100 с пустым data даёт пустой результат', () {
      final response = RapidOcrProtocol.parseResponse('{"code":100,"data":[]}');
      expect(response.code, 100);
      expect(response.blocks, isEmpty);
      expect(response.isEmpty, isTrue);
    });

    test('код 101 — текста нет, пустой результат с сообщением', () {
      final response = RapidOcrProtocol.parseResponse(
        '{"code":101,"data":"No text found in image."}',
      );
      expect(response.code, 101);
      expect(response.blocks, isEmpty);
      expect(response.isEmpty, isTrue);
      expect(response.message, 'No text found in image.');

      final noData = RapidOcrProtocol.parseResponse('{"code":101}');
      expect(noData.code, 101);
      expect(noData.blocks, isEmpty);
      expect(noData.message, isNull);
    });

    test('коды ошибок 200–203, 299, 300 дают EngineException с описанием', () {
      for (final code in <int>[200, 201, 202, 203, 299, 300]) {
        expect(
          () => RapidOcrProtocol.parseResponse(
            '{"code":$code,"data":"Текст ошибки $code"}',
          ),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              allOf(contains('код $code'), contains('Текст ошибки $code')),
            ),
          ),
          reason: 'код $code',
        );
      }
      expect(
        () => RapidOcrProtocol.parseResponse(
          '{"code":200,"data":"Image path dose not exist."}',
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('Image path dose not exist.'),
          ),
        ),
      );
    });

    test(
      'мусор, пустая строка и усечённый JSON дают понятный EngineException',
      () {
        for (final bad in <String>[
          '',
          '   ',
          'not json at all',
          '{"code":100,"data":[{"box":[[1,2]',
          '{"code":100,',
        ]) {
          expect(
            () => RapidOcrProtocol.parseResponse(bad),
            throwsA(
              isA<EngineException>().having(
                (error) => error.message,
                'message',
                contains('RapidOCR'),
              ),
            ),
            reason: 'вход: «$bad»',
          );
        }
      },
    );

    test('неожиданные структуры ответа дают EngineException', () {
      for (final bad in <String>[
        '[]',
        '"строка"',
        '{"data":[]}',
        '{"code":"100","data":[]}',
        '{"code":100}',
        '{"code":100,"data":"текст"}',
        '{"code":100,"data":[{"box":[[0,0],[1,0],[1,1]],"score":0.9,"text":"x"}]}',
        '{"code":100,"data":[{"box":[[0,0],[1,0],[1,1],[0,1]],"score":0.9}]}',
        '{"code":100,"data":[{"box":[[0,0],[1,0],[1,1],[0,1]],"text":"x"}]}',
        '{"code":100,"data":[{"box":[[0,0],[1,0],[1,1],[0,1]],"score":0.9,"text":42}]}',
        '{"code":100,"data":[{"box":[[0,"x"],[1,0],[1,1],[0,1]],"score":0.9,"text":"x"}]}',
        '{"code":999,"data":"что-то"}',
      ]) {
        expect(
          () => RapidOcrProtocol.parseResponse(bad),
          throwsA(isA<EngineException>()),
          reason: 'вход: $bad',
        );
      }
    });
  });

  group('RapidOcrConfig', () {
    test('собирает аргументы CLI для смешанного/кириллического профиля', () {
      final config = RapidOcrConfig.fromOptions(
        modelsDir: r'D:\OmniForge\models',
        options: const OcrOptions(
          language: OcrLanguage.mixed,
          maxSideLen: 4096,
          numThread: 2,
          doAngle: true,
          padding: 40,
          boxScoreThresh: 0.6,
          boxThresh: 0.4,
          unClipRatio: 1.8,
        ),
      );
      final args = config.toArguments();
      expect(
        args,
        containsAll(<String>[
          r'--models=D:\OmniForge\models',
          '--det=${RapidOcrProtocol.detModel}',
          '--cls=${RapidOcrProtocol.clsModel}',
          '--rec=cyrillic_PP-OCRv3_rec_infer.onnx',
          '--keys=cyrillic_dict.txt',
          '--ensureAscii=1',
          '--ensureLogger=0',
          '--numThread=2',
          '--padding=40',
          '--maxSideLen=4096',
          '--boxScoreThresh=0.6',
          '--boxThresh=0.4',
          '--unClipRatio=1.8',
          '--doAngle=1',
          '--mostAngle=1',
          '--GPU=-1',
        ]),
      );
      expect(args.any((arg) => arg.startsWith('--image_path')), isFalse);
    });

    test('английский профиль использует en-модель и en-словарь', () {
      final config = RapidOcrConfig.fromOptions(
        modelsDir: 'models',
        options: const OcrOptions(language: OcrLanguage.english),
      );
      final args = config.toArguments();
      expect(args, contains('--rec=en_PP-OCRv4_rec_infer.onnx'));
      expect(args, contains('--keys=en_dict.txt'));
      expect(args, contains('--doAngle=0'));
      expect(args, contains('--mostAngle=0'));
      expect(args, contains('--maxSideLen=2048'));
      expect(args, contains('--GPU=-1'));
      expect(args, contains('--ensureAscii=1'));
      expect(args, contains('--ensureLogger=0'));
    });

    test('кириллический профиль и mixed используют одну rec-модель', () {
      final cyrillic = RapidOcrProfile.forLanguage(OcrLanguage.cyrillic);
      final mixed = RapidOcrProfile.forLanguage(OcrLanguage.mixed);
      final english = RapidOcrProfile.forLanguage(OcrLanguage.english);
      expect(cyrillic.recModel, RapidOcrProtocol.cyrillicRecModel);
      expect(mixed.recModel, RapidOcrProtocol.cyrillicRecModel);
      expect(mixed.keysFile, RapidOcrProtocol.cyrillicKeys);
      expect(english.recModel, RapidOcrProtocol.englishRecModel);
      expect(english.keysFile, RapidOcrProtocol.englishKeys);
    });

    test('numThread по умолчанию в диапазоне 1..4', () {
      final threads = OcrOptions.defaultNumThread();
      expect(threads, inInclusiveRange(1, 4));
      final config = RapidOcrConfig.fromOptions(
        modelsDir: 'models',
        options: const OcrOptions(),
      );
      expect(config.toArguments(), contains('--numThread=$threads'));
      expect(config.signature, config.toArguments().join('\u0000'));
    });
  });

  group('RapidOcrProtocol: запросы и служебные строки', () {
    test('запрос с путём корректно JSON-экранируется', () {
      final line = RapidOcrProtocol.buildImagePathRequest(
        r'D:\Temp\тест "1"\image.png',
      );
      final decoded = jsonDecode(line) as Map<String, dynamic>;
      expect(decoded, <String, Object?>{
        'image_path': r'D:\Temp\тест "1"\image.png',
      });
    });

    test('запрос с base64 содержит ключ image_base64', () {
      final line = RapidOcrProtocol.buildImageBase64Request('QUJD');
      expect(jsonDecode(line), <String, Object?>{'image_base64': 'QUJD'});
    });

    test('версия и строка инициализации', () {
      expect(
        RapidOcrProtocol.parseVersionLine('RapidOCR-json v1.1.0'),
        '1.1.0',
      );
      expect(RapidOcrProtocol.parseVersionLine('RapidOCR-json v1.0'), '1.0');
      expect(RapidOcrProtocol.parseVersionLine('OCR init completed.'), isNull);
      expect(
        RapidOcrProtocol.isInitCompletedLine(' OCR init completed. \r'),
        isTrue,
      );
      expect(RapidOcrProtocol.isInitCompletedLine('ready'), isFalse);
    });
  });

  group('OcrOptions', () {
    test('значения по умолчанию валидны', () {
      const options = OcrOptions();
      expect(() => options.validate(), returnsNormally);
      expect(options.language, OcrLanguage.mixed);
      expect(options.maxSideLen, 2048);
      expect(options.padding, 50);
      expect(options.doAngle, isFalse);
      expect(options.boxScoreThresh, 0.5);
      expect(options.boxThresh, 0.3);
      expect(options.unClipRatio, 1.6);
      expect(options.timeout, const Duration(seconds: 30));
      expect(options.effectiveNumThread, inInclusiveRange(1, 4));
      expect(options.copyWith(maxSideLen: 4096).maxSideLen, 4096);
    });

    test('недопустимые параметры отклоняются', () {
      final invalid = <OcrOptions>[
        const OcrOptions(maxSideLen: 0),
        const OcrOptions(maxSideLen: -1),
        const OcrOptions(numThread: 0),
        const OcrOptions(numThread: 100),
        const OcrOptions(padding: -1),
        const OcrOptions(boxScoreThresh: 1.5),
        const OcrOptions(boxThresh: -0.1),
        const OcrOptions(unClipRatio: 0),
        const OcrOptions(timeout: Duration.zero),
        const OcrOptions(timeout: Duration(seconds: -1)),
      ];
      for (final options in invalid) {
        expect(
          options.validate,
          throwsA(isA<EngineException>()),
          reason: 'ожидалась ошибка для $options',
        );
      }
    });
  });
}
