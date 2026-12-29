import 'dart:convert';
import 'dart:typed_data';

import 'mail_charset.dart';

/// Ошибка декодирования compressed RTF (MS-OXRTFCP) или некорректного RTF.
class RtfDecodeException implements Exception {
  const RtfDecodeException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Результат преобразования RTF в читаемый текст и безопасный HTML.
class RtfDocument {
  const RtfDocument({required this.plainText, required this.html});

  final String plainText;
  final String html;
}

/// Декомпрессия потока compressed RTF (MS-OXRTFCP: LZFu и MELA).
///
/// Формат заголовка (16 байт, little-endian): `CompressedSize` (размер данных
/// после первых 4 байт заголовка, включая `RawSize`/тип/CRC, то есть
/// `12 + длина сжатых данных`), `RawSize`, тип `LZFu` (сжатый) или `MELA`
/// (несжатый), CRC-32 (не проверяется: встречаются файлы с неверным CRC,
/// а размер вывода жёстко ограничен `RawSize`).
abstract final class CompressedRtfCodec {
  static const int headerSize = 16;
  static const int _maxUncompressedBytes = 32 * 1024 * 1024;
  static const int _dictionarySize = 4096;
  static const int _initialDictionarySize = 207;

  /// Начальный словарь LZFu (207 байт) из MS-OXRTFCP, добивается пробелами
  /// до 4096 байт.
  static const String _initialDictionaryText =
      '{\\rtf1\\ansi\\mac\\deff0\\deftab720{\\fonttbl;}{\\f0\\fnil \\froman \\'
      'fswiss \\fmodern \\fscript \\fdecor MS Sans SerifSymbolArialTimes New '
      'RomanCourier{\\colortbl\\red0\\green0\\blue0\r\n\\par \\pard\\plain\\'
      'f0\\fs20\\b\\i\\u\\tab\\tx';

  /// Является ли поток обычным (несжатым) RTF, начинающимся с `{\rtf`.
  static bool isRawRtf(List<int> data) {
    var i = 0;
    if (data.length >= 3 &&
        (data[0] & 0xFF) == 0xEF &&
        (data[1] & 0xFF) == 0xBB &&
        (data[2] & 0xFF) == 0xBF) {
      i = 3;
    }
    while (i < data.length) {
      final b = data[i] & 0xFF;
      if (b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D) {
        i++;
      } else {
        break;
      }
    }
    if (i + 5 > data.length) return false;
    return (data[i] & 0xFF) == 0x7B &&
        (data[i + 1] & 0xFF) == 0x5C &&
        (data[i + 2] & 0xFF) == 0x72 &&
        (data[i + 3] & 0xFF) == 0x74 &&
        (data[i + 4] & 0xFF) == 0x66;
  }

