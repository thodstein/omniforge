import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/app_version.dart';

void main() {
  group('AppVersion', () {
    test('разбирает semver с build и без', () {
      final withBuild = AppVersion.tryParse('1.2.3+45');
      expect(withBuild, const AppVersion(1, 2, 3, build: 45));
      final plain = AppVersion.tryParse('v0.1.0');
      expect(plain, const AppVersion(0, 1, 0));
      final overrideBuild = AppVersion.tryParse('2.0.1+7', build: 12);
      expect(overrideBuild, const AppVersion(2, 0, 1, build: 12));
      expect(AppVersion.tryParse(''), isNull);
      expect(AppVersion.tryParse('abc'), isNull);
    });

    test('сравнение: semver приоритетнее build', () {
      const current = AppVersion(0, 1, 0, build: 5);
      expect(
        const AppVersion(0, 1, 0, build: 6).compareNewer(current),
        greaterThan(0),
      );
      expect(const AppVersion(0, 1, 0, build: 5).compareNewer(current), 0);
      expect(
        const AppVersion(0, 1, 0, build: 4).compareNewer(current),
        lessThan(0),
      );
      expect(
        const AppVersion(0, 2, 0, build: 0).compareNewer(current),
        greaterThan(0),
      );
      expect(
        const AppVersion(1, 0, 0, build: 1).compareNewer(current),
        greaterThan(0),
      );
      expect(
        const AppVersion(0, 0, 9, build: 99).compareNewer(current),
        lessThan(0),
      );
    });

    test('строковые представления и равенство', () {
      const version = AppVersion(1, 4, 2, build: 8);
      expect(version.semver, '1.4.2');
      expect(version.toString(), '1.4.2+8');
      expect(const AppVersion(1, 4, 2).toString(), '1.4.2');
      expect(version, const AppVersion(1, 4, 2, build: 8));
      expect(version.hashCode, const AppVersion(1, 4, 2, build: 8).hashCode);
    });
  });
}
