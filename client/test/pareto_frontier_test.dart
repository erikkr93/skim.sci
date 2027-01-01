import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skim_sci/models/skim_models.dart';
import 'package:skim_sci/providers/skim_providers.dart';
import 'package:skim_sci/screens/questions_screen.dart';
import 'package:skim_sci/theme/skim_theme.dart';
import 'package:skim_sci/widgets/area_pareto_frontier_chart.dart';
import 'package:skim_sci/widgets/frontier_horizon_sheet.dart';
import 'package:skim_sci/widgets/question_genealogy_view.dart';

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
}) {
  final now = DateTime.utc(2027, 1, 1);
  return Work(
    id: id,
    title: title,
    authors: <Author>[Author(name: authorName)],
    publishedAt: publishedAt,
    createdAt: now,
    updatedAt: now,
  );
}

IncludedPaperItem _makeIncludedPaper(
  String workId, {
  required DateTime analysisUpdatedAt,
  DateTime? publishedAt,
  int priority = 1,
}) {
  final now = DateTime.utc(2027, 1, 1);
  final work = _makeWork(
    workId,
    title: 'Paper $workId',
    publishedAt: publishedAt ?? DateTime.utc(2025, 6, 1),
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
  QuestionStatus status = QuestionStatus.open,
  int? impact,
  int? feasibility,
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
}) {
  final now = DateTime.utc(2026, 12, 15);
  return ScientificQuestion(
    id: id,
    areaId: 'area-1',
    questionText: text,
    status: status,
    momentumScore: momentum,
    impactScore: impact,
    feasibilityScore: feasibility,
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
    createdAt: now,
    updatedAt: now,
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
  group('Pareto hull & deterministic jitter', () {
    test('paretoMicroJitter is deterministic, bounded, and separates distinct IDs', () {
      final a1 = paretoMicroJitter('q-alpha');
      final a2 = paretoMicroJitter('q-alpha');
      expect(a1, equals(a2));
      expect(a1.dx.abs(), lessThanOrEqualTo(kParetoMaxJitter));
      expect(a1.dy.abs(), lessThanOrEqualTo(kParetoMaxJitter));

      final ids = <String>['q1', 'q2', 'q3', 'q4', 'q5', 'q-alpha', 'q-beta'];
      final seen = <Offset>{};
      for (final id in ids) {
        final j = paretoMicroJitter(id);
        expect(j.dx.abs(), lessThanOrEqualTo(kParetoMaxJitter));
        expect(j.dy.abs(), lessThanOrEqualTo(kParetoMaxJitter));
        seen.add(j);
      }
      expect(seen.length, ids.length);
    });

    test('extractSortedParetoHull selects non-dominated active questions sorted by feasibility', () {
      final questions = <ScientificQuestion>[
        _makeQuestion(id: 'q1', text: 'Moonshot', impact: 5, feasibility: 2, momentum: 0.8),
        _makeQuestion(id: 'q2', text: 'Balanced', impact: 4, feasibility: 4, momentum: 0.7),
        _makeQuestion(id: 'q3', text: 'QuickWin', impact: 2, feasibility: 5, momentum: 0.6),
        _makeQuestion(id: 'q4', text: 'Dominated', impact: 3, feasibility: 3, momentum: 0.9),
        _makeQuestion(
          id: 'q5',
          text: 'ResolvedHigh',
          status: QuestionStatus.resolved,
          impact: 5,
          feasibility: 5,
        ),
        _makeQuestion(id: 'q6', text: 'Unscored', impact: null, feasibility: null),
      ];

      final hull = ScientificQuestion.extractSortedParetoHull(questions);
      expect(hull.map((ScientificQuestion q) => q.id).toList(), <String>[
        'q1',
        'q2',
        'q3',
      ]);
      final flagged = ScientificQuestion.computeParetoHullFlags(questions);
      expect(
        flagged.firstWhere((ScientificQuestion q) => q.id == 'q4').isParetoNonDominated,
        isFalse,
      );
      expect(
        flagged.firstWhere((ScientificQuestion q) => q.id == 'q5').isParetoNonDominated,
        isFalse,
      );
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
          text: 'Can NV spin coherence exceed 10 ms at room temp?',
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
          text: 'Legacy unscored question pending xhigh update',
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
        expect(find.text('Legacy unscored question pending xhigh update'), findsOneWidget);

        final nodeFinder = find.byKey(const ValueKey<String>('pareto_node_q-core'));
        expect(nodeFinder, findsOneWidget);

        final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);
        await gesture.moveTo(tester.getCenter(nodeFinder));
        await tester.pumpAndSettle();

        final hoverCard = find.byKey(const ValueKey<String>('pareto_hover_card'));
        expect(hoverCard, findsOneWidget);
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
        String? savedChassis;
        String? savedIntrusion;
        String? savedDropped;
        String? savedWedge;
        int? savedImpact;
        int? savedFeasibility;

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
                required String t1Chassis,
                required String t2Intrusion,
                required String droppedLeap,
                required String firstWedge,
                required int impactScore,
                required int feasibilityScore,
                String? unlockSummary,
                String? rationale,
              }) async {
                savedQuestion = questionText;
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

        await tester.tap(find.byKey(const ValueKey<String>('bridge_save_button')));
        await tester.pumpAndSettle();

        expect(savedQuestion, 'Use adaptive control on existing NV coherence chassis');
        expect(savedChassis, qA.questionText);
        expect(savedIntrusion, qB.questionText);
        expect(savedDropped, 'Drop cryogenic material redesign');
        expect(savedWedge, 'Run 1-day simulation against baseline XY8');
        expect(savedImpact, 5);
        expect(savedFeasibility, 5);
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

      testWidgets('QuestionGenealogyView hides archived components until toggled', (
        WidgetTester tester,
      ) async {
        final now = DateTime.utc(2026, 12, 1);
        final parent = _makeQuestion(
          id: 'p1',
          text: 'Parent retired by split',
          status: QuestionStatus.split,
          childEdges: <QuestionLineageEdge>[
            QuestionLineageEdge(
              id: 'edge-1',
              areaId: 'area-1',
              parentQuestionId: 'p1',
              childQuestionId: 'c1',
              relationType: LineageRelationType.splitInto,
              createdAt: now,
            ),
          ],
        );
        final child = _makeQuestion(
          id: 'c1',
          text: 'Active child question',
          status: QuestionStatus.active,
          parentEdges: <QuestionLineageEdge>[
            QuestionLineageEdge(
              id: 'edge-1',
              areaId: 'area-1',
              parentQuestionId: 'p1',
              childQuestionId: 'c1',
              relationType: LineageRelationType.splitInto,
              createdAt: now,
            ),
          ],
        );
        final dismissedSolo = _makeQuestion(
          id: 'd1',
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

        expect(find.text('Parent retired by split'), findsOneWidget);
        expect(find.text('Active child question'), findsOneWidget);
        expect(find.text('Disconnected dismissed question'), findsNothing);

        await tester.tap(find.textContaining('Show full archive'));
        await tester.pumpAndSettle();
        expect(find.text('Disconnected dismissed question'), findsOneWidget);
      });
    });

    group('QuestionsScreen ($modeLabel)', () {
      testWidgets('shows readiness banner, 2-decimal momentum, retrograde spine, and switches views', (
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

        final q1 = _makeQuestion(
          id: 'q1',
          text: 'Hybrid NV control bridge question',
          impact: 4,
          feasibility: 4,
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
                (Ref ref) async => ScientificQuestion.computeParetoHullFlags(
                  <ScientificQuestion>[q1],
                ),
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
          find.byKey(const ValueKey<String>('readiness_watermark_banner')),
          findsOneWidget,
        );
        expect(
          find.textContaining('+2 newly analyzed papers since last synthesis'),
          findsOneWidget,
        );
        expect(find.text('1 / 20 Active · 1 Pinned'), findsOneWidget);
        expect(find.text('Horizon: Project'), findsOneWidget);
        expect(find.text('0.73'), findsOneWidget);
        expect(find.text('T1 Chassis: Room-temp NV array'), findsOneWidget);

        // Expand card to verify retrograde published_at ordering.
        await tester.tap(find.text('Hybrid NV control bridge question'));
        await tester.pumpAndSettle();
        final oldPos = tester.getTopLeft(find.text('Earlier baseline finding')).dy;
        final newPos = tester.getTopLeft(find.text('Later confirmation finding')).dy;
        expect(oldPos, lessThan(newPos));

        // Switch to Pareto Map & Genealogy DAG.
        await tester.tap(find.text('Pareto Map'));
        await tester.pumpAndSettle();
        expect(find.byType(AreaParetoFrontierChart), findsOneWidget);

        await tester.tap(find.text('Genealogy DAG'));
        await tester.pumpAndSettle();
        expect(find.byType(QuestionGenealogyView), findsOneWidget);
      });
    });
  }
}
