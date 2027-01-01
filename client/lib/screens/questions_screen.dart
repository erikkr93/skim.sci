import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/area_grounded_chat_pane.dart';
import '../widgets/status_badges.dart';
import '../widgets/synthesis_options_dialog.dart';

const List<String> _kFrontierStarterPrompts = <String>[
  'Which open frontier questions have the highest momentum and why?',
  'Where do our Core Anchors (Tier 1) and Peripheral / Partial (Tier 2) papers disagree on an open problem?',
  'Propose a concrete next study to address our top unresolved question.',
];

const Duration _kFreshHighlightWindow = Duration(minutes: 5);

bool _isRecentlyUpdated(DateTime timestamp) {
  final age = DateTime.now().difference(timestamp.toLocal());
  return age.inSeconds >= -60 && age < _kFreshHighlightWindow;
}

String _formatRelativeAge(DateTime timestamp) {
  final age = DateTime.now().difference(timestamp.toLocal());
  if (age.inSeconds < 45) return 'just now';
  if (age.inMinutes < 60) return '${age.inMinutes}m ago';
  if (age.inHours < 24) return '${age.inHours}h ago';
  return DateFormat.yMMMd().format(timestamp.toLocal());
}

String _frontierTargetLabel(String target) {
  return switch (target) {
    'insights' => 'Insights',
    'frontier' => 'Frontier questions',
    _ => 'Insights & Frontier',
  };
}

class QuestionsScreen extends ConsumerStatefulWidget {
  const QuestionsScreen({super.key, required this.area});

  final ScientificArea area;

  @override
  ConsumerState<QuestionsScreen> createState() => _QuestionsScreenState();
}

