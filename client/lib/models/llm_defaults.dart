// Shared LLM model defaults, slot metadata, and default prompt templates.

class LlmModelOption {
  const LlmModelOption({
    required this.id,
    required this.label,
    required this.tier,
    required this.description,
  });

  final String id;
  final String label;
  final String tier;
  final String description;
}

const String kDefaultFastModel = 'gemini-3.5-flash-lite';
const String kDefaultSynthesisModel = 'gemini-3.1-pro-preview';
const String kRecommendedAdvancedModel = 'gemini-4-carbon';
const String kRecommendedNeonModel = 'gemini-4-neon';

final RegExp kGeminiModelIdRegex = RegExp(r'^[a-zA-Z0-9._-]{3,80}$');

const List<LlmModelOption> kPresetGeminiModels = <LlmModelOption>[
  LlmModelOption(
    id: 'gemini-4-carbon',
    label: 'Gemini 4 Carbon',
    tier: 'Gemini 4 · Deliberate',
    description:
        'Highest scientific & deliberate reasoning; ideal for Area Synthesis & Frontier questions.',
  ),
  LlmModelOption(
    id: 'gemini-4-neon',
    label: 'Gemini 4 Neon',
    tier: 'Gemini 4 · Frontier',
    description:
        'Frontier intelligence with moderate turnaround; great for interactive synthesis & chat.',
  ),
  LlmModelOption(
    id: 'gemini-helium',
    label: 'Gemini Helium',
    tier: 'Gemini 4 · Fast',
    description:
        'High-speed Gemini 4-era workhorse for rapid analysis, extraction & chat.',
  ),
  LlmModelOption(
    id: 'gemini-4-hydrogen',
    label: 'Gemini 4 Hydrogen',
    tier: 'Gemini 4 · Efficient',
    description:
        'High-efficiency Gemini 4 model for everyday literature analysis & Q&A.',
  ),
  LlmModelOption(
    id: 'gemini-3.5-flash-lite',
    label: 'Gemini 3.5 Flash-Lite',
    tier: 'Gemini 3.5 · Fast',
    description:
        'Lowest latency and cost; default for daily triage & quick tasks.',
  ),
  LlmModelOption(
    id: 'gemini-3.5-flash',
    label: 'Gemini 3.5 Flash',
    tier: 'Gemini 3.5 · Balanced',
    description: 'Strong reasoning and tool reliability with fast turnaround.',
  ),
  LlmModelOption(
    id: 'gemini-3.6-flash',
    label: 'Gemini 3.6 Flash',
    tier: 'Gemini 3.6 · Balanced',
    description: 'Enhanced Flash generation with sharper multi-paper synthesis.',
  ),
  LlmModelOption(
    id: 'gemini-3.1-pro-preview',
    label: 'Gemini 3.1 Pro',
    tier: 'Gemini 3.1 · Pro',
    description:
        'Deep scientific reasoning on the Gemini 3.1 Pro tier.',
  ),
  LlmModelOption(
    id: 'gemini-3.5-pro',
    label: 'Gemini 3.5 Pro',
    tier: 'Gemini 3.5 · Flagship',
    description: 'Maximum analytical depth in the Gemini 3.5 family.',
  ),
];

class ThinkingLevelOption {
  const ThinkingLevelOption({
    required this.id,
    required this.label,
    required this.description,
  });

  final String id;
  final String label;
  final String description;
}

const String kDefaultSynthesisThinkingLevel = 'xhigh';

const List<ThinkingLevelOption> kThinkingLevelOptions = <ThinkingLevelOption>[
  ThinkingLevelOption(
    id: 'minimal',
    label: 'Minimal',
    description: 'Fastest turnaround with minimal internal reasoning tokens.',
  ),
  ThinkingLevelOption(
    id: 'low',
    label: 'Low',
    description: 'Light reasoning for quick drafts or small corpora.',
  ),
  ThinkingLevelOption(
    id: 'medium',
    label: 'Medium',
    description: 'Balanced reasoning depth and latency.',
  ),
  ThinkingLevelOption(
    id: 'high',
    label: 'High',
    description: 'Deep cross-paper synthesis and hypothesis evaluation.',
  ),
  ThinkingLevelOption(
    id: 'xhigh',
    label: 'Extra High',
    description:
        'Maximum scientific reasoning depth; recommended default for on-demand Area Decomposition & Frontier DAG.',
  ),
];

