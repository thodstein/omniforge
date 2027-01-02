import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/image/image_annotations.dart';

img.Image _noiseImage({int width = 40, int height = 30}) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(
        x,
        y,
        (x * 37 + y * 17) % 256,
        (x * 11 + y * 53) % 256,
        (x * 7 + y * 29) % 256,
      );
    }
  }
  return image;
}

void main() {
  group('ImageAnnotationEditor', () {
    test('add/update/remove/clear и выделение', () {
      final editor = ImageAnnotationEditor();
      const first = ImageAnnotation(
        id: 'a',
        kind: ImageAnnotationKind.rectangle,
        x0: 1,
        y0: 1,
        x1: 10,
        y1: 10,
      );
      expect(editor.add(first), isTrue);
      expect(editor.annotations, hasLength(1));
      expect(editor.selectedId, 'a');
      expect(editor.selected?.id, 'a');

      final moved = first.copyWith(x1: 20, y1: 20);
      expect(editor.update(moved), isTrue);
      expect(editor.annotations.single.x1, 20);
      expect(editor.update(first.copyWith(id: 'missing')), isFalse);

      expect(editor.clear(), isTrue);
      expect(editor.annotations, isEmpty);
      expect(editor.selectedId, isNull);
      expect(editor.clear(), isFalse);
    });

    test(
      'undo/redo восстанавливают состояние и чистят redo при новом действии',
      () {
        final editor = ImageAnnotationEditor();
        const a = ImageAnnotation(
          id: 'a',
          kind: ImageAnnotationKind.line,
          x0: 0,
          y0: 0,
          x1: 5,
          y1: 5,
        );
        const b = ImageAnnotation(
          id: 'b',
          kind: ImageAnnotationKind.arrow,
          x0: 1,
          y0: 1,
          x1: 9,
          y1: 9,
        );
        editor.add(a);
        editor.add(b);
        expect(editor.undo(), isTrue);
        expect(editor.annotations.map((e) => e.id), <String>['a']);
        expect(editor.canRedo, isTrue);
        expect(editor.redo(), isTrue);
        expect(editor.annotations.map((e) => e.id), <String>['a', 'b']);

        editor.undo();
        editor.add(
          const ImageAnnotation(
            id: 'c',
            kind: ImageAnnotationKind.ellipse,
            x0: 2,
            y0: 2,
            x1: 8,
            y1: 8,
          ),
        );
        expect(editor.canRedo, isFalse);
        expect(editor.annotations.map((e) => e.id), <String>['a', 'c']);
        expect(editor.undo(), isTrue);
        expect(editor.undo(), isTrue);
        expect(editor.undo(), isFalse);
      },
    );

    test('лимиты: не более 200 аннотаций и 50 шагов undo', () {
      final editor = ImageAnnotationEditor();
      for (var i = 0; i < 250; i++) {
        editor.add(
          ImageAnnotation(
            id: 'n$i',
            kind: ImageAnnotationKind.rectangle,
            x0: i.toDouble(),
            y0: 0,
            x1: i + 1.0,
            y1: 1,
          ),
        );
      }
      expect(
        editor.annotations,
        hasLength(ImageAnnotationEditor.maxAnnotations),
      );
      var steps = 0;
      while (editor.undo()) {
        steps++;
      }
      expect(steps, ImageAnnotationEditor.maxUndo);
    });

    test('JSON: сериализация и устойчивость к мусору', () {
      final annotation = const ImageAnnotation(
        id: 'text-1',
        kind: ImageAnnotationKind.text,
        x0: 5,
        y0: 6,
        x1: 50,
        y1: 30,
        colorArgb: 0xFF00AAFF,
        strokeWidth: 4,
        text: 'Важно',
        fontSize: 28,
      );
      final raw = ImageAnnotationEditor(initial: <ImageAnnotation>[annotation])
          .toJson();
      final parsed = ImageAnnotationEditor.parseJson(raw);
      expect(parsed, hasLength(1));
      expect(parsed.single.kind, ImageAnnotationKind.text);
      expect(parsed.single.text, 'Важно');
      expect(parsed.single.colorArgb, 0xFF00AAFF);
      expect(parsed.single.fontSize, 28);

      expect(
        ImageAnnotationEditor.parseJson('{"annotations": "bad"}'),
        isEmpty,
      );
      expect(
        ImageAnnotationEditor.parseJson('[{"kind": "rectangle"}]'),
        isEmpty,
      );
      final messy = ImageAnnotationEditor.parseJson(
        '[{"id":"x","kind":"unknown","x0":"bad","pixelSize":1000}]',
      );
      expect(messy, hasLength(1));
      expect(messy.single.kind, ImageAnnotationKind.rectangle);
      expect(messy.single.pixelSize, 128);
    });
  });

  group('ImageAnnotations: растеризация', () {
    test('прямоугольник, линия, стрелка и эллипс меняют пиксели', () {
      final source = _noiseImage();
      final before = img.encodePng(source);
      final result = ImageAnnotations.renderOnImage(
        source,
        const <ImageAnnotation>[
          ImageAnnotation(
            id: 'r',
            kind: ImageAnnotationKind.rectangle,
            x0: 2,
            y0: 2,
            x1: 20,
            y1: 15,
            colorArgb: 0xFFFF0000,
            strokeWidth: 2,
          ),
          ImageAnnotation(
            id: 'e',
            kind: ImageAnnotationKind.ellipse,
            x0: 22,
            y0: 4,
            x1: 36,
            y1: 20,
            colorArgb: 0xFF00FF00,
          ),
          ImageAnnotation(
            id: 'l',
            kind: ImageAnnotationKind.line,
            x0: 1,
            y0: 25,
            x1: 15,
            y1: 25,
            colorArgb: 0xFF0000FF,
          ),
          ImageAnnotation(
            id: 'a',
            kind: ImageAnnotationKind.arrow,
            x0: 20,
            y0: 25,
            x1: 38,
            y1: 25,
            colorArgb: 0xFFFF00FF,
          ),
        ],
      );
      expect(img.encodePng(result), isNot(before));
      final pixel = result.getPixel(2, 2);
      expect(pixel.r.toInt(), 255);
      expect(pixel.g.toInt(), 0);
      expect(pixel.b.toInt(), 0);
      // Исходник не мутирован.
      expect(img.encodePng(source), before);
    });

    test('blur и pixelate меняют только область и не трогают остальное', () {
      final source = _noiseImage(width: 48, height: 32);
      const region = ImageAnnotation(
        id: 'b',
        kind: ImageAnnotationKind.pixelate,
        x0: 8,
        y0: 8,
        x1: 24,
        y1: 24,
        pixelSize: 8,
      );
      final result = ImageAnnotations.renderOnImage(
        source,
        const <ImageAnnotation>[region],
      );
      // Пиксели блока выровнены под средний цвет.
      final a = result.getPixel(8, 8);
      final b = result.getPixel(15, 15);
      expect(a.r, b.r);
      expect(a.g, b.g);
      expect(a.b, b.b);
      // Вне области изображение совпадает.
      final outsideBefore = source.getPixel(40, 4);
      final outsideAfter = result.getPixel(40, 4);
      expect(outsideAfter.r, outsideBefore.r);
      expect(outsideAfter.g, outsideBefore.g);
      expect(outsideAfter.b, outsideBefore.b);

      final blurred = ImageAnnotations.renderOnImage(
        source,
        const <ImageAnnotation>[
          ImageAnnotation(
            id: 'blur',
            kind: ImageAnnotationKind.blur,
            x0: 4,
            y0: 4,
            x1: 28,
            y1: 24,
            blurSigma: 4,
          ),
        ],
      );
      expect(img.encodePng(blurred), isNot(img.encodePng(result)));
    });

    test('highlight полупрозрачный, текст (ASCII) рисуется, кириллица пропускается', () {
      final source = _noiseImage(width: 80, height: 40);
      final highlighted = ImageAnnotations.renderOnImage(
        source,
        const <ImageAnnotation>[
          ImageAnnotation(
            id: 'h',
            kind: ImageAnnotationKind.highlight,
            x0: 0,
            y0: 0,
            x1: 20,
            y1: 20,
            colorArgb: 0xFFFFFF00,
          ),
        ],
      );
      expect(img.encodePng(highlighted), isNot(img.encodePng(source)));
      final withText = ImageAnnotations.renderOnImage(
        source,
        const <ImageAnnotation>[
          ImageAnnotation(
            id: 't',
            kind: ImageAnnotationKind.text,
            x0: 2,
            y0: 2,
            x1: 60,
            y1: 24,
            text: 'Note',
            colorArgb: 0xFFFFFFFF,
          ),
        ],
      );
      expect(img.encodePng(withText), isNot(img.encodePng(source)));
      final withCyrillic = ImageAnnotations.renderOnImage(
        source,
        const <ImageAnnotation>[
          ImageAnnotation(
            id: 't2',
            kind: ImageAnnotationKind.text,
            x0: 2,
            y0: 2,
            x1: 60,
            y1: 24,
            text: 'Заметка',
          ),
        ],
      );
      // Кириллица не рисуется растровым ядром — изображение не меняется.
      expect(img.encodePng(withCyrillic), img.encodePng(source));
    });

    test('renderPng, crop и вырожденные аннотации', () {
      final source = _noiseImage(width: 30, height: 20);
      final png = Uint8List.fromList(img.encodePng(source));
      final out = ImageAnnotations.renderPng(png, const <ImageAnnotation>[
        ImageAnnotation(
          id: 'zero',
          kind: ImageAnnotationKind.rectangle,
          x0: 100,
          y0: 100,
          x1: 200,
          y1: 200,
        ),
        ImageAnnotation(
          id: 'point',
          kind: ImageAnnotationKind.rectangle,
          x0: 5,
          y0: 5,
          x1: 5,
          y1: 5,
        ),
      ]);
      expect(out, isNotEmpty);
      final decoded = img.decodePng(out)!;
      expect(decoded.width, 30);

      final cropped = ImageAnnotations.crop(source, 5, 4, 10, 8);
      expect(cropped.width, 10);
      expect(cropped.height, 8);
      expect(ImageAnnotations.crop(source, 25, 15, 100, 100).width, 5);
      expect(
        () => ImageAnnotations.crop(source, 0, 0, 0, 5),
        throwsArgumentError,
      );
      expect(
        () => ImageAnnotations.renderPng(
          Uint8List.fromList(<int>[1, 2]),
          const [],
        ),
        throwsFormatException,
      );
    });

    test('clampedTo и isDegenerateFor', () {
      const item = ImageAnnotation(
        id: 'x',
        kind: ImageAnnotationKind.rectangle,
        x0: -10,
        y0: -5,
        x1: 50,
        y1: 40,
      );
      expect(item.isDegenerateFor(30, 30), isFalse);
      final clamped = item.clampedTo(30, 30);
      expect(clamped.x0, 0);
      expect(clamped.y0, 0);
      expect(clamped.x1, 30);
      expect(clamped.y1, 30);
      expect(item.isDegenerateFor(0, 30), isTrue);
      const far = ImageAnnotation(
        id: 'far',
        kind: ImageAnnotationKind.rectangle,
        x0: 100,
        y0: 100,
        x1: 120,
        y1: 120,
      );
      expect(far.isDegenerateFor(30, 30), isTrue);
    });
  });
}
