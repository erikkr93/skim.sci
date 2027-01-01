import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/skim_models.dart';
import '../theme/skim_theme.dart';
import '../utils/pareto_layout.dart';
import 'status_badges.dart';

/// Callback invoked when the user manually saves a synthesized Pareto bridge.
typedef SaveBridgeCallback = Future<void> Function({
  required ScientificQuestion parentA,
  required ScientificQuestion parentB,
  required String questionText,
  String? shortTitle,
  required String t1Chassis,
  required String t2Intrusion,
  required String droppedLeap,
  required String firstWedge,
  required double impactScore,
  required double feasibilityScore,
  String? unlockSummary,
  String? rationale,
});

/// Callback invoked when the user manually adjusts a question's Pareto scores.
typedef UpdateQuestionScoresCallback = Future<void> Function(
  ScientificQuestion question,
  double impactScore,
  double feasibilityScore,
);

/// Opens a compact dialog with 0.5 half-step sliders to adjust a question's
/// Impact and Feasibility scores.
Future<({double impactScore, double feasibilityScore})?>
    showAdjustParetoScoresDialog(
  BuildContext context, {
  required ScientificQuestion question,
}) async {
  var impactScore = snapParetoHalfStep(question.impactScore) ?? 3.0;
  var feasibilityScore = snapParetoHalfStep(question.feasibilityScore) ?? 3.0;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (BuildContext ctx) => StatefulBuilder(
      builder: (BuildContext ctx, StateSetter setLocalState) {
        final theme = Theme.of(ctx);
        final skimColors = SkimColors.of(ctx);
        return AlertDialog(
          title: const Text('Adjust Scores (±0.5)'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  question.questionText,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.subtleText,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Impact: ${formatParetoScore(impactScore)} / 5',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontFamily: SkimTheme.monoFontFamily,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Slider(
                  key: const ValueKey<String>('adjust_impact_slider'),
                  min: 1.0,
                  max: 5.0,
                  divisions: 8,
                  value: impactScore,
                  label: formatParetoScore(impactScore),
                  onChanged: (double v) => setLocalState(
                    () => impactScore = snapParetoHalfStep(v) ?? 3.0,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Feasibility: ${formatParetoScore(feasibilityScore)} / 5',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontFamily: SkimTheme.monoFontFamily,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Slider(
                  key: const ValueKey<String>('adjust_feasibility_slider'),
                  min: 1.0,
                  max: 5.0,
                  divisions: 8,
                  value: feasibilityScore,
                  label: formatParetoScore(feasibilityScore),
                  onChanged: (double v) => setLocalState(
                    () => feasibilityScore = snapParetoHalfStep(v) ?? 3.0,
                  ),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              key: const ValueKey<String>('adjust_scores_save_button'),
              onPressed: () => Navigator.of(ctx).pop(true),
              icon: const Icon(Icons.save_outlined, size: 16),
              label: const Text('Save scores'),
            ),
          ],
        );
      },
    ),
  );

  if (confirmed != true) return null;
  return (impactScore: impactScore, feasibilityScore: feasibilityScore);
}

/// Interactive Feasibility (x, 1–5) × Impact (y, 1–5) Pareto Frontier Map.
class AreaParetoFrontierChart extends StatefulWidget {
  const AreaParetoFrontierChart({
    super.key,
    required this.questions,
    required this.gaugeMax,
    this.labels,
    this.onRunSynthesis,
    this.onSelectQuestion,
    this.onAskInChat,
    this.onSeedBridgeChat,
    this.onSaveBridge,
    this.onUpdateScores,
    this.isSynthBusy = false,
    this.initialBridgeMode = false,
  });

  final List<ScientificQuestion> questions;
  final double gaugeMax;
  final CanonicalQuestionLabels? labels;
  final VoidCallback? onRunSynthesis;
  final ValueChanged<ScientificQuestion>? onSelectQuestion;
  final ValueChanged<ScientificQuestion>? onAskInChat;
  final void Function(ScientificQuestion a, ScientificQuestion b)?
      onSeedBridgeChat;
  final SaveBridgeCallback? onSaveBridge;
  final UpdateQuestionScoresCallback? onUpdateScores;
  final bool isSynthBusy;
  final bool initialBridgeMode;

  @override
  State<AreaParetoFrontierChart> createState() =>
      _AreaParetoFrontierChartState();
}

class _AreaParetoFrontierChartState extends State<AreaParetoFrontierChart> {
  static const double _domainMin = 0.6;
  static const double _domainMax = 5.4;
  static const double _padLeft = 48;
  static const double _padRight = 22;
  static const double _padTop = 20;
  static const double _padBottom = 42;

  String? _hoveredId;
  late bool _bridgeMode = widget.initialBridgeMode;
  final List<String> _bridgeSelectedIds = <String>[];

  @override
  void didUpdateWidget(covariant AreaParetoFrontierChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    final validActiveIds = <String>{
      for (final q in widget.questions)
        if (q.isActiveFrontier && q.hasParetoCoordinates) q.id,
    };
    _bridgeSelectedIds.removeWhere((String id) => !validActiveIds.contains(id));
    if (_hoveredId != null && !validActiveIds.contains(_hoveredId)) {
      _hoveredId = null;
    }
  }

  Rect _plotRectFor(Size size) {
    final width = math.max(120.0, size.width - _padLeft - _padRight);
    final height = math.max(120.0, size.height - _padTop - _padBottom);
    return Rect.fromLTWH(_padLeft, _padTop, width, height);
  }

  Offset _toCanvasOffset(double feasibility, double impact, Rect plotRect) {
    final xNorm = (feasibility - _domainMin) / (_domainMax - _domainMin);
    final yNorm = (impact - _domainMin) / (_domainMax - _domainMin);
    return Offset(
      plotRect.left + xNorm * plotRect.width,
      plotRect.bottom - yNorm * plotRect.height,
    );
  }

  Offset _nodeDataPoint(
    ScientificQuestion question,
    Map<String, ParetoOffset> offsetsById,
  ) {
    final jitter = offsetsById[question.id] ?? (dx: 0.0, dy: 0.0);
    return Offset(
      (snapParetoHalfStep(question.feasibilityScore) ?? 3.0) + jitter.dx,
      (snapParetoHalfStep(question.impactScore) ?? 3.0) + jitter.dy,
    );
  }

  double _nodeDiameter(ScientificQuestion question) {
    final safeMax = widget.gaugeMax > 0 ? widget.gaugeMax : 1.0;
    final ratio = (question.momentumScore / safeMax).clamp(0.0, 1.0);
    return 22.0 + ratio * 14.0;
  }

