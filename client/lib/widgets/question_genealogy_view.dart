import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/skim_models.dart';
import '../theme/skim_theme.dart';
import '../utils/pareto_layout.dart';
import 'status_badges.dart';

/// Layered DAG visualization of `question_lineage` edges (`split_into`,
/// `branched_into`, `merged_into`, `bridged_into`).
class QuestionGenealogyView extends StatefulWidget {
  const QuestionGenealogyView({
    super.key,
    required this.questions,
    this.labels,
    this.onInspectQuestion,
    this.onAskInChat,
  });

  final List<ScientificQuestion> questions;
  final CanonicalQuestionLabels? labels;
  final ValueChanged<ScientificQuestion>? onInspectQuestion;
  final ValueChanged<ScientificQuestion>? onAskInChat;

  @override
  State<QuestionGenealogyView> createState() => _QuestionGenealogyViewState();
}

class _QuestionGenealogyViewState extends State<QuestionGenealogyView> {
  static const double _nodeWidth = 256;
  static const double _nodeHeight = 108;
  static const double _colGap = 92;
  static const double _rowGap = 22;
  static const double _pad = 24;
  static const List<double> _zoomPresets = <double>[0.75, 1.0, 1.25];

  bool _showFullArchive = false;
  double _zoom = 1.0;

  /// Collects unique lineage edges referenced by [questions].
  List<QuestionLineageEdge> _collectEdges(
    Map<String, ScientificQuestion> byId,
  ) {
    final seen = <String>{};
    final out = <QuestionLineageEdge>[];
    void addEdge(QuestionLineageEdge e) {
      if (!byId.containsKey(e.parentQuestionId) ||
          !byId.containsKey(e.childQuestionId)) {
        return;
      }
      final key = '${e.parentQuestionId}->${e.childQuestionId}';
      if (seen.add(key)) out.add(e);
    }

    for (final q in widget.questions) {
      for (final e in q.parentEdges) {
        addEdge(e);
      }
      for (final e in q.childEdges) {
        addEdge(e);
      }
    }
    return out;
  }

  /// Keeps only nodes in undirected connected components that contain at least
  /// one active frontier question (unless [_showFullArchive] is true).
  Set<String> _visibleNodeIds(
    Map<String, ScientificQuestion> byId,
    List<QuestionLineageEdge> edges,
  ) {
    if (_showFullArchive) {
      return byId.keys.toSet();
    }

    final adjacency = <String, Set<String>>{};
    for (final e in edges) {
      adjacency
          .putIfAbsent(e.parentQuestionId, () => <String>{})
          .add(e.childQuestionId);
      adjacency
          .putIfAbsent(e.childQuestionId, () => <String>{})
          .add(e.parentQuestionId);
    }

    final visited = <String>{};
    final queue = Queue<String>();
    for (final q in byId.values) {
      if (q.isActiveFrontier && visited.add(q.id)) {
        queue.add(q.id);
      }
    }
    while (queue.isNotEmpty) {
      final current = queue.removeFirst();
      final neighbors = adjacency[current];
      if (neighbors == null) continue;
      for (final next in neighbors) {
        if (visited.add(next)) {
          queue.add(next);
        }
      }
    }
    return visited;
  }

