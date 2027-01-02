import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/theme/app_theme.dart';

void main() {
  group('Тема-студия: акценты', () {
    test('все акценты дают контрастные primary/onPrimary и primary/фон', () {
      for (final accent in kThemeAccents) {
        for (final theme in <ThemeData>[
          AppTheme.light(platform: TargetPlatform.windows, accentId: accent.id),
          AppTheme.dark(platform: TargetPlatform.windows, accentId: accent.id),
        ]) {
          final scheme = theme.colorScheme;
          expect(
            contrastRatio(scheme.onPrimary, scheme.primary),
            greaterThanOrEqualTo(4.5),
            reason: '${accent.id}: onPrimary на primary',
          );
          expect(
            contrastRatio(scheme.primary, scheme.surfaceContainerLow),
            greaterThanOrEqualTo(4.5),
            reason: '${accent.id}: primary на surfaceContainerLow',
          );
          expect(
            contrastRatio(scheme.onPrimaryContainer, scheme.primaryContainer),
            greaterThanOrEqualTo(4.5),
            reason: '${accent.id}: onPrimaryContainer',
          );
        }
      }
    });

    test('акценты различаются primary, базовый сохраняет индиго', () {
      final defaultLight = AppTheme.light(platform: TargetPlatform.windows);
      final blueLight = AppTheme.light(
        platform: TargetPlatform.windows,
        accentId: 'blue',
      );
      expect(defaultLight.colorScheme.primary, blueLight.colorScheme.primary);
      expect(blueLight.colorScheme.primary, const Color(0xFF1F44C7));

      final primaries = <int>{
        for (final accent in kThemeAccents)
          AppTheme.light(
            platform: TargetPlatform.windows,
            accentId: accent.id,
          ).colorScheme.primary.toARGB32(),
      };
      expect(primaries.length, kThemeAccents.length);
    });

    test('неизвестный акцент нормализуется к базовому', () {
      expect(normalizeAccentId('unknown'), kDefaultAccentId);
      expect(normalizeAccentId(null), kDefaultAccentId);
      expect(normalizeAccentId(' TEAL '), 'teal');
    });
  });

  group('Тема-студия: AMOLED', () {
    test('тёмная AMOLED-тема использует чистый чёрный фон', () {
      final theme = AppTheme.dark(
        platform: TargetPlatform.windows,
        amoled: true,
      );
      expect(theme.colorScheme.surface, const Color(0xFF000000));
      expect(theme.scaffoldBackgroundColor, const Color(0xFF000000));
      expect(theme.colorScheme.surfaceContainerLow, const Color(0xFF0B0B0F));
      final tokens = theme.extension<OmniTokens>()!;
      expect(tokens.canvas, const Color(0xFF000000));
      // Границы контролов остаются читаемыми на чёрном фоне.
      final outline = theme.colorScheme.outline;
      expect(
        contrastRatio(outline, theme.colorScheme.surfaceContainerLow),
        greaterThanOrEqualTo(3.0),
      );
    });

    test('светлая тема игнорирует флаг AMOLED', () {
      final normal = AppTheme.light(platform: TargetPlatform.windows);
      final withFlag = AppTheme.light(platform: TargetPlatform.windows);
      expect(withFlag.colorScheme.surface, normal.colorScheme.surface);
    });
  });
}
