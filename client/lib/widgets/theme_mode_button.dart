import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';

/// Human-readable label for a [ThemeMode] option.
String themeModeLabel(ThemeMode mode) {
  return switch (mode) {
    ThemeMode.system => 'System',
    ThemeMode.light => 'Light',
    ThemeMode.dark => 'Dark',
  };
}

/// Representative icon for a [ThemeMode] option.
IconData themeModeIcon(ThemeMode mode) {
  return switch (mode) {
    ThemeMode.system => Icons.brightness_auto_outlined,
    ThemeMode.light => Icons.light_mode_outlined,
    ThemeMode.dark => Icons.dark_mode_outlined,
  };
}

/// Futuristic minimalist one-click Light <-> Dark brightness toggle button.
class ThemeModeButton extends ConsumerWidget {
  const ThemeModeButton({
    super.key,
    this.showLabel = false,
  });

  final bool showLabel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final skimColors = SkimColors.of(context);
    final tooltip = isDark ? 'Switch to light mode' : 'Switch to dark mode';
    final iconData =
        isDark ? Icons.light_mode_rounded : Icons.dark_mode_outlined;
    final iconColor =
        isDark ? theme.colorScheme.primary : theme.colorScheme.onSurface;

    final animatedIcon = AnimatedSwitcher(
      duration: const Duration(milliseconds: 180),
      transitionBuilder: (Widget child, Animation<double> animation) {
        return FadeTransition(opacity: animation, child: child);
      },
      child: Icon(
        iconData,
        key: ValueKey<bool>(isDark),
        size: 18,
        color: iconColor,
      ),
    );

    if (showLabel) {
      return Tooltip(
        message: tooltip,
        child: OutlinedButton.icon(
          onPressed: () {
            ref
                .read(themeModeProvider.notifier)
                .toggleBrightness(theme.brightness);
          },
          style: OutlinedButton.styleFrom(
            backgroundColor:
                skimColors.elevatedBg.withValues(alpha: isDark ? 0.7 : 0.8),
            side: BorderSide(color: skimColors.border),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            visualDensity: VisualDensity.compact,
          ),
          icon: animatedIcon,
          label: Text(
            isDark ? 'Light' : 'Dark',
            style: TextStyle(
              color: theme.colorScheme.onSurface,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      );
    }

    return IconButton(
      tooltip: tooltip,
      onPressed: () {
        ref.read(themeModeProvider.notifier).toggleBrightness(theme.brightness);
      },
      style: IconButton.styleFrom(
        foregroundColor: iconColor,
        backgroundColor:
            skimColors.elevatedBg.withValues(alpha: isDark ? 0.7 : 0.8),
        side: BorderSide(color: skimColors.border),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
        visualDensity: VisualDensity.compact,
      ),
      icon: animatedIcon,
    );
  }
}
