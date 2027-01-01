import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/area_grounded_chat_pane.dart';
import '../widgets/area_pareto_frontier_chart.dart';
import '../widgets/frontier_horizon_sheet.dart';
import '../widgets/question_genealogy_view.dart';
import '../widgets/status_badges.dart';
import '../widgets/synthesis_options_dialog.dart';

const int kActivePortfolioHardCap = 20;

const List<String> _kFrontierStarterPrompts = <String>[
  'Which open frontier questions have the highest momentum and why?',
  'Where do our Core Anchors (Tier 1) and Peripheral / Partial (Tier 2) papers disagree on an open problem?',
  'Propose a concrete next study to address our top unresolved question.',
];

const Duration _kFreshHighlightWindow = Duration(minutes: 5);

enum _FrontierViewMode {
  pareto('pareto', 'Pareto Map', Icons.scatter_plot_outlined),
  list('list', 'Frontier List', Icons.format_list_bulleted_rounded),
  genealogy('genealogy', 'Genealogy DAG', Icons.account_tree_outlined);

  const _FrontierViewMode(this.value, this.label, this.icon);
  final String value;
  final String label;
  final IconData icon;
}

enum _FrontierFilter {
  activeFrontier('active_frontier', 'Active Frontier'),
  all('all', 'All'),
  resolved('resolved', 'Resolved'),
  history('history', 'Merged / Split History'),
  dismissed('dismissed', 'Dismissed Boundaries');

  const _FrontierFilter(this.value, this.label);
  final String value;
  final String label;

  bool matches(QuestionStatus status) {
    return switch (this) {
      _FrontierFilter.activeFrontier => status.isActiveFrontier,
      _FrontierFilter.all => true,
      _FrontierFilter.resolved => status == QuestionStatus.resolved,
      _FrontierFilter.history =>
        status == QuestionStatus.merged ||
            status == QuestionStatus.split ||
            status == QuestionStatus.archived,
      _FrontierFilter.dismissed => status == QuestionStatus.dismissed,
    };
  }
}

/// Returns [evidence] sorted in retrograde-anchored scientific chronology:
/// ascending by `workPublishedAt` (falling back to `createdAt` when unknown).
List<QuestionEvidenceItem> sortRetrogradeEvidence(
  List<QuestionEvidenceItem> evidence,
) {
  final copy = List<QuestionEvidenceItem>.from(evidence);
  copy.sort((QuestionEvidenceItem a, QuestionEvidenceItem b) {
    final aDate = (a.workPublishedAt ?? a.createdAt).toUtc();
    final bDate = (b.workPublishedAt ?? b.createdAt).toUtc();
    final byPub = aDate.compareTo(bDate);
    if (byPub != 0) return byPub;
    return a.createdAt.toUtc().compareTo(b.createdAt.toUtc());
  });
  return copy;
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
  return DateFormat.yMMMd().format(timestamp.toLocal());
}

String _frontierTargetLabel(String target) {
  return switch (target) {
    'insights' => 'Insights',
    'frontier' => 'Frontier questions',
    _ => 'Insights & Frontier',
  };
}

