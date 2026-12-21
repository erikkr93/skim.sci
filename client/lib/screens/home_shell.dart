import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/theme_mode_button.dart';
import 'area_synthesis_screen.dart';
import 'areas_screen.dart';
import 'included_papers_screen.dart';
import 'llm_settings_screen.dart';
import 'questions_screen.dart';
import 'triage_deck_screen.dart';

class HomeShell extends ConsumerWidget {
  const HomeShell({super.key});

  static const String _menuThemeSystem = 'theme_system';
  static const String _menuThemeLight = 'theme_light';
  static const String _menuThemeDark = 'theme_dark';
  static const String _menuLlmSettings = 'llm_settings';
  static const String _menuSignOut = 'sign_out';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tabIndex = ref.watch(activeTabIndexProvider);
    final areasAsync = ref.watch(areasProvider);
    final activeArea = ref.watch(activeAreaProvider);
    final user = ref.watch(currentUserProvider);
    final currentThemeMode = ref.watch(themeModeProvider);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isWide = screenWidth >= 840;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    final areas = areasAsync.valueOrNull ?? const <ScientificArea>[];
    final compactBrand = screenWidth < 430 && areas.isNotEmpty;

    final pendingTriageCount = activeArea != null
        ? (ref.watch(triageCandidatesProvider(activeArea.id)).valueOrNull?.length ??
            0)
        : 0;

    final Widget triageIcon = _buildTriageNavIcon(
      icon: Icons.style_outlined,
      count: pendingTriageCount,
      scheme: scheme,
    );
    final Widget triageSelectedIcon = _buildTriageNavIcon(
      icon: Icons.style,
      count: pendingTriageCount,
      scheme: scheme,
    );

    final destinations = <NavigationDestination>[
      NavigationDestination(
        icon: triageIcon,
        selectedIcon: triageSelectedIcon,
        label: 'Triage',
      ),
      const NavigationDestination(
        icon: Icon(Icons.library_books_outlined),
        selectedIcon: Icon(Icons.library_books),
        label: 'Included',
      ),
      const NavigationDestination(
        icon: Icon(Icons.forum_outlined),
        selectedIcon: Icon(Icons.forum),
        label: 'Insights',
      ),
      const NavigationDestination(
        icon: Icon(Icons.psychology_alt_outlined),
        selectedIcon: Icon(Icons.psychology_alt),
        label: 'Frontier',
      ),
      const NavigationDestination(
        icon: Icon(Icons.workspaces_outline),
        selectedIcon: Icon(Icons.workspaces),
        label: 'Areas',
      ),
    ];

    final railDestinations = <NavigationRailDestination>[
      NavigationRailDestination(
        icon: triageIcon,
        selectedIcon: triageSelectedIcon,
        label: const Text('Triage'),
      ),
      const NavigationRailDestination(
        icon: Icon(Icons.library_books_outlined),
        selectedIcon: Icon(Icons.library_books),
        label: Text('Included'),
      ),
      const NavigationRailDestination(
        icon: Icon(Icons.forum_outlined),
        selectedIcon: Icon(Icons.forum),
        label: Text('Insights'),
      ),
      const NavigationRailDestination(
        icon: Icon(Icons.psychology_alt_outlined),
        selectedIcon: Icon(Icons.psychology_alt),
        label: Text('Frontier'),
      ),
      const NavigationRailDestination(
        icon: Icon(Icons.workspaces_outline),
        selectedIcon: Icon(Icons.workspaces),
        label: Text('Areas'),
      ),
    ];

    final Widget body = _buildBody(
      tabIndex: tabIndex,
      areasAsync: areasAsync,
      activeArea: activeArea,
      skimColors: skimColors,
      scheme: scheme,
      ref: ref,
    );

