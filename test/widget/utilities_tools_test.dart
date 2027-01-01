import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/qr/qr_codec.dart';
import 'package:omniforge/features/utilities/checksum_tool_screen.dart';
import 'package:omniforge/features/utilities/qr_tool_screen.dart';
import 'package:omniforge/features/utilities/text_tools_screen.dart';
import 'package:path/path.dart' as p;

const String _sha256Abc =
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
const String _md5Abc = '900150983cd24fb0d6963f7d28e17f72';
const String _sha1Abc = 'a9993e364706816aba3e25717850c26c9cd0d89d';
const String _sha512Abc =
    'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a'
    '2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f';

Widget _app(Widget child) {
  return MaterialApp(
    locale: const Locale('ru'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: <LocalizationsDelegate<dynamic>>[
      ...GlobalMaterialLocalizations.delegates,
      AppLocalizations.delegate,
    ],
    theme: ThemeData(useMaterial3: true),
    home: child,
  );
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
}

Future<void> _enterText(WidgetTester tester, String key, String text) async {
  final finder = find.byKey(ValueKey<String>(key));
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.enterText(finder, text);
  await tester.pump();
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() predicate, {
  String reason = 'условие не выполнилось',
  int attempts = 400,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (predicate()) return;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump();
  }
  fail(reason);
}

Future<void> _dismissSnacks(WidgetTester tester) async {
  for (final state in tester.stateList<ScaffoldMessengerState>(
    find.byType(ScaffoldMessenger),
  )) {
    if (state.mounted) state.removeCurrentSnackBar();
  }
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(seconds: 5));
  await tester.pump(const Duration(milliseconds: 50));
}

String? _selectableText(WidgetTester tester, String key) {
  final finder = find.byKey(ValueKey<String>(key));
  if (finder.evaluate().isEmpty) return null;
  return tester.widget<SelectableText>(finder).data;
}

String? _textByKey(WidgetTester tester, String key) {
  final finder = find.byKey(ValueKey<String>(key));
  if (finder.evaluate().isEmpty) return null;
  return tester.widget<Text>(finder).data;
}

String? _textFieldText(WidgetTester tester, String key) {
  final finder = find.byKey(ValueKey<String>(key));
  if (finder.evaluate().isEmpty) return null;
  return tester.widget<TextField>(finder).controller?.text;
}

