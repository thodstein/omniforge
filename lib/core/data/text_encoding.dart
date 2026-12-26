import 'dart:convert';
import 'dart:typed_data';

/// Кодировки, поддерживаемые перекодировщиком OmniForge (100% офлайн).
enum TextEncodingKind {
  utf8('UTF-8'),
  utf8Bom('UTF-8 с BOM'),
  utf16Le('UTF-16LE'),
  utf16Be('UTF-16BE'),
  windows1251('Windows-1251 (CP1251)'),
  cp866('CP866'),
  koi8r('KOI8-R'),
  iso88595('ISO-8859-5');

  const TextEncodingKind(this.displayName);

  /// Человекочитаемое имя кодировки (для отчётов и интерфейса).
  final String displayName;

  /// Каноническое имя (lowercase, дефисы), пригодное для сохранения в настройках.
  String get id => switch (this) {
    TextEncodingKind.utf8 => 'utf-8',
    TextEncodingKind.utf8Bom => 'utf-8-bom',
    TextEncodingKind.utf16Le => 'utf-16le',
    TextEncodingKind.utf16Be => 'utf-16be',
    TextEncodingKind.windows1251 => 'windows-1251',
    TextEncodingKind.cp866 => 'cp866',
    TextEncodingKind.koi8r => 'koi8-r',
    TextEncodingKind.iso88595 => 'iso-8859-5',
  };

  /// Разбирает имя/алиас кодировки без учёта регистра. Возвращает `null`, если
  /// кодировка неизвестна.
  static TextEncodingKind? tryParse(String name) {
    final normalized = name
        .trim()
        .toLowerCase()
        .replaceAll('_', '-')
        .replaceAll(RegExp(r'\s*\([^)]*\)'), '')
        .replaceAll(RegExp(r'\s+'), ' ');
    return switch (normalized) {
      'utf8' || 'utf-8' || 'utf 8' => TextEncodingKind.utf8,
      'utf8bom' ||
      'utf-8-bom' ||
      'utf-8 bom' ||
      'utf-8 with bom' ||
      'utf-8 с bom' ||
      'utf8-bom' ||
      'utf-8bom' => TextEncodingKind.utf8Bom,
      'utf16le' ||
      'utf-16le' ||
      'utf-16-le' ||
      'utf 16le' ||
      'utf16-le' => TextEncodingKind.utf16Le,
      'utf16be' ||
      'utf-16be' ||
      'utf-16-be' ||
      'utf 16be' ||
      'utf16-be' => TextEncodingKind.utf16Be,
      'windows1251' ||
      'windows-1251' ||
      'cp1251' ||
      'cp-1251' ||
      'win1251' ||
      'win-1251' => TextEncodingKind.windows1251,
      'cp866' || 'cp-866' || 'ibm866' || '866' => TextEncodingKind.cp866,
      'koi8r' || 'koi8-r' || 'koi8 r' => TextEncodingKind.koi8r,
      'iso88595' ||
      'iso-8859-5' ||
      'iso8859-5' ||
      'iso-8859_5' ||
      'iso-88595' => TextEncodingKind.iso88595,
      _ => null,
    };
  }

  /// Как [tryParse], но при неизвестном имени выбрасывает
  /// [TextEncodingException].
  static TextEncodingKind parse(String name) {
    final parsed = tryParse(name);
    if (parsed == null) {
      throw TextEncodingException('Неизвестная кодировка: «$name».');
    }
    return parsed;
  }
}

/// Варианты окончаний строк.
enum LineEnding {
  lf('\n'),
  crlf('\r\n');

  const LineEnding(this.sequence);

  final String sequence;
}

