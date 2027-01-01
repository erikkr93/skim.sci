import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skim_sci/models/skim_models.dart';
import 'package:skim_sci/providers/skim_providers.dart';
import 'package:skim_sci/screens/included_papers_screen.dart';
import 'package:skim_sci/screens/paper_detail_screen.dart';
import 'package:skim_sci/theme/skim_theme.dart';
import 'package:skim_sci/widgets/fulltext_viewer_dialog.dart';

IncludedPaperItem _makeItem({
  required String id,
  required String title,
  required int priority,
  required FulltextSource fulltextSource,
  String? storagePath,
  AnalysisDepth depth = AnalysisDepth.abstractOnly,
  AnalysisStatus status = AnalysisStatus.completed,
  DateTime? publishedAt,
}) {
  final now = DateTime.utc(2027, 1, 1);
  final work = Work(
    id: id,
    title: title,
    publishedAt: publishedAt ?? DateTime.utc(2026, 6, 1),
    fulltextSource: fulltextSource,
    fulltextStoragePath: storagePath,
    createdAt: now,
    updatedAt: now,
  );
  final candidate = AreaCandidate(
    id: 'cand_$id',
    areaId: 'area_1',
    workId: id,
    priority: priority,
    isSeed: priority == 1,
    decision: CandidateDecision.included,
    discoveredAt: now,
    work: work,
  );
  final analysis = PaperAnalysis(
    id: 'an_$id',
    areaId: 'area_1',
    workId: id,
    status: status,
    analysisDepth: depth,
    mainFindingsSummary: 'Summary for $title',
    createdAt: now,
    updatedAt: now,
    work: work,
  );
  return IncludedPaperItem(candidate: candidate, analysis: analysis);
}