class _ClipboardMock {
  String? value;
  final List<String> writes = <String>[];

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          switch (call.method) {
            case 'Clipboard.setData':
              final args = call.arguments;
              if (args is Map) {
                final text = args['text'];
                if (text is String) {
                  writes.add(text);
                  value = text;
                }
              }
              return null;
            case 'Clipboard.getData':
              final current = value;
              if (current == null) return null;
              return <String, dynamic>{'text': current};
            default:
              return null;
          }
        });
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Контрольные суммы: текст, алгоритмы, сравнение и копирование', (
    tester,
  ) async {
    _setSurface(tester, const Size(1200, 1800));
    final clipboard = _ClipboardMock();
    clipboard.install();
    addTearDown(clipboard.uninstall);

    await tester.pumpWidget(_app(const ChecksumToolScreen()));
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('checksum-empty-hint')),
      findsOneWidget,
    );

    await _enterText(tester, 'checksum-text-field', 'abc');
    await _tap(tester, find.byKey(const ValueKey('checksum-compute-button')));
    await _waitFor(
      tester,
      () => _selectableText(tester, 'checksum-result') == _sha256Abc,
      reason: 'SHA-256 текста',
    );

    await _tap(tester, find.byKey(const ValueKey('checksum-copy-button')));
    await _waitFor(
      tester,
      () => clipboard.writes.isNotEmpty,
      reason: 'копирование SHA-256',
    );
    expect(clipboard.writes.single, _sha256Abc);
    await _dismissSnacks(tester);

    const expectedWithPrefix =
        '  SHA256: BA7816BF8F01CFEA414140DE5DAE2223B00361A'
        '396177A9CB410FF61F20015AD  ';
    await _enterText(tester, 'checksum-expected-field', expectedWithPrefix);
    expect(
      find.byKey(const ValueKey<String>('checksum-compare-match')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('checksum-compare-mismatch')),
      findsNothing,
    );

    await _enterText(tester, 'checksum-expected-field', 'sha256: ${'0' * 64}');
    expect(
      find.byKey(const ValueKey<String>('checksum-compare-mismatch')),
      findsOneWidget,
    );

    await _enterText(tester, 'checksum-expected-field', '');
    expect(
      find.byKey(const ValueKey<String>('checksum-compare-match')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('checksum-compare-mismatch')),
      findsNothing,
    );

    await _tap(tester, find.byKey(const ValueKey('checksum-alg-md5')));
    await _tap(tester, find.byKey(const ValueKey('checksum-compute-button')));
    await _waitFor(
      tester,
      () => _selectableText(tester, 'checksum-result') == _md5Abc,
      reason: 'MD5 текста',
    );

    await _tap(tester, find.byKey(const ValueKey('checksum-alg-sha1')));
    await _tap(tester, find.byKey(const ValueKey('checksum-compute-button')));
    await _waitFor(
      tester,
      () => _selectableText(tester, 'checksum-result') == _sha1Abc,
      reason: 'SHA-1 текста',
    );

    await _tap(tester, find.byKey(const ValueKey('checksum-alg-sha512')));
    await _tap(tester, find.byKey(const ValueKey('checksum-compute-button')));
    await _waitFor(
      tester,
      () => _selectableText(tester, 'checksum-result') == _sha512Abc,
      reason: 'SHA-512 текста',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Контрольные суммы: файл чанками, размер, MD5 и ошибки', (
    tester,
  ) async {
    _setSurface(tester, const Size(1200, 1800));
    final sandbox = Directory.systemTemp.createTempSync(
      'omniforge_checksum_ui_',
    );
    addTearDown(() {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
    final small = File(p.join(sandbox.path, 'abc.txt'))
      ..writeAsStringSync('abc');
    final bigBytes = Uint8List(2 * 1024 * 1024 + 137);
    for (var i = 0; i < bigBytes.length; i++) {
      bigBytes[i] = i & 0xFF;
    }
    final big = File(p.join(sandbox.path, 'big.bin'))
      ..writeAsBytesSync(bigBytes);
    final bigExpected = crypto.sha256.convert(bigBytes).toString();

    await tester.pumpWidget(
      _app(
        ChecksumToolScreen(initialFile: small.path, initialAlgorithm: 'md5'),
      ),
    );
    await tester.pump();
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('checksum-file-size'))
          .evaluate()
          .isNotEmpty,
      reason: 'размер выбранного файла',
    );
    expect(_textByKey(tester, 'checksum-file-size'), '3 Б');
    expect(_selectableText(tester, 'checksum-file-path'), small.path);
    await _tap(tester, find.byKey(const ValueKey('checksum-compute-button')));
    await _waitFor(
      tester,
      () => _selectableText(tester, 'checksum-result') == _md5Abc,
      reason: 'MD5 файла',
    );

    await tester.pumpWidget(
      _app(ChecksumToolScreen(key: UniqueKey(), initialFile: big.path)),
    );
    await tester.pump();
    await _tap(tester, find.byKey(const ValueKey('checksum-compute-button')));
    await _waitFor(
      tester,
      () => _selectableText(tester, 'checksum-result') == bigExpected,
      reason: 'SHA-256 большого файла (чанками)',
    );

    await tester.pumpWidget(
      _app(
        ChecksumToolScreen(
          key: UniqueKey(),
          initialFile: p.join(sandbox.path, 'missing.bin'),
        ),
      ),
    );
    await tester.pump();
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('checksum-error'))
          .evaluate()
          .isNotEmpty,
      reason: 'ошибка отсутствующего файла',
    );

    await tester.pumpWidget(
      _app(ChecksumToolScreen(key: UniqueKey(), initialText: 'abc')),
    );
    await tester.pump();
    await _tap(tester, find.byKey(const ValueKey('checksum-mode-file')));
    await _tap(tester, find.byKey(const ValueKey('checksum-compute-button')));
    expect(find.byKey(const ValueKey('checksum-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('checksum-result')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('QR: вставка из буфера, генерация, масштаб и сохранение PNG', (
    tester,
  ) async {
    _setSurface(tester, const Size(1200, 2000));
    final sandbox = Directory.systemTemp.createTempSync('omniforge_qr_ui_');
    addTearDown(() {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
    final saved = File(p.join(sandbox.path, 'saved.png'));
    String? capturedName;
    Uint8List? capturedBytes;
    final clipboard = _ClipboardMock()..value = 'Привет из буфера';
    clipboard.install();
    addTearDown(clipboard.uninstall);

    await tester.pumpWidget(
      _app(
        QrToolScreen(
          saveFile: (fileName, bytes) async {
            capturedName = fileName;
            capturedBytes = Uint8List.fromList(bytes);
            saved.writeAsBytesSync(bytes);
            return saved.path;
          },
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('qr-generate-empty')),
      findsOneWidget,
    );

    await _tap(tester, find.byKey(const ValueKey('qr-paste-button')));
    await _waitFor(
      tester,
      () => _textFieldText(tester, 'qr-payload-field') == 'Привет из буфера',
      reason: 'вставка текста в поле QR',
    );

    await _tap(tester, find.byKey(const ValueKey('qr-generate-button')));
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('qr-preview-image'))
          .evaluate()
          .isNotEmpty,
      reason: 'предпросмотр QR (масштаб 8)',
    );
    final bytes8 =
        (tester
                    .widget<Image>(
                      find.byKey(const ValueKey<String>('qr-preview-image')),
                    )
                    .image
                as MemoryImage)
            .bytes;
    final decoded8 = await tester.runAsync(
      () => QrCodec.decodeImageBytes(bytes8),
    );
    expect(decoded8, 'Привет из буфера');
    final width8 = img.decodePng(bytes8)!.width;

    await _tap(tester, find.byKey(const ValueKey('qr-scale-4')));
    expect(find.byKey(const ValueKey('qr-preview-image')), findsNothing);
    await _tap(tester, find.byKey(const ValueKey('qr-generate-button')));
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('qr-preview-image'))
          .evaluate()
          .isNotEmpty,
      reason: 'предпросмотр QR (масштаб 4)',
    );
    final bytes4 =
        (tester
                    .widget<Image>(
                      find.byKey(const ValueKey<String>('qr-preview-image')),
                    )
                    .image
                as MemoryImage)
            .bytes;
    final decoded4 = await tester.runAsync(
      () => QrCodec.decodeImageBytes(bytes4),
    );
    expect(decoded4, 'Привет из буфера');
    final width4 = img.decodePng(bytes4)!.width;
    expect(width4, lessThan(width8));

    await _tap(tester, find.byKey(const ValueKey('qr-save-button')));
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('qr-saved-path'))
          .evaluate()
          .isNotEmpty,
      reason: 'сохранение PNG',
    );
    expect(capturedName, isNotNull);
    expect(capturedName, startsWith('omniforge-qr-'));
    expect(capturedName, endsWith('.png'));
    expect(capturedBytes, bytes4);
    expect(saved.existsSync(), isTrue);
    expect(saved.readAsBytesSync(), bytes4);
    expect(find.byKey(const ValueKey('qr-saved-path')), findsOneWidget);
    await _dismissSnacks(tester);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'QR: распознавание, «QR не найден», лимит размера и пустой ввод',
    (tester) async {
      _setSurface(tester, const Size(1200, 2000));
      final sandbox = Directory.systemTemp.createTempSync(
        'omniforge_qr_decode_ui_',
      );
      addTearDown(() {
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
      final clipboard = _ClipboardMock();
      clipboard.install();
      addTearDown(clipboard.uninstall);

      const payload = 'Договор №42 / OmniForge';
      final qrFile = File(p.join(sandbox.path, 'qr.png'))
        ..writeAsBytesSync(QrCodec.encodePng(payload, scale: 8));

      await tester.pumpWidget(_app(QrToolScreen(initialImage: qrFile.path)));
      await tester.pump();
      await _waitFor(
        tester,
        () => _selectableText(tester, 'qr-decoded-text') == payload,
        reason: 'распознавание QR',
      );
      expect(
        find.byKey(const ValueKey<String>('qr-image-size')),
        findsOneWidget,
      );
      await _tap(tester, find.byKey(const ValueKey('qr-decode-copy-button')));
      await _waitFor(
        tester,
        () => clipboard.writes.isNotEmpty,
        reason: 'копирование текста QR',
      );
      expect(clipboard.writes.single, payload);
      await _dismissSnacks(tester);

      final blank = File(p.join(sandbox.path, 'blank.png'));
      final blankImage = img.Image(width: 64, height: 64);
      img.fill(blankImage, color: img.ColorRgb8(255, 255, 255));
      blank.writeAsBytesSync(img.encodePng(blankImage));

      await tester.pumpWidget(
        _app(QrToolScreen(key: UniqueKey(), initialImage: blank.path)),
      );
      await tester.pump();
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('qr-decode-error-not-found'))
            .evaluate()
            .isNotEmpty,
        reason: 'сообщение «QR не найден»',
      );
      expect(find.byKey(const ValueKey('qr-decoded-text')), findsNothing);

      await tester.pumpWidget(
        _app(
          QrToolScreen(
            key: UniqueKey(),
            initialImage: qrFile.path,
            maxDecodeBytes: 16,
          ),
        ),
      );
      await tester.pump();
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('qr-decode-error-too-large'))
            .evaluate()
            .isNotEmpty,
        reason: 'лимит размера изображения',
      );
      expect(find.byKey(const ValueKey('qr-decoded-text')), findsNothing);

      await tester.pumpWidget(
        _app(
          QrToolScreen(
            key: UniqueKey(),
            initialImage: p.join(sandbox.path, 'missing.png'),
          ),
        ),
      );
      await tester.pump();
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('qr-decode-error-missing'))
            .evaluate()
            .isNotEmpty,
        reason: 'отсутствующий файл изображения',
      );

      await tester.pumpWidget(
        _app(const QrToolScreen(key: ValueKey('qr-empty-screen'))),
      );
      await tester.pump();
      await _tap(tester, find.byKey(const ValueKey('qr-generate-button')));
      expect(
        find.byKey(const ValueKey<String>('qr-generate-error')),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets('Текстовые инструменты: статистика, регистр и очистка строк', (
    tester,
  ) async {
    _setSurface(tester, const Size(1200, 2000));
    await tester.pumpWidget(
      _app(const TextToolsScreen(initialInput: 'Привет  мир\nстрока')),
    );
    await tester.pump();

    expect(_textByKey(tester, 'texttools-stat-chars'), '18');
    expect(_textByKey(tester, 'texttools-stat-chars-no-spaces'), '15');
    expect(_textByKey(tester, 'texttools-stat-words'), '3');
    expect(_textByKey(tester, 'texttools-stat-lines'), '2');
    expect(_textByKey(tester, 'texttools-stat-bytes'), '33');
    expect(
      find.byKey(const ValueKey<String>('texttools-output-empty')),
      findsOneWidget,
    );

    await _enterText(tester, 'texttools-input', 'привет МИР');
    await _tap(tester, find.byKey(const ValueKey('texttools-case-upper')));
    expect(_selectableText(tester, 'texttools-output'), 'ПРИВЕТ МИР');
    await _tap(tester, find.byKey(const ValueKey('texttools-case-lower')));
    expect(_selectableText(tester, 'texttools-output'), 'привет мир');

    await _enterText(tester, 'texttools-input', 'привет мир');
    await _tap(tester, find.byKey(const ValueKey('texttools-case-title')));
    expect(_selectableText(tester, 'texttools-output'), 'Привет Мир');

    await _enterText(tester, 'texttools-input', 'a\n\n   \nb');
    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-clean-empty-lines')),
    );
    expect(_selectableText(tester, 'texttools-output'), 'a\nb');

    await _enterText(tester, 'texttools-input', '  a  \n\tb\t');
    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-clean-trim-lines')),
    );
    expect(_selectableText(tester, 'texttools-output'), 'a\nb');

    await _enterText(tester, 'texttools-input', 'a\nb\na\nc\nb');
    await _tap(tester, find.byKey(const ValueKey('texttools-clean-dedupe')));
    expect(_selectableText(tester, 'texttools-output'), 'a\nb\nc');

    await _enterText(tester, 'texttools-input', 'b\na\nc');
    await _tap(tester, find.byKey(const ValueKey('texttools-clean-sort')));
    expect(_selectableText(tester, 'texttools-output'), 'a\nb\nc');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'Текстовые инструменты: Base64, URL, обмен, буфер обмена и ошибки',
    (tester) async {
      _setSurface(tester, const Size(1200, 2000));
      final clipboard = _ClipboardMock()..value = 'Вставленный текст';
      clipboard.install();
      addTearDown(clipboard.uninstall);

      await tester.pumpWidget(_app(const TextToolsScreen()));
      await tester.pump();

      await _enterText(tester, 'texttools-input', 'hello');
      await _tap(tester, find.byKey(const ValueKey('texttools-base64-encode')));
      expect(_selectableText(tester, 'texttools-output'), 'aGVsbG8=');

      await _tap(tester, find.byKey(const ValueKey('texttools-copy')));
      await _waitFor(
        tester,
        () => clipboard.writes.isNotEmpty,
        reason: 'копирование результата',
      );
      expect(clipboard.writes.single, 'aGVsbG8=');
      await _dismissSnacks(tester);

      await _tap(tester, find.byKey(const ValueKey('texttools-swap')));
      expect(_textFieldText(tester, 'texttools-input'), 'aGVsbG8=');
      expect(_selectableText(tester, 'texttools-output'), 'hello');

      await _tap(tester, find.byKey(const ValueKey('texttools-base64-decode')));
      expect(_selectableText(tester, 'texttools-output'), 'hello');

      await _enterText(tester, 'texttools-input', '@@@');
      await _tap(tester, find.byKey(const ValueKey('texttools-base64-decode')));
      expect(find.byKey(const ValueKey('texttools-error')), findsOneWidget);
      expect(find.byKey(const ValueKey('texttools-output')), findsNothing);

      await _enterText(tester, 'texttools-input', '/w==');
      await _tap(tester, find.byKey(const ValueKey('texttools-base64-decode')));
      expect(find.byKey(const ValueKey('texttools-error')), findsOneWidget);

      await _enterText(tester, 'texttools-input', 'a b/c?d=1&е');
      await _tap(tester, find.byKey(const ValueKey('texttools-url-encode')));
      expect(
        _selectableText(tester, 'texttools-output'),
        'a%20b%2Fc%3Fd%3D1%26%D0%B5',
      );

      await _enterText(tester, 'texttools-input', 'a%20b%2Fc%3Fd%3D1%26%D0%B5');
      await _tap(tester, find.byKey(const ValueKey('texttools-url-decode')));
      expect(_selectableText(tester, 'texttools-output'), 'a b/c?d=1&е');

      await _enterText(tester, 'texttools-input', '%ZZ');
      await _tap(tester, find.byKey(const ValueKey('texttools-url-decode')));
      expect(find.byKey(const ValueKey('texttools-error')), findsOneWidget);

      clipboard.value = 'Вставленный текст';
      await _tap(tester, find.byKey(const ValueKey('texttools-paste')));
      await _waitFor(
        tester,
        () => _textFieldText(tester, 'texttools-input') == 'Вставленный текст',
        reason: 'вставка из буфера',
      );
      expect(find.byKey(const ValueKey('texttools-error')), findsNothing);
      expect(
        find.byKey(const ValueKey('texttools-output-empty')),
        findsOneWidget,
      );

      await _tap(tester, find.byKey(const ValueKey('texttools-clear')));
      expect(_textFieldText(tester, 'texttools-input'), '');
      expect(_textByKey(tester, 'texttools-stat-chars'), '0');
      expect(
        find.byKey(const ValueKey('texttools-output-empty')),
        findsOneWidget,
      );

      // Проверка кодировки UTF-8 в статистике после очистки.
      await _enterText(tester, 'texttools-input', 'Привет  мир\nстрока');
      expect(_textByKey(tester, 'texttools-stat-bytes'), '33');
      expect(utf8.encode('Привет  мир\nстрока').length, 33);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'Утилиты: один заголовок без AppBar и отсутствие переполнений на 430/2.0',
    (tester) async {
      _setSurface(tester, const Size(430, 900));
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;

      final screens = <({String title, Widget widget})>[
        (title: 'Контрольные суммы', widget: const ChecksumToolScreen()),
        (title: 'QR-коды', widget: const QrToolScreen()),
        (
          title: 'Текстовые инструменты',
          widget: const TextToolsScreen(initialInput: 'Пример текста'),
        ),
      ];
      for (final screen in screens) {
        await tester.pumpWidget(_app(screen.widget));
        await tester.pump();
        expect(tester.takeException(), isNull, reason: screen.title);
        expect(find.text(screen.title), findsOneWidget, reason: screen.title);
        expect(find.byType(AppBar), findsNothing, reason: screen.title);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'Утилиты: на вложенном маршруте кнопка «Назад» и один заголовок',
    (tester) async {
      _setSurface(tester, const Size(900, 1000));
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  key: const ValueKey<String>('open-text-tools'),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const TextToolsScreen(),
                    ),
                  ),
                  child: const Text('Открыть'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey<String>('open-text-tools')));
      await tester.pumpAndSettle();
      expect(find.text('Текстовые инструменты'), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      final back = find.byKey(const ValueKey<String>('utilities-back-button'));
      expect(back, findsOneWidget);
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(find.text('Текстовые инструменты'), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('open-text-tools')),
        findsOneWidget,
      );
    },
  );
}
