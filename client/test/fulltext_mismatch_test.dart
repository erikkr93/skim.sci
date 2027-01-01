import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skim_sci/models/skim_models.dart';
import 'package:skim_sci/providers/skim_providers.dart';
import 'package:skim_sci/screens/area_synthesis_screen.dart';
import 'package:skim_sci/screens/included_papers_screen.dart';
import 'package:skim_sci/screens/paper_detail_screen.dart';
import 'package:skim_sci/theme/skim_theme.dart';
import 'package:skim_sci/widgets/area_grounded_chat_pane.dart';
import 'package:skim_sci/widgets/status_badges.dart';

Widget _wrapWithApp(
  Widget child, {
  List<Override> overrides = const <Override>[],
}) {
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp(
      theme: SkimTheme.dark(),
      home: Scaffold(body: child),
    ),
  );
}

IncludedPaperItem _buildPaper({
  required String id,
  required String title,
  required String firstAuthor,
  List<String> extraAuthors = const <String>[],
  int year = 2025,
  int priority = 2,
  String? doi,
  String? arxivId,
  FulltextSource fulltextSource = FulltextSource.none,
  String? storagePath,
  FulltextMetadataMatch? fulltextMatch,
  AnalysisDepth depth = AnalysisDepth.abstractOnly,
}) {
  final now = DateTime.utc(year, 6, 15);
  final metadata = <String, dynamic>{
    if (fulltextMatch != null) 'fulltext_match': fulltextMatch.toJson(),
  };
  final work = Work(
    id: id,
    doi: doi,
    arxivId: arxivId,
    title: title,
    authors: <Author>[
      Author(name: firstAuthor),
      for (final extra in extraAuthors) Author(name: extra),
    ],
    publishedAt: now,
    fulltextSource: fulltextSource,
    fulltextStoragePath: storagePath,
    metadata: metadata,
    createdAt: now,
    updatedAt: now,
  );
  final candidate = AreaCandidate(
    id: 'cand-$id',
    areaId: 'area-1',
    workId: id,
    isSeed: priority == 1,
    priority: priority,
    decision: CandidateDecision.included,
    discoveredAt: now,
    work: work,
  );
  final analysis = PaperAnalysis(
    id: 'ana-$id',
    areaId: 'area-1',
    workId: id,
    status: AnalysisStatus.completed,
    analysisDepth: depth,
    mainFindingsSummary: 'Summary for $title.',
    createdAt: now,
    updatedAt: now,
  );
  return IncludedPaperItem(candidate: candidate, analysis: analysis);
}

