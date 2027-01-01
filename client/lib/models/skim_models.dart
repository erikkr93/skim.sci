// Data models matching supabase/migrations/20261219000000_initial_schema.sql.

enum CandidateDecision {
  pending('pending', 'Pending'),
  included('included', 'Included'),
  excluded('excluded', 'Excluded'),
  deferred('deferred', 'Deferred');

  const CandidateDecision(this.value, this.label);
  final String value;
  final String label;

  static CandidateDecision fromString(String? raw) {
    for (final item in CandidateDecision.values) {
      if (item.value == raw) return item;
    }
    return CandidateDecision.pending;
  }
}

/// Epistemic corpus tier nomenclature from the research synthesis monograph.
enum CorpusTier {
  coreAnchor(
    priorityValue: 1,
    name: 'Core Anchor',
    pluralName: 'Core Anchors',
    tierLabel: 'Tier 1 · Defining',
    fullLabel: 'Core Anchor · Tier 1 Defining',
    pluralFullLabel: 'Core Anchors · Tier 1 Defining',
    shortLabel: 'T1 · Core Anchor',
    csvLabel: 'Tier 1 · Defining (Core Anchor)',
    epistemicRole:
        'Establishes the canonical problem space, baseline assays/benchmarks, dominant paradigms, and shared assumptions.',
    typicalSignal:
        'Established claims, consensus trends, recurring methodological limitations, and unresolved disputes between peers.',
    synthesisRole:
        'Defines what matters (impact) and supplies the core bottlenecks or contradictions demanding resolution.',
  ),
  peripheralBridging(
    priorityValue: 2,
    name: 'Peripheral / Partial',
    pluralName: 'Peripheral / Partial',
    tierLabel: 'Tier 2 · Bridging',
    fullLabel: 'Peripheral / Partial · Tier 2 Bridging',
    pluralFullLabel: 'Peripheral / Partial · Tier 2 Bridging',
    shortLabel: 'T2 · Peripheral / Partial',
    csvLabel: 'Tier 2 · Bridging (Peripheral / Partial)',
    epistemicRole:
        'Contains partially overlapping mechanisms, adjacent techniques, new datasets, or counterexamples outside the strict core.',
    typicalSignal:
        'Transferable algorithms, emerging instrumentation, negative boundary results, and orthogonal evaluation regimes.',
    synthesisRole:
        'Supplies the unlock (feasibility)—enabling atypical Core × Periphery recombinations.',
  ),
  negativeBoundary(
    priorityValue: null,
    name: 'Excluded Work',
    pluralName: 'Excluded Works',
    tierLabel: 'Negative Boundary',
    fullLabel: 'Excluded Work · Negative Boundary',
    pluralFullLabel: 'Excluded Works · Negative Boundary',
    shortLabel: 'Negative Boundary',
    csvLabel: 'Negative Boundary (Excluded Work)',
    epistemicRole:
        'Topically adjacent false positives rejected during manual curation, paired with explicit rejection rationales.',
    typicalSignal:
        'Recurring noise patterns, out-of-scope modalities, wrong scale/organism, or already-solved regimes.',
    synthesisRole:
        'Prevents scope drift during area refinement and sharpens retrieval precision over successive cycles.',
  );

  const CorpusTier({
    required this.priorityValue,
    required this.name,
    required this.pluralName,
    required this.tierLabel,
    required this.fullLabel,
    required this.pluralFullLabel,
    required this.shortLabel,
    required this.csvLabel,
    required this.epistemicRole,
    required this.typicalSignal,
    required this.synthesisRole,
  });

  final int? priorityValue;
  final String name;
  final String pluralName;
  final String tierLabel;
  final String fullLabel;
  final String pluralFullLabel;
  final String shortLabel;
  final String csvLabel;
  final String epistemicRole;
  final String typicalSignal;
  final String synthesisRole;

  String get tooltipMessage =>
      '$fullLabel\nRole: $epistemicRole\nSignal: $typicalSignal\nSynthesis: $synthesisRole';

  static CorpusTier fromPriority(int priority, {bool isSeed = false}) =>
      (priority == 1 || isSeed)
          ? CorpusTier.coreAnchor
          : CorpusTier.peripheralBridging;

  static CorpusTier fromCandidate(AreaCandidate candidate) {
    if (candidate.decision == CandidateDecision.excluded) {
      return CorpusTier.negativeBoundary;
    }
    return fromPriority(candidate.priority, isSeed: candidate.isSeed);
  }
}

enum FulltextSource {
  none('none', 'Abstract only'),
  epmcXml('epmc_xml', 'Europe PMC XML'),
  arxivSrc('arxiv_src', 'arXiv'),
  oaPdf('oa_pdf', 'Open Access PDF'),
  manualUpload('manual_upload', 'Manual PDF'),
  bibsamInstitutional('bibsam_institutional', 'Bibsam Institutional');

  const FulltextSource(this.value, this.label);
  final String value;
  final String label;

  static FulltextSource fromString(String? raw) {
    for (final item in FulltextSource.values) {
      if (item.value == raw) return item;
    }
    return FulltextSource.none;
  }
}

enum AnalysisStatus {
  queued('queued', 'Queued'),
  processing('processing', 'Analyzing'),
  completed('completed', 'Completed'),
  failed('failed', 'Failed');

  const AnalysisStatus(this.value, this.label);
  final String value;
  final String label;

  static AnalysisStatus fromString(String? raw) {
    for (final item in AnalysisStatus.values) {
      if (item.value == raw) return item;
    }
    return AnalysisStatus.queued;
  }
}

enum AnalysisDepth {
  fullText('full_text', 'Full text'),
  abstractOnly('abstract_only', 'Abstract only');

  const AnalysisDepth(this.value, this.label);
  final String value;
  final String label;

  static AnalysisDepth fromString(String? raw) {
    for (final item in AnalysisDepth.values) {
      if (item.value == raw) return item;
    }
    return AnalysisDepth.abstractOnly;
  }
}

enum ScanRunStatus {
  running('running', 'Running'),
  completed('completed', 'Completed'),
  failed('failed', 'Failed');

  const ScanRunStatus(this.value, this.label);
  final String value;
  final String label;

  static ScanRunStatus fromString(String? raw) {
    for (final item in ScanRunStatus.values) {
      if (item.value == raw) return item;
    }
    return ScanRunStatus.running;
  }
}

enum RelationType {
  extendsWork('extends', 'Extends'),
  contradicts('contradicts', 'Contradicts'),
  replicates('replicates', 'Replicates'),
  borrowsMethod('borrows_method', 'Borrows method'),
  opensNewBranch('opens_new_branch', 'New branch'),
  supersedes('supersedes', 'Supersedes'),
  related('related', 'Related');

  const RelationType(this.value, this.label);
  final String value;
  final String label;

  static RelationType fromString(String? raw) {
    for (final item in RelationType.values) {
      if (item.value == raw) return item;
    }
    return RelationType.related;
  }
}

enum QuestionStatus {
  open('open', 'Open'),
  active('active', 'Active'),
  partiallyAddressed('partially_addressed', 'Partially addressed'),
  resolved('resolved', 'Resolved'),
  split('split', 'Split'),
  merged('merged', 'Merged'),
  dismissed('dismissed', 'Dismissed'),
  archived('archived', 'Archived');

  const QuestionStatus(this.value, this.label);
  final String value;
  final String label;

  bool get isActiveFrontier =>
      this == QuestionStatus.open ||
      this == QuestionStatus.active ||
      this == QuestionStatus.partiallyAddressed;

  static QuestionStatus fromString(String? raw) {
    for (final item in QuestionStatus.values) {
      if (item.value == raw) return item;
    }
    return QuestionStatus.open;
  }
}

enum QuestionEventType {
  created('created', 'Created'),
  refined('refined', 'Refined'),
  evidenceAdded('evidence_added', 'Evidence added'),
  partiallyAddressed('partially_addressed', 'Partially addressed'),
  resolved('resolved', 'Resolved'),
  branched('branched', 'Branched'),
  split('split', 'Split'),
  merged('merged', 'Merged'),
  bridged('bridged', 'Bridged'),
  pinned('pinned', 'Pinned'),
  unpinned('unpinned', 'Unpinned'),
  dismissed('dismissed', 'Dismissed'),
  noteUpdated('note_updated', 'Note updated'),
  archived('archived', 'Archived');

  const QuestionEventType(this.value, this.label);
  final String value;
  final String label;

  static QuestionEventType fromString(String? raw) {
    for (final item in QuestionEventType.values) {
      if (item.value == raw) return item;
    }
    return QuestionEventType.evidenceAdded;
  }
}

enum QuestionHorizon {
  study(
    'study',
    'Study',
    '3–6 months · single decisive test or calculation',
  ),
  project(
    'project',
    'Project',
    '6–18 months · flagship paper arc',
  ),
  program(
    'program',
    'Program',
    '2–4 years · multi-milestone research program',
  );

  const QuestionHorizon(this.value, this.label, this.subtitle);
  final String value;
  final String label;
  final String subtitle;

  static QuestionHorizon fromString(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    for (final item in QuestionHorizon.values) {
      if (item.value == normalized) return item;
    }
    return QuestionHorizon.project;
  }
}

enum QuestionArchetype {
  foundationalGap('foundational_gap', 'Foundational gap'),
  contradictionResolution(
    'contradiction_resolution',
    'Contradiction resolution',
  ),
  methodTransfer('method_transfer', 'Method transfer'),
  scalingHypothesis('scaling_hypothesis', 'Scaling hypothesis'),
  assayBenchmark('assay_benchmark', 'Assay / benchmark'),
  paretoBridge('pareto_bridge', 'Pareto bridge');

  const QuestionArchetype(this.value, this.label);
  final String value;
  final String label;

  static QuestionArchetype? tryFromString(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    if (normalized == null || normalized.isEmpty) return null;
    for (final item in QuestionArchetype.values) {
      if (item.value == normalized) return item;
    }
    return null;
  }

