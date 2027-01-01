import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:skim_sci/models/llm_defaults.dart';
import 'package:skim_sci/models/skim_models.dart';
import 'package:skim_sci/utils/csv_export.dart';
import 'package:skim_sci/utils/fulltext_metadata_verifier.dart';
import 'package:skim_sci/utils/pareto_layout.dart';

void main() {
  group('ScientificArea', () {
    test('round-trips JSON with query_config lists and nullable last_scanned_at', () {
      final json = <String, dynamic>{
        'id': '11111111-1111-1111-1111-111111111111',
        'user_id': '22222222-2222-2222-2222-222222222222',
        'name': 'Protein Diffusion',
        'description': 'De novo protein design with flow matching and diffusion models.',
        'query_config': <String, dynamic>{
          'keywords': <String>['diffusion', 'SE(3)', 'flow matching'],
          'exclude_terms': <String>['survey'],
          'arxiv_categories': <String>['q-bio.BM', 'cs.LG'],
          'biorxiv_categories': <String>['bioinformatics', 'genomics'],
          'search_queries': <String>['protein diffusion design'],
        },
        'scan_enabled': true,
        'last_scanned_at': null,
        'created_at': '2026-12-19T05:00:00Z',
        'updated_at': '2026-12-19T05:05:00Z',
      };

      final area = ScientificArea.fromJson(json);
      expect(area.id, json['id']);
      expect(area.name, 'Protein Diffusion');
      expect(area.scanEnabled, isTrue);
      expect(area.lastScannedAt, isNull);
      expect(area.keywords, <String>['diffusion', 'SE(3)', 'flow matching']);
      expect(area.excludeTerms, <String>['survey']);
      expect(area.arxivCategories, <String>['q-bio.BM', 'cs.LG']);
      expect(area.biorxivCategories, <String>['bioinformatics', 'genomics']);
      expect(area.searchQueries, <String>['protein diffusion design']);

      final encoded = area.toJson();
      expect(encoded['name'], 'Protein Diffusion');
      expect(encoded['scan_enabled'], isTrue);
      expect(encoded['last_scanned_at'], isNull);
      expect(encoded['query_config'], isA<Map<String, dynamic>>());
    });
  });

  group('AreaScanRun', () {
    test('parses scan run payload and enum values', () {
      final run = AreaScanRun.fromJson(<String, dynamic>{
        'id': 'run-1',
        'area_id': 'area-1',
        'started_at': '2026-12-19T05:00:00Z',
        'finished_at': '2026-12-19T05:02:15Z',
        'status': 'completed',
        'candidates_found': 42,
        'candidates_added': 12,
        'error_message': null,
        'stats': <String, dynamic>{'openalex': 20, 'arxiv': 22},
      });

      expect(run.status, ScanRunStatus.completed);
      expect(run.candidatesFound, 42);
      expect(run.candidatesAdded, 12);
      expect(run.stats['arxiv'], 22);
      expect(run.toJson()['status'], 'completed');
    });
  });

  group('Work', () {
    test('parses authors, metadata, identifiers, and computes primaryUrl', () {
      final work = Work.fromJson(<String, dynamic>{
        'id': 'work-1',
        'doi': '10.1038/s41586-026-00001-x',
        'arxiv_id': '2612.01234',
        'pmid': '39999999',
        'openalex_id': 'W123456',
        's2_paper_id': 'abc123',
        'title_fingerprint': 'flow-matching-binders',
        'title': 'Equivariant Flow Matching for Binder Design',
        'abstract': 'We introduce an equivariant flow matching model.',
        'authors': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'Ada Lovelace',
            'affiliation': 'Analytical Institute',
            'orcid': '0000-0001-2345-6789',
          },
          <String, dynamic>{'name': 'Grace Hopper'},
          <String, dynamic>{'name': 'Alan Turing'},
          <String, dynamic>{'name': 'Barbara Liskov'},
        ],
        'venue': 'Nature',
        'published_at': '2026-12-10',
        'oa_url': null,
        'fulltext_source': 'epmc_xml',
        'fulltext_storage_path': 'works/work-1/fulltext.md',
        'metadata': <String, dynamic>{'pmcid': 'PMC1234567'},
        'created_at': '2026-12-19T05:01:00Z',
        'updated_at': '2026-12-19T05:01:00Z',
      });

      expect(work.fulltextSource, FulltextSource.epmcXml);
      expect(
        work.formattedAuthors,
        'Ada Lovelace, Grace Hopper, Alan Turing et al.',
      );
      expect(
        work.primaryUrl.toString(),
        'https://doi.org/10.1038/s41586-026-00001-x',
      );
      expect(work.metadata['pmcid'], 'PMC1234567');

      final json = work.toJson();
      expect(json['published_at'], '2026-12-10');
      expect(json['fulltext_source'], 'epmc_xml');
      expect(json['abstract'], 'We introduce an equivariant flow matching model.');
    });

    test('falls back to arXiv URL when oa_url and doi are null', () {
      final work = Work.fromJson(<String, dynamic>{
        'id': 'work-2',
        'title': 'Preprint Only Study',
        'arxiv_id': '2612.99999',
        'fulltext_source': 'none',
        'created_at': '2026-12-19T05:01:00Z',
        'updated_at': '2026-12-19T05:01:00Z',
      });
      expect(work.primaryUrl.toString(), 'https://arxiv.org/abs/2612.99999');
      expect(work.formattedAuthors, 'Unknown authors');
      expect(work.fulltextSource, FulltextSource.none);
    });
  });

  group('AreaCandidate', () {
    test('parses nested works join and round-trips decision updates', () {
      final candidate = AreaCandidate.fromJson(<String, dynamic>{
        'id': 'cand-1',
        'area_id': 'area-1',
        'work_id': 'work-1',
        'scan_run_id': 'run-1',
        'is_seed': false,
        'discovery_channels': <String>['openalex', 'semantic_scholar_rec'],
        'relevance_score': 0.87,
        'match_rationale': 'Directly targets de novo binder design.',
        'tldr': 'Fast equivariant flow matching improves success rate by 2x.',
        'decision': 'pending',
        'exclude_reason': null,
        'decided_at': null,
        'discovered_at': '2026-12-19T05:02:00Z',
        'works': <String, dynamic>{
          'id': 'work-1',
          'title': 'Equivariant Flow Matching',
          'authors': <Map<String, dynamic>>[
            <String, dynamic>{'name': 'Ada Lovelace'},
          ],
          'fulltext_source': 'arxiv_src',
          'created_at': '2026-12-19T05:00:00Z',
          'updated_at': '2026-12-19T05:00:00Z',
        },
      });

      expect(candidate.decision, CandidateDecision.pending);
      expect(candidate.relevanceScore, closeTo(0.87, 0.0001));
      expect(candidate.discoveryChannels, hasLength(2));
      expect(candidate.work?.title, 'Equivariant Flow Matching');
      expect(candidate.work?.fulltextSource, FulltextSource.arxivSrc);

      final excluded = candidate.copyWith(
        decision: CandidateDecision.excluded,
        excludeReason: 'off-topic',
      );
      expect(excluded.decision, CandidateDecision.excluded);
      expect(excluded.excludeReason, 'off-topic');

      final json = excluded.toJson();
      expect(json['decision'], 'excluded');
      expect(json['works'], isA<Map<String, dynamic>>());
    });
  });

  group('PaperAnalysis', () {
    test('parses structured findings, tags, depth, and status', () {
      final analysis = PaperAnalysis.fromJson(<String, dynamic>{
        'id': 'an-1',
        'area_id': 'area-1',
        'work_id': 'work-1',
        'status': 'completed',
        'analysis_depth': 'full_text',
        'main_findings_summary': 'Doubles wet-lab binding hit rate.',
        'findings_structured': <String, dynamic>{
          'core_claim': 'SE(3) flow matching outperforms diffusion sampling.',
          'methodology': 'Evaluated on 12 therapeutic targets.',
          'key_results': <String>['2.1x hit rate', '4x faster sampling'],
          'limitations': <String>['Limited to single-chain binders'],
          'evidence_strength': 'strong',
          'grounding_quotes': <String>['We observe a 2.1x increase in affinity.'],
        },
        'frontier_movement_summary': 'Shifts sampling paradigm to flow matching.',
        'methods_tags': <String>['flow matching', 'SE(3)'],
        'datasets_tags': <String>['PDBBind'],
        'novelty_score': 0.91,
        'model_used': 'gemini-2.5-flash',
        'error_message': null,
        'created_at': '2026-12-19T06:00:00Z',
        'updated_at': '2026-12-19T06:01:00Z',
      });

      expect(analysis.status, AnalysisStatus.completed);
      expect(analysis.analysisDepth, AnalysisDepth.fullText);
      expect(analysis.findingsStructured.isEmpty, isFalse);
      expect(analysis.findingsStructured.keyResults, hasLength(2));
      expect(analysis.findingsStructured.evidenceStrength, 'strong');
      expect(analysis.methodsTags, contains('flow matching'));
      expect(analysis.datasetsTags, contains('PDBBind'));
      expect(analysis.noveltyScore, closeTo(0.91, 0.0001));

      final roundTrip = PaperAnalysis.fromJson(analysis.toJson());
      expect(roundTrip.analysisDepth, AnalysisDepth.fullText);
      expect(roundTrip.findingsStructured.coreClaim,
          analysis.findingsStructured.coreClaim);
    });

    test('handles minimal queued analysis payload with defaults', () {
      final analysis = PaperAnalysis.fromJson(<String, dynamic>{
        'id': 'an-2',
        'area_id': 'area-1',
        'work_id': 'work-2',
        'status': 'queued',
        'analysis_depth': 'abstract_only',
        'findings_structured': <String, dynamic>{},
        'created_at': '2026-12-19T06:00:00Z',
        'updated_at': '2026-12-19T06:00:00Z',
      });

      expect(analysis.status, AnalysisStatus.queued);
      expect(analysis.analysisDepth, AnalysisDepth.abstractOnly);
      expect(analysis.findingsStructured.isEmpty, isTrue);
      expect(analysis.methodsTags, isEmpty);
      expect(analysis.datasetsTags, isEmpty);
    });
  });

  group('PaperRelation', () {
    test('parses every relation_type enum value', () {
      for (final type in RelationType.values) {
        final rel = PaperRelation.fromJson(<String, dynamic>{
          'id': 'rel-${type.value}',
          'area_id': 'area-1',
          'source_work_id': 'work-2',
          'target_work_id': 'work-1',
          'relation_type': type.value,
          'similarity_score': 0.78,
          'explanation': 'Relation explanation for ${type.value}.',
          'created_at': '2026-12-19T06:05:00Z',
        });

        expect(rel.relationType, type);
        expect(rel.toJson()['relation_type'], type.value);
      }
    });
  });

  group('ScientificQuestion & QuestionEvent', () {
    test('parses question with nested timeline events', () {
      final question = ScientificQuestion.fromJson(<String, dynamic>{
        'id': 'q-1',
        'area_id': 'area-1',
        'question_text': 'Can flow matching design multi-chain complexes zero-shot?',
        'rationale': 'Current models focus primarily on single-chain binders.',
        'status': 'partially_addressed',
        'momentum_score': 3.5,
        'created_at': '2026-12-01T10:00:00Z',
        'updated_at': '2026-12-19T06:10:00Z',
        'question_events': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'ev-1',
            'question_id': 'q-1',
            'area_id': 'area-1',
            'work_id': 'work-1',
            'event_type': 'evidence_added',
            'summary': 'New benchmark demonstrates partial success on dimers.',
            'previous_text': null,
            'new_text': null,
            'created_at': '2026-12-19T06:10:00Z',
          },
          <String, dynamic>{
            'id': 'ev-2',
            'question_id': 'q-1',
            'area_id': 'area-1',
            'work_id': null,
            'event_type': 'created',
            'summary': 'Initial open question created from seed set.',
            'previous_text': null,
            'new_text': 'Can flow matching design multi-chain complexes zero-shot?',
            'created_at': '2026-12-01T10:00:00Z',
          },
        ],
      });

      expect(question.status, QuestionStatus.partiallyAddressed);
      expect(question.momentumScore, closeTo(3.5, 0.0001));
      expect(question.events, hasLength(2));
      expect(question.events.first.eventType, QuestionEventType.evidenceAdded);
      expect(question.events.last.eventType, QuestionEventType.created);

      final roundTrip = ScientificQuestion.fromJson(question.toJson());
      expect(roundTrip.status, QuestionStatus.partiallyAddressed);
      expect(roundTrip.events, hasLength(2));
    });
  });

  group('AreaCandidate priority & IncludedPaperItem', () {
    test('defaults priority to 1 for seeds and 2 otherwise', () {
      final seedCandidate = AreaCandidate.fromJson(<String, dynamic>{
        'id': 'cand-seed',
        'area_id': 'area-1',
        'work_id': 'work-1',
        'is_seed': true,
        'discovered_at': '2026-12-19T05:00:00Z',
      });
      expect(seedCandidate.priority, 1);
      expect(seedCandidate.isPriority1, isTrue);
      expect(seedCandidate.toJson()['priority'], 1);

      final regularCandidate = AreaCandidate.fromJson(<String, dynamic>{
        'id': 'cand-reg',
        'area_id': 'area-1',
        'work_id': 'work-2',
        'is_seed': false,
        'priority': 2,
        'discovered_at': '2026-12-19T05:00:00Z',
      });
      expect(regularCandidate.priority, 2);
      expect(regularCandidate.isPriority1, isFalse);

      final promoted = regularCandidate.copyWith(priority: 1);
      expect(promoted.priority, 1);
      expect(promoted.isSeed, isTrue);
      expect(promoted.isPriority1, isTrue);

      final item = IncludedPaperItem(candidate: promoted);
      expect(item.priority, 1);
      expect(item.isPriority1, isTrue);
      expect(item.corpusTier, CorpusTier.coreAnchor);
    });
  });

  group('CorpusTier nomenclature', () {
    test('exposes monograph labels, mappings, and tooltip explanations', () {
      expect(CorpusTier.coreAnchor.priorityValue, 1);
      expect(CorpusTier.coreAnchor.name, 'Core Anchor');
      expect(CorpusTier.coreAnchor.pluralName, 'Core Anchors');
      expect(CorpusTier.coreAnchor.tierLabel, 'Tier 1 · Defining');
      expect(CorpusTier.coreAnchor.fullLabel, 'Core Anchor · Tier 1 Defining');
      expect(
        CorpusTier.coreAnchor.csvLabel,
        'Tier 1 · Defining (Core Anchor)',
      );
      expect(
        CorpusTier.coreAnchor.tooltipMessage,
        contains('canonical problem space'),
      );
      expect(
        CorpusTier.coreAnchor.tooltipMessage,
        contains('Defines what matters (impact)'),
      );

      expect(CorpusTier.peripheralBridging.priorityValue, 2);
      expect(CorpusTier.peripheralBridging.name, 'Peripheral / Partial');
      expect(CorpusTier.peripheralBridging.tierLabel, 'Tier 2 · Bridging');
      expect(
        CorpusTier.peripheralBridging.fullLabel,
        'Peripheral / Partial · Tier 2 Bridging',
      );
      expect(
        CorpusTier.peripheralBridging.csvLabel,
        'Tier 2 · Bridging (Peripheral / Partial)',
      );
      expect(
        CorpusTier.peripheralBridging.tooltipMessage,
        contains('Core × Periphery recombinations'),
      );

      expect(CorpusTier.negativeBoundary.priorityValue, isNull);
      expect(CorpusTier.negativeBoundary.name, 'Excluded Work');
      expect(CorpusTier.negativeBoundary.pluralName, 'Excluded Works');
      expect(CorpusTier.negativeBoundary.tierLabel, 'Negative Boundary');
      expect(
        CorpusTier.negativeBoundary.fullLabel,
        'Excluded Work · Negative Boundary',
      );
      expect(
        CorpusTier.negativeBoundary.csvLabel,
        'Negative Boundary (Excluded Work)',
      );
      expect(
        CorpusTier.negativeBoundary.tooltipMessage,
        contains('Prevents scope drift'),
      );

      expect(CorpusTier.fromPriority(1), CorpusTier.coreAnchor);
      expect(
        CorpusTier.fromPriority(2, isSeed: true),
        CorpusTier.coreAnchor,
      );
      expect(CorpusTier.fromPriority(2), CorpusTier.peripheralBridging);

      final now = DateTime.utc(2026, 12, 19);
      final coreCand = AreaCandidate(
        id: 'c-core',
        areaId: 'a1',
        workId: 'w1',
        priority: 1,
        isSeed: true,
        decision: CandidateDecision.included,
        discoveredAt: now,
      );
      final bridgingCand = AreaCandidate(
        id: 'c-bridge',
        areaId: 'a1',
        workId: 'w2',
        priority: 2,
        isSeed: false,
        decision: CandidateDecision.included,
        discoveredAt: now,
      );
      final excludedCand = AreaCandidate(
        id: 'c-exc',
        areaId: 'a1',
        workId: 'w3',
        priority: 2,
        isSeed: false,
        decision: CandidateDecision.excluded,
        excludeReason: 'off-topic',
        discoveredAt: now,
      );

      expect(coreCand.corpusTier, CorpusTier.coreAnchor);
      expect(bridgingCand.corpusTier, CorpusTier.peripheralBridging);
      expect(excludedCand.corpusTier, CorpusTier.negativeBoundary);
      expect(
        CorpusTier.fromCandidate(excludedCand),
        CorpusTier.negativeBoundary,
      );
      expect(
        IncludedPaperItem(candidate: coreCand).corpusTier,
        CorpusTier.coreAnchor,
      );
      expect(
        IncludedPaperItem(candidate: bridgingCand).corpusTier,
        CorpusTier.peripheralBridging,
      );
    });
  });

  group('Extraction, Synthesis & Chat models', () {
    test('AreaExtractionQuestion round-trips JSON', () {
      final q = AreaExtractionQuestion.fromJson(<String, dynamic>{
        'id': 'eq-1',
        'area_id': 'area-1',
        'key': 'methods_used',
        'label': 'Methods',
        'question_text': 'What methods are used?',
        'is_default': true,
        'display_order': 3,
        'is_active': true,
        'created_at': '2026-12-19T05:00:00Z',
        'updated_at': '2026-12-19T05:05:00Z',
      });
      expect(q.key, 'methods_used');
      expect(q.label, 'Methods');
      expect(q.isDefault, isTrue);
      expect(q.displayOrder, 3);
      expect(q.isActive, isTrue);

      final rt = AreaExtractionQuestion.fromJson(q.toJson());
      expect(rt.questionText, 'What methods are used?');
      expect(rt.isDefault, isTrue);
    });

    test('PaperQuestionAnswer round-trips JSON', () {
      final a = PaperQuestionAnswer.fromJson(<String, dynamic>{
        'id': 'pqa-1',
        'area_id': 'area-1',
        'work_id': 'work-1',
        'question_id': 'eq-1',
        'answer_text': 'SE(3) flow matching.',
        'confidence': 'high',
        'evidence_quote': 'We train an SE(3)-equivariant flow matching model.',
        'updated_at': '2026-12-19T06:00:00Z',
      });
      expect(a.confidence, 'high');
      expect(a.evidenceQuote, contains('SE(3)-equivariant'));

      final rt = PaperQuestionAnswer.fromJson(a.toJson());
      expect(rt.answerText, 'SE(3) flow matching.');
      expect(rt.questionId, 'eq-1');
    });

    test('AreaSynthesisQuestion round-trips JSON', () {
      final sq = AreaSynthesisQuestion.fromJson(<String, dynamic>{
        'id': 'sq-1',
        'area_id': 'area-1',
        'key': 'recent_major_findings',
        'question_text': 'What are the recent major findings in this area?',
        'is_default': true,
        'display_order': 1,
        'is_active': true,
        'created_at': '2026-12-19T05:00:00Z',
        'updated_at': '2026-12-19T05:00:00Z',
      });
      expect(sq.key, 'recent_major_findings');
      expect(sq.isDefault, isTrue);

      final rt = AreaSynthesisQuestion.fromJson(sq.toJson());
      expect(rt.displayOrder, 1);
    });

    test('AreaSynthesisAnswer round-trips JSON', () {
      final sa = AreaSynthesisAnswer.fromJson(<String, dynamic>{
        'id': 'sa-1',
        'area_id': 'area-1',
        'question_id': 'sq-1',
        'answer_markdown': 'Flow matching **doubles** hit rates.',
        'cited_work_ids': <String>['work-1', 'work-2'],
        'seed_count': 3,
        'priority2_count': 12,
        'model_used': 'gemini-3.5-flash-lite',
        'generated_at': '2026-12-19T07:00:00Z',
      });
      expect(sa.citedWorkIds, <String>['work-1', 'work-2']);
      expect(sa.seedCount, 3);
      expect(sa.priority2Count, 12);
      expect(sa.modelUsed, 'gemini-3.5-flash-lite');

      final rt = AreaSynthesisAnswer.fromJson(sa.toJson());
      expect(rt.answerMarkdown, sa.answerMarkdown);
    });

    test('AreaChatSession & AreaChatMessage round-trip JSON', () {
      final session = AreaChatSession.fromJson(<String, dynamic>{
        'id': 'sess-1',
        'area_id': 'area-1',
        'user_id': 'user-1',
        'title': 'Breakthroughs in seed papers',
        'scope': 'seeds_only',
        'created_at': '2026-12-19T08:00:00Z',
        'updated_at': '2026-12-19T08:05:00Z',
      });
      expect(session.scope, 'seeds_only');
      expect(AreaChatSession.fromJson(session.toJson()).title,
          'Breakthroughs in seed papers');

      final msg = AreaChatMessage.fromJson(<String, dynamic>{
        'id': 'msg-1',
        'session_id': 'sess-1',
        'area_id': 'area-1',
        'role': 'assistant',
        'content': 'Based on your P1 seeds, sampling speed improved 4x.',
        'cited_work_ids': <String>['work-1'],
        'model_used': 'gemini-3.5-flash-lite',
        'created_at': '2026-12-19T08:05:00Z',
      });
      expect(msg.role, 'assistant');
      expect(msg.citedWorkIds, <String>['work-1']);
      expect(AreaChatMessage.fromJson(msg.toJson()).content, msg.content);
    });
  });

  group('CSV export', () {
    test('escapes commas, quotes, and newlines per RFC 4180', () {
      expect(escapeCsvField('simple'), 'simple');
      expect(escapeCsvField('a, b'), '"a, b"');
      expect(escapeCsvField('say "hello"'), '"say ""hello"""');
      expect(escapeCsvField('line1\nline2'), '"line1\nline2"');
    });

    test('builds extraction matrix with active sorted columns and priorities', () {
      final now = DateTime.utc(2026, 12, 19);
      final papers = <IncludedPaperItem>[
        IncludedPaperItem(
          candidate: AreaCandidate(
            id: 'c1',
            areaId: 'a1',
            workId: 'w1',
            isSeed: true,
            priority: 1,
            discoveredAt: now,
            work: Work(
              id: 'w1',
              title: 'Alpha, "Beta"\nStudy',
              authors: const <Author>[Author(name: 'Ada Lovelace')],
              venue: 'Nature',
              publishedAt: DateTime.utc(2026, 5, 1),
              doi: '10.1000/xyz',
              createdAt: now,
              updatedAt: now,
            ),
          ),
        ),
        IncludedPaperItem(
          candidate: AreaCandidate(
            id: 'c2',
            areaId: 'a1',
            workId: 'w2',
            isSeed: false,
            priority: 2,
            discoveredAt: now,
            work: Work(
              id: 'w2',
              title: 'Gamma Study',
              authors: const <Author>[Author(name: 'Alan Turing')],
              arxivId: '2612.00001',
              createdAt: now,
              updatedAt: now,
            ),
          ),
        ),
      ];

      final questions = <AreaExtractionQuestion>[
        AreaExtractionQuestion(
          id: 'q2',
          areaId: 'a1',
          key: 'methods',
          label: 'Methods',
          questionText: 'What methods?',
          displayOrder: 2,
          isActive: true,
          createdAt: now,
          updatedAt: now,
        ),
        AreaExtractionQuestion(
          id: 'q1',
          areaId: 'a1',
          key: 'findings',
          label: 'Findings',
          questionText: 'What findings?',
          displayOrder: 1,
          isActive: true,
          createdAt: now,
          updatedAt: now,
        ),
        AreaExtractionQuestion(
          id: 'q3',
          areaId: 'a1',
          key: 'inactive',
          label: 'Hidden',
          questionText: 'Ignored?',
          displayOrder: 3,
          isActive: false,
          createdAt: now,
          updatedAt: now,
        ),
      ];

      final answers = <PaperQuestionAnswer>[
        PaperQuestionAnswer(
          id: 'ans1',
          areaId: 'a1',
          workId: 'w1',
          questionId: 'q1',
          answerText: '2x improvement, p < 0.01',
          confidence: 'high',
          updatedAt: now,
        ),
        PaperQuestionAnswer(
          id: 'ans2',
          areaId: 'a1',
          workId: 'w1',
          questionId: 'q2',
          answerText: 'Flow "matching"',
          confidence: 'medium',
          updatedAt: now,
        ),
      ];

      final csv = buildExtractionMatrixCsv(
        papers: papers,
        questions: questions,
        answers: answers,
      );

      expect(
        csv,
        startsWith(
          'Corpus Tier,Title,Authors,Year,Venue,DOI,arXiv,Findings,Methods\r\n',
        ),
      );
      expect(
        csv,
        contains(
          'Tier 1 · Defining (Core Anchor),"Alpha, ""Beta""\nStudy",Ada Lovelace,2026,Nature,10.1000/xyz,,"2x improvement, p < 0.01","Flow ""matching"""',
        ),
      );
      expect(
        csv,
        contains(
          'Tier 2 · Bridging (Peripheral / Partial),Gamma Study,Alan Turing,,,,2612.00001,,',
        ),
      );
      expect(csv, isNot(contains('Hidden')));
    });
  });

  group('v2 LLM defaults & monograph sections', () {
    test('defines thinking level options, slot defaults, and monograph sections', () {
      expect(kDefaultSynthesisModel, 'gemini-3.1-pro-preview');
      expect(kDefaultSynthesisThinkingLevel, 'xhigh');
      expect(
        kThinkingLevelOptions.map((ThinkingLevelOption o) => o.id).toList(),
        <String>['minimal', 'low', 'medium', 'high', 'xhigh'],
      );
      for (final slot in kLlmModelSlots) {
        if (slot.key == 'synthesis' || slot.key == 'frontier') {
          expect(slot.defaultModel, kDefaultSynthesisModel);
          expect(slot.supportsThinkingLevel, isTrue);
          expect(slot.defaultThinkingLevel, 'xhigh');
        } else {
          expect(slot.defaultModel, kDefaultFastModel);
          expect(slot.supportsThinkingLevel, isFalse);
          expect(slot.defaultThinkingLevel, isNull);
        }
      }
      expect(kLlmPromptTemplates, hasLength(16));
      final byKey = <String, String>{
        for (final t in kLlmPromptTemplates) t.key: t.defaultText,
      };
      expect(byKey['synthesize_area_system'], contains('PROHIBIT paper-by-paper summaries'));
      expect(byKey['synthesize_area_system'], contains('[<work_id>]'));
      expect(byKey['synthesize_area_task'], contains('[<work_id>]'));
      expect(byKey['synthesize_frontier_system'], contains("'study' (3-6 mo decisive test/calculation)"));
      expect(byKey['synthesize_frontier_system'], contains('fewer than 2 included papers'));
      expect(byKey['synthesize_frontier_system'], contains('frontier_constraints'));
      expect(byKey['synthesize_frontier_system'], contains('cos >= 0.80'));
      expect(byKey['synthesize_frontier_system'], contains('from 1.0 to 5.0 in 0.5 steps'));
      expect(byKey['synthesize_frontier_system'], contains("archetype='pareto_bridge'"));
      expect(byKey['synthesize_frontier_system'], contains("tier_profile='t1_t2_bridge'"));
      expect(byKey['synthesize_frontier_task'], contains('duplicate_pairs'));
      expect(byKey['synthesize_frontier_task'], contains('bridge_recipe'));
      expect(kCanonicalMonographSections.keys, <String>[
        'area_regimes_core',
        'mechanisms_consensus_arc',
        'structural_bottlenecks_contradictions',
        'capability_envelope_whitespace',
      ]);
      expect(kCanonicalMonographSections['area_regimes_core']!.sectionNumber, 1);
      expect(
        kCanonicalMonographSections['capability_envelope_whitespace']!
            .sectionNumber,
        4,
      );
    });
  });

  group('v2 Work author citation helpers', () {
    test('formats firstAuthorLastName and shortAuthorYearLabel with tiers', () {
      final now = DateTime.utc(2026, 12, 19);
      final multiAuthor = Work(
        id: 'w-multi',
        title: 'Multi Author Paper',
        authors: const <Author>[
          Author(name: 'Ada Lovelace'),
          Author(name: 'Alan Turing'),
        ],
        publishedAt: DateTime.utc(2026, 4, 15),
        createdAt: now,
        updatedAt: now,
      );
      expect(multiAuthor.firstAuthorLastName, 'Lovelace');
      expect(
        multiAuthor.shortAuthorYearLabel(tier: CorpusTier.coreAnchor),
        'Lovelace et al., 2026 · T1',
      );

      final singleAuthorComma = Work(
        id: 'w-single',
        title: 'Single Author Paper',
        authors: const <Author>[Author(name: 'Turing, Alan')],
        publishedAt: DateTime.utc(2025, 9, 1),
        createdAt: now,
        updatedAt: now,
      );
      expect(singleAuthorComma.firstAuthorLastName, 'Turing');
      expect(
        singleAuthorComma.shortAuthorYearLabel(
          tier: CorpusTier.peripheralBridging,
        ),
        'Turing, 2025 · T2',
      );

      final emptyAuthors = Work(
        id: 'w-empty',
        title: 'Anonymous Note',
        createdAt: now,
        updatedAt: now,
      );
      expect(emptyAuthors.firstAuthorLastName, 'Unknown');
      expect(emptyAuthors.shortAuthorYearLabel(), 'Unknown');
    });
  });

  group('v2 ScientificArea watermark, horizon & constraints', () {
    test('round-trips lastSynthesizedAt and reads horizon/constraints', () {
      final area = ScientificArea.fromJson(<String, dynamic>{
        'id': 'area-v2',
        'user_id': 'user-1',
        'name': 'Quantum Error Mitigation',
        'description': 'Noise resilience in NISQ circuits.',
        'query_config': <String, dynamic>{
          'question_horizon': 'program',
          'frontier_constraints': <String>[
            'Avoid hardware vendor benchmarks',
            'Prioritize fault-tolerant overhead',
          ],
        },
        'last_synthesized_at': '2026-12-10T12:00:00Z',
        'created_at': '2026-12-01T00:00:00Z',
        'updated_at': '2026-12-10T12:00:00Z',
      });

      expect(area.lastSynthesizedAt, DateTime.utc(2026, 12, 10, 12));
      expect(area.questionHorizon, QuestionHorizon.program);
      expect(area.frontierConstraints, hasLength(2));
      expect(area.toJson()['last_synthesized_at'], '2026-12-10T12:00:00.000Z');
      expect(
        QuestionHorizon.fromString('unknown_value'),
        QuestionHorizon.project,
      );
    });

    test('counts only completed analyses updated after lastSynthesizedAt', () {
      final base = DateTime.utc(2026, 12, 10, 12);
      IncludedPaperItem makePaper(
        String id,
        AnalysisStatus status,
        DateTime updatedAt,
      ) {
        return IncludedPaperItem(
          candidate: AreaCandidate(
            id: 'c-$id',
            areaId: 'area-1',
            workId: id,
            decision: CandidateDecision.included,
            discoveredAt: base,
          ),
          analysis: PaperAnalysis(
            id: 'a-$id',
            areaId: 'area-1',
            workId: id,
            status: status,
            createdAt: base,
            updatedAt: updatedAt,
          ),
        );
      }

      final papers = <IncludedPaperItem>[
        makePaper('w1', AnalysisStatus.completed, base.subtract(const Duration(hours: 1))),
        makePaper('w2', AnalysisStatus.completed, base.add(const Duration(hours: 1))),
        makePaper('w3', AnalysisStatus.completed, base.add(const Duration(days: 2))),
        makePaper('w4', AnalysisStatus.processing, base.add(const Duration(days: 3))),
        makePaper('w5', AnalysisStatus.queued, base.add(const Duration(days: 4))),
        makePaper('w6', AnalysisStatus.failed, base.add(const Duration(days: 5))),
      ];

      final syncedArea = ScientificArea(
        id: 'area-1',
        userId: 'u1',
        name: 'Area',
        description: 'Desc',
        lastSynthesizedAt: base,
        createdAt: base,
        updatedAt: base,
      );
      expect(syncedArea.countAnalysesSinceLastSynthesis(papers), 2);

      final neverSynthesized = ScientificArea(
        id: 'area-2',
        userId: 'u1',
        name: 'Area',
        description: 'Desc',
        lastSynthesizedAt: null,
        createdAt: base,
        updatedAt: base,
      );
      expect(neverSynthesized.countAnalysesSinceLastSynthesis(papers), 3);
    });
  });

  group('v2 UserLlmSettings thinkingLevels', () {
    test('round-trips thinking_levels and falls back cleanly', () {
      final settings = UserLlmSettings.fromJson(<String, dynamic>{
        'user_id': 'u1',
        'models': <String, dynamic>{'synthesis': 'gemini-4-carbon'},
        'prompts': <String, dynamic>{},
        'thinking_levels': <String, dynamic>{
          'synthesis': 'high',
          'frontier': '  ',
        },
        'updated_at': '2026-12-19T10:00:00Z',
      });
      expect(settings.thinkingLevels, <String, String>{'synthesis': 'high'});
      expect(settings.thinkingLevelForSlot('synthesis'), 'high');
      expect(settings.thinkingLevelForSlot('frontier'), 'xhigh');
      expect(
        settings.thinkingLevelForSlot('frontier', fallback: 'medium'),
        'medium',
      );
      expect(
        UserLlmSettings.fromJson(settings.toJson()).thinkingLevels['synthesis'],
        'high',
      );
    });
  });

  group('v2 Frontier DAG enums, evidence, lineage & Pareto hull', () {
    test('parses expanded statuses, event types, and v2 enums', () {
      expect(QuestionStatus.split.value, 'split');
      expect(QuestionStatus.merged.value, 'merged');
      expect(QuestionStatus.dismissed.value, 'dismissed');
      expect(QuestionStatus.open.isActiveFrontier, isTrue);
      expect(QuestionStatus.active.isActiveFrontier, isTrue);
      expect(QuestionStatus.partiallyAddressed.isActiveFrontier, isTrue);
      expect(QuestionStatus.resolved.isActiveFrontier, isFalse);
      expect(QuestionStatus.split.isActiveFrontier, isFalse);
      expect(QuestionStatus.merged.isActiveFrontier, isFalse);
      expect(QuestionStatus.dismissed.isActiveFrontier, isFalse);
      expect(QuestionStatus.archived.isActiveFrontier, isFalse);

      for (final type in <QuestionEventType>[
        QuestionEventType.split,
        QuestionEventType.bridged,
        QuestionEventType.pinned,
        QuestionEventType.unpinned,
        QuestionEventType.dismissed,
        QuestionEventType.noteUpdated,
      ]) {
        expect(QuestionEventType.fromString(type.value), type);
      }

      expect(
        QuestionArchetype.tryFromString('pareto_bridge'),
        QuestionArchetype.paretoBridge,
      );
      expect(QuestionArchetype.tryFromString('invalid'), isNull);
      expect(
        QuestionTierProfile.tryFromString('t1_t2_bridge'),
        QuestionTierProfile.t1T2Bridge,
      );
      expect(QuestionTierProfile.tryFromString(null), isNull);
      expect(
        LineageRelationType.fromString('bridged_into'),
        LineageRelationType.bridgedInto,
      );
      expect(
        EvidenceRole.fromString('method_enabler'),
        EvidenceRole.methodEnabler,
      );
      expect(
        EvidencePolarity.fromString('contradicting'),
        EvidencePolarity.contradicting,
      );
    });

    test('round-trips BridgeRecipe, QuestionLineageEdge, QuestionEvidenceItem, and v2 ScientificQuestion', () {
      final now = DateTime.utc(2026, 12, 19);
      final recipe = BridgeRecipe.fromJson(<String, dynamic>{
        't1_chassis': 'Fixed-scaffold diffusion',
        't2_intrusion': 'Optimal transport flow coupling',
        'dropped_leap': 'Skip unvalidated multi-chain dynamics',
      });
      expect(recipe.isNotEmpty, isTrue);
      expect(const BridgeRecipe().isNotEmpty, isFalse);
      expect(BridgeRecipe.fromJson(recipe.toJson()).t2Intrusion,
          'Optimal transport flow coupling');

      final edge = QuestionLineageEdge.fromJson(<String, dynamic>{
        'id': 'edge-1',
        'area_id': 'area-1',
        'parent_question_id': 'q-p1',
        'child_question_id': 'q-child',
        'relation_type': 'bridged_into',
        'rationale': 'Combines T1 chassis with T2 flow coupling.',
        'created_at': '2026-12-19T08:00:00Z',
      });
      expect(edge.relationType, LineageRelationType.bridgedInto);
      expect(
        QuestionLineageEdge.fromJson(edge.toJson()).parentQuestionId,
        'q-p1',
      );

      final evidence = QuestionEvidenceItem.fromJson(<String, dynamic>{
        'id': 'ev-1',
        'question_id': 'q-child',
        'area_id': 'area-1',
        'work_id': 'w-1',
        'evidence_role': 'method_enabler',
        'polarity': 'supporting',
        'confidence': 0.9,
        'finding_note': 'Enables zero-shot bridge initialization.',
        'created_at': '2026-12-19T08:00:00Z',
        'updated_at': '2026-12-19T09:00:00Z',
        'works': <String, dynamic>{
          'id': 'w-1',
          'title': 'OT Flow Coupling',
          'published_at': '2025-11-01',
          'created_at': '2026-12-19T08:00:00Z',
          'updated_at': '2026-12-19T08:00:00Z',
        },
        'corpus_tier': 't2',
      }).copyWith(candidateDecidedAt: now);

      expect(evidence.evidenceRole, EvidenceRole.methodEnabler);
      expect(evidence.workPublishedAt, DateTime(2025, 11, 1));
      expect(evidence.corpusTier, CorpusTier.peripheralBridging);
      expect(evidence.candidateDecidedAt, now);

      final q = ScientificQuestion.fromJson(<String, dynamic>{
        'id': 'q-child',
        'area_id': 'area-1',
        'question_text': 'Can OT-coupled diffusion bridge single- to dual-chain binders?',
        'status': 'active',
        'momentum_score': 0.84,
        'archetype': 'pareto_bridge',
        'tier_profile': 't1_t2_bridge',
        'impact_score': 5,
        'impact_rationale': 'Unlocks multi-chain design.',
        'feasibility_score': 4,
        'feasibility_rationale': 'Existing codebases compose cleanly.',
        'unlock_summary': 'Drops expensive RL fine-tuning.',
        'first_wedge': 'Benchmark 20 heterodimers in silico.',
        'bridge_recipe': recipe.toJson(),
        'is_pinned': true,
        'researcher_note': 'Top Q1 grant priority.',
        'boundary_reason': null,
        'created_at': '2026-12-19T08:00:00Z',
        'updated_at': '2026-12-19T09:00:00Z',
        'question_evidence': <Map<String, dynamic>>[evidence.toJson()],
      });

      expect(q.archetype, QuestionArchetype.paretoBridge);
      expect(q.tierProfile, QuestionTierProfile.t1T2Bridge);
      expect(q.impactScore, 5);
      expect(q.feasibilityScore, 4);
      expect(q.isPinned, isTrue);
      expect(q.hasParetoCoordinates, isTrue);
      expect(q.isActiveFrontier, isTrue);
      expect(q.bridgeRecipe?.droppedLeap, contains('multi-chain'));
      expect(q.evidence, hasLength(1));

      final rt = ScientificQuestion.fromJson(q.toJson());
      expect(rt.archetype, QuestionArchetype.paretoBridge);
      expect(rt.researcherNote, 'Top Q1 grant priority.');
      expect(rt.isPinned, isTrue);
    });

    test('computes Pareto hull flags and sorts non-dominated active questions', () {
      final now = DateTime.utc(2026, 12, 19);
      ScientificQuestion makeQ({
        required String id,
        QuestionStatus status = QuestionStatus.active,
        double? impact,
        double? feasibility,
        double momentum = 0.5,
      }) {
        return ScientificQuestion(
          id: id,
          areaId: 'area-1',
          questionText: 'Question $id',
          status: status,
          impactScore: impact,
          feasibilityScore: feasibility,
          momentumScore: momentum,
          createdAt: now,
          updatedAt: now,
        );
      }

      final questions = <ScientificQuestion>[
        // Non-dominated frontier points (including a tie at (4, 4))
        makeQ(id: 'moonshot', impact: 5, feasibility: 2, momentum: 0.7),
        makeQ(id: 'bridge_a', impact: 4, feasibility: 4, momentum: 0.6),
        makeQ(id: 'bridge_b', impact: 4, feasibility: 4, momentum: 0.9),
        makeQ(id: 'quick_win', impact: 2, feasibility: 5, momentum: 0.5),
        // Dominated by (4, 4)
        makeQ(id: 'dominated', impact: 3, feasibility: 3, momentum: 0.8),
        // Inactive high scorer must not dominate active questions
        makeQ(
          id: 'resolved_super',
          status: QuestionStatus.resolved,
          impact: 5,
          feasibility: 5,
        ),
        // Unscored active question
        makeQ(id: 'unscored', impact: null, feasibility: null),
      ];

      final flagged = ScientificQuestion.computeParetoHullFlags(questions);
      final byId = <String, ScientificQuestion>{
        for (final q in flagged) q.id: q,
      };
      expect(byId['moonshot']!.isParetoNonDominated, isTrue);
      expect(byId['bridge_a']!.isParetoNonDominated, isTrue);
      expect(byId['bridge_b']!.isParetoNonDominated, isTrue);
      expect(byId['quick_win']!.isParetoNonDominated, isTrue);
      expect(byId['dominated']!.isParetoNonDominated, isFalse);
      expect(byId['resolved_super']!.isParetoNonDominated, isFalse);
      expect(byId['unscored']!.isParetoNonDominated, isFalse);

      final sortedHull = ScientificQuestion.extractSortedParetoHull(questions);
      expect(
        sortedHull.map((ScientificQuestion q) => q.id).toList(),
        <String>['moonshot', 'bridge_b', 'bridge_a', 'quick_win'],
      );
    });

    test('snaps and formats half-step (0.5) Pareto scores and computes half-step hull', () {
      expect(snapParetoHalfStep(null), isNull);
      expect(snapParetoHalfStep(double.nan), isNull);
      expect(snapParetoHalfStep(double.infinity), isNull);
      expect(snapParetoHalfStep(0.2), 1.0);
      expect(snapParetoHalfStep(5.9), 5.0);
      expect(snapParetoHalfStep(4), 4.0);
      expect(snapParetoHalfStep(4.5), 4.5);
      expect(snapParetoHalfStep(4.3), 4.5);
      expect(snapParetoHalfStep(4.24), 4.0);
      expect(snapParetoHalfStep(4.25), 4.5);

      expect(formatParetoScore(null), '-');
      expect(formatParetoScore(null, fallback: 'n/a'), 'n/a');
      expect(formatParetoScore(4.0), '4');
      expect(formatParetoScore(4.5), '4.5');
      expect(formatParetoScore(4.3), '4.5');
      expect(formatParetoScore(3.0), '3');

      ScientificQuestion fromScores(
        String id,
        Object? impact,
        Object? feasibility, {
        double momentum = 0.5,
      }) {
        return ScientificQuestion.fromJson(<String, dynamic>{
          'id': id,
          'area_id': 'area-1',
          'question_text': 'Question $id',
          'status': 'active',
          'impact_score': impact,
          'feasibility_score': feasibility,
          'momentum_score': momentum,
          'created_at': '2026-12-19T08:00:00Z',
          'updated_at': '2026-12-19T09:00:00Z',
        });
      }

      final qInt = fromScores('int_q', 4, 3);
      final qHalf = fromScores('half_q', 4.5, '3.5');
      final qSnapped = fromScores('snap_q', 4.3, 3.24);
      final qSub = fromScores('sub_q', 4.0, 3.5);
      final qMoon = fromScores('moon_q', 5.0, 2.0);
      final qQuick = fromScores('quick_q', 3.0, 4.0);

      expect(qInt.impactScore, 4.0);
      expect(qInt.feasibilityScore, 3.0);
      expect(qHalf.impactScore, 4.5);
      expect(qHalf.feasibilityScore, 3.5);
      expect(qSnapped.impactScore, 4.5);
      expect(qSnapped.feasibilityScore, 3.0);
      expect(qHalf.toJson()['impact_score'], 4.5);
      expect(qHalf.toJson()['feasibility_score'], 3.5);

      final flagged = ScientificQuestion.computeParetoHullFlags(
        <ScientificQuestion>[qMoon, qHalf, qSub, qQuick, qInt],
      );
      final byId = <String, ScientificQuestion>{
        for (final q in flagged) q.id: q,
      };
      // (3.5, 4.5) is non-dominated between (2.0, 5.0) and (4.0, 3.0)
      // and strictly dominates (3.5, 4.0) and (3.0, 4.0)
      expect(byId['moon_q']!.isParetoNonDominated, isTrue);
      expect(byId['half_q']!.isParetoNonDominated, isTrue);
      expect(byId['quick_q']!.isParetoNonDominated, isTrue);
      expect(byId['sub_q']!.isParetoNonDominated, isFalse);
      expect(byId['int_q']!.isParetoNonDominated, isFalse);

      final sorted = ScientificQuestion.extractSortedParetoHull(
        <ScientificQuestion>[qMoon, qHalf, qSub, qQuick, qInt],
      );
      expect(
        sorted.map((ScientificQuestion q) => q.id).toList(),
        <String>['moon_q', 'half_q', 'quick_q'],
      );
    });
  });

  group('Pareto layout & canonical question labels', () {
    ScientificQuestion makeQ({
      required String id,
      QuestionStatus status = QuestionStatus.active,
      double momentum = 0.5,
      double? impact,
      double? feasibility,
      DateTime? createdAt,
      DateTime? updatedAt,
    }) {
      final base = DateTime.utc(2026, 12, 19);
      return ScientificQuestion(
        id: id,
        areaId: 'area-1',
        questionText: 'Question $id',
        status: status,
        momentumScore: momentum,
        impactScore: impact,
        feasibilityScore: feasibility,
        createdAt: createdAt ?? base,
        updatedAt: updatedAt ?? base,
      );
    }

    test('assigns canonical Q# (including unscored active) and H# labels', () {
      final t1 = DateTime.utc(2026, 12, 1);
      final t2 = DateTime.utc(2026, 12, 2);
      final t3 = DateTime.utc(2026, 12, 3);
      final labels = assignCanonicalQuestionLabels(<ScientificQuestion>[
        makeQ(id: 'unscored_mid', momentum: 0.7, createdAt: t2),
        makeQ(id: 'active_top', momentum: 0.9, impact: 4, feasibility: 3, createdAt: t3),
        makeQ(id: 'active_tie_b', momentum: 0.7, impact: 3, feasibility: 4, createdAt: t1),
        makeQ(id: 'active_tie_a', momentum: 0.7, impact: 3, feasibility: 4, createdAt: t1),
        makeQ(id: 'hist_old', status: QuestionStatus.resolved, updatedAt: t1, createdAt: t1),
        makeQ(id: 'hist_new', status: QuestionStatus.merged, updatedAt: t3, createdAt: t1),
      ]);

      expect(
        labels.sortedActive.map((ScientificQuestion q) => q.id).toList(),
        <String>['active_top', 'active_tie_a', 'active_tie_b', 'unscored_mid'],
      );
      expect(labels.labelFor('active_top'), 'Q1');
      expect(labels.labelFor('active_tie_a'), 'Q2');
      expect(labels.labelFor('active_tie_b'), 'Q3');
      expect(labels.labelFor('unscored_mid'), 'Q4');
      expect(labels.orderIndexById['unscored_mid'], 3);

      expect(
        labels.sortedHistorical.map((ScientificQuestion q) => q.id).toList(),
        <String>['hist_new', 'hist_old'],
      );
      expect(labels.labelFor('hist_new'), 'H1');
      expect(labels.labelFor('hist_old'), 'H2');
      expect(labels.labelFor('missing', fallback: 'N/A'), 'N/A');
    });

    test('evaluates strict vs weak Pareto frontier plateaus, drops, and axis extensions', () {
      final eval = evaluateParetoFrontier(<ScientificQuestion>[
        makeQ(id: 'plateau_left', impact: 4.5, feasibility: 2.0),
        makeQ(id: 'plateau_corner', impact: 4.5, feasibility: 4.0),
        makeQ(id: 'drop_bottom', impact: 2.5, feasibility: 4.0),
        makeQ(id: 'interior', impact: 3.0, feasibility: 3.0),
        makeQ(id: 'inactive', status: QuestionStatus.archived, impact: 5.0, feasibility: 5.0),
      ]);

      expect(eval.strictNonDominatedIds, <String>{'plateau_corner'});
      expect(
        eval.weakFrontierIds,
        <String>{'plateau_left', 'plateau_corner', 'drop_bottom'},
      );
      expect(
        eval.frontierVertices,
        const <ParetoPoint>[
          ParetoPoint(feasibility: 2.0, impact: 4.5),
          ParetoPoint(feasibility: 4.0, impact: 4.5),
          ParetoPoint(feasibility: 4.0, impact: 2.5),
        ],
      );
      expect(
        eval.leftAxisExtensionStart,
        const ParetoPoint(feasibility: 1.0, impact: 4.5),
      );
      expect(
        eval.bottomAxisExtensionEnd,
        const ParetoPoint(feasibility: 4.0, impact: 1.0),
      );

      final anchored = evaluateParetoFrontier(<ScientificQuestion>[
        makeQ(id: 'left_edge', impact: 5.0, feasibility: 1.0),
        makeQ(id: 'bottom_edge', impact: 1.0, feasibility: 5.0),
      ]);
      expect(anchored.leftAxisExtensionStart, isNull);
      expect(anchored.bottomAxisExtensionEnd, isNull);
    });

    test('computes zero-jitter solo, ±0.052 pair, and 0.064 ring collision offsets', () {
      final questions = <ScientificQuestion>[
        makeQ(id: 'solo', momentum: 0.9, impact: 5.0, feasibility: 1.5),
        makeQ(id: 'pair_b', momentum: 0.6, impact: 4.0, feasibility: 3.0),
        makeQ(id: 'pair_a', momentum: 0.8, impact: 4.0, feasibility: 3.0),
        makeQ(id: 'tri_c', momentum: 0.1, impact: 2.5, feasibility: 4.5),
        makeQ(id: 'tri_a', momentum: 0.3, impact: 2.5, feasibility: 4.5),
        makeQ(id: 'tri_b', momentum: 0.2, impact: 2.5, feasibility: 4.5),
      ];

      final layout = computeSharedParetoLayout(questions);
      expect(layout.offsetsById['solo'], (dx: 0.0, dy: 0.0));
      expect(layout.offsetsById['pair_a'], (dx: -0.052, dy: 0.0));
      expect(layout.offsetsById['pair_b'], (dx: 0.052, dy: 0.0));

      expect(layout.offsetsById['tri_a']!.dx, closeTo(0.064, 1e-9));
      expect(layout.offsetsById['tri_a']!.dy, closeTo(0.0, 1e-9));
      expect(
        layout.offsetsById['tri_b']!.dx,
        closeTo(0.064 * math.cos(2 * math.pi / 3), 1e-9),
      );
      expect(
        layout.offsetsById['tri_b']!.dy,
        closeTo(0.064 * math.sin(2 * math.pi / 3), 1e-9),
      );
      expect(
        layout.offsetsById['tri_c']!.dx,
        closeTo(0.064 * math.cos(4 * math.pi / 3), 1e-9),
      );
      expect(
        layout.offsetsById['tri_c']!.dy,
        closeTo(0.064 * math.sin(4 * math.pi / 3), 1e-9),
      );
      expect(
        layout.collidingCenters,
        const <ParetoPoint>[
          ParetoPoint(feasibility: 3.0, impact: 4.0),
          ParetoPoint(feasibility: 4.5, impact: 2.5),
        ],
      );
      expect(computeSharedParetoOffsets(questions)['pair_a'], (dx: -0.052, dy: 0.0));
    });
  });

  group('Question shortTitle & brief title derivation', () {
    test('derives concise readable title and round-trips short_title', () {
      expect(
        deriveBriefQuestionTitle('Short open question?'),
        'Short open question?',
      );
      final derived = deriveBriefQuestionTitle(
        'Can equivariant flow matching design multi-chain protein complexes zero-shot, without expensive RL fine-tuning steps?',
        maxChars: 68,
      );
      expect(derived.length, lessThanOrEqualTo(68));
      expect(derived, endsWith('…'));
      expect(derived, isNot(contains(',…')));

      final now = DateTime.utc(2026, 12, 19);
      final qWithShort = ScientificQuestion.fromJson(<String, dynamic>{
        'id': 'q-short',
        'area_id': 'area-1',
        'short_title': 'Zero-shot multi-chain flow matching',
        'question_text': 'Can flow matching design multi-chain complexes zero-shot?',
        'created_at': now.toIso8601String(),
        'updated_at': now.toIso8601String(),
      });
      expect(qWithShort.displayTitle, 'Zero-shot multi-chain flow matching');
      expect(qWithShort.hasDistinctFullQuestion, isTrue);
      expect(qWithShort.toJson()['short_title'], 'Zero-shot multi-chain flow matching');

      final cleared = qWithShort.copyWith(clearShortTitle: true);
      expect(cleared.shortTitle, isNull);
      expect(cleared.displayTitle, qWithShort.questionText);
      expect(cleared.hasDistinctFullQuestion, isFalse);
      expect(cleared.toJson().containsKey('short_title'), isFalse);
    });
  });

  group('FulltextMetadataMatch & verifyFulltextMatchesWork', () {
    final now = DateTime.utc(2026, 12, 19);
    final expectedWork = Work(
      id: 'w-expected',
      doi: '10.1038/s41586-026-00001-x',
      arxivId: '2501.01234',
      title: 'Equivariant Flow Matching for De Novo Multi-Chain Binder Design',
      authors: const <Author>[
        Author(name: 'Ada Lovelace'),
        Author(name: 'Alan Turing'),
      ],
      publishedAt: DateTime.utc(2026, 1, 15),
      metadata: <String, dynamic>{
        'fulltext_match': <String, dynamic>{
          'status': 'mismatch',
          'reason': 'Conflicting DOI detected.',
          'detected_doi': '10.1126/wrong.paper',
          'detected_title': 'Unrelated Cosmology Paper',
          'title_coverage': 0.1,
          'title_jaccard': 0.05,
          'readable_chars': 1500,
          'checked_at': '2026-12-19T12:00:00Z',
        },
      },
      createdAt: now,
      updatedAt: now,
    );

    test('parses fulltext_match from Work and IncludedPaperItem', () {
      expect(expectedWork.hasFulltextMismatch, isTrue);
      expect(expectedWork.fulltextMismatchReason, 'Conflicting DOI detected.');
      expect(expectedWork.fulltextMatch?.status, FulltextMatchStatus.mismatch);
      expect(
        expectedWork.fulltextMatch?.tooltipMessageFor(expectedWork),
        contains('10.1126/wrong.paper'),
      );

      final item = IncludedPaperItem(
        candidate: AreaCandidate(
          id: 'c-1',
          areaId: 'a-1',
          workId: expectedWork.id,
          discoveredAt: now,
          work: expectedWork,
        ),
      );
      expect(item.hasFulltextMismatch, isTrue);
      expect(item.fulltextMismatchReason, 'Conflicting DOI detected.');
      expect(
        FulltextMetadataMatch.fromJson(expectedWork.fulltextMatch!.toJson())
            .detectedTitle,
        'Unrelated Cosmology Paper',
      );
    });

    test('matches correct markdown full text', () {
      const md = '''
# Equivariant Flow Matching for De Novo Multi-Chain Binder Design

Ada Lovelace, Alan Turing
DOI: 10.1038/s41586-026-00001-x

We present a generative framework for de novo multi-chain binder design using equivariant flow matching on SE(3). Extensive experimental benchmarks demonstrate high affinity across diverse protein targets, faster inference, and strong structural accuracy compared to diffusion baselines.
''';
      final result = verifyFulltextMatchesWork(
        bytes: Uint8List.fromList(utf8.encode(md)),
        isPdf: false,
        work: expectedWork,
      );
      expect(result.status, FulltextMatchStatus.matched);
      expect(result.isMismatch, isFalse);
      expect(result.detectedDoi, '10.1038/s41586-026-00001-x');
    });

    test('passes valid preprint-to-journal upgrade when title matches', () {
      final preprintWork = Work(
        id: 'w-preprint',
        arxivId: '2501.01234',
        title: 'Equivariant Flow Matching for De Novo Multi-Chain Binder Design',
        authors: const <Author>[Author(name: 'Ada Lovelace')],
        createdAt: now,
        updatedAt: now,
      );
      const journalMd = '''
# Equivariant Flow Matching for De Novo Multi-Chain Binder Design

Published in Nature, 2026. DOI: 10.1038/s41586-026-99999-z
Ada Lovelace et al.

In this peer-reviewed study we expand our evaluation of equivariant flow matching for de novo multi-chain binder design across twenty therapeutic targets, demonstrating strong binding affinity, structural fidelity, and reproducible wet-lab validation.
''';
      final result = verifyFulltextMatchesWork(
        bytes: Uint8List.fromList(utf8.encode(journalMd)),
        isPdf: false,
        work: preprintWork,
      );
      expect(result.status, FulltextMatchStatus.matched);
    });

    test('flags conflicting DOI plus low title overlap as mismatch', () {
      const wrongMd = '''
# Dark Matter Halo Kinematics in Dwarf Galaxies

Jane Doe, John Smith
DOI: 10.1093/mnras/stab9999

We analyze stellar velocity dispersion profiles across thirty nearby dwarf spheroidal galaxies to constrain dark matter halo core radii and astrophysical feedback models using high-resolution spectroscopic surveys spanning two decades of observations.
''';
      final result = verifyFulltextMatchesWork(
        bytes: Uint8List.fromList(utf8.encode(wrongMd)),
        isPdf: false,
        work: expectedWork,
      );
      expect(result.status, FulltextMatchStatus.mismatch);
      expect(result.isMismatch, isTrue);
      expect(result.detectedDoi, '10.1093/mnras/stab9999');
    });

    test('returns unverified for short/image-only PDF text under 250 chars', () {
      final tinyPdf = Uint8List.fromList(
        utf8.encode(
          '%PDF-1.4\n1 0 obj\n<< /Title (Scan) >>\nendobj\nstream\nBT (Short scan) Tj ET\nendstream\n%%EOF',
        ),
      );
      final result = verifyFulltextMatchesWork(
        bytes: tinyPdf,
        isPdf: true,
        work: expectedWork,
      );
      expect(result.status, FulltextMatchStatus.unverified);
      expect(result.readableChars, lessThan(250));
    });

    test('flags HTML/paywall landing stub as mismatch', () {
      const html = '''
<!DOCTYPE html>
<html><head><title>Sign in</title></head>
<body>Access through your institution to purchase this article.</body></html>
''';
      final result = verifyFulltextMatchesWork(
        bytes: Uint8List.fromList(utf8.encode(html)),
        isPdf: true,
        work: expectedWork,
      );
      expect(result.status, FulltextMatchStatus.mismatch);
      expect(result.reason.toLowerCase(), contains('html'));
    });

    test('ignores DOIs listed after References heading', () {
      const mdWithRefs = '''
# Equivariant Flow Matching for De Novo Multi-Chain Binder Design

Ada Lovelace, Alan Turing

This manuscript investigates equivariant flow matching for de novo multi-chain binder design. We detail training dynamics, SE(3) parametrization, evaluation protocols, and ablation studies demonstrating substantial gains in structural quality and experimental hit rates.

## References

1. Unrelated Citation (2022). DOI: 10.1126/other.citation.001
2. Another Reference (2024). arXiv:2401.99999
''';
      final result = verifyFulltextMatchesWork(
        bytes: Uint8List.fromList(utf8.encode(mdWithRefs)),
        isPdf: false,
        work: expectedWork,
      );
      expect(result.status, FulltextMatchStatus.matched);
      expect(result.detectedDoi, isNull);
      expect(result.detectedArxivId, isNull);
    });
  });

  group('v2 llm_defaults short_title prompt requirements', () {
    test('includes short_title guidance in synthesize_frontier prompts', () {
      final byKey = <String, String>{
        for (final t in kLlmPromptTemplates) t.key: t.defaultText,
      };
      expect(
        byKey['synthesize_frontier_system'],
        contains('plus short_title, archetype, tier_profile, unlock_summary, and first_wedge.'),
      );
      expect(
        byKey['synthesize_frontier_system'],
        contains('Provide a punchy short_title (4-9 words, <=60 chars'),
      );
      expect(
        byKey['synthesize_frontier_task'],
        contains('punchy short_title (4-9 words, <=60 chars)'),
      );
    });
  });
}
