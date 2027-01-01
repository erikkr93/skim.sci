import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/llm_defaults.dart';
import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../utils/area_pdf_report.dart';
import '../utils/pdf_dossier_delivery.dart';
import '../widgets/area_grounded_chat_pane.dart';
import '../widgets/area_questions_dialog.dart';
import '../widgets/pdf_export_options_dialog.dart';
import '../widgets/status_badges.dart';
import '../widgets/synthesis_options_dialog.dart';

const List<String> _kStarterPrompts = <String>[
  'What are the biggest breakthroughs across our Core Anchor papers?',
  'Where do our papers agree or contradict each other?',
  'What high-impact experiment or question should we explore next?',
];

const Duration _kFreshHighlightWindow = Duration(minutes: 5);

/// Matches `[uuid]` or comma/semicolon-separated `[uuid1, uuid2]` lists.
final RegExp kInlineCitationBracketRegex = RegExp(
  r'\[(\s*[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
  r'(?:\s*[,;]\s*[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})*\s*)\]',
);

/// Token emitted by [parseInlineCitations] when scanning Markdown prose.
sealed class InlineCitationToken {
  const InlineCitationToken();
}

/// Plain text segment between inline citation chips.
class InlineTextToken extends InlineCitationToken {
  const InlineTextToken(this.text);
  final String text;
}

/// Interactive citation chip derived from an inline `[work_uuid]` token.
class InlineCitationChipToken extends InlineCitationToken {
  const InlineCitationChipToken({
    required this.workId,
    required this.label,
    required this.isKnownPaper,
    this.tier,
  });

  final String workId;
  final String label;
  final bool isKnownPaper;
  final CorpusTier? tier;
}

/// Pure tokenizer converting inline `[work_uuid]` and comma/semicolon-separated
/// `[uuid1, uuid2]` references into structured text and citation chip tokens.
///
/// Recognized UUIDs render as `[FirstAuthor et al., Year · T1/T2]`, while
/// unrecognized UUIDs gracefully fall back to a short `Ref <8chars>` chip.
List<InlineCitationToken> parseInlineCitations(
  String text,
  Map<String, IncludedPaperItem> paperById,
) {
  if (text.isEmpty) return const <InlineCitationToken>[];

  final lowerLookup = <String, IncludedPaperItem>{
    for (final entry in paperById.entries)
      entry.key.trim().toLowerCase(): entry.value,
  };

  final tokens = <InlineCitationToken>[];
  var lastEnd = 0;

  for (final match in kInlineCitationBracketRegex.allMatches(text)) {
    if (match.start > lastEnd) {
      tokens.add(InlineTextToken(text.substring(lastEnd, match.start)));
    }
    final inner = match.group(1) ?? '';
    final rawIds = inner
        .split(RegExp(r'\s*[,;]\s*'))
        .map((String s) => s.trim())
        .where((String s) => s.isNotEmpty)
        .toList();
    for (var i = 0; i < rawIds.length; i++) {
      if (i > 0) {
        tokens.add(const InlineTextToken(' '));
      }
      final rawId = rawIds[i];
      final item = lowerLookup[rawId.toLowerCase()];
      if (item != null) {
        final tier = item.corpusTier;
        final work = item.work;
        final label = work != null
            ? work.shortAuthorYearLabel(tier: tier)
            : 'Paper ${rawId.substring(0, 8)} · ${tier == CorpusTier.coreAnchor ? 'T1' : 'T2'}';
        tokens.add(
          InlineCitationChipToken(
            workId: item.workId,
            label: label,
            isKnownPaper: true,
            tier: tier,
          ),
        );
      } else {
        final shortId = rawId.length > 8 ? rawId.substring(0, 8) : rawId;
        tokens.add(
          InlineCitationChipToken(
            workId: rawId,
            label: 'Ref $shortId',
            isKnownPaper: false,
          ),
        );
      }
    }
    lastEnd = match.end;
  }

  if (lastEnd < text.length) {
    tokens.add(InlineTextToken(text.substring(lastEnd)));
  }

  return tokens;
}