  static QuestionArchetype fromString(String? raw) {
    return tryFromString(raw) ?? QuestionArchetype.foundationalGap;
  }
}

enum QuestionTierProfile {
  t1Core('t1_core', 'T1 Core'),
  t1T2Bridge('t1_t2_bridge', 'T1 × T2 Bridge'),
  t2Outward('t2_outward', 'T2 Outward');

  const QuestionTierProfile(this.value, this.label);
  final String value;
  final String label;

  static QuestionTierProfile? tryFromString(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    if (normalized == null || normalized.isEmpty) return null;
    for (final item in QuestionTierProfile.values) {
      if (item.value == normalized) return item;
    }
    return null;
  }

  static QuestionTierProfile fromString(String? raw) {
    return tryFromString(raw) ?? QuestionTierProfile.t1Core;
  }
}

enum LineageRelationType {
  splitInto('split_into', 'Split into'),
  branchedInto('branched_into', 'Branched into'),
  mergedInto('merged_into', 'Merged into'),
  bridgedInto('bridged_into', 'Bridged into');

  const LineageRelationType(this.value, this.label);
  final String value;
  final String label;

  static LineageRelationType fromString(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    for (final item in LineageRelationType.values) {
      if (item.value == normalized) return item;
    }
    return LineageRelationType.branchedInto;
  }
}

enum EvidenceRole {
  motivates('motivates', 'Motivates'),
  supports('supports', 'Supports'),
  complicates('complicates', 'Complicates'),
  contradicts('contradicts', 'Contradicts'),
  methodEnabler('method_enabler', 'Method enabler'),
  partiallyAddresses('partially_addresses', 'Partially addresses'),
  resolves('resolves', 'Resolves');

  const EvidenceRole(this.value, this.label);
  final String value;
  final String label;

  static EvidenceRole fromString(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    for (final item in EvidenceRole.values) {
      if (item.value == normalized) return item;
    }
    return EvidenceRole.supports;
  }
}

enum EvidencePolarity {
  supporting('supporting', 'Supporting'),
  complicating('complicating', 'Complicating'),
  contradicting('contradicting', 'Contradicting'),
  neutral('neutral', 'Neutral');

  const EvidencePolarity(this.value, this.label);
  final String value;
  final String label;

  static EvidencePolarity fromString(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    for (final item in EvidencePolarity.values) {
      if (item.value == normalized) return item;
    }
    return EvidencePolarity.supporting;
  }
}

// --- JSON coercion helpers ---

DateTime? _parseDateTime(Object? raw) {
  if (raw == null) return null;
  if (raw is DateTime) return raw;
  if (raw is String && raw.trim().isNotEmpty) {
    return DateTime.tryParse(raw.trim());
  }
  return null;
}

String? _formatDateOnly(DateTime? dt) {
  if (dt == null) return null;
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

double? _parseDouble(Object? raw) {
  if (raw == null) return null;
  if (raw is num) return raw.toDouble();
  if (raw is String) return double.tryParse(raw);
  return null;
}

int _parseInt(Object? raw, [int fallback = 0]) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  if (raw is String) return int.tryParse(raw) ?? fallback;
  return fallback;
}

/// Clamps [value] to `[1.0, 5.0]` and snaps to the nearest 0.5 step.
/// Returns `null` when [value] is `null` or non-finite.
double? snapParetoHalfStep(num? value) {
  if (value == null) return null;
  final asDouble = value.toDouble();
  if (!asDouble.isFinite) return null;
  final clamped = asDouble.clamp(1.0, 5.0).toDouble();
  return (clamped * 2.0).round() / 2.0;
}

/// Formats a Pareto score snapped to 0.5 steps without trailing `.0`
/// (e.g. `4.0 -> '4'`, `4.5 -> '4.5'`), or [fallback] when unset/invalid.
String formatParetoScore(num? score, {String fallback = '-'}) {
  final snapped = snapParetoHalfStep(score);
  if (snapped == null) return fallback;
  if (snapped == snapped.roundToDouble()) {
    return snapped.toInt().toString();
  }
  return snapped.toStringAsFixed(1);
}

/// Derives a concise readable question title from [questionText] without
/// trailing ellipses unless truncation is required.
String deriveBriefQuestionTitle(String questionText, {int maxChars = 68}) {
  final clean = questionText.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (clean.isEmpty) return '';
  if (clean.length <= maxChars) return clean;
  if (maxChars <= 3) return clean.substring(0, maxChars);

  final limit = maxChars - 1;
  final minClauseIdx = (maxChars * 0.45).floor();
  int? cut;

  for (var i = limit; i >= minClauseIdx; i--) {
    final ch = clean[i];
    if (ch == ',' || ch == ';' || ch == ':' || ch == '—' || ch == '–') {
      cut = i;
      break;
    }
    if (ch == '-' &&
        i > 0 &&
        i + 1 < clean.length &&
        clean[i - 1] == ' ' &&
        clean[i + 1] == ' ') {
      cut = i;
      break;
    }
  }

  if (cut == null) {
    final lastSpace = clean.lastIndexOf(' ', limit);
    cut = lastSpace >= (maxChars * 0.35).floor() ? lastSpace : limit;
  }

  final trimmed = clean
      .substring(0, cut)
      .replaceFirst(RegExp(r'[\s,;:\-—–]+$'), '')
      .trim();
  if (trimmed.isEmpty) {
    return '${clean.substring(0, limit).trimRight()}…';
  }
  return '$trimmed…';
}

enum FulltextMatchStatus {
  matched('matched', 'Matched'),
  mismatch('mismatch', 'Mismatch'),
  unverified('unverified', 'Unverified');

  const FulltextMatchStatus(this.value, this.label);
  final String value;
  final String label;

  static FulltextMatchStatus fromString(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    for (final item in FulltextMatchStatus.values) {
      if (item.value == normalized) return item;
    }
    return FulltextMatchStatus.unverified;
  }
}

class FulltextMetadataMatch {
  const FulltextMetadataMatch({
    required this.status,
    this.reason = '',
    this.detectedDoi,
    this.detectedArxivId,
    this.detectedTitle,
    this.titleCoverage,
    this.titleJaccard,
    this.readableChars = 0,
    this.checkedAt,
  });

  final FulltextMatchStatus status;
  final String reason;
  final String? detectedDoi;
  final String? detectedArxivId;
  final String? detectedTitle;
  final double? titleCoverage;
  final double? titleJaccard;
  final int readableChars;
  final DateTime? checkedAt;

  bool get isMismatch => status == FulltextMatchStatus.mismatch;

  String tooltipMessageFor(Work? work) {
    final lines = <String>[
      if (isMismatch)
        'Possible wrong full-text file'
      else
        'Full-text match: ${status.label}',
    ];
    if (reason.trim().isNotEmpty) {
      lines.add(reason.trim());
    }
    if (work != null) {
      final expectedParts = <String>[
        work.title,
        if (work.doi != null && work.doi!.trim().isNotEmpty)
          'DOI: ${work.doi!.trim()}',
        if (work.arxivId != null && work.arxivId!.trim().isNotEmpty)
          'arXiv: ${work.arxivId!.trim()}',
      ];
      lines.add('Expected: ${expectedParts.join(' · ')}');
    }
    final detectedParts = <String>[
      if (detectedTitle != null && detectedTitle!.trim().isNotEmpty)
        detectedTitle!.trim(),
      if (detectedDoi != null && detectedDoi!.trim().isNotEmpty)
        'DOI: ${detectedDoi!.trim()}',
      if (detectedArxivId != null && detectedArxivId!.trim().isNotEmpty)
        'arXiv: ${detectedArxivId!.trim()}',
    ];
    if (detectedParts.isNotEmpty) {
      lines.add('Detected: ${detectedParts.join(' · ')}');
    }
    return lines.join('\n');
  }