  /// Assigns topological layers with a cycle-safe guard.
  List<List<ScientificQuestion>> _computeLayers(
    Map<String, ScientificQuestion> byId,
    Set<String> visibleIds,
    List<QuestionLineageEdge> visibleEdges,
  ) {
    final parents = <String, List<String>>{};
    final children = <String, List<String>>{};
    final inDegree = <String, int>{
      for (final id in visibleIds) id: 0,
    };

    for (final e in visibleEdges) {
      parents
          .putIfAbsent(e.childQuestionId, () => <String>[])
          .add(e.parentQuestionId);
      children
          .putIfAbsent(e.parentQuestionId, () => <String>[])
          .add(e.childQuestionId);
      inDegree[e.childQuestionId] = (inDegree[e.childQuestionId] ?? 0) + 1;
    }

    final depth = <String, int>{for (final id in visibleIds) id: 0};
    final queue = Queue<String>();
    final remaining = <String>{...visibleIds};
    for (final entry in inDegree.entries) {
      if (entry.value == 0) {
        queue.add(entry.key);
      }
    }

    var processed = 0;
    while (queue.isNotEmpty) {
      final u = queue.removeFirst();
      remaining.remove(u);
      processed += 1;
      final nextDepth = (depth[u] ?? 0) + 1;
      for (final v in children[u] ?? const <String>[]) {
        if (nextDepth > (depth[v] ?? 0)) {
          depth[v] = nextDepth;
        }
        final deg = (inDegree[v] ?? 1) - 1;
        inDegree[v] = deg;
        if (deg == 0) {
          queue.add(v);
        }
      }
    }

    // Cycle fallback: keep any remaining nodes in a final layer.
    if (processed < visibleIds.length) {
      final maxDepth = depth.values.fold<int>(0, math.max);
      for (final id in remaining) {
        depth[id] = maxDepth + 1;
      }
    }

    final grouped = <int, List<ScientificQuestion>>{};
    for (final id in visibleIds) {
      final q = byId[id];
      if (q == null) continue;
      grouped
          .putIfAbsent(depth[id] ?? 0, () => <ScientificQuestion>[])
          .add(q);
    }

    final sortedKeys = grouped.keys.toList()..sort();
    final layers = <List<ScientificQuestion>>[];
    final rowIndexById = <String, int>{};
    for (final key in sortedKeys) {
      final layer = grouped[key]!;
      layer.sort((ScientificQuestion a, ScientificQuestion b) {
        final aParents = parents[a.id] ?? const <String>[];
        final bParents = parents[b.id] ?? const <String>[];
        double bary(List<String> ps) {
          final idxs = <int>[
            for (final p in ps)
              if (rowIndexById[p] != null) rowIndexById[p]!,
          ];
          if (idxs.isEmpty) return 1e6;
          return idxs.reduce((int x, int y) => x + y) / idxs.length;
        }

        final byBary = bary(aParents).compareTo(bary(bParents));
        if (byBary != 0) return byBary;
        if (a.isActiveFrontier != b.isActiveFrontier) {
          return a.isActiveFrontier ? -1 : 1;
        }
        return b.momentumScore.compareTo(a.momentumScore);
      });
      for (var i = 0; i < layer.length; i++) {
        rowIndexById[layer[i].id] = i;
      }
      layers.add(layer);
    }
    return layers;
  }