void main() {
  group('filterAndSortIncludedPapers (missing full text)', () {
    final t2FullDone = _makeItem(
      id: 'w_t2_full_done',
      title: 'T2 Full Done',
      priority: 2,
      fulltextSource: FulltextSource.oaPdf,
      storagePath: 'works/w_t2_full_done/paper.pdf',
      depth: AnalysisDepth.fullText,
      publishedAt: DateTime.utc(2026, 12, 1),
    );
    final t1FullDone = _makeItem(
      id: 'w_t1_full_done',
      title: 'T1 Full Done',
      priority: 1,
      fulltextSource: FulltextSource.epmcXml,
      storagePath: 'works/w_t1_full_done/fulltext.md',
      depth: AnalysisDepth.fullText,
      publishedAt: DateTime.utc(2026, 11, 1),
    );
    final t1ReadyUpgrade = _makeItem(
      id: 'w_t1_upgrade',
      title: 'T1 Ready Upgrade',
      priority: 1,
      fulltextSource: FulltextSource.manualUpload,
      storagePath: 'works/w_t1_upgrade/paper.pdf',
      depth: AnalysisDepth.abstractOnly,
      publishedAt: DateTime.utc(2025, 1, 1),
    );
    final t2Missing = _makeItem(
      id: 'w_t2_missing',
      title: 'T2 Missing',
      priority: 2,
      fulltextSource: FulltextSource.none,
      publishedAt: DateTime.utc(2026, 10, 1),
    );
    final t1Missing = _makeItem(
      id: 'w_t1_missing',
      title: 'T1 Missing',
      priority: 1,
      fulltextSource: FulltextSource.none,
      publishedAt: DateTime.utc(2024, 1, 1),
    );

    final allItems = <IncludedPaperItem>[
      t2FullDone,
      t1FullDone,
      t1ReadyUpgrade,
      t2Missing,
      t1Missing,
    ];

    test('places missing full text first, T1 before T2, and upgrades before done', () {
      final sorted = filterAndSortIncludedPapers(
        items: allItems,
        sortMode: IncludedSortMode.missingFulltext,
      );

      expect(
        sorted.map((IncludedPaperItem i) => i.workId).toList(),
        <String>[
          'w_t1_missing',
          'w_t2_missing',
          'w_t1_upgrade',
          'w_t1_full_done',
          'w_t2_full_done',
        ],
      );
    });

    test('StatusDepthFilter.missingFulltext returns strictly papers lacking full text', () {
      final filtered = filterAndSortIncludedPapers(
        items: allItems,
        statusDepthFilter: StatusDepthFilter.missingFulltext,
      );

      expect(filtered, hasLength(2));
      expect(
        filtered.every((IncludedPaperItem i) => !i.hasStoredFulltext),
        isTrue,
      );
    });
  });

  group('FulltextViewerDialog', () {
    testWidgets('renders markdown text, counts, filters paragraphs, and invokes onRemove',
        (WidgetTester tester) async {
      var removed = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: SkimTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => ElevatedButton(
                onPressed: () {
                  FulltextViewerDialog.show(
                    context,
                    title: 'Plasmid Stability Study',
                    source: FulltextSource.epmcXml,
                    storagePath: 'works/w1/fulltext.md',
                    markdownText:
                        'Introduction paragraph about plasmid dynamics.\n\n'
                        'Results show conjugation rate alpha exceeds decay.\n\n'
                        'Discussion of ecological persistence.',
                    onRemove: () async {
                      removed = true;
                    },
                  );
                },
                child: const Text('Open viewer'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open viewer'));
      await tester.pumpAndSettle();

      expect(find.text('Plasmid Stability Study'), findsOneWidget);
      expect(find.text('Europe PMC XML'), findsOneWidget);
      expect(find.textContaining('words ·'), findsOneWidget);
      expect(find.textContaining('conjugation rate alpha'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'conjugation');
      await tester.pumpAndSettle();
      expect(find.text('1 of 3 paragraphs match'), findsOneWidget);

      await tester.tap(find.text('Remove full text'));
      await tester.pumpAndSettle();
      expect(removed, isTrue);
    });
  });

  group('PaperDetailPane full-text controls', () {
    Widget buildPane(IncludedPaperItem item) {
      return ProviderScope(
        overrides: [
          paperRelationsProvider.overrideWith(
            (Ref ref, PaperRelationsQuery query) async =>
                const <PaperRelation>[],
          ),
          extractionQuestionsProvider.overrideWith(
            (Ref ref, String areaId) async =>
                const <AreaExtractionQuestion>[],
          ),
          paperQuestionAnswersProvider.overrideWith(
            (Ref ref, String areaId) async =>
                const <PaperQuestionAnswer>[],
          ),
          userLlmSettingsProvider.overrideWith(
            (Ref ref) async => UserLlmSettings.empty('u1'),
          ),
          areasProvider.overrideWith(
            (Ref ref) async => const <ScientificArea>[],
          ),
        ],
        child: MaterialApp(
          theme: SkimTheme.light(),
          home: Scaffold(
            body: PaperDetailPane(item: item),
          ),
        ),
      );
    }

    testWidgets('shows Attach PDF only when full text is missing',
        (WidgetTester tester) async {
      final item = _makeItem(
        id: 'w_missing',
        title: 'Abstract Only Paper',
        priority: 2,
        fulltextSource: FulltextSource.none,
      );

      await tester.pumpWidget(buildPane(item));
      await tester.pumpAndSettle();

      expect(find.text('Attach PDF'), findsOneWidget);
      expect(find.text('Replace PDF'), findsNothing);
      expect(find.text('View full text'), findsNothing);
      expect(find.text('Remove full text'), findsNothing);
    });

    testWidgets('shows Replace PDF, View full text, Remove full text and confirms removal',
        (WidgetTester tester) async {
      final item = _makeItem(
        id: 'w_has_ft',
        title: 'Full Text Paper',
        priority: 1,
        fulltextSource: FulltextSource.manualUpload,
        storagePath: 'works/w_has_ft/paper.pdf',
        depth: AnalysisDepth.fullText,
      );

      await tester.pumpWidget(buildPane(item));
      await tester.pumpAndSettle();

      expect(find.text('Replace PDF'), findsOneWidget);
      expect(find.text('View full text'), findsOneWidget);
      expect(find.text('Remove full text'), findsOneWidget);

      await tester.tap(find.text('Remove full text'));
      await tester.pumpAndSettle();

      expect(find.text('Remove stored full text?'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Remove stored full text?'), findsNothing);
    });
  });
}