/// Ошибка перекодировки (некорректные байты, неизвестная кодировка и т.п.).
class TextEncodingException implements Exception {
  const TextEncodingException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Результат автоматического определения кодировки и декодирования.
typedef DecodedBytes = ({String text, TextEncodingKind encoding});

const int _bomUtf8Byte0 = 0xEF;
const int _bomUtf8Byte1 = 0xBB;
const int _bomUtf8Byte2 = 0xBF;

const List<int> _utf8Bom = <int>[_bomUtf8Byte0, _bomUtf8Byte1, _bomUtf8Byte2];
const List<int> _utf16LeBom = <int>[0xFF, 0xFE];
const List<int> _utf16BeBom = <int>[0xFE, 0xFF];

/// Верхние половины кодовых страниц (байты 0x80..0xFF; для ISO-8859-5 —
/// 0xA0..0xFF, байты 0x80..0x9F отображаются в C1-контролы U+0080..U+009F).
const String _cp1251High =
    'ЂЃ‚ѓ„…†‡€‰Љ‹ЊЌЋЏђ‘’“”•–—™љ›њќћџ\u00A0'
    'ЎўЈ¤Ґ¦§Ё©Є«¬\u00AD®Ї°±Ііґ´µ¶·ё№є»јЅѕ¿'
    'АБВГДЕЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ'
    'абвгдежзийклмнопрстуфхцчшщъыьэюя';

const String _cp866High =
    'АБВГДЕЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ'
    'абвгдежзийклмноп'
    '░▒▓│┤╡╢╖╕╣║╗╝╜╛┐'
    '└┴┬├─┼╞╟╚╔╩╦╠═╬╧'
    '╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀'
    'рстуфхцчшщъыьэюя'
    'ЁёЄєЇїЎў°∙·√№¤■\u00A0';

const String _koi8rHigh =
    '─│┌┐└┘├┤┬┴┼▀▄█▌▐'
    '░▒▓⌠■∙√≈≤≥\u00A0⌡°²·÷'
    '═║╒ё╓╔╕╖╗╘╙╚╛╜╝╞'
    '╟╠╡Ё╢╣╤╥╦╧╨╩╪╫╬©'
    'юабцдефгхийклмно'
    'пярстужвьызшэщчъ'
    'ЮАБЦДЕФГХИЙКЛМНО'
    'ПЯРСТУЖВЬЫЗШЭЩЧЪ';

const String _iso88595High =
    '\u00A0ЁЂЃЄЅІЇЈЉЊЋЌ\u00ADЎЏ'
    'АБВГДЕЖЗИЙКЛМНОП'
    'РСТУФХЦЧШЩЪЫЬЭЮЯ'
    'абвгдежзийклмноп'
    'рстуфхцчшщъыьэюя'
    '№ёђѓєѕіїјљњћќ§ўџ';

class _SingleByteCodec {
  _SingleByteCodec(String high, {required int highStart})
    : highStart = highStart,
      _highCodePoints = high.runes.toList(growable: false) {
    if (_highCodePoints.length != 256 - highStart) {
      throw StateError(
        'Таблица кодировки должна содержать ${256 - highStart} '
        'символов, получено ${_highCodePoints.length}.',
      );
    }
    for (var b = 0; b < 256; b++) {
      _reverse[_decodeRune(b)] = b;
    }
  }

  final int highStart;
  final List<int> _highCodePoints;
  final Map<int, int> _reverse = <int, int>{};

  int _decodeRune(int byte) {
    if (byte < highStart) return byte;
    return _highCodePoints[byte - highStart];
  }

  String decode(List<int> bytes) {
    final runes = List<int>.generate(
      bytes.length,
      (i) => _decodeRune(bytes[i]),
    );
    return String.fromCharCodes(runes);
  }

