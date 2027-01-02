/// Разбор и вычисление 5-полевых cron-расписаний (без внешних зависимостей).
///
/// Формат: `минута час день_месяца месяц день_недели`.
/// Поддерживаются `*`, `*/n`, `a-b`, `a-b/n`, одиночные значения и списки
/// `a,b,c`. День недели: `0` и `7` — воскресенье, `1` — понедельник.
///
/// Семантика дня месяца/дня недели соответствует Vixie cron: если оба поля
/// ограничены (не `*`), день подходит при совпадении любого из них; если хотя
/// бы одно поле `*` — должны совпасть оба (то есть ограниченное поле).
library;

/// Разобранное cron-расписание.
class CronSchedule {
  CronSchedule._({
    required this.expression,
    required this.minutes,
    required this.hours,
    required this.daysOfMonth,
    required this.months,
    required this.daysOfWeek,
    required this.domWildcard,
    required this.dowWildcard,
  }) : _minuteSet = minutes.toSet(),
       _hourSet = hours.toSet(),
       _dayOfMonthSet = daysOfMonth.toSet(),
       _monthSet = months.toSet(),
       _dayOfWeekSet = daysOfWeek.toSet();

  /// Исходное выражение (без крайних пробелов).
  final String expression;

  final List<int> minutes;
  final List<int> hours;
  final List<int> daysOfMonth;
  final List<int> months;
  final List<int> daysOfWeek;

  /// Поле дня месяца задано как `*`.
  final bool domWildcard;

  /// Поле дня недели задано как `*`.
  final bool dowWildcard;

  final Set<int> _minuteSet;
  final Set<int> _hourSet;
  final Set<int> _dayOfMonthSet;
  final Set<int> _monthSet;
  final Set<int> _dayOfWeekSet;

  /// Максимальный горизонт поиска следующего запуска (лет).
  ///
  /// Восемь лет покрывают даже редкий восьмилетний разрыв между 29 февраля
  /// (например, 2096 → 2104), оставаясь строго ограниченным.
  static const int searchHorizonYears = 8;