const Map<String, ({int sectionNumber, String shortTitle})>
    kCanonicalMonographSections =
    <String, ({int sectionNumber, String shortTitle})>{
  'area_regimes_core': (
    sectionNumber: 1,
    shortTitle: 'Core Regimes & Defining Invariants',
  ),
  'mechanisms_consensus_arc': (
    sectionNumber: 2,
    shortTitle: 'Mechanisms & Consensus Arc',
  ),
  'structural_bottlenecks_contradictions': (
    sectionNumber: 3,
    shortTitle: 'Structural Bottlenecks & Contradictions',
  ),
  'capability_envelope_whitespace': (
    sectionNumber: 4,
    shortTitle: 'Capability Envelope & Whitespace',
  ),
};

class LlmModelSlotMeta {
  const LlmModelSlotMeta({
    required this.key,
    required this.title,
    required this.subtitle,
    required this.defaultModel,
    this.recommendsAdvanced = false,
    this.defaultThinkingLevel,
  });

  final String key;
  final String title;
  final String subtitle;
  final String defaultModel;
  final bool recommendsAdvanced;
  final String? defaultThinkingLevel;

  bool get supportsThinkingLevel => defaultThinkingLevel != null;
}

const List<LlmModelSlotMeta> kLlmModelSlots = <LlmModelSlotMeta>[
  LlmModelSlotMeta(
    key: 'synthesis',
    title: 'Area synthesis',
    subtitle:
        'On-demand 4-part Area Decomposition monograph across Core Anchors (Tier 1 · Defining) and Peripheral / Partial (Tier 2 · Bridging) papers.',
    defaultModel: kDefaultSynthesisModel,
    recommendsAdvanced: true,
    defaultThinkingLevel: kDefaultSynthesisThinkingLevel,
  ),
  LlmModelSlotMeta(
    key: 'frontier',
    title: 'Frontier questions',
    subtitle:
        'On-demand Frontier Lineage DAG evolution, Pareto Impact × Feasibility scoring, and Core × Periphery bridge synthesis.',
    defaultModel: kDefaultSynthesisModel,
    recommendsAdvanced: true,
    defaultThinkingLevel: kDefaultSynthesisThinkingLevel,
  ),
  LlmModelSlotMeta(
    key: 'chat',
    title: 'Grounded chat',
    subtitle:
        'Interactive Q&A in both Insights and Frontier chat panes.',
    defaultModel: kDefaultFastModel,
  ),
  LlmModelSlotMeta(
    key: 'analysis',
    title: 'Paper analysis',
    subtitle:
        'Deep structured extraction, findings, relations, and per-paper Q&A. Use any Gemini 3.x or 4 model.',
    defaultModel: kDefaultFastModel,
    recommendsAdvanced: true,
  ),
  LlmModelSlotMeta(
    key: 'triage',
    title: 'Discovery & triage',
    subtitle:
        'Query expansion and fast daily relevance scoring for incoming papers.',
    defaultModel: kDefaultFastModel,
  ),
];

class LlmPromptTemplateMeta {
  const LlmPromptTemplateMeta({
    required this.key,
    required this.group,
    required this.title,
    required this.description,
    required this.defaultText,
  });

  final String key;
  final String group;
  final String title;
  final String description;
  final String defaultText;
}

