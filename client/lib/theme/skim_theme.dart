import 'package:flutter/material.dart';

/// Brightness-adaptive semantic and surface tokens for skim.sci.
@immutable
class SkimColors extends ThemeExtension<SkimColors> {
  const SkimColors({
    required this.include,
    required this.exclude,
    required this.defer,
    required this.info,
    required this.frontier,
    required this.neutral,
    required this.subtleText,
    required this.cardBg,
    required this.elevatedBg,
    required this.border,
    required this.glowBorder,
    required this.accentGradient,
  });

  final Color include;
  final Color exclude;
  final Color defer;
  final Color info;
  final Color frontier;
  final Color neutral;
  final Color subtleText;
  final Color cardBg;
  final Color elevatedBg;
  final Color border;
  final Color glowBorder;
  final LinearGradient accentGradient;

  /// "Mineral Daylight" semantic & surface tokens.
  static const SkimColors light = SkimColors(
    include: Color(0xFF059669),
    exclude: Color(0xFFE11D48),
    defer: Color(0xFFD97706),
    info: Color(0xFF0284C7),
    frontier: Color(0xFF4F46E5),
    neutral: Color(0xFF475569),
    subtleText: Color(0xFF526277),
    cardBg: Color(0xFFFFFFFF),
    elevatedBg: Color(0xFFEBF1F8),
    border: Color(0xFFD8E2EE),
    glowBorder: Color(0x550891B2),
    accentGradient: LinearGradient(
      colors: <Color>[Color(0xFF0891B2), Color(0xFF4F46E5)],
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
    ),
  );

  /// "Obsidian Observatory" semantic & surface tokens.
  static const SkimColors dark = SkimColors(
    include: Color(0xFF34D399),
    exclude: Color(0xFFFB7185),
    defer: Color(0xFFFBBF24),
    info: Color(0xFF38BDF8),
    frontier: Color(0xFF818CF8),
    neutral: Color(0xFF94A3B8),
    subtleText: Color(0xFF94A3B8),
    cardBg: Color(0xFF0C1424),
    elevatedBg: Color(0xFF121E33),
    border: Color(0xFF1D2E4A),
    glowBorder: Color(0x6622D3EE),
    accentGradient: LinearGradient(
      colors: <Color>[Color(0xFF22D3EE), Color(0xFF818CF8)],
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
    ),
  );

  /// Resolves [SkimColors] from the active [Theme], falling back by brightness.
  static SkimColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<SkimColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  SkimColors copyWith({
    Color? include,
    Color? exclude,
    Color? defer,
    Color? info,
    Color? frontier,
    Color? neutral,
    Color? subtleText,
    Color? cardBg,
    Color? elevatedBg,
    Color? border,
    Color? glowBorder,
    LinearGradient? accentGradient,
  }) {
    return SkimColors(
      include: include ?? this.include,
      exclude: exclude ?? this.exclude,
      defer: defer ?? this.defer,
      info: info ?? this.info,
      frontier: frontier ?? this.frontier,
      neutral: neutral ?? this.neutral,
      subtleText: subtleText ?? this.subtleText,
      cardBg: cardBg ?? this.cardBg,
      elevatedBg: elevatedBg ?? this.elevatedBg,
      border: border ?? this.border,
      glowBorder: glowBorder ?? this.glowBorder,
      accentGradient: accentGradient ?? this.accentGradient,
    );
  }

