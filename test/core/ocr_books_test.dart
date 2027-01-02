import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/ocr/book_image_extractor.dart';
import 'package:path/path.dart' as p;

Uint8List _bytes(String value) => Uint8List.fromList(utf8.encode(value));

Uint8List _buildZip(Map<String, List<int>> entries) {
  final archive = Archive();
  for (final entry in entries.entries) {
    archive.add(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

Uint8List _png(int seed) {
  final image = img.Image(width: 4, height: 4, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(seed & 0xFF, 64, 128));
  return img.encodePng(image);
}

Uint8List _jpg(int seed) {
  final image = img.Image(width: 4, height: 4, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(seed & 0xFF, 96, 32));
  return img.encodeJpg(image);
}

const String _containerXml = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';

const String _epubOpf = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Книга с картинками</dc:title>
    <dc:language>ru</dc:language>
  </metadata>
  <manifest>
    <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="img-a" href="images/a.png" media-type="image/png"/>
    <item id="img-b" href="images/b.png" media-type="image/png"/>
    <item id="img-c" href="images/c.jpg" media-type="image/jpeg"/>
    <item id="cover" href="images/cover.png" media-type="image/png" properties="cover-image"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
  </spine>
</package>''';

const String _epubCh1 = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Глава 1</title></head>
  <body>
    <p>Текст главы.</p>
    <p><img src="../images/b.png" alt="B"/></p>
    <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">
      <image xlink:href="../images/a.png" width="10" height="10"/>
    </svg>
  </body>
</html>''';

const String _epubCh2 = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Глава 2</title></head>
  <body>
    <p><img src="../images/c.jpg"/></p>
  </body>
</html>''';

Map<String, List<int>> _epubEntries({
  required List<int> a,
  required List<int> b,
  required List<int> c,
  required List<int> cover,
}) {
  return <String, List<int>>{
    'mimetype': utf8.encode('application/epub+zip'),
    'META-INF/container.xml': _bytes(_containerXml),
    'OEBPS/content.opf': _bytes(_epubOpf),
    'OEBPS/text/ch1.xhtml': _bytes(_epubCh1),
    'OEBPS/text/ch2.xhtml': _bytes(_epubCh2),
    'OEBPS/images/a.png': a,
    'OEBPS/images/b.png': b,
    'OEBPS/images/c.jpg': c,
    'OEBPS/images/cover.png': cover,
  };
}

String _fb2Sample({
  required String pngBase64,
  required String jpgBase64,
  required String png2Base64,
}) {
  return '''<?xml version="1.0" encoding="UTF-8"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
  <description>
    <title-info>
      <book-title>FB2 с картинками</book-title>
      <lang>ru</lang>
    </title-info>
  </description>
  <body>
    <section>
      <title><p>Глава</p></title>
      <p>Текст.</p>
      <image l:href="#img1.png" alt="Первая"/>
    </section>
  </body>
  <binary id="img1.png" content-type="image/png">
$pngBase64
  </binary>
  <binary id="font.ttf" content-type="application/x-font-ttf">AAAA</binary>
  <binary id="img2.jpg" content-type="image/jpeg">$jpgBase64</binary>
  <binary id="img3.png">$png2Base64</binary>
</FictionBook>''';
}

/* ------------------------------------------------------- синтетический MOBI */

void _putU16(Uint8List data, int offset, int value) {
  data[offset] = (value >> 8) & 0xFF;
  data[offset + 1] = value & 0xFF;
}

void _putU32(Uint8List data, int offset, int value) {
  data[offset] = (value >> 24) & 0xFF;
  data[offset + 1] = (value >> 16) & 0xFF;
  data[offset + 2] = (value >> 8) & 0xFF;
  data[offset + 3] = value & 0xFF;
}

Uint8List _buildMobiRecord0({
  required int textLength,
  required int firstImage,
  required int lastContent,
}) {
  const headerLength = 232;
  final header = Uint8List(16 + headerLength);
  _putU16(header, 0, 1); // сжатие: нет
  _putU32(header, 4, textLength);
  _putU16(header, 8, 1); // текстовая запись одна
  _putU16(header, 10, 4096);
  _putU16(header, 12, 0); // без шифрования
  header.setRange(16, 20, ascii.encode('MOBI'));
  _putU32(header, 0x14, headerLength);
  _putU32(header, 0x1C, 65001); // UTF-8
  _putU32(header, 0x24, 6); // MOBI v6
  _putU32(header, 0x5C, 0x0419);
  _putU32(header, 0x68, 6);
  _putU32(header, 0x6C, firstImage);
  _putU32(header, 0x70, 0xFFFFFFFF);
  _putU32(header, 0x74, 0);
  _putU32(header, 0x80, 0);
  _putU16(header, 0xC0, 1);
  _putU16(header, 0xC2, lastContent);
  _putU32(header, 0x54, 16 + headerLength);
  _putU32(header, 0x58, 0);
  for (final offset in <int>[0xA8, 0xAC, 0xC8, 0xD0, 0xE0, 0xF4]) {
    _putU32(header, offset, 0xFFFFFFFF);
  }
  _putU32(header, 0xCC, 0);
  _putU32(header, 0xD4, 0);
  _putU32(header, 0xE4, 0);
  _putU32(header, 0xE8, 0);
  _putU32(header, 0xEC, 0);
  _putU16(header, 0xF2, 0);
  return header;
}

Uint8List _buildPdb(List<Uint8List> records) {
  final count = records.length;
  final headerSize = 78 + count * 8 + 2;
  var total = headerSize;
  for (final record in records) {
    total += record.length;
  }
  final out = Uint8List(total);
  final name = ascii.encode('Synthetic Book');
  out.setRange(0, name.length, name);
  out.setRange(60, 68, ascii.encode('BOOKMOBI'));
  _putU16(out, 76, count);
  var offset = headerSize;
  for (var i = 0; i < count; i++) {
    _putU32(out, 78 + i * 8, offset);
    offset += records[i].length;
  }
  var cursor = headerSize;
  for (final record in records) {
    out.setRange(cursor, cursor + record.length, record);
    cursor += record.length;
  }
  return out;
}

Uint8List _buildMobi({
  required List<int> pngBytes,
  required List<int> gifBytes,
}) {
  final html = utf8.encode(
    '<html><body><h1>Глава 1</h1><p>Текст книги.</p>'
    '<img recindex="00001" alt="Рисунок"/></body></html>',
  );
  final header = _buildMobiRecord0(
    textLength: html.length,
    firstImage: 2,
    lastContent: 3,
  );
  final gif = Uint8List.fromList(<int>[
    0x47,
    0x49,
    0x46,
    0x38,
    0x39,
    0x61,
    ...gifBytes,
  ]);
  return _buildPdb(<Uint8List>[
    header,
    Uint8List.fromList(html),
    Uint8List.fromList(pngBytes),
    gif,
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory sandbox;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_book_images_');
  });

  tearDown(() async {
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  Future<File> writeBook(String name, List<int> bytes) async {
    final file = File(p.join(sandbox.path, name));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  group('CBZ/ZIP', () {
    test(
      'изображения в алфавитном порядке путей, служебные файлы игнорируются',
      () async {
        final pageA = _png(1);
        final pageB = _png(2);
        final pageC = _jpg(3);
        final zip = _buildZip(<String, List<int>>{
          'b/page_02.png': pageB,
          'a/page_01.png': pageA,
          'c/page_03.jpg': pageC,
          'notes.txt': utf8.encode('не изображение'),
          '__MACOSX/._page_01.png': pageA,
          'a/._hidden.png': pageB,
        });
        final file = await writeBook('book.cbz', zip);
        final images = await BookImageExtractor.extract(file);
        expect(images, hasLength(3));
        expect(images.map((image) => image.pageIndex), <int>[0, 1, 2]);
        expect(images.map((image) => image.extension), <String>[
          'png',
          'png',
          'jpg',
        ]);
        expect(images.every((image) => image.bookName == 'book.cbz'), isTrue);
        expect(images[0].bytes, pageA);
        expect(images[1].bytes, pageB);
        expect(images[2].bytes, pageC);
      },
    );

    test('zip расширение тоже поддерживается как CBZ', () async {
      final page = _png(7);
      final file = await writeBook(
        'archive.zip',
        _buildZip(<String, List<int>>{'1.png': page}),
      );
      final images = await BookImageExtractor.extract(file);
      expect(images, hasLength(1));
      expect(images.single.bytes, page);
    });

    test('лимит 500 изображений: 501 файл — понятная ошибка', () async {
      final page = _png(5);
      final entries = <String, List<int>>{
        for (var i = 0; i < 501; i++)
          'page_${i.toString().padLeft(4, '0')}.png': page,
      };
      final file = await writeBook('many.cbz', _buildZip(entries));
      await expectLater(
        BookImageExtractor.extract(file),
        throwsA(
          isA<BookImageException>()
              .having((error) => error.message, 'message', contains('500'))
              .having(
                (error) => error.message,
                'message',
                contains('изображений'),
              ),
        ),
      );
    });

    test('пустой CBZ и повреждённый архив — понятные ошибки', () async {
      final empty = await writeBook(
        'empty.cbz',
        _buildZip(<String, List<int>>{'readme.txt': utf8.encode('текст')}),
      );
      await expectLater(
        BookImageExtractor.extract(empty),
        throwsA(
          isA<BookImageException>().having(
            (error) => error.message,
            'message',
            contains('не найдено изображений'),
          ),
        ),
      );

      final broken = await writeBook(
        'broken.cbz',
        utf8.encode('это не zip-архив'),
      );
      await expectLater(
        BookImageExtractor.extract(broken),
        throwsA(
          isA<BookImageException>().having(
            (error) => error.message,
            'message',
            contains('Не удалось открыть CBZ'),
          ),
        ),
      );
    });
  });

  group('EPUB', () {
    test(
      'порядок spine и <img>/<image> из xhtml; обложка вне spine не попадает',
      () async {
        final a = _png(11);
        final b = _png(12);
        final c = _jpg(13);
        final cover = _png(14);
        final file = await writeBook(
          'book.epub',
          _buildZip(_epubEntries(a: a, b: b, c: c, cover: cover)),
        );
        final images = await BookImageExtractor.extract(file);
        expect(images, hasLength(3));
        expect(images.map((image) => image.extension), <String>[
          'png',
          'png',
          'jpg',
        ]);
        expect(images[0].bytes, b, reason: 'первый <img> из ch1');
        expect(images[1].bytes, a, reason: '<image xlink:href> из ch1');
        expect(images[2].bytes, c, reason: '<img> из ch2');
        expect(images.map((image) => image.pageIndex), <int>[0, 1, 2]);
      },
    );

    test(
      'fallback без container.xml/OPF — все изображения по алфавиту',
      () async {
        final first = _png(21);
        final second = _png(22);
        final file = await writeBook(
          'loose.epub',
          _buildZip(<String, List<int>>{
            'mimetype': utf8.encode('application/epub+zip'),
            'images/z.png': second,
            'images/a.png': first,
            'text/ch.xhtml': utf8.encode(
              '<html><body>без ссылок</body></html>',
            ),
          }),
        );
        final images = await BookImageExtractor.extract(file);
        expect(images, hasLength(2));
        expect(images[0].bytes, first);
        expect(images[1].bytes, second);
      },
    );

    test('нет изображений — ошибка', () async {
      final file = await writeBook(
        'text_only.epub',
        _buildZip(<String, List<int>>{
          'mimetype': utf8.encode('application/epub+zip'),
          'META-INF/container.xml': _bytes(_containerXml),
        }),
      );
      await expectLater(
        BookImageExtractor.extract(file),
        throwsA(
          isA<BookImageException>().having(
            (error) => error.message,
            'message',
            contains('не найдено изображений'),
          ),
        ),
      );
    });
  });

  group('FB2', () {
    test(
      '<binary> base64 в порядке появления; не-изображения пропускаются',
      () async {
        final png = _png(31);
        final jpg = _jpg(32);
        final png2 = _png(33);
        final xml = _fb2Sample(
          pngBase64: base64Encode(png),
          jpgBase64: base64Encode(jpg),
          png2Base64: base64Encode(png2),
        );
        final file = await writeBook('book.fb2', utf8.encode(xml));
        final images = await BookImageExtractor.extract(file);
        expect(images, hasLength(3));
        expect(images.map((image) => image.extension), <String>[
          'png',
          'jpg',
          'png',
        ]);
        expect(images[0].bytes, png);
        expect(images[1].bytes, jpg);
        expect(images[2].bytes, png2, reason: 'content-type не указан — magic');
      },
    );

    test('битый base64 и книга без изображений — понятные ошибки', () async {
      final bad = await writeBook(
        'bad.fb2',
        utf8.encode(
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">'
          '<body><section><p>Текст</p></section></body>'
          '<binary id="bad.png" content-type="image/png">!!!не-base64!!!</binary>'
          '</FictionBook>',
        ),
      );
      await expectLater(
        BookImageExtractor.extract(bad),
        throwsA(
          isA<BookImageException>().having(
            (error) => error.message,
            'message',
            contains('base64'),
          ),
        ),
      );

      final empty = await writeBook(
        'empty.fb2',
        utf8.encode(
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">'
          '<body><section><p>Текст</p></section></body>'
          '</FictionBook>',
        ),
      );
      await expectLater(
        BookImageExtractor.extract(empty),
        throwsA(
          isA<BookImageException>().having(
            (error) => error.message,
            'message',
            contains('не найдено изображений'),
          ),
        ),
      );
    });
  });

  group('MOBI/AZW3', () {
    test('изображения из ресурсов MOBI в порядке записей', () async {
      final png = _png(41);
      final gifTail = <int>[1, 2, 3, 4, 5, 6, 7];
      final file = await writeBook(
        'book.mobi',
        _buildMobi(pngBytes: png, gifBytes: gifTail),
      );
      final images = await BookImageExtractor.extract(file);
      expect(images, hasLength(2));
      expect(images.map((image) => image.extension), <String>['png', 'gif']);
      expect(images[0].bytes, png);
      expect(images[1].bytes.sublist(0, 6), ascii.encode('GIF89a'));
      expect(images[1].bytes.sublist(6), gifTail);
      expect(images.map((image) => image.pageIndex), <int>[0, 1]);
    });

    test('повреждённый MOBI — понятная ошибка', () async {
      final file = await writeBook(
        'broken.mobi',
        utf8.encode('не Palm Database'),
      );
      await expectLater(
        BookImageExtractor.extract(file),
        throwsA(
          isA<BookImageException>().having(
            (error) => error.message,
            'message',
            contains('MOBI'),
          ),
        ),
      );
    });
  });

  group('XPS', () {
    test(
      'порядок изображений по FixedDocumentSequence → .fdoc → .fpage',
      () async {
        final a = _png(51);
        final b = _png(52);
        final unused = _png(53);
        const fdseq = '''<?xml version="1.0" encoding="UTF-8"?>
<FixedDocumentSequence xmlns="http://schemas.microsoft.com/xps/2005/06">
  <DocumentReference Source="/Docs/Doc1.fdoc"/>
</FixedDocumentSequence>''';
        const fdoc = '''<?xml version="1.0" encoding="UTF-8"?>
<FixedDocument xmlns="http://schemas.microsoft.com/xps/2005/06">
  <PageContent Source="Pages/Page2.fpage"/>
  <PageContent Source="Pages/Page1.fpage"/>
</FixedDocument>''';
        const page1 = '''<?xml version="1.0" encoding="UTF-8"?>
<FixedPage xmlns="http://schemas.microsoft.com/xps/2005/06" Width="816" Height="1056">
  <Path Data="M 0,0 L 10,10"/>
  <Image Source="../Images/b.png" Width="100" Height="100"/>
</FixedPage>''';
        const page2 = '''<?xml version="1.0" encoding="UTF-8"?>
<FixedPage xmlns="http://schemas.microsoft.com/xps/2005/06" Width="816" Height="1056">
  <Image Source="../Images/a.png" Width="100" Height="100"/>
</FixedPage>''';
        final file = await writeBook(
          'book.xps',
          _buildZip(<String, List<int>>{
            'FixedDocumentSequence.fdseq': _bytes(fdseq),
            'Docs/Doc1.fdoc': _bytes(fdoc),
            'Docs/Pages/Page1.fpage': _bytes(page1),
            'Docs/Pages/Page2.fpage': _bytes(page2),
            'Docs/Images/a.png': a,
            'Docs/Images/b.png': b,
            'Docs/Images/unused.png': unused,
          }),
        );
        final images = await BookImageExtractor.extract(file);
        expect(images, hasLength(2));
        expect(images[0].bytes, a, reason: 'Page2 идёт первой в .fdoc');
        expect(images[1].bytes, b);
        expect(images[0].pageIndex, 0);
        expect(images[1].pageIndex, 1);
      },
    );

    test('fallback без .fpage — изображения по алфавиту', () async {
      final first = _png(61);
      final second = _png(62);
      final file = await writeBook(
        'plain.xps',
        _buildZip(<String, List<int>>{
          'Resources/z.png': second,
          'Resources/a.png': first,
        }),
      );
      final images = await BookImageExtractor.extract(file);
      expect(images.map((image) => image.bytes).toList(), <Uint8List>[
        first,
        second,
      ]);
    });
  });

  group('общие проверки', () {
    test('неподдерживаемое расширение и отсутствующий файл', () async {
      final txt = await writeBook('note.txt', utf8.encode('текст'));
      await expectLater(
        BookImageExtractor.extract(txt),
        throwsA(
          isA<BookImageException>().having(
            (error) => error.message,
            'message',
            contains('не поддерживается'),
          ),
        ),
      );
      await expectLater(
        BookImageExtractor.extract(File(p.join(sandbox.path, 'nope.epub'))),
        throwsA(
          isA<BookImageException>().having(
            (error) => error.message,
            'message',
            contains('не найден'),
          ),
        ),
      );
      expect(BookImageExtractor.isSupportedExtension('.cbz'), isTrue);
      expect(BookImageExtractor.isSupportedExtension('EPUB'), isTrue);
      expect(BookImageExtractor.isSupportedExtension('docx'), isFalse);
    });

    test('extractBytes по расширению', () async {
      final page = _png(71);
      final images = await BookImageExtractor.extractBytes(
        _buildZip(<String, List<int>>{'1.png': page, '2.png': page}),
        bookName: 'memory.cbz',
        extension: 'cbz',
      );
      expect(images, hasLength(2));
      expect(images.every((image) => image.bookName == 'memory.cbz'), isTrue);
    });
  });
}
