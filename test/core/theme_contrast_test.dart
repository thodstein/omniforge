import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/theme/app_theme.dart';

void main() {
  group('Контраст токенов OmniTokens (WCAG 2.1)', () {
    test('подтверждённое состояние читается на контейнере (≥ 4.5:1)', () {
      expect(
        contrastRatio(
          OmniTokens.light.confirmed,
          OmniTokens.light.confirmedContainer,
        ),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrastRatio(
          OmniTokens.dark.confirmed,
          OmniTokens.dark.confirmedContainer,
        ),
        greaterThanOrEqualTo(4.5),
      );
    });

    test('предупреждение и сигнал читаются на своих контейнерах (≥ 4.5:1)', () {
      for (final tokens in <OmniTokens>[OmniTokens.light, OmniTokens.dark]) {
        expect(
          contrastRatio(tokens.warning, tokens.warningContainer),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          contrastRatio(tokens.onSignalContainer, tokens.signalContainer),
          greaterThanOrEqualTo(4.5),
        );
      }
    });

    test('в тёмной теме сигнал и предупреждение различаются', () {
      expect(OmniTokens.dark.signal, isNot(OmniTokens.dark.warning));
      expect(
        OmniTokens.dark.signalContainer,
        isNot(OmniTokens.dark.warningContainer),
      );
    });

    test('границы контролов и карточек темы контрастны (≥ 3:1)', () {
      for (final theme in <ThemeData>[
        AppTheme.light(platform: TargetPlatform.android),
        AppTheme.dark(platform: TargetPlatform.android),
      ]) {
        final scheme = theme.colorScheme;
        // Карточка: граница outline на поверхности surfaceContainerLow.
        final cardSide =
            (theme.cardTheme.shape! as RoundedRectangleBorder).side;
        expect(cardSide.color, scheme.outline);
        expect(
          contrastRatio(cardSide.color, scheme.surfaceContainerLow),
          greaterThanOrEqualTo(3.0),
        );
        // Поле ввода: enabledBorder — outline.
        final enabledBorder =
            theme.inputDecorationTheme.enabledBorder! as OutlineInputBorder;
        expect(enabledBorder.borderSide.color, scheme.outline);
        expect(
          contrastRatio(
            enabledBorder.borderSide.color,
            scheme.surfaceContainerLow,
          ),
          greaterThanOrEqualTo(3.0),
        );
        // Кнопка с обводкой: side — outline.
        final buttonSide = theme.outlinedButtonTheme.style!.side!.resolve(
          const <WidgetState>{},
        );
        expect(buttonSide!.color, scheme.outline);
        expect(
          contrastRatio(buttonSide.color, scheme.surfaceContainerLow),
          greaterThanOrEqualTo(3.0),
        );
      }
    });

    test('светлая тема: PillTone.confirmed и warning проходят 4.5:1', () {
      expect(
        contrastRatio(
          OmniTokens.light.confirmed,
          OmniTokens.light.confirmedContainer,
        ),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrastRatio(
          OmniTokens.light.warning,
          OmniTokens.light.warningContainer,
        ),
        greaterThanOrEqualTo(4.5),
      );
    });
  });

  group('Типографика и шрифты', () {
    test('Roboto — основной UI-шрифт, Montserrat — только заголовки', () {
      final textTheme = AppTheme.light().textTheme;
      for (final style in <TextStyle?>[
        textTheme.bodyLarge,
        textTheme.bodyMedium,
        textTheme.bodySmall,
        textTheme.titleMedium,
        textTheme.titleSmall,
        textTheme.labelLarge,
        textTheme.labelMedium,
        textTheme.labelSmall,
      ]) {
        expect(style?.fontFamily, AppTheme.bodyFont);
        expect(style?.fontFamilyFallback, contains(AppTheme.monoFont));
      }
      for (final style in <TextStyle?>[
        textTheme.displayLarge,
        textTheme.displayMedium,
        textTheme.displaySmall,
        textTheme.headlineLarge,
        textTheme.headlineMedium,
        textTheme.headlineSmall,
        textTheme.titleLarge,
      ]) {
        expect(style?.fontFamily, AppTheme.displayFont);
      }
    });

    test('начертания подписей умеренные (без массового w700)', () {
      final textTheme = AppTheme.dark().textTheme;
      expect(textTheme.labelLarge?.fontWeight, isNot(FontWeight.w700));
      expect(textTheme.labelMedium?.fontWeight, isNot(FontWeight.w700));
      expect(textTheme.labelSmall?.fontWeight, isNot(FontWeight.w700));
      expect(textTheme.titleMedium?.fontFamily, AppTheme.bodyFont);
      expect(textTheme.titleMedium?.fontWeight, isNot(FontWeight.w700));
    });

    test('pubspec регистрирует Roboto 400/700 и Montserrat 400/700', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(RegExp(r'family:\s*Roboto\b').hasMatch(pubspec), isTrue);
      expect(RegExp(r'family:\s*Montserrat\b').hasMatch(pubspec), isTrue);
      final robotoBlock = pubspec.substring(pubspec.indexOf('family: Roboto'));
      expect(robotoBlock, contains('assets/fonts/Roboto-Regular.ttf'));
      expect(robotoBlock, contains('assets/fonts/Roboto-Bold.ttf'));
      expect(robotoBlock, contains('weight: 400'));
      expect(robotoBlock, contains('weight: 700'));
      expect(File('assets/fonts/Roboto-Regular.ttf').existsSync(), isTrue);
      expect(File('assets/fonts/Roboto-Bold.ttf').existsSync(), isTrue);
      expect(File('assets/fonts/Montserrat-Regular.ttf').existsSync(), isTrue);
      expect(File('assets/fonts/Montserrat-Variable.ttf').existsSync(), isTrue);
    });
  });

  group('Плотность интерфейса', () {
    test('desktop: компактная плотность и кнопки 40 dp', () {
      final theme = AppTheme.light(platform: TargetPlatform.windows);
      expect(theme.visualDensity, VisualDensity.compact);
      expect(theme.materialTapTargetSize, MaterialTapTargetSize.shrinkWrap);
      final filled = theme.filledButtonTheme.style!.minimumSize!.resolve(
        const <WidgetState>{},
      );
      expect(filled, const Size(64, 40));
      final outlined = theme.outlinedButtonTheme.style!.minimumSize!.resolve(
        const <WidgetState>{},
      );
      expect(outlined, const Size(64, 40));
    });

    test('Android: стандартная плотность и тач-таргеты 48 dp', () {
      final theme = AppTheme.dark(platform: TargetPlatform.android);
      expect(theme.visualDensity, VisualDensity.standard);
      expect(theme.materialTapTargetSize, MaterialTapTargetSize.padded);
      final filled = theme.filledButtonTheme.style!.minimumSize!.resolve(
        const <WidgetState>{},
      );
      expect(filled, const Size(64, 48));
      final iconButton = theme.iconButtonTheme.style!.minimumSize!.resolve(
        const <WidgetState>{},
      );
      expect(iconButton, const Size(48, 48));
    });

    test('по умолчанию используется VisualDensity.adaptivePlatformDensity', () {
      final theme = AppTheme.light();
      expect(theme.visualDensity, VisualDensity.adaptivePlatformDensity);
    });
  });
}