  /// Разбирает 5-полевое cron-выражение.
  ///
  /// Бросает [FormatException] с русским сообщением при неверном количестве
  /// полей, диапазонах, шаге или синтаксисе.
  static CronSchedule parse(String expression) {
    final trimmed = expression.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Расписание cron не может быть пустым.');
    }
    final fields = trimmed.split(RegExp(r'\s+'));
    if (fields.length != 5) {
      throw FormatException(
        'Расписание cron должно содержать 5 полей '
        '(минута час день_месяца месяц день_недели), получено ${fields.length}.',
      );
    }
    final minutes = _parseField(fields[0], _FieldSpec.minute);
    final hours = _parseField(fields[1], _FieldSpec.hour);
    final daysOfMonth = _parseField(fields[2], _FieldSpec.dayOfMonth);
    final months = _parseField(fields[3], _FieldSpec.month);
    final daysOfWeek = _parseField(fields[4], _FieldSpec.dayOfWeek);
    return CronSchedule._(
      expression: trimmed,
      minutes: minutes,
      hours: hours,
      daysOfMonth: daysOfMonth,
      months: months,
      daysOfWeek: daysOfWeek,
      domWildcard: fields[2].trim() == '*',
      dowWildcard: fields[4].trim() == '*',
    );
  }

  /// Проверяет, срабатывает ли расписание в указанную минуту (локальное время).
  bool matches(DateTime time) {
    if (!_minuteSet.contains(time.minute)) return false;
    if (!_hourSet.contains(time.hour)) return false;
    if (!_monthSet.contains(time.month)) return false;
    return _matchesDay(time);
  }

  bool _matchesDay(DateTime time) {
    final domMatch = _dayOfMonthSet.contains(time.day);
    final dowMatch = _dayOfWeekSet.contains(time.weekday % 7);
    if (!domWildcard && !dowWildcard) {
      return domMatch || dowMatch;
    }
    return domMatch && dowMatch;
  }

  /// Ближайший запуск строго после [from] (локальное время).
  ///
  /// Бросает [FormatException], если расписание не срабатывает в пределах
  /// [searchHorizonYears] лет (например, 31 февраля).
  DateTime nextAfter(DateTime from) {
    final next = tryNextAfter(from);
    if (next == null) {
      throw FormatException(
        'Расписание «$expression» не срабатывает в ближайшие '
        '$searchHorizonYears лет — проверьте день месяца и месяц.',
      );
    }
    return next;
  }

  /// Ближайший запуск строго после [from] или `null`, если его нет в пределах
  /// [searchHorizonYears] лет.
  DateTime? tryNextAfter(DateTime from) {
    final lastYear = from.year + searchHorizonYears;
    // Начинаем со следующей минуты: секунды и микросекунды отбрасываются.
    var candidate = DateTime(
      from.year,
      from.month,
      from.day,
      from.hour,
      from.minute,
    ).add(const Duration(minutes: 1));

    while (candidate.year <= lastYear) {
      final month = _nextAllowed(months, candidate.month);
      if (month == null) {
        candidate = DateTime(candidate.year + 1, 1, 1, 0, 0);
        continue;
      }
      if (month != candidate.month) {
        candidate = DateTime(candidate.year, month, 1, 0, 0);
      }

      final daysInMonth = DateTime(candidate.year, candidate.month + 1, 0).day;
      int? day;
      for (var d = candidate.day; d <= daysInMonth; d++) {
        final probe = DateTime(candidate.year, candidate.month, d);
        if (_matchesDay(probe)) {
          day = d;
          break;
        }
      }
      if (day == null) {
        candidate = DateTime(candidate.year, candidate.month + 1, 1, 0, 0);
        continue;
      }
      if (day != candidate.day) {
        candidate = DateTime(candidate.year, candidate.month, day, 0, 0);
      }

      final hour = _nextAllowed(hours, candidate.hour);
      if (hour == null) {
        candidate = DateTime(
          candidate.year,
          candidate.month,
          candidate.day + 1,
          0,
          0,
        );
        continue;
      }
      if (hour != candidate.hour) {
        candidate = DateTime(
          candidate.year,
          candidate.month,
          candidate.day,
          hour,
          0,
        );
      }

      final minute = _nextAllowed(minutes, candidate.minute);
      if (minute == null) {
        candidate = DateTime(
          candidate.year,
          candidate.month,
          candidate.day,
          candidate.hour + 1,
          0,
        );
        continue;
      }
      return DateTime(
        candidate.year,
        candidate.month,
        candidate.day,
        candidate.hour,
        minute,
      );
    }
    return null;
  }

  static int? _nextAllowed(List<int> sorted, int minimum) {
    for (final value in sorted) {
      if (value >= minimum) return value;
    }
    return null;
  }

  static List<int> _parseField(String raw, _FieldSpec spec) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw FormatException('Поле «${spec.label}» пустое.');
    }
    final values = <int>{};
    for (final part in trimmed.split(',')) {
      final token = part.trim();
      if (token.isEmpty) {
        throw FormatException(
          'Поле «${spec.label}»: пустой элемент в списке «$raw».',
        );
      }
      final slash = token.indexOf('/');
      final String rangePart;
      int? step;
      if (slash >= 0) {
        rangePart = token.substring(0, slash).trim();
        final stepRaw = token.substring(slash + 1).trim();
        final parsedStep = int.tryParse(stepRaw);
        if (parsedStep == null || parsedStep < 1) {
          throw FormatException(
            'Поле «${spec.label}»: шаг «$stepRaw» должен быть положительным '
            'целым числом.',
          );
        }
        step = parsedStep;
        if (rangePart.isEmpty) {
          throw FormatException(
            'Поле «${spec.label}»: перед «/» не указано значение или диапазон '
            '(«$token»).',
          );
        }
      } else {
        rangePart = token;
      }

      final int start;
      final int end;
      if (rangePart == '*') {
        start = spec.min;
        end = spec.max;
      } else if (rangePart.contains('-') && !rangePart.startsWith('-')) {
        final bounds = rangePart.split('-');
        if (bounds.length != 2) {
          throw FormatException(
            'Поле «${spec.label}»: некорректный диапазон «$rangePart».',
          );
        }
        start = _parseBound(bounds[0], spec);
        end = _parseBound(bounds[1], spec);
        if (start > end) {
          throw FormatException(
            'Поле «${spec.label}»: начало диапазона $start больше конца $end '
            'в «$rangePart».',
          );
        }
      } else {
        final single = _parseBound(rangePart, spec);
        if (step != null) {
          start = single;
          end = spec.max;
        } else {
          start = single;
          end = single;
        }
      }

      final effectiveStep = step ?? 1;
      for (var value = start; value <= end; value += effectiveStep) {
        values.add(spec.wrapSunday ? value % 7 : value);
      }
    }
    if (values.isEmpty) {
      throw FormatException(
        'Поле «${spec.label}» не содержит допустимых значений.',
      );
    }
    final sorted = values.toList()..sort();
    return List<int>.unmodifiable(sorted);
  }

  static int _parseBound(String raw, _FieldSpec spec) {
    final text = raw.trim();
    final value = int.tryParse(text);
    if (value == null) {
      throw FormatException(
        'Поле «${spec.label}»: «$text» не является целым числом.',
      );
    }
    if (value < spec.min || value > spec.max) {
      throw FormatException(
        'Поле «${spec.label}»: значение $value вне диапазона '
        '${spec.min}…${spec.max}.',
      );
    }
    return value;
  }

  @override
  String toString() => expression;
}

class _FieldSpec {
  const _FieldSpec({
    required this.label,
    required this.min,
    required this.max,
    this.wrapSunday = false,
  });

  final String label;
  final int min;
  final int max;
  final bool wrapSunday;

  static const _FieldSpec minute = _FieldSpec(label: 'минута', min: 0, max: 59);
  static const _FieldSpec hour = _FieldSpec(label: 'час', min: 0, max: 23);
  static const _FieldSpec dayOfMonth = _FieldSpec(
    label: 'день месяца',
    min: 1,
    max: 31,
  );
  static const _FieldSpec month = _FieldSpec(label: 'месяц', min: 1, max: 12);
  static const _FieldSpec dayOfWeek = _FieldSpec(
    label: 'день недели',
    min: 0,
    max: 7,
    wrapSunday: true,
  );
}
