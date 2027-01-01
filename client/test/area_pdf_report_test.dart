import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skim_sci/models/skim_models.dart';
import 'package:skim_sci/screens/area_synthesis_screen.dart';
import 'package:skim_sci/theme/skim_theme.dart';
import 'package:skim_sci/utils/area_pdf_report.dart';
import 'package:skim_sci/utils/pareto_layout.dart';
import 'package:skim_sci/widgets/pdf_export_options_dialog.dart';

const String _w1 = '11111111-1111-4111-8111-111111111111';
const String _w2 = '22222222-2222-4222-8222-222222222222';
const String _w3 = '33333333-3333-4333-8333-333333333333';
const String _w4 = '44444444-4444-4444-8444-444444444444';
const String _w5 = '55555555-5555-4555-8555-555555555555';
const String _wUnknown = '99999999-9999-4999-8999-999999999999';

IncludedPaperItem _makePaper({
  required String id,
  required String title,
  required List<String> authors,
  required int year,
  required int priority,
  String? doi,
  String? arxivId,
  String? venue,
  AnalysisDepth depth = AnalysisDepth.fullText,
}) {
  final now = DateTime.utc(2026, 12, 1);
  final pub = DateTime.utc(year, 5, 10);
  final work = Work(
    id: id,
    title: title,
    authors: authors.map((String n) => Author(name: n)).toList(),
    publishedAt: pub,
    doi: doi,
    arxivId: arxivId,
    venue: venue,
    fulltextSource: depth == AnalysisDepth.fullText
        ? FulltextSource.arxivSrc
        : FulltextSource.none,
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
    decidedAt: now,
    discoveredAt: now,
    work: work,
  );
  final analysis = PaperAnalysis(
    id: 'an_$id',
    areaId: 'area_1',
    workId: id,
    status: AnalysisStatus.completed,
    analysisDepth: depth,
    mainFindingsSummary: 'Key finding for $title.',
    createdAt: now,
    updatedAt: now,
    work: work,
  );
  return IncludedPaperItem(candidate: candidate, analysis: analysis);
}