List<AreaSynthesisQuestion> _sortMonographSections(
  List<AreaSynthesisQuestion> allQuestions,
) {
  final active =
      allQuestions.where((AreaSynthesisQuestion q) => q.isActive).toList();
  active.sort((AreaSynthesisQuestion a, AreaSynthesisQuestion b) {
    final aCanon = kCanonicalMonographSections[a.key]?.sectionNumber ?? 999;
    final bCanon = kCanonicalMonographSections[b.key]?.sectionNumber ?? 999;
    if (aCanon != bCanon) return aCanon.compareTo(bCanon);
    final byOrder = a.displayOrder.compareTo(b.displayOrder);
    if (byOrder != 0) return byOrder;
    return a.createdAt.compareTo(b.createdAt);
  });
  return active;
}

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
  bool _isExportingPdf = false;

  Future<void> _runSynthesis({String initialTarget = 'all'}) async {
    if (_isSynthesizing) return;
    final opts = await SynthesisOptionsDialog.show(
      context,
      areaName: widget.area.name,
      initialTarget: initialTarget,
    );
    if (opts == null || !mounted) return;

    setState(() => _isSynthesizing = true);
    try {
      final response = await ref.read(skimRepositoryProvider).triggerPipeline(
            mode: 'synthesize',
            areaId: widget.area.id,
            synthesisTarget: opts.target,
            modelOverride: opts.modelOverride,
            thinkingLevel: opts.thinkingLevel,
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
      final thinkingLevel = opts.thinkingLevel?.trim();
      final modelClause = (modelOverride != null && modelOverride.isNotEmpty)
          ? ' with $modelOverride'
          : ' with your default model';
      final thinkingClause = (thinkingLevel != null && thinkingLevel.isNotEmpty)
          ? ' ($thinkingLevel)'
          : '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$targetLabel synthesis started for "${widget.area.name}"$modelClause$thinkingClause — results will appear automatically.',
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

  ScientificArea _resolveFreshArea() {
    final areas = ref.read(areasProvider).valueOrNull;
    if (areas != null) {
      for (final candidate in areas) {
        if (candidate.id == widget.area.id) {
          return candidate;
        }
      }
    }
    return widget.area;
  }

  Future<void> _exportPdfDossier() async {
    if (_isExportingPdf) return;

    final synthesisQuestions = ref
            .read(synthesisQuestionsProvider(widget.area.id))
            .valueOrNull ??
        const <AreaSynthesisQuestion>[];
    final synthesisAnswers = ref
            .read(synthesisAnswersProvider(widget.area.id))
            .valueOrNull ??
        const <String, AreaSynthesisAnswer>{};
    final includedPapers = ref
            .read(includedPapersProvider(widget.area.id))
            .valueOrNull ??
        const <IncludedPaperItem>[];
    final cachedQuestions =
        ref.read(questionsProvider(widget.area.id)).valueOrNull;
    final cachedExcluded =
        ref.read(excludedPapersProvider(widget.area.id)).valueOrNull;
    final cachedExtractionQs =
        ref.read(extractionQuestionsProvider(widget.area.id)).valueOrNull;

    final activeSynthCount = synthesisQuestions
        .where((AreaSynthesisQuestion q) => q.isActive)
        .length;
    final activeFrontierCount = cachedQuestions
        ?.where((ScientificQuestion q) => q.isActiveFrontier)
        .length;

    final opts = await PdfExportOptionsDialog.show(
      context,
      areaName: widget.area.name,
      synthesisSectionCount: activeSynthCount,
      activeQuestionCount: activeFrontierCount,
      excludedBoundaryCount: cachedExcluded?.length,
      extractionQuestionCount: cachedExtractionQs
          ?.where((AreaExtractionQuestion q) => q.isActive)
          .length,
      paperCount: includedPapers.length,
    );
    if (opts == null || !mounted) return;

    setState(() => _isExportingPdf = true);
    try {
      // Yield a frame so the dialog closes and the Exporting... spinner paints
      // on Web before synchronous vector PDF layout begins.
      await Future<void>.delayed(const Duration(milliseconds: 40));

      Future<T> safeRead<T>(Future<T> future, T fallback) async {
        try {
          return await future.timeout(const Duration(seconds: 15));
        } catch (_) {
          return fallback;
        }
      }

      final frontierFuture = opts.includeParetoAndFrontier ||
              opts.includeGenealogyAndBoundaries
          ? safeRead(
              ref.read(questionsProvider(widget.area.id).future),
              const <ScientificQuestion>[],
            )
          : Future<List<ScientificQuestion>>.value(
              const <ScientificQuestion>[],
            );
      final excludedFuture = opts.includeGenealogyAndBoundaries
          ? safeRead(
              ref.read(excludedPapersProvider(widget.area.id).future),
              const <AreaCandidate>[],
            )
          : Future<List<AreaCandidate>>.value(const <AreaCandidate>[]);
      final extractionQsFuture = opts.includeExtractionMatrix
          ? safeRead(
              ref.read(extractionQuestionsProvider(widget.area.id).future),
              const <AreaExtractionQuestion>[],
            )
          : Future<List<AreaExtractionQuestion>>.value(
              const <AreaExtractionQuestion>[],
            );
      final extractionAnsFuture = opts.includeExtractionMatrix
          ? safeRead(
              ref.read(paperQuestionAnswersProvider(widget.area.id).future),
              const <PaperQuestionAnswer>[],
            )
          : Future<List<PaperQuestionAnswer>>.value(
              const <PaperQuestionAnswer>[],
            );

      final results = await Future.wait<Object>(<Future<Object>>[
        frontierFuture,
        excludedFuture,
        extractionQsFuture,
        extractionAnsFuture,
      ]);
      final frontierQuestions = results[0] as List<ScientificQuestion>;
      final excludedBoundaries = results[1] as List<AreaCandidate>;
      final extractionQuestions = results[2] as List<AreaExtractionQuestion>;
      final paperQuestionAnswers = results[3] as List<PaperQuestionAnswer>;

      final latestArea = _resolveFreshArea();
      final pdfBytes = await buildAreaPdfReport(
        area: latestArea,
        options: opts,
        synthesisQuestions: synthesisQuestions,
        synthesisAnswers: synthesisAnswers,
        frontierQuestions: frontierQuestions,
        includedPapers: includedPapers,
        excludedBoundaries: excludedBoundaries,
        extractionQuestions: extractionQuestions,
        paperQuestionAnswers: paperQuestionAnswers,
      );
      final filename = buildAreaDossierFilename(latestArea.name);

      final statusMsg = await deliverPdfDossier(
        bytes: pdfBytes,
        filename: filename,
        action: opts.action,
        pageFormat: opts.pageFormat.pdfPageFormat,
      );
      if (mounted && statusMsg.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(statusMsg)),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not export PDF dossier: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _isExportingPdf = false);
      }
    }
  }

  Future<void> _copyAllBrief(
    List<AreaSynthesisQuestion> activeQuestions,
    Map<String, AreaSynthesisAnswer> answersMap,
    Map<String, IncludedPaperItem> paperById,
  ) async {
    final buffer = StringBuffer()
      ..writeln('# ${widget.area.name} — Area Decomposition Brief')
      ..writeln()
      ..writeln(
        '_Exported ${DateFormat.yMMMd().add_Hm().format(DateTime.now())}_',
      );
    var count = 0;
    var customIndex = 0;
    for (final question in activeQuestions) {
      final answer = answersMap[question.id];
      if (answer == null || answer.answerMarkdown.trim().isEmpty) continue;
      count += 1;
      final canon = kCanonicalMonographSections[question.key];
      final badge = canon != null ? '§${canon.sectionNumber}' : 'C${++customIndex}';
      final heading = canon?.shortTitle ?? question.questionText.trim();
      final modelUsed = answer.modelUsed?.trim();
      final metaParts = <String>[
        'Tier 1 Core Anchors: ${answer.seedCount} · Tier 2 Bridging: ${answer.priority2Count}',
        if (modelUsed != null && modelUsed.isNotEmpty) modelUsed,
        'Updated ${DateFormat.yMMMd().add_Hm().format(answer.generatedAt.toLocal())}',
      ];
      buffer
        ..writeln()
        ..writeln('## $badge $heading')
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
          'Copied $count monograph ${count == 1 ? 'section' : 'sections'} as Markdown.',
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
    final areasList = ref.watch(areasProvider).valueOrNull;
    ScientificArea freshArea = widget.area;
    if (areasList != null) {
      for (final candidate in areasList) {
        if (candidate.id == widget.area.id) {
          freshArea = candidate;
          break;
        }
      }
    }
    final questionsAsync =
        ref.watch(synthesisQuestionsProvider(widget.area.id));
    final answersAsync = ref.watch(synthesisAnswersProvider(widget.area.id));
    final papersAsync = ref.watch(includedPapersProvider(widget.area.id));
    final excludedAsync = ref.watch(excludedPapersProvider(widget.area.id));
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

    final includedPapers =
        papersAsync.valueOrNull ?? const <IncludedPaperItem>[];
    final tier1Count =
        includedPapers.where((IncludedPaperItem p) => p.isPriority1).length;
    final tier2Count = includedPapers.length - tier1Count;
    final excludedCount = excludedAsync.valueOrNull?.length;
    final paperById = <String, IncludedPaperItem>{
      for (final item in includedPapers) item.workId: item,
    };
    final newlyAnalyzedCount =
        freshArea.countAnalysesSinceLastSynthesis(includedPapers);
    final answersMap =
        answersAsync.valueOrNull ?? const <String, AreaSynthesisAnswer>{};
    final activeQuestionsList = _sortMonographSections(
      questionsAsync.valueOrNull ?? const <AreaSynthesisQuestion>[],
    );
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
                  Text(
                    'Area Decomposition',
                    style: theme.textTheme.titleMedium,
                  ),
                  Text(
                    isInsightsSynthRunning
                        ? 'Synthesis running — new sections appear automatically'
                        : 'On-demand 4-part monograph & custom questions',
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
                  OutlinedButton.icon(
                    onPressed: _isExportingPdf ? null : _exportPdfDossier,
                    icon: _isExportingPdf
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.picture_as_pdf_outlined, size: 17),
                    label: Text(
                      _isExportingPdf ? 'Exporting...' : 'Export PDF Dossier',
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
              final orderedQuestions = _sortMonographSections(allQuestions);
              final canonicalQuestions = orderedQuestions
                  .where(
                    (AreaSynthesisQuestion q) =>
                        kCanonicalMonographSections.containsKey(q.key),
                  )
                  .toList();
              final customQuestions = orderedQuestions
                  .where(
                    (AreaSynthesisQuestion q) =>
                        !kCanonicalMonographSections.containsKey(q.key),
                  )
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
                    _AreaDefinitionScopeCard(
                      area: freshArea,
                      tier1Count: tier1Count,
                      tier2Count: tier2Count,
                      negativeBoundaryCount: excludedCount,
                    ),
                    const SizedBox(height: 12),
                    if (newlyAnalyzedCount > 0) ...<Widget>[
                      _ReadinessWatermarkBanner(
                        newlyAnalyzedCount: newlyAnalyzedCount,
                        isRunning: isSynthBusy,
                        onTapUpdate: () => _runSynthesis(initialTarget: 'all'),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (answersAsync.hasError) ...<Widget>[
                      InlineErrorBanner(
                        message:
                            'Could not load synthesis answers: ${answersAsync.error}',
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (orderedQuestions.isEmpty)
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
                    else ...<Widget>[
                      if (canonicalQuestions.isNotEmpty) ...<Widget>[
                        _SectionGroupHeader(
                          label: 'CANONICAL AREA DECOMPOSITION',
                          countLabel: '${canonicalQuestions.length} sections',
                        ),
                        const SizedBox(height: 8),
                        for (final q in canonicalQuestions) ...<Widget>[
                          _SynthesisQuestionCard(
                            badgeLabel:
                                '§${kCanonicalMonographSections[q.key]!.sectionNumber}',
                            displayTitle:
                                kCanonicalMonographSections[q.key]!.shortTitle,
                            isCanonical: true,
                            question: q,
                            answer: answersMap[q.id],
                            paperById: paperById,
                            isSynthesizing: isInsightsSynthRunning,
                            onTapPaper: _openPaper,
                          ),
                          const SizedBox(height: 12),
                        ],
                      ],
                      if (customQuestions.isNotEmpty) ...<Widget>[
                        if (canonicalQuestions.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 4),
                          _SectionGroupHeader(
                            label: 'CUSTOM SYNTHESIS QUESTIONS',
                            countLabel:
                                '${customQuestions.length} ${customQuestions.length == 1 ? 'query' : 'queries'}',
                          ),
                          const SizedBox(height: 8),
                        ],
                        for (var i = 0; i < customQuestions.length; i++) ...<Widget>[
                          _SynthesisQuestionCard(
                            badgeLabel: canonicalQuestions.isNotEmpty
                                ? 'C${i + 1}'
                                : '${i + 1}',
                            displayTitle: customQuestions[i].questionText,
                            isCanonical: false,
                            question: customQuestions[i],
                            answer: answersMap[customQuestions[i].id],
                            paperById: paperById,
                            isSynthesizing: isInsightsSynthRunning,
                            onTapPaper: _openPaper,
                          ),
                          const SizedBox(height: 12),
                        ],
                      ],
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

class _AreaDefinitionScopeCard extends StatelessWidget {
  const _AreaDefinitionScopeCard({
    required this.area,
    required this.tier1Count,
    required this.tier2Count,
    this.negativeBoundaryCount,
  });

  final ScientificArea area;
  final int tier1Count;
  final int tier2Count;
  final int? negativeBoundaryCount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final horizon = area.questionHorizon;
    final description = area.description.trim();
    final keywords = area.keywords;
    final excludeTerms = area.excludeTerms;
    final constraints = area.frontierConstraints;
    final categories = <String>[
      ...area.arxivCategories,
      ...area.biorxivCategories,
    ];
    final nbText = negativeBoundaryCount != null
        ? 'Negative Boundary: $negativeBoundaryCount'
        : 'Negative Boundary: —';

    return Card(
      color: skimColors.cardBg,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: skimColors.border),
      ),
      child: Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          leading: Icon(
            Icons.tune_rounded,
            size: 18,
            color: scheme.primary,
          ),
          title: Text(
            'Area Definition & Scope',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          subtitle: Text(
            'Tier 1: $tier1Count · Tier 2: $tier2Count · $nbText · ${horizon.label}',
            style: theme.textTheme.labelSmall?.copyWith(
              fontFamily: SkimTheme.monoFontFamily,
              color: skimColors.subtleText,
              fontFeatures: const <FontFeature>[
                FontFeature.tabularFigures(),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          children: <Widget>[
            Divider(height: 1, color: skimColors.border),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                description.isNotEmpty
                    ? description
                    : 'No area description provided yet.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: description.isNotEmpty
                      ? scheme.onSurface
                      : skimColors.subtleText,
                  height: 1.45,
                ),
              ),
            ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
                  StatusPill(
                    label: 'Tier 1 · Core Anchors: $tier1Count',
                    color: skimColors.defer,
                    icon: Icons.star_rounded,
                    compact: true,
                    tabularFigures: true,
                  ),
                  StatusPill(
                    label: 'Tier 2 · Bridging: $tier2Count',
                    color: skimColors.info,
                    icon: Icons.alt_route_rounded,
                    compact: true,
                    tabularFigures: true,
                  ),
                  StatusPill(
                    label: nbText,
                    color: skimColors.exclude,
                    icon: Icons.block_rounded,
                    compact: true,
                    tabularFigures: true,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Horizon: ${horizon.label} — ${horizon.subtitle}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: skimColors.subtleText,
                ),
              ),
            ),
            if (keywords.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              _ScopeChipGroup(
                label: 'KEYWORDS',
                values: keywords,
                color: scheme.primary,
              ),
            ],
            if (excludeTerms.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              _ScopeChipGroup(
                label: 'EXCLUDE TERMS',
                values: excludeTerms,
                color: skimColors.exclude,
              ),
            ],
            if (constraints.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              _ScopeChipGroup(
                label: 'FRONTIER CONSTRAINTS',
                values: constraints,
                color: skimColors.frontier,
              ),
            ],
            if (categories.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              _ScopeChipGroup(
                label: 'ARXIV / BIORXIV CATEGORIES',
                values: categories,
                color: skimColors.info,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ScopeChipGroup extends StatelessWidget {
  const _ScopeChipGroup({
    required this.label,
    required this.values,
    required this.color,
  });

  final String label;
  final List<String> values;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            style: TextStyle(
              fontFamily: SkimTheme.monoFontFamily,
              fontSize: 10,
              letterSpacing: 0.8,
              fontWeight: FontWeight.w700,
              color: skimColors.subtleText,
            ),
          ),
          const SizedBox(height: 5),
          Wrap(
            spacing: 6,
            runSpacing: 5,
            children: <Widget>[
              for (final value in values)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: color.withValues(alpha: 0.30),
                    ),
                  ),
                  child: Text(
                    value,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ReadinessWatermarkBanner extends StatelessWidget {
  const _ReadinessWatermarkBanner({
    required this.newlyAnalyzedCount,
    required this.isRunning,
    required this.onTapUpdate,
  });

  final int newlyAnalyzedCount;
  final bool isRunning;
  final VoidCallback onTapUpdate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final noun = newlyAnalyzedCount == 1 ? 'paper' : 'papers';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: skimColors.defer.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: skimColors.defer.withValues(alpha: 0.42),
        ),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.update_rounded,
                size: 18,
                color: skimColors.defer,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  '+$newlyAnalyzedCount newly analyzed $noun since last synthesis · Run xhigh Update',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          FilledButton.tonalIcon(
            onPressed: isRunning ? null : onTapUpdate,
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            ),
            icon: const Icon(Icons.auto_awesome_outlined, size: 15),
            label: const Text('Run xhigh Update'),
          ),
        ],
      ),
    );
  }
}

class _SectionGroupHeader extends StatelessWidget {
  const _SectionGroupHeader({
    required this.label,
    required this.countLabel,
  });

  final String label;
  final String countLabel;

  @override
  Widget build(BuildContext context) {
    final skimColors = SkimColors.of(context);
    return Row(
      children: <Widget>[
        Text(
          label,
          style: TextStyle(
            fontFamily: SkimTheme.monoFontFamily,
            fontSize: 10.5,
            letterSpacing: 0.9,
            fontWeight: FontWeight.w700,
            color: skimColors.subtleText,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(child: Divider(height: 1, color: skimColors.border)),
        const SizedBox(width: 8),
        Text(
          countLabel,
          style: TextStyle(
            fontFamily: SkimTheme.monoFontFamily,
            fontSize: 10.5,
            color: skimColors.subtleText,
          ),
        ),
      ],
    );
  }
}

class _SynthesisQuestionCard extends StatelessWidget {
  const _SynthesisQuestionCard({
    required this.badgeLabel,
    required this.displayTitle,
    required this.isCanonical,
    required this.question,
    required this.answer,
    required this.paperById,
    required this.isSynthesizing,
    required this.onTapPaper,
  });

  final String badgeLabel;
  final String displayTitle;
  final bool isCanonical;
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
    final showFullPrompt =
        isCanonical && question.questionText.trim() != displayTitle.trim();
    final badgeAccent = isCanonical ? scheme.primary : skimColors.frontier;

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
                  constraints: const BoxConstraints(minWidth: 32),
                  height: 26,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: badgeAccent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: badgeAccent.withValues(alpha: 0.36),
                    ),
                  ),
                  child: Text(
                    badgeLabel,
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontFamily: SkimTheme.monoFontFamily,
                      color: badgeAccent,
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
                    padding: const EdgeInsets.only(top: 1),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          displayTitle,
                          style: theme.textTheme.titleMedium,
                        ),
                        if (showFullPrompt) ...<Widget>[
                          const SizedBox(height: 2),
                          Text(
                            question.questionText.trim(),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: skimColors.subtleText,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ],
                      ],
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
              child: _InlineCitationMarkdown(
                text: answer.answerMarkdown,
                paperById: paperById,
                onTapPaper: onTapPaper,
              ),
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

/// Markdown renderer that parses inline `[work_uuid]` and `[uuid1, uuid2]`
/// citations into interactive `[FirstAuthor et al., Year · T1/T2]` chips.
class _InlineCitationMarkdown extends StatelessWidget {
  const _InlineCitationMarkdown({
    required this.text,
    required this.paperById,
    required this.onTapPaper,
  });

  final String text;
  final Map<String, IncludedPaperItem> paperById;
  final ValueChanged<String> onTapPaper;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final baseStyle = (theme.textTheme.bodyMedium ?? const TextStyle())
        .copyWith(height: 1.56, color: scheme.onSurface);
    final boldStyle = baseStyle.copyWith(fontWeight: FontWeight.w700);
    final codeStyle = baseStyle.copyWith(
      fontFamily: SkimTheme.monoFontFamily,
      fontSize: (baseStyle.fontSize ?? 14) - 1,
      backgroundColor: skimColors.elevatedBg,
      color: scheme.primary,
    );

    final lines = text.split('\n');
    final children = <Widget>[];

    for (final rawLine in lines) {
      final line = rawLine.trimRight();
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        children.add(const SizedBox(height: 6));
        continue;
      }

      if (trimmed.startsWith('### ') || trimmed.startsWith('## ')) {
        final offset = trimmed.startsWith('### ') ? 4 : 3;
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 7, bottom: 2),
            child: Text(
              trimmed.substring(offset),
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        );
        continue;
      }
      if (trimmed.startsWith('# ')) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: Text(
              trimmed.substring(2),
              style: theme.textTheme.titleMedium,
            ),
          ),
        );
        continue;
      }

      if (trimmed.startsWith('- ') || trimmed.startsWith('* ')) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '•  ',
                  style: boldStyle.copyWith(color: skimColors.frontier),
                ),
                Expanded(
                  child: Text.rich(
                    _buildRichLine(
                      trimmed.substring(2),
                      baseStyle,
                      boldStyle,
                      codeStyle,
                      skimColors,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        continue;
      }

      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text.rich(
            _buildRichLine(
              trimmed,
              baseStyle,
              boldStyle,
              codeStyle,
              skimColors,
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  TextSpan _buildRichLine(
    String input,
    TextStyle baseStyle,
    TextStyle boldStyle,
    TextStyle codeStyle,
    SkimColors skimColors,
  ) {
    final tokens = parseInlineCitations(input, paperById);
    final spans = <InlineSpan>[];

    for (final token in tokens) {
      switch (token) {
        case InlineTextToken(:final text):
          spans.addAll(
            _parseFormattingSpans(text, baseStyle, boldStyle, codeStyle),
          );
        case InlineCitationChipToken():
          spans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: _InlineCitationChip(
                token: token,
                skimColors: skimColors,
                onTap: token.isKnownPaper
                    ? () => onTapPaper(token.workId)
                    : null,
              ),
            ),
          );
      }
    }

    return TextSpan(style: baseStyle, children: spans);
  }

  List<InlineSpan> _parseFormattingSpans(
    String input,
    TextStyle baseStyle,
    TextStyle boldStyle,
    TextStyle codeStyle,
  ) {
    final pattern = RegExp(r'\*\*(.+?)\*\*|`([^`]+)`');
    final spans = <InlineSpan>[];
    var lastEnd = 0;
    for (final match in pattern.allMatches(input)) {
      if (match.start > lastEnd) {
        spans.add(
          TextSpan(
            text: input.substring(lastEnd, match.start),
            style: baseStyle,
          ),
        );
      }
      final boldText = match.group(1);
      final codeText = match.group(2);
      if (boldText != null) {
        spans.add(TextSpan(text: boldText, style: boldStyle));
      } else if (codeText != null) {
        spans.add(TextSpan(text: codeText, style: codeStyle));
      }
      lastEnd = match.end;
    }
    if (lastEnd < input.length) {
      spans.add(TextSpan(text: input.substring(lastEnd), style: baseStyle));
    }
    return spans;
  }
}

class _InlineCitationChip extends StatelessWidget {
  const _InlineCitationChip({
    required this.token,
    required this.skimColors,
    this.onTap,
  });

  final InlineCitationChipToken token;
  final SkimColors skimColors;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final accent = switch (token.tier) {
      CorpusTier.coreAnchor => skimColors.defer,
      CorpusTier.peripheralBridging => skimColors.info,
      CorpusTier.negativeBoundary => skimColors.exclude,
      null => skimColors.neutral,
    };

    final chip = Container(
      margin: const EdgeInsets.symmetric(horizontal: 1.5, vertical: 0.5),
      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: token.isKnownPaper ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: accent.withValues(alpha: token.isKnownPaper ? 0.42 : 0.22),
          width: 0.8,
        ),
      ),
      child: Text(
        token.label,
        style: TextStyle(
          fontFamily: SkimTheme.monoFontFamily,
          fontSize: 10.5,
          fontWeight: token.isKnownPaper ? FontWeight.w700 : FontWeight.w500,
          color: token.isKnownPaper ? accent : skimColors.subtleText,
          height: 1.15,
        ),
      ),
    );

    if (onTap == null) {
      return Tooltip(
        message: 'Unresolved reference (${token.workId})',
        child: chip,
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 0.5),
      child: Tooltip(
        message: 'Open paper: ${token.label}',
        child: InkWell(
          borderRadius: BorderRadius.circular(5),
          onTap: onTap,
          child: chip,
        ),
      ),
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