  Future<void> _openNodeDetails(
    ScientificQuestion question,
    Map<String, ScientificQuestion> byId,
    CanonicalQuestionLabels canonicalLabels,
  ) async {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final canonicalLabel = canonicalLabels.labelFor(question.id);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: <Widget>[
                      StatusPill(
                        label: canonicalLabel,
                        color: question.isActiveFrontier
                            ? Theme.of(ctx).colorScheme.primary
                            : skimColors.neutral,
                        compact: true,
                        emphasized: true,
                        tabularFigures: true,
                      ),
                      QuestionStatusBadge(status: question.status),
                      if (question.tierProfile != null)
                        StatusPill(
                          label: question.tierProfile!.label,
                          color: skimColors.frontier,
                          compact: true,
                        ),
                      if (question.archetype != null)
                        StatusPill(
                          label: question.archetype!.label,
                          color: skimColors.info,
                          compact: true,
                        ),
                      if (question.hasParetoCoordinates)
                        StatusPill(
                          label:
                              'I${formatParetoScore(question.impactScore)}/F${formatParetoScore(question.feasibilityScore)}',
                          color: Theme.of(ctx).colorScheme.primary,
                          compact: true,
                          tabularFigures: true,
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '[$canonicalLabel] ${question.displayTitle}',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (question.hasDistinctFullQuestion) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      question.questionText,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        height: 1.38,
                      ),
                    ),
                  ],
                  if (question.rationale != null &&
                      question.rationale!.trim().isNotEmpty) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      question.rationale!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: skimColors.subtleText,
                      ),
                    ),
                  ],
                  if (question.boundaryReason != null &&
                      question.boundaryReason!.trim().isNotEmpty) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      'Boundary reason: ${question.boundaryReason!.trim()}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: skimColors.exclude,
                      ),
                    ),
                  ],
                  if (question.parentEdges.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 12),
                    Text(
                      'CRYSTALLIZED FROM',
                      style: TextStyle(
                        fontFamily: SkimTheme.monoFontFamily,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.7,
                        color: skimColors.subtleText,
                      ),
                    ),
                    const SizedBox(height: 6),
                    for (final e in question.parentEdges)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          '• [${e.relationType.label}] '
                          '${byId[e.parentQuestionId] != null ? '[${canonicalLabels.labelFor(e.parentQuestionId)}] ${byId[e.parentQuestionId]!.displayTitle}' : e.parentQuestionId}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                  ],
                  if (question.childEdges.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 12),
                    Text(
                      'EVOLVED INTO',
                      style: TextStyle(
                        fontFamily: SkimTheme.monoFontFamily,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.7,
                        color: skimColors.subtleText,
                      ),
                    ),
                    const SizedBox(height: 6),
                    for (final e in question.childEdges)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          '• [${e.relationType.label}] '
                          '${byId[e.childQuestionId] != null ? '[${canonicalLabels.labelFor(e.childQuestionId)}] ${byId[e.childQuestionId]!.displayTitle}' : e.childQuestionId}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                  ],
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      if (widget.onInspectQuestion != null)
                        FilledButton.tonalIcon(
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            widget.onInspectQuestion!(question);
                          },
                          icon: const Icon(Icons.open_in_new_rounded, size: 16),
                          label: const Text('Open in list'),
                        ),
                      if (widget.onAskInChat != null)
                        OutlinedButton.icon(
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            widget.onAskInChat!(question);
                          },
                          icon: const Icon(Icons.forum_outlined, size: 16),
                          label: const Text('Discuss in Chat'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final canonicalLabels =
        widget.labels ?? assignCanonicalQuestionLabels(widget.questions);
    final byId = <String, ScientificQuestion>{
      for (final q in widget.questions) q.id: q,
    };
    final allEdges = _collectEdges(byId);
    final visibleIds = _visibleNodeIds(byId, allEdges);
    final visibleEdges = <QuestionLineageEdge>[
      for (final e in allEdges)
        if (visibleIds.contains(e.parentQuestionId) &&
            visibleIds.contains(e.childQuestionId))
          e,
    ];
    final layers = _computeLayers(byId, visibleIds, visibleEdges);
    final archivedHiddenCount = widget.questions.length - visibleIds.length;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        Wrap(
          spacing: 10,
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
                  selected: _showFullArchive,
                  onSelected: (bool v) => setState(() => _showFullArchive = v),
                  avatar: Icon(
                    _showFullArchive
                        ? Icons.archive_rounded
                        : Icons.filter_center_focus_rounded,
                    size: 16,
                  ),
                  label: Text(
                    archivedHiddenCount > 0 && !_showFullArchive
                        ? 'Show full archive (+$archivedHiddenCount hidden)'
                        : 'Show full archive',
                  ),
                ),
                Text(
                  '${visibleIds.length} nodes · ${visibleEdges.length} edges',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontFamily: SkimTheme.monoFontFamily,
                    color: skimColors.subtleText,
                  ),
                ),
                Wrap(
                  spacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    for (final preset in _zoomPresets)
                      ChoiceChip(
                        key: ValueKey<String>(
                          'genealogy_zoom_${(preset * 100).round()}',
                        ),
                        visualDensity: VisualDensity.compact,
                        selected: (_zoom - preset).abs() < 0.001,
                        onSelected: (bool _) => setState(() => _zoom = preset),
                        label: Text(
                          '${(preset * 100).round()}%',
                          style: const TextStyle(
                            fontFamily: SkimTheme.monoFontFamily,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    TextButton(
                      key: const ValueKey<String>('genealogy_zoom_reset'),
                      onPressed: (_zoom - 1.0).abs() < 0.001
                          ? null
                          : () => setState(() => _zoom = 1.0),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                      ),
                      child: const Text('Reset'),
                    ),
                  ],
                ),
              ],
            ),
            Wrap(
              spacing: 10,
              runSpacing: 4,
              children: <Widget>[
                _EdgeLegend(color: skimColors.info, label: 'Split'),
                _EdgeLegend(color: skimColors.frontier, label: 'Branched'),
                _EdgeLegend(color: skimColors.neutral, label: 'Merged'),
                _EdgeLegend(color: skimColors.include, label: 'Bridged'),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (visibleIds.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(
                  'No active frontier components to display. Toggle "Show full archive" to inspect historical or dismissed questions.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.subtleText,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          )
        else ...<Widget>[
          if (allEdges.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: skimColors.elevatedBg.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: skimColors.border),
                ),
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.account_tree_outlined,
                      size: 18,
                      color: skimColors.subtleText,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'No lineage edges recorded yet. Split, merge, branch, or bridge questions (manually or via xhigh synthesis) to populate the genealogy DAG.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: skimColors.subtleText,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Card(
            clipBehavior: Clip.antiAlias,
            child: _buildDagCanvas(
              layers: layers,
              visibleEdges: visibleEdges,
              byId: byId,
              canonicalLabels: canonicalLabels,
              skimColors: skimColors,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildDagCanvas({
    required List<List<ScientificQuestion>> layers,
    required List<QuestionLineageEdge> visibleEdges,
    required Map<String, ScientificQuestion> byId,
    required CanonicalQuestionLabels canonicalLabels,
    required SkimColors skimColors,
  }) {
    final maxRows = layers.fold<int>(
      1,
      (int acc, List<ScientificQuestion> layer) => math.max(acc, layer.length),
    );
    final canvasWidth = math.max(
      420.0,
      _pad * 2 +
          layers.length * _nodeWidth +
          math.max(0, layers.length - 1) * _colGap,
    );
    final canvasHeight = math.max(
      240.0,
      _pad * 2 + maxRows * _nodeHeight + math.max(0, maxRows - 1) * _rowGap,
    );

    final nodeRects = <String, Rect>{};
    for (var col = 0; col < layers.length; col++) {
      final layer = layers[col];
      final layerHeight =
          layer.length * _nodeHeight + math.max(0, layer.length - 1) * _rowGap;
      final startY = (canvasHeight - layerHeight) / 2;
      final x = _pad + col * (_nodeWidth + _colGap);
      for (var row = 0; row < layer.length; row++) {
        final y = startY + row * (_nodeHeight + _rowGap);
        nodeRects[layer[row].id] = Rect.fromLTWH(x, y, _nodeWidth, _nodeHeight);
      }
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SizedBox(
        key: const ValueKey<String>('genealogy_zoom_container'),
        width: canvasWidth * _zoom,
        height: canvasHeight * _zoom,
        child: Transform.scale(
          scale: _zoom,
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: canvasWidth,
            height: canvasHeight,
            child: Stack(
              children: <Widget>[
                CustomPaint(
                  size: Size(canvasWidth, canvasHeight),
                  painter: _GenealogyEdgePainter(
                    edges: visibleEdges,
                    nodeRects: nodeRects,
                    skimColors: skimColors,
                  ),
                ),
                for (final edge in visibleEdges)
                  if (_computeEdgeGeometry(edge, nodeRects) case final geom?)
                    _buildEdgePill(
                      edge: edge,
                      midpoint: geom.midpoint,
                      byId: byId,
                      canonicalLabels: canonicalLabels,
                      skimColors: skimColors,
                    ),
                for (final layer in layers)
                  for (final q in layer)
                    Positioned.fromRect(
                      rect: nodeRects[q.id]!,
                      child: _DagNodeCard(
                        question: q,
                        canonicalLabel: canonicalLabels.labelFor(q.id),
                        onTap: () =>
                            _openNodeDetails(q, byId, canonicalLabels),
                      ),
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEdgePill({
    required QuestionLineageEdge edge,
    required Offset midpoint,
    required Map<String, ScientificQuestion> byId,
    required CanonicalQuestionLabels canonicalLabels,
    required SkimColors skimColors,
  }) {
    final color = _edgeRelationColor(edge.relationType, skimColors);
    final shortLabel = switch (edge.relationType) {
      LineageRelationType.splitInto => 'Split',
      LineageRelationType.branchedInto => 'Branched',
      LineageRelationType.mergedInto => 'Merged',
      LineageRelationType.bridgedInto => 'Bridged',
    };
    final parentLabel = canonicalLabels.labelFor(edge.parentQuestionId);
    final childLabel = canonicalLabels.labelFor(edge.childQuestionId);
    final parentTitle = byId[edge.parentQuestionId]?.displayTitle ?? '';
    final childTitle = byId[edge.childQuestionId]?.displayTitle ?? '';
    final tooltipLines = <String>[
      '$parentLabel -> $childLabel · ${edge.relationType.label}',
      if (parentTitle.isNotEmpty) 'From: $parentTitle',
      if (childTitle.isNotEmpty) 'To: $childTitle',
      if (edge.rationale != null && edge.rationale!.trim().isNotEmpty)
        'Note: ${edge.rationale!.trim()}',
    ];
    const pillWidth = 62.0;
    const pillHeight = 20.0;

    return Positioned(
      left: midpoint.dx - pillWidth / 2,
      top: midpoint.dy - pillHeight / 2,
      width: pillWidth,
      height: pillHeight,
      child: Tooltip(
        message: tooltipLines.join('\n'),
        child: Center(
          child: Container(
            key: ValueKey<String>(
              'genealogy_edge_pill_${edge.parentQuestionId}_${edge.childQuestionId}',
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: skimColors.cardBg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: color.withValues(alpha: 0.72),
                width: 1.0,
              ),
            ),
            child: Text(
              shortLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w700,
                color: color,
                height: 1.1,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DagNodeCard extends StatelessWidget {
  const _DagNodeCard({
    required this.question,
    required this.canonicalLabel,
    required this.onTap,
  });

  final ScientificQuestion question;
  final String canonicalLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final accent = switch (question.status) {
      QuestionStatus.open => skimColors.frontier,
      QuestionStatus.active => scheme.primary,
      QuestionStatus.partiallyAddressed => skimColors.defer,
      QuestionStatus.resolved => skimColors.include,
      QuestionStatus.split => skimColors.info,
      QuestionStatus.merged => skimColors.neutral,
      QuestionStatus.dismissed => skimColors.exclude,
      QuestionStatus.archived => skimColors.neutral,
    };

    return Tooltip(
      message: question.hasDistinctFullQuestion
          ? '[$canonicalLabel] ${question.displayTitle}\n${question.questionText}'
          : '[$canonicalLabel] ${question.questionText}',
      waitDuration: const Duration(milliseconds: 350),
      child: Material(
        color: question.isActiveFrontier
            ? skimColors.cardBg
            : skimColors.elevatedBg.withValues(alpha: 0.72),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(11),
          side: BorderSide(
            color: question.isPinned
                ? skimColors.defer
                : accent.withValues(
                    alpha: question.isActiveFrontier ? 0.55 : 0.35,
                  ),
            width: question.isPinned ? 1.6 : 1.1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5.5,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: question.isActiveFrontier
                            ? scheme.primary.withValues(alpha: 0.14)
                            : skimColors.neutral.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        canonicalLabel,
                        style: TextStyle(
                          fontFamily: SkimTheme.monoFontFamily,
                          color: question.isActiveFrontier
                              ? scheme.primary
                              : skimColors.subtleText,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                          height: 1.1,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: accent.withValues(alpha: 0.34),
                          ),
                        ),
                        child: Text(
                          question.status.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: accent,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            height: 1.1,
                          ),
                        ),
                      ),
                    ),
                    if (question.isPinned) ...<Widget>[
                      const SizedBox(width: 4),
                      Icon(
                        Icons.push_pin_rounded,
                        size: 13,
                        color: skimColors.defer,
                      ),
                    ],
                    if (question.hasParetoCoordinates) ...<Widget>[
                      const SizedBox(width: 4),
                      Text(
                        'I${formatParetoScore(question.impactScore)}/F${formatParetoScore(question.feasibilityScore)}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFamily: SkimTheme.monoFontFamily,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: skimColors.subtleText,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: Text(
                    question.displayTitle,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: question.isActiveFrontier
                          ? scheme.onSurface
                          : skimColors.subtleText,
                      fontWeight: question.isActiveFrontier
                          ? FontWeight.w600
                          : FontWeight.w500,
                      height: 1.25,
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
}

class _EdgeLegend extends StatelessWidget {
  const _EdgeLegend({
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
          width: 12,
          height: 3,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 4),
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

Color _edgeRelationColor(LineageRelationType type, SkimColors skimColors) {
  return switch (type) {
    LineageRelationType.splitInto => skimColors.info,
    LineageRelationType.branchedInto => skimColors.frontier,
    LineageRelationType.mergedInto => skimColors.neutral,
    LineageRelationType.bridgedInto => skimColors.include,
  };
}

typedef _EdgeGeometry = ({
  Offset start,
  Offset end,
  Offset c1,
  Offset c2,
  Offset tangent,
  Offset midpoint,
});

_EdgeGeometry? _computeEdgeGeometry(
  QuestionLineageEdge edge,
  Map<String, Rect> nodeRects,
) {
  final parent = nodeRects[edge.parentQuestionId];
  final child = nodeRects[edge.childQuestionId];
  if (parent == null || child == null) return null;

  final forward = child.left >= parent.right - 4;
  final start = forward
      ? Offset(parent.right, parent.center.dy)
      : Offset(parent.center.dx, parent.bottom);
  final end = forward
      ? Offset(child.left, child.center.dy)
      : Offset(child.center.dx, child.top);

  final Offset c1;
  final Offset c2;
  final Offset tangent;
  if (forward) {
    final ctrlX = (start.dx + end.dx) / 2;
    c1 = Offset(ctrlX, start.dy);
    c2 = Offset(ctrlX, end.dy);
    tangent = const Offset(1, 0);
  } else {
    final ctrlY = (start.dy + end.dy) / 2;
    c1 = Offset(start.dx, ctrlY);
    c2 = Offset(end.dx, ctrlY);
    final diff = end - start;
    tangent = diff.distance > 0 ? diff / diff.distance : const Offset(0, 1);
  }

  // Cubic Bezier evaluated at t = 0.5.
  final midpoint = start * 0.125 + c1 * 0.375 + c2 * 0.375 + end * 0.125;
  return (
    start: start,
    end: end,
    c1: c1,
    c2: c2,
    tangent: tangent,
    midpoint: midpoint,
  );
}

class _GenealogyEdgePainter extends CustomPainter {
  const _GenealogyEdgePainter({
    required this.edges,
    required this.nodeRects,
    required this.skimColors,
  });

  final List<QuestionLineageEdge> edges;
  final Map<String, Rect> nodeRects;
  final SkimColors skimColors;

  @override
  void paint(Canvas canvas, Size size) {
    for (final edge in edges) {
      final geom = _computeEdgeGeometry(edge, nodeRects);
      if (geom == null) continue;

      final color = _edgeRelationColor(edge.relationType, skimColors);
      final paint = Paint()
        ..color = color.withValues(alpha: 0.78)
        ..style = PaintingStyle.stroke
        ..strokeWidth = edge.relationType == LineageRelationType.bridgedInto
            ? 2.2
            : 1.7;

      final path = Path()
        ..moveTo(geom.start.dx, geom.start.dy)
        ..cubicTo(
          geom.c1.dx,
          geom.c1.dy,
          geom.c2.dx,
          geom.c2.dy,
          geom.end.dx,
          geom.end.dy,
        );
      canvas.drawPath(path, paint);

      // Arrowhead.
      const arrowSize = 6.5;
      final perp = Offset(-geom.tangent.dy, geom.tangent.dx);
      final arrowPath = Path()
        ..moveTo(geom.end.dx, geom.end.dy)
        ..lineTo(
          geom.end.dx -
              geom.tangent.dx * arrowSize +
              perp.dx * (arrowSize * 0.55),
          geom.end.dy -
              geom.tangent.dy * arrowSize +
              perp.dy * (arrowSize * 0.55),
        )
        ..lineTo(
          geom.end.dx -
              geom.tangent.dx * arrowSize -
              perp.dx * (arrowSize * 0.55),
          geom.end.dy -
              geom.tangent.dy * arrowSize -
              perp.dy * (arrowSize * 0.55),
        )
        ..close();
      canvas.drawPath(arrowPath, Paint()..color = color.withValues(alpha: 0.9));
    }
  }

  @override
  bool shouldRepaint(covariant _GenealogyEdgePainter oldDelegate) {
    return oldDelegate.edges != edges ||
        oldDelegate.nodeRects != nodeRects ||
        oldDelegate.skimColors != skimColors;
  }
}