  /// Декомпрессирует поток compressed RTF.
  ///
  /// Бросает [RtfDecodeException] на обрезанный/неподдерживаемый поток.
  static Uint8List decompress(List<int> input) {
    final data = input is Uint8List ? input : Uint8List.fromList(input);
    if (data.length < headerSize) {
      throw const RtfDecodeException('Поток compressed RTF короче 16 байт.');
    }
    final compressedSize = _readU32(data, 0);
    final rawSize = _readU32(data, 4);
    final type = String.fromCharCodes(<int>[
      data[8] & 0xFF,
      data[9] & 0xFF,
      data[10] & 0xFF,
      data[11] & 0xFF,
    ]);
    if (rawSize > _maxUncompressedBytes) {
      throw RtfDecodeException(
        'Compressed RTF слишком большой: $rawSize байт '
        '(лимит $_maxUncompressedBytes).',
      );
    }
    var contentEnd = data.length;
    if (compressedSize != 0) {
      if (compressedSize < 12) {
        throw const RtfDecodeException(
          'Некорректный заголовок compressed RTF: размер меньше 12 байт.',
        );
      }
      final expected = compressedSize - 12;
      if (expected > data.length - headerSize) {
        throw const RtfDecodeException(
          'Поток compressed RTF обрезан: данных меньше заявленного размера.',
        );
      }
      contentEnd = headerSize + expected;
    }
    if (type == 'MELA') {
      final available = contentEnd - headerSize;
      final length = rawSize < available ? rawSize : available;
      return Uint8List.sublistView(data, headerSize, headerSize + length);
    }
    if (type != 'LZFu') {
      throw RtfDecodeException(
        'Неподдерживаемый тип сжатия RTF «$type» '
        '(ожидается LZFu или MELA).',
      );
    }
    if (rawSize == 0) return Uint8List(0);

    final dictionary = Uint8List(_dictionarySize);
    final initial = ascii.encode(_initialDictionaryText);
    dictionary.setRange(0, initial.length, initial);
    for (var i = initial.length; i < _dictionarySize; i++) {
      dictionary[i] = 0x20;
    }
    var writeOffset = _initialDictionarySize;
    final output = BytesBuilder(copy: false);
    var pos = headerSize;
    var done = false;
    while (pos < contentEnd && output.length < rawSize && !done) {
      final control = data[pos] & 0xFF;
      pos++;
      for (
        var bit = 0;
        bit < 8 && pos < contentEnd && output.length < rawSize && !done;
        bit++
      ) {
        if (((control >> bit) & 1) == 0) {
          final byte = data[pos] & 0xFF;
          pos++;
          output.addByte(byte);
          dictionary[writeOffset] = byte;
          writeOffset = (writeOffset + 1) & 0xFFF;
        } else {
          if (pos + 1 >= contentEnd) {
            throw const RtfDecodeException(
              'Поток compressed RTF обрезан внутри токена словаря.',
            );
          }
          final token = ((data[pos] & 0xFF) << 8) | (data[pos + 1] & 0xFF);
          pos += 2;
          final offset = (token >> 4) & 0xFFF;
          final length = (token & 0xF) + 2;
          if (writeOffset == offset) {
            done = true;
            break;
          }
          for (var step = 0; step < length && output.length < rawSize; step++) {
            final byte = dictionary[(offset + step) & 0xFFF];
            output.addByte(byte);
            dictionary[writeOffset] = byte;
            writeOffset = (writeOffset + 1) & 0xFFF;
          }
        }
      }
    }
    return output.takeBytes();
  }

  static int _readU32(Uint8List data, int offset) {
    return (data[offset] & 0xFF) |
        ((data[offset + 1] & 0xFF) << 8) |
        ((data[offset + 2] & 0xFF) << 16) |
        ((data[offset + 3] & 0xFF) << 24);
  }
}

/// Разбор RTF в читаемый текст и безопасный HTML (чистый Dart, без процессов).
///
/// Поддерживаются параграфы, заголовки (эвристика по `\fs`/жирному),
/// `\par`, `\line`, `\tab`, `\b`/`\i`/`\ul`, группы и наследование стилей,
/// `\'hh` с кодовой страницей из `\ansicpg`, `\uN` с пропуском fallback по
/// `\ucN`, HTML-экранирование. Невидимые группы (`\fonttbl`, `\colortbl`,
/// `\stylesheet`, `\info`, `\pict`, `\object`, колонтитулы, `\*`-назначения,
/// `\fldinst` и т.п.) пропускаются; текст результата полей (`\fldrslt`)
/// сохраняется. Картинки, таблицы и формулы не рендерятся.
abstract final class RtfParser {
  /// Разбирает поток: compressed RTF (LZFu/MELA) или обычный `{\rtf...}`.
  static RtfDocument parseCompressed(List<int> data) {
    if (data.isEmpty) {
      throw const RtfDecodeException('Поток RTF пуст.');
    }
    if (CompressedRtfCodec.isRawRtf(data)) {
      return parseBytes(data);
    }
    final raw = CompressedRtfCodec.decompress(data);
    return parseBytes(raw);
  }

  /// Разбирает несжатый RTF из байтов.
  static RtfDocument parseBytes(List<int> bytes) {
    return _RtfReader(bytes).parse();
  }

  /// Извлекает только читаемый текст из несжатого RTF.
  static String toPlainText(List<int> bytes) => parseBytes(bytes).plainText;

  /// Преобразует несжатый RTF в безопасный HTML.
  static String toHtml(List<int> bytes) => parseBytes(bytes).html;
}

class _RtfState {
  bool bold = false;
  bool italic = false;
  bool underline = false;
  int fontSize = 24;
  int uc = 1;
  bool hidden = false;
  bool skip = false;
  bool htmlOnly = false;
  bool ignorableNext = false;

  _RtfState copy() {
    return _RtfState()
      ..bold = bold
      ..italic = italic
      ..underline = underline
      ..fontSize = fontSize
      ..uc = uc
      ..hidden = hidden
      ..skip = skip
      ..htmlOnly = htmlOnly;
  }
}

class _RtfRun {
  _RtfRun(
    this.text, {
    required this.bold,
    required this.italic,
    required this.underline,
  });