    final brandEmblem = Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        color: skimColors.elevatedBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: skimColors.glowBorder),
      ),
      child: Icon(
        Icons.biotech_rounded,
        size: 18,
        color: scheme.primary,
      ),
    );

    final appBar = AppBar(
      titleSpacing: compactBrand ? 12 : 16,
      title: Row(
        children: <Widget>[
          if (compactBrand)
            Tooltip(
              message: 'skim.sci',
              child: brandEmblem,
            )
          else ...<Widget>[
            brandEmblem,
            const SizedBox(width: 9),
            Text.rich(
              TextSpan(
                children: <InlineSpan>[
                  TextSpan(
                    text: 'skim',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                    ),
                  ),
                  TextSpan(
                    text: '.sci',
                    style: theme.textTheme.titleLarge?.copyWith(
                      color: scheme.primary,
                      fontFamily: SkimTheme.monoFontFamily,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                    ),
                  ),
                ],
              ),
            ),
          ],
          SizedBox(width: compactBrand ? 8 : 14),
          Expanded(
            child: _AreaSwitcher(
              areas: areas,
              activeArea: activeArea,
              onChanged: (String areaId) async {
                await ref.read(selectedAreaIdProvider.notifier).select(areaId);
                ref.read(selectedPaperWorkIdProvider.notifier).state = null;
              },
            ),
          ),
        ],
      ),
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1.5),
        child: DecoratedBox(
          decoration: BoxDecoration(gradient: skimColors.accentGradient),
          child: const SizedBox(width: double.infinity, height: 1.5),
        ),
      ),
      actions: <Widget>[
        IconButton(
          tooltip: 'Settings: Models, prompts & full text',
          icon: const Icon(Icons.tune_rounded),
          onPressed: () => LlmSettingsScreen.open(context),
        ),
        const SizedBox(width: 2),
        const ThemeModeButton(),
        const SizedBox(width: 4),
        PopupMenuButton<String>(
          tooltip: user?.email ?? 'Account & appearance',
          icon: const Icon(Icons.account_circle_outlined),
          onSelected: (String value) async {
            switch (value) {
              case _menuThemeSystem:
                await ref
                    .read(themeModeProvider.notifier)
                    .setThemeMode(ThemeMode.system);
              case _menuThemeLight:
                await ref
                    .read(themeModeProvider.notifier)
                    .setThemeMode(ThemeMode.light);
              case _menuThemeDark:
                await ref
                    .read(themeModeProvider.notifier)
                    .setThemeMode(ThemeMode.dark);
              case _menuLlmSettings:
                LlmSettingsScreen.open(context);
              case _menuSignOut:
                await ref.read(skimRepositoryProvider).signOut();
            }
          },
          itemBuilder: (BuildContext ctx) => <PopupMenuEntry<String>>[
            if (user?.email != null) ...<PopupMenuEntry<String>>[
              PopupMenuItem<String>(
                enabled: false,
                height: 36,
                child: Text(
                  user!.email!,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ),
              const PopupMenuDivider(),
            ],
            PopupMenuItem<String>(
              enabled: false,
              height: 28,
              child: Text(
                'APPEARANCE',
                style: theme.textTheme.labelSmall?.copyWith(
                  fontFamily: SkimTheme.monoFontFamily,
                  letterSpacing: 0.8,
                ),
              ),
            ),
            _buildThemeMenuItem(
              value: _menuThemeSystem,
              mode: ThemeMode.system,
              currentMode: currentThemeMode,
              scheme: scheme,
              skimColors: skimColors,
            ),
            _buildThemeMenuItem(
              value: _menuThemeLight,
              mode: ThemeMode.light,
              currentMode: currentThemeMode,
              scheme: scheme,
              skimColors: skimColors,
            ),
            _buildThemeMenuItem(
              value: _menuThemeDark,
              mode: ThemeMode.dark,
              currentMode: currentThemeMode,
              scheme: scheme,
              skimColors: skimColors,
            ),
            const PopupMenuDivider(),
            const PopupMenuItem<String>(
              value: _menuLlmSettings,
              child: Row(
                children: <Widget>[
                  Icon(Icons.tune_rounded, size: 18),
                  SizedBox(width: 10),
                  Text('Settings: Models, prompts & full text'),
                ],
              ),
            ),
            const PopupMenuItem<String>(
              value: _menuSignOut,
              child: Row(
                children: <Widget>[
                  Icon(Icons.logout, size: 18),
                  SizedBox(width: 10),
                  Text('Sign out'),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(width: 6),
      ],
    );

    if (isWide) {
      return Scaffold(
        appBar: appBar,
        body: Row(
          children: <Widget>[
            NavigationRail(
              selectedIndex: tabIndex,
              labelType: NavigationRailLabelType.all,
              onDestinationSelected: (int index) {
                ref.read(activeTabIndexProvider.notifier).state = index;
              },
              destinations: railDestinations,
            ),
            const VerticalDivider(width: 1),
            Expanded(child: body),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: appBar,
      body: body,
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: skimColors.border)),
        ),
        child: NavigationBar(
          selectedIndex: tabIndex,
          onDestinationSelected: (int index) {
            ref.read(activeTabIndexProvider.notifier).state = index;
          },
          destinations: destinations,
        ),
      ),
    );
  }

  Widget _buildTriageNavIcon({
    required IconData icon,
    required int count,
    required ColorScheme scheme,
  }) {
    return Badge.count(
      count: count,
      isLabelVisible: count > 0,
      backgroundColor: scheme.primary,
      textColor: scheme.onPrimary,
      textStyle: const TextStyle(
        fontSize: 10,
        fontWeight: FontWeight.w700,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
      child: Icon(icon),
    );
  }

  PopupMenuItem<String> _buildThemeMenuItem({
    required String value,
    required ThemeMode mode,
    required ThemeMode currentMode,
    required ColorScheme scheme,
    required SkimColors skimColors,
  }) {
    final selected = mode == currentMode;
    return PopupMenuItem<String>(
      value: value,
      height: 38,
      child: Row(
        children: <Widget>[
          Icon(
            themeModeIcon(mode),
            size: 18,
            color: selected ? scheme.primary : skimColors.subtleText,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              themeModeLabel(mode),
              style: TextStyle(
                color: scheme.onSurface,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
          if (selected)
            Icon(
              Icons.check_rounded,
              size: 17,
              color: scheme.primary,
            ),
        ],
      ),
    );
  }

  Widget _buildBody({
    required int tabIndex,
    required AsyncValue<List<ScientificArea>> areasAsync,
    required ScientificArea? activeArea,
    required SkimColors skimColors,
    required ColorScheme scheme,
    required WidgetRef ref,
  }) {
    if (tabIndex == 4) {
      return const AreasScreen();
    }

    return areasAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (Object error, StackTrace stack) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text('Failed to load scientific areas: $error'),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: () => ref.invalidate(areasProvider),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
      data: (List<ScientificArea> areas) {
        if (areas.isEmpty || activeArea == null) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Container(
                          width: 52,
                          height: 52,
                          decoration: BoxDecoration(
                            color: skimColors.elevatedBg,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: skimColors.glowBorder),
                          ),
                          child: Icon(
                            Icons.workspaces_outline,
                            size: 26,
                            color: scheme.primary,
                          ),
                        ),
                        const SizedBox(height: 14),
                        const Text(
                          'Create a scientific area to get started',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: () {
                            ref.read(activeTabIndexProvider.notifier).state = 4;
                          },
                          icon: const Icon(Icons.add),
                          label: const Text('Go to Areas'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        return switch (tabIndex) {
          0 => TriageDeckScreen(area: activeArea),
          1 => IncludedPapersScreen(area: activeArea),
          2 => AreaSynthesisScreen(area: activeArea),
          3 => QuestionsScreen(area: activeArea),
          _ => const AreasScreen(),
        };
      },
    );
  }
}

class _AreaSwitcher extends StatelessWidget {
  const _AreaSwitcher({
    required this.areas,
    required this.activeArea,
    required this.onChanged,
  });

  final List<ScientificArea> areas;
  final ScientificArea? activeArea;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    if (areas.isEmpty) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(
            color: skimColors.elevatedBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: skimColors.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: scheme.primary,
                  shape: BoxShape.circle,
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: scheme.primary.withValues(alpha: 0.45),
                      blurRadius: 5,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    isDense: true,
                    dropdownColor: skimColors.cardBg,
                    borderRadius: BorderRadius.circular(12),
                    value: activeArea?.id,
                    icon: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 19,
                      color: skimColors.subtleText,
                    ),
                    items: areas
                        .map(
                          (ScientificArea area) => DropdownMenuItem<String>(
                            value: area.id,
                            child: Text(
                              area.name,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (String? value) {
                      if (value != null) onChanged(value);
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
