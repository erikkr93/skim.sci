import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import 'areas_screen.dart';
import 'area_synthesis_screen.dart';
import 'included_papers_screen.dart';
import 'questions_screen.dart';
import 'triage_deck_screen.dart';

class HomeShell extends ConsumerWidget {
  const HomeShell({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tabIndex = ref.watch(activeTabIndexProvider);
    final areasAsync = ref.watch(areasProvider);
    final activeArea = ref.watch(activeAreaProvider);
    final user = ref.watch(currentUserProvider);
    final isWide = MediaQuery.sizeOf(context).width >= 840;
    final theme = Theme.of(context);

    const destinations = <NavigationDestination>[
      NavigationDestination(
        icon: Icon(Icons.style_outlined),
        selectedIcon: Icon(Icons.style),
        label: 'Triage',
      ),
      NavigationDestination(
        icon: Icon(Icons.library_books_outlined),
        selectedIcon: Icon(Icons.library_books),
        label: 'Included',
      ),
      NavigationDestination(
        icon: Icon(Icons.forum_outlined),
        selectedIcon: Icon(Icons.forum),
        label: 'Insights',
      ),
      NavigationDestination(
        icon: Icon(Icons.psychology_alt_outlined),
        selectedIcon: Icon(Icons.psychology_alt),
        label: 'Frontier',
      ),
      NavigationDestination(
        icon: Icon(Icons.workspaces_outline),
        selectedIcon: Icon(Icons.workspaces),
        label: 'Areas',
      ),
    ];

    const railDestinations = <NavigationRailDestination>[
      NavigationRailDestination(
        icon: Icon(Icons.style_outlined),
        selectedIcon: Icon(Icons.style),
        label: Text('Triage'),
      ),
      NavigationRailDestination(
        icon: Icon(Icons.library_books_outlined),
        selectedIcon: Icon(Icons.library_books),
        label: Text('Included'),
      ),
      NavigationRailDestination(
        icon: Icon(Icons.forum_outlined),
        selectedIcon: Icon(Icons.forum),
        label: Text('Insights'),
      ),
      NavigationRailDestination(
        icon: Icon(Icons.psychology_alt_outlined),
        selectedIcon: Icon(Icons.psychology_alt),
        label: Text('Frontier'),
      ),
      NavigationRailDestination(
        icon: Icon(Icons.workspaces_outline),
        selectedIcon: Icon(Icons.workspaces),
        label: Text('Areas'),
      ),
    ];

    final Widget body = _buildBody(
      tabIndex: tabIndex,
      areasAsync: areasAsync,
      activeArea: activeArea,
      ref: ref,
    );

    final appBar = AppBar(
      title: Row(
        children: <Widget>[
          Icon(Icons.biotech_rounded, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Text(
            'skim.sci',
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(width: 16),
          Expanded(
            child: _AreaSwitcher(
              areas: areasAsync.valueOrNull ?? const <ScientificArea>[],
              activeArea: activeArea,
              onChanged: (String areaId) async {
                await ref.read(selectedAreaIdProvider.notifier).select(areaId);
                ref.read(selectedPaperWorkIdProvider.notifier).state = null;
              },
            ),
          ),
        ],
      ),
      actions: <Widget>[
        PopupMenuButton<String>(
          tooltip: user?.email ?? 'Account',
          icon: const Icon(Icons.account_circle_outlined),
          onSelected: (String value) async {
            if (value == 'sign_out') {
              await ref.read(skimRepositoryProvider).signOut();
            }
          },
          itemBuilder: (BuildContext ctx) => <PopupMenuEntry<String>>[
            if (user?.email != null)
              PopupMenuItem<String>(
                enabled: false,
                child: Text(
                  user!.email!,
                  style: theme.textTheme.bodySmall,
                ),
              ),
            const PopupMenuDivider(),
            const PopupMenuItem<String>(
              value: 'sign_out',
              child: Row(
                children: <Widget>[
                  Icon(Icons.logout, size: 18),
                  SizedBox(width: 8),
                  Text('Sign out'),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(width: 4),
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
      bottomNavigationBar: NavigationBar(
        selectedIndex: tabIndex,
        onDestinationSelected: (int index) {
          ref.read(activeTabIndexProvider.notifier).state = index;
        },
        destinations: destinations,
      ),
    );
  }

  Widget _buildBody({
    required int tabIndex,
    required AsyncValue<List<ScientificArea>> areasAsync,
    required ScientificArea? activeArea,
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
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const Icon(Icons.workspaces_outline, size: 48),
                      const SizedBox(height: 12),
                      const Text(
                        'Create a scientific area to get started',
                        textAlign: TextAlign.center,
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
    final theme = Theme.of(context);
    if (areas.isEmpty) {
      return const SizedBox.shrink();
    }

    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest
                .withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(10),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              isExpanded: true,
              isDense: true,
              value: activeArea?.id,
              icon: const Icon(Icons.keyboard_arrow_down, size: 20),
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
      ),
    );
  }
}
