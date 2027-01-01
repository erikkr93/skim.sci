import 'dart:math' as math;

import '../models/skim_models.dart';

/// A snapped `(feasibility, impact)` coordinate in Pareto space (`1.0..5.0`).
class ParetoPoint {
  const ParetoPoint({
    required this.feasibility,
    required this.impact,
  });

  final double feasibility;
  final double impact;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ParetoPoint &&
            other.feasibility == feasibility &&
            other.impact == impact);
  }

  @override
  int get hashCode => Object.hash(feasibility, impact);

  @override
  String toString() =>
      'ParetoPoint(feasibility: $feasibility, impact: $impact)';
}

/// Relative coordinate offset in Pareto `(feasibility, impact)` space.
typedef ParetoOffset = ({double dx, double dy});

/// Canonical `Q1..Qn` (active) and `H1..Hm` (historical) question labels
/// shared across GUI panels, DAG nodes, Pareto plots, and vector PDF reports.
class CanonicalQuestionLabels {
  const CanonicalQuestionLabels({
    required this.sortedActive,
    required this.sortedHistorical,
    required this.labelById,
    required this.orderIndexById,
  });

  final List<ScientificQuestion> sortedActive;
  final List<ScientificQuestion> sortedHistorical;
  final Map<String, String> labelById;
  final Map<String, int> orderIndexById;

  String labelFor(String id, {String fallback = 'Q'}) =>
      labelById[id] ?? fallback;
}

/// Assigns deterministic `Q1..Qn` labels to active frontier questions
/// (including unscored active questions) and `H1..Hm` labels to historical
/// questions.
CanonicalQuestionLabels assignCanonicalQuestionLabels(
  List<ScientificQuestion> questions,
) {
  final sortedActive = <ScientificQuestion>[
    for (final q in questions)
      if (q.isActiveFrontier) q,
  ]..sort((ScientificQuestion a, ScientificQuestion b) {
      final byMomentum = b.momentumScore.compareTo(a.momentumScore);
      if (byMomentum != 0) return byMomentum;
      final byImpact = (b.impactScore ?? 0.0).compareTo(a.impactScore ?? 0.0);
      if (byImpact != 0) return byImpact;
      final byFeas =
          (b.feasibilityScore ?? 0.0).compareTo(a.feasibilityScore ?? 0.0);
      if (byFeas != 0) return byFeas;
      final byCreated = a.createdAt.toUtc().compareTo(b.createdAt.toUtc());
      if (byCreated != 0) return byCreated;
      return a.id.compareTo(b.id);
    });

  final sortedHistorical = <ScientificQuestion>[
    for (final q in questions)
      if (!q.isActiveFrontier) q,
  ]..sort((ScientificQuestion a, ScientificQuestion b) {
      final byUpdated = b.updatedAt.toUtc().compareTo(a.updatedAt.toUtc());
      if (byUpdated != 0) return byUpdated;
      final byCreated = b.createdAt.toUtc().compareTo(a.createdAt.toUtc());
      if (byCreated != 0) return byCreated;
      return a.id.compareTo(b.id);
    });

  final labelById = <String, String>{};
  final orderIndexById = <String, int>{};

  for (var i = 0; i < sortedActive.length; i++) {
    final id = sortedActive[i].id;
    labelById[id] = 'Q${i + 1}';
    orderIndexById[id] = i;
  }
  for (var i = 0; i < sortedHistorical.length; i++) {
    final id = sortedHistorical[i].id;
    labelById[id] = 'H${i + 1}';
    orderIndexById[id] = i;
  }

  return CanonicalQuestionLabels(
    sortedActive: sortedActive,
    sortedHistorical: sortedHistorical,
    labelById: labelById,
    orderIndexById: orderIndexById,
  );
}

/// Evaluation of strict vs. weak Pareto frontiers over active scored questions.
class ParetoFrontierEvaluation {
  const ParetoFrontierEvaluation({
    required this.strictNonDominatedIds,
    required this.weakFrontierIds,
    required this.frontierVertices,
  });

  final Set<String> strictNonDominatedIds;
  final Set<String> weakFrontierIds;
  final List<ParetoPoint> frontierVertices;

  ParetoPoint? get leftAxisExtensionStart {
    if (frontierVertices.isEmpty || frontierVertices.first.feasibility <= 1.0) {
      return null;
    }
    return ParetoPoint(
      feasibility: 1.0,
      impact: frontierVertices.first.impact,
    );
  }

  ParetoPoint? get bottomAxisExtensionEnd {
    if (frontierVertices.isEmpty || frontierVertices.last.impact <= 1.0) {
      return null;
    }
    return ParetoPoint(
      feasibility: frontierVertices.last.feasibility,
      impact: 1.0,
    );
  }
}

ParetoPoint? _snappedParetoPoint(ScientificQuestion question) {
  final feasibility = snapParetoHalfStep(question.feasibilityScore);
  final impact = snapParetoHalfStep(question.impactScore);
  if (feasibility == null || impact == null) return null;
  return ParetoPoint(feasibility: feasibility, impact: impact);
}

