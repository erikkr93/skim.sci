import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/area_grounded_chat_pane.dart';
import '../widgets/area_questions_dialog.dart';
import '../widgets/synthesis_options_dialog.dart';
import 'llm_settings_screen.dart';

const List<String> _kStarterPrompts = <String>[
  'What are the biggest breakthroughs in our seed papers?',
  'Where do our papers agree or contradict each other?',
  'What high-impact experiment or question should we explore next?',
];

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
          'Answers are grounded in your P1 seed and P2 included papers and include clickable citations.',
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
      await ref.read(skimRepositoryProvider).triggerPipeline(
            mode: 'synthesize',
            areaId: widget.area.id,
            synthesisTarget: opts.target,
            modelOverride: opts.modelOverride,
          );
      if (!mounted) return;
      final targetLabel = _synthesisTargetLabel(opts.target);
      final modelOverride = opts.modelOverride?.trim();
      final modelClause = (modelOverride != null && modelOverride.isNotEmpty)
          ? ' with $modelOverride'
          : ' with your default model';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$targetLabel synthesis triggered for "${widget.area.name}"$modelClause — updates in ~1–2 minutes.',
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
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    final paperById = <String, IncludedPaperItem>{
      for (final item in papersAsync.valueOrNull ?? const <IncludedPaperItem>[])
        item.workId: item,
    };
    final answersMap =
        answersAsync.valueOrNull ?? const <String, AreaSynthesisAnswer>{};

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
                    'On-demand cross-paper synthesis (does not run daily)',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skimColors.subtleText,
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
                    onPressed: _isSynthesizing ? null : _runSynthesis,
                    icon: _isSynthesizing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.auto_awesome_outlined, size: 18),
                    label: Text(
                      _isSynthesizing ? 'Triggering...' : 'Synthesize',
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
                  TextButton.icon(
                    onPressed: () => LlmSettingsScreen.open(context),
                    icon: const Icon(Icons.tune_rounded, size: 18),
                    label: const Text('Models & prompts'),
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
    required this.onTapPaper,
  });

  final int index;
  final AreaSynthesisQuestion question;
  final AreaSynthesisAnswer? answer;
  final Map<String, IncludedPaperItem> paperById;
  final ValueChanged<String> onTapPaper;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final currentAnswer = answer;

    return Card(
      clipBehavior: Clip.antiAlias,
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
                  color: skimColors.elevatedBg.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: skimColors.border),
                ),
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.hourglass_empty_rounded,
                      size: 18,
                      color: skimColors.subtleText,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Not synthesized yet. Click "Synthesize" to generate an answer from your included papers.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: skimColors.subtleText,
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
    required this.onTapPaper,
  });

  final AreaSynthesisAnswer answer;
  final Map<String, IncludedPaperItem> paperById;
  final ValueChanged<String> onTapPaper;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final updatedAt =
        DateFormat.yMMMd().add_Hm().format(answer.generatedAt.toLocal());
    final modelUsed = answer.modelUsed?.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            _TelemetryPill(
              icon: Icons.layers_outlined,
              label: 'P1 ${answer.seedCount} · P2 ${answer.priority2Count}',
              accentColor: scheme.primary,
            ),
            if (modelUsed != null && modelUsed.isNotEmpty)
              _TelemetryPill(
                icon: Icons.auto_awesome_outlined,
                label: modelUsed,
                accentColor: skimColors.frontier,
              ),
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