  String text;
  final bool bold;
  final bool italic;
  final bool underline;
}

class _RtfParagraph {
  final List<_RtfRun> runs = <_RtfRun>[];
  int maxFontSize = 0;

  String get text => runs.map((run) => run.text).join();

  bool get isEmpty => text.trim().isEmpty;
}

const Set<String> _ignoredDestinations = <String>{
  'fonttbl',
  'colortbl',
  'stylesheet',
  'info',
  'pict',
  'object',
  'objdata',
  'header',
  'headerl',
  'headerr',
  'headerf',
  'footer',
  'footerl',
  'footerr',
  'footerf',
  'listtable',
  'listoverridetable',
  'revtbl',
  'rsidtbl',
  'generator',
  'xmlnstbl',
  'themedata',
  'colorschememapping',
  'latentstyles',
  'datastore',
  'fldinst',
  'pntext',
  'pn',
  'pntxta',
  'pntxtb',
  'blipuid',
  'shp',
  'shpinst',
  'shppict',
  'nonshppict',
  'filetbl',
  'footnote',
  'bkmkstart',
  'bkmkend',
};

class _RtfReader {
  _RtfReader(List<int> input)
    : _data = input is Uint8List ? input : Uint8List.fromList(input);

  final Uint8List _data;
  int _pos = 0;
  String? _charset;
  final List<_RtfState> _stack = <_RtfState>[_RtfState()];
  final List<_RtfParagraph> _paragraphs = <_RtfParagraph>[];
  _RtfParagraph _current = _RtfParagraph();
  final List<int> _pendingBytes = <int>[];
  int _skipFallback = 0;

  _RtfState get _state => _stack.last;

  RtfDocument parse() {
    _detectCodepage();
    while (_pos < _data.length) {
      final byte = _data[_pos] & 0xFF;
      if (byte == 0x7B) {
        _flushBytes();
        _pos++;
        _stack.add(_state.copy());
        continue;
      }
      if (byte == 0x7D) {
        _flushBytes();
        _pos++;
        if (_stack.length > 1) _stack.removeLast();
        continue;
      }
      if (byte == 0x5C) {
        _pos++;
        _handleBackslash();
        continue;
      }
      _pos++;
      _handleLiteralByte(byte);
    }
    _flushBytes();
    _finishParagraph();
    return _buildDocument();
  }

  void _detectCodepage() {
    final probeLength = _data.length < 8192 ? _data.length : 8192;
    final probe = latin1.decode(
      Uint8List.sublistView(_data, 0, probeLength),
      allowInvalid: true,
    );
    final match = RegExp(r'\\ansicpg(\d+)').firstMatch(probe);
    if (match == null) return;
    final codepage = int.tryParse(match.group(1)!);
    if (codepage == null) return;
    final charset = _charsetForCodepage(codepage);
    if (charset != null) _charset = charset;
  }

  String? _charsetForCodepage(int codepage) {
    switch (codepage) {
      case 65001:
        return MailCharset.utf8Name;
      case 1251:
        return MailCharset.cp1251Name;
      case 1252:
        return MailCharset.cp1252Name;
      case 28591:
        return MailCharset.iso88591Name;
      case 28595:
        return MailCharset.iso88595Name;
      case 20866:
        return MailCharset.koi8rName;
      default:
        return null;
    }
  }

  void _handleLiteralByte(int byte) {
    if (byte == 0x0D || byte == 0x0A) return;
    if (_skipFallback > 0) {
      _skipFallback--;
      return;
    }
    final state = _state;
    if (state.ignorableNext) {
      state.skip = true;
      return;
    }
    if (state.skip || state.hidden || state.htmlOnly) return;
    _pendingBytes.add(byte);
  }

  void _handleHexEscape() {
    if (_pos + 2 >= _data.length) {
      _pos++;
      return;
    }
    final high = _hexValue(_data[_pos + 1] & 0xFF);
    final low = _hexValue(_data[_pos + 2] & 0xFF);
    if (high < 0 || low < 0) {
      _pos++;
      return;
    }
    _pos += 3;
    if (_skipFallback > 0) {
      _skipFallback--;
      return;
    }
    final state = _state;
    if (state.skip || state.hidden || state.htmlOnly) return;
    _pendingBytes.add((high << 4) | low);
  }

