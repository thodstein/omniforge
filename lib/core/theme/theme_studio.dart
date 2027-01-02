import 'package:material_ui/material_ui.dart';

/// Акцентная палитра темы («тема-студия»).
///
/// Пользователь выбирает один из готовых акцентов; из seed строится
/// Material 3 схема, а для базового индиго сохраняются исторические
/// контрастные значения [AppTheme]. Все пары `primary/onPrimary` и
/// `primary/surfaceContainerLow` проверяются тестом на контраст WCAG AA.
class ThemeAccent {
  const ThemeAccent({required this.id, required this.seed});

  /// Стабильный идентификатор (хранится в настройках `ui.accent`).
  final String id;

  /// Seed-цвет для `ColorScheme.fromSeed`.
  final Color seed;

  /// Ключ локализации названия акцента.
  String get labelKey => 'settings.accent.$id';
}

/// Встроенные акценты темы. Первый — базовый индиго OmniForge.
const List<ThemeAccent> kThemeAccents = <ThemeAccent>[
  ThemeAccent(id: 'blue', seed: Color(0xFF2044B8)),
  ThemeAccent(id: 'teal', seed: Color(0xFF0F6E6E)),
  ThemeAccent(id: 'violet', seed: Color(0xFF6D3BBF)),
  ThemeAccent(id: 'green', seed: Color(0xFF2E7D32)),
  ThemeAccent(id: 'amber', seed: Color(0xFF9A5B00)),
  ThemeAccent(id: 'rose', seed: Color(0xFFB03060)),
];

/// Базовый идентификатор акцента.
const String kDefaultAccentId = 'blue';

/// Возвращает акцент по идентификатору; неизвестный — базовый индиго.
ThemeAccent themeAccentById(String? id) {
  final normalized = (id ?? '').trim().toLowerCase();
  for (final accent in kThemeAccents) {
    if (accent.id == normalized) return accent;
  }
  return kThemeAccents.first;
}

/// Нормализует идентификатор акцента для сохранения в настройках.
String normalizeAccentId(String? id) => themeAccentById(id).id;
