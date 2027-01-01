import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skim_sci/models/skim_models.dart';
import 'package:skim_sci/providers/skim_providers.dart';
import 'package:skim_sci/screens/questions_screen.dart';
import 'package:skim_sci/theme/skim_theme.dart';
import 'package:skim_sci/utils/pareto_layout.dart';
import 'package:skim_sci/widgets/area_pareto_frontier_chart.dart';
import 'package:skim_sci/widgets/frontier_horizon_sheet.dart';
import 'package:skim_sci/widgets/question_genealogy_view.dart';
import 'package:skim_sci/widgets/status_badges.dart';

ScientificArea _makeArea({
  DateTime? lastSynthesizedAt,
  QuestionHorizon horizon = QuestionHorizon.project,
  List<String> constraints = const <String>[],
}) {
  final now = DateTime.utc(2027, 1, 1);
  return ScientificArea(
    id: 'area-1',
    userId: 'user-1',
    name: 'Quantum Sensing',
    description: 'Diamond NV magnetometry and quantum metrology.',
    queryConfig: <String, dynamic>{
      'question_horizon': horizon.value,
      if (constraints.isNotEmpty) 'frontier_constraints': constraints,
    },
    lastSynthesizedAt: lastSynthesizedAt,
    createdAt: now,
    updatedAt: now,
  );
}

Work _makeWork(
  String id, {
  required String title,
  required DateTime publishedAt,
  String authorName = 'Ada Lovelace',
  Map<String, dynamic> metadata = const <String, dynamic>{},
}) {
  final now = DateTime.utc(2027, 1, 1);
  return Work(
    id: id,
    title: title,
    authors: <Author>[Author(name: authorName)],
    publishedAt: publishedAt,
    metadata: metadata,
    createdAt: now,
    updatedAt: now,
  );
}

IncludedPaperItem _makeIncludedPaper(
  String workId, {
  required DateTime analysisUpdatedAt,
  DateTime? publishedAt,
  int priority = 1,
  Map<String, dynamic> workMetadata = const <String, dynamic>{},
}) {
  final now = DateTime.utc(2027, 1, 1);
  final work = _makeWork(
    workId,
    title: 'Paper $workId',
    publishedAt: publishedAt ?? DateTime.utc(2025, 6, 1),
    metadata: workMetadata,
  );
  return IncludedPaperItem(
    candidate: AreaCandidate(
      id: 'cand-$workId',
      areaId: 'area-1',
      workId: workId,
      priority: priority,
      isSeed: priority == 1,
      decision: CandidateDecision.included,
      discoveredAt: now,
      work: work,
    ),
    analysis: PaperAnalysis(
      id: 'ana-$workId',
      areaId: 'area-1',
      workId: workId,
      status: AnalysisStatus.completed,
      analysisDepth: AnalysisDepth.fullText,
      createdAt: analysisUpdatedAt,
      updatedAt: analysisUpdatedAt,
      work: work,
    ),
  );
}

ScientificQuestion _makeQuestion({
  required String id,
  required String text,
  String? shortTitle,
  String? rationale,
  QuestionStatus status = QuestionStatus.open,
  double? impact,
  String? impactRationale,
  double? feasibility,
  String? feasibilityRationale,
  double momentum = 0.72,
  QuestionTierProfile? tierProfile = QuestionTierProfile.t1Core,
  QuestionArchetype? archetype = QuestionArchetype.foundationalGap,
  bool isPinned = false,
  String? unlockSummary,
  String? firstWedge,
  BridgeRecipe? bridgeRecipe,
  String? boundaryReason,
  List<QuestionEvidenceItem> evidence = const <QuestionEvidenceItem>[],
  List<QuestionLineageEdge> parentEdges = const <QuestionLineageEdge>[],
  List<QuestionLineageEdge> childEdges = const <QuestionLineageEdge>[],
  DateTime? createdAt,
  DateTime? updatedAt,
}) {
  final now = DateTime.utc(2026, 12, 15);
  return ScientificQuestion(
    id: id,
    areaId: 'area-1',
    questionText: text,
    shortTitle: shortTitle,
    rationale: rationale,
    status: status,
    momentumScore: momentum,
    impactScore: impact,
    impactRationale: impactRationale,
    feasibilityScore: feasibility,
    feasibilityRationale: feasibilityRationale,
    tierProfile: tierProfile,
    archetype: archetype,
    isPinned: isPinned,
    unlockSummary: unlockSummary,
    firstWedge: firstWedge,
    bridgeRecipe: bridgeRecipe,
    boundaryReason: boundaryReason,
    evidence: evidence,
    parentEdges: parentEdges,
    childEdges: childEdges,
    createdAt: createdAt ?? now,
    updatedAt: updatedAt ?? now,
  );
}

