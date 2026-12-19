import 'package:flutter_test/flutter_test.dart';
import 'package:skim_sci/models/skim_models.dart';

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
}