  bool _isBridgeNode(ScientificQuestion q) =>
      q.tierProfile == QuestionTierProfile.t1T2Bridge ||
      q.archetype == QuestionArchetype.paretoBridge;

  Color _nodeColor(ScientificQuestion q, SkimColors skimColors) {
    if (_isBridgeNode(q)) return skimColors.include;
    if (q.tierProfile == QuestionTierProfile.t2Outward) return skimColors.defer;
    return skimColors.frontier;
  }

  void _toggleBridgeMode() {
    setState(() {
      _bridgeMode = !_bridgeMode;
      _bridgeSelectedIds.clear();
    });
  }

  void _handleNodeTap(
    ScientificQuestion question,
    Map<String, ScientificQuestion> byId,
    CanonicalQuestionLabels canonicalLabels,
    ParetoFrontierEvaluation frontierEvaluation,
    bool isCompact,
  ) {
    if (_bridgeMode) {
      setState(() {
        if (_bridgeSelectedIds.contains(question.id)) {
          _bridgeSelectedIds.remove(question.id);
        } else {
          if (_bridgeSelectedIds.length >= 2) {
            _bridgeSelectedIds.removeAt(0);
          }
          _bridgeSelectedIds.add(question.id);
        }
      });
      if (_bridgeSelectedIds.length == 2) {
        final parentA = byId[_bridgeSelectedIds[0]];
        final parentB = byId[_bridgeSelectedIds[1]];
        if (parentA != null && parentB != null) {
          _openBridgeModal(parentA, parentB, canonicalLabels);
        }
      }
      return;
    }

    if (isCompact || widget.onSelectQuestion == null) {
      _openInspectionSheet(question, canonicalLabels, frontierEvaluation);
    } else {
      widget.onSelectQuestion?.call(question);
    }
  }

  Future<void> _openAdjustScores(ScientificQuestion question) async {
    final callback = widget.onUpdateScores;
    if (callback == null) return;
    final result = await showAdjustParetoScoresDialog(
      context,
      question: question,
    );
    if (result == null || !mounted) return;
    try {
      await callback(question, result.impactScore, result.feasibilityScore);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Could not update scores: $e')));
    }
  }