Widget _wrapTheme(Widget child, {required bool dark}) {
  return MaterialApp(
    theme: SkimTheme.light(),
    darkTheme: SkimTheme.dark(),
    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
    home: Scaffold(body: child),
  );
}

void main() {
  group('Shared pareto_layout parity', () {
    test('computeSharedParetoLayout keeps solo nodes at (0,0), pairs at ±0.052 horizontal, and rings at 0.064', () {
      final uniqueA = _makeQuestion(
        id: 'u-a',
        text: 'Unique 3.5/4',
        impact: 4.0,
        feasibility: 3.5,
        momentum: 0.9,
      );
      final uniqueB = _makeQuestion(
        id: 'u-b',
        text: 'Unique 4/4',
        impact: 4.0,
        feasibility: 4.0,
        momentum: 0.8,
      );
      final resolvedSame = _makeQuestion(
        id: 'r-1',
        text: 'Resolved at same coord',
        status: QuestionStatus.resolved,
        impact: 4.0,
        feasibility: 4.0,
      );
      final unscored = _makeQuestion(
        id: 'unscored',
        text: 'Unscored',
        impact: null,
        feasibility: null,
      );

      final noCollision = computeSharedParetoLayout(<ScientificQuestion>[
        uniqueA,
        uniqueB,
        resolvedSame,
        unscored,
      ]);
      expect(noCollision.offsetsById['u-a'], equals((dx: 0.0, dy: 0.0)));
      expect(noCollision.offsetsById['u-b'], equals((dx: 0.0, dy: 0.0)));
      expect(noCollision.offsetsById.containsKey('r-1'), isFalse);
      expect(noCollision.offsetsById.containsKey('unscored'), isFalse);
      expect(noCollision.collidingCenters, isEmpty);

      // Pair collision (including unsnapped values snapping to the same half-step).
      final c1 = _makeQuestion(
        id: 'c-1',
        text: 'Collider 1',
        impact: 4.5,
        feasibility: 3.5,
        momentum: 0.95,
      );
      final c2 = _makeQuestion(
        id: 'c-2',
        text: 'Collider 2',
        impact: 4.4,
        feasibility: 3.6,
        momentum: 0.70,
      );
      final c3 = _makeQuestion(
        id: 'c-3',
        text: 'Collider 3',
        impact: 4.5,
        feasibility: 3.5,
        momentum: 0.60,
      );
      final pair = computeSharedParetoLayout(<ScientificQuestion>[
        uniqueA,
        c1,
        c2,
      ]);
      final pairRepeat = computeSharedParetoLayout(<ScientificQuestion>[
        c2,
        uniqueA,
        c1,
      ]);
      expect(pair.offsetsById, equals(pairRepeat.offsetsById));
      expect(pair.collidingCenters, <ParetoPoint>[
        const ParetoPoint(feasibility: 3.5, impact: 4.5),
      ]);
      expect(pair.offsetsById['u-a'], equals((dx: 0.0, dy: 0.0)));
      expect(pair.offsetsById['c-1']!.dx, closeTo(-0.052, 1e-9));
      expect(pair.offsetsById['c-1']!.dy, 0.0);
      expect(pair.offsetsById['c-2']!.dx, closeTo(0.052, 1e-9));
      expect(pair.offsetsById['c-2']!.dy, 0.0);

      final triple = computeSharedParetoLayout(<ScientificQuestion>[
        c1,
        c2,
        c3,
      ]);
      expect(triple.collidingCenters, <ParetoPoint>[
        const ParetoPoint(feasibility: 3.5, impact: 4.5),
      ]);
      for (final id in const <String>['c-1', 'c-2', 'c-3']) {
        final off = triple.offsetsById[id]!;
        final radius = Offset(off.dx, off.dy).distance;
        expect(radius, closeTo(0.064, 1e-9));
      }
      expect(
        <ParetoOffset>{
          triple.offsetsById['c-1']!,
          triple.offsetsById['c-2']!,
          triple.offsetsById['c-3']!,
        }.length,
        3,
      );
    });

    test('evaluateParetoFrontier captures weak upper-envelope plateaus and axis extensions', () {
      final questions = <ScientificQuestion>[
        _makeQuestion(id: 'plateau-left', text: 'Plateau L', impact: 5, feasibility: 2, momentum: 0.8),
        _makeQuestion(id: 'plateau-right', text: 'Plateau R', impact: 5, feasibility: 4, momentum: 0.7),
        _makeQuestion(id: 'drop-right', text: 'Drop R', impact: 3, feasibility: 4, momentum: 0.65),
        _makeQuestion(id: 'dominated', text: 'Dominated', impact: 3, feasibility: 3, momentum: 0.9),
        _makeQuestion(
          id: 'resolved-hi',
          text: 'Resolved',
          status: QuestionStatus.resolved,
          impact: 5,
          feasibility: 5,
        ),
        _makeQuestion(id: 'unscored', text: 'Unscored', impact: null, feasibility: null),
      ];

      final eval = evaluateParetoFrontier(questions);
      expect(eval.strictNonDominatedIds, <String>{'plateau-right'});
      expect(
        eval.weakFrontierIds,
        <String>{'plateau-left', 'plateau-right', 'drop-right'},
      );
      expect(eval.frontierVertices, <ParetoPoint>[
        const ParetoPoint(feasibility: 2, impact: 5),
        const ParetoPoint(feasibility: 4, impact: 5),
        const ParetoPoint(feasibility: 4, impact: 3),
      ]);
      expect(
        eval.leftAxisExtensionStart,
        const ParetoPoint(feasibility: 1.0, impact: 5.0),
      );
      expect(
        eval.bottomAxisExtensionEnd,
        const ParetoPoint(feasibility: 4.0, impact: 1.0),
      );
    });

    test('assignCanonicalQuestionLabels assigns Q# across unscored+scored active and H# to historical', () {
      final qUnscoredTop = _makeQuestion(
        id: 'q-unscored',
        text: 'Legacy high momentum',
        momentum: 0.95,
        impact: null,
        feasibility: null,
      );
      final qScoredSecond = _makeQuestion(
        id: 'q-scored',
        text: 'Scored frontier node',
        momentum: 0.80,
        impact: 4.5,
        feasibility: 4.0,
      );
      final hDismissed = _makeQuestion(
        id: 'h-1',
        text: 'Dismissed boundary',
        status: QuestionStatus.dismissed,
        updatedAt: DateTime.utc(2026, 12, 20),
      );

      final labels = assignCanonicalQuestionLabels(<ScientificQuestion>[
        hDismissed,
        qScoredSecond,
        qUnscoredTop,
      ]);
      expect(labels.labelFor('q-unscored'), 'Q1');
      expect(labels.labelFor('q-scored'), 'Q2');
      expect(labels.labelFor('h-1'), 'H1');
    });

    test('sortRetrogradeEvidence orders ascending by workPublishedAt', () {
      final now = DateTime.utc(2027, 1, 1);
      final e2026 = QuestionEvidenceItem(
        id: 'e-2026',
        questionId: 'q1',
        areaId: 'area-1',
        workId: 'w-2026',
        evidenceRole: EvidenceRole.supports,
        findingNote: '2026 follow-up',
        createdAt: now,
        updatedAt: now,
        work: _makeWork('w-2026', title: 'Later', publishedAt: DateTime.utc(2026, 5, 1)),
      );
      final e2021 = QuestionEvidenceItem(
        id: 'e-2021',
        questionId: 'q1',
        areaId: 'area-1',
        workId: 'w-2021',
        evidenceRole: EvidenceRole.motivates,
        findingNote: '2021 foundation',
        createdAt: now,
        updatedAt: now,
        work: _makeWork('w-2021', title: 'Earliest', publishedAt: DateTime.utc(2021, 2, 10)),
      );
      final e2023 = QuestionEvidenceItem(
        id: 'e-2023',
        questionId: 'q1',
        areaId: 'area-1',
        workId: 'w-2023',
        evidenceRole: EvidenceRole.complicates,
        findingNote: '2023 anomaly',
        createdAt: now,
        updatedAt: now,
        work: _makeWork('w-2023', title: 'Middle', publishedAt: DateTime.utc(2023, 8, 20)),
      );

      final sorted = sortRetrogradeEvidence(<QuestionEvidenceItem>[
        e2026,
        e2021,
        e2023,
      ]);
      expect(sorted.map((QuestionEvidenceItem e) => e.id).toList(), <String>[
        'e-2021',
        'e-2023',
        'e-2026',
      ]);
    });
  });

  for (final dark in <bool>[false, true]) {
    final modeLabel = dark ? 'dark' : 'light';

    group('AreaParetoFrontierChart ($modeLabel)', () {
      testWidgets('renders hover inspection card and unscored legacy tray', (
        WidgetTester tester,
      ) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final qCore = _makeQuestion(
          id: 'q-core',
          shortTitle: 'Room-temp NV coherence',
          text: 'Can NV spin coherence exceed 10 ms at room temp in isotopically pure diamond?',
          impact: 5,
          feasibility: 2,
          momentum: 0.88,
          isPinned: true,
          tierProfile: QuestionTierProfile.t1Core,
          archetype: QuestionArchetype.foundationalGap,
          unlockSummary: 'Unlocks single-protein ambient NMR.',
          firstWedge: 'Compare CPMG-N scaling on isotopically pure diamond.',
        );
        final qT2 = _makeQuestion(
          id: 'q-t2',
          text: 'Can ML dynamical decoupling transfer to NV ensembles?',
          impact: 3,
          feasibility: 5,
          momentum: 0.65,
          tierProfile: QuestionTierProfile.t2Outward,
          archetype: QuestionArchetype.methodTransfer,
        );
        final qLegacy = _makeQuestion(
          id: 'q-legacy',
          shortTitle: 'Legacy unscored probe',
          text: 'Legacy unscored question pending xhigh update',
          momentum: 0.95,
          impact: null,
          feasibility: null,
        );

        await tester.pumpWidget(
          _wrapTheme(
            AreaParetoFrontierChart(
              questions: <ScientificQuestion>[qCore, qT2, qLegacy],
              gaugeMax: 1.0,
              onRunSynthesis: () {},
            ),
            dark: dark,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Unscored Legacy Questions (1)'), findsOneWidget);
        // Canonical Q1 belongs to highest-momentum active question even though unscored.
        expect(find.text('[Q1] Legacy unscored probe'), findsOneWidget);

        final nodeFinder = find.byKey(const ValueKey<String>('pareto_node_q-core'));
        expect(nodeFinder, findsOneWidget);
        expect(find.descendant(of: nodeFinder, matching: find.text('Q2')), findsOneWidget);

        final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);
        await gesture.moveTo(tester.getCenter(nodeFinder));
        await tester.pumpAndSettle();

        final hoverCard = find.byKey(const ValueKey<String>('pareto_hover_card'));
        expect(hoverCard, findsOneWidget);
        expect(
          find.descendant(
            of: hoverCard,
            matching: find.text('[Q2] Room-temp NV coherence'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: hoverCard,
            matching: find.text(qCore.questionText),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: hoverCard, matching: find.text('Impact 5/5')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: hoverCard, matching: find.text('Feasibility 2/5')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: hoverCard,
            matching: find.textContaining('Unlocks single-protein ambient NMR.'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: hoverCard,
            matching: find.textContaining('Compare CPMG-N scaling'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: hoverCard, matching: find.text('Foundational gap')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: hoverCard, matching: find.text('T1 Core')),
          findsOneWidget,
        );
      });

      testWidgets('2-node bridge mode opens Synthesize Bridge Wedge and saves payload', (
        WidgetTester tester,
      ) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final qA = _makeQuestion(
          id: 'q-a',
          text: 'T1 high-impact coherence question',
          impact: 5,
          feasibility: 2,
          tierProfile: QuestionTierProfile.t1Core,
        );
        final qB = _makeQuestion(
          id: 'q-b',
          text: 'T2 feasible adaptive control question',
          impact: 3,
          feasibility: 5,
          tierProfile: QuestionTierProfile.t2Outward,
        );

        String? savedQuestion;
        String? savedShortTitle;
        String? savedChassis;
        String? savedIntrusion;
        String? savedDropped;
        String? savedWedge;
        double? savedImpact;
        double? savedFeasibility;

        await tester.pumpWidget(
          _wrapTheme(
            AreaParetoFrontierChart(
              questions: <ScientificQuestion>[qA, qB],
              gaugeMax: 1.0,
              onSeedBridgeChat: (_, __) {},
              onSaveBridge: ({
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
              }) async {
                savedQuestion = questionText;
                savedShortTitle = shortTitle;
                savedChassis = t1Chassis;
                savedIntrusion = t2Intrusion;
                savedDropped = droppedLeap;
                savedWedge = firstWedge;
                savedImpact = impactScore;
                savedFeasibility = feasibilityScore;
              },
            ),
            dark: dark,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Bridge 2 Questions'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey<String>('pareto_node_q-a')));
        await tester.pumpAndSettle();
        expect(find.text('1 selected — pick a second node'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey<String>('pareto_node_q-b')));
        await tester.pumpAndSettle();

        expect(find.text('Synthesize Bridge Wedge'), findsWidgets);
        // Default midpoint + 0.5 for (5, 2) and (3, 5) => I=4.5, F=4.
        expect(find.text('Impact: 4.5 / 5'), findsOneWidget);
        expect(find.text('Feasibility: 4 / 5'), findsOneWidget);

        final impactSliderFinder =
            find.byKey(const ValueKey<String>('bridge_impact_slider'));
        final feasSliderFinder =
            find.byKey(const ValueKey<String>('bridge_feasibility_slider'));
        expect(tester.widget<Slider>(impactSliderFinder).divisions, 8);
        expect(tester.widget<Slider>(feasSliderFinder).divisions, 8);

        // Select half-step values directly via Slider.onChanged (3.5 / 4.5).
        tester.widget<Slider>(impactSliderFinder).onChanged?.call(3.5);
        tester.widget<Slider>(feasSliderFinder).onChanged?.call(4.5);
        await tester.pumpAndSettle();
        expect(find.text('Impact: 3.5 / 5'), findsOneWidget);
        expect(find.text('Feasibility: 4.5 / 5'), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey<String>('bridge_short_title_input')),
          'Adaptive NV wedge',
        );
        await tester.enterText(
          find.byKey(const ValueKey<String>('bridge_question_input')),
          'Use adaptive control on existing NV coherence chassis',
        );
        await tester.enterText(
          find.byKey(const ValueKey<String>('bridge_dropped_leap_input')),
          'Drop cryogenic material redesign',
        );
        await tester.enterText(
          find.byKey(const ValueKey<String>('bridge_first_wedge_input')),
          'Run 1-day simulation against baseline XY8',
        );

        final bridgeSaveBtn =
            find.byKey(const ValueKey<String>('bridge_save_button'));
        await tester.ensureVisible(bridgeSaveBtn);
        await tester.pumpAndSettle();
        await tester.tap(bridgeSaveBtn);
        await tester.pumpAndSettle();

        expect(savedShortTitle, 'Adaptive NV wedge');
        expect(savedQuestion, 'Use adaptive control on existing NV coherence chassis');
        expect(savedChassis, qA.questionText);
        expect(savedIntrusion, qB.questionText);
        expect(savedDropped, 'Drop cryogenic material redesign');
        expect(savedWedge, 'Run 1-day simulation against baseline XY8');
        expect(savedImpact, 3.5);
        expect(savedFeasibility, 4.5);
      });

      testWidgets('formats 4.5 vs 4 badges, initializes (4,3)+(2,5) bridge to (3.5,4.5), and supports Adjust Scores (±0.5)', (
        WidgetTester tester,
      ) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final q1 = _makeQuestion(
          id: 'q-1',
          text: 'Half-step scored question',
          impact: 4.5,
          feasibility: 4.0,
        );
        final q2 = _makeQuestion(
          id: 'q-2',
          text: 'Bridge parent A',
          impact: 4.0,
          feasibility: 3.0,
        );
        final q3 = _makeQuestion(
          id: 'q-3',
          text: 'Bridge parent B',
          impact: 2.0,
          feasibility: 5.0,
        );

        ScientificQuestion? updatedQuestion;
        double? updatedImpact;
        double? updatedFeasibility;

        await tester.pumpWidget(
          _wrapTheme(
            AreaParetoFrontierChart(
              questions: <ScientificQuestion>[q1, q2, q3],
              gaugeMax: 1.0,
              onUpdateScores: (
                ScientificQuestion q,
                double impact,
                double feasibility,
              ) async {
                updatedQuestion = q;
                updatedImpact = impact;
                updatedFeasibility = feasibility;
              },
            ),
            dark: dark,
          ),
        );
        await tester.pumpAndSettle();

        // Hull chip displays formatted 4.5 vs 4 (no trailing .0).
        expect(find.textContaining('I4.5/F4'), findsOneWidget);

        // Standalone tap (onSelectQuestion == null) opens inspection sheet.
        await tester.tap(find.byKey(const ValueKey<String>('pareto_node_q-1')));
        await tester.pumpAndSettle();

        expect(find.text('Impact 4.5/5'), findsOneWidget);
        expect(find.text('Feasibility 4/5'), findsOneWidget);
        final adjustBtn =
            find.byKey(const ValueKey<String>('pareto_adjust_scores_button'));
        expect(adjustBtn, findsOneWidget);

        await tester.tap(adjustBtn);
        await tester.pumpAndSettle();

        final adjustImpact =
            find.byKey(const ValueKey<String>('adjust_impact_slider'));
        final adjustFeas =
            find.byKey(const ValueKey<String>('adjust_feasibility_slider'));
        expect(tester.widget<Slider>(adjustImpact).divisions, 8);
        expect(tester.widget<Slider>(adjustFeas).divisions, 8);

        tester.widget<Slider>(adjustImpact).onChanged?.call(3.5);
        tester.widget<Slider>(adjustFeas).onChanged?.call(4.5);
        await tester.pumpAndSettle();
        expect(find.text('Impact: 3.5 / 5'), findsOneWidget);
        expect(find.text('Feasibility: 4.5 / 5'), findsOneWidget);

        await tester
            .tap(find.byKey(const ValueKey<String>('adjust_scores_save_button')));
        await tester.pumpAndSettle();

        expect(updatedQuestion?.id, 'q-1');
        expect(updatedImpact, 3.5);
        expect(updatedFeasibility, 4.5);

        // Check default bridge init for (I=4, F=3) and (I=2, F=5) => (I=3.5, F=4.5).
        await tester.tap(find.text('Bridge 2 Questions'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('pareto_node_q-2')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('pareto_node_q-3')));
        await tester.pumpAndSettle();

        expect(find.text('Impact: 3.5 / 5'), findsOneWidget);
        expect(find.text('Feasibility: 4.5 / 5'), findsOneWidget);
      });
    });

    group('FrontierHorizonSheet & QuestionGenealogyView ($modeLabel)', () {
      testWidgets('FrontierHorizonSheet edits horizon, rules, and shows dismissed boundaries', (
        WidgetTester tester,
      ) async {
        QuestionHorizon? savedHorizon;
        List<String>? savedConstraints;

        final area = _makeArea(
          horizon: QuestionHorizon.project,
          constraints: const <String>['No purely clinical protocols'],
        );
        final dismissed = _makeQuestion(
          id: 'q-d1',
          text: 'Out of scope MRI coil design',
          status: QuestionStatus.dismissed,
          boundaryReason: 'Different modality',
        );

        await tester.pumpWidget(
          _wrapTheme(
            FrontierHorizonSheet(
              area: area,
              dismissedQuestions: <ScientificQuestion>[dismissed],
              onSave: ({
                required QuestionHorizon horizon,
                required List<String> frontierConstraints,
              }) async {
                savedHorizon = horizon;
                savedConstraints = frontierConstraints;
              },
            ),
            dark: dark,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Out of scope MRI coil design'), findsOneWidget);
        expect(find.text('Boundary reason: Different modality'), findsOneWidget);

        await tester.tap(find.text('Program'));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey<String>('frontier_constraint_input')),
          'Focus on ambient temperature',
        );
        await tester.tap(find.text('Add'));
        await tester.pumpAndSettle();

        final saveButton =
            find.byKey(const ValueKey<String>('frontier_horizon_save_button'));
        await tester.ensureVisible(saveButton);
        await tester.tap(saveButton);
        await tester.pumpAndSettle();

        expect(savedHorizon, QuestionHorizon.program);
        expect(
          savedConstraints,
          containsAll(<String>[
            'No purely clinical protocols',
            'Focus on ambient temperature',
          ]),
        );
      });

      testWidgets('QuestionGenealogyView hides archived components until toggled, shows Q#/H# + edge pills, and zooms', (
        WidgetTester tester,
      ) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final now = DateTime.utc(2026, 12, 1);
        final parent = _makeQuestion(
          id: 'p1',
          shortTitle: 'Retired split parent',
          text: 'Full text of the parent retired by split',
          status: QuestionStatus.split,
          childEdges: <QuestionLineageEdge>[
            QuestionLineageEdge(
              id: 'edge-1',
              areaId: 'area-1',
              parentQuestionId: 'p1',
              childQuestionId: 'c1',
              relationType: LineageRelationType.splitInto,
              rationale: 'Refined into two sub-problems',
              createdAt: now,
            ),
          ],
        );
        final child = _makeQuestion(
          id: 'c1',
          shortTitle: 'Active child node',
          text: 'Full verbatim question for the active child question',
          status: QuestionStatus.active,
          impact: 4.5,
          feasibility: 4.0,
          parentEdges: <QuestionLineageEdge>[
            QuestionLineageEdge(
              id: 'edge-1',
              areaId: 'area-1',
              parentQuestionId: 'p1',
              childQuestionId: 'c1',
              relationType: LineageRelationType.splitInto,
              rationale: 'Refined into two sub-problems',
              createdAt: now,
            ),
          ],
        );
        final dismissedSolo = _makeQuestion(
          id: 'd1',
          shortTitle: 'Disconnected dismissed',
          text: 'Disconnected dismissed question',
          status: QuestionStatus.dismissed,
        );

        await tester.pumpWidget(
          _wrapTheme(
            QuestionGenealogyView(
              questions: <ScientificQuestion>[parent, child, dismissedSolo],
            ),
            dark: dark,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Retired split parent'), findsOneWidget);
        expect(find.text('Active child node'), findsOneWidget);
        expect(find.text('Q1'), findsOneWidget);
        expect(find.text('I4.5/F4'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('genealogy_edge_pill_p1_c1')),
          findsOneWidget,
        );
        expect(find.text('Disconnected dismissed'), findsNothing);

        // Verify zoom controls resize the canvas container.
        final zoomBoxFinder =
            find.byKey(const ValueKey<String>('genealogy_zoom_container'));
        final width100 = tester.getSize(zoomBoxFinder).width;
        await tester.tap(find.byKey(const ValueKey<String>('genealogy_zoom_125')));
        await tester.pumpAndSettle();
        final width125 = tester.getSize(zoomBoxFinder).width;
        expect(width125, closeTo(width100 * 1.25, 0.5));

        await tester.tap(find.byKey(const ValueKey<String>('genealogy_zoom_75')));
        await tester.pumpAndSettle();
        final width75 = tester.getSize(zoomBoxFinder).width;
        expect(width75, closeTo(width100 * 0.75, 0.5));

        await tester.tap(find.byKey(const ValueKey<String>('genealogy_zoom_reset')));
        await tester.pumpAndSettle();
        expect(tester.getSize(zoomBoxFinder).width, closeTo(width100, 0.5));

        // Detail sheet shows [Q1] displayTitle + full verbatim questionText + I4.5/F4.
        await tester.tap(find.text('Active child node'));
        await tester.pumpAndSettle();
        expect(find.text('[Q1] Active child node'), findsOneWidget);
        expect(
          find.text('Full verbatim question for the active child question'),
          findsOneWidget,
        );
        expect(find.text('I4.5/F4'), findsNWidgets(2));
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        await tester.tap(find.textContaining('Show full archive'));
        await tester.pumpAndSettle();
        expect(find.text('Disconnected dismissed'), findsOneWidget);
      });
    });

    group('QuestionsScreen ($modeLabel)', () {
      testWidgets('supports progressive disclosure, PDF export button, Q# parity, Expand/Collapse all, mismatch badge, and click-to-expand from Pareto Map', (
        WidgetTester tester,
      ) async {
        tester.view.physicalSize = const Size(1400, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final watermark = DateTime.utc(2026, 12, 10);
        final area = _makeArea(lastSynthesizedAt: watermark);
        final papers = <IncludedPaperItem>[
          _makeIncludedPaper(
            'w-old',
            publishedAt: DateTime.utc(2022, 3, 1),
            analysisUpdatedAt: DateTime.utc(2026, 12, 15),
          ),
          _makeIncludedPaper(
            'w-new',
            publishedAt: DateTime.utc(2026, 9, 1),
            analysisUpdatedAt: DateTime.utc(2026, 12, 20),
            workMetadata: <String, dynamic>{
              'fulltext_match': <String, dynamic>{
                'status': 'mismatch',
                'reason': 'DOI in PDF belongs to a different paper',
              },
            },
          ),
        ];

        final evNew = QuestionEvidenceItem(
          id: 'ev-new',
          questionId: 'q1',
          areaId: 'area-1',
          workId: 'w-new',
          evidenceRole: EvidenceRole.supports,
          findingNote: 'Later confirmation finding',
          createdAt: DateTime.utc(2026, 12, 20),
          updatedAt: DateTime.utc(2026, 12, 21),
          work: papers[1].work,
          corpusTier: CorpusTier.peripheralBridging,
        );
        final evOld = QuestionEvidenceItem(
          id: 'ev-old',
          questionId: 'q1',
          areaId: 'area-1',
          workId: 'w-old',
          evidenceRole: EvidenceRole.motivates,
          findingNote: 'Earlier baseline finding',
          createdAt: DateTime.utc(2026, 12, 15),
          updatedAt: DateTime.utc(2026, 12, 21),
          work: papers[0].work,
          corpusTier: CorpusTier.coreAnchor,
        );

        final qUnscored = _makeQuestion(
          id: 'q0',
          shortTitle: 'Unscored anchor',
          text: 'Legacy unscored question occupying Q1 slot',
          momentum: 0.92,
          impact: null,
          feasibility: null,
        );
        final q1 = _makeQuestion(
          id: 'q1',
          shortTitle: 'Hybrid NV control bridge',
          text: 'Can adaptive pulse sequences yield room-temperature NV biosensing without cryogenic cavities?',
          rationale: 'Bridges T1 ambient arrays with T2 adaptive control.',
          impact: 4.5,
          impactRationale: 'High biosensing SNR breakthrough.',
          feasibility: 4.0,
          feasibilityRationale: 'Uses existing room-temp hardware.',
          momentum: 0.73,
          isPinned: true,
          tierProfile: QuestionTierProfile.t1T2Bridge,
          archetype: QuestionArchetype.paretoBridge,
          unlockSummary: 'Enables room-temperature biosensing',
          firstWedge: 'Benchmark on 10 NV centers',
          bridgeRecipe: const BridgeRecipe(
            t1Chassis: 'Room-temp NV array',
            t2Intrusion: 'Adaptive pulse sequence',
            droppedLeap: 'Cryogenic cavity',
          ),
          // Deliberately pass out of chronological order.
          evidence: <QuestionEvidenceItem>[evNew, evOld],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: <Override>[
              areasProvider.overrideWith(
                (Ref ref) async => <ScientificArea>[area],
              ),
              includedPapersProvider('area-1').overrideWith(
                (Ref ref) async => papers,
              ),
              questionsProvider('area-1').overrideWith(
                (Ref ref) async => <ScientificQuestion>[q1, qUnscored],
              ),
              areaPipelineJobProvider('area-1').overrideWithValue(null),
              userLlmSettingsProvider.overrideWith(
                (Ref ref) async => UserLlmSettings.empty('user-1'),
              ),
              areaChatSessionsProvider(
                const ChatSessionsQuery(areaId: 'area-1', chatKind: 'frontier'),
              ).overrideWith(
                (Ref ref) async => const <AreaChatSession>[],
              ),
            ],
            child: _wrapTheme(QuestionsScreen(area: area), dark: dark),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('frontier_export_pdf_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('readiness_watermark_banner')),
          findsOneWidget,
        );
        expect(
          find.textContaining('+2 newly analyzed papers since last synthesis'),
          findsOneWidget,
        );
        expect(find.text('2 / 20 Active · 1 Pinned'), findsOneWidget);
        expect(find.text('Horizon: Project'), findsOneWidget);
        expect(find.text('Q1'), findsOneWidget);
        expect(find.text('Q2'), findsOneWidget);
        expect(find.text('0.73'), findsOneWidget);
        expect(find.text('Impact 4.5/5'), findsOneWidget);
        expect(find.text('Feasibility 4/5'), findsOneWidget);

        // Collapsed card shows scannable shortTitle and hides heavy expanded details.
        expect(find.text('Hybrid NV control bridge'), findsOneWidget);
        expect(find.text('T1 Chassis: Room-temp NV array'), findsNothing);
        expect(find.text('Edit Title'), findsNothing);

        // Expand all button reveals expanded content across cards.
        final expandAllBtn = find.byKey(
          const ValueKey<String>('frontier_expand_collapse_all_button'),
        );
        await tester.tap(expandAllBtn);
        await tester.pumpAndSettle();
        expect(find.text('Collapse all'), findsOneWidget);
        expect(find.text('T1 Chassis: Room-temp NV array'), findsOneWidget);
        expect(find.text('High biosensing SNR breakthrough.'), findsOneWidget);
        expect(find.text('Uses existing room-temp hardware.'), findsOneWidget);
        expect(find.text('Edit Title'), findsWidgets);
        expect(find.byType(FulltextMismatchBadge), findsOneWidget);

        // Retrograde published_at ordering inside expanded card.
        final oldPos = tester.getTopLeft(find.text('Earlier baseline finding')).dy;
        final newPos = tester.getTopLeft(find.text('Later confirmation finding')).dy;
        expect(oldPos, lessThan(newPos));

        // Adjust Scores (±0.5) dialog still uses divisions: 8 sliders.
        final adjustButtons = find.text('Adjust Scores (±0.5)');
        await tester.ensureVisible(adjustButtons.last);
        await tester.pumpAndSettle();
        await tester.tap(adjustButtons.last);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Slider>(
                find.byKey(const ValueKey<String>('adjust_impact_slider')),
              )
              .divisions,
          8,
        );
        expect(
          tester
              .widget<Slider>(
                find.byKey(const ValueKey<String>('adjust_feasibility_slider')),
              )
              .divisions,
          8,
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        // Collapse all collapses already-mounted cards cleanly.
        await tester.ensureVisible(expandAllBtn);
        await tester.pumpAndSettle();
        await tester.tap(expandAllBtn);
        await tester.pumpAndSettle();
        expect(find.text('Expand all'), findsOneWidget);
        expect(find.text('T1 Chassis: Room-temp NV array'), findsNothing);

        // Type a search query that hides q1, switch to Pareto Map, tap Q2 node:
        // must clear search, switch back to list, and auto-expand q1!
        await tester.enterText(find.byType(TextField).first, 'unscored');
        await tester.pumpAndSettle();
        expect(find.text('Hybrid NV control bridge'), findsNothing);

        await tester.tap(find.text('Pareto Map'));
        await tester.pumpAndSettle();
        expect(find.byType(AreaParetoFrontierChart), findsOneWidget);
        final paretoQ1Node = find.byKey(const ValueKey<String>('pareto_node_q1'));
        expect(paretoQ1Node, findsOneWidget);
        // Same canonical Q2 label on Pareto Map as in Frontier List!
        expect(
          find.descendant(of: paretoQ1Node, matching: find.text('Q2')),
          findsOneWidget,
        );

        await tester.tap(paretoQ1Node);
        await tester.pumpAndSettle();
        expect(find.text('Hybrid NV control bridge'), findsOneWidget);
        expect(find.text('T1 Chassis: Room-temp NV array'), findsOneWidget);

        // Switch to Genealogy DAG and verify canonical Q2 label matches too.
        await tester.tap(find.text('Genealogy DAG'));
        await tester.pumpAndSettle();
        expect(find.byType(QuestionGenealogyView), findsOneWidget);
        expect(find.text('Q2'), findsOneWidget);
      });
    });
  }
}
