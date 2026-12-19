import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/status_badges.dart';

class QuestionsScreen extends ConsumerStatefulWidget {
  const QuestionsScreen({super.key, required this.area});

  final ScientificArea area;

  @override
  ConsumerState<QuestionsScreen> createState() => _QuestionsScreenState();
}

class _QuestionsScreenState extends ConsumerState<QuestionsScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _selectedStatusFilter = 'all';
  String _searchQuery = '';

  static const List<(String, String)> _baseFilters = <(String, String)>[
    ('all', 'All'),
    ('open', 'Open'),
    ('active', 'Active'),
    ('partially_addressed', 'Partially addressed'),
    ('resolved', 'Resolved'),
  ];

  @override
  void dispose() {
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

  @override
  Widget build(BuildContext context) {
    final questionsAsync = ref.watch(questionsProvider(widget.area.id));
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    return questionsAsync.when(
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
              Text('Could not load questions: $error'),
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
              (ScientificQuestion q) => q.status == QuestionStatus.archived,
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
              padding: const EdgeInsets.all(20),
              children: <Widget>[
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 860),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    'Living frontier questions',
                                    style: theme.textTheme.headlineSmall,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Evolving open problems ranked by research momentum across analyzed papers.',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: skimColors.subtleText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: 'Refresh frontier questions',
                              onPressed: () => ref.invalidate(
                                questionsProvider(widget.area.id),
                              ),
                              icon: const Icon(Icons.refresh_rounded, size: 20),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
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
                        const SizedBox(height: 18),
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
                                          ? 'No living questions yet'
                                          : 'No questions match your filters',
                                      style: theme.textTheme.titleMedium,
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      allQuestions.isEmpty
                                          ? 'Questions emerge automatically as included papers are deeply analyzed.'
                                          : 'Try clearing the search query or selecting a different status filter.',
                                      style:
                                          theme.textTheme.bodySmall?.copyWith(
                                        color: skimColors.subtleText,
                                      ),
                                      textAlign: TextAlign.center,
                                    ),
                                    if (allQuestions.isNotEmpty &&
                                        hasActiveFilter) ...<Widget>[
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
                            ),
                            const SizedBox(height: 12),
                          ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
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

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: selected
            ? scheme.primary.withValues(alpha: 0.20)
            : skimColors.elevatedBg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: selected
              ? scheme.primary.withValues(alpha: 0.36)
              : skimColors.border,
        ),
      ),
      child: Text(
        '$count',
        style: theme.textTheme.labelSmall?.copyWith(
          fontFamily: SkimTheme.monoFontFamily,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: selected ? scheme.primary : skimColors.subtleText,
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
    final accentColor = fill >= 0.65 ? scheme.primary : skimColors.frontier;

    return Tooltip(
      message: 'Frontier momentum score (${score.toStringAsFixed(2)})',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: skimColors.elevatedBg.withValues(alpha: 0.75),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: skimColors.border),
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
              width: 42,
              height: 5,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: ColoredBox(
                  color: skimColors.border.withValues(alpha: 0.8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: fill,
                      heightFactor: 1.0,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: skimColors.accentGradient,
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
                color: scheme.onSurface,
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
  });

  final ScientificQuestion question;
  final double gaugeMax;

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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final updatedLabel =
        DateFormat.yMMMd().format(question.updatedAt.toLocal());

    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        childrenPadding:
            const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        shape: const Border(),
        collapsedShape: const Border(),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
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
                      Text(
                        '${question.events.length} '
                        '${question.events.length == 1 ? 'event' : 'events'} · '
                        'Updated $updatedLabel',
                        style: theme.textTheme.labelSmall?.copyWith(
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
              style: theme.textTheme.titleMedium,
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
                  ),
                ),
              )
            : null,
        children: <Widget>[
          Divider(color: skimColors.border),
          const SizedBox(height: 12),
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
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _EventTimelineItem extends StatelessWidget {
  const _EventTimelineItem({
    required this.event,
    required this.isLast,
  });

  final QuestionEvent event;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final timestamp =
        DateFormat.yMMMd().add_Hm().format(event.createdAt.toLocal());
    final color = _eventColor(event.eventType, scheme, skimColors);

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