  Future<void> _openInspectionSheet(
    ScientificQuestion question,
    CanonicalQuestionLabels canonicalLabels,
    ParetoFrontierEvaluation frontierEvaluation,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: _InspectionCardContent(
              question: question,
              canonicalLabel: canonicalLabels.labelFor(question.id),
              isOnWeakFrontier:
                  frontierEvaluation.weakFrontierIds.contains(question.id),
              isStrictHull: frontierEvaluation.strictNonDominatedIds
                  .contains(question.id),
              gaugeMax: widget.gaugeMax,
              showActions: true,
              onAdjustScores: widget.onUpdateScores == null
                  ? null
                  : () {
                      Navigator.of(ctx).pop();
                      _openAdjustScores(question);
                    },
              onAskInChat: widget.onAskInChat == null
                  ? null
                  : () {
                      Navigator.of(ctx).pop();
                      widget.onAskInChat!(question);
                    },
              onInspectInList: widget.onSelectQuestion == null
                  ? null
                  : () {
                      Navigator.of(ctx).pop();
                      widget.onSelectQuestion!(question);
                    },
            ),
          ),
        );
      },
    );
  }

  Future<void> _openBridgeModal(
    ScientificQuestion parentA,
    ScientificQuestion parentB,
    CanonicalQuestionLabels canonicalLabels,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext ctx) {
        return _BridgeSynthesizerSheet(
          parentA: parentA,
          parentB: parentB,
          parentALabel: canonicalLabels.labelFor(parentA.id),
          parentBLabel: canonicalLabels.labelFor(parentB.id),
          onSeedBridgeChat: widget.onSeedBridgeChat == null
              ? null
              : () {
                  Navigator.of(ctx).pop();
                  widget.onSeedBridgeChat!(parentA, parentB);
                },
          onSaveBridge: widget.onSaveBridge,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final flagged = ScientificQuestion.computeParetoHullFlags(widget.questions);
    final canonicalLabels =
        widget.labels ?? assignCanonicalQuestionLabels(flagged);
    final activeQuestions = canonicalLabels.sortedActive;
    final scoredQuestions = <ScientificQuestion>[
      for (final q in activeQuestions)
        if (q.hasParetoCoordinates) q,
    ];
    final unscoredQuestions = <ScientificQuestion>[
      for (final q in activeQuestions)
        if (!q.hasParetoCoordinates) q,
    ];
    final frontierEvaluation = evaluateParetoFrontier(activeQuestions);
    final frontierIds = frontierEvaluation.weakFrontierIds;
    final frontierQuestions = <ScientificQuestion>[
      for (final q in scoredQuestions)
        if (frontierIds.contains(q.id)) q,
    ]..sort((ScientificQuestion a, ScientificQuestion b) {
        final fa = snapParetoHalfStep(a.feasibilityScore) ?? 0.0;
        final fb = snapParetoHalfStep(b.feasibilityScore) ?? 0.0;
        final byFeas = fa.compareTo(fb);
        if (byFeas != 0) return byFeas;
        final ia = snapParetoHalfStep(a.impactScore) ?? 0.0;
        final ib = snapParetoHalfStep(b.impactScore) ?? 0.0;
        final byImpact = ib.compareTo(ia);
        if (byImpact != 0) return byImpact;
        final idxA = canonicalLabels.orderIndexById[a.id] ?? 1 << 30;
        final idxB = canonicalLabels.orderIndexById[b.id] ?? 1 << 30;
        return idxA.compareTo(idxB);
      });
    final byId = <String, ScientificQuestion>{
      for (final q in flagged) q.id: q,
    };

    final bridgeA = _bridgeSelectedIds.isNotEmpty
        ? byId[_bridgeSelectedIds.first]
        : null;
    final bridgeB = _bridgeSelectedIds.length >= 2
        ? byId[_bridgeSelectedIds[1]]
        : null;
    final hoveredQuestion = _hoveredId != null ? byId[_hoveredId] : null;
    final goldRing =
        isDark ? const Color(0xFFFBBF24) : const Color(0xFFF59E0B);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                FilterChip(
                  selected: _bridgeMode,
                  onSelected: scoredQuestions.length < 2
                      ? null
                      : (bool _) => _toggleBridgeMode(),
                  avatar: Icon(
                    Icons.merge_type_rounded,
                    size: 16,
                    color: _bridgeMode ? scheme.primary : skimColors.subtleText,
                  ),
                  label: const Text('Bridge 2 Questions'),
                ),
                if (_bridgeMode)
                  Text(
                    _bridgeSelectedIds.isEmpty
                        ? 'Select 2 active nodes to synthesize a bridge'
                        : (_bridgeSelectedIds.length == 1
                            ? '1 selected — pick a second node'
                            : '2 selected'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                if (_bridgeMode && bridgeA != null && bridgeB != null)
                  FilledButton.tonalIcon(
                    onPressed: () =>
                        _openBridgeModal(bridgeA, bridgeB, canonicalLabels),
                    icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                    label: const Text('Synthesize Bridge Wedge'),
                  ),
              ],
            ),
            Wrap(
              spacing: 10,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                _LegendItem(
                  color: skimColors.frontier,
                  label: 'T1 Core',
                  isDiamond: false,
                ),
                _LegendItem(
                  color: skimColors.include,
                  label: 'T1 × T2 Bridge',
                  isDiamond: true,
                ),
                _LegendItem(
                  color: skimColors.defer,
                  label: 'T2 Outward',
                  isDiamond: false,
                ),
                _LegendRingItem(
                  color: goldRing,
                  label: 'Pinned',
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),
        Card(
          clipBehavior: Clip.antiAlias,
          child: LayoutBuilder(
            builder: (BuildContext ctx, BoxConstraints constraints) {
              final chartWidth = constraints.maxWidth;
              final isCompact = chartWidth < 600;
              final chartHeight =
                  isCompact ? 340.0 : math.min(460.0, math.max(360.0, chartWidth * 0.56));
              final canvasSize = Size(chartWidth, chartHeight);
              final plotRect = _plotRectFor(canvasSize);

              final collisionLayout = computeSharedParetoLayout(
                activeQuestions,
                labels: canonicalLabels,
              );
              final offsetsById = collisionLayout.offsetsById;
              final nodeOffsets = <String, Offset>{
                for (final q in scoredQuestions)
                  q.id: _toCanvasOffset(
                    _nodeDataPoint(q, offsetsById).dx,
                    _nodeDataPoint(q, offsetsById).dy,
                    plotRect,
                  ),
              };
              final frontierVertexOffsets = <Offset>[
                for (final pt in frontierEvaluation.frontierVertices)
                  _toCanvasOffset(pt.feasibility, pt.impact, plotRect),
              ];
              final leftExtStart = frontierEvaluation.leftAxisExtensionStart;
              final bottomExtEnd = frontierEvaluation.bottomAxisExtensionEnd;
              final leftExtensionOffset = leftExtStart != null
                  ? _toCanvasOffset(
                      leftExtStart.feasibility,
                      leftExtStart.impact,
                      plotRect,
                    )
                  : null;
              final bottomExtensionOffset = bottomExtEnd != null
                  ? _toCanvasOffset(
                      bottomExtEnd.feasibility,
                      bottomExtEnd.impact,
                      plotRect,
                    )
                  : null;
              final collidingCenterOffsets = <Offset>[
                for (final center in collisionLayout.collidingCenters)
                  _toCanvasOffset(center.feasibility, center.impact, plotRect),
              ];
              final collidingMemberSpokes = <(Offset, Offset)>[];
              for (final center in collisionLayout.collidingCenters) {
                final centerPx = _toCanvasOffset(
                  center.feasibility,
                  center.impact,
                  plotRect,
                );
                for (final q in scoredQuestions) {
                  final f = snapParetoHalfStep(q.feasibilityScore);
                  final i = snapParetoHalfStep(q.impactScore);
                  if (f == center.feasibility && i == center.impact) {
                    final memberPx = nodeOffsets[q.id];
                    if (memberPx != null) {
                      collidingMemberSpokes.add((centerPx, memberPx));
                    }
                  }
                }
              }

              // Leader lines to parent coordinates when hovering a bridge/child node.
              final leaderLines = <(Offset, Offset)>[];
              if (hoveredQuestion != null) {
                final childPos = nodeOffsets[hoveredQuestion.id];
                if (childPos != null) {
                  for (final edge in hoveredQuestion.parentEdges) {
                    final parentPos = nodeOffsets[edge.parentQuestionId];
                    if (parentPos != null) {
                      leaderLines.add((parentPos, childPos));
                    }
                  }
                }
              }

              final bridgeLine = (bridgeA != null &&
                      bridgeB != null &&
                      nodeOffsets[bridgeA.id] != null &&
                      nodeOffsets[bridgeB.id] != null)
                  ? (nodeOffsets[bridgeA.id]!, nodeOffsets[bridgeB.id]!)
                  : null;

              return SizedBox(
                width: chartWidth,
                height: chartHeight,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    CustomPaint(
                      size: canvasSize,
                      painter: _ParetoPlotPainter(
                        plotRect: plotRect,
                        domainMin: _domainMin,
                        domainMax: _domainMax,
                        frontierVertexOffsets: frontierVertexOffsets,
                        leftExtensionOffset: leftExtensionOffset,
                        bottomExtensionOffset: bottomExtensionOffset,
                        collidingCenterOffsets: collidingCenterOffsets,
                        collidingMemberSpokes: collidingMemberSpokes,
                        leaderLines: leaderLines,
                        bridgeLine: bridgeLine,
                        skimColors: skimColors,
                        scheme: scheme,
                        isDark: isDark,
                      ),
                    ),
                    // Positioned interactive nodes.
                    for (final q in scoredQuestions)
                      _buildPositionedNode(
                        question: q,
                        label: canonicalLabels.labelFor(q.id),
                        center: nodeOffsets[q.id]!,
                        isHull: frontierIds.contains(q.id),
                        isHovered: _hoveredId == q.id,
                        bridgeSelectionIndex: _bridgeSelectedIds.indexOf(q.id),
                        isCompact: isCompact,
                        byId: byId,
                        canonicalLabels: canonicalLabels,
                        frontierEvaluation: frontierEvaluation,
                        skimColors: skimColors,
                        goldRing: goldRing,
                        isDark: isDark,
                      ),
                    if (bridgeLine != null)
                      Positioned(
                        left: (bridgeLine.$1.dx + bridgeLine.$2.dx) / 2 - 28,
                        top: (bridgeLine.$1.dy + bridgeLine.$2.dy) / 2 - 12,
                        child: IgnorePointer(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: skimColors.include,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: skimColors.cardBg,
                                width: 1.5,
                              ),
                            ),
                            child: Text(
                              'Bridge',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                                color: isDark
                                    ? const Color(0xFF042430)
                                    : Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (scoredQuestions.isEmpty)
                      Positioned.fromRect(
                        rect: plotRect,
                        child: Center(
                          child: Container(
                            constraints: const BoxConstraints(maxWidth: 320),
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: skimColors.cardBg.withValues(alpha: 0.92),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: skimColors.border),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  Icons.scatter_plot_outlined,
                                  size: 30,
                                  color: scheme.primary,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  'No Pareto-scored questions yet',
                                  style: theme.textTheme.titleSmall,
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Run an xhigh Frontier synthesis to score active questions on Impact and Feasibility.',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: skimColors.subtleText,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                                if (widget.onRunSynthesis != null) ...<Widget>[
                                  const SizedBox(height: 10),
                                  FilledButton.tonalIcon(
                                    onPressed: widget.isSynthBusy
                                        ? null
                                        : widget.onRunSynthesis,
                                    icon: const Icon(
                                      Icons.auto_awesome_outlined,
                                      size: 16,
                                    ),
                                    label: const Text('Run xhigh Update'),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (hoveredQuestion != null && !isCompact)
                      _buildHoverCard(
                        question: hoveredQuestion,
                        canonicalLabel:
                            canonicalLabels.labelFor(hoveredQuestion.id),
                        isOnWeakFrontier:
                            frontierIds.contains(hoveredQuestion.id),
                        isStrictHull: frontierEvaluation.strictNonDominatedIds
                            .contains(hoveredQuestion.id),
                        nodeCenter: nodeOffsets[hoveredQuestion.id]!,
                        chartSize: canvasSize,
                        skimColors: skimColors,
                      ),
                  ],
                ),
              );
            },
          ),
        ),
        if (frontierQuestions.isNotEmpty) ...<Widget>[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                'NON-DOMINATED HULL:',
                style: TextStyle(
                  fontFamily: SkimTheme.monoFontFamily,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.7,
                  color: skimColors.subtleText,
                ),
              ),
              for (final q in frontierQuestions)
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  avatar: Icon(
                    q.isPinned ? Icons.push_pin_rounded : Icons.polyline_rounded,
                    size: 14,
                    color: q.isPinned ? goldRing : scheme.primary,
                  ),
                  label: Text(
                    '${canonicalLabels.labelFor(q.id)} · I${formatParetoScore(q.impactScore)}/F${formatParetoScore(q.feasibilityScore)}',
                    style: const TextStyle(
                      fontFamily: SkimTheme.monoFontFamily,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  tooltip: q.hasDistinctFullQuestion
                      ? '${q.displayTitle}\n${q.questionText}'
                      : q.displayTitle,
                  onPressed: () => widget.onSelectQuestion?.call(q),
                ),
            ],
          ),
        ],
        if (unscoredQuestions.isNotEmpty) ...<Widget>[
          const SizedBox(height: 16),
          Card(
            color: skimColors.elevatedBg.withValues(alpha: isDark ? 0.55 : 0.7),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            Icons.history_toggle_off_rounded,
                            size: 17,
                            color: skimColors.defer,
                          ),
                          const SizedBox(width: 7),
                          Text(
                            'Unscored Legacy Questions (${unscoredQuestions.length})',
                            style: theme.textTheme.titleSmall,
                          ),
                        ],
                      ),
                      if (widget.onRunSynthesis != null)
                        TextButton.icon(
                          onPressed: widget.isSynthBusy
                              ? null
                              : widget.onRunSynthesis,
                          icon: const Icon(
                            Icons.auto_awesome_outlined,
                            size: 15,
                          ),
                          label: const Text('Run xhigh Frontier synthesis'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'These active questions predate Pareto scoring. Run an xhigh Frontier update to map them onto the Impact × Feasibility frontier.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skimColors.subtleText,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      for (final q in unscoredQuestions)
                        ActionChip(
                          avatar: const Icon(
                            Icons.help_outline_rounded,
                            size: 14,
                          ),
                          tooltip: q.hasDistinctFullQuestion
                              ? q.questionText
                              : null,
                          label: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 320),
                            child: Text(
                              '[${canonicalLabels.labelFor(q.id)}] ${q.displayTitle}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          onPressed: () => widget.onSelectQuestion?.call(q),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPositionedNode({
    required ScientificQuestion question,
    required String label,
    required Offset center,
    required bool isHull,
    required bool isHovered,
    required int bridgeSelectionIndex,
    required bool isCompact,
    required Map<String, ScientificQuestion> byId,
    required CanonicalQuestionLabels canonicalLabels,
    required ParetoFrontierEvaluation frontierEvaluation,
    required SkimColors skimColors,
    required Color goldRing,
    required bool isDark,
  }) {
    final diameter = _nodeDiameter(question);
    final hitSize = diameter + 10;
    final color = _nodeColor(question, skimColors);
    final isDiamond = _isBridgeNode(question);
    final isBridgeSelected = bridgeSelectionIndex >= 0;

    return Positioned(
      left: center.dx - hitSize / 2,
      top: center.dy - hitSize / 2,
      width: hitSize,
      height: hitSize,
      child: MouseRegion(
        key: ValueKey<String>('pareto_node_${question.id}'),
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          if (_hoveredId != question.id) {
            setState(() => _hoveredId = question.id);
          }
        },
        onExit: (_) {
          if (_hoveredId == question.id) {
            setState(() => _hoveredId = null);
          }
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _handleNodeTap(
            question,
            byId,
            canonicalLabels,
            frontierEvaluation,
            isCompact,
          ),
          child: Center(
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: <Widget>[
                if (question.isPinned || isBridgeSelected || isHovered || isHull)
                  Transform.rotate(
                    angle: isDiamond ? math.pi / 4 : 0,
                    child: Container(
                      width: (isDiamond ? diameter * 0.86 : diameter) +
                          (isBridgeSelected ? 9 : 7),
                      height: (isDiamond ? diameter * 0.86 : diameter) +
                          (isBridgeSelected ? 9 : 7),
                      decoration: BoxDecoration(
                        shape: isDiamond ? BoxShape.rectangle : BoxShape.circle,
                        borderRadius:
                            isDiamond ? BorderRadius.circular(5) : null,
                        border: Border.all(
                          color: isBridgeSelected
                              ? skimColors.include
                              : (question.isPinned
                                  ? goldRing
                                  : (isHovered
                                      ? color
                                      : color.withValues(alpha: 0.42))),
                          width: isBridgeSelected
                              ? 2.4
                              : (question.isPinned ? 2.2 : 1.5),
                        ),
                      ),
                    ),
                  ),
                Transform.rotate(
                  angle: isDiamond ? math.pi / 4 : 0,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 120),
                    width: isDiamond ? diameter * 0.84 : diameter,
                    height: isDiamond ? diameter * 0.84 : diameter,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: isHovered ? 0.96 : 0.86),
                      shape: isDiamond ? BoxShape.rectangle : BoxShape.circle,
                      borderRadius:
                          isDiamond ? BorderRadius.circular(4) : null,
                      border: Border.all(
                        color: skimColors.cardBg,
                        width: 1.8,
                      ),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: color.withValues(
                            alpha: isHovered ? 0.42 : (isDark ? 0.25 : 0.18),
                          ),
                          blurRadius: isHovered ? 12 : 6,
                        ),
                      ],
                    ),
                  ),
                ),
                IgnorePointer(
                  child: Text(
                    isBridgeSelected ? '${bridgeSelectionIndex + 1}' : label,
                    style: TextStyle(
                      fontFamily: SkimTheme.monoFontFamily,
                      fontSize: diameter >= 30 ? 9.5 : 8.5,
                      fontWeight: FontWeight.w800,
                      color: isDark ? const Color(0xFF06101D) : Colors.white,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHoverCard({
    required ScientificQuestion question,
    required String canonicalLabel,
    required bool isOnWeakFrontier,
    required bool isStrictHull,
    required Offset nodeCenter,
    required Size chartSize,
    required SkimColors skimColors,
  }) {
    const cardWidth = 300.0;
    const estHeight = 240.0;
    final preferLeft = nodeCenter.dx + cardWidth + 24 > chartSize.width;
    final left = preferLeft
        ? math.max(12.0, nodeCenter.dx - cardWidth - 20)
        : math.min(chartSize.width - cardWidth - 12, nodeCenter.dx + 20);
    final top = (nodeCenter.dy - estHeight / 2)
        .clamp(12.0, math.max(12.0, chartSize.height - estHeight - 12))
        .toDouble();

    return Positioned(
      left: left,
      top: top,
      width: cardWidth,
      child: IgnorePointer(
        child: Material(
          key: const ValueKey<String>('pareto_hover_card'),
          color: skimColors.cardBg,
          elevation: 8,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: skimColors.glowBorder),
            ),
            child: _InspectionCardContent(
              question: question,
              canonicalLabel: canonicalLabel,
              isOnWeakFrontier: isOnWeakFrontier,
              isStrictHull: isStrictHull,
              gaugeMax: widget.gaugeMax,
              showActions: false,
            ),
          ),
        ),
      ),
    );
  }
}

class _InspectionCardContent extends StatelessWidget {
  const _InspectionCardContent({
    required this.question,
    required this.canonicalLabel,
    required this.isOnWeakFrontier,
    required this.isStrictHull,
    required this.gaugeMax,
    required this.showActions,
    this.onAdjustScores,
    this.onAskInChat,
    this.onInspectInList,
  });

  final ScientificQuestion question;
  final String canonicalLabel;
  final bool isOnWeakFrontier;
  final bool isStrictHull;
  final double gaugeMax;
  final bool showActions;
  final VoidCallback? onAdjustScores;
  final VoidCallback? onAskInChat;
  final VoidCallback? onInspectInList;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final unlock = question.unlockSummary?.trim();
    final wedge = question.firstWedge?.trim();
    final momentumFmt = gaugeMax <= 1.0
        ? question.momentumScore.toStringAsFixed(2)
        : question.momentumScore.toStringAsFixed(1);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          spacing: 5,
          runSpacing: 5,
          children: <Widget>[
            if (question.tierProfile != null)
              StatusPill(
                label: question.tierProfile!.label,
                color: switch (question.tierProfile!) {
                  QuestionTierProfile.t1Core => skimColors.frontier,
                  QuestionTierProfile.t1T2Bridge => skimColors.include,
                  QuestionTierProfile.t2Outward => skimColors.defer,
                },
                compact: true,
              ),
            if (question.archetype != null)
              StatusPill(
                label: question.archetype!.label,
                color: skimColors.info,
                compact: true,
              ),
            if (isStrictHull || isOnWeakFrontier)
              StatusPill(
                label: isStrictHull ? 'Pareto Hull' : 'Pareto Frontier',
                color: scheme.primary,
                compact: true,
              ),
            if (question.isPinned)
              StatusPill(
                label: 'Pinned',
                color: skimColors.defer,
                icon: Icons.push_pin_rounded,
                compact: true,
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '[$canonicalLabel] ${question.displayTitle}',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            height: 1.3,
          ),
          maxLines: showActions ? 4 : 2,
          overflow: TextOverflow.ellipsis,
        ),
        if (question.hasDistinctFullQuestion) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            question.questionText,
            style: theme.textTheme.bodySmall?.copyWith(
              color: skimColors.subtleText,
              height: 1.32,
            ),
            maxLines: showActions ? 10 : 3,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 4,
          children: <Widget>[
            Text(
              'Impact ${formatParetoScore(question.impactScore)}/5',
              style: theme.textTheme.labelSmall?.copyWith(
                fontFamily: SkimTheme.monoFontFamily,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            Text(
              'Feasibility ${formatParetoScore(question.feasibilityScore)}/5',
              style: theme.textTheme.labelSmall?.copyWith(
                fontFamily: SkimTheme.monoFontFamily,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            Text(
              'Momentum $momentumFmt',
              style: theme.textTheme.labelSmall?.copyWith(
                fontFamily: SkimTheme.monoFontFamily,
                color: scheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        if (unlock != null && unlock.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            'UNLOCKS: $unlock',
            style: theme.textTheme.bodySmall?.copyWith(
              color: skimColors.subtleText,
              height: 1.32,
            ),
            maxLines: showActions ? 6 : 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        if (wedge != null && wedge.isNotEmpty) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            'FIRST WEDGE: $wedge',
            style: theme.textTheme.bodySmall?.copyWith(
              color: skimColors.include,
              fontWeight: FontWeight.w500,
              height: 1.32,
            ),
            maxLines: showActions ? 6 : 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        if (showActions &&
            (onAdjustScores != null ||
                onAskInChat != null ||
                onInspectInList != null)) ...<Widget>[
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              if (onAdjustScores != null)
                FilledButton.tonalIcon(
                  key: const ValueKey<String>('pareto_adjust_scores_button'),
                  onPressed: onAdjustScores,
                  icon: const Icon(Icons.tune_rounded, size: 16),
                  label: const Text('Adjust Scores (±0.5)'),
                ),
              if (onInspectInList != null)
                FilledButton.tonalIcon(
                  onPressed: onInspectInList,
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: const Text('Inspect in list'),
                ),
              if (onAskInChat != null)
                OutlinedButton.icon(
                  onPressed: onAskInChat,
                  icon: const Icon(Icons.forum_outlined, size: 16),
                  label: const Text('Discuss in Chat'),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _BridgeSynthesizerSheet extends StatefulWidget {
  const _BridgeSynthesizerSheet({
    required this.parentA,
    required this.parentB,
    required this.parentALabel,
    required this.parentBLabel,
    this.onSeedBridgeChat,
    this.onSaveBridge,
  });

  final ScientificQuestion parentA;
  final ScientificQuestion parentB;
  final String parentALabel;
  final String parentBLabel;
  final VoidCallback? onSeedBridgeChat;
  final SaveBridgeCallback? onSaveBridge;

  @override
  State<_BridgeSynthesizerSheet> createState() =>
      _BridgeSynthesizerSheetState();
}

class _BridgeSynthesizerSheetState extends State<_BridgeSynthesizerSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _shortTitleController;
  late final TextEditingController _questionController;
  late final TextEditingController _t1ChassisController;
  late final TextEditingController _t2IntrusionController;
  late final TextEditingController _droppedLeapController;
  late final TextEditingController _firstWedgeController;
  late final TextEditingController _unlockController;
  late double _impactScore;
  late double _feasibilityScore;
  bool _isSaving = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    final a = widget.parentA;
    final b = widget.parentB;
    _shortTitleController = TextEditingController();
    _questionController = TextEditingController();
    _t1ChassisController = TextEditingController(
      text: a.tierProfile == QuestionTierProfile.t2Outward
          ? b.questionText
          : a.questionText,
    );
    _t2IntrusionController = TextEditingController(
      text: a.tierProfile == QuestionTierProfile.t2Outward
          ? a.questionText
          : b.questionText,
    );
    _droppedLeapController = TextEditingController();
    _firstWedgeController = TextEditingController();
    _unlockController = TextEditingController();
    final defaultImpact =
        ((a.impactScore ?? 3.0) + (b.impactScore ?? 3.0)) / 2.0 + 0.5;
    final defaultFeasibility =
        ((a.feasibilityScore ?? 3.0) + (b.feasibilityScore ?? 3.0)) / 2.0 + 0.5;
    _impactScore = snapParetoHalfStep(defaultImpact) ?? 3.5;
    _feasibilityScore = snapParetoHalfStep(defaultFeasibility) ?? 3.5;
  }

  @override
  void dispose() {
    _shortTitleController.dispose();
    _questionController.dispose();
    _t1ChassisController.dispose();
    _t2IntrusionController.dispose();
    _droppedLeapController.dispose();
    _firstWedgeController.dispose();
    _unlockController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSaving) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final callback = widget.onSaveBridge;
    if (callback == null) {
      Navigator.of(context).pop();
      return;
    }

    setState(() {
      _isSaving = true;
      _errorText = null;
    });
    try {
      final trimmedShort = _shortTitleController.text.trim();
      await callback(
        parentA: widget.parentA,
        parentB: widget.parentB,
        questionText: _questionController.text.trim(),
        shortTitle: trimmedShort.isEmpty ? null : trimmedShort,
        t1Chassis: _t1ChassisController.text.trim(),
        t2Intrusion: _t2IntrusionController.text.trim(),
        droppedLeap: _droppedLeapController.text.trim(),
        firstWedge: _firstWedgeController.text.trim(),
        unlockSummary: _unlockController.text.trim().isEmpty
            ? null
            : _unlockController.text.trim(),
        impactScore: _impactScore,
        feasibilityScore: _feasibilityScore,
      );
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorText = '$e');
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + bottomInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
          maxWidth: 620,
        ),
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.merge_type_rounded,
                      color: skimColors.include,
                      size: 22,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Synthesize Bridge Wedge',
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    if (widget.onSeedBridgeChat != null)
                      TextButton.icon(
                        onPressed: widget.onSeedBridgeChat,
                        icon: const Icon(Icons.forum_outlined, size: 16),
                        label: const Text('Pre-seed in Chat'),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Recombine two active frontier nodes into a de-risked T1 × T2 Pareto bridge. Both parent questions remain active.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.subtleText,
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: skimColors.elevatedBg.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: skimColors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '1. [${widget.parentALabel}] ${widget.parentA.displayTitle} (I${formatParetoScore(widget.parentA.impactScore)}/F${formatParetoScore(widget.parentA.feasibilityScore)})',
                        style: theme.textTheme.bodySmall,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '2. [${widget.parentBLabel}] ${widget.parentB.displayTitle} (I${formatParetoScore(widget.parentB.impactScore)}/F${formatParetoScore(widget.parentB.feasibilityScore)})',
                        style: theme.textTheme.bodySmall,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  key: const ValueKey<String>('bridge_short_title_input'),
                  controller: _shortTitleController,
                  decoration: const InputDecoration(
                    labelText: 'Short title (optional)',
                    hintText: 'Concise scannable label for map & card header',
                  ),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  key: const ValueKey<String>('bridge_question_input'),
                  controller: _questionController,
                  minLines: 2,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Bridged question',
                    hintText: 'Formulate the de-risked hybrid research question...',
                  ),
                  validator: (String? v) =>
                      (v == null || v.trim().isEmpty)
                          ? 'Enter the bridged question.'
                          : null,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  key: const ValueKey<String>('bridge_t1_chassis_input'),
                  controller: _t1ChassisController,
                  decoration: const InputDecoration(
                    labelText: 'T1 Chassis (reliable foundation kept)',
                  ),
                  validator: (String? v) =>
                      (v == null || v.trim().isEmpty)
                          ? 'Describe the T1 chassis retained.'
                          : null,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  key: const ValueKey<String>('bridge_t2_intrusion_input'),
                  controller: _t2IntrusionController,
                  decoration: const InputDecoration(
                    labelText: 'T2 Intrusion (transferable mechanism/method)',
                  ),
                  validator: (String? v) =>
                      (v == null || v.trim().isEmpty)
                          ? 'Describe the T2 intrusion imported.'
                          : null,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  key: const ValueKey<String>('bridge_dropped_leap_input'),
                  controller: _droppedLeapController,
                  decoration: const InputDecoration(
                    labelText: 'Dropped Leap (risky assumption removed)',
                  ),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  key: const ValueKey<String>('bridge_first_wedge_input'),
                  controller: _firstWedgeController,
                  decoration: const InputDecoration(
                    labelText: 'First Wedge (decisive falsifiable experiment/test)',
                  ),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _unlockController,
                  decoration: const InputDecoration(
                    labelText: 'Why now / unlocks (optional)',
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'Impact: ${formatParetoScore(_impactScore)} / 5',
                            style: theme.textTheme.labelMedium,
                          ),
                          Slider(
                            key: const ValueKey<String>('bridge_impact_slider'),
                            min: 1.0,
                            max: 5.0,
                            divisions: 8,
                            value: _impactScore,
                            label: formatParetoScore(_impactScore),
                            onChanged: (double v) => setState(
                              () => _impactScore = snapParetoHalfStep(v) ?? 3.0,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'Feasibility: ${formatParetoScore(_feasibilityScore)} / 5',
                            style: theme.textTheme.labelMedium,
                          ),
                          Slider(
                            key: const ValueKey<String>(
                              'bridge_feasibility_slider',
                            ),
                            min: 1.0,
                            max: 5.0,
                            divisions: 8,
                            value: _feasibilityScore,
                            label: formatParetoScore(_feasibilityScore),
                            onChanged: (double v) => setState(
                              () => _feasibilityScore =
                                  snapParetoHalfStep(v) ?? 3.0,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (_errorText != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(
                    _errorText!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skimColors.exclude,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  children: <Widget>[
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cancel'),
                    ),
                    FilledButton.icon(
                      key: const ValueKey<String>('bridge_save_button'),
                      onPressed: _isSaving ? null : _submit,
                      icon: _isSaving
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.save_outlined, size: 16),
                      label: const Text('Save Bridge Question'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({
    required this.color,
    required this.label,
    required this.isDiamond,
  });

  final Color color;
  final String label;
  final bool isDiamond;

  @override
  Widget build(BuildContext context) {
    final skimColors = SkimColors.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Transform.rotate(
          angle: isDiamond ? math.pi / 4 : 0,
          child: Container(
            width: isDiamond ? 8 : 9,
            height: isDiamond ? 8 : 9,
            decoration: BoxDecoration(
              color: color,
              shape: isDiamond ? BoxShape.rectangle : BoxShape.circle,
              borderRadius: isDiamond ? BorderRadius.circular(1.5) : null,
            ),
          ),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: skimColors.subtleText,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

class _LegendRingItem extends StatelessWidget {
  const _LegendRingItem({
    required this.color,
    required this.label,
  });

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    final skimColors = SkimColors.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: color, width: 2),
          ),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: skimColors.subtleText,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

class _ParetoPlotPainter extends CustomPainter {
  const _ParetoPlotPainter({
    required this.plotRect,
    required this.domainMin,
    required this.domainMax,
    required this.frontierVertexOffsets,
    required this.leftExtensionOffset,
    required this.bottomExtensionOffset,
    required this.collidingCenterOffsets,
    required this.collidingMemberSpokes,
    required this.leaderLines,
    required this.bridgeLine,
    required this.skimColors,
    required this.scheme,
    required this.isDark,
  });

  final Rect plotRect;
  final double domainMin;
  final double domainMax;
  final List<Offset> frontierVertexOffsets;
  final Offset? leftExtensionOffset;
  final Offset? bottomExtensionOffset;
  final List<Offset> collidingCenterOffsets;
  final List<(Offset, Offset)> collidingMemberSpokes;
  final List<(Offset, Offset)> leaderLines;
  final (Offset, Offset)? bridgeLine;
  final SkimColors skimColors;
  final ColorScheme scheme;
  final bool isDark;

  Offset _toCanvas(double x, double y) {
    final xNorm = (x - domainMin) / (domainMax - domainMin);
    final yNorm = (y - domainMin) / (domainMax - domainMin);
    return Offset(
      plotRect.left + xNorm * plotRect.width,
      plotRect.bottom - yNorm * plotRect.height,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final mid = _toCanvas(3.0, 3.0);

    // Quadrant background bands.
    final quickWins = Rect.fromLTRB(
      mid.dx,
      mid.dy,
      plotRect.right,
      plotRect.bottom,
    );
    final strategic = Rect.fromLTRB(
      mid.dx,
      plotRect.top,
      plotRect.right,
      mid.dy,
    );
    final moonshots = Rect.fromLTRB(
      plotRect.left,
      plotRect.top,
      mid.dx,
      mid.dy,
    );
    final lowLeverage = Rect.fromLTRB(
      plotRect.left,
      mid.dy,
      mid.dx,
      plotRect.bottom,
    );

    final bandAlpha = isDark ? 0.08 : 0.06;
    canvas.drawRect(
      strategic,
      Paint()..color = skimColors.include.withValues(alpha: bandAlpha + 0.03),
    );
    canvas.drawRect(
      quickWins,
      Paint()..color = skimColors.info.withValues(alpha: bandAlpha),
    );
    canvas.drawRect(
      moonshots,
      Paint()..color = skimColors.frontier.withValues(alpha: bandAlpha),
    );
    canvas.drawRect(
      lowLeverage,
      Paint()..color = skimColors.neutral.withValues(alpha: bandAlpha * 0.5),
    );

    // Quadrant labels.
    _drawLabel(
      canvas,
      'STRATEGIC PARETO ZONE',
      Offset(strategic.right - 8, strategic.top + 8),
      alignRight: true,
      color: skimColors.include.withValues(alpha: isDark ? 0.78 : 0.85),
      fontSize: 9.5,
      bold: true,
    );
    _drawLabel(
      canvas,
      'MOONSHOTS',
      Offset(moonshots.left + 8, moonshots.top + 8),
      color: skimColors.frontier.withValues(alpha: isDark ? 0.78 : 0.82),
      fontSize: 9.5,
      bold: true,
    );
    _drawLabel(
      canvas,
      'QUICK WINS',
      Offset(quickWins.right - 8, quickWins.bottom - 18),
      alignRight: true,
      color: skimColors.info.withValues(alpha: isDark ? 0.76 : 0.82),
      fontSize: 9.5,
      bold: true,
    );
    _drawLabel(
      canvas,
      'LOW LEVERAGE',
      Offset(lowLeverage.left + 8, lowLeverage.bottom - 18),
      color: skimColors.neutral.withValues(alpha: isDark ? 0.72 : 0.78),
      fontSize: 9.5,
      bold: true,
    );

    // Subtle dashed half-step minor grid lines (1.5, 2.5, 3.5, 4.5).
    final minorGridPaint = Paint()
      ..color = skimColors.border.withValues(alpha: isDark ? 0.34 : 0.42)
      ..strokeWidth = 0.8;
    for (final halfTick in const <double>[1.5, 2.5, 3.5, 4.5]) {
      final pX = _toCanvas(halfTick, domainMin);
      _drawDashedLine(
        canvas,
        Offset(pX.dx, plotRect.top),
        Offset(pX.dx, plotRect.bottom),
        minorGridPaint,
        dash: 4,
        gap: 4,
      );
      final pY = _toCanvas(domainMin, halfTick);
      _drawDashedLine(
        canvas,
        Offset(plotRect.left, pY.dy),
        Offset(plotRect.right, pY.dy),
        minorGridPaint,
        dash: 4,
        gap: 4,
      );
    }

    // Integer grid lines and ticks.
    final gridPaint = Paint()
      ..color = skimColors.border.withValues(alpha: isDark ? 0.7 : 0.8)
      ..strokeWidth = 1;
    for (var tick = 1; tick <= 5; tick++) {
      final pX = _toCanvas(tick.toDouble(), domainMin);
      canvas.drawLine(
        Offset(pX.dx, plotRect.top),
        Offset(pX.dx, plotRect.bottom),
        gridPaint,
      );
      _drawLabel(
        canvas,
        '$tick',
        Offset(pX.dx - 3, plotRect.bottom + 6),
        color: skimColors.subtleText,
        fontSize: 10.5,
      );

      final pY = _toCanvas(domainMin, tick.toDouble());
      canvas.drawLine(
        Offset(plotRect.left, pY.dy),
        Offset(plotRect.right, pY.dy),
        gridPaint,
      );
      _drawLabel(
        canvas,
        '$tick',
        Offset(plotRect.left - 16, pY.dy - 6),
        color: skimColors.subtleText,
        fontSize: 10.5,
      );
    }

    // Plot border.
    canvas.drawRect(
      plotRect,
      Paint()
        ..color = skimColors.border
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );

    // Weak upper-envelope Pareto frontier (crisp piecewise-linear straight
    // polyline connecting unjittered frontier vertices) plus subtle dashed
    // axis-envelope boundary extensions.
    if (frontierVertexOffsets.isNotEmpty) {
      final extensionPaint = Paint()
        ..color = scheme.primary.withValues(alpha: isDark ? 0.48 : 0.42)
        ..strokeWidth = 1.4;
      if (leftExtensionOffset != null) {
        _drawDashedLine(
          canvas,
          leftExtensionOffset!,
          frontierVertexOffsets.first,
          extensionPaint,
          dash: 5,
          gap: 4,
        );
      }
      if (bottomExtensionOffset != null) {
        _drawDashedLine(
          canvas,
          frontierVertexOffsets.last,
          bottomExtensionOffset!,
          extensionPaint,
          dash: 5,
          gap: 4,
        );
      }
    }

    if (frontierVertexOffsets.length >= 2) {
      final path = Path()
        ..moveTo(
          frontierVertexOffsets.first.dx,
          frontierVertexOffsets.first.dy,
        );
      for (var i = 1; i < frontierVertexOffsets.length; i++) {
        path.lineTo(frontierVertexOffsets[i].dx, frontierVertexOffsets[i].dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = scheme.primary.withValues(alpha: isDark ? 0.25 : 0.18)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5.5
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = scheme.primary.withValues(alpha: 0.90)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round,
      );
    }

    // Small anchor dots and subtle spokes at exact colliding (F, I) cells.
    if (collidingMemberSpokes.isNotEmpty) {
      final spokePaint = Paint()
        ..color = skimColors.subtleText.withValues(alpha: isDark ? 0.45 : 0.40)
        ..strokeWidth = 1.0;
      for (final (Offset center, Offset member) in collidingMemberSpokes) {
        canvas.drawLine(center, member, spokePaint);
      }
    }
    if (collidingCenterOffsets.isNotEmpty) {
      final anchorFill = Paint()
        ..color = scheme.onSurface.withValues(alpha: isDark ? 0.72 : 0.65);
      final anchorRing = Paint()
        ..color = skimColors.cardBg
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0;
      for (final center in collidingCenterOffsets) {
        canvas.drawCircle(center, 2.8, anchorFill);
        canvas.drawCircle(center, 2.8, anchorRing);
      }
    }

    // Dashed leader lines from parent nodes on hover.
    for (final (Offset parent, Offset child) in leaderLines) {
      _drawDashedLine(
        canvas,
        parent,
        child,
        Paint()
          ..color = skimColors.include.withValues(alpha: 0.82)
          ..strokeWidth = 1.6,
        dash: 5,
        gap: 4,
      );
    }

    // Highlighted gap segment in 2-node bridging mode.
    if (bridgeLine != null) {
      _drawDashedLine(
        canvas,
        bridgeLine!.$1,
        bridgeLine!.$2,
        Paint()
          ..color = skimColors.include
          ..strokeWidth = 2.6,
        dash: 7,
        gap: 4,
      );
    }

    // Axis titles.
    _drawLabel(
      canvas,
      'Feasibility (1–5) →',
      Offset(plotRect.center.dx - 46, plotRect.bottom + 24),
      color: scheme.onSurfaceVariant,
      fontSize: 11,
      bold: true,
    );

    canvas.save();
    canvas.translate(14, plotRect.center.dy + 34);
    canvas.rotate(-math.pi / 2);
    _drawLabel(
      canvas,
      'Impact (1–5) →',
      Offset.zero,
      color: scheme.onSurfaceVariant,
      fontSize: 11,
      bold: true,
    );
    canvas.restore();
  }

  void _drawDashedLine(
    Canvas canvas,
    Offset start,
    Offset end,
    Paint paint, {
    required double dash,
    required double gap,
  }) {
    final total = (end - start).distance;
    if (total <= 0) return;
    final dir = (end - start) / total;
    var dist = 0.0;
    while (dist < total) {
      final segEnd = math.min(total, dist + dash);
      canvas.drawLine(start + dir * dist, start + dir * segEnd, paint);
      dist += dash + gap;
    }
  }

  void _drawLabel(
    Canvas canvas,
    String text,
    Offset origin, {
    required Color color,
    required double fontSize,
    bool bold = false,
    bool alignRight = false,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
          color: color,
          letterSpacing: bold ? 0.5 : 0.0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final dx = alignRight ? origin.dx - tp.width : origin.dx;
    tp.paint(canvas, Offset(dx, origin.dy));
  }

  @override
  bool shouldRepaint(covariant _ParetoPlotPainter oldDelegate) {
    return oldDelegate.plotRect != plotRect ||
        oldDelegate.frontierVertexOffsets != frontierVertexOffsets ||
        oldDelegate.leftExtensionOffset != leftExtensionOffset ||
        oldDelegate.bottomExtensionOffset != bottomExtensionOffset ||
        oldDelegate.collidingCenterOffsets != collidingCenterOffsets ||
        oldDelegate.collidingMemberSpokes != collidingMemberSpokes ||
        oldDelegate.leaderLines != leaderLines ||
        oldDelegate.bridgeLine != bridgeLine ||
        oldDelegate.isDark != isDark ||
        oldDelegate.skimColors != skimColors ||
        oldDelegate.scheme != scheme;
  }
}