  @override
  SkimColors lerp(ThemeExtension<SkimColors>? other, double t) {
    if (other is! SkimColors || t <= 0.0) {
      return this;
    }
    if (t >= 1.0) {
      return other;
    }
    return SkimColors(
      include: Color.lerp(include, other.include, t) ?? include,
      exclude: Color.lerp(exclude, other.exclude, t) ?? exclude,
      defer: Color.lerp(defer, other.defer, t) ?? defer,
      info: Color.lerp(info, other.info, t) ?? info,
      frontier: Color.lerp(frontier, other.frontier, t) ?? frontier,
      neutral: Color.lerp(neutral, other.neutral, t) ?? neutral,
      subtleText: Color.lerp(subtleText, other.subtleText, t) ?? subtleText,
      cardBg: Color.lerp(cardBg, other.cardBg, t) ?? cardBg,
      elevatedBg: Color.lerp(elevatedBg, other.elevatedBg, t) ?? elevatedBg,
      border: Color.lerp(border, other.border, t) ?? border,
      glowBorder: Color.lerp(glowBorder, other.glowBorder, t) ?? glowBorder,
      accentGradient: LinearGradient.lerp(
            accentGradient,
            other.accentGradient,
            t,
          ) ??
          accentGradient,
    );
  }
}

/// Futuristic minimalist Material 3 theme system for skim.sci:
/// - Light ("Mineral Daylight"): cool mineral canvas, crisp white cards,
///   electric cyan-teal primary, electric indigo secondary.
/// - Dark ("Obsidian Observatory"): deep cosmos canvas, layered midnight
///   surfaces, bioluminescent cyan primary, luminous indigo secondary.
class SkimTheme {
  const SkimTheme._();

  // Backward-compatible static palette constants.
  static const Color seedTeal = Color(0xFF0F766E);
  static const Color includeGreen = Color(0xFF15803D);
  static const Color excludeRed = Color(0xFFBE123C);
  static const Color deferAmber = Color(0xFFB45309);
  static const Color infoSlate = Color(0xFF334155);

  static const String monoFontFamily = 'monospace';

  static ThemeData light() {
    const primary = Color(0xFF0891B2);
    const secondary = Color(0xFF4F46E5);
    final baseScheme = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: Brightness.light,
    );
    final scheme = baseScheme.copyWith(
      primary: primary,
      onPrimary: const Color(0xFFFFFFFF),
      primaryContainer: const Color(0xFFCFFAFE),
      onPrimaryContainer: const Color(0xFF063C4D),
      secondary: secondary,
      onSecondary: const Color(0xFFFFFFFF),
      secondaryContainer: const Color(0xFFE0E7FF),
      onSecondaryContainer: const Color(0xFF1E1B4B),
      tertiary: const Color(0xFF0D9488),
      onTertiary: const Color(0xFFFFFFFF),
      tertiaryContainer: const Color(0xFFCCFBF1),
      onTertiaryContainer: const Color(0xFF134E4A),
      error: SkimColors.light.exclude,
      onError: const Color(0xFFFFFFFF),
      errorContainer: const Color(0xFFFFE4E6),
      onErrorContainer: const Color(0xFF881337),
      surface: SkimColors.light.cardBg,
      onSurface: const Color(0xFF0F172A),
      surfaceContainerLowest: const Color(0xFFFFFFFF),
      surfaceContainerLow: const Color(0xFFF7F9FC),
      surfaceContainer: const Color(0xFFF1F5FB),
      surfaceContainerHigh: SkimColors.light.elevatedBg,
      surfaceContainerHighest: SkimColors.light.elevatedBg,
      onSurfaceVariant: const Color(0xFF475569),
      outline: const Color(0xFFCBD5E1),
      outlineVariant: SkimColors.light.border,
      surfaceTint: Colors.transparent,
    );

