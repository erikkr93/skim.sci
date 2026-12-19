import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../utils/csv_export.dart';
import '../widgets/status_badges.dart';
import 'paper_detail_screen.dart';

const Color _seedGold = Color(0xFFD97706);

enum _IncludedViewMode { cards, table }

enum _PriorityFilter { all, seeds, priority2 }

class IncludedPapersScreen extends ConsumerStatefulWidget {
  const IncludedPapersScreen({super.key, required this.area});

  final ScientificArea area;

  @override
  ConsumerState<IncludedPapersScreen> createState() =>
      _IncludedPapersScreenState();
}

class _IncludedPapersScreenState extends ConsumerState<IncludedPapersScreen> {
  _IncludedViewMode _viewMode = _IncludedViewMode.cards;
  _PriorityFilter _priorityFilter = _PriorityFilter.all;
  final Set<String> _togglingCandidateIds = <String>{};

  Future<void> _togglePriority(IncludedPaperItem item) async {
    final candidateId = item.candidate.id;
    if (_togglingCandidateIds.contains(candidateId)) return;

    final nextPriority = item.isPriority1 ? 2 : 1;
    setState(() => _togglingCandidateIds.add(candidateId));
    try {
      await ref.read(skimRepositoryProvider).setCandidatePriority(
            candidateId: candidateId,
            priority: nextPriority,
          );
      ref.invalidate(includedPapersProvider(widget.area.id));
      ref.invalidate(seedPapersProvider(widget.area.id));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            nextPriority == 1
                ? 'Promoted to Seed (Priority 1).'
                : 'Moved to Priority 2.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not update priority: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _togglingCandidateIds.remove(candidateId));
      }
    }
  }

  List<IncludedPaperItem> _applyFilter(List<IncludedPaperItem> items) {
    return switch (_priorityFilter) {
      _PriorityFilter.all => items,
      _PriorityFilter.seeds =>
        items.where((IncludedPaperItem i) => i.isPriority1).toList(),
      _PriorityFilter.priority2 =>
        items.where((IncludedPaperItem i) => !i.isPriority1).toList(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final area = widget.area;
    final papersAsync = ref.watch(includedPapersProvider(area.id));
    final selectedWorkId = ref.watch(selectedPaperWorkIdProvider);
    final isSplitView = MediaQuery.sizeOf(context).width >= 900;
    final theme = Theme.of(context);

    return papersAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (Object error, StackTrace _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(
                Icons.error_outline,
                size: 42,
                color: SkimTheme.excludeRed,
              ),
              const SizedBox(height: 12),
              Text('Could not load included papers: $error'),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: () =>
                    ref.invalidate(includedPapersProvider(area.id)),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
      data: (List<IncludedPaperItem> items) {
        if (items.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.library_books_outlined,
                        size: 48,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'No included papers yet',
                        style: theme.textTheme.titleLarge,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Swipe right or press I on papers in the Triage deck to queue them for deep analysis.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        final seedCount =
            items.where((IncludedPaperItem item) => item.isPriority1).length;
        final p2Count = items.length - seedCount;
        final queuedCount = items
            .where(
              (IncludedPaperItem item) =>
                  item.analysisStatus == AnalysisStatus.queued,
            )
            .length;
        final filteredItems = _applyFilter(items);

        final toolbar = _IncludedHeaderBar(
          area: area,
          totalCount: items.length,
          seedCount: seedCount,
          priority2Count: p2Count,
          queuedCount: queuedCount,
          viewMode: _viewMode,
          priorityFilter: _priorityFilter,
          onViewModeChanged: (_IncludedViewMode mode) {
            setState(() => _viewMode = mode);
          },
          onPriorityFilterChanged: (_PriorityFilter filter) {
            setState(() => _priorityFilter = filter);
          },
        );

        if (_viewMode == _IncludedViewMode.table) {
          return Column(
            children: <Widget>[
              toolbar,
              const Divider(height: 1),
              Expanded(
                child: _ExtractionTableView(
                  area: area,
                  papers: filteredItems,
                  togglingCandidateIds: _togglingCandidateIds,
                  onTogglePriority: _togglePriority,
                  onOpenPaper: (IncludedPaperItem item) {
                    ref.read(selectedPaperWorkIdProvider.notifier).state =
                        item.workId;
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (BuildContext _) =>
                            PaperDetailScreen(item: item),
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        }

        IncludedPaperItem? selectedItem;
        if (selectedWorkId != null) {
          for (final item in filteredItems) {
            if (item.workId == selectedWorkId) {
              selectedItem = item;
              break;
            }
          }
        }
        final activeItem =
            filteredItems.isNotEmpty ? (selectedItem ?? filteredItems.first) : null;

        final listContent = filteredItems.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    _priorityFilter == _PriorityFilter.seeds
                        ? 'No Seed (Priority 1) papers yet. Star a paper to promote it.'
                        : 'No Priority 2 papers in this area.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            : RefreshIndicator(
                onRefresh: () async {
                  ref.invalidate(includedPapersProvider(area.id));
                  await ref.read(includedPapersProvider(area.id).future);
                },
                child: ListView.separated(
                  padding: const EdgeInsets.all(14),
                  itemCount: filteredItems.length,
                  separatorBuilder: (BuildContext context, int index) =>
                      const SizedBox(height: 10),
                  itemBuilder: (BuildContext ctx, int index) {
                    final item = filteredItems[index];
                    final isSelected = isSplitView &&
                        activeItem != null &&
                        item.workId == activeItem.workId;
                    return _IncludedPaperCard(
                      item: item,
                      selected: isSelected,
                      isTogglingPriority:
                          _togglingCandidateIds.contains(item.candidate.id),
                      onTogglePriority: () => _togglePriority(item),
                      onTap: () {
                        ref.read(selectedPaperWorkIdProvider.notifier).state =
                            item.workId;
                        if (!isSplitView) {
                          Navigator.of(ctx).push(
                            MaterialPageRoute<void>(
                              builder: (BuildContext _) =>
                                  PaperDetailScreen(item: item),
                            ),
                          );
                        }
                      },
                    );
                  },
                ),
              );

        if (!isSplitView) {
          return Column(
            children: <Widget>[
              toolbar,
              const Divider(height: 1),
              Expanded(child: listContent),
            ],
          );
        }

        return Column(
          children: <Widget>[
            toolbar,
            const Divider(height: 1),
            Expanded(
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 390,
                    child: listContent,
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: activeItem != null
                        ? PaperDetailPane(item: activeItem)
                        : Center(
                            child: Text(
                              'Select a paper to view details.',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _IncludedHeaderBar extends ConsumerStatefulWidget {
  const _IncludedHeaderBar({
    required this.area,
    required this.totalCount,
    required this.seedCount,
    required this.priority2Count,
    required this.queuedCount,
    required this.viewMode,
    required this.priorityFilter,
    required this.onViewModeChanged,
    required this.onPriorityFilterChanged,
  });

  final ScientificArea area;
  final int totalCount;
  final int seedCount;
  final int priority2Count;
  final int queuedCount;
  final _IncludedViewMode viewMode;
  final _PriorityFilter priorityFilter;
  final ValueChanged<_IncludedViewMode> onViewModeChanged;
  final ValueChanged<_PriorityFilter> onPriorityFilterChanged;

  @override
  ConsumerState<_IncludedHeaderBar> createState() => _IncludedHeaderBarState();
}

class _IncludedHeaderBarState extends ConsumerState<_IncludedHeaderBar> {
  bool _triggering = false;

  Future<void> _analyzeNow() async {
    if (_triggering) return;
    setState(() => _triggering = true);
    try {
      await ref.read(skimRepositoryProvider).triggerPipeline(
            mode: 'analyze',
            areaId: widget.area.id,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Deep analysis triggered for "${widget.area.name}" — '
            'results will appear in ~1–2 minutes.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not trigger analysis: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _triggering = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = widget.queuedCount > 0
        ? 'Analyze now (${widget.queuedCount} queued)'
        : 'Analyze now';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        children: <Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                '${widget.totalCount} included'
                '${widget.queuedCount > 0 ? ' · ${widget.queuedCount} queued' : ''}',
                style: theme.textTheme.labelLarge,
              ),
              ChoiceChip(
                label: Text('All (${widget.totalCount})'),
                selected: widget.priorityFilter == _PriorityFilter.all,
                visualDensity: VisualDensity.compact,
                onSelected: (_) =>
                    widget.onPriorityFilterChanged(_PriorityFilter.all),
              ),
              ChoiceChip(
                avatar: const Icon(
                  Icons.star_rounded,
                  size: 16,
                  color: _seedGold,
                ),
                label: Text('Seeds (P1) (${widget.seedCount})'),
                selected: widget.priorityFilter == _PriorityFilter.seeds,
                visualDensity: VisualDensity.compact,
                onSelected: (_) =>
                    widget.onPriorityFilterChanged(_PriorityFilter.seeds),
              ),
              ChoiceChip(
                label: Text('Priority 2 (${widget.priority2Count})'),
                selected: widget.priorityFilter == _PriorityFilter.priority2,
                visualDensity: VisualDensity.compact,
                onSelected: (_) =>
                    widget.onPriorityFilterChanged(_PriorityFilter.priority2),
              ),
            ],
          ),
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              SegmentedButton<_IncludedViewMode>(
                showSelectedIcon: false,
                style: const ButtonStyle(
                  visualDensity: VisualDensity.compact,
                ),
                segments: const <ButtonSegment<_IncludedViewMode>>[
                  ButtonSegment<_IncludedViewMode>(
                    value: _IncludedViewMode.cards,
                    icon: Icon(Icons.view_agenda_outlined, size: 16),
                    label: Text('Cards'),
                  ),
                  ButtonSegment<_IncludedViewMode>(
                    value: _IncludedViewMode.table,
                    icon: Icon(Icons.table_chart_outlined, size: 16),
                    label: Text('Table'),
                  ),
                ],
                selected: <_IncludedViewMode>{widget.viewMode},
                onSelectionChanged: (Set<_IncludedViewMode> selection) {
                  if (selection.isNotEmpty) {
                    widget.onViewModeChanged(selection.first);
                  }
                },
              ),
              FilledButton.tonalIcon(
                onPressed: _triggering ? null : _analyzeNow,
                icon: _triggering
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_awesome_outlined, size: 18),
                label: Text(_triggering ? 'Triggering...' : label),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _IncludedPaperCard extends StatelessWidget {
  const _IncludedPaperCard({
    required this.item,
    required this.selected,
    required this.isTogglingPriority,
    required this.onTogglePriority,
    required this.onTap,
  });

  final IncludedPaperItem item;
  final bool selected;
  final bool isTogglingPriority;
  final VoidCallback onTogglePriority;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final work = item.work;
    final publishedAt = work?.publishedAt;
    final published =
        publishedAt != null ? DateFormat.yMMMd().format(publishedAt) : null;
    final summary = item.analysis?.mainFindingsSummary;
    final isSeed = item.isPriority1;

    return Card(
      color: selected ? scheme.primaryContainer.withValues(alpha: 0.35) : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: selected ? scheme.primary : theme.dividerColor,
          width: selected ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: <Widget>[
                        if (isSeed)
                          const StatusPill(
                            label: 'P1 Seed',
                            color: _seedGold,
                            icon: Icons.star_rounded,
                            compact: true,
                          )
                        else
                          const StatusPill(
                            label: 'P2',
                            color: Color(0xFF64748B),
                            compact: true,
                          ),
                        AnalysisStatusBadge(status: item.analysisStatus),
                        AnalysisDepthBadge(depth: item.analysisDepth),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: isSeed
                        ? 'Seed (Priority 1) — click to move to Priority 2'
                        : 'Promote to Seed (Priority 1)',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    padding: EdgeInsets.zero,
                    onPressed: isTogglingPriority ? null : onTogglePriority,
                    icon: isTogglingPriority
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            isSeed
                                ? Icons.star_rounded
                                : Icons.star_border_rounded,
                            size: 20,
                            color: isSeed
                                ? _seedGold
                                : scheme.onSurfaceVariant,
                          ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                work?.title ?? 'Untitled paper',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Text(
                <String>[
                  work?.formattedAuthors ?? 'Unknown authors',
                  if (published != null) published,
                ].join('  ·  '),
                style: theme.textTheme.bodySmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (summary != null && summary.isNotEmpty) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  summary,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ExtractionTableView extends ConsumerStatefulWidget {
  const _ExtractionTableView({
    required this.area,
    required this.papers,
    required this.togglingCandidateIds,
    required this.onTogglePriority,
    required this.onOpenPaper,
  });

  final ScientificArea area;
  final List<IncludedPaperItem> papers;
  final Set<String> togglingCandidateIds;
  final ValueChanged<IncludedPaperItem> onTogglePriority;
  final ValueChanged<IncludedPaperItem> onOpenPaper;

  @override
  ConsumerState<_ExtractionTableView> createState() =>
      _ExtractionTableViewState();
}

class _ExtractionTableViewState extends ConsumerState<_ExtractionTableView> {
  final ScrollController _horizontalController = ScrollController();
  final ScrollController _verticalController = ScrollController();
  bool _exporting = false;

  @override
  void dispose() {
    _horizontalController.dispose();
    _verticalController.dispose();
    super.dispose();
  }

  String _safeFileName() {
    final slug = widget.area.name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final prefix = slug.isEmpty ? 'skim_area' : slug;
    final date = DateFormat('yyyy-MM-dd').format(DateTime.now());
    return '${prefix}_extraction_$date.csv';
  }

  Future<void> _exportCsv(
    List<AreaExtractionQuestion> questions,
    List<PaperQuestionAnswer> answers,
  ) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final csv = buildExtractionMatrixCsv(
        papers: widget.papers,
        questions: questions,
        answers: answers,
      );
      final savedPath = await exportExtractionCsv(
        fileName: _safeFileName(),
        csvContent: csv,
      );
      if (!mounted || savedPath == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Exported extraction table to $savedPath')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('CSV export failed: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _exporting = false);
      }
    }
  }

  Future<void> _copyCsv(
    List<AreaExtractionQuestion> questions,
    List<PaperQuestionAnswer> answers,
  ) async {
    final csv = buildExtractionMatrixCsv(
      papers: widget.papers,
      questions: questions,
      answers: answers,
    );
    await Clipboard.setData(ClipboardData(text: csv));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('CSV copied to clipboard.')),
    );
  }

  void _showAnswerDialog({
    required IncludedPaperItem paper,
    required AreaExtractionQuestion question,
    required PaperQuestionAnswer answer,
  }) {
    final theme = Theme.of(context);
    final evidenceQuote = answer.evidenceQuote;
    final confidenceColor = _confidenceColor(answer.confidence);
    final confidenceLabel = _confidenceLabel(answer.confidence);

    showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: Text(question.label),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    paper.work?.title ?? 'Untitled paper',
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    question.questionText,
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  StatusPill(
                    label: 'Confidence: $confidenceLabel',
                    color: confidenceColor,
                    compact: true,
                  ),
                  const SizedBox(height: 12),
                  SelectableText(
                    answer.answerText,
                    style: theme.textTheme.bodyMedium,
                  ),
                  if (evidenceQuote != null &&
                      evidenceQuote.trim().isNotEmpty) ...<Widget>[
                    const SizedBox(height: 14),
                    Text(
                      'Evidence quote',
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(8),
                        border: const Border(
                          left: BorderSide(
                            color: SkimTheme.seedTeal,
                            width: 3,
                          ),
                        ),
                      ),
                      child: SelectableText(
                        '"$evidenceQuote"',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                widget.onOpenPaper(paper);
              },
              child: const Text('Open paper'),
            ),
            FilledButton.tonal(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final areaId = widget.area.id;
    final questionsAsync = ref.watch(extractionQuestionsProvider(areaId));
    final answersAsync = ref.watch(paperQuestionAnswersProvider(areaId));
    final theme = Theme.of(context);

    if (questionsAsync.isLoading || answersAsync.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (questionsAsync.hasError) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Could not load extraction questions: ${questionsAsync.error}',
          ),
        ),
      );
    }
    if (answersAsync.hasError) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Could not load extracted answers: ${answersAsync.error}',
          ),
        ),
      );
    }

    final allQuestions =
        questionsAsync.valueOrNull ?? const <AreaExtractionQuestion>[];
    final activeQuestions = allQuestions
        .where((AreaExtractionQuestion q) => q.isActive)
        .toList()
      ..sort((AreaExtractionQuestion a, AreaExtractionQuestion b) {
        final orderCmp = a.displayOrder.compareTo(b.displayOrder);
        if (orderCmp != 0) return orderCmp;
        return a.label.compareTo(b.label);
      });
    final answers = answersAsync.valueOrNull ?? const <PaperQuestionAnswer>[];

    final answerLookup = <String, PaperQuestionAnswer>{};
    for (final answer in answers) {
      answerLookup['${answer.workId}::${answer.questionId}'] = answer;
    }

    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '${widget.papers.length} papers · '
                  '${activeQuestions.length} columns · '
                  '${answers.length} extracted cells',
                  style: theme.textTheme.bodySmall,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              OutlinedButton.icon(
                onPressed: widget.papers.isEmpty
                    ? null
                    : () => _copyCsv(allQuestions, answers),
                icon: const Icon(Icons.copy_outlined, size: 16),
                label: const Text('Copy CSV'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: (widget.papers.isEmpty || _exporting)
                    ? null
                    : () => _exportCsv(allQuestions, answers),
                icon: _exporting
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.download_outlined, size: 16),
                label: Text(_exporting ? 'Exporting...' : 'Export CSV'),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Refresh extraction table',
                onPressed: () {
                  ref.invalidate(includedPapersProvider(areaId));
                  ref.invalidate(extractionQuestionsProvider(areaId));
                  ref.invalidate(paperQuestionAnswersProvider(areaId));
                },
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: widget.papers.isEmpty
              ? Center(
                  child: Text(
                    'No papers match the current priority filter.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              : activeQuestions.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'No active extraction columns yet. Open Areas → Questions to add per-paper table columns.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : Scrollbar(
                      controller: _verticalController,
                      thumbVisibility: true,
                      child: SingleChildScrollView(
                        controller: _verticalController,
                        child: Scrollbar(
                          controller: _horizontalController,
                          thumbVisibility: true,
                          child: SingleChildScrollView(
                            controller: _horizontalController,
                            scrollDirection: Axis.horizontal,
                            child: DataTable(
                              dataRowMinHeight: 56,
                              dataRowMaxHeight: 92,
                              columnSpacing: 20,
                              headingRowColor: WidgetStatePropertyAll<Color>(
                                theme.colorScheme.surfaceContainerHighest
                                    .withValues(alpha: 0.45),
                              ),
                              columns: <DataColumn>[
                                const DataColumn(label: Text('Priority')),
                                const DataColumn(label: Text('Paper')),
                                for (final question in activeQuestions)
                                  DataColumn(
                                    tooltip: question.questionText,
                                    label: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 220,
                                      ),
                                      child: Text(
                                        question.label,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                              ],
                              rows: <DataRow>[
                                for (final paper in widget.papers)
                                  _buildRow(
                                    theme: theme,
                                    paper: paper,
                                    questions: activeQuestions,
                                    answerLookup: answerLookup,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
        ),
      ],
    );
  }

  DataRow _buildRow({
    required ThemeData theme,
    required IncludedPaperItem paper,
    required List<AreaExtractionQuestion> questions,
    required Map<String, PaperQuestionAnswer> answerLookup,
  }) {
    final work = paper.work;
    final publishedAt = work?.publishedAt;
    final yearText =
        publishedAt != null ? publishedAt.year.toString() : null;
    final isSeed = paper.isPriority1;
    final isToggling =
        widget.togglingCandidateIds.contains(paper.candidate.id);

    return DataRow(
      color: isSeed
          ? WidgetStatePropertyAll<Color>(
              _seedGold.withValues(alpha: 0.06),
            )
          : null,
      cells: <DataCell>[
        DataCell(
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              IconButton(
                tooltip: isSeed
                    ? 'Seed (P1) — click to move to P2'
                    : 'Promote to Seed (P1)',
                visualDensity: VisualDensity.compact,
                onPressed: isToggling
                    ? null
                    : () => widget.onTogglePriority(paper),
                icon: isToggling
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        isSeed
                            ? Icons.star_rounded
                            : Icons.star_border_rounded,
                        color: isSeed
                            ? _seedGold
                            : theme.colorScheme.onSurfaceVariant,
                        size: 20,
                      ),
              ),
              Text(
                isSeed ? 'P1' : 'P2',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: isSeed ? _seedGold : theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
        DataCell(
          InkWell(
            onTap: () => widget.onOpenPaper(paper),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 280),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      work?.title ?? 'Untitled paper',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      <String>[
                        work?.formattedAuthors ?? 'Unknown authors',
                        if (yearText != null) yearText,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        for (final question in questions)
          _buildAnswerCell(
            theme: theme,
            paper: paper,
            question: question,
            answer: answerLookup['${paper.workId}::${question.id}'],
          ),
      ],
    );
  }

  DataCell _buildAnswerCell({
    required ThemeData theme,
    required IncludedPaperItem paper,
    required AreaExtractionQuestion question,
    required PaperQuestionAnswer? answer,
  }) {
    if (answer == null) {
      return DataCell(
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 240),
          child: Text(
            '—',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    final confidenceColor = _confidenceColor(answer.confidence);
    return DataCell(
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 250),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 5, right: 6),
              child: Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: confidenceColor,
                  shape: BoxShape.circle,
                ),
              ),
            ),
            Flexible(
              child: Text(
                answer.answerText,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: answer.confidence == 'not_stated'
                      ? theme.colorScheme.onSurfaceVariant
                      : theme.colorScheme.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
      onTap: () => _showAnswerDialog(
        paper: paper,
        question: question,
        answer: answer,
      ),
    );
  }

  Color _confidenceColor(String confidence) {
    return switch (confidence.toLowerCase()) {
      'high' => SkimTheme.includeGreen,
      'not_stated' => const Color(0xFF94A3B8),
      _ => SkimTheme.seedTeal,
    };
  }

  String _confidenceLabel(String confidence) {
    return switch (confidence.toLowerCase()) {
      'high' => 'High',
      'not_stated' => 'Not stated',
      _ => 'Medium',
    };
  }
}
