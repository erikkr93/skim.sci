import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/area_grounded_chat_pane.dart';
import '../widgets/area_questions_dialog.dart';
import '../widgets/status_badges.dart';
import '../widgets/synthesis_options_dialog.dart';

const List<String> _kStarterPrompts = <String>[
  'What are the biggest breakthroughs across our Core Anchor papers?',
  'Where do our papers agree or contradict each other?',
  'What high-impact experiment or question should we explore next?',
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
  return DateFormat.yMMMd().add_Hm().format(timestamp.toLocal());
}

String _synthesisTargetLabel(String target) {
  return switch (target) {
    'insights' => 'Insights',
    'frontier' => 'Frontier questions',
    _ => 'Insights & Frontier',
  };
}

/// Combined Area-Wide Synthesis overview and interactive grounded Area Chat.
class AreaSynthesisScreen extends StatelessWidget {
  const AreaSynthesisScreen({super.key, required this.area});

  final ScientificArea area;

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 960;
    final skimColors = SkimColors.of(context);
    final synthesisPane = _SynthesisOverviewPane(
      key: ValueKey<String>('synthesis_${area.id}'),
      area: area,
    );
    final chatPane = AreaGroundedChatPane(
      key: ValueKey<String>('chat_insights_${area.id}'),
      area: area,
      chatKind: 'insights',
      badgeLabel: 'SYNTHESIS',
      emptyTitle: 'Ask about your papers',
      emptyDescription:
          'Answers are grounded in your Core Anchors (Tier 1 · Defining) and Peripheral / Partial (Tier 2 · Bridging) papers and include clickable citations.',
      starterPrompts: _kStarterPrompts,
    );

    if (isWide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(flex: 5, child: synthesisPane),
          VerticalDivider(width: 1, color: skimColors.border),
          Expanded(flex: 5, child: chatPane),
        ],
      );
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return DefaultTabController(
      length: 2,
      child: Column(
        children: <Widget>[
          Material(
            color: skimColors.cardBg,
            child: TabBar(
              labelColor: scheme.primary,
              unselectedLabelColor: skimColors.subtleText,
              indicatorColor: scheme.primary,
              tabs: const <Tab>[
                Tab(
                  icon: Icon(Icons.auto_awesome_outlined, size: 18),
                  text: 'Synthesis',
                ),
                Tab(
                  icon: Icon(Icons.forum_outlined, size: 18),
                  text: 'Chat',
                ),
              ],
            ),
          ),
          Divider(height: 1, color: skimColors.border),
          Expanded(
            child: TabBarView(
              children: <Widget>[synthesisPane, chatPane],
            ),
          ),
        ],
      ),
    );
  }
}

class _SynthesisOverviewPane extends ConsumerStatefulWidget {
  const _SynthesisOverviewPane({super.key, required this.area});

  final ScientificArea area;

  @override
  ConsumerState<_SynthesisOverviewPane> createState() =>
      _SynthesisOverviewPaneState();
}