String _derivePromotedQuestionTitle(String content) {
  final cleaned = content
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'^[#>*\-\s]+'), '')
      .trim();
  if (cleaned.isEmpty) return '';
  final questionMatch = RegExp(r'([^.!?\n]{12,200}\?)').firstMatch(cleaned);
  if (questionMatch != null) {
    return questionMatch.group(1)!.trim();
  }
  if (cleaned.length <= 160) return cleaned;
  return '${cleaned.substring(0, 157).trim()}...';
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

  _FrontierViewMode _viewMode = _FrontierViewMode.list;
  _FrontierFilter _selectedFilter = _FrontierFilter.activeFrontier;
  String _searchQuery = '';
  String? _focusedQuestionId;
  bool _isSynthesizing = false;
  String? _draftPrompt;
  int _draftRevision = 0;

  @override
  void dispose() {
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  ScientificArea _resolveCurrentArea() {
    final areas =
        ref.read(areasProvider).valueOrNull ?? const <ScientificArea>[];
    for (final a in areas) {
      if (a.id == widget.area.id) return a;
    }
    return widget.area;
  }

  void _resetFilters() {
    _searchController.clear();
    setState(() {
      _searchQuery = '';
      _selectedFilter = _FrontierFilter.activeFrontier;
    });
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _seedChat(String prompt) {
    final isWide = MediaQuery.sizeOf(context).width >= 960;
    setState(() {
      _draftPrompt = prompt;
      _draftRevision += 1;
    });
    if (!isWide) {
      _tabController.animateTo(1);
    }
  }

  Future<void> _runFrontierSynthesis() async {
    if (_isSynthesizing) return;
    final area = _resolveCurrentArea();
    final opts = await SynthesisOptionsDialog.show(
      context,
      areaName: area.name,
      initialTarget: 'frontier',
    );
    if (opts == null || !mounted) return;

    setState(() => _isSynthesizing = true);
    try {
      final response = await ref.read(skimRepositoryProvider).triggerPipeline(
            mode: 'synthesize',
            areaId: area.id,
            synthesisTarget: opts.target,
            modelOverride: opts.modelOverride,
            thinkingLevel: opts.thinkingLevel,
          );
      final targetLabel = _frontierTargetLabel(opts.target);
      ref.read(pipelineActivityProvider.notifier).recordLaunch(
            areaId: area.id,
            areaName: area.name,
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
      final thinkingClause = (opts.thinkingLevel != null &&
              opts.thinkingLevel!.trim().isNotEmpty)
          ? ' (${opts.thinkingLevel!.trim()})'
          : '';
      _showSnack(
        '$targetLabel synthesis started for "${area.name}"$modelClause$thinkingClause — results will appear automatically.',
      );
    } catch (e) {
      _showSnack('Could not trigger synthesis: $e');
    } finally {
      if (mounted) {
        setState(() => _isSynthesizing = false);
      }
    }
  }

  Future<void> _openHorizonSheet(
    ScientificArea currentArea,
    List<ScientificQuestion> allQuestions,
  ) async {
    final dismissed = allQuestions
        .where(
          (ScientificQuestion q) => q.status == QuestionStatus.dismissed,
        )
        .toList();
    final saved = await FrontierHorizonSheet.show(
      context,
      area: currentArea,
      dismissedQuestions: dismissed,
      onSave: ({
        required QuestionHorizon horizon,
        required List<String> frontierConstraints,
      }) async {
        await ref.read(skimRepositoryProvider).updateAreaFrontierConfig(
              area: currentArea,
              horizon: horizon,
              frontierConstraints: frontierConstraints,
            );
        ref.invalidate(areasProvider);
      },
      onDiscussBoundary: (ScientificQuestion q) {
        _seedChat(
          'Revisit the dismissed negative boundary question "${q.questionText}" (reason: ${q.boundaryReason ?? 'out of scope'}). Should it stay excluded?',
        );
      },
    );
    if (saved == true) {
      _showSnack('Updated Question Horizon & boundary rules.');
    }
  }

  void _openPaper(String workId) {
    ref.read(selectedPaperWorkIdProvider.notifier).state = workId;
    ref.read(activeTabIndexProvider.notifier).state = 1;
  }

  void _askInChat(ScientificQuestion question) {
    _seedChat(
      'Regarding the frontier question "${question.questionText}": what evidence do our papers provide, and what concrete study or experiment could address it?',
    );
  }

  void _seedBridgeChat(ScientificQuestion a, ScientificQuestion b) {
    _seedChat(
      'Synthesize a de-risked T1 × T2 Pareto Bridge combining:\n'
      '1) "${a.questionText}" (I${formatParetoScore(a.impactScore)}/F${formatParetoScore(a.feasibilityScore)})\n'
      '2) "${b.questionText}" (I${formatParetoScore(b.impactScore)}/F${formatParetoScore(b.feasibilityScore)})\n'
      'Please provide: t1_chassis, t2_intrusion, dropped_leap, the bridged question text, a falsifiable first_wedge, and Impact/Feasibility scores (1–5, 0.5 steps).',
    );
  }

  void _inspectQuestionInList(ScientificQuestion question) {
    setState(() {
      _viewMode = _FrontierViewMode.list;
      _focusedQuestionId = question.id;
      if (!_selectedFilter.matches(question.status)) {
        _selectedFilter = question.isActiveFrontier
            ? _FrontierFilter.activeFrontier
            : _FrontierFilter.all;
      }
    });
  }

  Future<void> _saveBridgeQuestion({
    required ScientificQuestion parentA,
    required ScientificQuestion parentB,
    required String questionText,
    required String t1Chassis,
    required String t2Intrusion,
    required String droppedLeap,
    required String firstWedge,
    required double impactScore,
    required double feasibilityScore,
    String? unlockSummary,
    String? rationale,
  }) async {
    final cited = <String>{
      for (final e in parentA.evidence) e.workId,
      for (final e in parentB.evidence) e.workId,
    }.toList();
    final created =
        await ref.read(skimRepositoryProvider).createBridgeOrPromotedQuestion(
              areaId: widget.area.id,
              questionText: questionText,
              rationale: rationale ??
                  'Bridged from "${parentA.questionText}" and "${parentB.questionText}".',
              archetype: QuestionArchetype.paretoBridge,
              tierProfile: QuestionTierProfile.t1T2Bridge,
              impactScore: impactScore,
              feasibilityScore: feasibilityScore,
              unlockSummary: unlockSummary,
              firstWedge: firstWedge.isEmpty ? null : firstWedge,
              bridgeRecipe: BridgeRecipe(
                t1Chassis: t1Chassis,
                t2Intrusion: t2Intrusion,
                droppedLeap: droppedLeap,
              ),
              parentQuestionIds: <String>[parentA.id, parentB.id],
              parentRelationType: LineageRelationType.bridgedInto,
              citedWorkIds: cited,
            );
    ref.invalidate(questionsProvider(widget.area.id));
    if (mounted) {
      setState(() => _focusedQuestionId = created.id);
      _showSnack('Created T1 × T2 Pareto bridge question.');
    }
  }

  Future<void> _updateQuestionScores(
    ScientificQuestion question,
    double impactScore,
    double feasibilityScore,
  ) async {
    try {
      await ref.read(skimRepositoryProvider).updateQuestionScores(
            questionId: question.id,
            areaId: widget.area.id,
            impactScore: impactScore,
            feasibilityScore: feasibilityScore,
          );
      ref.invalidate(questionsProvider(widget.area.id));
      _showSnack(
        'Updated scores to Impact ${formatParetoScore(impactScore)}/5, '
        'Feasibility ${formatParetoScore(feasibilityScore)}/5.',
      );
    } catch (e) {
      _showSnack('Could not update scores: $e');
    }
  }

  Future<void> _adjustScores(ScientificQuestion question) async {
    final result = await showAdjustParetoScoresDialog(
      context,
      question: question,
    );
    if (result == null || !mounted) return;
    await _updateQuestionScores(
      question,
      result.impactScore,
      result.feasibilityScore,
    );
  }

  Future<void> _togglePin(ScientificQuestion question) async {
    try {
      await ref.read(skimRepositoryProvider).toggleQuestionPin(
            question.id,
            areaId: widget.area.id,
            isPinned: !question.isPinned,
          );
      ref.invalidate(questionsProvider(widget.area.id));
      _showSnack(
        !question.isPinned
            ? 'Pinned question as a priority frontier anchor.'
            : 'Unpinned question.',
      );
    } catch (e) {
      _showSnack('Could not update pin state: $e');
    }
  }

  Future<void> _editNote(ScientificQuestion question) async {
    final controller = TextEditingController(text: question.researcherNote ?? '');
    final result = await showDialog<String?>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('Researcher Note'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: TextField(
            controller: controller,
            minLines: 3,
            maxLines: 6,
            autofocus: true,
            decoration: const InputDecoration(
              hintText:
                  'Record lab constraints, intuition, or calibration notes...',
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          if (question.researcherNote != null &&
              question.researcherNote!.trim().isNotEmpty)
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(''),
              child: const Text('Clear'),
            ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('Save note'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result == null || !mounted) return;
    try {
      await ref.read(skimRepositoryProvider).updateQuestionResearcherNote(
            question.id,
            areaId: widget.area.id,
            note: result,
          );
      ref.invalidate(questionsProvider(widget.area.id));
      _showSnack(
        result.trim().isEmpty
            ? 'Cleared researcher note.'
            : 'Saved researcher note.',
      );
    } catch (e) {
      _showSnack('Could not save note: $e');
    }
  }

  Future<void> _dismissQuestion(ScientificQuestion question) async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('Dismiss as Negative Boundary'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                question.questionText,
                style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: controller,
                minLines: 2,
                maxLines: 4,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Boundary rationale',
                  hintText:
                      'Why is this out of scope or low-value for future synthesis runs?',
                ),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('Dismiss boundary'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (reason == null || !mounted) return;
    try {
      await ref.read(skimRepositoryProvider).dismissQuestionWithBoundary(
            question.id,
            areaId: widget.area.id,
            boundaryReason: reason,
          );
      ref.invalidate(questionsProvider(widget.area.id));
      _showSnack('Question dismissed and recorded as negative boundary memory.');
    } catch (e) {
      _showSnack('Could not dismiss question: $e');
    }
  }

  Future<void> _splitQuestion(
    ScientificQuestion parent,
    Map<String, IncludedPaperItem> paperById,
  ) async {
    final c1 = TextEditingController();
    final c2 = TextEditingController();
    final evWorks = <String>{for (final e in parent.evidence) e.workId}.toList();
    final assignment = <String, int>{
      for (var i = 0; i < evWorks.length; i++) evWorks[i]: i.isEven ? 0 : 1,
    };

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => StatefulBuilder(
        builder: (BuildContext ctx, StateSetter setLocalState) {
          return AlertDialog(
            title: const Text('Split Question'),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      'Parent retires to "Split" and its evidence is partitioned across the child questions.',
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                            color: SkimColors.of(ctx).subtleText,
                          ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: c1,
                      minLines: 2,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Child question 1',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: c2,
                      minLines: 2,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Child question 2',
                      ),
                    ),
                    if (evWorks.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 14),
                      Text(
                        'Assign parent evidence works',
                        style: Theme.of(ctx).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      for (final wid in evWorks)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  paperById[wid]?.work?.shortAuthorYearLabel(
                                            tier: paperById[wid]?.corpusTier,
                                          ) ??
                                      paperById[wid]?.work?.title ??
                                      wid,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(ctx).textTheme.bodySmall,
                                ),
                              ),
                              const SizedBox(width: 8),
                              SegmentedButton<int>(
                                segments: const <ButtonSegment<int>>[
                                  ButtonSegment<int>(value: 0, label: Text('C1')),
                                  ButtonSegment<int>(value: 1, label: Text('C2')),
                                ],
                                selected: <int>{assignment[wid] ?? 0},
                                showSelectedIcon: false,
                                onSelectionChanged: (Set<int> next) {
                                  if (next.isEmpty) return;
                                  setLocalState(
                                    () => assignment[wid] = next.first,
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  if (c1.text.trim().isEmpty || c2.text.trim().isEmpty) {
                    return;
                  }
                  Navigator.of(ctx).pop(true);
                },
                child: const Text('Split question'),
              ),
            ],
          );
        },
      ),
    );
    final t1 = c1.text.trim();
    final t2 = c2.text.trim();
    c1.dispose();
    c2.dispose();
    if (confirmed != true || t1.isEmpty || t2.isEmpty || !mounted) return;

    try {
      await ref.read(skimRepositoryProvider).manualSplitQuestion(
        areaId: widget.area.id,
        parentId: parent.id,
        children: <({String text, List<String> workIds})>[
          (
            text: t1,
            workIds: <String>[
              for (final wid in evWorks)
                if ((assignment[wid] ?? 0) == 0) wid,
            ],
          ),
          (
            text: t2,
            workIds: <String>[
              for (final wid in evWorks)
                if ((assignment[wid] ?? 0) == 1) wid,
            ],
          ),
        ],
      );
      ref.invalidate(questionsProvider(widget.area.id));
      _showSnack('Split question into 2 active child questions.');
    } catch (e) {
      _showSnack('Could not split question: $e');
    }
  }

  Future<void> _mergeQuestion(
    ScientificQuestion survivor,
    List<ScientificQuestion> allQuestions,
  ) async {
    final candidates = allQuestions
        .where(
          (ScientificQuestion q) =>
              q.id != survivor.id && q.isActiveFrontier,
        )
        .toList();
    if (candidates.isEmpty) {
      _showSnack('No other active questions available to merge.');
      return;
    }

    final selectedIds = <String>{};
    final textController = TextEditingController(text: survivor.questionText);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => StatefulBuilder(
        builder: (BuildContext ctx, StateSetter setLocalState) {
          final hasPinnedConflict = survivor.isPinned &&
              candidates.any(
                (ScientificQuestion q) =>
                    selectedIds.contains(q.id) && q.isPinned,
              );
          return AlertDialog(
            title: const Text('Merge Questions into Survivor'),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520, maxHeight: 500),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    TextField(
                      controller: textController,
                      minLines: 2,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Survivor question text',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Select question(s) to absorb:',
                      style: Theme.of(ctx).textTheme.titleSmall,
                    ),
                    if (hasPinnedConflict) ...<Widget>[
                      const SizedBox(height: 6),
                      Text(
                        'Cannot merge another pinned question into a pinned survivor. Unpin one first.',
                        style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                              color: SkimColors.of(ctx).exclude,
                            ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    for (final q in candidates)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: selectedIds.contains(q.id),
                        onChanged: (bool? checked) {
                          setLocalState(() {
                            if (checked == true) {
                              selectedIds.add(q.id);
                            } else {
                              selectedIds.remove(q.id);
                            }
                          });
                        },
                        title: Text(
                          q.questionText,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(ctx).textTheme.bodySmall,
                        ),
                        subtitle: q.isPinned
                            ? Text(
                                'Pinned anchor',
                                style: Theme.of(ctx)
                                    .textTheme
                                    .labelSmall
                                    ?.copyWith(color: SkimColors.of(ctx).defer),
                              )
                            : null,
                      ),
                  ],
                ),
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: selectedIds.isEmpty || hasPinnedConflict
                    ? null
                    : () => Navigator.of(ctx).pop(true),
                child: const Text('Merge selected'),
              ),
            ],
          );
        },
      ),
    );
    final mergedText = textController.text.trim();
    textController.dispose();
    if (confirmed != true || selectedIds.isEmpty || !mounted) return;

    try {
      await ref.read(skimRepositoryProvider).manualMergeQuestions(
            areaId: widget.area.id,
            survivorId: survivor.id,
            absorbedIds: selectedIds.toList(),
            mergedText: mergedText.isEmpty ? null : mergedText,
          );
      ref.invalidate(questionsProvider(widget.area.id));
      _showSnack(
        'Merged ${selectedIds.length} question(s) into survivor.',
      );
    } catch (e) {
      _showSnack('Could not merge questions: $e');
    }
  }

  Future<void> _promoteAssistantMessage(AreaChatMessage message) async {
    final questionController = TextEditingController(
      text: _derivePromotedQuestionTitle(message.content),
    );
    final rationaleController = TextEditingController(
      text: message.content.trim(),
    );
    final unlockController = TextEditingController();
    final wedgeController = TextEditingController();
    var archetype = QuestionArchetype.foundationalGap;
    var tierProfile = QuestionTierProfile.t1Core;
    var impactScore = 4.0;
    var feasibilityScore = 3.0;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => StatefulBuilder(
        builder: (BuildContext ctx, StateSetter setLocalState) {
          final theme = Theme.of(ctx);
          final skimColors = SkimColors.of(ctx);
          return AlertDialog(
            title: const Text('Promote to Frontier Question'),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520, maxHeight: 560),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    TextField(
                      controller: questionController,
                      minLines: 2,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Frontier question',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: rationaleController,
                      minLines: 2,
                      maxLines: 4,
                      decoration: const InputDecoration(
                        labelText: 'Rationale / excerpt from chat',
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: DropdownButtonFormField<QuestionArchetype>(
                            initialValue: archetype,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Archetype',
                              isDense: true,
                            ),
                            items: <DropdownMenuItem<QuestionArchetype>>[
                              for (final a in QuestionArchetype.values)
                                DropdownMenuItem<QuestionArchetype>(
                                  value: a,
                                  child: Text(
                                    a.label,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: (QuestionArchetype? v) {
                              if (v != null) {
                                setLocalState(() => archetype = v);
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: DropdownButtonFormField<QuestionTierProfile>(
                            initialValue: tierProfile,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Tier Profile',
                              isDense: true,
                            ),
                            items: <DropdownMenuItem<QuestionTierProfile>>[
                              for (final t in QuestionTierProfile.values)
                                DropdownMenuItem<QuestionTierProfile>(
                                  value: t,
                                  child: Text(
                                    t.label,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: (QuestionTierProfile? v) {
                              if (v != null) {
                                setLocalState(() => tierProfile = v);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: unlockController,
                      decoration: const InputDecoration(
                        labelText: 'Why now / unlocks (optional)',
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: wedgeController,
                      decoration: const InputDecoration(
                        labelText: 'First wedge (optional)',
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                'Impact: ${formatParetoScore(impactScore)} / 5',
                                style: theme.textTheme.labelMedium,
                              ),
                              Slider(
                                min: 1.0,
                                max: 5.0,
                                divisions: 8,
                                value: impactScore,
                                label: formatParetoScore(impactScore),
                                onChanged: (double v) => setLocalState(
                                  () => impactScore =
                                      snapParetoHalfStep(v) ?? 3.0,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                'Feasibility: ${formatParetoScore(feasibilityScore)} / 5',
                                style: theme.textTheme.labelMedium,
                              ),
                              Slider(
                                min: 1.0,
                                max: 5.0,
                                divisions: 8,
                                value: feasibilityScore,
                                label: formatParetoScore(feasibilityScore),
                                onChanged: (double v) => setLocalState(
                                  () => feasibilityScore =
                                      snapParetoHalfStep(v) ?? 3.0,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (message.citedWorkIds.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 6),
                      Text(
                        '${message.citedWorkIds.length} cited work(s) will be linked as initial evidence.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: skimColors.subtleText,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                onPressed: () {
                  if (questionController.text.trim().isEmpty) return;
                  Navigator.of(ctx).pop(true);
                },
                icon: const Icon(Icons.add_task_rounded, size: 16),
                label: const Text('Promote question'),
              ),
            ],
          );
        },
      ),
    );

    final qText = questionController.text.trim();
    final rationale = rationaleController.text.trim();
    final unlock = unlockController.text.trim();
    final wedge = wedgeController.text.trim();
    questionController.dispose();
    rationaleController.dispose();
    unlockController.dispose();
    wedgeController.dispose();

    if (confirmed != true || qText.isEmpty || !mounted) return;
    try {
      final created =
          await ref.read(skimRepositoryProvider).createBridgeOrPromotedQuestion(
                areaId: widget.area.id,
                questionText: qText,
                rationale: rationale.isEmpty ? null : rationale,
                archetype: archetype,
                tierProfile: tierProfile,
                impactScore: impactScore,
                feasibilityScore: feasibilityScore,
                unlockSummary: unlock.isEmpty ? null : unlock,
                firstWedge: wedge.isEmpty ? null : wedge,
                parentRelationType: LineageRelationType.branchedInto,
                citedWorkIds: message.citedWorkIds,
              );
      ref.invalidate(questionsProvider(widget.area.id));
      if (mounted) {
        setState(() {
          _focusedQuestionId = created.id;
          _selectedFilter = _FrontierFilter.activeFrontier;
          _viewMode = _FrontierViewMode.list;
        });
        _showSnack('Promoted chat message to Frontier Questions.');
      }
    } catch (e) {
      _showSnack('Could not promote message: $e');
    }
  }

  bool _matchesSearch(ScientificQuestion question, String lowerQuery) {
    if (lowerQuery.isEmpty) return true;
    if (question.questionText.toLowerCase().contains(lowerQuery)) return true;
    if (question.rationale?.toLowerCase().contains(lowerQuery) ?? false) {
      return true;
    }
    if (question.unlockSummary?.toLowerCase().contains(lowerQuery) ?? false) {
      return true;
    }
    if (question.firstWedge?.toLowerCase().contains(lowerQuery) ?? false) {
      return true;
    }
    if (question.researcherNote?.toLowerCase().contains(lowerQuery) ?? false) {
      return true;
    }
    if (question.boundaryReason?.toLowerCase().contains(lowerQuery) ?? false) {
      return true;
    }
    if (question.status.label.toLowerCase().contains(lowerQuery)) return true;
    if (question.archetype?.label.toLowerCase().contains(lowerQuery) ?? false) {
      return true;
    }
    if (question.tierProfile?.label.toLowerCase().contains(lowerQuery) ??
        false) {
      return true;
    }
    for (final ev in question.evidence) {
      if (ev.findingNote.toLowerCase().contains(lowerQuery)) return true;
    }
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
    final currentArea = _resolveCurrentArea();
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
    final includedPapers =
        papersAsync.valueOrNull ?? const <IncludedPaperItem>[];
    final paperById = <String, IncludedPaperItem>{
      for (final item in includedPapers) item.workId: item,
    };
    final newAnalysesCount =
        currentArea.countAnalysesSinceLastSynthesis(includedPapers);

    final allQuestions =
        questionsAsync.valueOrNull ?? const <ScientificQuestion>[];
    final activeCount = allQuestions
        .where((ScientificQuestion q) => q.isActiveFrontier)
        .length;
    final pinnedCount = allQuestions
        .where((ScientificQuestion q) => q.isActiveFrontier && q.isPinned)
        .length;
    final isNearCap = activeCount >= 18;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          color: skimColors.cardBg,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Wrap(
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
                              : 'Pareto optimization & retrograde genealogy across T1/T2 papers',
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
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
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
                          ref.invalidate(
                            includedPapersProvider(widget.area.id),
                          );
                        },
                        icon: const Icon(Icons.refresh_rounded, size: 20),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  SegmentedButton<_FrontierViewMode>(
                    segments: <ButtonSegment<_FrontierViewMode>>[
                      for (final mode in _FrontierViewMode.values)
                        ButtonSegment<_FrontierViewMode>(
                          value: mode,
                          icon: Icon(mode.icon, size: 16),
                          label: Text(mode.label),
                        ),
                    ],
                    selected: <_FrontierViewMode>{_viewMode},
                    showSelectedIcon: false,
                    onSelectionChanged: (Set<_FrontierViewMode> next) {
                      if (next.isNotEmpty) {
                        setState(() => _viewMode = next.first);
                      }
                    },
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      StatusPill(
                        label:
                            '$activeCount / $kActivePortfolioHardCap Active · $pinnedCount Pinned',
                        color: isNearCap ? skimColors.defer : skimColors.neutral,
                        icon: isNearCap
                            ? Icons.warning_amber_rounded
                            : Icons.dashboard_outlined,
                        compact: true,
                        tabularFigures: true,
                      ),
                      ActionChip(
                        visualDensity: VisualDensity.compact,
                        avatar: Icon(
                          Icons.schedule_rounded,
                          size: 14,
                          color: scheme.primary,
                        ),
                        label: Text(
                          'Horizon: ${currentArea.questionHorizon.label}',
                        ),
                        onPressed: () =>
                            _openHorizonSheet(currentArea, allQuestions),
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                        ),
                        onPressed: () =>
                            _openHorizonSheet(currentArea, allQuestions),
                        icon: const Icon(Icons.tune_rounded, size: 15),
                        label: Text(
                          currentArea.frontierConstraints.isEmpty
                              ? 'Boundary Rules'
                              : 'Boundary Rules (${currentArea.frontierConstraints.length})',
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              if (newAnalysesCount > 0) ...<Widget>[
                const SizedBox(height: 10),
                _ReadinessWatermarkBanner(
                  newAnalysesCount: newAnalysesCount,
                  isSynthBusy: isSynthBusy,
                  onRunUpdate: _runFrontierSynthesis,
                ),
              ],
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
            data: (List<ScientificQuestion> loadedQuestions) {
              final gaugeMax = _resolveGaugeMax(loadedQuestions);
              final questionById = <String, ScientificQuestion>{
                for (final q in loadedQuestions) q.id: q,
              };

              if (_viewMode == _FrontierViewMode.pareto) {
                return AreaParetoFrontierChart(
                  questions: loadedQuestions,
                  gaugeMax: gaugeMax,
                  isSynthBusy: isSynthBusy,
                  onRunSynthesis: _runFrontierSynthesis,
                  onSelectQuestion: _inspectQuestionInList,
                  onAskInChat: _askInChat,
                  onSeedBridgeChat: _seedBridgeChat,
                  onSaveBridge: _saveBridgeQuestion,
                  onUpdateScores: _updateQuestionScores,
                );
              }

              if (_viewMode == _FrontierViewMode.genealogy) {
                return QuestionGenealogyView(
                  questions: loadedQuestions,
                  onInspectQuestion: _inspectQuestionInList,
                  onAskInChat: _askInChat,
                );
              }

              final lowerQuery = _searchQuery.trim().toLowerCase();
              final searchMatched = lowerQuery.isEmpty
                  ? loadedQuestions
                  : loadedQuestions
                      .where(
                        (ScientificQuestion q) => _matchesSearch(q, lowerQuery),
                      )
                      .toList();

              final filterCounts = <_FrontierFilter, int>{
                for (final filter in _FrontierFilter.values)
                  filter: searchMatched
                      .where(
                        (ScientificQuestion q) => filter.matches(q.status),
                      )
                      .length,
              };

              final filtered = searchMatched
                  .where(
                    (ScientificQuestion q) => _selectedFilter.matches(q.status),
                  )
                  .toList();

              final hasActiveFilter =
                  _selectedFilter != _FrontierFilter.activeFrontier ||
                      lowerQuery.isNotEmpty;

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
                              'Filter questions, unlock summaries, wedges, notes, or evidence...',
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
                          for (final filter in _FrontierFilter.values)
                            FilterChip(
                              selected: _selectedFilter == filter,
                              onSelected: (bool _) {
                                setState(() => _selectedFilter = filter);
                              },
                              label: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Text(filter.label),
                                  const SizedBox(width: 6),
                                  _ChipCountPill(
                                    count: filterCounts[filter] ?? 0,
                                    selected: _selectedFilter == filter,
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
                                    loadedQuestions.isEmpty
                                        ? (isFrontierSynthRunning
                                            ? 'Synthesizing frontier questions…'
                                            : 'No frontier questions synthesized yet')
                                        : 'No questions match your filters',
                                    style: theme.textTheme.titleMedium,
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    loadedQuestions.isEmpty
                                        ? (isFrontierSynthRunning
                                            ? 'Analyzing your Core Anchors (Tier 1) and Peripheral / Partial (Tier 2) papers. New frontier questions will appear here automatically.'
                                            : 'Frontier questions are synthesized on demand from your Core Anchors (Tier 1 · Defining) and Peripheral / Partial (Tier 2 · Bridging) papers using your selected reasoning model.')
                                        : 'Try clearing the search query or selecting a different status filter.',
                                    style:
                                        theme.textTheme.bodySmall?.copyWith(
                                      color: isFrontierSynthRunning &&
                                              loadedQuestions.isEmpty
                                          ? scheme.primary
                                          : skimColors.subtleText,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                  if (loadedQuestions.isEmpty) ...<Widget>[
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
                            key: ValueKey<String>('question_card_${question.id}'),
                            question: question,
                            gaugeMax: gaugeMax,
                            isFocused: _focusedQuestionId == question.id,
                            paperById: paperById,
                            questionById: questionById,
                            onAskInChat: () => _askInChat(question),
                            onTapPaper: _openPaper,
                            onTogglePin: () => _togglePin(question),
                            onEditNote: () => _editNote(question),
                            onAdjustScores: () => _adjustScores(question),
                            onSplit: () => _splitQuestion(question, paperById),
                            onMerge: () =>
                                _mergeQuestion(question, loadedQuestions),
                            onDismiss: () => _dismissQuestion(question),
                            onJumpToQuestion: _inspectQuestionInList,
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
          'Grounded in your living frontier questions, Pareto scores, retrograde evidence, lineage DAG, and T1/T2 papers.',
      starterPrompts: _kFrontierStarterPrompts,
      draftPrompt: _draftPrompt,
      draftRevision: _draftRevision,
      onPromoteAssistantMessage: _promoteAssistantMessage,
    );

    if (isWide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(flex: 6, child: questionsPane),
          VerticalDivider(width: 1, color: skimColors.border),
          Expanded(flex: 4, child: frontierChatPane),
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

class _ReadinessWatermarkBanner extends StatelessWidget {
  const _ReadinessWatermarkBanner({
    required this.newAnalysesCount,
    required this.isSynthBusy,
    required this.onRunUpdate,
  });

  final int newAnalysesCount;
  final bool isSynthBusy;
  final VoidCallback onRunUpdate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final noun = newAnalysesCount == 1 ? 'paper' : 'papers';

    return Container(
      key: const ValueKey<String>('readiness_watermark_banner'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: scheme.primary.withValues(alpha: 0.30),
        ),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 6,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.auto_awesome_outlined,
                size: 16,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  '+$newAnalysesCount newly analyzed $noun since last synthesis · Run xhigh Update',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          TextButton.icon(
            onPressed: isSynthBusy ? null : onRunUpdate,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              foregroundColor: skimColors.frontier,
            ),
            icon: const Icon(Icons.play_arrow_rounded, size: 16),
            label: const Text('Run xhigh Update'),
          ),
        ],
      ),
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
    final displayText =
        safeMax <= 1.0 ? score.toStringAsFixed(2) : score.toStringAsFixed(1);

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
              displayText,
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
    super.key,
    required this.question,
    required this.gaugeMax,
    required this.isFocused,
    required this.paperById,
    required this.questionById,
    required this.onAskInChat,
    required this.onTapPaper,
    required this.onTogglePin,
    required this.onEditNote,
    required this.onAdjustScores,
    required this.onSplit,
    required this.onMerge,
    required this.onDismiss,
    required this.onJumpToQuestion,
  });

  final ScientificQuestion question;
  final double gaugeMax;
  final bool isFocused;
  final Map<String, IncludedPaperItem> paperById;
  final Map<String, ScientificQuestion> questionById;
  final VoidCallback onAskInChat;
  final ValueChanged<String> onTapPaper;
  final VoidCallback onTogglePin;
  final VoidCallback onEditNote;
  final VoidCallback onAdjustScores;
  final VoidCallback onSplit;
  final VoidCallback onMerge;
  final VoidCallback onDismiss;
  final ValueChanged<ScientificQuestion> onJumpToQuestion;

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
      QuestionStatus.split => skimColors.info,
      QuestionStatus.merged => skimColors.neutral,
      QuestionStatus.dismissed => skimColors.exclude,
      QuestionStatus.archived => skimColors.neutral,
    };
  }

  Color _tierColor(QuestionTierProfile tier, SkimColors skimColors) {
    return switch (tier) {
      QuestionTierProfile.t1Core => skimColors.frontier,
      QuestionTierProfile.t1T2Bridge => skimColors.include,
      QuestionTierProfile.t2Outward => skimColors.defer,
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
        : (question.isPinned
            ? skimColors.defer
            : _statusAccent(scheme, skimColors));
    final sortedEvidence = sortRetrogradeEvidence(question.evidence);
    final hasLineage =
        question.parentEdges.isNotEmpty || question.childEdges.isNotEmpty;

    return Card(
      clipBehavior: Clip.antiAlias,
      shape: (isFresh || isFocused || question.isPinned)
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(
                color: isFocused
                    ? scheme.primary
                    : (question.isPinned
                        ? skimColors.defer.withValues(alpha: 0.65)
                        : skimColors.include.withValues(alpha: 0.48)),
                width: isFocused ? 1.6 : 1.2,
              ),
            )
          : null,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(
              color: accentColor.withValues(alpha: isFresh ? 0.9 : 0.72),
              width: 3,
            ),
          ),
        ),
        child: ExpansionTile(
          initiallyExpanded: isFocused,
          tilePadding: const EdgeInsets.fromLTRB(16, 10, 14, 10),
          childrenPadding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
          shape: const Border(),
          collapsedShape: const Border(),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  QuestionStatusBadge(status: question.status),
                  if (question.isPinned)
                    StatusPill(
                      label: 'Pinned',
                      color: skimColors.defer,
                      icon: Icons.push_pin_rounded,
                      compact: true,
                      emphasized: true,
                    ),
                  if (question.isParetoNonDominated)
                    StatusPill(
                      label: 'Pareto Hull',
                      color: scheme.primary,
                      icon: Icons.polyline_rounded,
                      compact: true,
                    ),
                  if (question.archetype != null)
                    StatusPill(
                      label: question.archetype!.label,
                      color: skimColors.info,
                      compact: true,
                    ),
                  if (question.tierProfile != null)
                    StatusPill(
                      label: question.tierProfile!.label,
                      color: _tierColor(question.tierProfile!, skimColors),
                      compact: true,
                    ),
                  if (question.impactScore != null)
                    StatusPill(
                      label: 'Impact ${formatParetoScore(question.impactScore)}/5',
                      color: scheme.secondary,
                      compact: true,
                      tabularFigures: true,
                    ),
                  if (question.feasibilityScore != null)
                    StatusPill(
                      label:
                          'Feasibility ${formatParetoScore(question.feasibilityScore)}/5',
                      color: skimColors.include,
                      compact: true,
                      tabularFigures: true,
                    ),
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
                      sortedEvidence.isNotEmpty
                          ? '${sortedEvidence.length} ${sortedEvidence.length == 1 ? 'paper' : 'papers'} · $updatedLabel'
                          : '${question.events.length} ${question.events.length == 1 ? 'event' : 'events'} · $updatedLabel',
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
              const SizedBox(height: 8),
              Text(
                question.questionText,
                style: theme.textTheme.titleMedium?.copyWith(height: 1.32),
              ),
            ],
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (question.rationale != null &&
                  question.rationale!.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                Text(
                  question.rationale!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.subtleText,
                    height: 1.42,
                  ),
                ),
              ],
              if (question.unlockSummary != null &&
                  question.unlockSummary!.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 8),
                _StructuredCallout(
                  label: 'WHY NOW / UNLOCKS',
                  text: question.unlockSummary!.trim(),
                  color: scheme.primary,
                  icon: Icons.rocket_launch_outlined,
                ),
              ],
              if (question.firstWedge != null &&
                  question.firstWedge!.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                _StructuredCallout(
                  label: 'FIRST WEDGE',
                  text: question.firstWedge!.trim(),
                  color: skimColors.include,
                  icon: Icons.science_outlined,
                ),
              ],
              if (question.bridgeRecipe != null &&
                  question.bridgeRecipe!.isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                _BridgeRecipeCallout(recipe: question.bridgeRecipe!),
              ],
              if (question.researcherNote != null &&
                  question.researcherNote!.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                _StructuredCallout(
                  label: 'RESEARCHER NOTE',
                  text: question.researcherNote!.trim(),
                  color: skimColors.defer,
                  icon: Icons.sticky_note_2_outlined,
                ),
              ],
              if (question.status == QuestionStatus.dismissed &&
                  question.boundaryReason != null &&
                  question.boundaryReason!.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                _StructuredCallout(
                  label: 'NEGATIVE BOUNDARY REASON',
                  text: question.boundaryReason!.trim(),
                  color: skimColors.exclude,
                  icon: Icons.block_rounded,
                ),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: <Widget>[
                  _ActionChipButton(
                    icon: question.isPinned
                        ? Icons.push_pin_rounded
                        : Icons.push_pin_outlined,
                    label: question.isPinned ? 'Unpin' : 'Pin',
                    color: question.isPinned ? skimColors.defer : null,
                    onPressed: onTogglePin,
                  ),
                  _ActionChipButton(
                    icon: Icons.edit_note_rounded,
                    label: 'Note',
                    onPressed: onEditNote,
                  ),
                  if (question.isActiveFrontier) ...<Widget>[
                    _ActionChipButton(
                      icon: Icons.tune_rounded,
                      label: 'Adjust Scores (±0.5)',
                      onPressed: onAdjustScores,
                    ),
                    _ActionChipButton(
                      icon: Icons.call_split_rounded,
                      label: 'Split',
                      onPressed: onSplit,
                    ),
                    _ActionChipButton(
                      icon: Icons.merge_rounded,
                      label: 'Merge',
                      onPressed: onMerge,
                    ),
                    _ActionChipButton(
                      icon: Icons.block_rounded,
                      label: 'Dismiss',
                      onPressed: onDismiss,
                    ),
                  ],
                  _ActionChipButton(
                    icon: Icons.forum_outlined,
                    label: 'Chat',
                    onPressed: onAskInChat,
                  ),
                  _ActionChipButton(
                    icon: Icons.content_copy_rounded,
                    label: 'Copy',
                    onPressed: () => _copyQuestion(context),
                  ),
                ],
              ),
            ],
          ),
          children: <Widget>[
            Divider(color: skimColors.border),
            if (hasLineage) ...<Widget>[
              const SizedBox(height: 8),
              _LineageChipsSection(
                question: question,
                questionById: questionById,
                onJumpToQuestion: onJumpToQuestion,
              ),
              const SizedBox(height: 10),
            ],
            const SizedBox(height: 8),
            if (sortedEvidence.isNotEmpty) ...<Widget>[
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'RETROGRADE EVIDENCE SPINE (BY PUBLICATION DATE)',
                  style: TextStyle(
                    fontFamily: SkimTheme.monoFontFamily,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.75,
                    color: skimColors.subtleText,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              for (var i = 0; i < sortedEvidence.length; i++)
                _EvidenceSpineItem(
                  item: sortedEvidence[i],
                  isLast: i == sortedEvidence.length - 1,
                  paperById: paperById,
                  onTapPaper: onTapPaper,
                ),
              if (question.events.isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(top: 6),
                  shape: const Border(),
                  collapsedShape: const Border(),
                  title: Text(
                    'Evolution log (${question.events.length})',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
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
            ] else if (question.events.isEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'No evidence links or evolution events recorded yet.',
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

class _StructuredCallout extends StatelessWidget {
  const _StructuredCallout({
    required this.label,
    required this.text,
    required this.color,
    required this.icon,
  });

  final String label;
  final String text;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 12.5, color: color),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontFamily: SkimTheme.monoFontFamily,
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.7,
                  color: color,
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            text,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }
}

class _BridgeRecipeCallout extends StatelessWidget {
  const _BridgeRecipeCallout({required this.recipe});

  final BridgeRecipe recipe;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: skimColors.include.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: skimColors.include.withValues(alpha: 0.30)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.merge_type_rounded,
                size: 13.5,
                color: skimColors.include,
              ),
              const SizedBox(width: 5),
              Text(
                'CHASSIS × INTRUSION BRIDGE RECIPE',
                style: TextStyle(
                  fontFamily: SkimTheme.monoFontFamily,
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.7,
                  color: skimColors.include,
                ),
              ),
            ],
          ),
          if (recipe.t1Chassis.isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              'T1 Chassis: ${recipe.t1Chassis}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface,
              ),
            ),
          ],
          if (recipe.t2Intrusion.isNotEmpty) ...<Widget>[
            const SizedBox(height: 2),
            Text(
              'T2 Intrusion: ${recipe.t2Intrusion}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface,
              ),
            ),
          ],
          if (recipe.droppedLeap.isNotEmpty) ...<Widget>[
            const SizedBox(height: 2),
            Text(
              'Dropped Leap: ${recipe.droppedLeap}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: skimColors.subtleText,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ActionChipButton extends StatelessWidget {
  const _ActionChipButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.color,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final skimColors = SkimColors.of(context);
    final effectiveColor = color ?? skimColors.subtleText;
    return TextButton.icon(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        foregroundColor: effectiveColor,
        textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
      ),
      icon: Icon(icon, size: 14),
      label: Text(label),
    );
  }
}

class _LineageChipsSection extends StatelessWidget {
  const _LineageChipsSection({
    required this.question,
    required this.questionById,
    required this.onJumpToQuestion,
  });

  final ScientificQuestion question;
  final Map<String, ScientificQuestion> questionById;
  final ValueChanged<ScientificQuestion> onJumpToQuestion;

  @override
  Widget build(BuildContext context) {
    final skimColors = SkimColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (question.parentEdges.isNotEmpty) ...<Widget>[
          Text(
            'CRYSTALLIZED FROM…',
            style: TextStyle(
              fontFamily: SkimTheme.monoFontFamily,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.7,
              color: skimColors.subtleText,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              for (final edge in question.parentEdges)
                _buildEdgeChip(
                  context,
                  edge.relationType,
                  edge.parentQuestionId,
                ),
            ],
          ),
        ],
        if (question.childEdges.isNotEmpty) ...<Widget>[
          if (question.parentEdges.isNotEmpty) const SizedBox(height: 8),
          Text(
            'SPLIT / EVOLVED INTO…',
            style: TextStyle(
              fontFamily: SkimTheme.monoFontFamily,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.7,
              color: skimColors.subtleText,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              for (final edge in question.childEdges)
                _buildEdgeChip(
                  context,
                  edge.relationType,
                  edge.childQuestionId,
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildEdgeChip(
    BuildContext context,
    LineageRelationType relationType,
    String targetId,
  ) {
    final target = questionById[targetId];
    final label = target != null
        ? '${relationType.label}: ${target.questionText}'
        : '${relationType.label}: $targetId';
    return ActionChip(
      visualDensity: VisualDensity.compact,
      avatar: const Icon(Icons.account_tree_outlined, size: 14),
      label: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 280),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      onPressed: target != null ? () => onJumpToQuestion(target) : null,
    );
  }
}

class _EvidenceSpineItem extends StatelessWidget {
  const _EvidenceSpineItem({
    required this.item,
    required this.isLast,
    required this.paperById,
    required this.onTapPaper,
  });

  final QuestionEvidenceItem item;
  final bool isLast;
  final Map<String, IncludedPaperItem> paperById;
  final ValueChanged<String> onTapPaper;

  Color _polarityColor(SkimColors skimColors) {
    return switch (item.polarity) {
      EvidencePolarity.supporting => skimColors.include,
      EvidencePolarity.complicating => skimColors.defer,
      EvidencePolarity.contradicting => skimColors.exclude,
      EvidencePolarity.neutral => skimColors.neutral,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final color = _polarityColor(skimColors);
    final pubDate = item.workPublishedAt;
    final pubLabel = pubDate != null
        ? DateFormat('MMM yyyy').format(pubDate.toLocal())
        : 'Date unknown';
    final hindsightLabel =
        DateFormat.yMMMd().format(item.updatedAt.toLocal());
    final resolvedWork = item.work ?? paperById[item.workId]?.work;
    final resolvedTier = item.corpusTier ?? paperById[item.workId]?.corpusTier;
    final paperLabel = resolvedWork?.shortAuthorYearLabel(tier: resolvedTier) ??
        resolvedWork?.title ??
        item.workId;

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            width: 24,
            child: Column(
              children: <Widget>[
                Container(
                  width: 12,
                  height: 12,
                  margin: const EdgeInsets.only(top: 4),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.2),
                    shape: BoxShape.circle,
                    border: Border.all(color: color, width: 1.4),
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
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 4 : 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Text(
                        pubLabel,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFamily: SkimTheme.monoFontFamily,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: theme.colorScheme.onSurface,
                          fontFeatures: const <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                      StatusPill(
                        label: item.evidenceRole.label,
                        color: color,
                        compact: true,
                      ),
                      if (resolvedTier != null)
                        CorpusTierBadge(
                          tier: resolvedTier,
                          compact: true,
                          useShortLabel: true,
                        ),
                      Text(
                        'note updated $hindsightLabel',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 10,
                          color: skimColors.subtleText,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    item.findingNote,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurface,
                      height: 1.38,
                    ),
                  ),
                  const SizedBox(height: 5),
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    avatar: const Icon(Icons.article_outlined, size: 13),
                    label: Text(
                      paperLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onPressed: () => onTapPaper(item.workId),
                  ),
                ],
              ),
            ),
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
      QuestionEventType.split => skimColors.info,
      QuestionEventType.merged => skimColors.neutral,
      QuestionEventType.bridged => skimColors.include,
      QuestionEventType.pinned => skimColors.defer,
      QuestionEventType.unpinned => skimColors.neutral,
      QuestionEventType.dismissed => skimColors.exclude,
      QuestionEventType.noteUpdated => skimColors.defer,
      QuestionEventType.archived => skimColors.subtleText,
    };
  }
}