/// Evaluates strict non-dominated IDs, weak upper-envelope frontier IDs
/// (including horizontal plateaus and rightmost vertical drops), and sorted
/// unique frontier vertices over active scored questions.
ParetoFrontierEvaluation evaluateParetoFrontier(
  List<ScientificQuestion> questions,
) {
  final entries = <({ScientificQuestion question, ParetoPoint point})>[];
  for (final q in questions) {
    if (!q.isActiveFrontier) continue;
    final pt = _snappedParetoPoint(q);
    if (pt == null) continue;
    entries.add((question: q, point: pt));
  }

  final strictNonDominatedIds = <String>{};
  final weakFrontierIds = <String>{};
  final uniqueVertices = <ParetoPoint>{};

  for (final a in entries) {
    var strictlyDominated = false;
    var stronglyDominated = false;
    for (final b in entries) {
      if (identical(a.question, b.question) || a.question.id == b.question.id) {
        continue;
      }
      if (b.point.feasibility >= a.point.feasibility &&
          b.point.impact >= a.point.impact &&
          (b.point.feasibility > a.point.feasibility ||
              b.point.impact > a.point.impact)) {
        strictlyDominated = true;
      }
      if (b.point.feasibility > a.point.feasibility &&
          b.point.impact > a.point.impact) {
        stronglyDominated = true;
      }
      if (strictlyDominated && stronglyDominated) break;
    }
    if (!strictlyDominated) {
      strictNonDominatedIds.add(a.question.id);
    }
    if (!stronglyDominated) {
      weakFrontierIds.add(a.question.id);
      uniqueVertices.add(a.point);
    }
  }

  final frontierVertices = uniqueVertices.toList()
    ..sort((ParetoPoint a, ParetoPoint b) {
      final byFeas = a.feasibility.compareTo(b.feasibility);
      if (byFeas != 0) return byFeas;
      return b.impact.compareTo(a.impact);
    });

  return ParetoFrontierEvaluation(
    strictNonDominatedIds: strictNonDominatedIds,
    weakFrontierIds: weakFrontierIds,
    frontierVertices: frontierVertices,
  );
}

/// Deterministic collision-avoidance offsets and exact colliding cell centers.
class SharedParetoCollisionLayout {
  const SharedParetoCollisionLayout({
    required this.offsetsById,
    required this.collidingCenters,
  });

  final Map<String, ParetoOffset> offsetsById;
  final List<ParetoPoint> collidingCenters;
}

/// Computes shared Pareto marker offsets so sole occupants sit at zero jitter,
/// pairs split symmetrically horizontally (`±0.052`), and clusters of 3+ sit
/// evenly on a circle of radius `0.064` ordered by canonical `Q#`.
SharedParetoCollisionLayout computeSharedParetoLayout(
  List<ScientificQuestion> questions, {
  CanonicalQuestionLabels? labels,
}) {
  final canonical = labels ?? assignCanonicalQuestionLabels(questions);
  final byCell = <ParetoPoint, List<ScientificQuestion>>{};

  for (final q in questions) {
    if (!q.isActiveFrontier) continue;
    final pt = _snappedParetoPoint(q);
    if (pt == null) continue;
    byCell.putIfAbsent(pt, () => <ScientificQuestion>[]).add(q);
  }

  final offsetsById = <String, ParetoOffset>{};
  final collidingCenters = <ParetoPoint>[];

  const double pairRadius = 0.052;
  const double ringRadius = 0.064;
  const double baseAngle = 0.0;

  byCell.forEach((ParetoPoint center, List<ScientificQuestion> members) {
    if (members.length == 1) {
      offsetsById[members.first.id] = (dx: 0.0, dy: 0.0);
      return;
    }

    collidingCenters.add(center);
    members.sort((ScientificQuestion a, ScientificQuestion b) {
      final idxA = canonical.orderIndexById[a.id] ?? 1 << 30;
      final idxB = canonical.orderIndexById[b.id] ?? 1 << 30;
      final byIdx = idxA.compareTo(idxB);
      if (byIdx != 0) return byIdx;
      return a.id.compareTo(b.id);
    });

    if (members.length == 2) {
      offsetsById[members[0].id] = (dx: -pairRadius, dy: 0.0);
      offsetsById[members[1].id] = (dx: pairRadius, dy: 0.0);
      return;
    }

    final count = members.length;
    for (var i = 0; i < count; i++) {
      final angle = baseAngle + (2.0 * math.pi * i) / count;
      offsetsById[members[i].id] = (
        dx: ringRadius * math.cos(angle),
        dy: ringRadius * math.sin(angle),
      );
    }
  });

  collidingCenters.sort((ParetoPoint a, ParetoPoint b) {
    final byFeas = a.feasibility.compareTo(b.feasibility);
    if (byFeas != 0) return byFeas;
    return b.impact.compareTo(a.impact);
  });

  return SharedParetoCollisionLayout(
    offsetsById: offsetsById,
    collidingCenters: collidingCenters,
  );
}

/// Convenience helper returning only the per-question offset map.
Map<String, ParetoOffset> computeSharedParetoOffsets(
  List<ScientificQuestion> questions, {
  CanonicalQuestionLabels? labels,
}) {
  return computeSharedParetoLayout(questions, labels: labels).offsetsById;
}