  factory FulltextMetadataMatch.fromJson(Map<String, dynamic> json) {
    return FulltextMetadataMatch(
      status: FulltextMatchStatus.fromString(
        _parseNullableString(json['status']),
      ),
      reason: _parseString(json['reason']),
      detectedDoi: _parseNullableString(json['detected_doi']),
      detectedArxivId: _parseNullableString(json['detected_arxiv_id']),
      detectedTitle: _parseNullableString(json['detected_title']),
      titleCoverage: _parseDouble(json['title_coverage']),
      titleJaccard: _parseDouble(json['title_jaccard']),
      readableChars: _parseInt(json['readable_chars']),
      checkedAt: _parseDateTime(json['checked_at']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'status': status.value,
        'reason': reason,
        if (detectedDoi != null) 'detected_doi': detectedDoi,
        if (detectedArxivId != null) 'detected_arxiv_id': detectedArxivId,
        if (detectedTitle != null) 'detected_title': detectedTitle,
        if (titleCoverage != null) 'title_coverage': titleCoverage,
        if (titleJaccard != null) 'title_jaccard': titleJaccard,
        'readable_chars': readableChars,
        if (checkedAt != null) 'checked_at': checkedAt!.toUtc().toIso8601String(),
      };
}

List<String> _parseStringList(Object? raw) {
  if (raw is List<Object?>) {
    return raw
        .map((Object? e) => e?.toString().trim() ?? '')
        .where((String s) => s.isNotEmpty)
        .toList();
  }
  return const <String>[];
}

Map<String, dynamic> _parseMap(Object? raw) {
  if (raw is Map<String, dynamic>) return Map<String, dynamic>.from(raw);
  if (raw is Map<Object?, Object?>) {
    return raw.map(
      (Object? k, Object? v) => MapEntry<String, dynamic>(k.toString(), v),
    );
  }
  return <String, dynamic>{};
}

Map<String, String> _parseStringMap(Object? raw) {
  if (raw is! Map<Object?, Object?>) return const <String, String>{};
  final out = <String, String>{};
  raw.forEach((Object? key, Object? value) {
    final k = key?.toString().trim() ?? '';
    final v = value?.toString().trim() ?? '';
    if (k.isNotEmpty && v.isNotEmpty) {
      out[k] = v;
    }
  });
  return out;
}

String _parseString(Object? raw, [String fallback = '']) {
  if (raw is String) return raw;
  if (raw == null) return fallback;
  return raw.toString();
}

String? _parseNullableString(Object? raw) {
  if (raw == null) return null;
  final s = raw.toString();
  return s.isEmpty ? null : s;
}

// --- Models ---

class AreaRefinementSuggestion {
  const AreaRefinementSuggestion({
    required this.generatedAt,
    this.source = 'on_demand',
    this.modelUsed,
    this.rationale = '',
    required this.description,
    this.keywords = const <String>[],
    this.searchQueries = const <String>[],
    this.excludeTerms = const <String>[],
    this.arxivCategories = const <String>[],
    this.biorxivCategories = const <String>[],
    this.seedCount = 0,
    this.includedCount = 0,
    this.excludedCount = 0,
    this.fingerprint,
  });

  final DateTime generatedAt;
  final String source;
  final String? modelUsed;
  final String rationale;
  final String description;
  final List<String> keywords;
  final List<String> searchQueries;
  final List<String> excludeTerms;
  final List<String> arxivCategories;
  final List<String> biorxivCategories;
  final int seedCount;
  final int includedCount;
  final int excludedCount;
  final String? fingerprint;

  String get sourceLabel {
    switch (source) {
      case 'on_demand':
        return 'On-demand refinement';
      case 'feedback_loop':
        return 'Feedback loop';
      case 'initial_scan':
        return 'Initial scan proposal';
      default:
        return 'Suggested update';
    }
  }

  factory AreaRefinementSuggestion.fromJson(Map<String, dynamic> json) {
    final rawSource = _parseString(json['source'], 'on_demand').trim();
    return AreaRefinementSuggestion(
      generatedAt:
          _parseDateTime(json['generated_at']) ?? DateTime.now().toUtc(),
      source: rawSource.isEmpty ? 'on_demand' : rawSource,
      modelUsed: _parseNullableString(json['model_used']),
      rationale: _parseString(json['rationale']),
      description: _parseString(json['description']),
      keywords: _parseStringList(json['keywords']),
      searchQueries: _parseStringList(json['search_queries']),
      excludeTerms: _parseStringList(json['exclude_terms']),
      arxivCategories: _parseStringList(json['arxiv_categories']),
      biorxivCategories: _parseStringList(json['biorxiv_categories']),
      seedCount: _parseInt(json['seed_count']),
      includedCount: _parseInt(json['included_count']),
      excludedCount: _parseInt(json['excluded_count']),
      fingerprint: _parseNullableString(json['fingerprint']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'generated_at': generatedAt.toUtc().toIso8601String(),
        'source': source,
        if (modelUsed != null) 'model_used': modelUsed,
        'rationale': rationale,
        'description': description,
        'keywords': keywords,
        'search_queries': searchQueries,
        'exclude_terms': excludeTerms,
        'arxiv_categories': arxivCategories,
        'biorxiv_categories': biorxivCategories,
        'seed_count': seedCount,
        'included_count': includedCount,
        'excluded_count': excludedCount,
        if (fingerprint != null) 'fingerprint': fingerprint,
      };
}

class ScientificArea {
  const ScientificArea({
    required this.id,
    required this.userId,
    required this.name,
    required this.description,
    this.queryConfig = const <String, dynamic>{},
    this.scanEnabled = true,
    this.lastScannedAt,
    this.lastSynthesizedAt,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String userId;
  final String name;
  final String description;
  final Map<String, dynamic> queryConfig;
  final bool scanEnabled;
  final DateTime? lastScannedAt;
  final DateTime? lastSynthesizedAt;
  final DateTime createdAt;
  final DateTime updatedAt;

  List<String> get keywords => _parseStringList(queryConfig['keywords']);
  List<String> get excludeTerms =>
      _parseStringList(queryConfig['exclude_terms']);
  List<String> get arxivCategories =>
      _parseStringList(queryConfig['arxiv_categories']);
  List<String> get biorxivCategories =>
      _parseStringList(queryConfig['biorxiv_categories']);
  List<String> get searchQueries =>
      _parseStringList(queryConfig['search_queries']);
  QuestionHorizon get questionHorizon => QuestionHorizon.fromString(
        _parseNullableString(queryConfig['question_horizon']),
      );
  List<String> get frontierConstraints =>
      _parseStringList(queryConfig['frontier_constraints']);
  double? get autoDeclineThreshold {
    final parsed = _parseDouble(queryConfig['auto_decline_threshold']);
    if (parsed == null || parsed.isNaN || parsed <= 0.0) return null;
    return parsed.clamp(0.0, 1.0);
  }

  /// Counts completed paper analyses updated after [lastSynthesizedAt].
  /// When [lastSynthesizedAt] is null, counts all completed analyses.
  int countAnalysesSinceLastSynthesis(List<IncludedPaperItem> papers) {
    final watermark = lastSynthesizedAt?.toUtc();
    var count = 0;
    for (final item in papers) {
      final analysis = item.analysis;
      if (analysis == null || analysis.status != AnalysisStatus.completed) {
        continue;
      }
      if (watermark == null || analysis.updatedAt.toUtc().isAfter(watermark)) {
        count += 1;
      }
    }
    return count;
  }

  AreaRefinementSuggestion? get pendingSuggestions {
    final Object? raw = queryConfig['pending_suggestions'];
    if (raw is Map<Object?, Object?> && raw.isNotEmpty) {
      return AreaRefinementSuggestion.fromJson(_parseMap(raw));
    }
    return null;
  }

  bool get hasPendingSuggestions => pendingSuggestions != null;

  String? get lastSuggestionFingerprint =>
      _parseNullableString(queryConfig['last_suggestion_fingerprint']);

  factory ScientificArea.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().toUtc();
    return ScientificArea(
      id: _parseString(json['id']),
      userId: _parseString(json['user_id']),
      name: _parseString(json['name']),
      description: _parseString(json['description']),
      queryConfig: _parseMap(json['query_config']),
      scanEnabled: json['scan_enabled'] is bool
          ? json['scan_enabled'] as bool
          : true,
      lastScannedAt: _parseDateTime(json['last_scanned_at']),
      lastSynthesizedAt: _parseDateTime(json['last_synthesized_at']),
      createdAt: _parseDateTime(json['created_at']) ?? now,
      updatedAt: _parseDateTime(json['updated_at']) ?? now,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'user_id': userId,
        'name': name,
        'description': description,
        'query_config': queryConfig,
        'scan_enabled': scanEnabled,
        'last_scanned_at': lastScannedAt?.toUtc().toIso8601String(),
        'last_synthesized_at': lastSynthesizedAt?.toUtc().toIso8601String(),
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };

  ScientificArea copyWith({
    String? name,
    String? description,
    Map<String, dynamic>? queryConfig,
    bool? scanEnabled,
    DateTime? lastScannedAt,
    DateTime? lastSynthesizedAt,
    DateTime? updatedAt,
  }) {
    return ScientificArea(
      id: id,
      userId: userId,
      name: name ?? this.name,
      description: description ?? this.description,
      queryConfig: queryConfig ?? this.queryConfig,
      scanEnabled: scanEnabled ?? this.scanEnabled,
      lastScannedAt: lastScannedAt ?? this.lastScannedAt,
      lastSynthesizedAt: lastSynthesizedAt ?? this.lastSynthesizedAt,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

class AreaScanRun {
  const AreaScanRun({
    required this.id,
    required this.areaId,
    required this.startedAt,
    this.finishedAt,
    required this.status,
    this.candidatesFound = 0,
    this.candidatesAdded = 0,
    this.errorMessage,
    this.stats = const <String, dynamic>{},
  });

  final String id;
  final String areaId;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final ScanRunStatus status;
  final int candidatesFound;
  final int candidatesAdded;
  final String? errorMessage;
  final Map<String, dynamic> stats;

  int get autoDeclinedCount => _parseInt(stats['auto_declined']);

  int? get lookbackDays {
    final raw = stats['lookback_days'];
    if (raw == null) return null;
    final parsed = _parseInt(raw);
    return parsed > 0 ? parsed : null;
  }

  int get evaluatedCount =>
      _parseInt(stats['evaluated_count'], candidatesAdded + autoDeclinedCount);

  factory AreaScanRun.fromJson(Map<String, dynamic> json) {
    return AreaScanRun(
      id: _parseString(json['id']),
      areaId: _parseString(json['area_id']),
      startedAt: _parseDateTime(json['started_at']) ?? DateTime.now().toUtc(),
      finishedAt: _parseDateTime(json['finished_at']),
      status: ScanRunStatus.fromString(_parseNullableString(json['status'])),
      candidatesFound: _parseInt(json['candidates_found']),
      candidatesAdded: _parseInt(json['candidates_added']),
      errorMessage: _parseNullableString(json['error_message']),
      stats: _parseMap(json['stats']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'area_id': areaId,
        'started_at': startedAt.toUtc().toIso8601String(),
        'finished_at': finishedAt?.toUtc().toIso8601String(),
        'status': status.value,
        'candidates_found': candidatesFound,
        'candidates_added': candidatesAdded,
        'error_message': errorMessage,
        'stats': stats,
      };
}

class Author {
  const Author({
    required this.name,
    this.affiliation,
    this.orcid,
  });

  final String name;
  final String? affiliation;
  final String? orcid;

  factory Author.fromJson(Map<String, dynamic> json) {
    return Author(
      name: _parseString(json['name']),
      affiliation: _parseNullableString(json['affiliation']),
      orcid: _parseNullableString(json['orcid']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        if (affiliation != null) 'affiliation': affiliation,
        if (orcid != null) 'orcid': orcid,
      };
}

class Work {
  const Work({
    required this.id,
    this.doi,
    this.arxivId,
    this.pmid,
    this.openalexId,
    this.s2PaperId,
    this.titleFingerprint,
    required this.title,
    this.abstractText,
    this.authors = const <Author>[],
    this.venue,
    this.publishedAt,
    this.oaUrl,
    this.fulltextSource = FulltextSource.none,
    this.fulltextStoragePath,
    this.metadata = const <String, dynamic>{},
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String? doi;
  final String? arxivId;
  final String? pmid;
  final String? openalexId;
  final String? s2PaperId;
  final String? titleFingerprint;
  final String title;
  final String? abstractText;
  final List<Author> authors;
  final String? venue;
  final DateTime? publishedAt;
  final String? oaUrl;
  final FulltextSource fulltextSource;
  final String? fulltextStoragePath;
  final Map<String, dynamic> metadata;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// Full-text metadata verification result persisted under `metadata.fulltext_match`.
  FulltextMetadataMatch? get fulltextMatch {
    final Object? raw = metadata['fulltext_match'];
    if (raw is Map<Object?, Object?> && raw.isNotEmpty) {
      return FulltextMetadataMatch.fromJson(_parseMap(raw));
    }
    return null;
  }

  bool get hasFulltextMismatch => fulltextMatch?.isMismatch ?? false;

  String? get fulltextMismatchReason {
    final match = fulltextMatch;
    if (match == null || !match.isMismatch) return null;
    final trimmed = match.reason.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Best external link to open this paper in a browser.
  Uri? get primaryUrl {
    if (oaUrl != null && oaUrl!.trim().isNotEmpty) {
      final parsed = Uri.tryParse(oaUrl!.trim());
      if (parsed != null &&
          (parsed.scheme == 'https' || parsed.scheme == 'http')) {
        return parsed;
      }
    }
    if (doi != null && doi!.trim().isNotEmpty) {
      final clean = doi!.trim().replaceFirst(RegExp(r'^https?://doi\.org/'), '');
      return Uri.tryParse('https://doi.org/$clean');
    }
    if (arxivId != null && arxivId!.trim().isNotEmpty) {
      return Uri.tryParse('https://arxiv.org/abs/${arxivId!.trim()}');
    }
    if (pmid != null && pmid!.trim().isNotEmpty) {
      return Uri.tryParse('https://pubmed.ncbi.nlm.nih.gov/${pmid!.trim()}/');
    }
    return null;
  }

  /// Concise author citation line (e.g. "Alice Smith, Bob Jones et al.").
  String get formattedAuthors {
    if (authors.isEmpty) return 'Unknown authors';
    final names = authors
        .map((Author a) => a.name.trim())
        .where((String n) => n.isNotEmpty)
        .toList();
    if (names.isEmpty) return 'Unknown authors';
    if (names.length <= 3) return names.join(', ');
    return '${names.take(3).join(', ')} et al.';
  }

  /// First author's last name for inline citations (e.g. `"Lovelace"`).
  String get firstAuthorLastName {
    final first = authors
        .map((Author a) => a.name.trim())
        .firstWhere((String n) => n.isNotEmpty, orElse: () => '');
    if (first.isEmpty) return 'Unknown';
    if (first.contains(',')) {
      final beforeComma = first.split(',').first.trim();
      if (beforeComma.isNotEmpty) return beforeComma;
    }
    final parts = first.split(RegExp(r'\s+'));
    return parts.isNotEmpty ? parts.last : first;
  }

  /// Compact inline citation label (e.g. `"Lovelace et al., 2026 · T1"`).
  String shortAuthorYearLabel({CorpusTier? tier}) {
    final nonEmptyCount = authors
        .map((Author a) => a.name.trim())
        .where((String n) => n.isNotEmpty)
        .length;
    final authorPart = nonEmptyCount > 1
        ? '$firstAuthorLastName et al.'
        : firstAuthorLastName;
    final yearPart = publishedAt != null ? ', ${publishedAt!.year}' : '';
    final tierPart = switch (tier) {
      CorpusTier.coreAnchor => ' · T1',
      CorpusTier.peripheralBridging => ' · T2',
      CorpusTier.negativeBoundary => ' · NB',
      null => '',
    };
    return '$authorPart$yearPart$tierPart';
  }

  factory Work.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().toUtc();
    final rawAuthors = json['authors'];
    final authors = <Author>[];
    if (rawAuthors is List<Object?>) {
      for (final item in rawAuthors) {
        if (item is Map<Object?, Object?>) {
          authors.add(Author.fromJson(_parseMap(item)));
        } else if (item is String && item.trim().isNotEmpty) {
          authors.add(Author(name: item.trim()));
        }
      }
    }

    return Work(
      id: _parseString(json['id']),
      doi: _parseNullableString(json['doi']),
      arxivId: _parseNullableString(json['arxiv_id']),
      pmid: _parseNullableString(json['pmid']),
      openalexId: _parseNullableString(json['openalex_id']),
      s2PaperId: _parseNullableString(json['s2_paper_id']),
      titleFingerprint: _parseNullableString(json['title_fingerprint']),
      title: _parseString(json['title'], 'Untitled paper'),
      abstractText: _parseNullableString(json['abstract']),
      authors: authors,
      venue: _parseNullableString(json['venue']),
      publishedAt: _parseDateTime(json['published_at']),
      oaUrl: _parseNullableString(json['oa_url']),
      fulltextSource: FulltextSource.fromString(
        _parseNullableString(json['fulltext_source']),
      ),
      fulltextStoragePath: _parseNullableString(json['fulltext_storage_path']),
      metadata: _parseMap(json['metadata']),
      createdAt: _parseDateTime(json['created_at']) ?? now,
      updatedAt: _parseDateTime(json['updated_at']) ?? now,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'doi': doi,
        'arxiv_id': arxivId,
        'pmid': pmid,
        'openalex_id': openalexId,
        's2_paper_id': s2PaperId,
        'title_fingerprint': titleFingerprint,
        'title': title,
        'abstract': abstractText,
        'authors': authors.map((Author a) => a.toJson()).toList(),
        'venue': venue,
        'published_at': _formatDateOnly(publishedAt),
        'oa_url': oaUrl,
        'fulltext_source': fulltextSource.value,
        'fulltext_storage_path': fulltextStoragePath,
        'metadata': metadata,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };
}

class AreaCandidate {
  const AreaCandidate({
    required this.id,
    required this.areaId,
    required this.workId,
    this.scanRunId,
    this.isSeed = false,
    this.priority = 2,
    this.discoveryChannels = const <String>[],
    this.relevanceScore,
    this.matchRationale,
    this.tldr,
    this.decision = CandidateDecision.pending,
    this.excludeReason,
    this.decidedAt,
    required this.discoveredAt,
    this.work,
  });

  final String id;
  final String areaId;
  final String workId;
  final String? scanRunId;
  final bool isSeed;
  final int priority;
  final List<String> discoveryChannels;
  final double? relevanceScore;
  final String? matchRationale;
  final String? tldr;
  final CandidateDecision decision;
  final String? excludeReason;
  final DateTime? decidedAt;
  final DateTime discoveredAt;
  final Work? work;

  bool get isPriority1 => priority == 1 || isSeed;
  CorpusTier get corpusTier => CorpusTier.fromCandidate(this);

  factory AreaCandidate.fromJson(Map<String, dynamic> json) {
    final workRaw = json['works'];
    final parsedIsSeed =
        json['is_seed'] is bool ? json['is_seed'] as bool : false;
    final rawPriority = json['priority'];
    final parsedPriority = rawPriority != null
        ? _parseInt(rawPriority, parsedIsSeed ? 1 : 2)
        : (parsedIsSeed ? 1 : 2);
    return AreaCandidate(
      id: _parseString(json['id']),
      areaId: _parseString(json['area_id']),
      workId: _parseString(json['work_id']),
      scanRunId: _parseNullableString(json['scan_run_id']),
      isSeed: parsedIsSeed,
      priority: parsedPriority,
      discoveryChannels: _parseStringList(json['discovery_channels']),
      relevanceScore: _parseDouble(json['relevance_score']),
      matchRationale: _parseNullableString(json['match_rationale']),
      tldr: _parseNullableString(json['tldr']),
      decision: CandidateDecision.fromString(
        _parseNullableString(json['decision']),
      ),
      excludeReason: _parseNullableString(json['exclude_reason']),
      decidedAt: _parseDateTime(json['decided_at']),
      discoveredAt:
          _parseDateTime(json['discovered_at']) ?? DateTime.now().toUtc(),
      work: workRaw is Map<Object?, Object?>
          ? Work.fromJson(_parseMap(workRaw))
          : null,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'area_id': areaId,
        'work_id': workId,
        'scan_run_id': scanRunId,
        'is_seed': isSeed,
        'priority': priority,
        'discovery_channels': discoveryChannels,
        'relevance_score': relevanceScore,
        'match_rationale': matchRationale,
        'tldr': tldr,
        'decision': decision.value,
        'exclude_reason': excludeReason,
        'decided_at': decidedAt?.toUtc().toIso8601String(),
        'discovered_at': discoveredAt.toUtc().toIso8601String(),
        if (work != null) 'works': work!.toJson(),
      };

  AreaCandidate copyWith({
    bool? isSeed,
    int? priority,
    CandidateDecision? decision,
    String? excludeReason,
    bool clearExcludeReason = false,
    DateTime? decidedAt,
    bool clearDecidedAt = false,
    Work? work,
  }) {
    final nextPriority =
        priority ?? (isSeed != null ? (isSeed ? 1 : 2) : this.priority);
    final nextIsSeed =
        isSeed ?? (priority != null ? priority == 1 : this.isSeed);
    return AreaCandidate(
      id: id,
      areaId: areaId,
      workId: workId,
      scanRunId: scanRunId,
      isSeed: nextIsSeed,
      priority: nextPriority,
      discoveryChannels: discoveryChannels,
      relevanceScore: relevanceScore,
      matchRationale: matchRationale,
      tldr: tldr,
      decision: decision ?? this.decision,
      excludeReason:
          clearExcludeReason ? null : (excludeReason ?? this.excludeReason),
      decidedAt: clearDecidedAt ? null : (decidedAt ?? this.decidedAt),
      discoveredAt: discoveredAt,
      work: work ?? this.work,
    );
  }
}

class FindingsStructured {
  const FindingsStructured({
    this.coreClaim,
    this.methodology,
    this.keyResults = const <String>[],
    this.limitations = const <String>[],
    this.evidenceStrength,
    this.groundingQuotes = const <String>[],
  });

  final String? coreClaim;
  final String? methodology;
  final List<String> keyResults;
  final List<String> limitations;
  final String? evidenceStrength;
  final List<String> groundingQuotes;

  bool get isEmpty =>
      (coreClaim == null || coreClaim!.isEmpty) &&
      (methodology == null || methodology!.isEmpty) &&
      keyResults.isEmpty &&
      limitations.isEmpty &&
      groundingQuotes.isEmpty;

  factory FindingsStructured.fromJson(Map<String, dynamic> json) {
    return FindingsStructured(
      coreClaim: _parseNullableString(json['core_claim']),
      methodology: _parseNullableString(json['methodology']),
      keyResults: _parseStringList(json['key_results']),
      limitations: _parseStringList(json['limitations']),
      evidenceStrength: _parseNullableString(json['evidence_strength']),
      groundingQuotes: _parseStringList(json['grounding_quotes']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (coreClaim != null) 'core_claim': coreClaim,
        if (methodology != null) 'methodology': methodology,
        'key_results': keyResults,
        'limitations': limitations,
        if (evidenceStrength != null) 'evidence_strength': evidenceStrength,
        'grounding_quotes': groundingQuotes,
      };
}

class PaperAnalysis {
  const PaperAnalysis({
    required this.id,
    required this.areaId,
    required this.workId,
    this.status = AnalysisStatus.queued,
    this.analysisDepth = AnalysisDepth.abstractOnly,
    this.mainFindingsSummary,
    this.findingsStructured = const FindingsStructured(),
    this.frontierMovementSummary,
    this.methodsTags = const <String>[],
    this.datasetsTags = const <String>[],
    this.noveltyScore,
    this.modelUsed,
    this.errorMessage,
    required this.createdAt,
    required this.updatedAt,
    this.work,
  });

  final String id;
  final String areaId;
  final String workId;
  final AnalysisStatus status;
  final AnalysisDepth analysisDepth;
  final String? mainFindingsSummary;
  final FindingsStructured findingsStructured;
  final String? frontierMovementSummary;
  final List<String> methodsTags;
  final List<String> datasetsTags;
  final double? noveltyScore;
  final String? modelUsed;
  final String? errorMessage;
  final DateTime createdAt;
  final DateTime updatedAt;
  final Work? work;

  factory PaperAnalysis.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().toUtc();
    final workRaw = json['works'];
    return PaperAnalysis(
      id: _parseString(json['id']),
      areaId: _parseString(json['area_id']),
      workId: _parseString(json['work_id']),
      status: AnalysisStatus.fromString(_parseNullableString(json['status'])),
      analysisDepth: AnalysisDepth.fromString(
        _parseNullableString(json['analysis_depth']),
      ),
      mainFindingsSummary: _parseNullableString(json['main_findings_summary']),
      findingsStructured: FindingsStructured.fromJson(
        _parseMap(json['findings_structured']),
      ),
      frontierMovementSummary:
          _parseNullableString(json['frontier_movement_summary']),
      methodsTags: _parseStringList(json['methods_tags']),
      datasetsTags: _parseStringList(json['datasets_tags']),
      noveltyScore: _parseDouble(json['novelty_score']),
      modelUsed: _parseNullableString(json['model_used']),
      errorMessage: _parseNullableString(json['error_message']),
      createdAt: _parseDateTime(json['created_at']) ?? now,
      updatedAt: _parseDateTime(json['updated_at']) ?? now,
      work: workRaw is Map<Object?, Object?>
          ? Work.fromJson(_parseMap(workRaw))
          : null,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'area_id': areaId,
        'work_id': workId,
        'status': status.value,
        'analysis_depth': analysisDepth.value,
        'main_findings_summary': mainFindingsSummary,
        'findings_structured': findingsStructured.toJson(),
        'frontier_movement_summary': frontierMovementSummary,
        'methods_tags': methodsTags,
        'datasets_tags': datasetsTags,
        'novelty_score': noveltyScore,
        'model_used': modelUsed,
        'error_message': errorMessage,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        if (work != null) 'works': work!.toJson(),
      };
}

class PaperRelation {
  const PaperRelation({
    required this.id,
    required this.areaId,
    required this.sourceWorkId,
    required this.targetWorkId,
    required this.relationType,
    this.similarityScore,
    required this.explanation,
    required this.createdAt,
    this.targetWork,
    this.sourceWork,
  });

  final String id;
  final String areaId;
  final String sourceWorkId;
  final String targetWorkId;
  final RelationType relationType;
  final double? similarityScore;
  final String explanation;
  final DateTime createdAt;
  final Work? targetWork;
  final Work? sourceWork;

  factory PaperRelation.fromJson(Map<String, dynamic> json) {
    final targetRaw = json['target_work'];
    final sourceRaw = json['source_work'];
    return PaperRelation(
      id: _parseString(json['id']),
      areaId: _parseString(json['area_id']),
      sourceWorkId: _parseString(json['source_work_id']),
      targetWorkId: _parseString(json['target_work_id']),
      relationType: RelationType.fromString(
        _parseNullableString(json['relation_type']),
      ),
      similarityScore: _parseDouble(json['similarity_score']),
      explanation: _parseString(json['explanation']),
      createdAt: _parseDateTime(json['created_at']) ?? DateTime.now().toUtc(),
      targetWork: targetRaw is Map<Object?, Object?>
          ? Work.fromJson(_parseMap(targetRaw))
          : null,
      sourceWork: sourceRaw is Map<Object?, Object?>
          ? Work.fromJson(_parseMap(sourceRaw))
          : null,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'area_id': areaId,
        'source_work_id': sourceWorkId,
        'target_work_id': targetWorkId,
        'relation_type': relationType.value,
        'similarity_score': similarityScore,
        'explanation': explanation,
        'created_at': createdAt.toUtc().toIso8601String(),
        if (targetWork != null) 'target_work': targetWork!.toJson(),
        if (sourceWork != null) 'source_work': sourceWork!.toJson(),
      };

  PaperRelation copyWith({Work? targetWork, Work? sourceWork}) {
    return PaperRelation(
      id: id,
      areaId: areaId,
      sourceWorkId: sourceWorkId,
      targetWorkId: targetWorkId,
      relationType: relationType,
      similarityScore: similarityScore,
      explanation: explanation,
      createdAt: createdAt,
      targetWork: targetWork ?? this.targetWork,
      sourceWork: sourceWork ?? this.sourceWork,
    );
  }
}

class BridgeRecipe {
  const BridgeRecipe({
    this.t1Chassis = '',
    this.t2Intrusion = '',
    this.droppedLeap = '',
  });

  final String t1Chassis;
  final String t2Intrusion;
  final String droppedLeap;

  bool get isNotEmpty =>
      t1Chassis.trim().isNotEmpty ||
      t2Intrusion.trim().isNotEmpty ||
      droppedLeap.trim().isNotEmpty;

  factory BridgeRecipe.fromJson(Map<String, dynamic> json) {
    return BridgeRecipe(
      t1Chassis: _parseString(json['t1_chassis']).trim(),
      t2Intrusion: _parseString(json['t2_intrusion']).trim(),
      droppedLeap: _parseString(json['dropped_leap']).trim(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        't1_chassis': t1Chassis,
        't2_intrusion': t2Intrusion,
        'dropped_leap': droppedLeap,
      };
}

class QuestionLineageEdge {
  const QuestionLineageEdge({
    required this.id,
    required this.areaId,
    required this.parentQuestionId,
    required this.childQuestionId,
    required this.relationType,
    this.rationale,
    required this.createdAt,
  });

  final String id;
  final String areaId;
  final String parentQuestionId;
  final String childQuestionId;
  final LineageRelationType relationType;
  final String? rationale;
  final DateTime createdAt;

  factory QuestionLineageEdge.fromJson(Map<String, dynamic> json) {
    return QuestionLineageEdge(
      id: _parseString(json['id']),
      areaId: _parseString(json['area_id']),
      parentQuestionId: _parseString(json['parent_question_id']),
      childQuestionId: _parseString(json['child_question_id']),
      relationType: LineageRelationType.fromString(
        _parseNullableString(json['relation_type']),
      ),
      rationale: _parseNullableString(json['rationale']),
      createdAt: _parseDateTime(json['created_at']) ?? DateTime.now().toUtc(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'area_id': areaId,
        'parent_question_id': parentQuestionId,
        'child_question_id': childQuestionId,
        'relation_type': relationType.value,
        'rationale': rationale,
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}

class QuestionEvidenceItem {
  const QuestionEvidenceItem({
    required this.id,
    required this.questionId,
    required this.areaId,
    required this.workId,
    required this.evidenceRole,
    this.polarity = EvidencePolarity.supporting,
    this.confidence = 0.8,
    required this.findingNote,
    required this.createdAt,
    required this.updatedAt,
    this.work,
    this.candidateDecidedAt,
    this.corpusTier,
  });

  final String id;
  final String questionId;
  final String areaId;
  final String workId;
  final EvidenceRole evidenceRole;
  final EvidencePolarity polarity;
  final double confidence;
  final String findingNote;
  final DateTime createdAt;
  final DateTime updatedAt;
  final Work? work;
  final DateTime? candidateDecidedAt;
  final CorpusTier? corpusTier;

  DateTime? get workPublishedAt => work?.publishedAt;

  factory QuestionEvidenceItem.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().toUtc();
    final workRaw = json['works'];
    final rawTier = _parseNullableString(json['corpus_tier']);
    CorpusTier? parsedTier;
    if (rawTier == 't1' || rawTier == 'core_anchor') {
      parsedTier = CorpusTier.coreAnchor;
    } else if (rawTier == 't2' || rawTier == 'peripheral_bridging') {
      parsedTier = CorpusTier.peripheralBridging;
    } else if (rawTier == 'nb' || rawTier == 'negative_boundary') {
      parsedTier = CorpusTier.negativeBoundary;
    }
    return QuestionEvidenceItem(
      id: _parseString(json['id']),
      questionId: _parseString(json['question_id']),
      areaId: _parseString(json['area_id']),
      workId: _parseString(json['work_id']),
      evidenceRole: EvidenceRole.fromString(
        _parseNullableString(json['evidence_role']),
      ),
      polarity: EvidencePolarity.fromString(
        _parseNullableString(json['polarity']),
      ),
      confidence: (_parseDouble(json['confidence']) ?? 0.8).clamp(0.0, 1.0),
      findingNote: _parseString(json['finding_note']),
      createdAt: _parseDateTime(json['created_at']) ?? now,
      updatedAt: _parseDateTime(json['updated_at']) ?? now,
      work: workRaw is Map<Object?, Object?>
          ? Work.fromJson(_parseMap(workRaw))
          : null,
      candidateDecidedAt: _parseDateTime(json['candidate_decided_at']),
      corpusTier: parsedTier,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'question_id': questionId,
        'area_id': areaId,
        'work_id': workId,
        'evidence_role': evidenceRole.value,
        'polarity': polarity.value,
        'confidence': confidence,
        'finding_note': findingNote,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        if (work != null) 'works': work!.toJson(),
        if (candidateDecidedAt != null)
          'candidate_decided_at': candidateDecidedAt!.toUtc().toIso8601String(),
        if (corpusTier != null)
          'corpus_tier': switch (corpusTier!) {
            CorpusTier.coreAnchor => 't1',
            CorpusTier.peripheralBridging => 't2',
            CorpusTier.negativeBoundary => 'nb',
          },
      };

  QuestionEvidenceItem copyWith({
    EvidenceRole? evidenceRole,
    EvidencePolarity? polarity,
    double? confidence,
    String? findingNote,
    DateTime? updatedAt,
    Work? work,
    DateTime? candidateDecidedAt,
    CorpusTier? corpusTier,
  }) {
    return QuestionEvidenceItem(
      id: id,
      questionId: questionId,
      areaId: areaId,
      workId: workId,
      evidenceRole: evidenceRole ?? this.evidenceRole,
      polarity: polarity ?? this.polarity,
      confidence: confidence ?? this.confidence,
      findingNote: findingNote ?? this.findingNote,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      work: work ?? this.work,
      candidateDecidedAt: candidateDecidedAt ?? this.candidateDecidedAt,
      corpusTier: corpusTier ?? this.corpusTier,
    );
  }
}

class ScientificQuestion {
  const ScientificQuestion({
    required this.id,
    required this.areaId,
    required this.questionText,
    this.shortTitle,
    this.rationale,
    this.status = QuestionStatus.open,
    this.momentumScore = 0,
    required this.createdAt,
    required this.updatedAt,
    this.archetype,
    this.tierProfile,
    this.impactScore,
    this.impactRationale,
    this.feasibilityScore,
    this.feasibilityRationale,
    this.unlockSummary,
    this.firstWedge,
    this.bridgeRecipe,
    this.isPinned = false,
    this.researcherNote,
    this.boundaryReason,
    this.isParetoNonDominated = false,
    this.evidence = const <QuestionEvidenceItem>[],
    this.parentEdges = const <QuestionLineageEdge>[],
    this.childEdges = const <QuestionLineageEdge>[],
    this.events = const <QuestionEvent>[],
  });

  final String id;
  final String areaId;
  final String questionText;
  final String? shortTitle;
  final String? rationale;
  final QuestionStatus status;
  final double momentumScore;
  final DateTime createdAt;
  final DateTime updatedAt;
  final QuestionArchetype? archetype;
  final QuestionTierProfile? tierProfile;
  final double? impactScore;
  final String? impactRationale;
  final double? feasibilityScore;
  final String? feasibilityRationale;
  final String? unlockSummary;
  final String? firstWedge;
  final BridgeRecipe? bridgeRecipe;
  final bool isPinned;
  final String? researcherNote;
  final String? boundaryReason;
  final bool isParetoNonDominated;
  final List<QuestionEvidenceItem> evidence;
  final List<QuestionLineageEdge> parentEdges;
  final List<QuestionLineageEdge> childEdges;
  final List<QuestionEvent> events;

  bool get isActiveFrontier => status.isActiveFrontier;
  bool get hasParetoCoordinates =>
      impactScore != null && feasibilityScore != null;

  String get displayTitle {
    final trimmed = shortTitle?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    return deriveBriefQuestionTitle(questionText);
  }

  bool get hasDistinctFullQuestion {
    final full = questionText.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (full.isEmpty) return false;
    final normFull = full
        .toLowerCase()
        .replaceFirst(RegExp(r'[?.!…]+$'), '')
        .trim();
    final normDisplay = displayTitle
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .toLowerCase()
        .replaceFirst(RegExp(r'[?.!…]+$'), '')
        .trim();
    return normDisplay != normFull;
  }

  /// Marks every active question with `(feasibilityScore, impactScore)` that is
  /// not strictly dominated by another active question on both axes.
  static List<ScientificQuestion> computeParetoHullFlags(
    List<ScientificQuestion> questions,
  ) {
    final candidates = <ScientificQuestion>[
      for (final q in questions)
        if (q.isActiveFrontier && q.hasParetoCoordinates) q,
    ];
    final nonDominatedIds = <String>{};
    for (final a in candidates) {
      var dominated = false;
      for (final b in candidates) {
        if (identical(a, b) || a.id == b.id) continue;
        final bFeas = b.feasibilityScore!;
        final aFeas = a.feasibilityScore!;
        final bImp = b.impactScore!;
        final aImp = a.impactScore!;
        if (bFeas >= aFeas &&
            bImp >= aImp &&
            (bFeas > aFeas || bImp > aImp)) {
          dominated = true;
          break;
        }
      }
      if (!dominated) {
        nonDominatedIds.add(a.id);
      }
    }
    return <ScientificQuestion>[
      for (final q in questions)
        q.copyWith(isParetoNonDominated: nonDominatedIds.contains(q.id)),
    ];
  }

  /// Extracts non-dominated active questions sorted by `feasibilityScore ASC`,
  /// then `impactScore DESC`, then `momentumScore DESC`.
  static List<ScientificQuestion> extractSortedParetoHull(
    List<ScientificQuestion> questions,
  ) {
    final flagged = computeParetoHullFlags(questions);
    final hull = flagged
        .where(
          (ScientificQuestion q) =>
              q.isActiveFrontier &&
              q.hasParetoCoordinates &&
              q.isParetoNonDominated,
        )
        .toList();
    hull.sort((ScientificQuestion a, ScientificQuestion b) {
      final byFeas = a.feasibilityScore!.compareTo(b.feasibilityScore!);
      if (byFeas != 0) return byFeas;
      final byImp = b.impactScore!.compareTo(a.impactScore!);
      if (byImp != 0) return byImp;
      return b.momentumScore.compareTo(a.momentumScore);
    });
    return hull;
  }

  factory ScientificQuestion.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().toUtc();
    final eventsRaw = json['question_events'];
    final events = <QuestionEvent>[];
    if (eventsRaw is List<Object?>) {
      for (final item in eventsRaw) {
        if (item is Map<Object?, Object?>) {
          events.add(QuestionEvent.fromJson(_parseMap(item)));
        }
      }
    }
    final evidenceRaw = json['question_evidence'];
    final evidence = <QuestionEvidenceItem>[];
    if (evidenceRaw is List<Object?>) {
      for (final item in evidenceRaw) {
        if (item is Map<Object?, Object?>) {
          evidence.add(QuestionEvidenceItem.fromJson(_parseMap(item)));
        }
      }
    }
    final rawBridge = json['bridge_recipe'];
    BridgeRecipe? bridgeRecipe;
    if (rawBridge is Map<Object?, Object?> && rawBridge.isNotEmpty) {
      final parsed = BridgeRecipe.fromJson(_parseMap(rawBridge));
      if (parsed.isNotEmpty) bridgeRecipe = parsed;
    }
    return ScientificQuestion(
      id: _parseString(json['id']),
      areaId: _parseString(json['area_id']),
      questionText: _parseString(json['question_text']),
      shortTitle: _parseNullableString(json['short_title']),
      rationale: _parseNullableString(json['rationale']),
      status: QuestionStatus.fromString(_parseNullableString(json['status'])),
      momentumScore: _parseDouble(json['momentum_score']) ?? 0,
      createdAt: _parseDateTime(json['created_at']) ?? now,
      updatedAt: _parseDateTime(json['updated_at']) ?? now,
      archetype: QuestionArchetype.tryFromString(
        _parseNullableString(json['archetype']),
      ),
      tierProfile: QuestionTierProfile.tryFromString(
        _parseNullableString(json['tier_profile']),
      ),
      impactScore: snapParetoHalfStep(_parseDouble(json['impact_score'])),
      impactRationale: _parseNullableString(json['impact_rationale']),
      feasibilityScore:
          snapParetoHalfStep(_parseDouble(json['feasibility_score'])),
      feasibilityRationale: _parseNullableString(json['feasibility_rationale']),
      unlockSummary: _parseNullableString(json['unlock_summary']),
      firstWedge: _parseNullableString(json['first_wedge']),
      bridgeRecipe: bridgeRecipe,
      isPinned: json['is_pinned'] is bool ? json['is_pinned'] as bool : false,
      researcherNote: _parseNullableString(json['researcher_note']),
      boundaryReason: _parseNullableString(json['boundary_reason']),
      isParetoNonDominated: json['is_pareto_non_dominated'] is bool
          ? json['is_pareto_non_dominated'] as bool
          : false,
      evidence: evidence,
      events: events,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'area_id': areaId,
        'question_text': questionText,
        if (shortTitle != null && shortTitle!.trim().isNotEmpty)
          'short_title': shortTitle!.trim(),
        'rationale': rationale,
        'status': status.value,
        'momentum_score': momentumScore,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        if (archetype != null) 'archetype': archetype!.value,
        if (tierProfile != null) 'tier_profile': tierProfile!.value,
        if (impactScore != null) 'impact_score': impactScore,
        if (impactRationale != null) 'impact_rationale': impactRationale,
        if (feasibilityScore != null) 'feasibility_score': feasibilityScore,
        if (feasibilityRationale != null)
          'feasibility_rationale': feasibilityRationale,
        if (unlockSummary != null) 'unlock_summary': unlockSummary,
        if (firstWedge != null) 'first_wedge': firstWedge,
        if (bridgeRecipe != null) 'bridge_recipe': bridgeRecipe!.toJson(),
        'is_pinned': isPinned,
        if (researcherNote != null) 'researcher_note': researcherNote,
        if (boundaryReason != null) 'boundary_reason': boundaryReason,
        if (evidence.isNotEmpty)
          'question_evidence':
              evidence.map((QuestionEvidenceItem e) => e.toJson()).toList(),
        if (events.isNotEmpty)
          'question_events':
              events.map((QuestionEvent e) => e.toJson()).toList(),
      };

  ScientificQuestion copyWith({
    String? questionText,
    String? shortTitle,
    bool clearShortTitle = false,
    String? rationale,
    QuestionStatus? status,
    double? momentumScore,
    DateTime? updatedAt,
    QuestionArchetype? archetype,
    QuestionTierProfile? tierProfile,
    double? impactScore,
    String? impactRationale,
    double? feasibilityScore,
    String? feasibilityRationale,
    String? unlockSummary,
    String? firstWedge,
    BridgeRecipe? bridgeRecipe,
    bool? isPinned,
    String? researcherNote,
    bool clearResearcherNote = false,
    String? boundaryReason,
    bool? isParetoNonDominated,
    List<QuestionEvidenceItem>? evidence,
    List<QuestionLineageEdge>? parentEdges,
    List<QuestionLineageEdge>? childEdges,
    List<QuestionEvent>? events,
  }) {
    return ScientificQuestion(
      id: id,
      areaId: areaId,
      questionText: questionText ?? this.questionText,
      shortTitle: clearShortTitle ? null : (shortTitle ?? this.shortTitle),
      rationale: rationale ?? this.rationale,
      status: status ?? this.status,
      momentumScore: momentumScore ?? this.momentumScore,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      archetype: archetype ?? this.archetype,
      tierProfile: tierProfile ?? this.tierProfile,
      impactScore: impactScore ?? this.impactScore,
      impactRationale: impactRationale ?? this.impactRationale,
      feasibilityScore: feasibilityScore ?? this.feasibilityScore,
      feasibilityRationale: feasibilityRationale ?? this.feasibilityRationale,
      unlockSummary: unlockSummary ?? this.unlockSummary,
      firstWedge: firstWedge ?? this.firstWedge,
      bridgeRecipe: bridgeRecipe ?? this.bridgeRecipe,
      isPinned: isPinned ?? this.isPinned,
      researcherNote:
          clearResearcherNote ? null : (researcherNote ?? this.researcherNote),
      boundaryReason: boundaryReason ?? this.boundaryReason,
      isParetoNonDominated: isParetoNonDominated ?? this.isParetoNonDominated,
      evidence: evidence ?? this.evidence,
      parentEdges: parentEdges ?? this.parentEdges,
      childEdges: childEdges ?? this.childEdges,
      events: events ?? this.events,
    );
  }
}

class QuestionEvent {
  const QuestionEvent({
    required this.id,
    required this.questionId,
    required this.areaId,
    this.workId,
    required this.eventType,
    required this.summary,
    this.previousText,
    this.newText,
    required this.createdAt,
  });

  final String id;
  final String questionId;
  final String areaId;
  final String? workId;
  final QuestionEventType eventType;
  final String summary;
  final String? previousText;
  final String? newText;
  final DateTime createdAt;

  factory QuestionEvent.fromJson(Map<String, dynamic> json) {
    return QuestionEvent(
      id: _parseString(json['id']),
      questionId: _parseString(json['question_id']),
      areaId: _parseString(json['area_id']),
      workId: _parseNullableString(json['work_id']),
      eventType: QuestionEventType.fromString(
        _parseNullableString(json['event_type']),
      ),
      summary: _parseString(json['summary']),
      previousText: _parseNullableString(json['previous_text']),
      newText: _parseNullableString(json['new_text']),
      createdAt: _parseDateTime(json['created_at']) ?? DateTime.now().toUtc(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'question_id': questionId,
        'area_id': areaId,
        'work_id': workId,
        'event_type': eventType.value,
        'summary': summary,
        'previous_text': previousText,
        'new_text': newText,
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}

/// Combined view model for the Included Papers list and Paper Detail screen.
class IncludedPaperItem {
  const IncludedPaperItem({
    required this.candidate,
    this.analysis,
  });

  final AreaCandidate candidate;
  final PaperAnalysis? analysis;

  Work? get work => candidate.work ?? analysis?.work;
  String get workId => candidate.workId;
  String get areaId => candidate.areaId;
  int get priority => candidate.priority;
  bool get isPriority1 => candidate.isPriority1;
  CorpusTier get corpusTier =>
      isPriority1 ? CorpusTier.coreAnchor : CorpusTier.peripheralBridging;
  AnalysisStatus get analysisStatus =>
      analysis?.status ?? AnalysisStatus.queued;
  AnalysisDepth get analysisDepth =>
      analysis?.analysisDepth ?? AnalysisDepth.abstractOnly;
  bool get hasStoredFulltext {
    final w = work;
    if (w == null) return false;
    return w.fulltextSource != FulltextSource.none ||
        (w.fulltextStoragePath?.trim().isNotEmpty ?? false);
  }

  FulltextMetadataMatch? get fulltextMatch => work?.fulltextMatch;
  bool get hasFulltextMismatch => work?.hasFulltextMismatch ?? false;
  String? get fulltextMismatchReason => work?.fulltextMismatchReason;
}

class AreaExtractionQuestion {
  const AreaExtractionQuestion({
    required this.id,
    required this.areaId,
    required this.key,
    required this.label,
    required this.questionText,
    this.isDefault = false,
    this.displayOrder = 10,
    this.isActive = true,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String areaId;
  final String key;
  final String label;
  final String questionText;
  final bool isDefault;
  final int displayOrder;
  final bool isActive;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory AreaExtractionQuestion.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().toUtc();
    return AreaExtractionQuestion(
      id: _parseString(json['id']),
      areaId: _parseString(json['area_id']),
      key: _parseString(json['key']),
      label: _parseString(json['label']),
      questionText: _parseString(json['question_text']),
      isDefault:
          json['is_default'] is bool ? json['is_default'] as bool : false,
      displayOrder: _parseInt(json['display_order'], 10),
      isActive: json['is_active'] is bool ? json['is_active'] as bool : true,
      createdAt: _parseDateTime(json['created_at']) ?? now,
      updatedAt: _parseDateTime(json['updated_at']) ?? now,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'area_id': areaId,
        'key': key,
        'label': label,
        'question_text': questionText,
        'is_default': isDefault,
        'display_order': displayOrder,
        'is_active': isActive,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };
}

class PaperQuestionAnswer {
  const PaperQuestionAnswer({
    required this.id,
    required this.areaId,
    required this.workId,
    required this.questionId,
    required this.answerText,
    this.confidence = 'medium',
    this.evidenceQuote,
    required this.updatedAt,
  });

  final String id;
  final String areaId;
  final String workId;
  final String questionId;
  final String answerText;
  final String confidence;
  final String? evidenceQuote;
  final DateTime updatedAt;

  factory PaperQuestionAnswer.fromJson(Map<String, dynamic> json) {
    return PaperQuestionAnswer(
      id: _parseString(json['id']),
      areaId: _parseString(json['area_id']),
      workId: _parseString(json['work_id']),
      questionId: _parseString(json['question_id']),
      answerText: _parseString(json['answer_text']),
      confidence: _parseString(json['confidence'], 'medium'),
      evidenceQuote: _parseNullableString(json['evidence_quote']),
      updatedAt: _parseDateTime(json['updated_at']) ?? DateTime.now().toUtc(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'area_id': areaId,
        'work_id': workId,
        'question_id': questionId,
        'answer_text': answerText,
        'confidence': confidence,
        'evidence_quote': evidenceQuote,
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };
}

class AreaSynthesisQuestion {
  const AreaSynthesisQuestion({
    required this.id,
    required this.areaId,
    required this.key,
    required this.questionText,
    this.isDefault = false,
    this.displayOrder = 10,
    this.isActive = true,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String areaId;
  final String key;
  final String questionText;
  final bool isDefault;
  final int displayOrder;
  final bool isActive;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory AreaSynthesisQuestion.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().toUtc();
    return AreaSynthesisQuestion(
      id: _parseString(json['id']),
      areaId: _parseString(json['area_id']),
      key: _parseString(json['key']),
      questionText: _parseString(json['question_text']),
      isDefault:
          json['is_default'] is bool ? json['is_default'] as bool : false,
      displayOrder: _parseInt(json['display_order'], 10),
      isActive: json['is_active'] is bool ? json['is_active'] as bool : true,
      createdAt: _parseDateTime(json['created_at']) ?? now,
      updatedAt: _parseDateTime(json['updated_at']) ?? now,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'area_id': areaId,
        'key': key,
        'question_text': questionText,
        'is_default': isDefault,
        'display_order': displayOrder,
        'is_active': isActive,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };
}

class AreaSynthesisAnswer {
  const AreaSynthesisAnswer({
    required this.id,
    required this.areaId,
    required this.questionId,
    required this.answerMarkdown,
    this.citedWorkIds = const <String>[],
    this.seedCount = 0,
    this.priority2Count = 0,
    this.modelUsed,
    required this.generatedAt,
  });

  final String id;
  final String areaId;
  final String questionId;
  final String answerMarkdown;
  final List<String> citedWorkIds;
  final int seedCount;
  final int priority2Count;
  final String? modelUsed;
  final DateTime generatedAt;

  factory AreaSynthesisAnswer.fromJson(Map<String, dynamic> json) {
    return AreaSynthesisAnswer(
      id: _parseString(json['id']),
      areaId: _parseString(json['area_id']),
      questionId: _parseString(json['question_id']),
      answerMarkdown: _parseString(json['answer_markdown']),
      citedWorkIds: _parseStringList(json['cited_work_ids']),
      seedCount: _parseInt(json['seed_count']),
      priority2Count: _parseInt(json['priority2_count']),
      modelUsed: _parseNullableString(json['model_used']),
      generatedAt:
          _parseDateTime(json['generated_at']) ?? DateTime.now().toUtc(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'area_id': areaId,
        'question_id': questionId,
        'answer_markdown': answerMarkdown,
        'cited_work_ids': citedWorkIds,
        'seed_count': seedCount,
        'priority2_count': priority2Count,
        'model_used': modelUsed,
        'generated_at': generatedAt.toUtc().toIso8601String(),
      };
}

class AreaChatSession {
  const AreaChatSession({
    required this.id,
    required this.areaId,
    required this.userId,
    required this.title,
    this.scope = 'all_included',
    this.chatKind = 'insights',
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String areaId;
  final String userId;
  final String title;
  final String scope;
  final String chatKind;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory AreaChatSession.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().toUtc();
    return AreaChatSession(
      id: _parseString(json['id']),
      areaId: _parseString(json['area_id']),
      userId: _parseString(json['user_id']),
      title: _parseString(json['title'], 'New conversation'),
      scope: _parseString(json['scope'], 'all_included'),
      chatKind: _parseString(json['chat_kind'], 'insights'),
      createdAt: _parseDateTime(json['created_at']) ?? now,
      updatedAt: _parseDateTime(json['updated_at']) ?? now,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'area_id': areaId,
        'user_id': userId,
        'title': title,
        'scope': scope,
        'chat_kind': chatKind,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };
}

const String kDefaultChalmersProxyPrefix =
    'https://proxy.lib.chalmers.se/login?url=';
const String kDefaultInstitutionLabel = 'Chalmers';

class InstitutionalAccessSettings {
  const InstitutionalAccessSettings({
    this.enabled = true,
    this.institutionLabel = kDefaultInstitutionLabel,
    this.proxyPrefix = kDefaultChalmersProxyPrefix,
    this.unpaywallEmail = '',
  });

  final bool enabled;
  final String institutionLabel;
  final String proxyPrefix;
  final String unpaywallEmail;

  factory InstitutionalAccessSettings.fromJson(Map<String, dynamic> json) {
    final rawLabel = _parseString(json['institution_label']).trim();
    final rawPrefix = _parseString(json['proxy_prefix']).trim();
    final rawEmail = _parseString(json['unpaywall_email']).trim();
    return InstitutionalAccessSettings(
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      institutionLabel:
          rawLabel.isNotEmpty ? rawLabel : kDefaultInstitutionLabel,
      proxyPrefix:
          rawPrefix.isNotEmpty ? rawPrefix : kDefaultChalmersProxyPrefix,
      unpaywallEmail: rawEmail,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'enabled': enabled,
        'institution_label': institutionLabel,
        'proxy_prefix': proxyPrefix,
        'unpaywall_email': unpaywallEmail,
      };

  InstitutionalAccessSettings copyWith({
    bool? enabled,
    String? institutionLabel,
    String? proxyPrefix,
    String? unpaywallEmail,
  }) {
    return InstitutionalAccessSettings(
      enabled: enabled ?? this.enabled,
      institutionLabel: institutionLabel ?? this.institutionLabel,
      proxyPrefix: proxyPrefix ?? this.proxyPrefix,
      unpaywallEmail: unpaywallEmail ?? this.unpaywallEmail,
    );
  }

  String get openButtonLabel {
    final clean = institutionLabel.trim();
    return clean.isNotEmpty ? 'Open via $clean' : 'Open via Library';
  }

  Uri? proxyUriForWork(Work? work) {
    if (!enabled || work == null) return null;
    final prefix = proxyPrefix.trim();
    if (prefix.isEmpty) return null;

    final proxyHost = Uri.tryParse(prefix)?.host.toLowerCase() ?? '';
    String? target;

    final rawDoi = work.doi?.trim() ?? '';
    if (rawDoi.isNotEmpty) {
      final cleanDoi = rawDoi
          .replaceFirst(
            RegExp(r'^https?://(?:dx\.)?doi\.org/', caseSensitive: false),
            '',
          )
          .trim();
      if (cleanDoi.isNotEmpty) {
        final lowerDoi = cleanDoi.toLowerCase();
        if (lowerDoi.startsWith('10.1101/') ||
            lowerDoi.startsWith('10.64898/') ||
            lowerDoi.startsWith('10.48550/')) {
          return null;
        }
        target = 'https://doi.org/$cleanDoi';
      }
    }

    if (target == null) {
      final primary = work.primaryUrl;
      if (primary == null) return null;
      final host = primary.host.toLowerCase();
      if (host == 'arxiv.org' ||
          host.endsWith('.arxiv.org') ||
          host == 'biorxiv.org' ||
          host.endsWith('.biorxiv.org') ||
          host == 'medrxiv.org' ||
          host.endsWith('.medrxiv.org')) {
        return null;
      }
      if (proxyHost.isNotEmpty &&
          (host == proxyHost ||
              host.endsWith('.$proxyHost') ||
              primary.toString().toLowerCase().contains(proxyHost))) {
        return null;
      }
      target = primary.toString();
    }

    final composed = prefix.contains('url=')
        ? '$prefix${Uri.encodeComponent(target)}'
        : '$prefix$target';
    return Uri.tryParse(composed);
  }

  @override
  bool operator ==(Object other) {
    return other is InstitutionalAccessSettings &&
        other.enabled == enabled &&
        other.institutionLabel == institutionLabel &&
        other.proxyPrefix == proxyPrefix &&
        other.unpaywallEmail == unpaywallEmail;
  }

  @override
  int get hashCode =>
      Object.hash(enabled, institutionLabel, proxyPrefix, unpaywallEmail);
}

class UserLlmSettings {
  const UserLlmSettings({
    required this.userId,
    this.models = const <String, String>{},
    this.prompts = const <String, String>{},
    this.thinkingLevels = const <String, String>{},
    this.institutional = const InstitutionalAccessSettings(),
    this.updatedAt,
  });

  final String userId;
  final Map<String, String> models;
  final Map<String, String> prompts;
  final Map<String, String> thinkingLevels;
  final InstitutionalAccessSettings institutional;
  final DateTime? updatedAt;

  factory UserLlmSettings.empty([String userId = '']) {
    return UserLlmSettings(userId: userId);
  }

  factory UserLlmSettings.fromJson(Map<String, dynamic> json) {
    final rawInstitutional = json['institutional'];
    return UserLlmSettings(
      userId: _parseString(json['user_id']),
      models: _parseStringMap(json['models']),
      prompts: _parseStringMap(json['prompts']),
      thinkingLevels: _parseStringMap(json['thinking_levels']),
      institutional: rawInstitutional is Map<Object?, Object?>
          ? InstitutionalAccessSettings.fromJson(_parseMap(rawInstitutional))
          : const InstitutionalAccessSettings(),
      updatedAt: _parseDateTime(json['updated_at']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'user_id': userId,
        'models': models,
        'prompts': prompts,
        'thinking_levels': thinkingLevels,
        'institutional': institutional.toJson(),
        'updated_at': updatedAt?.toUtc().toIso8601String(),
      };

  String modelForSlot(
    String slotKey, {
    String fallback = 'gemini-3.5-flash-lite',
  }) {
    final override = models[slotKey]?.trim();
    if (override != null && override.isNotEmpty) {
      return override;
    }
    return fallback;
  }

  String thinkingLevelForSlot(
    String slotKey, {
    String fallback = 'xhigh',
  }) {
    final override = thinkingLevels[slotKey]?.trim().toLowerCase();
    if (override != null && override.isNotEmpty) {
      return override;
    }
    return fallback;
  }

  String? customPromptFor(String promptKey) {
    final raw = prompts[promptKey]?.trim();
    if (raw == null || raw.isEmpty) return null;
    return raw;
  }

  UserLlmSettings copyWith({
    Map<String, String>? models,
    Map<String, String>? prompts,
    Map<String, String>? thinkingLevels,
    InstitutionalAccessSettings? institutional,
    DateTime? updatedAt,
  }) {
    return UserLlmSettings(
      userId: userId,
      models: models ?? this.models,
      prompts: prompts ?? this.prompts,
      thinkingLevels: thinkingLevels ?? this.thinkingLevels,
      institutional: institutional ?? this.institutional,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

class AreaChatMessage {
  const AreaChatMessage({
    required this.id,
    required this.sessionId,
    required this.areaId,
    required this.role,
    required this.content,
    this.citedWorkIds = const <String>[],
    this.modelUsed,
    required this.createdAt,
  });

  final String id;
  final String sessionId;
  final String areaId;
  final String role;
  final String content;
  final List<String> citedWorkIds;
  final String? modelUsed;
  final DateTime createdAt;

  factory AreaChatMessage.fromJson(Map<String, dynamic> json) {
    return AreaChatMessage(
      id: _parseString(json['id']),
      sessionId: _parseString(json['session_id']),
      areaId: _parseString(json['area_id']),
      role: _parseString(json['role'], 'assistant'),
      content: _parseString(json['content']),
      citedWorkIds: _parseStringList(json['cited_work_ids']),
      modelUsed: _parseNullableString(json['model_used']),
      createdAt: _parseDateTime(json['created_at']) ?? DateTime.now().toUtc(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'session_id': sessionId,
        'area_id': areaId,
        'role': role,
        'content': content,
        'cited_work_ids': citedWorkIds,
        'model_used': modelUsed,
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}
