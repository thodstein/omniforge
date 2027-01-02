import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import 'theme_studio.dart';

export 'theme_studio.dart';

/// Коэффициент контрастности WCAG 2.1 между двумя цветами (от 1 до 21).
///
/// Используется в тестах дизайн-токенов и документации: для текста на фоне
/// требуется не менее 4.5:1, для границ интерактивных элементов — 3:1.
double contrastRatio(Color first, Color second) {
  final a = first.computeLuminance();
  final b = second.computeLuminance();
  final lighter = a >= b ? a : b;
  final darker = a >= b ? b : a;
  return (lighter + 0.05) / (darker + 0.05);
}

/// Семантические токены дизайн-системы OmniForge.
///
/// Визуальное направление: «рабочий стол мастера» — прохладная бумажная
/// поверхность, глубокий индиго-чернила, янтарный сигнал для акцентов и
/// бирюза для подтверждённых состояний. Токены живут в [ThemeExtension],
/// поэтому экраны не используют одноразовые `Color(0x...)`.
///
/// Контраст пар «текст на контейнере» проверяется тестом
/// `test/core/theme_contrast_test.dart`:
/// - `confirmed` на `confirmedContainer`: светлая тема ≥ 4.5:1 (5.27),
///   тёмная ≥ 4.5:1 (6.82);
/// - `warning` на `warningContainer`: светлая ≥ 4.5:1 (5.07),
///   тёмная ≥ 4.5:1 (7.93);
/// - `onSignalContainer` на `signalContainer`: ≥ 4.5:1 в обеих темах;
/// - сигнал и предупреждение в тёмной теме — разные цвета и контейнеры.
@immutable
class OmniTokens extends ThemeExtension<OmniTokens> {
  const OmniTokens({
    required this.brandInk,
    required this.signal,
    required this.signalContainer,
    required this.onSignalContainer,
    required this.confirmed,
    required this.confirmedContainer,
    required this.warning,
    required this.warningContainer,
    required this.canvas,
    required this.raised,
    required this.hairline,
    required this.heroGradientStart,
    required this.heroGradientEnd,
  });

  final Color brandInk;
  final Color signal;
  final Color signalContainer;
  final Color onSignalContainer;
  final Color confirmed;
  final Color confirmedContainer;
  final Color warning;
  final Color warningContainer;
  final Color canvas;
  final Color raised;

  /// Тонкая декоративная линия (разделители, фоновые акценты).
  ///
  /// Не используется как граница полей ввода/карточек: для них применяется
  /// `ColorScheme.outline` с контрастом ≥ 3:1.
  final Color hairline;
  final Color heroGradientStart;
  final Color heroGradientEnd;

  static const OmniTokens light = OmniTokens(
    brandInk: Color(0xFF15275C),
    signal: Color(0xFFE39A1A),
    signalContainer: Color(0xFFFFEBC7),
    onSignalContainer: Color(0xFF3C2600),
    // Затемнён до 5.27:1 на confirmedContainer (было 4.19:1).
    confirmed: Color(0xFF0B6B75),
    confirmedContainer: Color(0xFFCFF3F4),
    // 5.07:1 на warningContainer.
    warning: Color(0xFF8F5500),
    warningContainer: Color(0xFFFFE8C2),
    canvas: Color(0xFFF3F6FC),
    raised: Color(0xFFFFFFFF),
    hairline: Color(0xFFCBD6EA),
    heroGradientStart: Color(0xFF1C3FAE),
    heroGradientEnd: Color(0xFF0E6E7A),
  );

  static const OmniTokens dark = OmniTokens(
    brandInk: Color(0xFFB9C8FF),
    signal: Color(0xFFF3B855),
    signalContainer: Color(0xFF4B3405),
    onSignalContainer: Color(0xFFFFDFA3),
    confirmed: Color(0xFF63D6DC),
    confirmedContainer: Color(0xFF0C3E43),
    // Предупреждение отделено от янтарного сигнала: тёплый оранжевый
    // (контраст на warningContainer 7.93:1) и собственный контейнер.
    warning: Color(0xFFFFB68A),
    warningContainer: Color(0xFF4A2412),
    canvas: Color(0xFF0A1020),
    raised: Color(0xFF111A30),
    hairline: Color(0xFF2A3A5B),
    heroGradientStart: Color(0xFF172C6B),
    heroGradientEnd: Color(0xFF0A4D57),
  );

