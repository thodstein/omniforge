import 'package:material_ui/material_ui.dart';

/// Семантические токены дизайн-системы OmniForge.
///
/// Визуальное направление: «рабочий стол мастера» — прохладная бумажная
/// поверхность, глубокий индиго-чернила, янтарный сигнал для акцентов и
/// бирюза для подтверждённых состояний. Токены живут в [ThemeExtension],
/// поэтому экраны не используют одноразовые `Color(0x...)`.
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
  final Color hairline;
  final Color heroGradientStart;
  final Color heroGradientEnd;

  static const OmniTokens light = OmniTokens(
    brandInk: Color(0xFF15275C),
    signal: Color(0xFFE39A1A),
    signalContainer: Color(0xFFFFEBC7),
    onSignalContainer: Color(0xFF3C2600),
    confirmed: Color(0xFF0E7C86),
    confirmedContainer: Color(0xFFCFF3F4),
    warning: Color(0xFF9A5B00),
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
    warning: Color(0xFFF3B855),
    warningContainer: Color(0xFF4B3405),
    canvas: Color(0xFF0A1020),
    raised: Color(0xFF111A30),
    hairline: Color(0xFF2A3A5B),
    heroGradientStart: Color(0xFF172C6B),
    heroGradientEnd: Color(0xFF0A4D57),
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

  /// Акцентный шрифт заголовков (Montserrat из донора ImageToolbox).
  static const String displayFont = 'Montserrat';
  static const String bodyFont = 'Roboto';

  static ThemeData light() => _build(Brightness.light);

  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final seeded = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
    );
    final tokens = isDark ? OmniTokens.dark : OmniTokens.light;
    final scheme = seeded.copyWith(
      primary: isDark ? const Color(0xFFA8BBFF) : const Color(0xFF1F44C7),
      onPrimary: isDark ? const Color(0xFF0B1C54) : const Color(0xFFFFFFFF),
      primaryContainer: isDark
          ? const Color(0xFF23386F)
          : const Color(0xFFDCE5FF),
      onPrimaryContainer: isDark
          ? const Color(0xFFD9E3FF)
          : const Color(0xFF0D1F52),
      secondary: isDark ? tokens.confirmed : const Color(0xFF0F6F7A),
      onSecondary: isDark ? const Color(0xFF00363B) : const Color(0xFFFFFFFF),
      secondaryContainer: isDark
          ? const Color(0xFF14454A)
          : const Color(0xFFCFF3F4),
      onSecondaryContainer: isDark
          ? const Color(0xFFB8F0F3)
          : const Color(0xFF053B40),
      tertiary: isDark ? tokens.signal : const Color(0xFF9A5B00),
      onTertiary: isDark ? const Color(0xFF2B1A00) : const Color(0xFFFFFFFF),
      tertiaryContainer: tokens.signalContainer,
      onTertiaryContainer: tokens.onSignalContainer,
      error: isDark ? const Color(0xFFFFB4AB) : const Color(0xFFB3261E),
      surface: tokens.canvas,
      onSurface: isDark ? const Color(0xFFE6ECF8) : const Color(0xFF131A2A),
      onSurfaceVariant: isDark
          ? const Color(0xFFA9B7D2)
          : const Color(0xFF48556F),
      surfaceContainerLowest: isDark
          ? const Color(0xFF0C1324)
          : const Color(0xFFFFFFFF),
      surfaceContainerLow: tokens.raised,
      surfaceContainer: isDark
          ? const Color(0xFF16213A)
          : const Color(0xFFECF1FA),
      surfaceContainerHigh: isDark
          ? const Color(0xFF1E2C4B)
          : const Color(0xFFE3EAF7),
      surfaceContainerHighest: isDark
          ? const Color(0xFF27385D)
          : const Color(0xFFD9E3F3),
      outline: isDark ? const Color(0xFF7C8EB2) : const Color(0xFF66758F),
      outlineVariant: tokens.hairline,
      surfaceTint: isDark ? const Color(0xFFA8BBFF) : const Color(0xFF1F44C7),
    );

    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      brightness: brightness,
      visualDensity: VisualDensity.standard,
      splashFactory: InkSparkle.splashFactory,
    );

    final textTheme = _textTheme(base.textTheme, scheme);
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
          side: BorderSide(color: scheme.outlineVariant),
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
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
        filled: true,
        fillColor: scheme.surfaceContainerLow,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: OmniSpace.md,
          vertical: OmniSpace.md,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(64, 48),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          textStyle: textTheme.labelLarge,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(64, 48),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          textStyle: textTheme.labelLarge,
          side: BorderSide(color: scheme.outlineVariant),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 48),
          textStyle: textTheme.labelLarge,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(OmniSpace.radiusSm),
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusSm),
        ),
        side: BorderSide(color: scheme.outlineVariant),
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
        actionTextColor: isDark
            ? const Color(0xFFFFD58A)
            : const Color(0xFFFFD58A),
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
          fontWeight: FontWeight.w700,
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
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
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

  static TextTheme _textTheme(TextTheme base, ColorScheme scheme) {
    final body = base.apply(
      fontFamily: bodyFont,
      bodyColor: scheme.onSurface,
      displayColor: scheme.onSurface,
    );
    TextStyle? display(TextStyle? style, double size, double height) =>
        style?.copyWith(
          fontFamily: displayFont,
          fontSize: size,
          fontWeight: FontWeight.w700,
          height: height,
          letterSpacing: -0.2,
          color: scheme.onSurface,
        );
    return body.copyWith(
      displayLarge: display(body.displayLarge, 48, 1.1),
      displayMedium: display(body.displayMedium, 40, 1.14),
      displaySmall: display(body.displaySmall, 34, 1.18),
      headlineLarge: display(body.headlineLarge, 30, 1.2),
      headlineMedium: display(body.headlineMedium, 26, 1.22),
      headlineSmall: display(body.headlineSmall, 22, 1.24),
      titleLarge: display(body.titleLarge, 20, 1.28),
      titleMedium: display(body.titleMedium, 17, 1.32),
      titleSmall: body.titleSmall?.copyWith(
        fontFamily: displayFont,
        fontWeight: FontWeight.w700,
        fontSize: 15,
        height: 1.32,
      ),
      bodyLarge: body.bodyLarge?.copyWith(fontSize: 15, height: 1.5),
      bodyMedium: body.bodyMedium?.copyWith(fontSize: 14, height: 1.45),
      bodySmall: body.bodySmall?.copyWith(fontSize: 12.5, height: 1.4),
      labelLarge: body.labelLarge?.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.1,
      ),
      labelMedium: body.labelMedium?.copyWith(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
      ),
      labelSmall: body.labelSmall?.copyWith(
        fontSize: 11.5,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.15,
      ),
    );
  }
}