ScientificArea _buildArea({
  String id = 'area-1',
  String name = 'Protein Diffusion',
  String description = 'Stale initial description',
  String horizon = 'project',
  List<String> keywords = const <String>['diffusion'],
  List<String> excludeTerms = const <String>['survey'],
  List<String> frontierConstraints = const <String>['wet-lab tractable'],
  List<String> arxivCategories = const <String>['q-bio.BM'],
  List<String> biorxivCategories = const <String>['bioinformatics'],
}) {
  final now = DateTime.utc(2026, 12, 19);
  return ScientificArea(
    id: id,
    userId: 'user-1',
    name: name,
    description: description,
    queryConfig: <String, dynamic>{
      'question_horizon': horizon,
      'keywords': keywords,
      'exclude_terms': excludeTerms,
      'frontier_constraints': frontierConstraints,
      'arxiv_categories': arxivCategories,
      'biorxiv_categories': biorxivCategories,
    },
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  group('FulltextMismatchBadge', () {
    testWidgets('renders warning icon, pill label, and detailed tooltip', (
      WidgetTester tester,
    ) async {
      const match = FulltextMetadataMatch(
        status: FulltextMatchStatus.mismatch,
        reason: 'Detected DOI conflicts with expected DOI.',
        detectedDoi: '10.1000/wrong',
        detectedTitle: 'Completely Different Paper',
      );
      final paper = _buildPaper(
        id: '11111111-1111-1111-1111-111111111111',
        title: 'Expected Binder Study',
        firstAuthor: 'Ada Lovelace',
        doi: '10.1000/expected',
        fulltextSource: FulltextSource.manualUpload,
        storagePath: 'works/11111111/paper.pdf',
        fulltextMatch: match,
      );

      await tester.pumpWidget(
        _wrapWithApp(
          Column(
            children: <Widget>[
              FulltextMismatchBadge(work: paper.work),
              FulltextMismatchBadge(work: paper.work, iconOnly: true),
            ],
          ),
        ),
      );

      expect(find.text('File mismatch'), findsOneWidget);
      expect(find.byIcon(Icons.warning_amber_rounded), findsNWidgets(2));

      final tooltips = tester.widgetList<Tooltip>(find.byType(Tooltip)).toList();
      expect(tooltips, hasLength(2));
      for (final tip in tooltips) {
        final msg = tip.message ?? '';
        expect(msg, contains('Possible wrong full-text file'));
        expect(msg, contains('Detected DOI conflicts with expected DOI.'));
        expect(msg, contains('Expected Binder Study'));
        expect(msg, contains('Completely Different Paper'));
        expect(msg, contains('10.1000/wrong'));
      }
    });
  });

  group('filterAndSortIncludedPapers', () {
    const mismatch = FulltextMetadataMatch(
      status: FulltextMatchStatus.mismatch,
      reason: 'Wrong PDF attached.',
    );
    const matched = FulltextMetadataMatch(
      status: FulltextMatchStatus.matched,
      reason: 'Matches.',
    );

    final missingPaper = _buildPaper(
      id: 'missing',
      title: 'Missing Fulltext Paper',
      firstAuthor: 'Alan Turing',
      priority: 2,
      fulltextSource: FulltextSource.none,
    );
    final mismatchedP2 = _buildPaper(
      id: 'mismatch-p2',
      title: 'Mismatched Tier 2 Paper',
      firstAuthor: 'Grace Hopper',
      priority: 2,
      fulltextSource: FulltextSource.manualUpload,
      storagePath: 'works/mismatch-p2/paper.pdf',
      fulltextMatch: mismatch,
      depth: AnalysisDepth.fullText,
    );
    final cleanP1 = _buildPaper(
      id: 'clean-p1',
      title: 'Clean Tier 1 Paper',
      firstAuthor: 'Ada Lovelace',
      priority: 1,
      fulltextSource: FulltextSource.manualUpload,
      storagePath: 'works/clean-p1/paper.pdf',
      fulltextMatch: matched,
      depth: AnalysisDepth.fullText,
    );
    final cleanUpgradeP1 = _buildPaper(
      id: 'upgrade-p1',
      title: 'Upgradeable Tier 1 Paper',
      firstAuthor: 'Barbara Liskov',
      priority: 1,
      fulltextSource: FulltextSource.oaPdf,
      storagePath: 'works/upgrade-p1/paper.pdf',
      fulltextMatch: matched,
      depth: AnalysisDepth.abstractOnly,
    );

    test('StatusDepthFilter.fulltextWarnings returns only mismatched items', () {
      final result = filterAndSortIncludedPapers(
        items: <IncludedPaperItem>[
          missingPaper,
          mismatchedP2,
          cleanP1,
          cleanUpgradeP1,
        ],
        statusDepthFilter: StatusDepthFilter.fulltextWarnings,
      );

      expect(result.map((IncludedPaperItem i) => i.workId), <String>[
        'mismatch-p2',
      ]);
    });

    test(
      'IncludedSortMode.missingFulltext places mismatches after missing and ahead of clean full-text rows',
      () {
        final result = filterAndSortIncludedPapers(
          items: <IncludedPaperItem>[
            cleanP1,
            cleanUpgradeP1,
            mismatchedP2,
            missingPaper,
          ],
          sortMode: IncludedSortMode.missingFulltext,
        );

        expect(result.map((IncludedPaperItem i) => i.workId), <String>[
          'missing',
          'mismatch-p2',
          'upgrade-p1',
          'clean-p1',
        ]);
      },
    );
  });

  group('PaperDetailPane mismatch banner', () {
    testWidgets('shows warning banner and all three recovery actions', (
      WidgetTester tester,
    ) async {
      const mismatch = FulltextMetadataMatch(
        status: FulltextMatchStatus.mismatch,
        reason: 'Detected arXiv 2501.99999 conflicts with expected arXiv.',
        detectedTitle: 'Unrelated Cosmology Preprint',
        detectedArxivId: '2501.99999',
      );
      final item = _buildPaper(
        id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
        title: 'Target Protein Folding Paper',
        firstAuthor: 'Ada Lovelace',
        arxivId: '2501.00001',
        fulltextSource: FulltextSource.manualUpload,
        storagePath: 'works/aaaaaaaa/paper.pdf',
        fulltextMatch: mismatch,
        depth: AnalysisDepth.fullText,
      );

      await tester.pumpWidget(
        _wrapWithApp(
          PaperDetailPane(item: item),
          overrides: <Override>[
            paperRelationsProvider(
              PaperRelationsQuery(areaId: item.areaId, workId: item.workId),
            ).overrideWith(
              (Ref ref) async => const <PaperRelation>[],
            ),
            extractionQuestionsProvider(item.areaId).overrideWith(
              (Ref ref) async => const <AreaExtractionQuestion>[],
            ),
            paperQuestionAnswersProvider(item.areaId).overrideWith(
              (Ref ref) async => const <PaperQuestionAnswer>[],
            ),
            areasProvider.overrideWith(
              (Ref ref) async => <ScientificArea>[_buildArea()],
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('File mismatch'), findsOneWidget);
      expect(
        find.text('Possible wrong full-text file attached'),
        findsOneWidget,
      );
      expect(
        find.text('Detected arXiv 2501.99999 conflicts with expected arXiv.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Unrelated Cosmology Preprint'),
        findsOneWidget,
      );
      expect(find.text('View full text'), findsWidgets);
      expect(find.text('Replace PDF'), findsWidgets);
      expect(find.text('Remove full text'), findsWidgets);
    });
  });

  group('AreaGroundedChatPane inline citations & CitedPapersWrap', () {
    const workId1 = '11111111-2222-3333-4444-555555555555';
    const workId2 = '66666666-7777-8888-9999-aaaaaaaaaaaa';

    final paper1 = _buildPaper(
      id: workId1,
      title: 'Equivariant Diffusion Models for De Novo Binder Design',
      firstAuthor: 'Ada Lovelace',
      extraAuthors: const <String>['Grace Hopper'],
      year: 2025,
      priority: 1,
      fulltextSource: FulltextSource.manualUpload,
      storagePath: 'works/$workId1/paper.pdf',
      fulltextMatch: const FulltextMetadataMatch(
        status: FulltextMatchStatus.mismatch,
        reason: 'Wrong PDF file.',
      ),
    );
    final paper2 = _buildPaper(
      id: workId2,
      title: 'Sparse Attention in Molecular Graphs',
      firstAuthor: 'Alan Turing',
      year: 2024,
      priority: 2,
    );

    final paperById = <String, IncludedPaperItem>{
      workId1: paper1,
      workId2: paper2,
    };

    testWidgets(
      'SimpleMarkdownText turns [work_uuid] and [uuid1, uuid2] into clickable author-year chips with mismatch icon',
      (WidgetTester tester) async {
        final tappedIds = <String>[];
        await tester.pumpWidget(
          _wrapWithApp(
            SimpleMarkdownText(
              text:
                  'Key result [$workId1] builds on earlier work [$workId1, $workId2].',
              paperById: paperById,
              onTapPaper: tappedIds.add,
            ),
          ),
        );

        expect(find.text('Lovelace et al., 2025 · T1'), findsNWidgets(2));
        expect(find.text('Turing, 2024 · T2'), findsOneWidget);
        expect(find.byIcon(Icons.warning_amber_rounded), findsNWidgets(2));

        await tester.tap(find.text('Turing, 2024 · T2'));
        await tester.tap(find.text('Lovelace et al., 2025 · T1').first);
        expect(tappedIds, <String>[workId2, workId1]);
      },
    );

    testWidgets(
      'CitedPapersWrap prefixes labels with author-year and shows mismatch icon badge',
      (WidgetTester tester) async {
        final tappedIds = <String>[];
        await tester.pumpWidget(
          _wrapWithApp(
            CitedPapersWrap(
              workIds: const <String>[workId1, workId2],
              paperById: paperById,
              onTapPaper: tappedIds.add,
            ),
          ),
        );

        expect(
          find.textContaining('Lovelace et al., 2025 — Equivariant Diffusion'),
          findsOneWidget,
        );
        expect(
          find.text(
            'Turing, 2024 — Sparse Attention in Molecular Graphs',
          ),
          findsOneWidget,
        );
        expect(find.byType(FulltextMismatchBadge), findsOneWidget);
        expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);

        await tester.tap(find.textContaining('Lovelace et al., 2025 —'));
        expect(tappedIds, <String>[workId1]);
      },
    );
  });

  group('AreaSynthesisScreen Area Definition & Scope card', () {
    testWidgets(
      'renders collapsible scope card using freshest area from areasProvider',
      (WidgetTester tester) async {
        final staleArea = _buildArea(
          description: 'Old stale description',
          horizon: 'study',
        );
        final freshArea = _buildArea(
          description: 'Fresh refined area description for protein binders.',
          horizon: 'program',
          keywords: const <String>['flow matching', 'SE(3)'],
          excludeTerms: const <String>['review'],
          frontierConstraints: const <String>['open weights'],
          arxivCategories: const <String>['cs.LG'],
          biorxivCategories: const <String>['biophysics'],
        );

        final t1Paper = _buildPaper(
          id: 'p1',
          title: 'Core Paper',
          firstAuthor: 'Ada Lovelace',
          priority: 1,
        );
        final t2Paper = _buildPaper(
          id: 'p2',
          title: 'Bridge Paper',
          firstAuthor: 'Alan Turing',
          priority: 2,
        );
        final excludedCandidate = AreaCandidate(
          id: 'exc-1',
          areaId: staleArea.id,
          workId: 'exc-work',
          decision: CandidateDecision.excluded,
          excludeReason: 'Out of scope',
          discoveredAt: DateTime.utc(2026, 12, 19),
        );

        await tester.pumpWidget(
          _wrapWithApp(
            AreaSynthesisScreen(area: staleArea),
            overrides: <Override>[
              areasProvider.overrideWith(
                (Ref ref) async => <ScientificArea>[freshArea],
              ),
              synthesisQuestionsProvider(staleArea.id).overrideWith(
                (Ref ref) async => const <AreaSynthesisQuestion>[],
              ),
              synthesisAnswersProvider(staleArea.id).overrideWith(
                (Ref ref) async => const <String, AreaSynthesisAnswer>{},
              ),
              includedPapersProvider(staleArea.id).overrideWith(
                (Ref ref) async => <IncludedPaperItem>[t1Paper, t2Paper],
              ),
              excludedPapersProvider(staleArea.id).overrideWith(
                (Ref ref) async => <AreaCandidate>[excludedCandidate],
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Area Definition & Scope'), findsOneWidget);
        expect(
          find.text('Tier 1: 1 · Tier 2: 1 · Negative Boundary: 1 · Program'),
          findsOneWidget,
        );

        // Expand the collapsible card to inspect full scope details.
        await tester.tap(find.text('Area Definition & Scope'));
        await tester.pumpAndSettle();

        expect(
          find.text('Fresh refined area description for protein binders.'),
          findsOneWidget,
        );
        expect(find.text('Tier 1 · Core Anchors: 1'), findsOneWidget);
        expect(find.text('Tier 2 · Bridging: 1'), findsOneWidget);
        expect(find.text('Negative Boundary: 1'), findsOneWidget);
        expect(
          find.text(
            'Horizon: Program — ${QuestionHorizon.program.subtitle}',
          ),
          findsOneWidget,
        );
        expect(find.text('flow matching'), findsOneWidget);
        expect(find.text('SE(3)'), findsOneWidget);
        expect(find.text('review'), findsOneWidget);
        expect(find.text('open weights'), findsOneWidget);
        expect(find.text('cs.LG'), findsOneWidget);
        expect(find.text('biophysics'), findsOneWidget);
      },
    );
  });
}