  /// Тёмная тема с чистым чёрным фоном для AMOLED/OLED-экранов.
  ///
  /// Контрастные токены состояний совпадают с [dark]; меняются только
  /// поверхности и декоративные линии.
  static const OmniTokens amoled = OmniTokens(
    brandInk: Color(0xFFB9C8FF),
    signal: Color(0xFFF3B855),
    signalContainer: Color(0xFF4B3405),
    onSignalContainer: Color(0xFFFFDFA3),
    confirmed: Color(0xFF63D6DC),
    confirmedContainer: Color(0xFF0C3E43),
    warning: Color(0xFFFFB68A),
    warningContainer: Color(0xFF4A2412),
    canvas: Color(0xFF000000),
    raised: Color(0xFF0B0B0F),
    hairline: Color(0xFF26262B),
    heroGradientStart: Color(0xFF061026),
    heroGradientEnd: Color(0xFF062A2E),
  );

  @override
  OmniTokens copyWith({
    Color? brandInk,
    Color? signal,
    Color? signalContainer,
    Color? onSignalContainer,
    Color? confirmed,
    Color? confirmedContainer,
    Color? warning,
    Color? warningContainer,
    Color? canvas,
    Color? raised,
    Color? hairline,
    Color? heroGradientStart,
    Color? heroGradientEnd,
  }) {
    return OmniTokens(
      brandInk: brandInk ?? this.brandInk,
      signal: signal ?? this.signal,
      signalContainer: signalContainer ?? this.signalContainer,
      onSignalContainer: onSignalContainer ?? this.onSignalContainer,
      confirmed: confirmed ?? this.confirmed,
      confirmedContainer: confirmedContainer ?? this.confirmedContainer,
      warning: warning ?? this.warning,
      warningContainer: warningContainer ?? this.warningContainer,
      canvas: canvas ?? this.canvas,
      raised: raised ?? this.raised,
      hairline: hairline ?? this.hairline,
      heroGradientStart: heroGradientStart ?? this.heroGradientStart,
      heroGradientEnd: heroGradientEnd ?? this.heroGradientEnd,
    );
  }

  @override
  OmniTokens lerp(ThemeExtension<OmniTokens>? other, double t) {
    if (other is! OmniTokens) return this;
    return OmniTokens(
      brandInk: Color.lerp(brandInk, other.brandInk, t)!,
      signal: Color.lerp(signal, other.signal, t)!,
      signalContainer: Color.lerp(signalContainer, other.signalContainer, t)!,
      onSignalContainer: Color.lerp(
        onSignalContainer,
        other.onSignalContainer,
        t,
      )!,
      confirmed: Color.lerp(confirmed, other.confirmed, t)!,
      confirmedContainer: Color.lerp(
        confirmedContainer,
        other.confirmedContainer,
        t,
      )!,
      warning: Color.lerp(warning, other.warning, t)!,
      warningContainer: Color.lerp(
        warningContainer,
        other.warningContainer,
        t,
      )!,
      canvas: Color.lerp(canvas, other.canvas, t)!,
      raised: Color.lerp(raised, other.raised, t)!,
      hairline: Color.lerp(hairline, other.hairline, t)!,
      heroGradientStart: Color.lerp(
        heroGradientStart,
        other.heroGradientStart,
        t,
      )!,
      heroGradientEnd: Color.lerp(heroGradientEnd, other.heroGradientEnd, t)!,
    );
  }
}

/// Шкала отступов и радиусов (4/8/12/16/24/32).
abstract final class OmniSpace {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double radiusSm = 10;
  static const double radiusMd = 14;
  static const double radiusLg = 20;
  static const double contentMaxWidth = 1280;
}

