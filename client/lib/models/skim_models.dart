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
  archived('archived', 'Archived');

  const QuestionStatus(this.value, this.label);
  final String value;
  final String label;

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
  merged('merged', 'Merged'),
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

class ScientificArea {
  const ScientificArea({
    required this.id,
    required this.userId,
    required this.name,
    required this.description,
    this.queryConfig = const <String, dynamic>{},
    this.scanEnabled = true,
    this.lastScannedAt,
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
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };

  ScientificArea copyWith({
    String? name,
    String? description,
    Map<String, dynamic>? queryConfig,
    bool? scanEnabled,
    DateTime? lastScannedAt,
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
  final List<String> discoveryChannels;
  final double? relevanceScore;
  final String? matchRationale;
  final String? tldr;
  final CandidateDecision decision;
  final String? excludeReason;
  final DateTime? decidedAt;
  final DateTime discoveredAt;
  final Work? work;

  factory AreaCandidate.fromJson(Map<String, dynamic> json) {
    final workRaw = json['works'];
    return AreaCandidate(
      id: _parseString(json['id']),
      areaId: _parseString(json['area_id']),
      workId: _parseString(json['work_id']),
      scanRunId: _parseNullableString(json['scan_run_id']),
      isSeed: json['is_seed'] is bool ? json['is_seed'] as bool : false,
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
    CandidateDecision? decision,
    String? excludeReason,
    bool clearExcludeReason = false,
    DateTime? decidedAt,
    bool clearDecidedAt = false,
    Work? work,
  }) {
    return AreaCandidate(
      id: id,
      areaId: areaId,
      workId: workId,
      scanRunId: scanRunId,
      isSeed: isSeed,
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

class ScientificQuestion {
  const ScientificQuestion({
    required this.id,
    required this.areaId,
    required this.questionText,
    this.rationale,
    this.status = QuestionStatus.open,
    this.momentumScore = 0,
    required this.createdAt,
    required this.updatedAt,
    this.events = const <QuestionEvent>[],
  });

  final String id;
  final String areaId;
  final String questionText;
  final String? rationale;
  final QuestionStatus status;
  final double momentumScore;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<QuestionEvent> events;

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
    return ScientificQuestion(
      id: _parseString(json['id']),
      areaId: _parseString(json['area_id']),
      questionText: _parseString(json['question_text']),
      rationale: _parseNullableString(json['rationale']),
      status: QuestionStatus.fromString(_parseNullableString(json['status'])),
      momentumScore: _parseDouble(json['momentum_score']) ?? 0,
      createdAt: _parseDateTime(json['created_at']) ?? now,
      updatedAt: _parseDateTime(json['updated_at']) ?? now,
      events: events,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'area_id': areaId,
        'question_text': questionText,
        'rationale': rationale,
        'status': status.value,
        'momentum_score': momentumScore,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        if (events.isNotEmpty)
          'question_events':
              events.map((QuestionEvent e) => e.toJson()).toList(),
      };

  ScientificQuestion copyWith({List<QuestionEvent>? events}) {
    return ScientificQuestion(
      id: id,
      areaId: areaId,
      questionText: questionText,
      rationale: rationale,
      status: status,
      momentumScore: momentumScore,
      createdAt: createdAt,
      updatedAt: updatedAt,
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
  AnalysisStatus get analysisStatus =>
      analysis?.status ?? AnalysisStatus.queued;
  AnalysisDepth get analysisDepth =>
      analysis?.analysisDepth ?? AnalysisDepth.abstractOnly;
}
