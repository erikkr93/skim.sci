import 'package:flutter_test/flutter_test.dart';
import 'package:skim_sci/models/skim_models.dart';
import 'package:skim_sci/utils/csv_export.dart';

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
}
