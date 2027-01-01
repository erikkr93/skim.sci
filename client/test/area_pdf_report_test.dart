import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skim_sci/models/skim_models.dart';
import 'package:skim_sci/screens/area_synthesis_screen.dart';
import 'package:skim_sci/theme/skim_theme.dart';
import 'package:skim_sci/utils/area_pdf_report.dart';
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
    test('maps inline UUIDs to sequential numeric [1], [2, 5] citations', () {
      final mapper = AcademicCitationMapper(
        knownWorkIds: <String>{_w1, _w2, _w3, _w4, _w5},
      );

      expect(
        mapInlineCitationsToNumeric('First claim [$_w1].', mapper),
        'First claim [1].',
      );
      expect(
        mapInlineCitationsToNumeric(
          'Later refs [$_w2], [$_w3], [$_w4], [$_w5].',
          mapper,
        ),
        'Later refs [2], [3], [4], [5].',
      );
      // Multi-citation sorted ascending and deduplicated.
      expect(
        mapInlineCitationsToNumeric('Combined [$_w5, $_w2, $_w5].', mapper),
        'Combined [2, 5].',
      );
      // Unknown UUID left unchanged when knownWorkIds is enforced.
      expect(
        mapInlineCitationsToNumeric('Unknown [$_wUnknown].', mapper),
        'Unknown [$_wUnknown].',
      );
      expect(mapper.orderedWorkIds, <String>[_w1, _w2, _w3, _w4, _w5]);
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
        'computeParetoCollisionOffsets jitters only colliding coordinates within r <= 0.07',
        () {
      final now = DateTime.utc(2027, 1, 1);
      final qSoloA = ScientificQuestion(
        id: 'solo_a',
        areaId: 'area_1',
        questionText: 'Solo 3.5 / 4.5',
        impactScore: 4.5,
        feasibilityScore: 3.5,
        createdAt: now,
        updatedAt: now,
      );
      final qSoloB = ScientificQuestion(
        id: 'solo_b',
        areaId: 'area_1',
        questionText: 'Solo 4.0 / 4.5',
        impactScore: 4.5,
        feasibilityScore: 4.0,
        createdAt: now,
        updatedAt: now,
      );
      final qCol1 = ScientificQuestion(
        id: 'col_1',
        areaId: 'area_1',
        questionText: 'Colliding 1',
        impactScore: 3.5,
        feasibilityScore: 2.5,
        createdAt: now,
        updatedAt: now,
      );
      final qCol2 = ScientificQuestion(
        id: 'col_2',
        areaId: 'area_1',
        questionText: 'Colliding 2',
        impactScore: 3.5,
        feasibilityScore: 2.5,
        createdAt: now,
        updatedAt: now,
      );
      final qCol3 = ScientificQuestion(
        id: 'col_3',
        areaId: 'area_1',
        questionText: 'Colliding 3',
        impactScore: 3.5,
        feasibilityScore: 2.5,
        createdAt: now,
        updatedAt: now,
      );

      final offsets = computeParetoCollisionOffsets(
        <ScientificQuestion>[qSoloA, qSoloB, qCol1, qCol2, qCol3],
      );
      final reversed = computeParetoCollisionOffsets(
        <ScientificQuestion>[qCol3, qSoloB, qCol2, qCol1, qSoloA],
      );

      expect(offsets['solo_a'], (dx: 0.0, dy: 0.0));
      expect(offsets['solo_b'], (dx: 0.0, dy: 0.0));

      final angles = <double>{};
      for (final id in const <String>['col_1', 'col_2', 'col_3']) {
        final o = offsets[id]!;
        final radius = math.sqrt(o.dx * o.dx + o.dy * o.dy);
        expect(radius, greaterThan(0.0));
        expect(radius, lessThanOrEqualTo(0.07));
        angles.add(double.parse(math.atan2(o.dy, o.dx).toStringAsFixed(6)));
        expect(o.dx, closeTo(reversed[id]!.dx, 1e-12));
        expect(o.dy, closeTo(reversed[id]!.dy, 1e-12));
      }
      expect(angles, hasLength(3));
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
  return matches.map((Match m) => m.group(1) ?? '').join(' ');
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