extension OmniThemeContext on BuildContext {
  /// Семантические токены текущей темы.
  OmniTokens get omniTokens =>
      Theme.of(this).extension<OmniTokens>() ??
      (Theme.of(this).brightness == Brightness.dark
          ? OmniTokens.dark
          : OmniTokens.light);
}

/// Дизайн-система OmniForge (Material 3): светлая и тёмная темы из одного seed.
class AppTheme {
  AppTheme._();

  /// Фирменный цвет-семя (глубокий индиго).
  static const Color seed = Color(0xFF2044B8);

  /// Акцентный шрифт заголовков и дисплейных стилей (Montserrat).
  static const String displayFont = 'Montserrat';

  /// Основной UI-шрифт (Roboto, 400/700).
  static const String bodyFont = 'Roboto';

  /// Моноширинное семейство для кодов, токенов, путей и хешей.
  static const String monoFont = 'monospace';

  /// Светлая тема. [accentId] выбирает акцент из [kThemeAccents]
  /// (неизвестный/пустой — базовый индиго).
  static ThemeData light({
    TargetPlatform? platform,
    String accentId = kDefaultAccentId,
  }) => _build(Brightness.light, platform, accentId: accentId);

  /// Тёмная тема. [amoled] включает чистый чёрный фон для OLED-экранов.
  static ThemeData dark({
    TargetPlatform? platform,
    String accentId = kDefaultAccentId,
    bool amoled = false,
  }) => _build(Brightness.dark, platform, accentId: accentId, amoled: amoled);

  static ThemeData _build(
    Brightness brightness,
    TargetPlatform? platform, {
    String accentId = kDefaultAccentId,
    bool amoled = false,
  }) {
    final isDark = brightness == Brightness.dark;
    final useAmoled = isDark && amoled;
    final accent = themeAccentById(accentId);
    final isDefaultAccent = accent.id == kDefaultAccentId;
    final effectivePlatform = platform ?? defaultTargetPlatform;
    final desktop =
        effectivePlatform == TargetPlatform.windows ||
        effectivePlatform == TargetPlatform.macOS ||
        effectivePlatform == TargetPlatform.linux;
    final density = platform == null
        ? VisualDensity.adaptivePlatformDensity
        : (desktop ? VisualDensity.compact : VisualDensity.standard);
    final buttonMinHeight = desktop ? 40.0 : 48.0;
    final seeded = ColorScheme.fromSeed(
      seedColor: accent.seed,
      brightness: brightness,
    );
    final tokens = useAmoled
        ? OmniTokens.amoled
        : (isDark ? OmniTokens.dark : OmniTokens.light);
    final scheme = seeded.copyWith(
      primary: isDefaultAccent
          ? (isDark ? const Color(0xFFA8BBFF) : const Color(0xFF1F44C7))
          : seeded.primary,
      onPrimary: isDefaultAccent
          ? (isDark ? const Color(0xFF0B1C54) : const Color(0xFFFFFFFF))
          : seeded.onPrimary,
      primaryContainer: isDefaultAccent
          ? (isDark ? const Color(0xFF23386F) : const Color(0xFFDCE5FF))
          : seeded.primaryContainer,
      onPrimaryContainer: isDefaultAccent
          ? (isDark ? const Color(0xFFD9E3FF) : const Color(0xFF0D1F52))
          : seeded.onPrimaryContainer,
      secondary: isDark ? tokens.confirmed : const Color(0xFF0F6F7A),
      onSecondary: isDark ? const Color(0xFF00363B) : const Color(0xFFFFFFFF),
      secondaryContainer: isDark
          ? const Color(0xFF14454A)
          : const Color(0xFFCFF3F4),
      onSecondaryContainer: isDark
          ? const Color(0xFFB8F0F3)
          : const Color(0xFF053B40),
      tertiary: isDark ? tokens.signal : tokens.warning,
      onTertiary: isDark ? const Color(0xFF2B1A00) : const Color(0xFFFFFFFF),
      tertiaryContainer: tokens.signalContainer,
      onTertiaryContainer: tokens.onSignalContainer,
      error: isDark ? const Color(0xFFFFB4AB) : const Color(0xFFB3261E),
      surface: tokens.canvas,
      onSurface: isDark ? const Color(0xFFE6ECF8) : const Color(0xFF131A2A),
      onSurfaceVariant: isDark
          ? const Color(0xFFA9B7D2)
          : const Color(0xFF48556F),
      surfaceContainerLowest: useAmoled
          ? const Color(0xFF000000)
          : (isDark ? const Color(0xFF0C1324) : const Color(0xFFFFFFFF)),
      surfaceContainerLow: tokens.raised,
      surfaceContainer: useAmoled
          ? const Color(0xFF101014)
          : (isDark ? const Color(0xFF16213A) : const Color(0xFFECF1FA)),
      surfaceContainerHigh: useAmoled
          ? const Color(0xFF16161B)
          : (isDark ? const Color(0xFF1E2C4B) : const Color(0xFFE3EAF7)),
      surfaceContainerHighest: useAmoled
          ? const Color(0xFF1E1E25)
          : (isDark ? const Color(0xFF27385D) : const Color(0xFFD9E3F3)),
      // outline — контрастная граница контролов и карточек (≥ 3:1).
      // outlineVariant остаётся для декоративных разделителей.
      outline: isDark ? const Color(0xFF7C8EB2) : const Color(0xFF66758F),
      outlineVariant: tokens.hairline,
      surfaceTint: isDefaultAccent
          ? (isDark ? const Color(0xFFA8BBFF) : const Color(0xFF1F44C7))
          : seeded.primary,
    );

    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      brightness: brightness,
      visualDensity: density,
      materialTapTargetSize: desktop
          ? MaterialTapTargetSize.shrinkWrap
          : MaterialTapTargetSize.padded,
      splashFactory: InkSparkle.splashFactory,
    );

