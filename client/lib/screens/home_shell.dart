import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../services/scan_notification_models.dart';
import '../theme/skim_theme.dart';
import '../widgets/pipeline_activity_banner.dart';
import '../widgets/scan_notifications_sheet.dart';
import '../widgets/theme_mode_button.dart';
import 'area_synthesis_screen.dart';
import 'areas_screen.dart';
import 'included_papers_screen.dart';
import 'llm_settings_screen.dart';
import 'questions_screen.dart';
import 'triage_deck_screen.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell>
    with WidgetsBindingObserver {
  static const String _menuThemeSystem = 'theme_system';
  static const String _menuThemeLight = 'theme_light';
  static const String _menuThemeDark = 'theme_dark';
  static const String _menuScanNotifications = 'scan_notifications';
  static const String _menuLlmSettings = 'llm_settings';
  static const String _menuSignOut = 'sign_out';

  static const Duration _realtimeDebounce = Duration(milliseconds: 600);
  static const Duration _adaptivePollInterval = Duration(seconds: 8);
  static const Duration _foregroundRefreshInterval = Duration(seconds: 45);

  RealtimeChannel? _realtimeChannel;
  SupabaseClient? _channelClient;
  String? _subscribedAreaId;
  String? _subscribedUserId;

  Timer? _realtimeDebounceTimer;
  final Set<String> _pendingChangedTables = <String>{};
  Timer? _adaptivePollTimer;
  Timer? _foregroundRefreshTimer;
  bool _isForeground = true;
  bool _hasExternalActivity = false;
  String? _notifInitializedUserId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final nextForeground = state == AppLifecycleState.resumed;
    if (nextForeground == _isForeground) return;
    _isForeground = nextForeground;
    if (nextForeground) {
      final areaId = _subscribedAreaId;
      if (areaId != null && _subscribedUserId != null) {
        _refreshAreaSnapshot(areaId);
      }
      final userId = _subscribedUserId;
      if (userId != null) {
        _checkScanNotifications(userId);
      }
      _syncTimers();
    } else {
      _adaptivePollTimer?.cancel();
      _adaptivePollTimer = null;
      _foregroundRefreshTimer?.cancel();
      _foregroundRefreshTimer = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _realtimeDebounceTimer?.cancel();
    _realtimeDebounceTimer = null;
    _adaptivePollTimer?.cancel();
    _adaptivePollTimer = null;
    _foregroundRefreshTimer?.cancel();
    _foregroundRefreshTimer = null;
    _teardownRealtime();
    super.dispose();
  }

  void _syncLiveSync({
    required String? userId,
    required String? areaId,
    required bool hasExternalActivity,
  }) {
    final targetChanged =
        userId != _subscribedUserId || areaId != _subscribedAreaId;
    _hasExternalActivity = hasExternalActivity;
    if (targetChanged) {
      _subscribedUserId = userId;
      _subscribedAreaId = areaId;
      _pendingChangedTables.clear();
      _realtimeDebounceTimer?.cancel();
      _realtimeDebounceTimer = null;
      _teardownRealtime();
      if (userId != null && areaId != null) {
        _subscribeRealtime(areaId);
      }
    }
    if (userId != null && userId != _notifInitializedUserId) {
      _notifInitializedUserId = userId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _initScanNotifications(userId);
      });
    } else if (userId == null) {
      _notifInitializedUserId = null;
    }
    _syncTimers();
  }

  void _initScanNotifications(String userId) {
    try {
      final repo = ref.read(skimRepositoryProvider);
      unawaited(
        ref.read(scanNotificationServiceProvider).initializeForSignedInUser(
              repo: repo,
              userId: userId,
              onTap: _handleNotificationTap,
            ),
      );
    } catch (_) {
      // Guarded so widget tests without Supabase never fail.
    }
  }

  void _checkScanNotifications(String userId) {
    try {
      final repo = ref.read(skimRepositoryProvider);
      unawaited(
        ref.read(scanNotificationServiceProvider).checkNow(
              repo: repo,
              userId: userId,
            ),
      );
    } catch (_) {}
  }

  void _handleNotificationTap(ScanNotificationPayload payload) {
    if (!mounted) return;
    ref.read(activeTabIndexProvider.notifier).state = payload.tabIndex;
    if (payload.areaId.isNotEmpty) {
      unawaited(
        ref.read(selectedAreaIdProvider.notifier).select(payload.areaId),
      );
      ref.read(selectedPaperWorkIdProvider.notifier).state = null;
    }
  }

  void _subscribeRealtime(String areaId) {
    try {
      final client = ref.read(supabaseClientProvider);
      if (client.auth.currentUser == null) return;
      final channel = client.channel('skim-area-$areaId');

      void registerTable(String table, String filterColumn) {
        channel.onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: table,
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: filterColumn,
            value: areaId,
          ),
          callback: (PostgresChangePayload _) {
            _scheduleTableRefresh(table, areaId);
          },
        );
      }

      registerTable('scientific_areas', 'id');
      registerTable('area_scan_runs', 'area_id');
      registerTable('area_candidates', 'area_id');
      registerTable('paper_analyses', 'area_id');
      registerTable('paper_question_answers', 'area_id');
      registerTable('paper_relations', 'area_id');
      registerTable('area_synthesis_answers', 'area_id');
      registerTable('scientific_questions', 'area_id');
      registerTable('question_evidence', 'area_id');
      registerTable('question_lineage', 'area_id');
      registerTable('question_events', 'area_id');

      channel.subscribe();
      _channelClient = client;
      _realtimeChannel = channel;
    } catch (_) {
      // Guarded so tests or offline sessions without Supabase never crash.
    }
  }

  void _teardownRealtime() {
    final channel = _realtimeChannel;
    final client = _channelClient;
    _realtimeChannel = null;
    _channelClient = null;
    if (channel != null && client != null) {
      try {
        unawaited(client.removeChannel(channel));
      } catch (_) {}
    }
  }

  void _scheduleTableRefresh(String table, String areaId) {
    if (!mounted || _subscribedAreaId != areaId) return;
    _pendingChangedTables.add(table);
    _realtimeDebounceTimer?.cancel();
    _realtimeDebounceTimer = Timer(_realtimeDebounce, () {
      if (!mounted || _subscribedAreaId != areaId) return;
      final changed = Set<String>.from(_pendingChangedTables);
      _pendingChangedTables.clear();
      _invalidateForTables(areaId, changed);
    });
  }

  void _invalidateForTables(String areaId, Set<String> tables) {
    if (tables.contains('scientific_areas')) {
      ref.invalidate(areasProvider);
    }
    if (tables.contains('area_scan_runs')) {
      ref.invalidate(scanRunsProvider(areaId));
      final userId = _subscribedUserId;
      if (userId != null) {
        _checkScanNotifications(userId);
      }
    }
    if (tables.contains('area_candidates')) {
      ref.invalidate(triageCandidatesProvider(areaId));
      ref.invalidate(pendingCountsByAreaProvider);
      ref.invalidate(seedPapersProvider(areaId));
      ref.invalidate(excludedPapersProvider(areaId));
      ref.invalidate(includedPapersProvider(areaId));
    }
    if (tables.contains('paper_analyses')) {
      ref.invalidate(includedPapersProvider(areaId));
    }
    if (tables.contains('paper_question_answers')) {
      ref.invalidate(paperQuestionAnswersProvider(areaId));
    }
    if (tables.contains('paper_relations')) {
      ref.invalidate(paperRelationsProvider);
    }
    if (tables.contains('area_synthesis_answers')) {
      ref.invalidate(synthesisAnswersProvider(areaId));
    }
    if (tables.contains('scientific_questions') ||
        tables.contains('question_evidence') ||
        tables.contains('question_lineage') ||
        tables.contains('question_events')) {
      ref.invalidate(questionsProvider(areaId));
    }
  }

  void _syncTimers() {
    final active = _isForeground &&
        _subscribedUserId != null &&
        _subscribedAreaId != null;

    if (active && _hasExternalActivity) {
      _adaptivePollTimer ??= Timer.periodic(_adaptivePollInterval, (_) {
        if (!mounted || !_isForeground) return;
        final areaId = _subscribedAreaId;
        if (areaId == null || _subscribedUserId == null) return;
        _refreshAreaSnapshot(areaId);
      });
    } else {
      _adaptivePollTimer?.cancel();
      _adaptivePollTimer = null;
    }

    if (active) {
      _foregroundRefreshTimer ??=
          Timer.periodic(_foregroundRefreshInterval, (_) {
        if (!mounted || !_isForeground) return;
        final areaId = _subscribedAreaId;
        if (areaId == null || _subscribedUserId == null) return;
        _refreshAreaSnapshot(areaId);
      });
    } else {
      _foregroundRefreshTimer?.cancel();
      _foregroundRefreshTimer = null;
    }
  }

  void _refreshAreaSnapshot(String areaId) {
    try {
      ref.invalidate(areasProvider);
      ref.invalidate(scanRunsProvider(areaId));
      ref.invalidate(triageCandidatesProvider(areaId));
      ref.invalidate(pendingCountsByAreaProvider);
      ref.invalidate(includedPapersProvider(areaId));
    } catch (_) {}
  }

  void _refreshAreaAll(String areaId) {
    try {
      ref.invalidate(areasProvider);
      ref.invalidate(scanRunsProvider(areaId));
      ref.invalidate(triageCandidatesProvider(areaId));
      ref.invalidate(pendingCountsByAreaProvider);
      ref.invalidate(seedPapersProvider(areaId));
      ref.invalidate(excludedPapersProvider(areaId));
      ref.invalidate(includedPapersProvider(areaId));
      ref.invalidate(paperQuestionAnswersProvider(areaId));
      ref.invalidate(paperRelationsProvider);
      ref.invalidate(synthesisAnswersProvider(areaId));
      ref.invalidate(questionsProvider(areaId));
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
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
        ? (ref
                .watch(triageCandidatesProvider(activeArea.id))
                .valueOrNull
                ?.length ??
            0)
        : 0;
    final pendingCountsByArea =
        ref.watch(pendingCountsByAreaProvider).valueOrNull ??
            const <String, int>{};
    final includedPapers = activeArea != null
        ? (ref.watch(includedPapersProvider(activeArea.id)).valueOrNull ??
            const <IncludedPaperItem>[])
        : const <IncludedPaperItem>[];
    final scanRuns = activeArea != null
        ? (ref.watch(scanRunsProvider(activeArea.id)).valueOrNull ??
            const <AreaScanRun>[])
        : const <AreaScanRun>[];

    final hasProcessingPaper = includedPapers.any(
      (IncludedPaperItem item) =>
          item.analysisStatus == AnalysisStatus.processing,
    );
    final hasRunningExternalScan = scanRuns.any(
      (AreaScanRun run) => run.status == ScanRunStatus.running,
    );
    final hasPendingAreaSuggestions = areas.any(
      (ScientificArea area) => area.pendingSuggestions != null,
    );

    _syncLiveSync(
      userId: user?.id,
      areaId: activeArea?.id,
      hasExternalActivity: hasRunningExternalScan || hasProcessingPaper,
    );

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
    final Widget includedIcon = _buildDotNavIcon(
      icon: Icons.library_books_outlined,
      showDot: hasProcessingPaper,
      dotColor: skimColors.info,
    );
    final Widget includedSelectedIcon = _buildDotNavIcon(
      icon: Icons.library_books,
      showDot: hasProcessingPaper,
      dotColor: skimColors.info,
    );
    final Widget areasIcon = _buildDotNavIcon(
      icon: Icons.workspaces_outline,
      showDot: hasPendingAreaSuggestions,
      dotColor: skimColors.defer,
    );
    final Widget areasSelectedIcon = _buildDotNavIcon(
      icon: Icons.workspaces,
      showDot: hasPendingAreaSuggestions,
      dotColor: skimColors.defer,
    );

    final destinations = <NavigationDestination>[
      NavigationDestination(
        icon: triageIcon,
        selectedIcon: triageSelectedIcon,
        label: 'Triage',
      ),
      NavigationDestination(
        icon: includedIcon,
        selectedIcon: includedSelectedIcon,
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
      NavigationDestination(
        icon: areasIcon,
        selectedIcon: areasSelectedIcon,
        label: 'Areas',
      ),
    ];

    final railDestinations = <NavigationRailDestination>[
      NavigationRailDestination(
        icon: triageIcon,
        selectedIcon: triageSelectedIcon,
        label: const Text('Triage'),
      ),
      NavigationRailDestination(
        icon: includedIcon,
        selectedIcon: includedSelectedIcon,
        label: const Text('Included'),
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
      NavigationRailDestination(
        icon: areasIcon,
        selectedIcon: areasSelectedIcon,
        label: const Text('Areas'),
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

    final Widget bodyWithBanner = Column(
      children: <Widget>[
        if (activeArea != null)
          PipelineActivityBanner(
            area: activeArea,
            onOpenTriage: () {
              ref.read(activeTabIndexProvider.notifier).state = 0;
            },
            onRefreshNow: () => _refreshAreaAll(activeArea.id),
          ),
        Expanded(child: body),
      ],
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
              pendingCountsByArea: pendingCountsByArea,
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
              case _menuScanNotifications:
                ScanNotificationsSheet.show(context);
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
              value: _menuScanNotifications,
              child: Row(
                children: <Widget>[
                  Icon(Icons.notifications_outlined, size: 18),
                  SizedBox(width: 10),
                  Text('Scan notifications'),
                ],
              ),
            ),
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
            Expanded(child: bodyWithBanner),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: appBar,
      body: bodyWithBanner,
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

  Widget _buildDotNavIcon({
    required IconData icon,
    required bool showDot,
    required Color dotColor,
  }) {
    return Badge(
      isLabelVisible: showDot,
      smallSize: 8,
      backgroundColor: dotColor,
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
    required this.pendingCountsByArea,
    required this.onChanged,
  });

  final List<ScientificArea> areas;
  final ScientificArea? activeArea;
  final Map<String, int> pendingCountsByArea;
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
                    items: areas.map((ScientificArea area) {
                      final pending = pendingCountsByArea[area.id] ?? 0;
                      return DropdownMenuItem<String>(
                        value: area.id,
                        child: Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                area.name,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (pending > 0) ...<Widget>[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: scheme.primary.withValues(alpha: 0.14),
                                  borderRadius: const BorderRadius.all(
                                    Radius.circular(999),
                                  ),
                                ),
                                child: Text(
                                  '$pending',
                                  style: TextStyle(
                                    color: scheme.primary,
                                    fontFamily: SkimTheme.monoFontFamily,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    fontFeatures: const <FontFeature>[
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    }).toList(),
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