class _SynthesisOverviewPaneState
    extends ConsumerState<_SynthesisOverviewPane> {
  bool _isSynthesizing = false;

  Future<void> _runSynthesis() async {
    if (_isSynthesizing) return;
    final opts = await SynthesisOptionsDialog.show(
      context,
      areaName: widget.area.name,
      initialTarget: 'all',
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
      final targetLabel = _synthesisTargetLabel(opts.target);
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

  Future<void> _copyAllBrief(
    List<AreaSynthesisQuestion> activeQuestions,
    Map<String, AreaSynthesisAnswer> answersMap,
    Map<String, IncludedPaperItem> paperById,
  ) async {
    final buffer = StringBuffer()
      ..writeln('# ${widget.area.name} — Synthesis Brief')
      ..writeln()
      ..writeln(
        '_Exported ${DateFormat.yMMMd().add_Hm().format(DateTime.now())}_',
      );
    var count = 0;
    for (var i = 0; i < activeQuestions.length; i++) {
      final question = activeQuestions[i];
      final answer = answersMap[question.id];
      if (answer == null || answer.answerMarkdown.trim().isEmpty) continue;
      count += 1;
      final modelUsed = answer.modelUsed?.trim();
      final metaParts = <String>[
        'Tier 1 Core Anchors: ${answer.seedCount} · Tier 2 Bridging: ${answer.priority2Count}',
        if (modelUsed != null && modelUsed.isNotEmpty) modelUsed,
        'Updated ${DateFormat.yMMMd().add_Hm().format(answer.generatedAt.toLocal())}',
      ];
      buffer
        ..writeln()
        ..writeln('## $count. ${question.questionText.trim()}')
        ..writeln('_${metaParts.join(' · ')}_')
        ..writeln()
        ..writeln(answer.answerMarkdown.trim());
      if (answer.citedWorkIds.isNotEmpty) {
        final citedLabels = <String>[];
        final seen = <String>{};
        for (final rawId in answer.citedWorkIds) {
          final id = rawId.trim();
          if (id.isEmpty || !seen.add(id)) continue;
          final title = paperById[id]?.work?.title.trim();
          citedLabels.add(
            (title != null && title.isNotEmpty)
                ? title
                : 'Paper ${id.length > 8 ? id.substring(0, 8) : id}',
          );
        }
        if (citedLabels.isNotEmpty) {
          buffer
            ..writeln()
            ..writeln('**Cited:** ${citedLabels.join('; ')}');
        }
      }
    }
    if (count == 0) return;
    await copyMarkdownToClipboard(
      context,
      text: buffer.toString(),
      confirmationMessage:
          'Copied $count synthesis ${count == 1 ? 'answer' : 'answers'} as Markdown.',
    );
  }

  void _refreshAll() {
    ref.invalidate(synthesisQuestionsProvider(widget.area.id));
    ref.invalidate(synthesisAnswersProvider(widget.area.id));
    ref.invalidate(includedPapersProvider(widget.area.id));
  }

  void _openPaper(String workId) {
    ref.read(selectedPaperWorkIdProvider.notifier).state = workId;
    ref.read(activeTabIndexProvider.notifier).state = 1;
  }

  @override
  Widget build(BuildContext context) {
    final questionsAsync =
        ref.watch(synthesisQuestionsProvider(widget.area.id));
    final answersAsync = ref.watch(synthesisAnswersProvider(widget.area.id));
    final papersAsync = ref.watch(includedPapersProvider(widget.area.id));
    final activeJob = ref.watch(areaPipelineJobProvider(widget.area.id));
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    final isInsightsSynthRunning = activeJob != null &&
        activeJob.isRunning &&
        activeJob.isSynthesize &&
        (activeJob.synthesisTarget == null ||
            activeJob.synthesisTarget == 'all' ||
            activeJob.synthesisTarget == 'insights');
    final isSynthBusy = _isSynthesizing || isInsightsSynthRunning;

    final paperById = <String, IncludedPaperItem>{
      for (final item in papersAsync.valueOrNull ?? const <IncludedPaperItem>[])
        item.workId: item,
    };
    final answersMap =
        answersAsync.valueOrNull ?? const <String, AreaSynthesisAnswer>{};
    final activeQuestionsList = (questionsAsync.valueOrNull ??
            const <AreaSynthesisQuestion>[])
        .where((AreaSynthesisQuestion q) => q.isActive)
        .toList();
    final hasAnyAnswer = activeQuestionsList.any((AreaSynthesisQuestion q) {
      final a = answersMap[q.id];
      return a != null && a.answerMarkdown.trim().isNotEmpty;
    });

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
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text('Synthesis overview', style: theme.textTheme.titleMedium),
                  Text(
                    isInsightsSynthRunning
                        ? 'Synthesis running — new answers appear automatically'
                        : 'On-demand cross-paper synthesis',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: isInsightsSynthRunning
                          ? scheme.primary
                          : skimColors.subtleText,
                      fontWeight: isInsightsSynthRunning
                          ? FontWeight.w500
                          : FontWeight.normal,
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  FilledButton.tonalIcon(
                    onPressed: isSynthBusy ? null : _runSynthesis,
                    icon: isSynthBusy
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.auto_awesome_outlined, size: 18),
                    label: Text(
                      isInsightsSynthRunning
                          ? 'Synthesizing...'
                          : (_isSynthesizing ? 'Triggering...' : 'Synthesize'),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => AreaQuestionsDialog.show(
                      context,
                      area: widget.area,
                      initialTabIndex: 1,
                    ),
                    icon: const Icon(Icons.quiz_outlined, size: 18),
                    label: const Text('Edit questions'),
                  ),
                  if (hasAnyAnswer)
                    IconButton(
                      tooltip: 'Copy all answers as Markdown',
                      onPressed: () => _copyAllBrief(
                        activeQuestionsList,
                        answersMap,
                        paperById,
                      ),
                      icon: const Icon(Icons.copy_all_rounded, size: 20),
                    ),
                  IconButton(
                    tooltip: 'Refresh synthesis',
                    onPressed: _refreshAll,
                    icon: const Icon(Icons.refresh, size: 20),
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
            error: (Object error, StackTrace _) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      Icons.error_outline,
                      size: 40,
                      color: skimColors.exclude,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Could not load synthesis questions: $error',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: _refreshAll,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),
            data: (List<AreaSynthesisQuestion> allQuestions) {
              final activeQuestions = allQuestions
                  .where((AreaSynthesisQuestion q) => q.isActive)
                  .toList();

              return RefreshIndicator(
                onRefresh: () async {
                  _refreshAll();
                  await ref
                      .read(synthesisQuestionsProvider(widget.area.id).future);
                },
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: <Widget>[
                    if (answersAsync.hasError) ...<Widget>[
                      InlineErrorBanner(
                        message:
                            'Could not load synthesis answers: ${answersAsync.error}',
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (activeQuestions.isEmpty)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(28),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.quiz_outlined,
                                size: 42,
                                color: scheme.primary,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                'No active synthesis questions',
                                style: theme.textTheme.titleMedium,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Add or enable macro questions to synthesize insights across your included papers.',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: skimColors.subtleText,
                                ),
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 16),
                              FilledButton.icon(
                                onPressed: () => AreaQuestionsDialog.show(
                                  context,
                                  area: widget.area,
                                  initialTabIndex: 1,
                                ),
                                icon: const Icon(Icons.edit_outlined, size: 18),
                                label: const Text('Edit questions'),
                              ),
                            ],
                          ),
                        ),
                      )
                    else
                      for (var i = 0; i < activeQuestions.length; i++) ...<Widget>[
                        _SynthesisQuestionCard(
                          index: i + 1,
                          question: activeQuestions[i],
                          answer: answersMap[activeQuestions[i].id],
                          paperById: paperById,
                          isSynthesizing: isInsightsSynthRunning,
                          onTapPaper: _openPaper,
                        ),
                        const SizedBox(height: 12),
                      ],
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _SynthesisQuestionCard extends StatelessWidget {
  const _SynthesisQuestionCard({
    required this.index,
    required this.question,
    required this.answer,
    required this.paperById,
    required this.isSynthesizing,
    required this.onTapPaper,
  });

  final int index;
  final AreaSynthesisQuestion question;
  final AreaSynthesisAnswer? answer;
  final Map<String, IncludedPaperItem> paperById;
  final bool isSynthesizing;
  final ValueChanged<String> onTapPaper;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final currentAnswer = answer;
    final isFresh =
        currentAnswer != null && _isRecentlyUpdated(currentAnswer.generatedAt);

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
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: scheme.primary.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    '$index',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontFamily: SkimTheme.monoFontFamily,
                      color: scheme.primary,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      question.questionText,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                ),
                if (currentAnswer != null &&
                    currentAnswer.answerMarkdown.trim().isNotEmpty)
                  IconButton(
                    tooltip: 'Copy answer',
                    visualDensity: VisualDensity.compact,
                    iconSize: 17,
                    onPressed: () => copyMarkdownToClipboard(
                      context,
                      text: currentAnswer.answerMarkdown,
                      confirmationMessage:
                          'Synthesis answer copied to clipboard.',
                    ),
                    icon: Icon(
                      Icons.content_copy_rounded,
                      color: skimColors.subtleText,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (currentAnswer == null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: isSynthesizing
                      ? scheme.primary.withValues(alpha: 0.08)
                      : skimColors.elevatedBg.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isSynthesizing
                        ? scheme.primary.withValues(alpha: 0.32)
                        : skimColors.border,
                  ),
                ),
                child: Row(
                  children: <Widget>[
                    if (isSynthesizing)
                      SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: scheme.primary,
                        ),
                      )
                    else
                      Icon(
                        Icons.hourglass_empty_rounded,
                        size: 18,
                        color: skimColors.subtleText,
                      ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        isSynthesizing
                            ? 'Synthesizing an answer from your included papers… it will appear here automatically.'
                            : 'Not synthesized yet. Click "Synthesize" to generate an answer from your included papers.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: isSynthesizing
                              ? scheme.primary
                              : skimColors.subtleText,
                          fontWeight: isSynthesizing
                              ? FontWeight.w500
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else
              _SynthesisAnswerBody(
                answer: currentAnswer,
                paperById: paperById,
                isFresh: isFresh,
                onTapPaper: onTapPaper,
              ),
          ],
        ),
      ),
    );
  }
}

class _SynthesisAnswerBody extends StatelessWidget {
  const _SynthesisAnswerBody({
    required this.answer,
    required this.paperById,
    required this.isFresh,
    required this.onTapPaper,
  });

  final AreaSynthesisAnswer answer;
  final Map<String, IncludedPaperItem> paperById;
  final bool isFresh;
  final ValueChanged<String> onTapPaper;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final updatedAt =
        DateFormat.yMMMd().add_Hm().format(answer.generatedAt.toLocal());
    final relativeAge = _formatRelativeAge(answer.generatedAt);
    final modelUsed = answer.modelUsed?.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            if (isFresh)
              _TelemetryPill(
                icon: Icons.bolt_rounded,
                label: 'Just updated · $relativeAge',
                accentColor: skimColors.include,
              ),
            CorpusTierBadge(
              tier: CorpusTier.coreAnchor,
              compact: true,
              labelOverride: 'Core Anchors (T1): ${answer.seedCount}',
            ),
            CorpusTierBadge(
              tier: CorpusTier.peripheralBridging,
              compact: true,
              labelOverride:
                  'Peripheral / Partial (T2): ${answer.priority2Count}',
            ),
            if (modelUsed != null && modelUsed.isNotEmpty)
              _TelemetryPill(
                icon: Icons.auto_awesome_outlined,
                label: modelUsed,
                accentColor: skimColors.frontier,
              ),
            if (!isFresh)
              Text(
                'Updated $updatedAt',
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
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
            decoration: BoxDecoration(
              color: skimColors.elevatedBg.withValues(alpha: 0.38),
              border: Border(
                left: BorderSide(color: skimColors.frontier, width: 2.5),
              ),
            ),
            child: SelectionArea(
              child: SimpleMarkdownText(text: answer.answerMarkdown),
            ),
          ),
        ),
        if (answer.citedWorkIds.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          Text(
            'CITED PAPERS',
            style: TextStyle(
              fontSize: 10.5,
              letterSpacing: 0.8,
              color: skimColors.subtleText,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          CitedPapersWrap(
            workIds: answer.citedWorkIds,
            paperById: paperById,
            onTapPaper: onTapPaper,
          ),
        ],
      ],
    );
  }
}

class _TelemetryPill extends StatelessWidget {
  const _TelemetryPill({
    required this.label,
    required this.accentColor,
    this.icon,
  });

  final String label;
  final Color accentColor;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final pillIcon = icon;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: accentColor.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: accentColor.withValues(alpha: 0.34)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (pillIcon != null) ...<Widget>[
            Icon(pillIcon, size: 12, color: accentColor),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              fontFamily: SkimTheme.monoFontFamily,
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: accentColor,
              height: 1.1,
              fontFeatures: const <FontFeature>[
                FontFeature.tabularFigures(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
