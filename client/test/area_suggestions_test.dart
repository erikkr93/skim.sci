import 'package:flutter_test/flutter_test.dart';
import 'package:skim_sci/models/llm_defaults.dart';
import 'package:skim_sci/models/skim_models.dart';

void main() {
  group('AreaRefinementSuggestion', () {
    test('round-trips full JSON payload', () {
      const json = <String, dynamic>{
        'generated_at': '2026-12-21T12:30:00Z',
        'source': 'feedback_loop',
        'model_used': 'gemini-3.5-flash-lite',
        'rationale': 'Shifted toward equivariant flow matching based on seeds.',
        'description':
            'Equivariant generative modeling for de novo protein binder design.',
        'keywords': <String>['flow matching', 'SE(3)', 'binder design'],
        'search_queries': <String>[
          'SE(3) flow matching protein binder',
          'equivariant diffusion de novo protein',
        ],
        'exclude_terms': <String>['review', 'benchmark'],
        'arxiv_categories': <String>['q-bio.BM', 'cs.LG'],
        'biorxiv_categories': <String>['bioinformatics'],
        'seed_count': 3,
        'included_count': 9,
        'excluded_count': 4,
        'fingerprint': 'fp-abc123',
      };

      final suggestion = AreaRefinementSuggestion.fromJson(json);
      expect(suggestion.generatedAt, DateTime.utc(2026, 12, 21, 12, 30));
      expect(suggestion.source, 'feedback_loop');
      expect(suggestion.sourceLabel, 'Feedback loop');
      expect(suggestion.modelUsed, 'gemini-3.5-flash-lite');
      expect(
        suggestion.rationale,
        'Shifted toward equivariant flow matching based on seeds.',
      );
      expect(
        suggestion.description,
        'Equivariant generative modeling for de novo protein binder design.',
      );
      expect(
        suggestion.keywords,
        <String>['flow matching', 'SE(3)', 'binder design'],
      );
      expect(suggestion.searchQueries, hasLength(2));
      expect(suggestion.excludeTerms, <String>['review', 'benchmark']);
      expect(suggestion.arxivCategories, <String>['q-bio.BM', 'cs.LG']);
      expect(suggestion.biorxivCategories, <String>['bioinformatics']);
      expect(suggestion.seedCount, 3);
      expect(suggestion.includedCount, 9);
      expect(suggestion.excludedCount, 4);
      expect(suggestion.fingerprint, 'fp-abc123');

      final encoded = suggestion.toJson();
      expect(encoded['generated_at'], '2026-12-21T12:30:00.000Z');
      expect(encoded['source'], 'feedback_loop');
      expect(encoded['model_used'], 'gemini-3.5-flash-lite');
      expect(encoded['fingerprint'], 'fp-abc123');

      final roundTripped = AreaRefinementSuggestion.fromJson(encoded);
      expect(roundTripped.description, suggestion.description);
      expect(roundTripped.keywords, suggestion.keywords);
      expect(roundTripped.searchQueries, suggestion.searchQueries);
      expect(roundTripped.excludeTerms, suggestion.excludeTerms);
      expect(roundTripped.arxivCategories, suggestion.arxivCategories);
      expect(roundTripped.biorxivCategories, suggestion.biorxivCategories);
      expect(roundTripped.seedCount, 3);
      expect(roundTripped.includedCount, 9);
      expect(roundTripped.excludedCount, 4);
      expect(roundTripped.fingerprint, 'fp-abc123');
    });

    test('handles minimal payload with defaults', () {
      final suggestion = AreaRefinementSuggestion.fromJson(
        const <String, dynamic>{
          'description': 'Core scope text.',
        },
      );
      expect(suggestion.source, 'on_demand');
      expect(suggestion.sourceLabel, 'On-demand refinement');
      expect(suggestion.modelUsed, isNull);
      expect(suggestion.rationale, isEmpty);
      expect(suggestion.description, 'Core scope text.');
      expect(suggestion.keywords, isEmpty);
      expect(suggestion.searchQueries, isEmpty);
      expect(suggestion.excludeTerms, isEmpty);
      expect(suggestion.arxivCategories, isEmpty);
      expect(suggestion.biorxivCategories, isEmpty);
      expect(suggestion.seedCount, 0);
      expect(suggestion.includedCount, 0);
      expect(suggestion.excludedCount, 0);
      expect(suggestion.fingerprint, isNull);

      final encoded = suggestion.toJson();
      expect(encoded.containsKey('model_used'), isFalse);
      expect(encoded.containsKey('fingerprint'), isFalse);
    });

    test('maps every source value to expected sourceLabel', () {
      final now = DateTime.utc(2026, 12, 21);
      expect(
        AreaRefinementSuggestion(
          generatedAt: now,
          source: 'on_demand',
          description: 'desc',
        ).sourceLabel,
        'On-demand refinement',
      );
      expect(
        AreaRefinementSuggestion(
          generatedAt: now,
          source: 'feedback_loop',
          description: 'desc',
        ).sourceLabel,
        'Feedback loop',
      );
      expect(
        AreaRefinementSuggestion(
          generatedAt: now,
          source: 'initial_scan',
          description: 'desc',
        ).sourceLabel,
        'Initial scan proposal',
      );
      expect(
        AreaRefinementSuggestion(
          generatedAt: now,
          source: 'custom_pipeline',
          description: 'desc',
        ).sourceLabel,
        'Suggested update',
      );
    });
  });

  group('ScientificArea refinement suggestion getters', () {
    final now = DateTime.utc(2026, 12, 21);

    ScientificArea buildArea(Map<String, dynamic> queryConfig) {
      return ScientificArea(
        id: 'area-1',
        userId: 'user-1',
        name: 'Protein Diffusion',
        description: 'Original description.',
        queryConfig: queryConfig,
        createdAt: now,
        updatedAt: now,
      );
    }

    test('returns null when pending_suggestions is absent or invalid', () {
      final emptyArea = buildArea(const <String, dynamic>{});
      expect(emptyArea.pendingSuggestions, isNull);
      expect(emptyArea.hasPendingSuggestions, isFalse);
      expect(emptyArea.lastSuggestionFingerprint, isNull);

      final emptyMapArea = buildArea(const <String, dynamic>{
        'pending_suggestions': <String, dynamic>{},
        'last_suggestion_fingerprint': '',
      });
      expect(emptyMapArea.pendingSuggestions, isNull);
      expect(emptyMapArea.hasPendingSuggestions, isFalse);
      expect(emptyMapArea.lastSuggestionFingerprint, isNull);

      final wrongTypeArea = buildArea(const <String, dynamic>{
        'pending_suggestions': 'not-a-map',
      });
      expect(wrongTypeArea.pendingSuggestions, isNull);
      expect(wrongTypeArea.hasPendingSuggestions, isFalse);
    });

    test('parses pendingSuggestions and lastSuggestionFingerprint', () {
      final area = buildArea(const <String, dynamic>{
        'keywords': <String>['diffusion'],
        'last_suggestion_fingerprint': 'fp-prev',
        'pending_suggestions': <String, dynamic>{
          'generated_at': '2026-12-21T10:00:00Z',
          'source': 'initial_scan',
          'description': 'Refined scope description.',
          'keywords': <String>['diffusion', 'flow matching'],
          'search_queries': <String>['protein flow matching'],
          'exclude_terms': <String>['survey'],
          'arxiv_categories': <String>['q-bio.BM'],
          'biorxiv_categories': <String>['bioinformatics'],
          'seed_count': 2,
          'included_count': 5,
          'excluded_count': 1,
          'fingerprint': 'fp-next',
        },
      });

      expect(area.hasPendingSuggestions, isTrue);
      expect(area.lastSuggestionFingerprint, 'fp-prev');
      final pending = area.pendingSuggestions;
      expect(pending, isNotNull);
      expect(pending!.source, 'initial_scan');
      expect(pending.sourceLabel, 'Initial scan proposal');
      expect(pending.description, 'Refined scope description.');
      expect(pending.keywords, <String>['diffusion', 'flow matching']);
      expect(pending.seedCount, 2);
      expect(pending.includedCount, 5);
      expect(pending.excludedCount, 1);
      expect(pending.fingerprint, 'fp-next');
    });
  });

  group('kLlmPromptTemplates', () {
    test('contains 16 unique prompt templates including refinement prompts', () {
      expect(kLlmPromptTemplates, hasLength(16));

      final keys = kLlmPromptTemplates.map((LlmPromptTemplateMeta t) => t.key);
      expect(keys.toSet(), hasLength(16));

      final systemTemplate = kLlmPromptTemplates.firstWhere(
        (LlmPromptTemplateMeta t) => t.key == 'refine_area_scope_system',
      );
      expect(systemTemplate.group, 'Discovery');
      expect(systemTemplate.title, 'Area refinement — System');
      expect(
        systemTemplate.defaultText,
        "You are a senior scientific literature strategist refining a research area's scope description and retrieval configuration based on the researcher's Core Anchors (Tier 1 · Defining), Peripheral / Partial works (Tier 2 · Bridging), and manually Excluded Works (Negative Boundary). Treat [TIER 1 · DEFINING — CORE ANCHOR] papers as the canonical intellectual base defining the core problem space, baselines, and shared assumptions; [TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] papers as partially overlapping works contributing adjacent methods, datasets, or counterexamples; and [NEGATIVE BOUNDARY — EXCLUDED WORK] papers (with their rejection rationales) as explicit negative boundaries preventing scope drift. Propose thoughtful, high-signal refinements while preserving the researcher's core intent. Never fabricate citations or paper details.",
      );

      for (final key in const <String>[
        'synthesize_area_system',
        'synthesize_frontier_system',
        'area_chat_system',
        'frontier_chat_system',
      ]) {
        final template = kLlmPromptTemplates.firstWhere(
          (LlmPromptTemplateMeta t) => t.key == key,
        );
        expect(
          template.defaultText,
          contains('[TIER 1 · DEFINING — CORE ANCHOR]'),
          reason: '$key should tag Tier 1 Defining Core Anchor papers',
        );
        expect(
          template.defaultText,
          contains('[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL]'),
          reason: '$key should tag Tier 2 Bridging Peripheral / Partial papers',
        );
      }

      final taskTemplate = kLlmPromptTemplates.firstWhere(
        (LlmPromptTemplateMeta t) => t.key == 'refine_area_scope_task',
      );
      expect(taskTemplate.group, 'Discovery');
      expect(taskTemplate.title, 'Area refinement — Task');
      expect(
        taskTemplate.defaultText,
        'Based on the current area configuration and triage feedback, propose an updated natural-language research scope description (2-5 clear sentences), 3-5 high-recall academic search_queries (suitable for OpenAlex, Europe PMC, and arXiv), 6-12 focused keywords, relevant arxiv_categories and biorxiv_categories (empty list if not applicable), optional exclude_terms to filter recurring noise, and a concise rationale (2-3 sentences) explaining what shifted and why.',
      );
    });
  });
}
