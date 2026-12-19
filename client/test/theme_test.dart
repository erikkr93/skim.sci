import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skim_sci/providers/skim_providers.dart';
import 'package:skim_sci/theme/skim_theme.dart';
import 'package:skim_sci/widgets/theme_mode_button.dart';

double _contrastRatio(Color foreground, Color background) {
  final l1 = foreground.computeLuminance();
  final l2 = background.computeLuminance();
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SkimTheme light & dark ThemeData', () {
    test('SkimTheme.light() configures Mineral Daylight palette and M3 sub-themes', () {
      final theme = SkimTheme.light();
      final ext = theme.extension<SkimColors>();

      expect(theme.useMaterial3, isTrue);
      expect(theme.brightness, Brightness.light);
      expect(theme.scaffoldBackgroundColor, const Color(0xFFF3F6FA));
      expect(theme.colorScheme.primary, const Color(0xFF0891B2));
      expect(theme.colorScheme.secondary, const Color(0xFF4F46E5));
      expect(theme.colorScheme.surfaceTint, Colors.transparent);
      expect(theme.cardTheme.surfaceTintColor, Colors.transparent);
      expect(theme.dialogTheme.surfaceTintColor, Colors.transparent);
      expect(theme.popupMenuTheme.surfaceTintColor, Colors.transparent);

      expect(ext, isNotNull);
      expect(ext!.cardBg, SkimColors.light.cardBg);
      expect(ext.elevatedBg, SkimColors.light.elevatedBg);
      expect(ext.border, SkimColors.light.border);
      expect(ext.include, SkimColors.light.include);
      expect(ext.exclude, SkimColors.light.exclude);
      expect(ext.defer, SkimColors.light.defer);
      expect(ext.info, SkimColors.light.info);
      expect(ext.frontier, SkimColors.light.frontier);
    });

    test('SkimTheme.dark() configures Obsidian Observatory palette and M3 sub-themes', () {
      final theme = SkimTheme.dark();
      final ext = theme.extension<SkimColors>();

      expect(theme.useMaterial3, isTrue);
      expect(theme.brightness, Brightness.dark);
      expect(theme.scaffoldBackgroundColor, const Color(0xFF060B14));
      expect(theme.colorScheme.primary, const Color(0xFF22D3EE));
      expect(theme.colorScheme.onPrimary, const Color(0xFF042430));
      expect(theme.colorScheme.secondary, const Color(0xFF818CF8));
      expect(theme.colorScheme.surfaceTint, Colors.transparent);
      expect(theme.cardTheme.surfaceTintColor, Colors.transparent);
      expect(theme.dialogTheme.surfaceTintColor, Colors.transparent);
      expect(theme.popupMenuTheme.surfaceTintColor, Colors.transparent);

      expect(ext, isNotNull);
      expect(ext!.cardBg, const Color(0xFF0C1424));
      expect(ext.elevatedBg, const Color(0xFF121E33));
      expect(ext.border, const Color(0xFF1D2E4A));
      expect(ext.include, SkimColors.dark.include);
      expect(ext.exclude, SkimColors.dark.exclude);
      expect(ext.defer, SkimColors.dark.defer);
      expect(ext.info, SkimColors.dark.info);
      expect(ext.frontier, SkimColors.dark.frontier);
    });

    test('preserves backward-compatible static constants and monoFontFamily', () {
      expect(SkimTheme.seedTeal, const Color(0xFF0F766E));
      expect(SkimTheme.includeGreen, const Color(0xFF15803D));
      expect(SkimTheme.excludeRed, const Color(0xFFBE123C));
      expect(SkimTheme.deferAmber, const Color(0xFFB45309));
      expect(SkimTheme.infoSlate, const Color(0xFF334155));
      expect(SkimTheme.monoFontFamily, 'monospace');
    });
  });

  group('SkimColors ThemeExtension lookup, copyWith & lerp', () {
    testWidgets('SkimColors.of(context) resolves light and dark extensions', (
      WidgetTester tester,
    ) async {
      SkimColors? resolvedLight;
      SkimColors? resolvedDark;

      await tester.pumpWidget(
        MaterialApp(
          theme: SkimTheme.light(),
          darkTheme: SkimTheme.dark(),
          themeMode: ThemeMode.light,
          home: Builder(
            builder: (BuildContext context) {
              resolvedLight = SkimColors.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: SkimTheme.light(),
          darkTheme: SkimTheme.dark(),
          themeMode: ThemeMode.dark,
          home: Builder(
            builder: (BuildContext context) {
              resolvedDark = SkimColors.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(resolvedLight, isNotNull);
      expect(resolvedLight!.cardBg, SkimColors.light.cardBg);
      expect(resolvedDark, isNotNull);
      expect(resolvedDark!.cardBg, SkimColors.dark.cardBg);
    });

    testWidgets('SkimColors.of(context) falls back by brightness when extension omitted', (
      WidgetTester tester,
    ) async {
      SkimColors? fallbackDark;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Builder(
            builder: (BuildContext context) {
              fallbackDark = SkimColors.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(fallbackDark, isNotNull);
      expect(fallbackDark!.cardBg, SkimColors.dark.cardBg);
      expect(fallbackDark!.include, SkimColors.dark.include);
    });

    test('copyWith overrides specified fields and preserves remaining tokens', () {
      const customInclude = Color(0xFF10B981);
      final updated = SkimColors.light.copyWith(include: customInclude);

      expect(updated.include, customInclude);
      expect(updated.exclude, SkimColors.light.exclude);
      expect(updated.cardBg, SkimColors.light.cardBg);
      expect(updated.border, SkimColors.light.border);
      expect(updated.accentGradient, SkimColors.light.accentGradient);
    });

    test('lerp smoothly interpolates endpoints and midpoint across all tokens', () {
      final atZero = SkimColors.light.lerp(SkimColors.dark, 0.0);
      final atOne = SkimColors.light.lerp(SkimColors.dark, 1.0);
      final atMid = SkimColors.light.lerp(SkimColors.dark, 0.5);
      final withNull = SkimColors.light.lerp(null, 0.5);

      expect(atZero.cardBg, SkimColors.light.cardBg);
      expect(atZero.include, SkimColors.light.include);
      expect(atOne.cardBg, SkimColors.dark.cardBg);
      expect(atOne.include, SkimColors.dark.include);

      expect(atMid.cardBg, isNot(SkimColors.light.cardBg));
      expect(atMid.cardBg, isNot(SkimColors.dark.cardBg));
      expect(atMid.accentGradient.colors, hasLength(2));

      expect(withNull.cardBg, SkimColors.light.cardBg);
    });
  });

  group('WCAG foreground-vs-surface contrast ratios', () {
    test('Mineral Daylight meets body text AA/AAA and UI semantic contrast targets', () {
      final light = SkimTheme.light();
      const colors = SkimColors.light;

      expect(
        _contrastRatio(light.colorScheme.onSurface, colors.cardBg),
        greaterThanOrEqualTo(15.0),
      );
      expect(
        _contrastRatio(light.colorScheme.onSurface, light.scaffoldBackgroundColor),
        greaterThanOrEqualTo(14.0),
      );
      expect(
        _contrastRatio(colors.subtleText, colors.cardBg),
        greaterThanOrEqualTo(4.5),
      );
      expect(_contrastRatio(colors.include, colors.cardBg), greaterThanOrEqualTo(3.0));
      expect(_contrastRatio(colors.exclude, colors.cardBg), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(colors.defer, colors.cardBg), greaterThanOrEqualTo(3.0));
      expect(_contrastRatio(colors.frontier, colors.cardBg), greaterThanOrEqualTo(4.5));
    });

    test('Obsidian Observatory meets high-contrast dark-mode legibility across all tokens', () {
      final dark = SkimTheme.dark();
      const colors = SkimColors.dark;

      expect(
        _contrastRatio(dark.colorScheme.onSurface, colors.cardBg),
        greaterThanOrEqualTo(15.0),
      );
      expect(
        _contrastRatio(dark.colorScheme.onSurface, dark.scaffoldBackgroundColor),
        greaterThanOrEqualTo(16.0),
      );
      expect(
        _contrastRatio(colors.subtleText, colors.cardBg),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(dark.colorScheme.primary, dark.colorScheme.onPrimary),
        greaterThanOrEqualTo(7.0),
      );
      expect(_contrastRatio(colors.include, colors.cardBg), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(colors.exclude, colors.cardBg), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(colors.defer, colors.cardBg), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(colors.info, colors.cardBg), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(colors.frontier, colors.cardBg), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(colors.neutral, colors.cardBg), greaterThanOrEqualTo(4.5));
    });
  });

  group('ThemeMode persistence & ThemeModeButton', () {
    test('ThemeModeNotifier maps ThemeMode values to and from persisted strings', () {
      expect(ThemeModeNotifier.toStorageValue(ThemeMode.light), 'light');
      expect(ThemeModeNotifier.toStorageValue(ThemeMode.dark), 'dark');
      expect(ThemeModeNotifier.toStorageValue(ThemeMode.system), 'system');

      expect(ThemeModeNotifier.fromStorageValue('light'), ThemeMode.light);
      expect(ThemeModeNotifier.fromStorageValue(' DARK '), ThemeMode.dark);
      expect(ThemeModeNotifier.fromStorageValue('system'), ThemeMode.system);
      expect(ThemeModeNotifier.fromStorageValue(null), ThemeMode.system);
      expect(ThemeModeNotifier.fromStorageValue('invalid'), ThemeMode.system);

      expect(themeModeLabel(ThemeMode.light), 'Light');
      expect(themeModeLabel(ThemeMode.dark), 'Dark');
      expect(themeModeLabel(ThemeMode.system), 'System');
      expect(themeModeIcon(ThemeMode.dark), Icons.dark_mode_outlined);
    });

    test('ThemeModeNotifier restores, persists, and toggles brightness in SharedPreferences', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        themeModePrefKey: 'dark',
      });

      final container = ProviderContainer();
      addTearDown(container.dispose);

      // Read initial provider to trigger async restoration from SharedPreferences.
      container.read(themeModeProvider);
      await SharedPreferences.getInstance();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(themeModeProvider), ThemeMode.dark);

      await container
          .read(themeModeProvider.notifier)
          .toggleBrightness(Brightness.dark);
      expect(container.read(themeModeProvider), ThemeMode.light);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(themeModePrefKey), 'light');

      await container
          .read(themeModeProvider.notifier)
          .toggleBrightness(Brightness.light);
      expect(container.read(themeModeProvider), ThemeMode.dark);
      expect(prefs.getString(themeModePrefKey), 'dark');
    });

    testWidgets('ThemeModeButton toggles MaterialApp between light and dark mode', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        themeModePrefKey: 'light',
      });

      await tester.pumpWidget(
        ProviderScope(
          child: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? _) {
              final mode = ref.watch(themeModeProvider);
              return MaterialApp(
                theme: SkimTheme.light(),
                darkTheme: SkimTheme.dark(),
                themeMode: mode,
                home: const Scaffold(
                  body: Center(
                    child: ThemeModeButton(showLabel: true),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Dark'), findsOneWidget);

      await tester.tap(find.byType(ThemeModeButton));
      await tester.pumpAndSettle();

      expect(find.text('Light'), findsOneWidget);
    });
  });
}