    final textTheme = _textTheme(base.textTheme, scheme);
    final controlBorder = BorderSide(color: scheme.outline);
    final buttonPadding = EdgeInsets.symmetric(
      horizontal: desktop ? 16 : 20,
      vertical: desktop ? 8 : 12,
    );
    return base.copyWith(
      textTheme: textTheme,
      primaryTextTheme: _textTheme(base.primaryTextTheme, scheme),
      scaffoldBackgroundColor: scheme.surface,
      extensions: <ThemeExtension<dynamic>>[tokens],
      cardTheme: CardThemeData(
        elevation: 0,
        color: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusLg),
          side: controlBorder,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusLg),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(OmniSpace.radiusLg),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          borderSide: controlBorder,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          borderSide: controlBorder,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          borderSide: BorderSide(color: scheme.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          borderSide: BorderSide(color: scheme.error, width: 2),
        ),
        filled: true,
        fillColor: scheme.surfaceContainerLow,
        contentPadding: EdgeInsets.symmetric(
          horizontal: OmniSpace.md,
          vertical: desktop ? 10 : OmniSpace.md,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: Size(64, buttonMinHeight),
          padding: buttonPadding,
          textStyle: textTheme.labelLarge,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: Size(64, buttonMinHeight),
          padding: EdgeInsets.symmetric(
            horizontal: desktop ? 14 : 18,
            vertical: desktop ? 8 : 12,
          ),
          textStyle: textTheme.labelLarge,
          side: controlBorder,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: Size(48, buttonMinHeight),
          textStyle: textTheme.labelLarge,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(OmniSpace.radiusSm),
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: Size(buttonMinHeight, buttonMinHeight),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusSm),
        ),
        side: controlBorder,
        labelStyle: textTheme.labelMedium,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: isDark
            ? const Color(0xFF23365E)
            : const Color(0xFF17254B),
        contentTextStyle: textTheme.bodyMedium?.copyWith(
          color: isDark ? const Color(0xFFEAF0FF) : Colors.white,
        ),
        actionTextColor: const Color(0xFFFFD58A),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        indicatorColor: scheme.primaryContainer,
        selectedIconTheme: IconThemeData(color: scheme.onPrimaryContainer),
        selectedLabelTextStyle: textTheme.labelLarge?.copyWith(
          color: scheme.primary,
          fontWeight: FontWeight.w600,
        ),
        unselectedIconTheme: IconThemeData(color: scheme.onSurfaceVariant),
        unselectedLabelTextStyle: textTheme.labelMedium?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
        labelType: NavigationRailLabelType.all,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        indicatorColor: scheme.primaryContainer,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return textTheme.labelMedium?.copyWith(
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          );
        }),
      ),
      listTileTheme: ListTileThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
        ),
        minVerticalPadding: 10,
        iconColor: scheme.onSurfaceVariant,
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        space: 1,
        thickness: 1,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? scheme.onPrimary
              : scheme.outline,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? scheme.primary
              : scheme.surfaceContainerHighest,
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
        linearTrackColor: scheme.surfaceContainerHighest,
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 500),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF2A3C66) : const Color(0xFF1A2748),
          borderRadius: BorderRadius.circular(OmniSpace.radiusSm),
        ),
        textStyle: textTheme.bodySmall?.copyWith(color: Colors.white),
      ),
    );
  }

  /// Типографика: Roboto — весь интерфейс, Montserrat — только дисплейные
  /// стили и заголовки верхнего уровня. Начертания 500/600 запрашиваются
  /// семантически и отображаются ближайшими файлами Roboto (400/700).
  static TextTheme _textTheme(TextTheme base, ColorScheme scheme) {
    final body = base.apply(
      fontFamily: bodyFont,
      fontFamilyFallback: const <String>[monoFont],
      bodyColor: scheme.onSurface,
      displayColor: scheme.onSurface,
    );
    TextStyle? display(
      TextStyle? style,
      double size,
      double height, {
      FontWeight weight = FontWeight.w700,
    }) => style?.copyWith(
      fontFamily: displayFont,
      fontSize: size,
      fontWeight: weight,
      height: height,
      letterSpacing: -0.2,
      color: scheme.onSurface,
    );
    return body.copyWith(
      displayLarge: display(body.displayLarge, 48, 1.1),
      displayMedium: display(body.displayMedium, 40, 1.14),
      displaySmall: display(body.displaySmall, 34, 1.18),
      headlineLarge: display(
        body.headlineLarge,
        30,
        1.2,
        weight: FontWeight.w600,
      ),
      headlineMedium: display(
        body.headlineMedium,
        26,
        1.22,
        weight: FontWeight.w600,
      ),
      headlineSmall: display(
        body.headlineSmall,
        22,
        1.24,
        weight: FontWeight.w600,
      ),
      titleLarge: display(body.titleLarge, 20, 1.28, weight: FontWeight.w600),
      titleMedium: body.titleMedium?.copyWith(
        fontFamily: bodyFont,
        fontWeight: FontWeight.w600,
        fontSize: 17,
        height: 1.32,
      ),
      titleSmall: body.titleSmall?.copyWith(
        fontFamily: bodyFont,
        fontWeight: FontWeight.w500,
        fontSize: 15,
        height: 1.32,
      ),
      bodyLarge: body.bodyLarge?.copyWith(fontSize: 15, height: 1.5),
      bodyMedium: body.bodyMedium?.copyWith(fontSize: 14, height: 1.45),
      bodySmall: body.bodySmall?.copyWith(fontSize: 12.5, height: 1.4),
      labelLarge: body.labelLarge?.copyWith(
        fontFamily: bodyFont,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
      ),
      labelMedium: body.labelMedium?.copyWith(
        fontFamily: bodyFont,
        fontSize: 12.5,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.1,
      ),
      labelSmall: body.labelSmall?.copyWith(
        fontFamily: bodyFont,
        fontSize: 11.5,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.15,
      ),
    );
  }
}
