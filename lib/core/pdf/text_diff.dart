/// Вид фрагмента в текстовом Diff.
enum TextDiffKind { equal, delete, insert }

/// Фрагмент результата сравнения текстов.
class TextDiffChunk {
  const TextDiffChunk(this.kind, this.text);

  final TextDiffKind kind;
  final String text;

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.name,
    'text': text,
  };
}

/// Результат посимвольного/пословного сравнения текстов (алгоритм Майерса).
class TextDiffResult {
  const TextDiffResult({
    required this.chunks,
    required this.addedChars,
    required this.removedChars,
    required this.totalChars,
    required this.mode,
  });

  final List<TextDiffChunk> chunks;
  final int addedChars;
  final int removedChars;
  final int totalChars;
  final TextDiffMode mode;

  bool get identical => addedChars == 0 && removedChars == 0;
  int get unchangedChars => totalChars - addedChars - removedChars;

  /// Доля совпадения 0..1 по символам.
  double get similarity {
    final denominator = totalChars + removedChars;
    if (denominator == 0) return 1.0;
    return (unchangedChars / denominator).clamp(0.0, 1.0);
  }

  /// Текстовый отчёт для сохранения рядом с результатом Diff.
  String toReport({String labelA = 'A', String labelB = 'B'}) {
    final buffer = StringBuffer()
      ..writeln('Сравнение документов: $labelA → $labelB')
      ..writeln(
        'Совпадение: ${(similarity * 100).toStringAsFixed(1)}% '
        '(+$addedChars / −$removedChars символов)',
      )
      ..writeln();
    for (final chunk in chunks) {
      switch (chunk.kind) {
        case TextDiffKind.equal:
          buffer.write(chunk.text);
        case TextDiffKind.delete:
          buffer.write('[-${chunk.text}-]');
        case TextDiffKind.insert:
          buffer.write('{+${chunk.text}+}');
      }
    }
    return buffer.toString();
  }
}

enum TextDiffMode { words, chars }

/// Сравнение текстовых слоёв документов.
abstract final class TextDiff {
  static final RegExp _wordPattern = RegExp(r'\s+|[^\s]+');

  static List<String> _tokenizeWords(String text) =>
      _wordPattern.allMatches(text).map((m) => m.group(0)!).toList();

  static List<String> _tokenizeChars(String text) =>
      text.runes.map(String.fromCharCode).toList();

  static TextDiffResult compare(
    String before,
    String after, {
    TextDiffMode mode = TextDiffMode.words,
  }) {
    final a = mode == TextDiffMode.words
        ? _tokenizeWords(before)
        : _tokenizeChars(before);
    final b = mode == TextDiffMode.words
        ? _tokenizeWords(after)
        : _tokenizeChars(after);
    final ops = _myers(a, b);
    final chunks = <TextDiffChunk>[];
    final buffer = StringBuffer();
    TextDiffKind? currentKind;
    var added = 0;
    var removed = 0;

    void flush() {
      final kind = currentKind;
      if (kind != null && buffer.isNotEmpty) {
        chunks.add(TextDiffChunk(kind, buffer.toString()));
        buffer.clear();
      }
    }

    for (final op in ops) {
      if (currentKind != null && currentKind != op.kind) {
        flush();
      }
      currentKind = op.kind;
      buffer.write(op.token);
      if (op.kind == TextDiffKind.insert) added += op.token.length;
      if (op.kind == TextDiffKind.delete) removed += op.token.length;
    }
    flush();
    return TextDiffResult(
      chunks: chunks,
      addedChars: added,
      removedChars: removed,
      totalChars: before.length,
      mode: mode,
    );
  }

  static List<_TokenOp> _myers(List<String> a, List<String> b) {
    final n = a.length;
    final m = b.length;
    if (n == 0 && m == 0) return const <_TokenOp>[];
    if (n == 0) {
      return b.map((t) => _TokenOp(TextDiffKind.insert, t)).toList();
    }
    if (m == 0) {
      return a.map((t) => _TokenOp(TextDiffKind.delete, t)).toList();
    }
    final max = n + m;
    final offset = max;
    final v = List<int>.filled(2 * max + 1, 0);
    final trace = <List<int>>[];

    var foundD = -1;
    for (var d = 0; d <= max; d++) {
      trace.add(List<int>.of(v));
      for (var k = -d; k <= d; k += 2) {
        int x;
        if (k == -d || (k != d && v[k - 1 + offset] < v[k + 1 + offset])) {
          x = v[k + 1 + offset];
        } else {
          x = v[k - 1 + offset] + 1;
        }
        var y = x - k;
        while (x < n && y < m && a[x] == b[y]) {
          x++;
          y++;
        }
        v[k + offset] = x;
        if (x >= n && y >= m) {
          foundD = d;
          break;
        }
      }
      if (foundD >= 0) break;
    }

    final reversed = <_TokenOp>[];
    var x = n;
    var y = m;
    for (var d = foundD; d > 0; d--) {
      final prev = trace[d];
      final k = x - y;
      int prevK;
      if (k == -d || (k != d && prev[k - 1 + offset] < prev[k + 1 + offset])) {
        prevK = k + 1;
      } else {
        prevK = k - 1;
      }
      final prevX = prev[prevK + offset];
      final prevY = prevX - prevK;
      while (x > prevX && y > prevY) {
        reversed.add(_TokenOp(TextDiffKind.equal, a[x - 1]));
        x--;
        y--;
      }
      if (x == prevX) {
        reversed.add(_TokenOp(TextDiffKind.insert, b[y - 1]));
        y--;
      } else {
        reversed.add(_TokenOp(TextDiffKind.delete, a[x - 1]));
        x--;
      }
    }
    while (x > 0 && y > 0 && a[x - 1] == b[y - 1]) {
      reversed.add(_TokenOp(TextDiffKind.equal, a[x - 1]));
      x--;
      y--;
    }
    while (x > 0) {
      reversed.add(_TokenOp(TextDiffKind.delete, a[x - 1]));
      x--;
    }
    while (y > 0) {
      reversed.add(_TokenOp(TextDiffKind.insert, b[y - 1]));
      y--;
    }
    return reversed.reversed.toList(growable: false);
  }
}

class _TokenOp {
  const _TokenOp(this.kind, this.token);

  final TextDiffKind kind;
  final String token;
}