  List<int> encode(String text, {required bool strict}) {
    final result = <int>[];
    for (final rune in text.runes) {
      final byte = rune < highStart ? rune : _reverse[rune];
      if (byte != null) {
        result.add(byte);
      } else if (strict) {
        throw TextEncodingException(
          'Символ «${String.fromCharCode(rune)}» (U+'
          '${rune.toRadixString(16).toUpperCase().padLeft(4, '0')}) '
          'не представим в кодировке.',
        );
      } else {
        result.add(0x3F); // '?'
      }
    }
    return result;
  }
}

_SingleByteCodec? _codecFor(TextEncodingKind kind) {
  return switch (kind) {
    TextEncodingKind.windows1251 => _cp1251Codec ??= _SingleByteCodec(
      _cp1251High,
      highStart: 0x80,
    ),
    TextEncodingKind.cp866 => _cp866Codec ??= _SingleByteCodec(
      _cp866High,
      highStart: 0x80,
    ),
    TextEncodingKind.koi8r => _koi8rCodec ??= _SingleByteCodec(
      _koi8rHigh,
      highStart: 0x80,
    ),
    TextEncodingKind.iso88595 => _iso88595Codec ??= _SingleByteCodec(
      _iso88595High,
      highStart: 0xA0,
    ),
    _ => null,
  };
}

_SingleByteCodec? _cp1251Codec;
_SingleByteCodec? _cp866Codec;
_SingleByteCodec? _koi8rCodec;
_SingleByteCodec? _iso88595Codec;

bool _startsWith(List<int> bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

bool _isValidUtf8(List<int> bytes) {
  try {
    utf8.decode(bytes);
    return true;
  } on FormatException {
    return false;
  }
}

/// Определяет кодировку байтов: BOM UTF-8/UTF-16LE/BE, затем валидный UTF-8,
/// затем эвристика по частотам русских букв для CP1251/CP866/KOI8-R/ISO-8859-5.
/// Пустой/ASCII-вход считается UTF-8.
TextEncodingKind detectEncoding(List<int> bytes) {
  if (bytes.isEmpty) return TextEncodingKind.utf8;
  if (_startsWith(bytes, _utf8Bom)) return TextEncodingKind.utf8Bom;
  if (_startsWith(bytes, _utf16LeBom)) return TextEncodingKind.utf16Le;
  if (_startsWith(bytes, _utf16BeBom)) return TextEncodingKind.utf16Be;
  if (_isValidUtf8(bytes)) return TextEncodingKind.utf8;

  var best = TextEncodingKind.windows1251;
  var bestScore = double.negativeInfinity;
  // Порядок кандидатов задаёт приоритет при равенстве оценок: CP1251 —
  // наиболее распространённая кодировка русских текстов.
  const candidates = <TextEncodingKind>[
    TextEncodingKind.windows1251,
    TextEncodingKind.koi8r,
    TextEncodingKind.cp866,
    TextEncodingKind.iso88595,
  ];
  for (final candidate in candidates) {
    final text = _codecFor(candidate)!.decode(bytes);
    final score = _scoreRussianText(text);
    if (score > bestScore) {
      bestScore = score;
      best = candidate;
    }
  }
  return best;
}

const double _cyrillicBaseWeight = 4;
const int _cyrillicUpperBound = 0x04FF;

/// Частотные русские биграммы (в нижнем регистре), используемые эвристикой
/// определения однобайтовой кодировки.
const Set<String> _commonBigrams = <String>{
  'ст',
  'но',
  'ен',
  'то',
  'на',
  'ов',
  'ни',
  'ра',
  'во',
  'ко',
  'ро',
  'по',
  'пр',
  'ос',
  'го',
  'ер',
  'ол',
  'от',
  'ан',
  'ин',
  'ал',
  'ет',
  'ор',
  'та',
  'не',
  'ли',
  'ри',
  'те',
  'ка',
  'ом',
  'де',
  'ла',
  'ре',
  'ий',
  'ый',
  'ой',
  'ая',
  'ое',
  'ие',
  'ую',
  'ат',
  'ть',
  'ся',
  'ит',
  'ид',
  'ми',
  'ил',
  'ль',
  'ны',
  'ло',
  'со',
  'об',
  'од',
  'ес',
  'ек',
  'ел',
  'ем',
  'ев',
  'ег',
  'ед',
  'ей',
  'еп',
  'ех',
  'еч',
  'еш',
  'ещ',
  'же',
  'жи',
  'за',
  'зд',
  'зн',
  'зо',
  'ив',
  'иг',
  'из',
  'ик',
  'им',
  'ир',
  'ис',
  'их',
  'ич',
  'иш',
  'кл',
  'кн',
  'кр',
  'ку',
  'ле',
  'лу',
  'лю',
  'ма',
  'ме',
  'мо',
  'му',
  'мы',
  'мя',
  'ну',
  'ня',
  'ог',
  'ож',
  'оз',
  'ок',
  'он',
  'оп',
  'ох',
  'оч',
  'ош',
  'ру',
  'ры',
  'рю',
  'ря',
  'са',
  'се',
  'си',
  'су',
  'сы',
  'ти',
  'ту',
  'ты',
  'тя',
  'уг',
  'уд',
  'уж',
  'уз',
  'ук',
  'ул',
  'ум',
  'ун',
  'уп',
  'ур',
  'ус',
  'ут',
  'ух',
  'уч',
  'уш',
  'ущ',
  'фи',
  'фо',
  'ха',
  'хе',
  'хи',
  'хо',
  'ху',
  'ци',
  'че',
  'чи',
  'чу',
  'ша',
  'ше',
  'ши',
  'шо',
  'шу',
  'ща',
  'ще',
  'щи',
  'щу',
  'ьн',
  'ьс',
  'ьт',
  'эк',
  'эл',
  'эт',
  'ющ',
  'яв',
  'яд',
  'яз',
  'як',
};

/// Частые слова и термины предметной области (нижний регистр): помогают
/// отличить осмысленный русский текст от «почти русского» мусора в другой
/// кодировке.
const Set<String> _commonWords = <String>{
  'и',
  'в',
  'во',
  'не',
  'что',
  'он',
  'на',
  'я',
  'с',
  'со',
  'как',
  'а',
  'то',
  'все',
  'она',
  'так',
  'его',
  'но',
  'да',
  'ты',
  'к',
  'у',
  'же',
  'вы',
  'за',
  'бы',
  'по',
  'только',
  'ее',
  'мне',
  'было',
  'вот',
  'от',
  'меня',
  'еще',
  'нет',
  'о',
  'из',
  'ему',
  'теперь',
  'когда',
  'даже',
  'ну',
  'вдруг',
  'ли',
  'если',
  'уже',
  'или',
  'ни',
  'быть',
  'был',
  'него',
  'до',
  'вас',
  'нибудь',
  'опять',
  'уж',
  'вам',
  'ведь',
  'там',
  'потом',
  'себя',
  'ничего',
  'ей',
  'может',
  'они',
  'тут',
  'где',
  'есть',
  'надо',
  'ней',
  'для',
  'мы',
  'тебя',
  'их',
  'чем',
  'была',
  'сам',
  'чтоб',
  'без',
  'будто',
  'чего',
  'раз',
  'тоже',
  'себе',
  'под',
  'будет',
  'ж',
  'тогда',
  'кто',
  'этот',
  'того',
  'потому',
  'этого',
  'какой',
  'совсем',
  'ним',
  'здесь',
  'это',
  'эта',
  'эти',
  'тот',
  'та',
  'те',
  'при',
  'про',
  'над',
  'об',
  'перед',
  'через',
  'после',
  'между',
  'около',
  'также',
  'чтобы',
  'который',
  'которая',
  'которое',
  'которые',
  'свой',
  'своя',
  'свое',
  'свои',
  'наш',
  'наша',
  'наше',
  'наши',
  'ваш',
  'ваша',
  'один',
  'одна',
  'одно',
  'два',
  'три',
  'четыре',
  'пять',
  'много',
  'мало',
  'больше',
  'меньше',
  'очень',
  'хорошо',
  'плохо',
  'можно',
  'нельзя',
  'нужно',
  'должен',
  'должна',
  'должно',
  'будут',
  'были',
  'стал',
  'стала',
  'стали',
  'слово',
  'слова',
  'дела',
  'день',
  'дня',
  'года',
  'год',
  'время',
  'человек',
  'люди',
  'страна',
  'город',
  'дом',
  'работа',
  'русский',
  'русская',
  'русское',
  'русские',
  'русского',
  'русской',
  'текст',
  'текста',
  'тексту',
  'текстом',
  'тексте',
  'тексты',
  'текстов',
  'привет',
  'мир',
  'мира',
  'миру',
  'миром',
  'мире',
  'ежик',
  'ёжик',
  'ежика',
  'ёжика',
  'номер',
  'файл',
  'файла',
  'файлы',
  'файлов',
  'данные',
  'данных',
  'таблица',
  'таблицы',
  'таблице',
  'документ',
  'документа',
  'документы',
  'страница',
  'страницы',
  'строка',
  'строки',
  'символ',
  'символы',
  'буква',
  'буквы',
  'словарь',
  'кодировка',
  'кодировки',
  'конвертация',
  'конвертер',
  'программа',
  'проверка',
  'проверки',
  'система',
  'системы',
  'информация',
  'пример',
  'примера',
  'этих',
  'мягких',
  'французских',
  'булок',
  'выпей',
  'чаю',
  'съешь',
  'ещё',
};

double _scoreRussianText(String text) {
  if (text.isEmpty) return 0;
  var score = 0.0;
  var cyrillicLetters = 0;
  var lastWasUpper = false;
  final buffer = StringBuffer();

  void flushWord() {
    lastWasUpper = false;
    if (buffer.isEmpty) return;
    final word = buffer.toString();
    buffer.clear();
    final lower = word.toLowerCase();
    if (_commonWords.contains(lower)) {
      score += 12;
    }
    if (lower.length >= 2) {
      for (var i = 0; i + 1 < lower.length; i++) {
        final pair = lower.substring(i, i + 2);
        score += _commonBigrams.contains(pair) ? 0.8 : -0.6;
      }
    }
    if (lower.length == 1) {
      score += _commonWords.contains(lower) ? 4 : 0;
    }
  }

  for (final rune in text.runes) {
    final isCyrillic = rune >= 0x0400 && rune <= _cyrillicUpperBound;
    final isRussian =
        isCyrillic &&
        !(rune >= 0x0452 && rune <= 0x045F) &&
        rune != 0x0402 &&
        rune != 0x0403 &&
        rune != 0x0409 &&
        rune != 0x040A &&
        rune != 0x040C &&
        rune != 0x040B &&
        rune != 0x040F;
    if (isRussian) {
      cyrillicLetters++;
      score += _cyrillicBaseWeight;
      final ch = String.fromCharCode(rune);
      final lower = ch.toLowerCase();
      if (ch == lower) {
        lastWasUpper = false;
        buffer.write(lower);
      } else {
        // Заглавная после строчной внутри слова (например, «рТИЧЕФ» или
        // «АгббЪШЩ») — характерный признак неверной кодировки.
        if (buffer.isNotEmpty && !lastWasUpper) {
          score -= 8;
        } else if (buffer.isEmpty) {
          score += 1.5;
        }
        lastWasUpper = true;
        buffer.write(lower);
      }
      if (rune == 0x0451 || rune == 0x0401) score += 1;
      continue;
    }
    flushWord();
    if (rune < 0x20) {
      if (rune == 0x09 || rune == 0x0A || rune == 0x0D) {
        score += 0.5;
      } else {
        score -= 25;
      }
    } else if (rune == 0x7F || (rune >= 0x80 && rune <= 0x9F)) {
      score -= 25;
    } else if (rune < 0x80) {
      // ASCII: буквы/цифры/пробелы/обычная пунктуация.
      if (rune == 0x20) score += 0.5;
    } else if (isCyrillic) {
      // Экзотические кириллические буквы (сербские/македонские/украинские
      // знаки из CP1251/KOI8-R/CP866): штрафуем умеренно.
      score -= 1.5;
    } else if (rune >= 0x2010 && rune <= 0x203A) {
      // Типографская пунктуация (—, «», …, №, °, ·, ё и т.п.).
      score -= 0.2;
    } else if (rune >= 0x2500 && rune <= 0x259F) {
      // Псевдографика.
      score -= 6;
    } else {
      // Прочие символы (математика, блоки, стрелки, Latin-1 знаки).
      score -= 3;
    }
  }
  flushWord();
  if (cyrillicLetters == 0) {
    // Нет русских букв — кандидат плохой, но не хуже остальных.
    score -= 10;
  }
  return score;
}

String _decodeUtf8Strict(List<int> bytes, {required String label}) {
  var data = bytes;
  if (_startsWith(data, _utf8Bom)) {
    data = data.sublist(3);
  }
  try {
    return utf8.decode(data);
  } on FormatException catch (error) {
    throw TextEncodingException(
      'Некорректная последовательность UTF-8 в данных ($label).',
      cause: error,
    );
  }
}

String _decodeUtf16(List<int> bytes, {required bool littleEndian}) {
  var data = bytes;
  if (littleEndian) {
    if (_startsWith(data, _utf16LeBom)) data = data.sublist(2);
  } else {
    if (_startsWith(data, _utf16BeBom)) data = data.sublist(2);
  }
  if (data.length.isOdd) {
    throw TextEncodingException(
      'Некорректная длина данных UTF-${littleEndian ? '16LE' : '16BE'}: '
      'нечётное число байтов (${data.length}).',
    );
  }
  final units = List<int>.filled(data.length ~/ 2, 0);
  for (var i = 0; i < units.length; i++) {
    final b0 = data[i * 2];
    final b1 = data[i * 2 + 1];
    units[i] = littleEndian ? (b1 << 8) | b0 : (b0 << 8) | b1;
  }
  return String.fromCharCodes(units);
}

String _decodeSingleByte(List<int> bytes, TextEncodingKind kind) {
  return _codecFor(kind)!.decode(bytes);
}

String _decodeWithKind(List<int> bytes, TextEncodingKind kind) {
  return switch (kind) {
    TextEncodingKind.utf8 => _decodeUtf8Strict(bytes, label: 'UTF-8'),
    TextEncodingKind.utf8Bom => _decodeUtf8Strict(bytes, label: 'UTF-8 BOM'),
    TextEncodingKind.utf16Le => _decodeUtf16(bytes, littleEndian: true),
    TextEncodingKind.utf16Be => _decodeUtf16(bytes, littleEndian: false),
    TextEncodingKind.windows1251 ||
    TextEncodingKind.cp866 ||
    TextEncodingKind.koi8r ||
    TextEncodingKind.iso88595 => _decodeSingleByte(bytes, kind),
  };
}

/// Декодирует байты в строку. Если [encoding] не задана, кодировка
/// определяется [detectEncoding]; BOM UTF-8/UTF-16 при декодировании
/// отбрасывается. Некорректный UTF-8/UTF-16 — [TextEncodingException].
DecodedBytes decodeBytes(List<int> bytes, {TextEncodingKind? encoding}) {
  final effective = encoding ?? detectEncoding(bytes);
  final text = _decodeWithKind(bytes, effective);
  return (text: text, encoding: effective);
}

/// Кодирует строку в байты выбранной кодировки.
///
/// UTF-8 — без BOM; UTF-8 BOM / UTF-16LE / UTF-16BE — с BOM. Для однобайтовых
/// кодировок символы, отсутствующие в кодовой странице, заменяются на `?`;
/// при `strict: true` выбрасывается [TextEncodingException].
List<int> encodeText(
  String text,
  TextEncodingKind encoding, {
  bool strict = false,
}) {
  switch (encoding) {
    case TextEncodingKind.utf8:
      return utf8.encode(text);
    case TextEncodingKind.utf8Bom:
      return <int>[..._utf8Bom, ...utf8.encode(text)];
    case TextEncodingKind.utf16Le:
    case TextEncodingKind.utf16Be:
      final littleEndian = encoding == TextEncodingKind.utf16Le;
      final units = text.codeUnits;
      final result = Uint8List(2 + units.length * 2);
      result[0] = littleEndian ? 0xFF : 0xFE;
      result[1] = littleEndian ? 0xFE : 0xFF;
      for (var i = 0; i < units.length; i++) {
        final unit = units[i];
        result[2 + i * 2] = littleEndian ? unit & 0xFF : unit >> 8;
        result[2 + i * 2 + 1] = littleEndian ? unit >> 8 : unit & 0xFF;
      }
      return result;
    case TextEncodingKind.windows1251:
    case TextEncodingKind.cp866:
    case TextEncodingKind.koi8r:
    case TextEncodingKind.iso88595:
      return _codecFor(encoding)!.encode(text, strict: strict);
  }
}

/// Перекодирует байты из [from] (или определённой автоматически) в [to].
List<int> convertBytes(
  List<int> bytes, {
  TextEncodingKind? from,
  required TextEncodingKind to,
}) {
  final decoded = decodeBytes(bytes, encoding: from);
  return encodeText(decoded.text, to);
}

/// Нормализует окончания строк в [text] к [ending] (`\n` или `\r\n`).
///
/// Одиночные `\r`, `\r\n` и `\n` считаются одним переводом строки.
/// Наличие/отсутствие финального перевода строки сохраняется: один терминатор
/// в конце входного текста даёт один терминатор в конце результата, несколько
/// подряд — столько же.
String normalizeLineEndings(String text, {required LineEnding ending}) {
  final target = ending.sequence;
  final buffer = StringBuffer();
  var i = 0;
  while (i < text.length) {
    final code = text.codeUnitAt(i);
    if (code == 0x0D) {
      buffer.write(target);
      if (i + 1 < text.length && text.codeUnitAt(i + 1) == 0x0A) {
        i += 2;
      } else {
        i++;
      }
    } else if (code == 0x0A) {
      buffer.write(target);
      i++;
    } else {
      buffer.writeCharCode(code);
      i++;
    }
  }
  return buffer.toString();
}

/// Перекодирует [bytes] в `to` (по умолчанию — в исходную/определённую
/// кодировку) и нормализует окончания строк к [ending].
List<int> convertLineEndingsBytes(
  List<int> bytes, {
  required LineEnding ending,
  TextEncodingKind? from,
  TextEncodingKind? to,
}) {
  final decoded = decodeBytes(bytes, encoding: from);
  final normalized = normalizeLineEndings(decoded.text, ending: ending);
  return encodeText(normalized, to ?? from ?? decoded.encoding);
}
