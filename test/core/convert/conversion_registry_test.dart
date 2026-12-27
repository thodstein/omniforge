import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/convert/conversion_registry.dart';

void main() {
  test('normalizeExtension и алиасы', () {
    expect(ConversionRegistry.normalizeExtension('JPEG'), 'jpg');
    expect(ConversionRegistry.normalizeExtension('.markdown'), 'md');
    expect(ConversionRegistry.normalizeExtension(' yml '), 'yaml');
    expect(ConversionRegistry.normalizeExtension('htm'), 'html');
    expect(ConversionRegistry.normalizeExtension('3cx.wav'), '3cx.wav');
    expect(ConversionRegistry.normalizeExtension('h264.mp4'), 'h264.mp4');
    expect(ConversionRegistry.normalizeExtension('unknown'), 'unknown');
    expect(ConversionRegistry.normalizeExtension('...'), '');
  });

  test('extensionOfPath и baseNameWithoutExtension', () {
    expect(ConversionRegistry.extensionOfPath(r'C:\Docs\Отчёт.PDF'), 'pdf');
    expect(ConversionRegistry.extensionOfPath('/tmp/readme.markdown'), 'md');
    expect(ConversionRegistry.extensionOfPath('archive.tar.gz'), 'gz');
    expect(ConversionRegistry.extensionOfPath('call.3cx.wav'), 'wav');
    expect(ConversionRegistry.extensionOfPath('noext'), '');
    expect(ConversionRegistry.extensionOfPath('.hidden'), '');
    expect(ConversionRegistry.extensionOfPath('trailing.'), '');
    expect(
      ConversionRegistry.baseNameWithoutExtension(r'C:\Docs\Отчёт.final.pdf'),
      'Отчёт.final',
    );
  });

  test('курируемые маршруты: реестр не пуст и без дублей', () {
    expect(ConversionRegistry.routes.length, greaterThan(150));
    final keys = <String>{};
    for (final route in ConversionRegistry.routes) {
      expect(
        keys.add(
          '${route.inputExtension}|${route.outputExtension}|${route.converterId}',
        ),
        isTrue,
        reason: 'дубль маршрута $route',
      );
      expect(route.inputExtension, isNot(contains('.')));
      expect(route.inputExtension, isNot(startsWith('.')));
      expect(route.inputExtension, isNot(route.outputExtension));
      expect(route.priority, greaterThanOrEqualTo(0));
    }
  });

  test('офисные документы: LibreOffice приоритетнее Pandoc', () {
    final docxPdf = ConversionRegistry.routesFor('docx', 'pdf');
    expect(docxPdf.first.converterId, ConverterIds.libreOffice);
    expect(docxPdf.first.category, ConversionCategory.office);
    expect(
      ConversionRegistry.routesFor('docx', 'md').single.converterId,
      ConverterIds.pandoc,
    );
    expect(
      ConversionRegistry.targetsFor('docx'),
      containsAll(<String>['pdf', 'md', 'docx'.replaceAll('docx', 'odt')]),
    );
    expect(ConversionRegistry.targetsFor('pptx'), contains('pdf'));
    expect(ConversionRegistry.targetsFor('xlsx'), contains('csv'));
    expect(ConversionRegistry.targetsFor('xlsx'), contains('pdf'));
    // Pandoc не предлагает PDF.
    expect(ConversionRegistry.routesFor('md', 'pdf'), isEmpty);
  });

  test('книги: EPUB/FB2 → книги и офисные форматы', () {
    expect(
      ConversionRegistry.targetsFor('epub'),
      containsAll(<String>['md', 'txt', 'html', 'pdf', 'docx']),
    );
    expect(
      ConversionRegistry.routesFor('epub', 'pdf').first.converterId,
      ConverterIds.book,
    );
    expect(
      ConversionRegistry.routesFor('epub', 'md').first.converterId,
      ConverterIds.book,
    );
    expect(
      ConversionRegistry.routesFor('fb2', 'docx').single.converterId,
      ConverterIds.pandoc,
    );
    expect(
      ConversionRegistry.routesFor('djvu', 'pdf').single.converterId,
      ConverterIds.djvuLibre,
    );
    expect(ConversionRegistry.targetsFor('djvu'), <String>['pdf', 'tiff']);
  });

  test('медиа: аудио/видео и псевдо-цели, без h266', () {
    final mp4Targets = ConversionRegistry.targetsFor('mp4');
    expect(
      mp4Targets,
      containsAll(<String>[
        'mkv',
        'webm',
        'h264.mp4',
        'h265.mkv',
        'av1.mp4',
        'mp3',
        '3cx.wav',
        'wav',
      ]),
    );
    expect(mp4Targets, isNot(contains('mp4')));
    expect(
      ConversionRegistry.routesFor('mp4', 'h264.mp4').single.converterId,
      ConverterIds.ffmpeg,
    );
    expect(
      ConversionRegistry.targetsFor('mp3'),
      containsAll(<String>['wav', 'flac', 'm4a', 'opus', '3cx.wav']),
    );
    expect(ConversionRegistry.targetsFor('mp3'), isNot(contains('mp3')));
    expect(ConversionRegistry.routesFor('mp3', 'mp4'), isNotEmpty);
    final allTargets = ConversionRegistry.outputExtensions;
    expect(allTargets.where((t) => t.contains('h266')), isEmpty);
    expect(ConversionRegistry.isCompositeTarget('h264.mp4'), isTrue);
    expect(ConversionRegistry.isCompositeTarget('mp4'), isFalse);
  });

  test('PDF: PDF → TXT/MD/HTML через pdf-text', () {
    final targets = ConversionRegistry.targetsFor('pdf');
    expect(targets, containsAll(<String>['txt', 'md', 'html']));
    expect(targets, hasLength(3));
    for (final target in <String>['txt', 'md', 'html']) {
      final routes = ConversionRegistry.routesFor('pdf', target);
      expect(routes, hasLength(1), reason: 'pdf→$target');
      expect(routes.single.converterId, ConverterIds.pdfText);
      expect(routes.single.category, ConversionCategory.document);
      expect(routes.single.priority, 5);
    }
    expect(ConversionRegistry.inputExtensions, contains('pdf'));
    expect(
      ConversionRegistry.categoryFor('pdf', 'md'),
      ConversionCategory.document,
    );
    expect(ConversionRegistry.routesFor('pdf', 'docx'), isEmpty);
    expect(ConversionRegistry.categoryFor('docx', 'zip'), isNull);
    expect(ConversionRegistry.targetsFor('unknown'), isEmpty);
  });

  test('данные, почта, контакты и календари', () {
    for (final from in <String>['json', 'yaml', 'xml', 'csv', 'tsv', 'xlsx']) {
      final targets = ConversionRegistry.targetsFor(from);
      for (final to in <String>['json', 'yaml', 'xml', 'csv', 'tsv', 'xlsx']) {
        if (from == to) {
          expect(targets, isNot(contains(to)));
        } else {
          expect(targets, contains(to), reason: '$from→$to');
          expect(
            ConversionRegistry.routesFor(from, to).first.converterId,
            ConverterIds.data,
          );
        }
      }
    }
    expect(
      ConversionRegistry.targetsFor('EML'),
      containsAll(<String>['pdf', 'html', 'txt']),
    );
    expect(
      ConversionRegistry.categoryFor('eml', 'pdf'),
      ConversionCategory.email,
    );
    expect(
      ConversionRegistry.routesFor('vcf', 'xlsx').single.converterId,
      ConverterIds.vcard,
    );
    expect(
      ConversionRegistry.routesFor('ics', 'csv').single.converterId,
      ConverterIds.ics,
    );
    expect(ConversionRegistry.categoryFor('docx', 'zip'), isNull);
    expect(ConversionRegistry.targetsFor('unknown'), isEmpty);
  });
}
