import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/schedule/cron_schedule.dart';

void main() {
  group('CronSchedule.parse', () {
    test('разбирает *, */n, диапазоны, шаги и списки', () {
      final every15 = CronSchedule.parse('*/15 * * * *');
      expect(every15.minutes, <int>[0, 15, 30, 45]);
      expect(every15.hours, List<int>.generate(24, (i) => i));
      expect(every15.daysOfMonth, List<int>.generate(31, (i) => i + 1));
      expect(every15.months, List<int>.generate(12, (i) => i + 1));
      expect(every15.daysOfWeek, <int>[0, 1, 2, 3, 4, 5, 6]);
      expect(every15.domWildcard, isTrue);
      expect(every15.dowWildcard, isTrue);

      final weekdays = CronSchedule.parse('0 6 * * 1-5');
      expect(weekdays.minutes, <int>[0]);
      expect(weekdays.hours, <int>[6]);
      expect(weekdays.daysOfWeek, <int>[1, 2, 3, 4, 5]);
      expect(weekdays.domWildcard, isTrue);
      expect(weekdays.dowWildcard, isFalse);

      final monthly = CronSchedule.parse('30 2 1 * *');
      expect(monthly.minutes, <int>[30]);
      expect(monthly.hours, <int>[2]);
      expect(monthly.daysOfMonth, <int>[1]);

      final lists = CronSchedule.parse('5,10,20-22/2 9-17/4 1,15 1,6-8 *');
      expect(lists.minutes, <int>[5, 10, 20, 22]);
      expect(lists.hours, <int>[9, 13, 17]);
      expect(lists.daysOfMonth, <int>[1, 15]);
      expect(lists.months, <int>[1, 6, 7, 8]);
    });

    test('день недели: 0 и 7 — воскресенье', () {
      expect(CronSchedule.parse('0 0 * * 7').daysOfWeek, <int>[0]);
      expect(CronSchedule.parse('0 0 * * 0').daysOfWeek, <int>[0]);
      expect(CronSchedule.parse('0 0 * * 1-7').daysOfWeek, <int>[
        0,
        1,
        2,
        3,
        4,
        5,
        6,
      ]);
      expect(CronSchedule.parse('0 0 * * 5-7').daysOfWeek, <int>[0, 5, 6]);
      expect(CronSchedule.parse('0 0 * * 0,6,7').daysOfWeek, <int>[0, 6]);
    });

    test('нормализует пробелы и хранит исходное выражение', () {
      final schedule = CronSchedule.parse('  0   6  *  *  1-5  ');
      expect(schedule.expression, '0   6  *  *  1-5');
      expect(schedule.toString(), '0   6  *  *  1-5');
    });

    test('отклоняет некорректные выражения с русскими ошибками', () {
      final invalid = <String, String>{
        '': 'пустым',
        '   ': 'пустым',
        '* * * *': '5 полей',
        '0 0 * * * *': '5 полей',
        '60 * * * *': 'вне диапазона',
        '* 24 * * *': 'вне диапазона',
        '* * 0 * *': 'вне диапазона',
        '* * 32 * *': 'вне диапазона',
        '* * * 0 *': 'вне диапазона',
        '* * * 13 *': 'вне диапазона',
        '* * * * 8': 'вне диапазона',
        '*/0 * * * *': 'шаг',
        '*/ * * * *': 'шаг',
        '*/abc * * * *': 'шаг',
        '/5 * * * *': 'перед',
        '5-1 * * * *': 'больше конца',
        '1-2-3 * * * *': 'диапазон',
        'abc * * * *': 'целым числом',
        '1,,2 * * * *': 'пустой элемент',
        '1, * * * *': 'пустой элемент',
        '-1 * * * *': 'вне диапазона',
      };
      for (final entry in invalid.entries) {
        expect(
          () => CronSchedule.parse(entry.key),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains(entry.value),
            ),
          ),
          reason: 'выражение «${entry.key}»',
        );
      }
    });
  });

  group('CronSchedule.matches', () {
    test('проверяет минуту, час, месяц и день', () {
      final schedule = CronSchedule.parse('*/15 10-12 * 1,6 1-5');
      expect(schedule.matches(DateTime(2027, 1, 4, 10, 0)), isTrue);
      expect(schedule.matches(DateTime(2027, 1, 4, 12, 45)), isTrue);
      expect(schedule.matches(DateTime(2027, 1, 4, 10, 5)), isFalse);
      expect(schedule.matches(DateTime(2027, 1, 4, 9, 0)), isFalse);
      expect(schedule.matches(DateTime(2027, 2, 4, 10, 0)), isFalse);
      // 2027-01-09 — суббота, не входит в 1-5.
      expect(schedule.matches(DateTime(2027, 1, 9, 10, 0)), isFalse);
    });

    test('день месяца и день недели: OR для ограниченных полей', () {
      final schedule = CronSchedule.parse('0 12 15 * 0');
      // 15-е число любого месяца или воскресенье.
      expect(schedule.matches(DateTime(2027, 1, 15, 12, 0)), isTrue);
      expect(schedule.matches(DateTime(2027, 1, 3, 12, 0)), isTrue);
      expect(schedule.matches(DateTime(2027, 1, 4, 12, 0)), isFalse);
    });
  });

  group('CronSchedule.nextAfter', () {
    test('*/15 идёт строго после from', () {
      final schedule = CronSchedule.parse('*/15 * * * *');
      expect(
        schedule.nextAfter(DateTime(2027, 1, 2, 10, 7, 30)),
        DateTime(2027, 1, 2, 10, 15),
      );
      expect(
        schedule.nextAfter(DateTime(2027, 1, 2, 10, 15)),
        DateTime(2027, 1, 2, 10, 30),
      );
      expect(
        schedule.nextAfter(DateTime(2027, 1, 2, 23, 50)),
        DateTime(2027, 1, 3, 0, 0),
      );
      expect(schedule.nextAfter(DateTime(2027, 1, 2, 10, 15)).isUtc, isFalse);
    });

    test('0 6 * * 1-5 — только будни в 06:00', () {
      final schedule = CronSchedule.parse('0 6 * * 1-5');
      // 2027-01-08 — пятница; после 07:00 следующий запуск в понедельник.
      expect(
        schedule.nextAfter(DateTime(2027, 1, 8, 7)),
        DateTime(2027, 1, 11, 6),
      );
      expect(
        schedule.nextAfter(DateTime(2027, 1, 8, 5, 59)),
        DateTime(2027, 1, 8, 6),
      );
      // Суббота 2027-01-09 → понедельник 2027-01-11.
      expect(
        schedule.nextAfter(DateTime(2027, 1, 9, 12)),
        DateTime(2027, 1, 11, 6),
      );
    });

    test('30 2 1 * * — первое число каждого месяца', () {
      final schedule = CronSchedule.parse('30 2 1 * *');
      expect(
        schedule.nextAfter(DateTime(2027, 1, 2, 10)),
        DateTime(2027, 2, 1, 2, 30),
      );
      expect(
        schedule.nextAfter(DateTime(2027, 1, 1, 2, 30)),
        DateTime(2027, 2, 1, 2, 30),
      );
      expect(
        schedule.nextAfter(DateTime(2027, 12, 15, 0)),
        DateTime(2028, 1, 1, 2, 30),
      );
    });

    test('0 0 29 2 * — високосные годы', () {
      final schedule = CronSchedule.parse('0 0 29 2 *');
      expect(schedule.nextAfter(DateTime(2027, 3, 1)), DateTime(2028, 2, 29));
      expect(schedule.nextAfter(DateTime(2028, 2, 29)), DateTime(2032, 2, 29));
      expect(
        schedule.nextAfter(DateTime(2028, 2, 28, 23, 59)),
        DateTime(2028, 2, 29),
      );
      // 2100 — не високосный: 2096-02-29 → 2104-02-29 (8 лет).
      expect(schedule.nextAfter(DateTime(2096, 2, 29)), DateTime(2104, 2, 29));
    });

    test('31 февраля невозможно: tryNextAfter → null, nextAfter бросает', () {
      final schedule = CronSchedule.parse('0 0 31 2 *');
      expect(schedule.tryNextAfter(DateTime(2027, 1, 1)), isNull);
      expect(
        () => schedule.nextAfter(DateTime(2027, 1, 1)),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('не срабатывает'),
          ),
        ),
      );
    });

    test('переход года и конца месяца', () {
      final yearly = CronSchedule.parse('59 23 31 12 *');
      expect(
        yearly.nextAfter(DateTime(2027, 12, 31, 23, 59)),
        DateTime(2028, 12, 31, 23, 59),
      );
      expect(
        yearly.nextAfter(DateTime(2027, 6, 1)),
        DateTime(2027, 12, 31, 23, 59),
      );
      final monthly = CronSchedule.parse('0 0 1 * *');
      expect(
        monthly.nextAfter(DateTime(2027, 1, 31, 23, 59)),
        DateTime(2027, 2, 1),
      );
    });

    test('OR дня месяца и дня недели выбирает ближайшую дату', () {
      final schedule = CronSchedule.parse('0 12 15 * 0');
      // 2027-01-02 (сб) → вс 2027-01-03 12:00 раньше 15 января.
      expect(
        schedule.nextAfter(DateTime(2027, 1, 2)),
        DateTime(2027, 1, 3, 12),
      );
      // 2027-01-04 (пн) → вс 2027-01-10 12:00.
      expect(
        schedule.nextAfter(DateTime(2027, 1, 4)),
        DateTime(2027, 1, 10, 12),
      );
      // 2027-01-11 (пн) → 15 января (пт) 12:00 раньше вс 17-го.
      expect(
        schedule.nextAfter(DateTime(2027, 1, 11)),
        DateTime(2027, 1, 15, 12),
      );
    });
  });
}