    return _buildTheme(
      scheme: scheme,
      scaffoldBg: const Color(0xFFF3F6FA),
      skimColors: SkimColors.light,
    );
  }

  static ThemeData dark() {
    const primary = Color(0xFF22D3EE);
    const secondary = Color(0xFF818CF8);
    final baseScheme = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: Brightness.dark,
    );
    final scheme = baseScheme.copyWith(
      primary: primary,
      onPrimary: const Color(0xFF042430),
      primaryContainer: const Color(0xFF0B3648),
      onPrimaryContainer: const Color(0xFFA5F3FC),
      secondary: secondary,
      onSecondary: const Color(0xFF0F1338),
      secondaryContainer: const Color(0xFF1E224D),
      onSecondaryContainer: const Color(0xFFE0E7FF),
      tertiary: const Color(0xFF2DD4BF),
      onTertiary: const Color(0xFF042F2E),
      tertiaryContainer: const Color(0xFF113E3B),
      onTertiaryContainer: const Color(0xFF99F6E4),
      error: SkimColors.dark.exclude,
      onError: const Color(0xFF3B0614),
      errorContainer: const Color(0xFF4C0D1F),
      onErrorContainer: const Color(0xFFFFE4E6),
      surface: SkimColors.dark.cardBg,
      onSurface: const Color(0xFFF1F5F9),
      surfaceContainerLowest: const Color(0xFF050911),
      surfaceContainerLow: const Color(0xFF09101D),
      surfaceContainer: const Color(0xFF0E172A),
      surfaceContainerHigh: const Color(0xFF101B2E),
      surfaceContainerHighest: SkimColors.dark.elevatedBg,
      onSurfaceVariant: const Color(0xFF94A3B8),
      outline: const Color(0xFF2B3F63),
      outlineVariant: SkimColors.dark.border,
      surfaceTint: Colors.transparent,
    );

    return _buildTheme(
      scheme: scheme,
      scaffoldBg: const Color(0xFF060B14),
      skimColors: SkimColors.dark,
    );
  }

  static ThemeData _buildTheme({
    required ColorScheme scheme,
    required Color scaffoldBg,
    required SkimColors skimColors,
  }) {
    final isDark = scheme.brightness == Brightness.dark;
    final baseText = isDark
        ? Typography.material2021().white
        : Typography.material2021().black;

    final textTheme = baseText
        .apply(
          bodyColor: scheme.onSurface,
          displayColor: scheme.onSurface,
        )
        .copyWith(
          headlineMedium: baseText.headlineMedium?.copyWith(
            color: scheme.onSurface,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.6,
            height: 1.2,
          ),
          headlineSmall: baseText.headlineSmall?.copyWith(
            color: scheme.onSurface,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.45,
            height: 1.24,
          ),
          titleLarge: baseText.titleLarge?.copyWith(
            color: scheme.onSurface,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            height: 1.28,
          ),
          titleMedium: baseText.titleMedium?.copyWith(
            color: scheme.onSurface,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.15,
            height: 1.32,
          ),
          titleSmall: baseText.titleSmall?.copyWith(
            color: scheme.onSurface,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.05,
            height: 1.34,
          ),
          bodyLarge: baseText.bodyLarge?.copyWith(
            color: scheme.onSurface,
            height: 1.5,
          ),
          bodyMedium: baseText.bodyMedium?.copyWith(
            color: scheme.onSurface,
            height: 1.46,
          ),
          bodySmall: baseText.bodySmall?.copyWith(
            color: skimColors.subtleText,
            height: 1.38,
          ),
          labelLarge: baseText.labelLarge?.copyWith(
            color: scheme.onSurface,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.15,
          ),
          labelMedium: baseText.labelMedium?.copyWith(
            color: skimColors.subtleText,
            fontWeight: FontWeight.w500,
            letterSpacing: 0.15,
          ),
          labelSmall: baseText.labelSmall?.copyWith(
            color: skimColors.subtleText,
            fontWeight: FontWeight.w500,
            letterSpacing: 0.2,
          ),
        );

    return ThemeData(
      useMaterial3: true,
      brightness: scheme.brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: scaffoldBg,
      canvasColor: skimColors.cardBg,
      textTheme: textTheme,
      extensions: <ThemeExtension<dynamic>>[skimColors],
      appBarTheme: AppBarTheme(
        backgroundColor: skimColors.cardBg,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        surfaceTintColor: Colors.transparent,
        shape: Border(bottom: BorderSide(color: skimColors.border)),
      ),
      cardTheme: CardThemeData(
        color: skimColors.cardBg,
        elevation: 0,
        margin: EdgeInsets.zero,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: skimColors.border),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: skimColors.cardBg,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: skimColors.border),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: isDark ? skimColors.elevatedBg : skimColors.cardBg,
        elevation: isDark ? 6 : 4,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: skimColors.border),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: skimColors.border,
        thickness: 1,
        space: 1,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? const Color(0xFF08101E) : const Color(0xFFF8FAFC),
        hintStyle: TextStyle(color: skimColors.subtleText),
        labelStyle: TextStyle(color: skimColors.subtleText),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(color: skimColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(color: skimColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(color: scheme.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(color: scheme.error, width: 1.5),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w600,
            letterSpacing: 0.1,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: scheme.onSurface,
          side: BorderSide(color: skimColors.border),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w600,
            letterSpacing: 0.1,
          ),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          backgroundColor: skimColors.cardBg,
          foregroundColor: skimColors.subtleText,
          selectedBackgroundColor: scheme.primaryContainer,
          selectedForegroundColor: scheme.onPrimaryContainer,
          side: BorderSide(color: skimColors.border),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          visualDensity: VisualDensity.compact,
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: skimColors.cardBg,
        indicatorColor: scheme.primaryContainer,
        selectedIconTheme: IconThemeData(color: scheme.primary, size: 22),
        unselectedIconTheme: IconThemeData(
          color: skimColors.subtleText,
          size: 22,
        ),
        selectedLabelTextStyle: TextStyle(
          color: scheme.onSurface,
          fontWeight: FontWeight.w600,
          fontSize: 12,
          letterSpacing: 0.1,
        ),
        unselectedLabelTextStyle: TextStyle(
          color: skimColors.subtleText,
          fontWeight: FontWeight.w500,
          fontSize: 12,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: skimColors.cardBg,
        indicatorColor: scheme.primaryContainer,
        elevation: 0,
        height: 64,
        surfaceTintColor: Colors.transparent,
        iconTheme: WidgetStateProperty.resolveWith<IconThemeData>(
          (Set<WidgetState> states) {
            if (states.contains(WidgetState.selected)) {
              return IconThemeData(color: scheme.primary, size: 22);
            }
            return IconThemeData(color: skimColors.subtleText, size: 22);
          },
        ),
        labelTextStyle: WidgetStateProperty.resolveWith<TextStyle>(
          (Set<WidgetState> states) {
            if (states.contains(WidgetState.selected)) {
              return TextStyle(
                color: scheme.onSurface,
                fontWeight: FontWeight.w600,
                fontSize: 12,
              );
            }
            return TextStyle(
              color: skimColors.subtleText,
              fontWeight: FontWeight.w500,
              fontSize: 12,
            );
          },
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: skimColors.cardBg,
        selectedColor: scheme.primaryContainer,
        secondarySelectedColor: scheme.primaryContainer,
        disabledColor: skimColors.elevatedBg,
        checkmarkColor: scheme.primary,
        surfaceTintColor: Colors.transparent,
        side: BorderSide(color: skimColors.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        labelStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
        ),
        secondaryLabelStyle: TextStyle(
          color: scheme.onPrimaryContainer,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 350),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1A2842) : const Color(0xFF0F172A),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isDark ? skimColors.border : const Color(0xFF1E293B),
          ),
        ),
        textStyle: const TextStyle(
          color: Color(0xFFF8FAFC),
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: scheme.primary,
        unselectedLabelColor: skimColors.subtleText,
        indicatorColor: scheme.primary,
        dividerColor: skimColors.border,
        labelStyle: const TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 13,
          letterSpacing: 0.1,
        ),
        unselectedLabelStyle: const TextStyle(
          fontWeight: FontWeight.w500,
          fontSize: 13,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor:
            isDark ? const Color(0xFF16243D) : const Color(0xFF0F172A),
        contentTextStyle: const TextStyle(
          color: Color(0xFFF1F5F9),
          fontSize: 13.5,
        ),
        actionTextColor: const Color(0xFF22D3EE),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: isDark ? skimColors.border : const Color(0xFF1E293B),
          ),
        ),
      ),
    );
  }
}
