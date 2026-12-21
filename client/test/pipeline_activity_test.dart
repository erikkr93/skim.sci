import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skim_sci/models/skim_models.dart';
import 'package:skim_sci/providers/skim_providers.dart';
import 'package:skim_sci/theme/skim_theme.dart';
import 'package:skim_sci/widgets/pipeline_activity_banner.dart';
import 'package:skim_sci/widgets/status_badges.dart';

ScientificArea _makeArea({
  String id = 'area-1',
  String name = 'Quantum Optics',
}) {
  final now = DateTime.utc(2026, 12, 21, 12, 0, 0);
  return ScientificArea(
    id: id,
    userId: 'user-1',
    name: name,
    description: 'Test area',
    createdAt: now,
    updatedAt: now,
  );
}

IncludedPaperItem _makeIncludedPaper({
  required String areaId,
  required String workId,
  required AnalysisStatus status,
  DateTime? updatedAt,
}) {
  final now = updatedAt ?? DateTime.utc(2026, 12, 21, 12, 0, 0);
  return IncludedPaperItem(
    candidate: AreaCandidate(
      id: 'cand-$workId',
      areaId: areaId,
      workId: workId,
      decision: CandidateDecision.included,
      discoveredAt: now,
    ),
    analysis: PaperAnalysis(
      id: 'ana-$workId',
      areaId: areaId,
      workId: workId,
      status: status,
      createdAt: now,
      updatedAt: now,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PipelineJobKind & ActivePipelineJob', () {
    test('PipelineJobKind.fromMode maps known modes and falls back to runDaily',
        () {
      expect(PipelineJobKind.fromMode('scan'), PipelineJobKind.scan);
      expect(PipelineJobKind.fromMode(' SCAN '), PipelineJobKind.scan);
      expect(PipelineJobKind.fromMode('analyze'), PipelineJobKind.analyze);
      expect(
        PipelineJobKind.fromMode('Analyze'),
        PipelineJobKind.analyze,
      );
      expect(
        PipelineJobKind.fromMode('synthesize'),
        PipelineJobKind.synthesize,
      );
      expect(
        PipelineJobKind.fromMode('run_daily'),
        PipelineJobKind.runDaily,
      );
      expect(PipelineJobKind.fromMode(''), PipelineJobKind.runDaily);
      expect(PipelineJobKind.fromMode('unknown'), PipelineJobKind.runDaily);
    });

    test('ActivePipelineJob exposes accurate lifecycle and kind flags', () {
      final started = DateTime.utc(2026, 12, 21, 12, 0, 0);
      final scanJob = ActivePipelineJob(
        id: 'j1',
        areaId: 'a1',
        areaName: 'Optics',
        kind: PipelineJobKind.scan,
        label: 'Scanning literature',
        startedAt: started,
      );
      expect(scanJob.isRunning, isTrue);
      expect(scanJob.isCompleted, isFalse);
      expect(scanJob.isScanLike, isTrue);
      expect(scanJob.isAnalyzeLike, isFalse);
      expect(scanJob.isSynthesize, isFalse);

      final dailyJob = ActivePipelineJob(
        id: 'j2',
        areaId: 'a1',
        areaName: 'Optics',
        kind: PipelineJobKind.runDaily,
        label: 'Running daily pipeline',
        startedAt: started,
        completedAt: started.add(const Duration(seconds: 42)),
        completionSummary: 'Scan complete',
      );
      expect(dailyJob.isRunning, isFalse);
      expect(dailyJob.isCompleted, isTrue);
      expect(dailyJob.isScanLike, isTrue);
      expect(dailyJob.isAnalyzeLike, isTrue);
      expect(dailyJob.isSynthesize, isFalse);

      final analyzeJob = ActivePipelineJob(
        id: 'j3',
        areaId: 'a1',
        areaName: 'Optics',
        kind: PipelineJobKind.analyze,
        label: 'Analyzing paper',
        startedAt: started,
        workId: 'w1',
      );
      expect(analyzeJob.isScanLike, isFalse);
      expect(analyzeJob.isAnalyzeLike, isTrue);
      expect(analyzeJob.isSynthesize, isFalse);

      final synthJob = ActivePipelineJob(
        id: 'j4',
        areaId: 'a1',
        areaName: 'Optics',
        kind: PipelineJobKind.synthesize,
        label: 'Synthesizing',
        startedAt: started,
        synthesisTarget: 'insights',
      );
      expect(synthJob.isScanLike, isFalse);
      expect(synthJob.isAnalyzeLike, isFalse);
      expect(synthJob.isSynthesize, isTrue);
    });
  });

  group('PipelineActivityNotifier', () {
    test('recordLaunch populates job with workflowUrl and dismissAreaJob clears it',
        () {
      final area = _makeArea();
      final container = ProviderContainer(
        overrides: <Override>[
          areasProvider.overrideWith(
            (Ref ref) async => <ScientificArea>[area],
          ),
          scanRunsProvider(area.id).overrideWith(
            (Ref ref) async => const <AreaScanRun>[],
          ),
          triageCandidatesProvider(area.id).overrideWith(
            (Ref ref) async => const <AreaCandidate>[],
          ),
          includedPapersProvider(area.id).overrideWith(
            (Ref ref) async => const <IncludedPaperItem>[],
          ),
          synthesisAnswersProvider(area.id).overrideWith(
            (Ref ref) async => const <String, AreaSynthesisAnswer>{},
          ),
          questionsProvider(area.id).overrideWith(
            (Ref ref) async => const <ScientificQuestion>[],
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(areaPipelineJobProvider(area.id)), isNull);

      container.read(pipelineActivityProvider.notifier).recordLaunch(
        areaId: area.id,
        areaName: area.name,
        mode: 'scan',
        dispatchResponse: <String, dynamic>{
          'workflow_url': 'https://github.com/org/repo/actions/runs/123',
        },
      );

      final active = container.read(areaPipelineJobProvider(area.id));
      expect(active, isNotNull);
      expect(active!.kind, PipelineJobKind.scan);
      expect(active.isRunning, isTrue);
      expect(
        active.workflowUrl,
        'https://github.com/org/repo/actions/runs/123',
      );
      expect(active.label, 'Scanning literature');

      container.read(pipelineActivityProvider.notifier).dismissAreaJob(area.id);
      expect(container.read(areaPipelineJobProvider(area.id)), isNull);
    });

    test('recordLaunch assigns default labels for analyze and synthesize', () {
      final container = ProviderContainer(
        overrides: <Override>[
          areasProvider.overrideWith(
            (Ref ref) async => const <ScientificArea>[],
          ),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(pipelineActivityProvider.notifier);
      notifier.recordLaunch(
        areaId: 'a1',
        areaName: 'Area 1',
        mode: 'analyze',
        workId: 'w-9',
      );
      expect(
        container.read(areaPipelineJobProvider('a1'))?.label,
        'Analyzing paper',
      );

      notifier.recordLaunch(
        areaId: 'a2',
        areaName: 'Area 2',
        mode: 'synthesize',
        synthesisTarget: 'frontier',
      );
      expect(
        container.read(areaPipelineJobProvider('a2'))?.label,
        'Updating frontier questions',
      );

      notifier.dismissAreaJob('a1');
      notifier.dismissAreaJob('a2');
    });
  });

  group('PipelineActivityBanner', () {
    Widget wrapBanner({
      required ScientificArea area,
      required ThemeData theme,
      List<Override> overrides = const <Override>[],
      VoidCallback? onOpenTriage,
      VoidCallback? onRefreshNow,
    }) {
      return ProviderScope(
        overrides: <Override>[
          scanRunsProvider(area.id).overrideWith(
            (Ref ref) async => const <AreaScanRun>[],
          ),
          includedPapersProvider(area.id).overrideWith(
            (Ref ref) async => const <IncludedPaperItem>[],
          ),
          ...overrides,
        ],
        child: MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Column(
              children: <Widget>[
                PipelineActivityBanner(
                  area: area,
                  onOpenTriage: onOpenTriage,
                  onRefreshNow: onRefreshNow,
                ),
              ],
            ),
          ),
        ),
      );
    }

    testWidgets('renders nothing when idle', (WidgetTester tester) async {
      final area = _makeArea();
      await tester.pumpWidget(
        wrapBanner(area: area, theme: SkimTheme.light()),
      );
      await tester.pumpAndSettle();

      expect(find.text('Refresh now'), findsNothing);
      expect(find.byTooltip('Dismiss'), findsNothing);
    });

    testWidgets('renders running job in light theme and dismisses cleanly', (
      WidgetTester tester,
    ) async {
      final area = _makeArea();
      var refreshed = false;

      await tester.pumpWidget(
        wrapBanner(
          area: area,
          theme: SkimTheme.light(),
          onRefreshNow: () => refreshed = true,
          overrides: <Override>[
            pipelineActivityProvider.overrideWith((Ref ref) {
              return PipelineActivityNotifier(ref)
                ..recordLaunch(
                  areaId: area.id,
                  areaName: area.name,
                  mode: 'scan',
                  label: 'Scanning arXiv & OpenAlex',
                  dispatchResponse: <String, dynamic>{
                    'workflow_url': 'https://github.com/org/repo/actions/runs/1',
                  },
                );
            }),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Scanning arXiv & OpenAlex'), findsOneWidget);
      expect(find.textContaining(':'), findsOneWidget);
      expect(find.byTooltip('Open Actions run'), findsOneWidget);

      await tester.tap(find.text('Refresh now'));
      expect(refreshed, isTrue);

      await tester.tap(find.byTooltip('Dismiss'));
      await tester.pumpAndSettle();

      expect(find.text('Scanning arXiv & OpenAlex'), findsNothing);
    });

    testWidgets('renders completed scan job in dark theme with Open Triage', (
      WidgetTester tester,
    ) async {
      final area = _makeArea();
      final started = DateTime.now().toUtc().subtract(const Duration(seconds: 75));
      var openedTriage = false;

      await tester.pumpWidget(
        wrapBanner(
          area: area,
          theme: SkimTheme.dark(),
          onOpenTriage: () => openedTriage = true,
          overrides: <Override>[
            activeTabIndexProvider.overrideWith((Ref ref) => 1),
            pipelineActivityProvider.overrideWith((Ref ref) {
              final notifier = PipelineActivityNotifier(ref);
              notifier.state = <String, ActivePipelineJob>{
                area.id: ActivePipelineJob(
                  id: 'done-1',
                  areaId: area.id,
                  areaName: area.name,
                  kind: PipelineJobKind.scan,
                  label: 'Scanning literature',
                  startedAt: started,
                  completedAt: started.add(const Duration(seconds: 75)),
                  completionSummary:
                      'Scan complete · +4 candidates ready for triage',
                ),
              };
              return notifier;
            }),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Scan complete · +4 candidates ready for triage'),
        findsOneWidget,
      );
      expect(find.text('01:15'), findsOneWidget);
      expect(find.text('Open Triage'), findsOneWidget);

      await tester.tap(find.text('Open Triage'));
      await tester.pumpAndSettle();
      expect(openedTriage, isTrue);
    });

    testWidgets('shows external running scan and processing papers', (
      WidgetTester tester,
    ) async {
      final area = _makeArea();
      final now = DateTime.now().toUtc();

      await tester.pumpWidget(
        wrapBanner(
          area: area,
          theme: SkimTheme.dark(),
          overrides: <Override>[
            scanRunsProvider(area.id).overrideWith(
              (Ref ref) async => <AreaScanRun>[
                AreaScanRun(
                  id: 'run-ext',
                  areaId: area.id,
                  startedAt: now.subtract(const Duration(seconds: 12)),
                  status: ScanRunStatus.running,
                ),
              ],
            ),
            includedPapersProvider(area.id).overrideWith(
              (Ref ref) async => <IncludedPaperItem>[
                _makeIncludedPaper(
                  areaId: area.id,
                  workId: 'w-1',
                  status: AnalysisStatus.processing,
                  updatedAt: now,
                ),
              ],
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Scan running · 1 paper analyzing'), findsOneWidget);
      expect(find.byTooltip('Dismiss'), findsOneWidget);

      await tester.tap(find.byTooltip('Dismiss'));
      await tester.pumpAndSettle();
      expect(find.text('Scan running · 1 paper analyzing'), findsNothing);
    });
  });

  group('AnalysisStatusBadge', () {
    testWidgets('renders distinct Processing… label and standard labels', (
      WidgetTester tester,
    ) async {
      for (final theme in <ThemeData>[SkimTheme.light(), SkimTheme.dark()]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: const Scaffold(
              body: Column(
                children: <Widget>[
                  AnalysisStatusBadge(status: AnalysisStatus.queued),
                  AnalysisStatusBadge(status: AnalysisStatus.processing),
                  AnalysisStatusBadge(status: AnalysisStatus.completed),
                  AnalysisStatusBadge(status: AnalysisStatus.failed),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Queued'), findsOneWidget);
        expect(find.text('Processing…'), findsOneWidget);
        expect(find.text('Completed'), findsOneWidget);
        expect(find.text('Failed'), findsOneWidget);
      }
    });
  });
}