  void _handleBackslash() {
    if (_pos >= _data.length) return;
    final next = _data[_pos] & 0xFF;
    if (next == 0x27) {
      _handleHexEscape();
      return;
    }
    if (!_isAsciiLetter(next)) {
      _pos++;
      _handleControlSymbol(next);
      return;
    }
    final start = _pos;
    while (_pos < _data.length && _isAsciiLetter(_data[_pos] & 0xFF)) {
      _pos++;
    }
    final word = ascii
        .decode(Uint8List.sublistView(_data, start, _pos), allowInvalid: true)
        .toLowerCase();
    var sign = 1;
    if (_pos < _data.length && (_data[_pos] & 0xFF) == 0x2D) {
      sign = -1;
      _pos++;
    }
    var hasDigits = false;
    var value = 0;
    while (_pos < _data.length) {
      final digit = (_data[_pos] & 0xFF) - 0x30;
      if (digit < 0 || digit > 9) break;
      hasDigits = true;
      value = value * 10 + digit;
      if (value > 0x7FFFFFFF) value = 0x7FFFFFFF;
      _pos++;
    }
    final int? parameter = hasDigits ? sign * value : null;
    if (_pos < _data.length && (_data[_pos] & 0xFF) == 0x20) {
      _pos++;
    }
    if (word == 'bin') {
      final count = parameter ?? 0;
      final skipCount = count < 0 ? 0 : count;
      _pos += skipCount;
      if (_pos > _data.length) _pos = _data.length;
      return;
    }
    _flushBytes();
    _handleControlWord(word, parameter);
  }

  void _handleControlSymbol(int symbol) {
    final state = _state;
    switch (symbol) {
      case 0x5C:
      case 0x7B:
      case 0x7D:
        if (_skipFallback > 0) {
          _skipFallback--;
          return;
        }
        if (state.skip || state.hidden || state.htmlOnly) return;
        _pendingBytes.add(symbol);
        return;
      case 0x2A:
        state.ignorableNext = true;
        return;
      case 0x7E:
        _flushBytes();
        if (_skipFallback > 0) {
          _skipFallback--;
          return;
        }
        if (!state.skip && !state.hidden && !state.htmlOnly) {
          _addText('\u00A0', state: state);
        }
        return;
      case 0x5F:
        _flushBytes();
        if (_skipFallback > 0) {
          _skipFallback--;
          return;
        }
        if (!state.skip && !state.hidden && !state.htmlOnly) {
          _addText('-', state: state);
        }
        return;
      case 0x2D:
      case 0x3A:
      case 0x7C:
      case 0x21:
      case 0x0D:
      case 0x0A:
        return;
      default:
        return;
    }
  }

  void _handleControlWord(String word, int? parameter) {
    final state = _state;
    if (state.ignorableNext) {
      state.ignorableNext = false;
      state.skip = true;
      return;
    }
    if (_ignoredDestinations.contains(word)) {
      state.skip = true;
      return;
    }
    if (state.skip) return;
    if (word == 'htmlrtf') {
      state.htmlOnly = (parameter ?? 1) != 0;
      return;
    }
    if (state.htmlOnly) return;
    switch (word) {
      case 'par':
      case 'sect':
      case 'page':
        _finishParagraph();
        return;
      case 'line':
        _addText('\n', state: state);
        return;
      case 'tab':
        _addText('\t', state: state);
        return;
      case 'b':
        state.bold = (parameter ?? 1) != 0;
        return;
      case 'i':
        state.italic = (parameter ?? 1) != 0;
        return;
      case 'ul':
        state.underline = (parameter ?? 1) != 0;
        return;
      case 'plain':
        state.bold = false;
        state.italic = false;
        state.underline = false;
        state.fontSize = 24;
        return;
      case 'pard':
        _finishParagraph();
        return;
      case 'fs':
        if (parameter != null && parameter > 0) state.fontSize = parameter;
        return;
      case 'uc':
        if (parameter != null && parameter >= 0) {
          state.uc = parameter > 10 ? 10 : parameter;
        }
        return;
      case 'u':
        _handleUnicode(parameter, state);
        return;
      case 'v':
        state.hidden = (parameter ?? 1) != 0;
        return;
      case 'ansicpg':
        if (parameter != null) {
          final charset = _charsetForCodepage(parameter);
          if (charset != null) _charset = charset;
        }
        return;
      case 'bullet':
        _addText('•', state: state);
        return;
      case 'emdash':
        _addText('—', state: state);
        return;
      case 'endash':
        _addText('–', state: state);
        return;
      case 'lquote':
        _addText('‘', state: state);
        return;
      case 'rquote':
        _addText('’', state: state);
        return;
      case 'ldblquote':
        _addText('“', state: state);
        return;
      case 'rdblquote':
        _addText('”', state: state);
        return;
      default:
        return;
    }
  }