void main() {
  group('parseInlineCitations', () {
    final p1 = _makePaper(
      id: _w1,
      title: 'Canonical Invariants in Photonic Lattices',
      authors: const <String>['Ada Lovelace', 'Charles Babbage'],
      year: 2025,
      priority: 1,
    );
    final p2 = _makePaper(
      id: _w2,
      title: 'Bridging Topological Cavities',
      authors: const <String>['Alan Turing'],
      year: 2026,
      priority: 2,
    );
    final paperById = <String, IncludedPaperItem>{
      _w1: p1,
      _w2: p2,
    };

    test('parses single recognized UUID with T1/T2 labels', () {
      final tokens = parseInlineCitations(
        'Scaling breaks down near threshold [$_w1]. See also [${_w2.toUpperCase()}].',
        paperById,
      );

      final chips = tokens.whereType<InlineCitationChipToken>().toList();
      expect(chips, hasLength(2));
      expect(chips[0].workId, _w1);
      expect(chips[0].isKnownPaper, isTrue);
      expect(chips[0].tier, CorpusTier.coreAnchor);
      expect(chips[0].label, 'Lovelace et al., 2025 · T1');

      expect(chips[1].workId, _w2);
      expect(chips[1].isKnownPaper, isTrue);
      expect(chips[1].tier, CorpusTier.peripheralBridging);
      expect(chips[1].label, 'Turing, 2026 · T2');
    });

    test('parses comma- and semicolon-separated UUID lists', () {
      final tokens = parseInlineCitations(
        'Consensus holds [$_w1, $_w2] and diverges [$_w2; $_w1].',
        paperById,
      );

      final chips = tokens.whereType<InlineCitationChipToken>().toList();
      expect(chips, hasLength(4));
      expect(chips[0].label, 'Lovelace et al., 2025 · T1');
      expect(chips[1].label, 'Turing, 2026 · T2');
      expect(chips[2].label, 'Turing, 2026 · T2');
      expect(chips[3].label, 'Lovelace et al., 2025 · T1');
    });

    test('falls back gracefully for unknown UUIDs', () {
      final tokens = parseInlineCitations(
        'Unverified note [$_wUnknown] remains flagged.',
        paperById,
      );

      final chips = tokens.whereType<InlineCitationChipToken>().toList();
      expect(chips, hasLength(1));
      expect(chips[0].isKnownPaper, isFalse);
      expect(chips[0].tier, isNull);
      expect(chips[0].label, 'Ref 99999999');
    });
  });

  group('AcademicCitationMapper', () {
    final now = DateTime.utc(2026, 12, 1);
    final workLovelaceA = Work(
      id: _w1,
      title: 'Alpha Photonic Invariants',
      authors: const <Author>[
        Author(name: 'Ada Lovelace'),
        Author(name: 'Charles Babbage'),
      ],
      publishedAt: DateTime.utc(2025, 1, 10),
      createdAt: now,
      updatedAt: now,
    );
    final workTuring = Work(
      id: _w2,
      title: 'Bridging Topological Cavities',
      authors: const <Author>[Author(name: 'Alan Turing')],
      publishedAt: DateTime.utc(2026, 3, 15),
      createdAt: now,
      updatedAt: now,
    );
    final workLovelaceB = Work(
      id: _w3,
      title: 'Zeta Waveguide Dispersion',
      authors: const <Author>[
        Author(name: 'Ada Lovelace'),
        Author(name: 'Grace Hopper'),
      ],
      publishedAt: DateTime.utc(2025, 8, 20),
      createdAt: now,
      updatedAt: now,
    );
    final workNoAuthors = Work(
      id: _w4,
      title: 'Anonymous Photonic Benchmark Study',
      publishedAt: DateTime.utc(2024, 6, 1),
      createdAt: now,
      updatedAt: now,
    );

    test(
        'formats multi-author, single-author, multi-citation, fallbacks, and unknown UUIDs',
        () {
      final mapper = AcademicCitationMapper(
        workById: <String, Work>{
          _w1: workLovelaceA,
          _w2: workTuring,
          _w4: workNoAuthors,
        },
        knownWorkIds: <String>{_w1, _w2, _w4, _w5},
      );

      expect(
        mapper.replaceInlineCitations('Multi-author [$_w1].'),
        'Multi-author [Lovelace et al., 2025].',
      );
      expect(
        mapper.replaceInlineCitations('Single-author [$_w2].'),
        'Single-author [Turing, 2026].',
      );
      // Multi-citation sorted alphabetically and deduplicated with semicolon.
      expect(
        mapInlineCitationsToNumeric('Combined [$_w2, $_w1, $_w2].', mapper),
        'Combined [Lovelace et al., 2025; Turing, 2026].',
      );
      // Missing authors falls back to short title + year.
      expect(
        mapper.replaceInlineCitations('No authors [$_w4].'),
        'No authors [Anonymous Photonic, 2024].',
      );
      // Known ID without a Work object falls back to Ref <8chars>.
      expect(
        mapper.replaceInlineCitations('Missing Work [$_w5].'),
        'Missing Work [Ref 55555555].',
      );
      // Unknown UUID left unchanged when knownWorkIds is enforced.
      expect(
        mapInlineCitationsToNumeric('Unknown [$_wUnknown].', mapper),
        'Unknown [$_wUnknown].',
      );

      // sortedWorkIds is alphabetical by resolved citation label.
      final sortedLabels = mapper.sortedWorkIds
          .map((String id) => mapper.citationLabelFor(id)!)
          .toList();
      expect(
        sortedLabels,
        <String>[
          'Anonymous Photonic, 2024',
          'Lovelace et al., 2025',
          'Ref 55555555',
          'Turing, 2026',
        ],
      );
    });

    test(
        'disambiguates colliding (authorStem, year) pairs deterministically with a/b/c suffixes',
        () {
      final mapper = AcademicCitationMapper(
        workById: <String, Work>{
          _w1: workLovelaceA,
          _w2: workTuring,
          _w3: workLovelaceB,
        },
        knownWorkIds: <String>{_w1, _w2, _w3},
      );

      expect(
        mapper.replaceInlineCitations('Compare [$_w3, $_w1] with [$_w2].'),
        'Compare [Lovelace et al., 2025a; Lovelace et al., 2025b] with [Turing, 2026].',
      );
      expect(mapper.citationLabelFor(_w1), 'Lovelace et al., 2025a');
      expect(mapper.citationLabelFor(_w3), 'Lovelace et al., 2025b');
      expect(mapper.citationLabelFor(_w2), 'Turing, 2026');
    });
  });

  group('sanitizePdfText', () {
    test('replaces non-Latin-1 punctuation and preserves Latin-1 symbols', () {
      const input =
          'Regime A—B · 2×3 §1: “quoted” ‘text’… step 1–5 → next ← prev ↔ both • item 🚀';
      final output = sanitizePdfText(input);

      expect(output, contains('A - B'));
      expect(output, contains('·'));
      expect(output, contains('×'));
      expect(output, contains('§1'));
      expect(output, contains('"quoted"'));
      expect(output, contains("'text'..."));
      expect(output, contains('1-5'));
      expect(output, contains('-> next'));
      expect(output, contains('<- prev'));
      expect(output, contains('<-> both'));
      expect(output, contains('- item'));
      expect(output, isNot(contains('🚀')));
      expect(output, isNot(contains('—')));
      expect(output, isNot(contains('–')));
      expect(output, isNot(contains('…')));
      expect(output, isNot(contains('“')));
      expect(output, isNot(contains('’')));
      expect(output, isNot(contains('→')));
      expect(output, isNot(contains('•')));
    });
  });

  group('PdfExportOptionsDialog', () {
    testWidgets('supports format switching, section toggles, and actions', (
      WidgetTester tester,
    ) async {
      PdfDossierOptions? result;

      await tester.pumpWidget(
        MaterialApp(
          theme: SkimTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => ElevatedButton(
                onPressed: () async {
                  result = await PdfExportOptionsDialog.show(
                    context,
                    areaName: 'Quantum Optics',
                    synthesisSectionCount: 4,
                    activeQuestionCount: 7,
                    excludedBoundaryCount: 2,
                    extractionQuestionCount: 3,
                    paperCount: 5,
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      // Switch page format to US Letter.
      await tester.tap(find.textContaining('US Letter'));
      await tester.pumpAndSettle();

      // Toggle off Extraction Matrix.
      await tester.tap(find.byKey(const Key('pdf_toggle_extraction_matrix')));
      await tester.pumpAndSettle();

      // Submit via Preview / Print.
      await tester.tap(find.byKey(const Key('pdf_action_preview')));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.pageFormat, PdfDossierPageFormat.letter);
      expect(result!.includeAreaDecomposition, isTrue);
      expect(result!.includeParetoAndFrontier, isTrue);
      expect(result!.includeGenealogyAndBoundaries, isTrue);
      expect(result!.includeExtractionMatrix, isFalse);
      expect(result!.action, PdfDossierAction.preview);
    });

    testWidgets('disables export buttons when all sections unchecked', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SkimTheme.light(),
          home: const Scaffold(
            body: PdfExportOptionsDialog(areaName: 'Empty Check'),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('pdf_toggle_area_decomposition')));
      await tester.tap(find.byKey(const Key('pdf_toggle_pareto_frontier')));
      await tester.tap(find.byKey(const Key('pdf_toggle_genealogy_boundaries')));
      await tester.tap(find.byKey(const Key('pdf_toggle_extraction_matrix')));
      await tester.pumpAndSettle();

      final shareBtn = tester.widget<FilledButton>(
        find.byKey(const Key('pdf_action_share')),
      );
      final previewBtn = tester.widget<OutlinedButton>(
        find.byKey(const Key('pdf_action_preview')),
      );
      expect(shareBtn.onPressed, isNull);
      expect(previewBtn.onPressed, isNull);
      expect(find.text('Select at least one section to export.'), findsOneWidget);
    });
  });

  group('buildAreaPdfReport', () {
    test('produces valid multi-section %PDF- bytes offline', () async {
      final now = DateTime.utc(2026, 12, 20, 14, 30);
      final area = ScientificArea(
        id: 'area_1',
        userId: 'user_1',
        name: 'Topological Photonics — Adaptive Regimes',
        description:
            'Investigating non-Hermitian edge modes, loss compensation, and scalable photonic routing…',
        queryConfig: const <String, dynamic>{'question_horizon': 'project'},
        lastSynthesizedAt: now,
        createdAt: now,
        updatedAt: now,
      );

      final papers = <IncludedPaperItem>[
        _makePaper(
          id: _w1,
          title: 'Non-Hermitian Skin Effect Invariants',
          authors: const <String>['Ada Lovelace', 'Grace Hopper', 'Alan Turing', 'Emmy Noether'],
          year: 2024,
          priority: 1,
          doi: '10.1038/s41586-024-00001-1',
          venue: 'Nature',
        ),
        _makePaper(
          id: _w2,
          title: 'Synthetic Gauge Fields for Ring Arrays',
          authors: const <String>['Marie Curie', 'Niels Bohr'],
          year: 2025,
          priority: 2,
          arxivId: '2501.12345',
          venue: 'PRL',
        ),
        _makePaper(
          id: _w3,
          title: 'Low-Loss SiN Waveguide Couplers',
          authors: const <String>['Rosalind Franklin'],
          year: 2026,
          priority: 2,
          doi: '10.1126/science.abc1234',
          venue: 'Science',
          depth: AnalysisDepth.abstractOnly,
        ),
      ];

      final synthQuestions = <AreaSynthesisQuestion>[
        AreaSynthesisQuestion(
          id: 'sq1',
          areaId: area.id,
          key: 'area_regimes_core',
          questionText:
              'Core Paradigm, Physical/Conceptual Regimes & Defining Invariants (T1 Foundation)',
          isDefault: true,
          displayOrder: 1,
          createdAt: now,
          updatedAt: now,
        ),
        AreaSynthesisQuestion(
          id: 'sq2',
          areaId: area.id,
          key: 'mechanisms_consensus_arc',
          questionText:
              'Established Mechanisms, Cross-Paper Consensus & Scientific Trajectory',
          isDefault: true,
          displayOrder: 2,
          createdAt: now,
          updatedAt: now,
        ),
        AreaSynthesisQuestion(
          id: 'sq3',
          areaId: area.id,
          key: 'structural_bottlenecks_contradictions',
          questionText:
              'Structural Bottlenecks, Failure Modes & Unresolved Contradictions',
          isDefault: true,
          displayOrder: 3,
          createdAt: now,
          updatedAt: now,
        ),
        AreaSynthesisQuestion(
          id: 'sq4',
          areaId: area.id,
          key: 'capability_envelope_whitespace',
          questionText:
              'Method & Data Capability Envelope: T1 Baselines vs. T2 Bridging Intrusions',
          isDefault: true,
          displayOrder: 4,
          createdAt: now,
          updatedAt: now,
        ),
        AreaSynthesisQuestion(
          id: 'sq_custom',
          areaId: area.id,
          key: 'custom_foundry_readiness',
          questionText: 'What limits CMOS foundry yield across ring arrays?',
          displayOrder: 10,
          createdAt: now,
          updatedAt: now,
        ),
      ];

      final synthAnswers = <String, AreaSynthesisAnswer>{
        'sq1': AreaSynthesisAnswer(
          id: 'ans1',
          areaId: area.id,
          questionId: 'sq1',
          answerMarkdown:
              '### Defining Invariant\n**Topological robustness** persists across 1–10 µm rings [$_w1] when disorder stays below gap width…\n- Loss budget shifts threshold [$_w2, $_w3] → requiring active feedback • “critical shift”.',
          citedWorkIds: const <String>[_w1, _w2, _w3],
          seedCount: 1,
          priority2Count: 2,
          modelUsed: 'gemini-4-carbon',
          generatedAt: now,
        ),
        'sq2': AreaSynthesisAnswer(
          id: 'ans2',
          areaId: area.id,
          questionId: 'sq2',
          answerMarkdown:
              'Consensus links synthetic gauge fields [$_w2] with unidirectional transport [$_w1].',
          citedWorkIds: const <String>[_w1, _w2],
          seedCount: 1,
          priority2Count: 1,
          modelUsed: 'gemini-4-carbon',
          generatedAt: now,
        ),
        'sq_custom': AreaSynthesisAnswer(
          id: 'ans_c',
          areaId: area.id,
          questionId: 'sq_custom',
          answerMarkdown:
              'Sidewall roughness remains the primary constraint [$_w3].',
          citedWorkIds: const <String>[_w3],
          seedCount: 0,
          priority2Count: 1,
          modelUsed: 'gemini-4-carbon',
          generatedAt: now,
        ),
      };

      final q1 = ScientificQuestion(
        id: 'q1',
        areaId: area.id,
        questionText: 'Can active gain stabilize 100-ring arrays?',
        rationale: 'Core T1 bottleneck — thermal drift breaks phase lock.',
        status: QuestionStatus.active,
        momentumScore: 0.72,
        archetype: QuestionArchetype.foundationalGap,
        tierProfile: QuestionTierProfile.t1Core,
        impactScore: 5,
        feasibilityScore: 2,
        unlockSummary: 'Enables wafer-scale topological routers.',
        firstWedge: 'Simulate 12-ring chain with thermal noise.',
        isPinned: true,
        createdAt: now,
        updatedAt: now,
        evidence: <QuestionEvidenceItem>[
          QuestionEvidenceItem(
            id: 'ev1',
            questionId: 'q1',
            areaId: area.id,
            workId: _w1,
            evidenceRole: EvidenceRole.motivates,
            findingNote: 'Identified exponential boundary accumulation — hindsight revised.',
            createdAt: now,
            updatedAt: now,
            work: papers[0].work,
            corpusTier: CorpusTier.coreAnchor,
          ),
        ],
      );

      final q2 = ScientificQuestion(
        id: 'q2',
        areaId: area.id,
        questionText: 'Can T2 SiN couplers eliminate thermal drift?',
        rationale: 'Transferable low-loss geometry.',
        status: QuestionStatus.open,
        momentumScore: 0.65,
        archetype: QuestionArchetype.methodTransfer,
        tierProfile: QuestionTierProfile.t2Outward,
        impactScore: 3,
        feasibilityScore: 5,
        createdAt: now,
        updatedAt: now,
      );

      final qBridge = ScientificQuestion(
        id: 'q3',
        areaId: area.id,
        questionText:
            'Hybrid SiN × Non-Hermitian 16-ring lattice with passive loss balancing',
        rationale: 'Recombines T1 edge physics with T2 low-loss fabrication.',
        status: QuestionStatus.active,
        momentumScore: 0.91,
        archetype: QuestionArchetype.paretoBridge,
        tierProfile: QuestionTierProfile.t1T2Bridge,
        impactScore: 5,
        feasibilityScore: 4,
        unlockSummary: 'De-risks active gain requirement by 4×.',
        firstWedge: 'Fabricate 4×4 coupler array with differential Q.',
        bridgeRecipe: const BridgeRecipe(
          t1Chassis: 'Non-Hermitian skin-effect ring topology',
          t2Intrusion: 'Low-loss SiN evanescent couplers',
          droppedLeap: 'Requires no cryogenics or active pumping',
        ),
        createdAt: now,
        updatedAt: now,
        parentEdges: <QuestionLineageEdge>[
          QuestionLineageEdge(
            id: 'e1',
            areaId: area.id,
            parentQuestionId: 'q1',
            childQuestionId: 'q3',
            relationType: LineageRelationType.bridgedInto,
            rationale: 'Pareto bridge from T1 bottleneck',
            createdAt: now,
          ),
          QuestionLineageEdge(
            id: 'e2',
            areaId: area.id,
            parentQuestionId: 'q2',
            childQuestionId: 'q3',
            relationType: LineageRelationType.bridgedInto,
            rationale: 'T2 low-loss coupler intrusion',
            createdAt: now,
          ),
        ],
        evidence: <QuestionEvidenceItem>[
          QuestionEvidenceItem(
            id: 'ev2',
            questionId: 'q3',
            areaId: area.id,
            workId: _w3,
            evidenceRole: EvidenceRole.methodEnabler,
            findingNote: 'Measured 0.1 dB/cm loss → unlocks passive regime.',
            createdAt: now,
            updatedAt: now,
            work: papers[2].work,
            corpusTier: CorpusTier.peripheralBridging,
          ),
        ],
      );

      final qDismissed = ScientificQuestion(
        id: 'q4',
        areaId: area.id,
        questionText: 'Cryogenic superconducting cavity analog',
        status: QuestionStatus.dismissed,
        boundaryReason: 'Out of scope — room-temperature photonics only.',
        createdAt: now,
        updatedAt: now,
      );

      final excluded = <AreaCandidate>[
        AreaCandidate(
          id: 'exc1',
          areaId: area.id,
          workId: _w4,
          decision: CandidateDecision.excluded,
          excludeReason: 'Wrong wavelength regime (X-ray)',
          discoveredAt: now,
          decidedAt: now,
          work: Work(
            id: _w4,
            title: 'X-Ray Bragg Grating Filters',
            publishedAt: DateTime.utc(2023, 3, 1),
            createdAt: now,
            updatedAt: now,
          ),
        ),
      ];

      final eqs = <AreaExtractionQuestion>[
        AreaExtractionQuestion(
          id: 'eq1',
          areaId: area.id,
          key: 'platform',
          label: 'Platform',
          questionText: 'What photonic platform is used?',
          displayOrder: 1,
          createdAt: now,
          updatedAt: now,
        ),
        AreaExtractionQuestion(
          id: 'eq2',
          areaId: area.id,
          key: 'loss',
          label: 'Propagation Loss',
          questionText: 'Reported loss figure?',
          displayOrder: 2,
          createdAt: now,
          updatedAt: now,
        ),
      ];

      final eqAnswers = <PaperQuestionAnswer>[
        PaperQuestionAnswer(
          id: 'pqa1',
          areaId: area.id,
          workId: _w1,
          questionId: 'eq1',
          answerText: 'InGaAsP microrings',
          updatedAt: now,
        ),
        PaperQuestionAnswer(
          id: 'pqa2',
          areaId: area.id,
          workId: _w3,
          questionId: 'eq2',
          answerText: '0.1 dB/cm — ultra-low',
          updatedAt: now,
        ),
      ];

      final bytes = await buildAreaPdfReport(
        area: area,
        options: const PdfDossierOptions(
          pageFormat: PdfDossierPageFormat.a4,
          includeAreaDecomposition: true,
          includeParetoAndFrontier: true,
          includeGenealogyAndBoundaries: true,
          includeExtractionMatrix: true,
        ),
        synthesisQuestions: synthQuestions,
        synthesisAnswers: synthAnswers,
        frontierQuestions: <ScientificQuestion>[q1, q2, qBridge, qDismissed],
        includedPapers: papers,
        excludedBoundaries: excluded,
        extractionQuestions: eqs,
        paperQuestionAnswers: eqAnswers,
        generatedAt: now,
      );

      expect(bytes.length, greaterThan(1000));
      expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
    });

    test('produces valid US Letter PDF with minimal empty data', () async {
      final now = DateTime.utc(2026, 12, 20);
      final area = ScientificArea(
        id: 'area_empty',
        userId: 'user_1',
        name: 'Minimal Area',
        description: '',
        createdAt: now,
        updatedAt: now,
      );

      final bytes = await buildAreaPdfReport(
        area: area,
        options: const PdfDossierOptions(
          pageFormat: PdfDossierPageFormat.letter,
          includeAreaDecomposition: true,
          includeParetoAndFrontier: true,
          includeGenealogyAndBoundaries: false,
          includeExtractionMatrix: false,
        ),
        generatedAt: now,
      );

      expect(bytes.length, greaterThan(1000));
      expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
    });

    test('splitPdfSafeChunks breaks long prose at sentence/word boundaries', () {
      final sentence =
          'Horizontal gene transfer reshapes microbial evolution across ecological niches. ';
      final longText = List<String>.filled(30, sentence).join();
      final chunks = splitPdfSafeChunks(longText, maxChars: 400);
      expect(chunks.length, greaterThan(4));
      for (final chunk in chunks) {
        expect(chunk.length, lessThanOrEqualTo(400));
        expect(chunk, isNotEmpty);
      }

      // Single giant token with no spaces still splits cleanly at maxChars.
      final unbroken = 'x' * 1100;
      final unbrokenChunks = splitPdfSafeChunks(unbroken, maxChars: 400);
      expect(unbrokenChunks, hasLength(3));
      expect(unbrokenChunks[0].length, 400);
      expect(unbrokenChunks[1].length, 400);
      expect(unbrokenChunks[2].length, 300);
    });

    test(
        'handles large multi-page corpus (90 papers, 12k-char monograph, 40 boundaries, 20 evidence rows) without hanging or overflowing',
        () async {
      final now = DateTime.utc(2027, 1, 1, 18, 0);
      final area = ScientificArea(
        id: 'area_large',
        userId: 'user_1',
        name: 'Modelling of horizontal gene transfer',
        description:
            'Mathematical, ecological, and phylogenetic modelling of horizontal gene transfer (HGT) across bacterial populations and plasmids. ' *
                6,
        queryConfig: const <String, dynamic>{'question_horizon': 'project'},
        lastSynthesizedAt: now,
        createdAt: now,
        updatedAt: now,
      );

      final papers = <IncludedPaperItem>[
        for (var i = 0; i < 90; i++)
          _makePaper(
            id: '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
            title:
                'HGT Model Study #$i: Plasmid Persistence, Conjugation Rates & Selection Trade-offs',
            authors: <String>['Author$i One', 'Author$i Two', 'Author$i Three'],
            year: 2018 + (i % 9),
            priority: i < 12 ? 1 : 2,
            doi: '10.1000/hgt.$i',
            venue: 'Journal of Theoretical Biology',
          ),
      ];

      final synthQuestions = <AreaSynthesisQuestion>[
        AreaSynthesisQuestion(
          id: 'sq1',
          areaId: area.id,
          key: 'area_regimes_core',
          questionText: 'Core Paradigm & Defining Regimes',
          isDefault: true,
          displayOrder: 1,
          createdAt: now,
          updatedAt: now,
        ),
        AreaSynthesisQuestion(
          id: 'sq2',
          areaId: area.id,
          key: 'mechanisms_consensus_arc',
          questionText: 'Established Mechanisms & Dead-Zone Length Test',
          isDefault: true,
          displayOrder: 2,
          createdAt: now,
          updatedAt: now,
        ),
      ];

      final giantUnbrokenParagraph = List<String>.generate(
        22,
        (int i) =>
            'Across regime $i, conjugation rate thresholds interact non-linearly with fitness costs and plasmid copy number dynamics [${papers[i].workId}] so equilibrium persistence depends jointly on immigration, segregation loss, and compensatory mutations.',
      ).join(' ');
      expect(giantUnbrokenParagraph.length, greaterThan(3000));

      final bulletBlock = List<String>.generate(
        40,
        (int i) =>
            '- **Finding ${i + 1}:** Parameter regime $i shifts coexistence boundary under spatial structuring [${papers[i].workId}, ${papers[(i + 1) % papers.length].workId}] — verified across deterministic ODE and stochastic individual-based simulations.',
      ).join('\n');

      final longSection1 =
          '### Core Regimes\n$giantUnbrokenParagraph\n\n### Detailed Synthesis\n$bulletBlock';
      expect(longSection1.length, greaterThan(12000));

      // ~750pt dead-zone length section (multiple paragraphs that previously
      // fell between usable page height and full page height).
      final deadZoneSection = List<String>.generate(
        10,
        (int i) =>
            'Paragraph $i: Spatial meta-population coupling shifts plasmid persistence thresholds across heterogeneous niches [${papers[i].workId}], creating transient bistability before compensatory adaptation stabilizes carriage.',
      ).join('\n\n');

      final synthAnswers = <String, AreaSynthesisAnswer>{
        'sq1': AreaSynthesisAnswer(
          id: 'sa1',
          areaId: area.id,
          questionId: 'sq1',
          answerMarkdown: longSection1,
          citedWorkIds: <String>[for (final p in papers.take(20)) p.workId],
          seedCount: 12,
          priority2Count: 78,
          modelUsed: 'gemini-4-neon',
          generatedAt: now,
        ),
        'sq2': AreaSynthesisAnswer(
          id: 'sa2',
          areaId: area.id,
          questionId: 'sq2',
          answerMarkdown: deadZoneSection,
          citedWorkIds: <String>[for (final p in papers.take(10)) p.workId],
          seedCount: 12,
          priority2Count: 78,
          modelUsed: 'gemini-4-neon',
          generatedAt: now,
        ),
      };

      final activeQuestions = <ScientificQuestion>[
        for (var i = 0; i < 15; i++)
          ScientificQuestion(
            id: 'q_$i',
            areaId: area.id,
            questionText:
                'Frontier Question $i: Does spatial niche heterogeneity expand plasmid coexistence boundaries beyond mean-field predictions?',
            rationale:
                'Synthesizes analytical ODE stability limits with stochastic biofilm simulations.',
            status: QuestionStatus.active,
            momentumScore: 0.4 + (i % 6) * 0.1,
            archetype: i.isEven
                ? QuestionArchetype.paretoBridge
                : QuestionArchetype.foundationalGap,
            tierProfile: i.isEven
                ? QuestionTierProfile.t1T2Bridge
                : QuestionTierProfile.t1Core,
            impactScore: 1 + (i % 5),
            feasibilityScore: 1 + ((i * 2) % 5),
            unlockSummary: 'Unlocks predictive antibiotic resistance risk maps.',
            firstWedge: 'Compare 2-patch ODE against lattice ABM at fixed cost.',
            isPinned: i < 2,
            bridgeRecipe: i == 0
                ? const BridgeRecipe(
                    t1Chassis: 'Two-patch plasmid conjugation ODE',
                    t2Intrusion: 'Ecological metacommunity percolation bounds',
                    droppedLeap: 'Assumes homogeneous spatial mixing',
                  )
                : null,
            createdAt: now,
            updatedAt: now,
            evidence: i == 0
                ? <QuestionEvidenceItem>[
                    for (var e = 0; e < 20; e++)
                      QuestionEvidenceItem(
                        id: 'ev_$e',
                        questionId: 'q_0',
                        areaId: area.id,
                        workId: papers[e].workId,
                        evidenceRole: EvidenceRole.supports,
                        findingNote:
                            'Evidence item $e demonstrating spatial rescue effect under episodic antibiotic selection with quantitative threshold bounds.',
                        createdAt: now,
                        updatedAt: now,
                        work: papers[e].work,
                        corpusTier: e < 6
                            ? CorpusTier.coreAnchor
                            : CorpusTier.peripheralBridging,
                      ),
                  ]
                : const <QuestionEvidenceItem>[],
            parentEdges: i > 0
                ? <QuestionLineageEdge>[
                    QuestionLineageEdge(
                      id: 'edge_$i',
                      areaId: area.id,
                      parentQuestionId: 'q_${i - 1}',
                      childQuestionId: 'q_$i',
                      relationType: LineageRelationType.branchedInto,
                      rationale: 'Refined mechanism hypothesis $i',
                      createdAt: now,
                    ),
                  ]
                : const <QuestionLineageEdge>[],
          ),
      ];

      final retiredQuestions = <ScientificQuestion>[
        for (var i = 0; i < 12; i++)
          ScientificQuestion(
            id: 'h_$i',
            areaId: area.id,
            questionText: 'Retired or dismissed hypothesis #$i on neutral drift.',
            status: i.isEven ? QuestionStatus.dismissed : QuestionStatus.resolved,
            boundaryReason: i.isEven ? 'Out of empirical modelling scope.' : null,
            createdAt: now,
            updatedAt: now,
          ),
      ];

      final excluded = <AreaCandidate>[
        for (var i = 0; i < 40; i++)
          AreaCandidate(
            id: 'exc_$i',
            areaId: area.id,
            workId: '99999999-0000-4000-8000-${i.toString().padLeft(12, '0')}',
            decision: CandidateDecision.excluded,
            excludeReason: 'off-topic experimental assay #$i',
            discoveredAt: now,
            decidedAt: now,
            work: Work(
              id: '99999999-0000-4000-8000-${i.toString().padLeft(12, '0')}',
              title: 'Excluded Clinical Cohort Study #$i',
              publishedAt: DateTime.utc(2024, 1, 1),
              createdAt: now,
              updatedAt: now,
            ),
          ),
      ];

      final eqs = <AreaExtractionQuestion>[
        for (var i = 0; i < 4; i++)
          AreaExtractionQuestion(
            id: 'eq_$i',
            areaId: area.id,
            key: 'col_$i',
            label: 'Extraction Col $i',
            questionText: 'What value for column $i?',
            displayOrder: i + 1,
            createdAt: now,
            updatedAt: now,
          ),
      ];

      final eqAnswers = <PaperQuestionAnswer>[
        for (final p in papers)
          for (final eq in eqs)
            PaperQuestionAnswer(
              id: 'pqa_${p.workId}_${eq.id}',
              areaId: area.id,
              workId: p.workId,
              questionId: eq.id,
              answerText:
                  'Structured extraction answer for ${p.work?.title} on ${eq.label}.',
              updatedAt: now,
            ),
      ];

      for (final format in PdfDossierPageFormat.values) {
        final bytes = await buildAreaPdfReport(
          area: area,
          options: PdfDossierOptions(
            pageFormat: format,
            includeAreaDecomposition: true,
            includeParetoAndFrontier: true,
            includeGenealogyAndBoundaries: true,
            includeExtractionMatrix: true,
          ),
          synthesisQuestions: synthQuestions,
          synthesisAnswers: synthAnswers,
          frontierQuestions: <ScientificQuestion>[
            ...activeQuestions,
            ...retiredQuestions,
          ],
          includedPapers: papers,
          excludedBoundaries: excluded,
          extractionQuestions: eqs,
          paperQuestionAnswers: eqAnswers,
          generatedAt: now,
        );

        expect(bytes.length, greaterThan(15000));
        expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
      }
    });

    test(
        'computeSharedParetoLayout separates collisions deterministically and keeps solo nodes unjittered',
        () {
      final now = DateTime.utc(2027, 1, 1);
      final qSoloA = ScientificQuestion(
        id: 'solo_a',
        areaId: 'area_1',
        questionText: 'Solo 3.5 / 4.5',
        impactScore: 4.5,
        feasibilityScore: 3.5,
        momentumScore: 0.9,
        createdAt: now,
        updatedAt: now,
      );
      final qCol1 = ScientificQuestion(
        id: 'col_1',
        areaId: 'area_1',
        questionText: 'Colliding 1',
        impactScore: 3.5,
        feasibilityScore: 2.5,
        momentumScore: 0.8,
        createdAt: now,
        updatedAt: now,
      );
      final qCol2 = ScientificQuestion(
        id: 'col_2',
        areaId: 'area_1',
        questionText: 'Colliding 2',
        impactScore: 3.5,
        feasibilityScore: 2.5,
        momentumScore: 0.7,
        createdAt: now,
        updatedAt: now,
      );

      final layout = computeSharedParetoLayout(
        <ScientificQuestion>[qSoloA, qCol1, qCol2],
      );
      expect(layout.offsetsById['solo_a'], (dx: 0.0, dy: 0.0));
      expect(layout.offsetsById['col_1'], (dx: -0.052, dy: 0.0));
      expect(layout.offsetsById['col_2'], (dx: 0.052, dy: 0.0));
      expect(
        layout.collidingCenters,
        const <ParetoPoint>[ParetoPoint(feasibility: 2.5, impact: 3.5)],
      );

      final qCol3 = ScientificQuestion(
        id: 'col_3',
        areaId: 'area_1',
        questionText: 'Colliding 3',
        impactScore: 3.5,
        feasibilityScore: 2.5,
        momentumScore: 0.6,
        createdAt: now,
        updatedAt: now,
      );
      final triLayout = computeSharedParetoLayout(
        <ScientificQuestion>[qSoloA, qCol1, qCol2, qCol3],
      );
      final angles = <double>{};
      for (final id in const <String>['col_1', 'col_2', 'col_3']) {
        final o = triLayout.offsetsById[id]!;
        final radius = math.sqrt(o.dx * o.dx + o.dy * o.dy);
        expect(radius, closeTo(0.064, 1e-9));
        angles.add(double.parse(math.atan2(o.dy, o.dx).toStringAsFixed(6)));
      }
      expect(angles, hasLength(3));
    });

    test(
        'renders untruncated scope, descriptive citations, disambiguation, alphabetical bibliography, brief titles, lineage mini-DAG, and full Pareto parity',
        () async {
      final now = DateTime.utc(2027, 1, 1, 20, 0);
      final longDescription =
          'This comprehensive research area investigates non-Hermitian photonic topological lattices and synthetic gauge fields under room-temperature operation. ' *
                  8 +
              'UNTRUNCATED_SCOPE_TAIL_SENTINEL_9421.';
      expect(longDescription.length, greaterThan(1000));

      final area = ScientificArea(
        id: 'area_wave2',
        userId: 'user_1',
        name: 'Non-Hermitian Topological Photonics',
        description: longDescription,
        queryConfig: const <String, dynamic>{
          'question_horizon': 'program',
          'keywords': <String>['non-Hermitian', 'topological edge modes'],
          'arxiv_categories': <String>['physics.optics', 'quant-ph'],
          'biorxiv_categories': <String>['biophysics'],
          'exclude_terms': <String>['X-ray Bragg', 'cryogenic qubit'],
          'frontier_constraints': <String>['Must operate at 300 K'],
        },
        lastSynthesizedAt: now,
        createdAt: now,
        updatedAt: now,
      );

      final papers = <IncludedPaperItem>[
        _makePaper(
          id: _w1,
          title: 'Alpha Non-Hermitian Skin Invariants',
          authors: const <String>['Ada Lovelace', 'Charles Babbage'],
          year: 2025,
          priority: 1,
          doi: '10.1038/alpha-2025',
          venue: 'Nature',
        ),
        _makePaper(
          id: _w3,
          title: 'Zeta Gain-Stabilized Ring Lattices',
          authors: const <String>['Ada Lovelace', 'Grace Hopper'],
          year: 2025,
          priority: 1,
          doi: '10.1038/zeta-2025',
          venue: 'Nature Physics',
        ),
        _makePaper(
          id: _w2,
          title: 'Single-Author Topological Router',
          authors: const <String>['Alan Turing'],
          year: 2026,
          priority: 2,
          arxivId: '2601.00421',
          venue: 'PRL',
        ),
      ];

      final synthQuestions = <AreaSynthesisQuestion>[
        AreaSynthesisQuestion(
          id: 'sq1',
          areaId: area.id,
          key: 'area_regimes_core',
          questionText: 'Core Regimes',
          isDefault: true,
          displayOrder: 1,
          createdAt: now,
          updatedAt: now,
        ),
      ];
      final synthAnswers = <String, AreaSynthesisAnswer>{
        'sq1': AreaSynthesisAnswer(
          id: 'sa1',
          areaId: area.id,
          questionId: 'sq1',
          answerMarkdown:
              'Skin effect invariants [$_w1] pair with gain stabilization [$_w3] and routing [$_w2, $_w1].',
          citedWorkIds: const <String>[_w1, _w2, _w3],
          seedCount: 2,
          priority2Count: 1,
          modelUsed: 'gemini-4-neon',
          generatedAt: now,
        ),
      };

      // Note: qUnscored has highest momentum so it becomes Q1 canonically!
      final qUnscored = ScientificQuestion(
        id: 'q_unscored',
        areaId: area.id,
        questionText:
            'Which substrate suppresses parasitic feedback across 100 coupled waveguides?',
        shortTitle: 'Substrate Feedback Suppression',
        rationale: 'Motivated by early skin effect reports [$_w1].',
        status: QuestionStatus.open,
        momentumScore: 0.99,
        createdAt: now,
        updatedAt: now,
      );
      final qPlateauA = ScientificQuestion(
        id: 'q_pa',
        areaId: area.id,
        questionText:
            'Can passive SiN lattices preserve unidirectional edge gain without active pumping?',
        shortTitle: 'Passive SiN Edge Gain',
        rationale: 'Synthesizes [$_w3] with router architecture [$_w2].',
        status: QuestionStatus.active,
        momentumScore: 0.90,
        archetype: QuestionArchetype.paretoBridge,
        tierProfile: QuestionTierProfile.t1T2Bridge,
        impactScore: 4.5,
        impactRationale: 'Eliminates external pump lasers [$_w1].',
        feasibilityScore: 3.5,
        feasibilityRationale: 'Uses foundry-ready SiN couplers [$_w2].',
        unlockSummary: 'Enables compact optical isolators [$_w2].',
        firstWedge: 'Simulate 8-ring lattice [$_w3].',
        bridgeRecipe: const BridgeRecipe(
          t1Chassis: 'Skin-effect ring lattice [$_w1]',
          t2Intrusion: 'Low-loss SiN coupler [$_w2]',
          droppedLeap: 'Active thermal pumping [$_w3]',
        ),
        isPinned: true,
        createdAt: now,
        updatedAt: now,
        evidence: <QuestionEvidenceItem>[
          QuestionEvidenceItem(
            id: 'ev_w2',
            questionId: 'q_pa',
            areaId: area.id,
            workId: _w2,
            evidenceRole: EvidenceRole.methodEnabler,
            findingNote: 'Measured low insertion loss [$_w3].',
            createdAt: now,
            updatedAt: now,
            work: papers[2].work,
            corpusTier: CorpusTier.peripheralBridging,
          ),
        ],
      );
      final qPlateauB = ScientificQuestion(
        id: 'q_pb',
        areaId: area.id,
        questionText: 'Weak-frontier plateau benchmark node',
        shortTitle: 'Plateau Benchmark',
        status: QuestionStatus.active,
        momentumScore: 0.80,
        tierProfile: QuestionTierProfile.t1Core,
        impactScore: 4.5,
        feasibilityScore: 2.5,
        createdAt: now,
        updatedAt: now,
      );
      final qParentHistorical = ScientificQuestion(
        id: 'h_parent',
        areaId: area.id,
        questionText:
            'Legacy question about single-ring loss budgeting in active cavities',
        shortTitle: 'Legacy Ring Loss',
        status: QuestionStatus.split,
        boundaryReason: 'Split after [$_w1] invalidated linear loss scaling.',
        createdAt: now.subtract(const Duration(days: 5)),
        updatedAt: now,
        childEdges: <QuestionLineageEdge>[
          QuestionLineageEdge(
            id: 'edge_split',
            areaId: area.id,
            parentQuestionId: 'h_parent',
            childQuestionId: 'q_pa',
            relationType: LineageRelationType.splitInto,
            rationale: 'Refined by [$_w2]',
            createdAt: now,
          ),
        ],
      );
      final excluded = <AreaCandidate>[
        AreaCandidate(
          id: 'exc_wave2',
          areaId: area.id,
          workId: _w4,
          decision: CandidateDecision.excluded,
          excludeReason: 'Wrong wavelength per [$_w1]',
          discoveredAt: now,
          decidedAt: now,
          work: Work(
            id: _w4,
            title: 'X-Ray Bragg Grating Study',
            authors: const <Author>[Author(name: 'Clara Barton')],
            publishedAt: DateTime.utc(2023, 2, 1),
            createdAt: now,
            updatedAt: now,
          ),
        ),
      ];

      final bytes = await buildAreaPdfReport(
        area: area,
        options: const PdfDossierOptions(
          pageFormat: PdfDossierPageFormat.a4,
          includeAreaDecomposition: true,
          includeParetoAndFrontier: true,
          includeGenealogyAndBoundaries: true,
          includeExtractionMatrix: false,
        ),
        synthesisQuestions: synthQuestions,
        synthesisAnswers: synthAnswers,
        frontierQuestions: <ScientificQuestion>[
          qUnscored,
          qPlateauA,
          qPlateauB,
          qParentHistorical,
        ],
        includedPapers: papers,
        excludedBoundaries: excluded,
        generatedAt: now,
      );

      expect(bytes.length, greaterThan(2000));
      expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');

      final rawStreams = _extractPdfTextStreams(bytes);
      final text = _extractPdfWords(rawStreams).replaceAll(RegExp(r'\s+'), ' ');

      // 1. Area Definition & Epistemic Scope (untruncated >1000 chars + metadata)
      expect(text, contains('Area Definition & Epistemic Scope'));
      expect(text, contains('UNTRUNCATED_SCOPE_TAIL_SENTINEL_9421.'));
      expect(text, contains('Tier 1'));
      expect(text, contains('Lovelace et al., 2025'));
      expect(text, contains('Program'));
      expect(text, contains('non-Hermitian, topological edge modes'));
      expect(text, contains('physics.optics, quant-ph'));
      expect(text, contains('biophysics'));
      expect(text, contains('X-ray Bragg, cryogenic qubit'));
      expect(text, contains('Must operate at 300 K'));

      // 2. Descriptive citations + disambiguation + no leaked raw UUIDs
      expect(text, contains('[Lovelace et al., 2025a]'));
      expect(text, contains('[Lovelace et al., 2025b]'));
      expect(text, contains('[Turing, 2026]'));
      expect(text, isNot(contains(_w1)));
      expect(text, isNot(contains(_w2)));
      expect(text, isNot(contains(_w3)));

      // 3. Alphabetical Unified Bibliography ordering (Barton < Lovelace 2025a < Lovelace 2025b < Turing)
      final bibIdx = text.indexOf('Unified Bibliography');
      expect(bibIdx, greaterThan(0));
      final bibText = text.substring(bibIdx);
      final posBarton = bibText.indexOf('[Barton, 2023]');
      final posLovA = bibText.indexOf('[Lovelace et al., 2025a]');
      final posLovB = bibText.indexOf('[Lovelace et al., 2025b]');
      final posTuring = bibText.indexOf('[Turing, 2026]');
      expect(posBarton, greaterThanOrEqualTo(0));
      expect(posLovA, greaterThan(posBarton));
      expect(posLovB, greaterThan(posLovA));
      expect(posTuring, greaterThan(posLovB));

      // 4. Canonical Q# parity (unscored is Q1, plateau A is Q2) + brief/full titles + rationales
      expect(text, contains('[Q1] Substrate Feedback Suppression'));
      expect(text, contains('[Q2] Passive SiN Edge Gain'));
      expect(
        text,
        contains(
          'Can passive SiN lattices preserve unidirectional edge gain without active pumping?',
        ),
      );
      expect(text, contains('Impact Rationale:'));
      expect(text, contains('Feasibility Rationale:'));

      // 5. All 4 Pareto quadrant labels + dashed minor gridlines + axis extensions
      expect(text, contains('MOONSHOTS'));
      expect(text, contains('STRATEGIC PARETO ZONE'));
      expect(text, contains('QUICK WINS'));
      expect(text, contains('LOW LEVERAGE'));
      expect(rawStreams, contains('[2 3] 0 d'));
      expect(rawStreams, contains('[3 3] 0 d'));
      expect(rawStreams, contains('[] 0 d'));

      // 6. Part III brief-title transition rows & compact vector lineage mini-DAG
      expect(text, contains('Lineage Mini-DAG'));
      expect(
        text,
        contains('H1 ("Legacy Ring Loss") --[Split into]--> Q2 ("Passive SiN Edge Gain")'),
      );
      expect(text, contains('Wrong wavelength per [Lovelace et al., 2025a]'));

      // 7. Y-axis label rotation matrix check: PDF is y-up, so +pi/2 emits
      // `0 1 -1 0 ... cm` (counter-clockwise, reading bottom-to-top like GUI).
      expect(text, contains('Impact (1-5)'));
      expect(
        rawStreams,
        matches(RegExp(r'0 1 -1 0 [0-9.\-]+ [0-9.\-]+ cm[^\n]*\[\(Impact\)\]TJ')),
      );
    });

    test(
        'renders half-step Pareto scores, colliding nodes, and dashed minor gridlines cleanly',
        () async {
      final now = DateTime.utc(2027, 1, 1, 20, 0);
      final area = ScientificArea(
        id: 'area_half',
        userId: 'user_1',
        name: 'Half-Step Pareto Verification',
        description: 'Verifies 0.5-step Pareto plot and score formatting.',
        createdAt: now,
        updatedAt: now,
      );
      final questions = <ScientificQuestion>[
        ScientificQuestion(
          id: 'qh_1',
          areaId: area.id,
          questionText: 'Half-step solo node',
          impactScore: 4.5,
          feasibilityScore: 3.5,
          momentumScore: 0.85,
          status: QuestionStatus.active,
          createdAt: now,
          updatedAt: now,
        ),
        ScientificQuestion(
          id: 'qh_2',
          areaId: area.id,
          questionText: 'Integer score formatted without trailing .0',
          impactScore: 4.0,
          feasibilityScore: 4.0,
          momentumScore: 0.75,
          status: QuestionStatus.active,
          createdAt: now,
          updatedAt: now,
        ),
        ScientificQuestion(
          id: 'qh_3',
          areaId: area.id,
          questionText: 'Colliding node A',
          impactScore: 3.5,
          feasibilityScore: 2.5,
          momentumScore: 0.6,
          status: QuestionStatus.active,
          createdAt: now,
          updatedAt: now,
        ),
        ScientificQuestion(
          id: 'qh_4',
          areaId: area.id,
          questionText: 'Colliding node B',
          impactScore: 3.5,
          feasibilityScore: 2.5,
          momentumScore: 0.55,
          status: QuestionStatus.active,
          createdAt: now,
          updatedAt: now,
        ),
      ];

      final bytes = await buildAreaPdfReport(
        area: area,
        options: const PdfDossierOptions(
          pageFormat: PdfDossierPageFormat.a4,
          includeAreaDecomposition: false,
          includeParetoAndFrontier: true,
          includeGenealogyAndBoundaries: false,
          includeExtractionMatrix: false,
        ),
        frontierQuestions: questions,
        generatedAt: now,
      );

      expect(bytes.length, greaterThan(1000));
      expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');

      final extracted = _extractPdfTextStreams(bytes);
      final extractedText = _extractPdfWords(extracted);
      expect(extractedText, contains('Impact: 4.5/5'));
      expect(extractedText, contains('Feasibility: 3.5/5'));
      expect(extractedText, contains('Impact: 4/5'));
      expect(extractedText, contains('Feasibility: 4/5'));
      expect(extractedText, contains('Impact: 3.5/5'));
      expect(extractedText, contains('Feasibility: 2.5/5'));
      expect(extractedText, isNot(contains('Impact: 4.0/5')));
      expect(extractedText, isNot(contains('Feasibility: 4.0/5')));
      expect(extracted, contains('[2 3] 0 d'));
      expect(extracted, contains('[] 0 d'));
    });
  });
}

String _extractPdfWords(String contentStream) {
  final matches = RegExp(r'\[\((.*?)\)\]TJ').allMatches(contentStream);
  return matches
      .map((Match m) => (m.group(1) ?? '').replaceAll(r'\(', '(').replaceAll(r'\)', ')'))
      .join(' ');
}

String _extractPdfTextStreams(List<int> pdfBytes) {
  final raw = latin1.decode(pdfBytes, allowInvalid: true);
  final buffer = StringBuffer();
  final streamMarker = RegExp(r'stream\r?\n');
  var searchFrom = 0;
  while (true) {
    final startMatch = streamMarker.firstMatch(raw.substring(searchFrom));
    if (startMatch == null) break;
    final dataStart = searchFrom + startMatch.end;
    final endIndex = raw.indexOf('endstream', dataStart);
    if (endIndex < 0) break;
    var dataEnd = endIndex;
    while (dataEnd > dataStart &&
        (pdfBytes[dataEnd - 1] == 0x0A || pdfBytes[dataEnd - 1] == 0x0D)) {
      dataEnd--;
    }
    final slice = pdfBytes.sublist(dataStart, dataEnd);
    try {
      buffer.writeln(latin1.decode(zlib.decode(slice), allowInvalid: true));
    } catch (_) {
      buffer.writeln(latin1.decode(slice, allowInvalid: true));
    }
    searchFrom = endIndex + 'endstream'.length;
  }
  return buffer.toString();
}