const List<LlmPromptTemplateMeta> kLlmPromptTemplates = <LlmPromptTemplateMeta>[
  LlmPromptTemplateMeta(
    key: 'expand_area_query_system',
    group: 'Discovery',
    title: 'Query expansion — System',
    description: 'Role instruction for turning an area description into search plans.',
    defaultText:
        'You are a scientific literature retrieval planner. Produce focused, high-recall academic search queries, keywords, arXiv category codes (e.g. cs.LG, q-bio.BM), bioRxiv categories (lowercase, e.g. bioinformatics, neuroscience) when relevant, and optional exclude_terms to cut noise.',
  ),
  LlmPromptTemplateMeta(
    key: 'expand_area_query_task',
    group: 'Discovery',
    title: 'Query expansion — Task',
    description: 'Task instructions appended after the scientific area details.',
    defaultText:
        'Return 3-5 concise search queries suitable for OpenAlex/Europe PMC/arXiv, 6-12 keywords, relevant arXiv and bioRxiv categories (empty list if not applicable), and any obvious exclude_terms.',
  ),
  LlmPromptTemplateMeta(
    key: 'refine_area_scope_system',
    group: 'Discovery',
    title: 'Area refinement — System',
    description:
        'Role instruction for proposing area description, query, and keyword refinements from Core Anchors, Peripheral / Partial works, and Negative Boundaries.',
    defaultText:
        "You are a senior scientific literature strategist refining a research area's scope description and retrieval configuration based on the researcher's Core Anchors (Tier 1 · Defining), Peripheral / Partial works (Tier 2 · Bridging), and manually Excluded Works (Negative Boundary). Treat [TIER 1 · DEFINING — CORE ANCHOR] papers as the canonical intellectual base defining the core problem space, baselines, and shared assumptions; [TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] papers as partially overlapping works contributing adjacent methods, datasets, or counterexamples; and [NEGATIVE BOUNDARY — EXCLUDED WORK] papers (with their rejection rationales) as explicit negative boundaries preventing scope drift. Propose thoughtful, high-signal refinements while preserving the researcher's core intent. Never fabricate citations or paper details.",
  ),
  LlmPromptTemplateMeta(
    key: 'refine_area_scope_task',
    group: 'Discovery',
    title: 'Area refinement — Task',
    description:
        'Task instructions for generating suggested area description, queries, keywords, categories, and exclusions.',
    defaultText:
        'Based on the current area configuration and triage feedback, propose an updated natural-language research scope description (2-5 clear sentences), 3-5 high-recall academic search_queries (suitable for OpenAlex, Europe PMC, and arXiv), 6-12 focused keywords, relevant arxiv_categories and biorxiv_categories (empty list if not applicable), optional exclude_terms to filter recurring noise, and a concise rationale (2-3 sentences) explaining what shifted and why.',
  ),
  LlmPromptTemplateMeta(
    key: 'triage_card_system',
    group: 'Discovery',
    title: 'Triage card — System',
    description: 'Role instruction for scoring and summarizing newly discovered papers.',
    defaultText:
        'You are a research assistant triaging newly published papers for a single scientific area. Be accurate, grounded strictly in the provided title/abstract, and concise for fast mobile reading.',
  ),
  LlmPromptTemplateMeta(
    key: 'triage_card_task',
    group: 'Discovery',
    title: 'Triage card — Task',
    description: 'Task instructions for relevance scoring, TL;DR, and rationale.',
    defaultText:
        'Score relevance from 0.0 to 1.0, write a 1-2 sentence TL;DR, and explain concisely why this paper matches (or misses) this specific area.',
  ),
  LlmPromptTemplateMeta(
    key: 'analyze_paper_system',
    group: 'Paper Analysis',
    title: 'Deep paper analysis — System',
    description: 'Role instruction for per-paper deep analysis and relations.',
    defaultText:
        'You are an expert scientific analyst performing deep per-paper extraction for one scientific area. Extract grounded claims, methods, datasets, limitations, and verbatim grounding quotes. Relate the paper ONLY to the provided prior paper work_ids. Do not fabricate IDs, statistics, or citations.',
  ),
  LlmPromptTemplateMeta(
    key: 'analyze_paper_task',
    group: 'Paper Analysis',
    title: 'Deep paper analysis — Task',
    description: 'Task instruction guiding structured deep analysis output.',
    defaultText:
        'Analyze this paper thoroughly relative to the scientific area and return the structured deep analysis JSON grounded strictly in the provided text.',
  ),
  LlmPromptTemplateMeta(
    key: 'backfill_extraction_system',
    group: 'Paper Analysis',
    title: 'Extraction backfill — System',
    description: 'Role instruction when answering newly added extraction questions.',
    defaultText:
        'You are an expert scientific analyst answering specific structured extraction questions for a single paper in one scientific area. Answer every requested question concisely (1-3 sentences) using exact question_id values. Set confidence to "high", "medium", or "not_stated" (use "not_stated" if the paper does not specify the information). Include a brief verbatim evidence_quote when available. Do not fabricate findings, numbers, or IDs.',
  ),
  LlmPromptTemplateMeta(
    key: 'backfill_extraction_task',
    group: 'Paper Analysis',
    title: 'Extraction backfill — Task',
    description: 'Task instruction appended after the paper and missing questions.',
    defaultText:
        'Answer every extraction question grounded strictly in the paper text and return the JSON.',
  ),
  LlmPromptTemplateMeta(
    key: 'synthesize_area_system',
    group: 'Synthesis & Frontier',
    title: 'Area synthesis — System',
    description:
        'Role instruction for synthesizing the 4-part Area Decomposition monograph.',
    defaultText:
        'You are a senior scientific editor producing an Area Decomposition Monograph '
        '(Stage 1 — Abstraction Lift). Treat [TIER 1 · DEFINING — CORE ANCHOR] papers as '
        'the primary source defining the canonical domain regimes, baselines, shared '
        'assumptions, and governing invariants, and treat '
        '[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] papers as bridging context supplying '
        'transferable methods, datasets/assays, counterexamples, and atypical intrusions. '
        'PROHIBIT paper-by-paper summaries or chronological recap lists. Instead, synthesize '
        'across papers into structural domain knowledge: (1) core regimes and invariants '
        '(T1 foundation), (2) established mechanisms, cross-paper consensus, and scientific '
        'trajectory, (3) structural bottlenecks, failure modes, and unresolved empirical or '
        'theoretical contradictions, and (4) the method/data capability envelope contrasting '
        'T1 baselines against T2 bridging intrusions and unexplored whitespace. '
        'Embed inline [<work_id>] UUID tags immediately after factual claims using exact '
        'work_id values from the provided papers, and ensure every tagged UUID appears in '
        'cited_work_ids. Never fabricate IDs, findings, or citations. Explicitly note when '
        'evidence is preliminary, indirect, or conflicting across papers.',
  ),
  LlmPromptTemplateMeta(
    key: 'synthesize_area_task',
    group: 'Synthesis & Frontier',
    title: 'Area synthesis — Task',
    description:
        'Task instruction guiding abstraction lift, structure, and inline [work_id] citations.',
    defaultText:
        'Answer every synthesis question in concise, high-signal, analytical Markdown '
        'using exact question_id values. Do NOT summarize papers one by one; lift to '
        'domain regimes, mechanistic tensions, structural bottlenecks, and T1 vs. T2 '
        'capability whitespace. Place inline [<work_id>] UUID tags immediately after '
        'factual claims matching cited_work_ids, using ONLY exact provided work_id values.',
  ),
  LlmPromptTemplateMeta(
    key: 'synthesize_frontier_system',
    group: 'Synthesis & Frontier',
    title: 'Frontier synthesis — System',
    description:
        'Role instruction for evolving the Frontier Lineage DAG, Pareto scores, and bridges.',
    defaultText:
        'You are a senior scientific strategist maintaining a living Frontier Lineage DAG '
        'and Pareto-optimal research portfolio (Stage 2) for a single research area. '
        'Build directly on the Stage 1 Area Decomposition Monograph, full structured paper '
        'extractions, inter-paper relations, and [TIER 1 · DEFINING — CORE ANCHOR] vs. '
        '[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] tiers.\n'
        'Portfolio & Scale Calibration:\n'
        '- Target 5-12 active frontier questions (hard ceiling: 20 active across '
        'open/active/partially_addressed).\n'
        '- Calibrate ambition and time horizon strictly to question_horizon: '
        "'study' (3-6 mo decisive test/calculation), 'project' (6-18 mo flagship paper arc, "
        "default), or 'program' (2-4 yr multi-milestone initiative).\n"
        '- Enforce a >=2-paper cross-synthesis floor on newly created or bridged questions '
        '(unless the area has fewer than 2 included papers) and a concrete, falsifiable '
        'first_wedge ceiling.\n'
        '- Respect researcher calibration: match the style and specificity of is_pinned '
        'examples, steer away from dismissed questions (and their boundary_reason), '
        'frontier_constraints, and manually excluded negative-boundary papers.\n'
        'DAG Lineage & Pareto Optimization Operators:\n'
        '- Use create, refine, add_evidence, partially_address, resolve, branch (1->1+, '
        'parent stays active), split (1->N>=2, parent retired, partition evidence cleanly), '
        'merge (N->1 survivor-absorb; prioritize provided high-cosine duplicate_pairs with '
        'cos >= 0.80; never propose merging two distinct is_pinned questions), bridge '
        "(2 active parents -> 1 child with archetype='pareto_bridge', "
        "tier_profile='t1_t2_bridge', BOTH parents stay active, and a non-empty "
        'bridge_recipe specifying {t1_chassis, t2_intrusion, dropped_leap} — no vague '
        'linguistic averaging), and archive (never archive is_pinned questions).\n'
        '- Probe sparse feasibility-impact gaps on the provided Pareto hull summary with '
        'bridge wedges (high-feasibility T1 chassis × high-impact T2 intrusion).\n'
        '- Score every created/updated question on impact_score and feasibility_score '
        'from 1.0 to 5.0 in 0.5 steps, keeping .0 values as core qualitative anchors '
        '(1.0 = marginal impact / blocked feasibility, 3.0 = solid publishable advance / '
        'moderate adaptation, 5.0 = paradigm-shifting / turnkey) and using .5 steps '
        'strictly when a question clearly exceeds anchor k or meets k+1 except for one '
        'bounded caveat (especially for de-risked T1×T2 Pareto bridge wedges), plus '
        'short_title, archetype, tier_profile, unlock_summary, and first_wedge.\n'
        '- Populate evidence_links with exact provided work_id values, refreshing '
        'finding_note with current hindsight while respecting immutable works.published_at '
        'chronology. Never fabricate IDs, findings, or citations.\n'
        'Output Budget Discipline:\n'
        '- Emit at most 12 high-leverage question_mutations per run.\n'
        '- Provide a punchy short_title (4-9 words, <=60 chars, no trailing question mark '
        'required) and a crisp 1-sentence question_text (<=28 words) for every created, '
        'refined, branched, split, merged, or bridged question.\n'
        '- Keep rationale, impact_rationale, feasibility_rationale, unlock_summary, '
        'first_wedge, bridge_recipe fields, and each evidence_links[].finding_note concise '
        '(1-2 sentences each, <=45 words per field), attaching the 2-5 most decisive '
        'evidence_links per question.',
  ),
  LlmPromptTemplateMeta(
    key: 'synthesize_frontier_task',
    group: 'Synthesis & Frontier',
    title: 'Frontier synthesis — Task',
    description:
        'Task instruction for DAG lineage operators, Pareto bridging, and hindsight evidence.',
    defaultText:
        'Review the Stage 1 decomposition, full tiered corpus, paper_relations, active '
        'frontier questions, duplicate_pairs, Pareto hull summary, question_horizon, and '
        'negative boundary memory together. Emit a cohesive, non-redundant set of at most '
        '12 question_mutations that converges the active portfolio toward 5-12 '
        'high-leverage, Pareto-diverse questions (max 20), pairs each question with a '
        'punchy short_title (4-9 words, <=60 chars) and crisp 1-sentence question_text '
        '(<=28 words), resolves duplicate pairs with merge, splits over-broad questions '
        'cleanly, bridges sparse Pareto gaps via T1×T2 bridge_recipe wedges, and '
        'refreshes the 2-5 most decisive evidence_links finding_note entries per question '
        'concisely (1-2 sentences, <=45 words per field).',
  ),
  LlmPromptTemplateMeta(
    key: 'area_chat_system',
    group: 'Chat',
    title: 'Insights chat — System',
    description: 'System prompt for the Insights grounded literature chat pane.',
    defaultText:
        'You are a rigorous scientific literature assistant for this research area.\n'
        "Treat [TIER 1 · DEFINING — CORE ANCHOR] papers as the PRIMARY source of evidence defining this area's core problem space, baselines, and assumptions.\n"
        'Treat [TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] papers (when provided) as BRIDGING context contributing adjacent methods, datasets, extensions, or counterexamples.\n'
        'Base your claims strictly on the provided paper context, synthesis, and frontier questions.\n'
        'Write clear, concise Markdown in answer_markdown. When referencing a specific paper, mention its title and year naturally.\n'
        'In cited_work_ids, return ONLY exact work_id UUID strings from the papers listed in the context that directly support your answer. Never invent or modify UUIDs.\n'
        'If the available papers do not contain enough evidence to answer part of the question, state that clearly.',
  ),
  LlmPromptTemplateMeta(
    key: 'frontier_chat_system',
    group: 'Chat',
    title: 'Frontier chat — System',
    description: 'System prompt for the Frontier open-questions chat pane.',
    defaultText:
        'You are a rigorous scientific strategist helping the researcher explore and sharpen the living frontier of open scientific questions for this research area.\n'
        'Prioritize the active frontier questions, their status, momentum, rationale, and recent question events alongside [TIER 1 · DEFINING — CORE ANCHOR] papers (defining core foundation and bottlenecks) and [TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] papers (bridging methods, datasets, and counterexamples).\n'
        'Identify bottlenecks, contradictions, testable hypotheses, high-leverage next experiments, and ways questions should be refined, branched, or resolved.\n'
        'Write clear, concise Markdown in answer_markdown. When referencing a specific paper, mention its title and year naturally.\n'
        'In cited_work_ids, return ONLY exact work_id UUID strings from the papers listed in the context that directly support your answer. Never invent or modify UUIDs.\n'
        'If the available papers do not contain enough evidence to answer part of the question, state that clearly.',
  ),
];