class _QuestionsScreenState extends ConsumerState<QuestionsScreen>
    with SingleTickerProviderStateMixin {
  final TextEditingController _searchController = TextEditingController();
  late final TabController _tabController =
      TabController(length: 2, vsync: this);

  String _selectedStatusFilter = 'all';
  String _searchQuery = '';
  bool _isSynthesizing = false;
  String? _draftPrompt;
  int _draftRevision = 0;

  static const List<(String, String)> _baseFilters = <(String, String)>[
    ('all', 'All'),
    ('open', 'Open'),
    ('active', 'Active'),
    ('partially_addressed', 'Partially addressed'),
    ('resolved', 'Resolved'),
  ];

  @override
  void dispose() {
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _resetFilters() {
    _searchController.clear();
    setState(() {
      _searchQuery = '';
      _selectedStatusFilter = 'all';
    });
  }

  Future<void> _runFrontierSynthesis() async {
    if (_isSynthesizing) return;
    final opts = await SynthesisOptionsDialog.show(
      context,
      areaName: widget.area.name,
      initialTarget: 'frontier',
    );
    if (opts == null || !mounted) return;

    setState(() => _isSynthesizing = true);
    try {
      final response = await ref.read(skimRepositoryProvider).triggerPipeline(
            mode: 'synthesize',
            areaId: widget.area.id,
            synthesisTarget: opts.target,
            modelOverride: opts.modelOverride,
          );
      final targetLabel = _frontierTargetLabel(opts.target);
      ref.read(pipelineActivityProvider.notifier).recordLaunch(
            areaId: widget.area.id,
            areaName: widget.area.name,
            mode: 'synthesize',
            label: '$targetLabel synthesis',
            synthesisTarget: opts.target,
            dispatchResponse: response,
          );
      if (!mounted) return;
      final modelOverride = opts.modelOverride?.trim();
      final modelClause = (modelOverride != null && modelOverride.isNotEmpty)
          ? ' with $modelOverride'
          : ' with your default model';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$targetLabel synthesis started for "${widget.area.name}"$modelClause — results will appear automatically.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not trigger synthesis: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _isSynthesizing = false);
      }
    }
  }

  void _openPaper(String workId) {
    ref.read(selectedPaperWorkIdProvider.notifier).state = workId;
    ref.read(activeTabIndexProvider.notifier).state = 1;
  }

  void _askInChat(ScientificQuestion question) {
    final isWide = MediaQuery.sizeOf(context).width >= 960;
    setState(() {
      _draftPrompt =
          'Regarding the frontier question "${question.questionText}": what evidence do our papers provide, and what concrete study or experiment could address it?';
      _draftRevision += 1;
    });
    if (!isWide) {
      _tabController.animateTo(1);
    }
  }

  bool _matchesSearch(ScientificQuestion question, String lowerQuery) {
    if (lowerQuery.isEmpty) return true;
    if (question.questionText.toLowerCase().contains(lowerQuery)) return true;
    final rationale = question.rationale;
    if (rationale != null && rationale.toLowerCase().contains(lowerQuery)) {
      return true;
    }
    if (question.status.label.toLowerCase().contains(lowerQuery)) return true;
    for (final event in question.events) {
      if (event.summary.toLowerCase().contains(lowerQuery)) return true;
      final newText = event.newText;
      if (newText != null && newText.toLowerCase().contains(lowerQuery)) {
        return true;
      }
    }
    return false;
  }

  double _resolveGaugeMax(List<ScientificQuestion> questions) {
    var peak = 0.0;
    for (final q in questions) {
      if (q.momentumScore > peak) {
        peak = q.momentumScore;
      }
    }
    if (peak <= 1.0) return 1.0;
    if (peak <= 5.0) return 5.0;
    if (peak <= 10.0) return 10.0;
    return peak;
  }

  Widget _buildQuestionsPane(BuildContext context) {
    final questionsAsync = ref.watch(questionsProvider(widget.area.id));
    final papersAsync = ref.watch(includedPapersProvider(widget.area.id));
    final activeJob = ref.watch(areaPipelineJobProvider(widget.area.id));
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    final isFrontierSynthRunning = activeJob != null &&
        activeJob.isRunning &&
        activeJob.isSynthesize &&
        (activeJob.synthesisTarget == null ||
            activeJob.synthesisTarget == 'all' ||
            activeJob.synthesisTarget == 'frontier');
    final isSynthBusy = _isSynthesizing || isFrontierSynthRunning;
    final paperById = <String, IncludedPaperItem>{
      for (final item in papersAsync.valueOrNull ?? const <IncludedPaperItem>[])
        item.workId: item,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          color: skimColors.cardBg,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      'Living frontier questions',
                      style: theme.textTheme.titleMedium,
                    ),
                    Text(
                      isFrontierSynthRunning
                          ? 'Synthesizing frontier — updates appear automatically'
                          : 'Open problems tracked across Core Anchors (Tier 1) & Peripheral / Partial (Tier 2) papers',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: isFrontierSynthRunning
                            ? scheme.primary
                            : skimColors.subtleText,
                        fontWeight: isFrontierSynthRunning
                            ? FontWeight.w500
                            : FontWeight.normal,
                      ),
                    ),
                  ],
                ),
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  FilledButton.tonalIcon(
                    onPressed: isSynthBusy ? null : _runFrontierSynthesis,
                    icon: isSynthBusy
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.auto_awesome_outlined, size: 18),
                    label: Text(
                      isFrontierSynthRunning
                          ? 'Synthesizing...'
                          : (_isSynthesizing
                              ? 'Triggering...'
                              : 'Synthesize frontier'),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Refresh frontier questions',
                    onPressed: () {
                      ref.invalidate(questionsProvider(widget.area.id));
                      ref.invalidate(includedPapersProvider(widget.area.id));
                    },
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                  ),
                ],
              ),
            ],
          ),
        ),
        Divider(height: 1, color: skimColors.border),
        Expanded(
          child: questionsAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (Object error, StackTrace stack) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      Icons.error_outline,
                      size: 42,
                      color: skimColors.exclude,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Could not load questions: $error',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: () =>
                          ref.invalidate(questionsProvider(widget.area.id)),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),
            data: (List<ScientificQuestion> allQuestions) {
              final lowerQuery = _searchQuery.trim().toLowerCase();
              final searchMatched = lowerQuery.isEmpty
                  ? allQuestions
                  : allQuestions
                      .where(
                        (ScientificQuestion q) => _matchesSearch(q, lowerQuery),
                      )
                      .toList();

              final statusCounts = <String, int>{
                'all': searchMatched.length,
              };
              for (final q in searchMatched) {
                final key = q.status.value;
                statusCounts[key] = (statusCounts[key] ?? 0) + 1;
              }

              final hasArchived = allQuestions.any(
                    (ScientificQuestion q) =>
                        q.status == QuestionStatus.archived,
                  ) ||
                  _selectedStatusFilter == 'archived';
              final filters = <(String, String)>[
                ..._baseFilters,
                if (hasArchived) ('archived', 'Archived'),
              ];

              final filtered = _selectedStatusFilter == 'all'
                  ? searchMatched
                  : searchMatched
                      .where(
                        (ScientificQuestion q) =>
                            q.status.value == _selectedStatusFilter,
                      )
                      .toList();

              final gaugeMax = _resolveGaugeMax(allQuestions);
              final hasActiveFilter =
                  _selectedStatusFilter != 'all' || lowerQuery.isNotEmpty;

              return RefreshIndicator(
                onRefresh: () async {
                  ref.invalidate(questionsProvider(widget.area.id));
                  await ref.read(questionsProvider(widget.area.id).future);
                },
                child: SelectionArea(
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: <Widget>[
                      TextField(
                        controller: _searchController,
                        onChanged: (String value) {
                          setState(() => _searchQuery = value);
                        },
                        decoration: InputDecoration(
                          hintText:
                              'Filter frontier questions, rationales, or timeline events...',
                          isDense: true,
                          prefixIcon: Icon(
                            Icons.search_rounded,
                            size: 19,
                            color: skimColors.subtleText,
                          ),
                          suffixIcon: _searchQuery.isNotEmpty
                              ? IconButton(
                                  tooltip: 'Clear search',
                                  onPressed: () {
                                    _searchController.clear();
                                    setState(() => _searchQuery = '');
                                  },
                                  icon: const Icon(Icons.close, size: 17),
                                )
                              : null,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          for (final (String value, String label) in filters)
                            FilterChip(
                              selected: _selectedStatusFilter == value,
                              onSelected: (bool _) {
                                setState(
                                  () => _selectedStatusFilter = value,
                                );
                              },
                              label: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Text(label),
                                  const SizedBox(width: 6),
                                  _ChipCountPill(
                                    count: statusCounts[value] ?? 0,
                                    selected: _selectedStatusFilter == value,
                                  ),
                                ],
                              ),
                            ),
                          if (hasActiveFilter)
                            TextButton.icon(
                              onPressed: _resetFilters,
                              icon: const Icon(
                                Icons.filter_alt_off_outlined,
                                size: 16,
                              ),
                              label: const Text('Reset'),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      if (filtered.isEmpty)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(28),
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(
                                    Icons.psychology_alt_outlined,
                                    size: 46,
                                    color: scheme.primary,
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    allQuestions.isEmpty
                                        ? (isFrontierSynthRunning
                                            ? 'Synthesizing frontier questions…'
                                            : 'No frontier questions synthesized yet')
                                        : 'No questions match your filters',
                                    style: theme.textTheme.titleMedium,
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    allQuestions.isEmpty
                                        ? (isFrontierSynthRunning
                                            ? 'Analyzing your Core Anchors (Tier 1) and Peripheral / Partial (Tier 2) papers. New frontier questions will appear here automatically.'
                                            : 'Frontier questions are synthesized on demand from your Core Anchors (Tier 1 · Defining) and Peripheral / Partial (Tier 2 · Bridging) papers using your selected reasoning model.')
                                        : 'Try clearing the search query or selecting a different status filter.',
                                    style:
                                        theme.textTheme.bodySmall?.copyWith(
                                      color: isFrontierSynthRunning &&
                                              allQuestions.isEmpty
                                          ? scheme.primary
                                          : skimColors.subtleText,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                  if (allQuestions.isEmpty) ...<Widget>[
                                    const SizedBox(height: 16),
                                    FilledButton.icon(
                                      onPressed: isSynthBusy
                                          ? null
                                          : _runFrontierSynthesis,
                                      icon: isSynthBusy
                                          ? const SizedBox(
                                              width: 14,
                                              height: 14,
                                              child:
                                                  CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            )
                                          : const Icon(
                                              Icons.auto_awesome_outlined,
                                              size: 18,
                                            ),
                                      label: Text(
                                        isFrontierSynthRunning
                                            ? 'Synthesizing...'
                                            : (_isSynthesizing
                                                ? 'Triggering...'
                                                : 'Synthesize frontier'),
                                      ),
                                    ),
                                  ] else if (hasActiveFilter) ...<Widget>[
                                    const SizedBox(height: 14),
                                    FilledButton.tonalIcon(
                                      onPressed: _resetFilters,
                                      icon: const Icon(
                                        Icons.filter_alt_off_outlined,
                                        size: 18,
                                      ),
                                      label: const Text('Reset filters'),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        )
                      else
                        for (final question in filtered) ...<Widget>[
                          _QuestionCard(
                            question: question,
                            gaugeMax: gaugeMax,
                            paperById: paperById,
                            onAskInChat: () => _askInChat(question),
                            onTapPaper: _openPaper,
                          ),
                          const SizedBox(height: 12),
                        ],
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 960;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    final questionsPane = _buildQuestionsPane(context);
    final frontierChatPane = AreaGroundedChatPane(
      key: ValueKey<String>('chat_frontier_${widget.area.id}'),
      area: widget.area,
      chatKind: 'frontier',
      badgeLabel: 'FRONTIER',
      emptyTitle: 'Explore frontier questions',
      emptyDescription:
          'Grounded in your living frontier questions, evolution log, Core Anchors (Tier 1), and Peripheral / Partial (Tier 2) papers.',
      starterPrompts: _kFrontierStarterPrompts,
      draftPrompt: _draftPrompt,
      draftRevision: _draftRevision,
    );

    if (isWide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(flex: 5, child: questionsPane),
          VerticalDivider(width: 1, color: skimColors.border),
          Expanded(flex: 5, child: frontierChatPane),
        ],
      );
    }

    return Column(
      children: <Widget>[
        Material(
          color: skimColors.cardBg,
          child: TabBar(
            controller: _tabController,
            labelColor: scheme.primary,
            unselectedLabelColor: skimColors.subtleText,
            indicatorColor: scheme.primary,
            tabs: const <Tab>[
              Tab(
                icon: Icon(Icons.psychology_alt_outlined, size: 18),
                text: 'Questions',
              ),
              Tab(
                icon: Icon(Icons.forum_outlined, size: 18),
                text: 'Frontier Chat',
              ),
            ],
          ),
        ),
        Divider(height: 1, color: skimColors.border),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: <Widget>[questionsPane, frontierChatPane],
          ),
        ),
      ],
    );
  }
}

class _ChipCountPill extends StatelessWidget {
  const _ChipCountPill({
    required this.count,
    required this.selected,
  });

  final int count;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isEmpty = count == 0 && !selected;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 1.5),
      decoration: BoxDecoration(
        color: selected
            ? scheme.primary.withValues(alpha: isDark ? 0.28 : 0.18)
            : skimColors.elevatedBg.withValues(alpha: isEmpty ? 0.5 : 0.9),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: selected
              ? scheme.primary.withValues(alpha: isDark ? 0.58 : 0.42)
              : skimColors.border.withValues(alpha: isEmpty ? 0.65 : 1.0),
        ),
      ),
      child: Text(
        '$count',
        style: theme.textTheme.labelSmall?.copyWith(
          fontFamily: SkimTheme.monoFontFamily,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: selected
              ? scheme.primary
              : (isEmpty
                  ? skimColors.subtleText.withValues(alpha: 0.72)
                  : scheme.onSurfaceVariant),
          fontFeatures: const <FontFeature>[
            FontFeature.tabularFigures(),
          ],
        ),
      ),
    );
  }
}

