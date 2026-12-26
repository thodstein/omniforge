import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/books/book_document.dart';
import 'package:omniforge/core/books/epub_reader.dart';
import 'package:path/path.dart' as p;

Uint8List _bytes(String value) => Uint8List.fromList(utf8.encode(value));

Uint8List _buildEpub(Map<String, List<int>> entries) {
  final archive = Archive();
  for (final entry in entries.entries) {
    archive.add(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

const String _containerXml = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';

const String _opf3 = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Тестовая книга</dc:title>
    <dc:creator>Иван Автор</dc:creator>
    <dc:creator>Пётр Соавтор</dc:creator>
    <dc:language>ru</dc:language>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="ch1" href="text/chapter1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="text/chapter2.xhtml" media-type="application/xhtml+xml"/>
    <item id="pic" href="images/pic.png" media-type="image/png"/>
    <item id="cover-img" href="images/cover.png" media-type="image/png" properties="cover-image"/>
    <item id="css" href="styles/book.css" media-type="text/css"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
  </spine>
</package>''';

const String _navXhtml = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
  <head><title>Навигация</title></head>
  <body>
    <nav epub:type="toc">
      <ol>
        <li><a href="text/chapter1.xhtml">Глава первая</a></li>
        <li><a href="text/chapter2.xhtml#start">Глава вторая</a></li>
      </ol>
    </nav>
  </body>
</html>''';

const String _chapter1 = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Заголовок главы 1</title></head>
  <body>
    <h1>Заголовок главы 1</h1>
    <p>Текст <strong>первой</strong> главы.</p>
    <script>alert("bad")</script>
    <style>p { color: red; }</style>
  </body>
</html>''';

const String _chapter2 = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Вторая</title></head>
  <body>
    <p>Вторая глава и <em>курсив</em>.</p>
    <p><img src="../images/pic.png" alt="Картинка"/></p>
  </body>
</html>''';

void main() {
  late Directory sandbox;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_epub_test_');
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  Future<File> writeBook(String name, List<int> bytes) async {
    final file = File(p.join(sandbox.path, name));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Map<String, List<int>> epub3Entries() => <String, List<int>>{
    'mimetype': utf8.encode('application/epub+zip'),
    'META-INF/container.xml': _bytes(_containerXml),
    'OEBPS/content.opf': _bytes(_opf3),
    'OEBPS/nav.xhtml': _bytes(_navXhtml),
    'OEBPS/text/chapter1.xhtml': _bytes(_chapter1),
    'OEBPS/text/chapter2.xhtml': _bytes(_chapter2),
    'OEBPS/images/pic.png': const <int>[0x89, 0x50, 0x4E, 0x47, 1, 2, 3],
    'OEBPS/images/cover.png': const <int>[0x89, 0x50, 0x4E, 0x47, 9, 8],
    'OEBPS/styles/book.css': utf8.encode('p{}'),
  };

  test('EPUB 3: метаданные, NAV-оглавление, главы, активы и обложка', () async {
    final file = await writeBook('book3.epub', _buildEpub(epub3Entries()));
    final book = await EpubReader.read(file);

    expect(book.sourceFormat, 'epub');
    expect(book.title, 'Тестовая книга');
    expect(book.authors, <String>['Иван Автор', 'Пётр Соавтор']);
    expect(book.language, 'ru');
    expect(book.authorLine, 'Иван Автор, Пётр Соавтор');
    expect(book.chapters, hasLength(2));
    expect(book.chapters.map((chapter) => chapter.title).toList(), <String>[
      'Глава первая',
      'Глава вторая',
    ]);

    final first = book.chapters[0];
    expect(first.html, contains('<p>'));
    expect(first.text, contains('Заголовок главы 1'));
    expect(first.text, contains('Текст первой главы.'));
    expect(first.text, isNot(contains('alert')));
    expect(first.text, isNot(contains('color: red')));
    expect(first.markdownBody, contains('**первой**'));
    expect(first.markdownBody, isNot(contains('alert')));

    final second = book.chapters[1];
    expect(second.text, contains('Вторая глава и курсив.'));
    expect(second.text, contains('Картинка'));
    expect(second.markdownBody, contains('*курсив*'));

    expect(book.assets, hasLength(2));
    expect(
      book.assets.map((asset) => asset.path),
      containsAll(<String>['OEBPS/images/pic.png', 'OEBPS/images/cover.png']),
    );
    final pic = book.assets.firstWhere(
      (asset) => asset.path == 'OEBPS/images/pic.png',
    );
    expect(pic.mediaType, 'image/png');
    expect(pic.bytes, <int>[0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);
    expect(pic.isImage, isTrue);
    expect(book.coverAssetPath, 'OEBPS/images/cover.png');
    expect(book.coverAsset?.path, 'OEBPS/images/cover.png');

    final markdown = book.toMarkdown();
    expect(markdown, contains('# Тестовая книга'));
    expect(markdown, contains('## Глава первая'));
    expect(markdown, contains('**первой**'));
    expect(markdown, isNot(contains('alert')));
  });

  test('EPUB 2: заголовки глав из NCX (spine toc)', () async {
    const opf2 = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Книга NCX</dc:title>
    <dc:creator>Автор NCX</dc:creator>
    <dc:language>ru</dc:language>
    <meta name="cover" content="cover-img"/>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="cover-img" href="cover.png" media-type="image/png"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
  </spine>
</package>''';

    const containerRoot = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';

    const ncx = '''<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <navMap>
    <navPoint id="p1" playOrder="1">
      <navLabel><text>Из NCX 1</text></navLabel>
      <content src="ch1.xhtml"/>
    </navPoint>
    <navPoint id="p2" playOrder="2">
      <navLabel><text>Из NCX 2</text></navLabel>
      <content src="ch2.xhtml#top"/>
    </navPoint>
  </navMap>
</ncx>''';

    const chapter = '''<html xmlns="http://www.w3.org/1999/xhtml"><head><title>T</title></head>
<body><p>Текст главы.</p></body></html>''';

    final file = await writeBook(
      'book2.epub',
      _buildEpub(<String, List<int>>{
        'META-INF/container.xml': _bytes(containerRoot),
        'content.opf': _bytes(opf2),
        'toc.ncx': _bytes(ncx),
        'ch1.xhtml': _bytes(chapter),
        'ch2.xhtml': _bytes(chapter),
        'cover.png': const <int>[1, 2, 3],
      }),
    );
    final book = await EpubReader.read(file);
    expect(book.title, 'Книга NCX');
    expect(book.chapters.map((chapter) => chapter.title).toList(), <String>[
      'Из NCX 1',
      'Из NCX 2',
    ]);
    expect(book.chapters[0].text, contains('Текст главы.'));
    expect(book.coverAssetPath, 'cover.png');
    expect(book.authorLine, 'Автор NCX');
    expect(book.language, 'ru');
  });

  test('без оглавления заголовок главы берётся из h1/head title', () async {
    const opf = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Без TOC</dc:title>
  </metadata>
  <manifest>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
  </spine>
</package>''';
    const containerRoot = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';
    const htmlWithH1 =
        '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Из title</title></head>'
        '<body><h2>Из h2</h2><p>Текст.</p></body></html>';
    const htmlWithTitle =
        '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Из title</title></head>'
        '<body><p>Текст два.</p></body></html>';
    final file = await writeBook(
      'notoc.epub',
      _buildEpub(<String, List<int>>{
        'META-INF/container.xml': _bytes(containerRoot),
        'content.opf': _bytes(opf),
        'ch1.xhtml': _bytes(htmlWithH1),
        'ch2.xhtml': _bytes(htmlWithTitle),
      }),
    );
    final book = await EpubReader.read(file);
    expect(book.title, 'Без TOC');
    expect(book.authors, isEmpty);
    expect(book.language, isNull);
    expect(book.chapters.map((chapter) => chapter.title).toList(), <String>[
      'Из h2',
      'Из title',
    ]);
    expect(book.assets, isEmpty);
    expect(book.coverAssetPath, isNull);
  });

  test('ошибки: отсутствующий файл и не-ZIP', () async {
    await expectLater(
      EpubReader.read(File(p.join(sandbox.path, 'missing.epub'))),
      throwsA(
        isA<BookFormatException>().having(
          (error) => error.message,
          'message',
          contains('не найден'),
        ),
      ),
    );
    final broken = await writeBook('broken.epub', <int>[1, 2, 3, 4, 5]);
    await expectLater(
      EpubReader.read(broken),
      throwsA(
        isA<BookFormatException>().having(
          (error) => error.message,
          'message',
          contains('ZIP'),
        ),
      ),
    );
  });

  test('ошибки: нет container.xml / OPF / spine / файла главы', () async {
    final noContainer = await writeBook(
      'nocontainer.epub',
      _buildEpub(<String, List<int>>{'readme.txt': utf8.encode('x')}),
    );
    await expectLater(
      EpubReader.read(noContainer),
      throwsA(
        isA<BookFormatException>().having(
          (error) => error.message,
          'message',
          contains('container.xml'),
        ),
      ),
    );

    const containerMissingOpf = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/missing.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>''';
    final missingOpf = await writeBook(
      'missingopf.epub',
      _buildEpub(<String, List<int>>{
        'META-INF/container.xml': _bytes(containerMissingOpf),
      }),
    );
    await expectLater(
      EpubReader.read(missingOpf),
      throwsA(
        isA<BookFormatException>().having(
          (error) => error.message,
          'message',
          contains('OPF'),
        ),
      ),
    );

    const opfNoSpine = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>T</dc:title></metadata>
  <manifest><item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine></spine>
</package>''';
    final noSpine = await writeBook(
      'nospine.epub',
      _buildEpub(<String, List<int>>{
        'META-INF/container.xml': _bytes(_containerXml),
        'OEBPS/content.opf': _bytes(opfNoSpine),
        'OEBPS/ch1.xhtml': _bytes('<html><body><p>x</p></body></html>'),
      }),
    );
    await expectLater(
      EpubReader.read(noSpine),
      throwsA(
        isA<BookFormatException>().having(
          (error) => error.message,
          'message',
          contains('spine'),
        ),
      ),
    );

    const opfMissingChapter = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>T</dc:title></metadata>
  <manifest><item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine><itemref idref="ch1"/></spine>
</package>''';
    final missingChapter = await writeBook(
      'missingchapter.epub',
      _buildEpub(<String, List<int>>{
        'META-INF/container.xml': _bytes(_containerXml),
        'OEBPS/content.opf': _bytes(opfMissingChapter),
      }),
    );
    await expectLater(
      EpubReader.read(missingChapter),
      throwsA(
        isA<BookFormatException>().having(
          (error) => error.message,
          'message',
          contains('файл главы'),
        ),
      ),
    );

    final brokenOpf = await writeBook(
      'brokenopf.epub',
      _buildEpub(<String, List<int>>{
        'META-INF/container.xml': _bytes(_containerXml),
        'OEBPS/content.opf': _bytes('<package><metadata>'),
      }),
    );
    await expectLater(
      EpubReader.read(brokenOpf),
      throwsA(isA<BookFormatException>()),
    );
  });
}
