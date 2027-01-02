import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/content/format_catalog.dart';
import 'package:omniforge/core/convert/conversion_registry.dart';
import 'package:omniforge/engines/image/image_engine.dart';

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
    final docxMdRoutes = ConversionRegistry.routesFor('docx', 'md');
    expect(docxMdRoutes.first.converterId, ConverterIds.pandoc);
    expect(
      docxMdRoutes.map((route) => route.converterId),
      containsAll(<String>[
        ConverterIds.pandoc,
        ConverterIds.markdown,
        ConverterIds.libreOfficeMarkdown,
      ]),
    );
    expect(
      ConversionRegistry.targetsFor('docx'),
      containsAll(<String>['pdf', 'md', 'docx'.replaceAll('docx', 'odt')]),
    );
    expect(ConversionRegistry.targetsFor('pptx'), contains('pdf'));
    expect(ConversionRegistry.targetsFor('pptx'), contains('md'));
    expect(ConversionRegistry.targetsFor('xlsx'), contains('csv'));
    expect(ConversionRegistry.targetsFor('xlsx'), contains('pdf'));
    expect(ConversionRegistry.targetsFor('xlsx'), contains('md'));
    // Из Markdown: чистый Dart даёт PDF без XeLaTeX, Pandoc PDF не предлагает.
    final mdPdf = ConversionRegistry.routesFor('md', 'pdf');
    expect(mdPdf.single.converterId, ConverterIds.markdown);
    for (final target in <String>[
      'html',
      'txt',
      'pdf',
      'docx',
      'pptx',
      'epub',
      'fb2',
      'xlsx',
      'csv',
      'tsv',
    ]) {
      final routes = ConversionRegistry.routesFor('md', target);
      expect(routes, isNotEmpty, reason: 'md→$target');
      expect(
        routes.any((route) => route.converterId == ConverterIds.markdown),
        isTrue,
        reason: 'md→$target должен иметь Dart-маршрут',
      );
    }
    expect(
      ConversionRegistry.routesFor('md', 'pptx').first.converterId,
      ConverterIds.pandoc,
    );
    for (final input in <String>[
      'html',
      'docx',
      'pptx',
      'xlsx',
      'csv',
      'tsv',
      'json',
      'yaml',
      'xml',
      'txt',
      'eml',
      'msg',
    ]) {
      expect(
        ConversionRegistry.targetsFor(input),
        contains('md'),
        reason: '$input→md',
      );
    }
    expect(
      ConversionRegistry.routesFor('html', 'md').map((r) => r.converterId),
      containsAll(<String>[ConverterIds.pandoc, ConverterIds.markdown]),
    );
    expect(
      ConversionRegistry.routesFor('json', 'md').first.converterId,
      ConverterIds.markdown,
    );
    expect(
      ConversionRegistry.routesFor('xlsx', 'md').first.converterId,
      ConverterIds.markdown,
    );
    expect(
      ConversionRegistry.routesFor('pptx', 'md').map((r) => r.converterId),
      containsAll(<String>[
        ConverterIds.pandoc,
        ConverterIds.markdown,
        ConverterIds.libreOfficeMarkdown,
      ]),
    );
    expect(
      ConversionRegistry.routesFor('doc', 'md').single.converterId,
      ConverterIds.libreOfficeMarkdown,
    );
  });

  test('книги: EPUB/FB2/MOBI/AZW3 → книги и офисные форматы', () {
    expect(
      ConversionRegistry.targetsFor('epub'),
      containsAll(<String>['md', 'txt', 'html', 'pdf', 'docx']),
    );
    for (final book in <String>['epub', 'fb2', 'mobi', 'azw3', 'azw', 'prc']) {
      expect(
        ConversionRegistry.targetsFor(book),
        containsAll(<String>['md', 'txt', 'html', 'pdf']),
        reason: '$book → книги',
      );
      for (final target in <String>['md', 'txt', 'html', 'pdf']) {
        expect(
          ConversionRegistry.routesFor(book, target).first.converterId,
          ConverterIds.book,
          reason: '$book→$target',
        );
      }
    }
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

  test('медиа: аудио/видео и псевдо-цели, включая H.266/VVC', () {
    final mp4Targets = ConversionRegistry.targetsFor('mp4');
    expect(
      mp4Targets,
      containsAll(<String>[
        'mkv',
        'webm',
        'h264.mp4',
        'h265.mkv',
        'h266.mp4',
        'h266.mkv',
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
      ConversionRegistry.routesFor('mp4', 'h266.mp4').single.converterId,
      ConverterIds.ffmpeg,
    );
    expect(
      ConversionRegistry.routesFor('mkv', 'h266.mkv').single.converterId,
      ConverterIds.ffmpeg,
    );
    expect(
      ConversionRegistry.targetsFor('mp3'),
      containsAll(<String>['wav', 'flac', 'm4a', 'opus', '3cx.wav']),
    );
    expect(ConversionRegistry.targetsFor('mp3'), isNot(contains('mp3')));
    expect(ConversionRegistry.routesFor('mp3', 'mp4'), isNotEmpty);
    final allTargets = ConversionRegistry.outputExtensions;
    expect(allTargets.where((t) => t.contains('h266')), isNotEmpty);
    expect(ConversionRegistry.isCompositeTarget('h264.mp4'), isTrue);
    expect(ConversionRegistry.isCompositeTarget('h266.mp4'), isTrue);
    expect(ConversionRegistry.isCompositeTarget('h266.mkv'), isTrue);
    expect(ConversionRegistry.isCompositeTarget('mp4'), isFalse);
  });

  test('PDF: PDF → TXT/MD/HTML/DOCX/XLSX/EPUB через pdf-text', () {
    final targets = ConversionRegistry.targetsFor('pdf');
    expect(
      targets,
      containsAll(<String>['txt', 'md', 'html', 'docx', 'xlsx', 'epub']),
    );
    expect(targets, hasLength(6));
    for (final target in <String>[
      'txt',
      'md',
      'html',
      'docx',
      'xlsx',
      'epub',
    ]) {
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
    expect(
      ConversionRegistry.categoryFor('pdf', 'docx'),
      ConversionCategory.document,
    );
    expect(ConversionRegistry.routesFor('pdf', 'docx'), isNotEmpty);
    expect(ConversionRegistry.routesFor('pdf', 'xlsx'), isNotEmpty);
    expect(ConversionRegistry.routesFor('pdf', 'epub'), isNotEmpty);
    expect(ConversionRegistry.routesFor('pdf', 'zip'), isEmpty);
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

  test('изображения: маршруты image, категория и алиасы', () {
    expect(ConverterIds.image, 'image');
    expect(ConversionCategory.image.titleKey, 'convert.category.image');
    const inputs = <String>[
      'jpg',
      'png',
      'webp',
      'bmp',
      'tiff',
      'gif',
      'avif',
      'heic',
      'heif',
      'jxl',
      'ico',
      'tga',
      'ppm',
      'pgm',
      'pbm',
      'svg',
      'psd',
      'xcf',
      'raw',
      'cr2',
      'cr3',
      'nef',
      'arw',
      'dng',
      'orf',
      'rw2',
    ];
    const targets = <String>[
      'jpg',
      'png',
      'webp',
      'avif',
      'tiff',
      'bmp',
      'gif',
      'ico',
      'jxl',
    ];
    for (final input in inputs) {
      final available = ConversionRegistry.targetsFor(input);
      expect(
        available,
        containsAll(targets.where((target) => target != input)),
        reason: input,
      );
      expect(available, isNot(contains(input)), reason: '$input→$input');
      for (final target in targets) {
        if (target == input) continue;
        final routes = ConversionRegistry.routesFor(input, target);
        expect(routes, hasLength(1), reason: '$input→$target');
        expect(routes.single.converterId, ConverterIds.image);
        expect(routes.single.category, ConversionCategory.image);
      }
    }
    expect(ConversionRegistry.normalizeExtension('JPEG'), 'jpg');
    expect(ConversionRegistry.normalizeExtension('TIF'), 'tiff');
    expect(
      ConversionRegistry.routesFor('jpeg', 'png').single.converterId,
      ConverterIds.image,
    );
    expect(
      ConversionRegistry.routesFor('tif', 'webp').single.converterId,
      ConverterIds.image,
    );
    // Изображение → PDF остаётся за чистым Dart-конвертером image-pdf.
    expect(
      ConversionRegistry.routesFor('jpg', 'pdf').single.converterId,
      ConverterIds.imagePdf,
    );
    expect(
      ConversionRegistry.routesFor('jpg', 'pdf').single.category,
      ConversionCategory.document,
    );
    expect(
      ConversionRegistry.categoryFor('jpg', 'webp'),
      ConversionCategory.image,
    );
    expect(
      ConversionRegistry.inputExtensions,
      containsAll(<String>['jpg', 'png', 'avif', 'heic', 'tga', 'ppm']),
    );
    expect(
      ConversionRegistry.outputExtensions,
      containsAll(<String>['avif', 'ico', 'jxl']),
    );
  });

  test(
    'изображения: RAW/SVG/PSD/XCF читаются ImageMagick и дают image-цели',
    () {
      const rawAndVectorInputs = <String>[
        'svg',
        'psd',
        'xcf',
        'raw',
        'cr2',
        'cr3',
        'nef',
        'arw',
        'dng',
        'orf',
        'rw2',
      ];
      const targets = <String>[
        'jpg',
        'png',
        'webp',
        'avif',
        'tiff',
        'bmp',
        'gif',
        'ico',
        'jxl',
      ];
      for (final input in rawAndVectorInputs) {
        expect(
          kCommonImageExtensions,
          contains(input),
          reason: '$input должен поддерживаться ImageMagick как вход',
        );
        expect(
          ConversionRegistry.inputExtensions,
          contains(input),
          reason: '$input должен быть во входных расширениях реестра',
        );
        for (final target in targets) {
          final routes = ConversionRegistry.routesFor(input, target);
          expect(routes, hasLength(1), reason: '$input→$target');
          expect(routes.single.converterId, ConverterIds.image);
          expect(routes.single.category, ConversionCategory.image);
          expect(routes.single.priority, 10);
        }
      }
    },
  );

  test('format_catalog: неархивные семейства покрыты ConversionRegistry', () {
    for (final family in kFormatFamilies) {
      // Архивы конвертируются заданиями archive.create/extract, а не
      // конвертером convert.file, поэтому в ConversionRegistry их нет.
      if (family.id == 'archives') continue;
      for (final input in family.inputs) {
        final normalized = ConversionRegistry.normalizeExtension(input);
        expect(
          ConversionRegistry.inputExtensions,
          contains(normalized),
          reason: '${family.id}: вход «$input» отсутствует в реестре',
        );
      }
      for (final output in family.outputs) {
        final normalized = ConversionRegistry.normalizeExtension(output);
        expect(
          ConversionRegistry.outputExtensions,
          contains(normalized),
          reason: '${family.id}: выход «$output» отсутствует в реестре',
        );
      }
    }
  });

  test('format_catalog: изображения (кроме pdf) — цели image-конвертера', () {
    final images = kFormatFamilies.singleWhere(
      (family) => family.id == 'images',
    );
    const imageTargets = <String>{
      'jpg',
      'png',
      'webp',
      'avif',
      'tiff',
      'bmp',
      'gif',
      'ico',
      'jxl',
    };
    for (final input in images.inputs) {
      final normalized = ConversionRegistry.normalizeExtension(input);
      expect(
        ConversionRegistry.targetsFor(normalized),
        containsAll(imageTargets.where((target) => target != normalized)),
        reason: '$input → image-цели',
      );
    }
    for (final output in images.outputs) {
      final normalized = ConversionRegistry.normalizeExtension(output);
      if (normalized == 'pdf') {
        // PDF из растровых изображений делает чистый Dart image-pdf.
        expect(
          ConversionRegistry.routesFor('jpg', 'pdf').single.converterId,
          ConverterIds.imagePdf,
        );
        continue;
      }
      expect(imageTargets, contains(normalized));
    }
  });

  test('медиа: новые контейнеры и аудиоформаты FFmpeg', () {
    for (final target in <String>[
      'wmv',
      'flv',
      'ts',
      'm4v',
      'mpg',
      'mpeg',
      '3gp',
      'm2ts',
      'ogv',
      '3g2',
    ]) {
      expect(
        ConversionRegistry.targetsFor('mp4'),
        contains(target),
        reason: 'mp4→$target',
      );
      expect(
        ConversionRegistry.routesFor('mp4', target).single.converterId,
        ConverterIds.ffmpeg,
        reason: 'mp4→$target',
      );
    }
    for (final input in <String>['mts', 'm2ts', '3g2', 'ogv', 'wmv']) {
      expect(
        ConversionRegistry.routesFor(input, 'mp4'),
        isNotEmpty,
        reason: '$input→mp4',
      );
      expect(
        ConversionRegistry.targetsFor(input),
        contains('h266.mp4'),
        reason: '$input→h266.mp4',
      );
    }
    for (final input in <String>['mpeg', 'mpg', 'ogv', 'm4v']) {
      expect(
        ConversionRegistry.targetsFor('mp4'),
        contains(input),
        reason: 'mp4→$input',
      );
    }
    for (final target in <String>['aiff', 'oga', 'wma', 'amr']) {
      expect(
        ConversionRegistry.targetsFor('mp3'),
        contains(target),
        reason: 'mp3→$target',
      );
      expect(
        ConversionRegistry.routesFor('mp3', target).single.converterId,
        ConverterIds.ffmpeg,
        reason: 'mp3→$target',
      );
    }
    expect(ConversionRegistry.normalizeExtension('aif'), 'aiff');
    expect(ConversionRegistry.targetsFor('wav'), contains('aiff'));
    expect(ConversionRegistry.targetsFor('aiff'), isNot(contains('aiff')));
    expect(ConversionRegistry.targetsFor('aiff'), contains('mp3'));
    expect(
      ConversionRegistry.routesFor('oga', 'mp3').single.converterId,
      ConverterIds.ffmpeg,
    );
    expect(
      ConversionRegistry.routesFor('ogv', 'h265.mkv').single.converterId,
      ConverterIds.ffmpeg,
    );
  });
}
