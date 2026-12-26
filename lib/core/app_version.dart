/// Версия приложения в формате semver + номер сборки.
///
/// Используется для сравнения версий в обновлениях и отображения в настройках.
class AppVersion implements Comparable<AppVersion> {
  const AppVersion(this.major, this.minor, this.patch, {this.build = 0});

  final int major;
  final int minor;
  final int patch;
  final int build;

  static const AppVersion zero = AppVersion(0, 0, 0, build: 0);

  /// Разбирает `1.2.3`, `1.2.3+45` или `1.2.3 (build 45)`. Возвращает `null` при ошибке.
  static AppVersion? tryParse(String raw, {int? build}) {
    final trimmed = raw.trim().replaceAll(RegExp(r'^v'), '');
    if (trimmed.isEmpty) return null;
    final match = RegExp(r'^(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?')
        .firstMatch(trimmed);
    if (match == null) return null;
    final parsedBuild = build ?? int.tryParse(match.group(4) ?? '') ?? 0;
    return AppVersion(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      build: parsedBuild,
    );
  }

  /// Сравнение версий: semver приоритетнее номера сборки.
  ///
  /// Возвращает `> 0`, если `this` новее [other], `0` при равенстве, `< 0` если старее.
  int compareNewer(AppVersion other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);
    return build.compareTo(other.build);
  }

  @override
  int compareTo(AppVersion other) => compareNewer(other);

  String get semver => '$major.$minor.$patch';

  @override
  bool operator ==(Object other) =>
      other is AppVersion &&
      other.major == major &&
      other.minor == minor &&
      other.patch == patch &&
      other.build == build;

  @override
  int get hashCode => Object.hash(major, minor, patch, build);

  @override
  String toString() => build > 0 ? '$semver+$build' : semver;
}