  void _handleUnicode(int? parameter, _RtfState state) {
    final value = parameter ?? 0;
    final code = value < 0 ? value + 65536 : value;
    if (code >= 0 &&
        code <= 0xFFFF &&
        !state.skip &&
        !state.hidden &&
        !state.htmlOnly) {
      _addText(String.fromCharCode(code), state: state);
    }
    _skipFallback = state.uc;
  }

  void _addText(String text, {required _RtfState state}) {
    if (text.isEmpty || state.skip || state.hidden || state.htmlOnly) return;
    final paragraph = _current;
    if (state.fontSize > paragraph.maxFontSize) {
      paragraph.maxFontSize = state.fontSize;
    }
    if (paragraph.runs.isNotEmpty) {
      final last = paragraph.runs.last;
      if (last.bold == state.bold &&
          last.italic == state.italic &&
          last.underline == state.underline) {
        last.text = '${last.text}$text';
        return;
      }
    }
    paragraph.runs.add(
      _RtfRun(
        text,
        bold: state.bold,
        italic: state.italic,
        underline: state.underline,
      ),
    );
  }

  void _flushBytes() {
    if (_pendingBytes.isEmpty) return;
    final state = _state;
    final bytes = Uint8List.fromList(_pendingBytes);
    _pendingBytes.clear();
    if (state.skip || state.hidden || state.htmlOnly) return;
    final decoded = _charset == null
        ? MailCharset.decodeAuto(bytes)
        : MailCharset.decode(bytes, _charset);
    if (decoded.isEmpty) return;
    _addText(decoded, state: state);
  }

  void _finishParagraph() {
    _skipFallback = 0;
    final paragraph = _current;
    _current = _RtfParagraph();
    if (paragraph.isEmpty) return;
    _paragraphs.add(paragraph);
  }

  RtfDocument _buildDocument() {
    final plain = StringBuffer();
    final html = StringBuffer();
    for (final paragraph in _paragraphs) {
      if (paragraph.isEmpty) continue;
      final text = paragraph.text;
      if (plain.isNotEmpty) plain.write('\n');
      plain.write(text.trimRight());
      final headingLevel = _headingLevel(paragraph);
      final runsHtml = _renderRunsHtml(
        paragraph,
        suppressBold: headingLevel > 0,
      );
      if (headingLevel > 0) {
        html.writeln('<h$headingLevel>$runsHtml</h$headingLevel>');
      } else {
        html.writeln('<p>$runsHtml</p>');
      }
    }
    return RtfDocument(
      plainText: plain.toString().trim(),
      html: html.toString().trim(),
    );
  }

  int _headingLevel(_RtfParagraph paragraph) {
    final text = paragraph.text;
    if (text.contains('\n')) return 0;
    final trimmed = text.trim();
    if (trimmed.isEmpty || trimmed.length > 200) return 0;
    final visibleRuns = paragraph.runs
        .where((run) => run.text.trim().isNotEmpty)
        .toList(growable: false);
    final allBold =
        visibleRuns.isNotEmpty && visibleRuns.every((run) => run.bold);
    final size = paragraph.maxFontSize;
    if (size >= 40) return 1;
    if (size >= 32) return 2;
    if (size >= 26 && allBold) return 3;
    return 0;
  }

  String _renderRunsHtml(
    _RtfParagraph paragraph, {
    required bool suppressBold,
  }) {
    final buffer = StringBuffer();
    for (final run in paragraph.runs) {
      var value = _escapeHtml(run.text)
          .replaceAll('\n', '<br>')
          .replaceAll('\t', '&#9;');
      if (run.underline) value = '<u>$value</u>';
      if (run.italic) value = '<em>$value</em>';
      if (run.bold && !suppressBold) value = '<strong>$value</strong>';
      buffer.write(value);
    }
    return buffer.toString();
  }

  static bool _isAsciiLetter(int byte) {
    return (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A);
  }

  static int _hexValue(int byte) {
    if (byte >= 0x30 && byte <= 0x39) return byte - 0x30;
    if (byte >= 0x41 && byte <= 0x46) return byte - 0x41 + 10;
    if (byte >= 0x61 && byte <= 0x66) return byte - 0x61 + 10;
    return -1;
  }

  static String _escapeHtml(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
  }
}