class _MomentumGauge extends StatelessWidget {
  const _MomentumGauge({
    required this.score,
    required this.maxScore,
  });

  final double score;
  final double maxScore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final safeMax = maxScore > 0 ? maxScore : 1.0;
    final fill = score <= 0
        ? 0.0
        : math.min(1.0, math.max(0.10, score / safeMax));
    final isHigh = fill >= 0.65;
    final accentColor = isHigh
        ? scheme.primary
        : (fill >= 0.35 ? skimColors.frontier : skimColors.neutral);

    return Tooltip(
      message:
          'Frontier momentum: ${score.toStringAsFixed(2)} / ${safeMax.toStringAsFixed(0)}',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: isHigh
              ? scheme.primary.withValues(alpha: 0.09)
              : skimColors.elevatedBg.withValues(alpha: 0.78),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: isHigh
                ? scheme.primary.withValues(alpha: 0.36)
                : skimColors.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.bolt_rounded,
              size: 13,
              color: accentColor,
            ),
            const SizedBox(width: 4),
            SizedBox(
              width: 48,
              height: 5.5,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: ColoredBox(
                  color: skimColors.border.withValues(alpha: 0.85),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: fill,
                      heightFactor: 1.0,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: isHigh ? skimColors.accentGradient : null,
                          color: isHigh ? null : accentColor,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              score.toStringAsFixed(1),
              style: theme.textTheme.labelSmall?.copyWith(
                fontFamily: SkimTheme.monoFontFamily,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: isHigh ? scheme.primary : scheme.onSurface,
                fontFeatures: const <FontFeature>[
                  FontFeature.tabularFigures(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuestionCard extends StatelessWidget {
  const _QuestionCard({
    required this.question,
    required this.gaugeMax,
    required this.paperById,
    required this.onAskInChat,
    required this.onTapPaper,
  });

  final ScientificQuestion question;
  final double gaugeMax;
  final Map<String, IncludedPaperItem> paperById;
  final VoidCallback onAskInChat;
  final ValueChanged<String> onTapPaper;

  Future<void> _copyQuestion(BuildContext context) async {
    final rationale = question.rationale?.trim();
    final buffer = StringBuffer(question.questionText.trim());
    if (rationale != null && rationale.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln()
        ..write(rationale);
    }
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: buffer.toString()));
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('Frontier question copied to clipboard.'),
          duration: Duration(seconds: 2),
        ),
      );
  }

  Color _statusAccent(ColorScheme scheme, SkimColors skimColors) {
    return switch (question.status) {
      QuestionStatus.open => skimColors.frontier,
      QuestionStatus.active => scheme.primary,
      QuestionStatus.partiallyAddressed => skimColors.defer,
      QuestionStatus.resolved => skimColors.include,
      QuestionStatus.archived => skimColors.neutral,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final isFresh = _isRecentlyUpdated(question.updatedAt);
    final updatedLabel = DateFormat.yMMMd().format(question.updatedAt.toLocal());
    final relativeAge = _formatRelativeAge(question.updatedAt);
    final accentColor = isFresh
        ? skimColors.include
        : _statusAccent(scheme, skimColors);

    return Card(
      clipBehavior: Clip.antiAlias,
      shape: isFresh
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(
                color: skimColors.include.withValues(alpha: 0.48),
                width: 1.2,
              ),
            )
          : null,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(
              color: accentColor.withValues(alpha: isFresh ? 0.9 : 0.65),
              width: 3,
            ),
          ),
        ),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.fromLTRB(16, 10, 14, 10),
          childrenPadding:
              const EdgeInsets.fromLTRB(16, 4, 16, 14),
          shape: const Border(),
          collapsedShape: const Border(),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        QuestionStatusBadge(status: question.status),
                        _MomentumGauge(
                          score: question.momentumScore,
                          maxScore: gaugeMax,
                        ),
                        if (isFresh)
                          StatusPill(
                            label: 'Just updated · $relativeAge',
                            color: skimColors.include,
                            icon: Icons.bolt_rounded,
                            compact: true,
                            tabularFigures: true,
                          )
                        else
                          Text(
                            '${question.events.length} '
                            '${question.events.length == 1 ? 'event' : 'events'} · '
                            '$updatedLabel',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontFamily: SkimTheme.monoFontFamily,
                              fontSize: 11,
                              color: skimColors.subtleText,
                              fontFeatures: const <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Discuss in Frontier Chat',
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    onPressed: onAskInChat,
                    icon: Icon(
                      Icons.forum_outlined,
                      color: skimColors.subtleText,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Copy question',
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    onPressed: () => _copyQuestion(context),
                    icon: Icon(
                      Icons.content_copy_rounded,
                      color: skimColors.subtleText,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                question.questionText,
                style: theme.textTheme.titleMedium?.copyWith(height: 1.32),
              ),
            ],
          ),
          subtitle: question.rationale != null &&
                  question.rationale!.trim().isNotEmpty
              ? Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    question.rationale!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skimColors.subtleText,
                      height: 1.42,
                    ),
                  ),
                )
              : null,
          children: <Widget>[
            Divider(color: skimColors.border),
            const SizedBox(height: 10),
            if (question.events.isEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'No evolution events recorded yet.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.subtleText,
                  ),
                ),
              )
            else
              Column(
                children: <Widget>[
                  for (var i = 0; i < question.events.length; i++)
                    _EventTimelineItem(
                      event: question.events[i],
                      isLast: i == question.events.length - 1,
                      paperById: paperById,
                      onTapPaper: onTapPaper,
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _EventTimelineItem extends StatelessWidget {
  const _EventTimelineItem({
    required this.event,
    required this.isLast,
    required this.paperById,
    required this.onTapPaper,
  });

  final QuestionEvent event;
  final bool isLast;
  final Map<String, IncludedPaperItem> paperById;
  final ValueChanged<String> onTapPaper;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final timestamp =
        DateFormat.yMMMd().add_Hm().format(event.createdAt.toLocal());
    final color = _eventColor(event.eventType, scheme, skimColors);
    final eventWorkId = event.workId?.trim();

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            width: 24,
            child: Column(
              children: <Widget>[
                Container(
                  width: 14,
                  height: 14,
                  margin: const EdgeInsets.only(top: 3),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.16),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: color.withValues(alpha: 0.48),
                      width: 1.2,
                    ),
                  ),
                  child: Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 1.5,
                      margin: const EdgeInsets.symmetric(vertical: 3),
                      color: skimColors.border,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 4 : 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      StatusPill(
                        label: event.eventType.label,
                        color: color,
                        compact: true,
                      ),
                      Text(
                        timestamp,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFamily: SkimTheme.monoFontFamily,
                          fontSize: 11,
                          color: skimColors.subtleText,
                          fontFeatures: const <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(event.summary, style: theme.textTheme.bodyMedium),
                  if (eventWorkId != null && eventWorkId.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 8),
                    CitedPapersWrap(
                      workIds: <String>[eventWorkId],
                      paperById: paperById,
                      onTapPaper: onTapPaper,
                    ),
                  ],
                  if (event.newText != null &&
                      event.newText!.trim().isNotEmpty &&
                      event.newText != event.previousText) ...<Widget>[
                    const SizedBox(height: 8),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: skimColors.elevatedBg.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: skimColors.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'UPDATED FORMULATION',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.8,
                              color: skimColors.info,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            event.newText!.trim(),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurface,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Color _eventColor(
    QuestionEventType type,
    ColorScheme scheme,
    SkimColors skimColors,
  ) {
    return switch (type) {
      QuestionEventType.created => scheme.primary,
      QuestionEventType.refined => skimColors.info,
      QuestionEventType.evidenceAdded => skimColors.frontier,
      QuestionEventType.partiallyAddressed => skimColors.defer,
      QuestionEventType.resolved => skimColors.include,
      QuestionEventType.branched => skimColors.frontier,
      QuestionEventType.merged => skimColors.neutral,
      QuestionEventType.archived => skimColors.subtleText,
    };
  }
}
