import 'dart:convert';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/supabase_config.dart';
import '../models/skim_models.dart';
import '../utils/fulltext_metadata_verifier.dart';

/// Column projections that omit 768-dim pgvector blobs to keep client payloads small.
const String _areaColumns =
    'id, user_id, name, description, query_config, scan_enabled, '
    'last_scanned_at, last_synthesized_at, created_at, updated_at';

const String _areaColumnsV1 =
    'id, user_id, name, description, query_config, scan_enabled, '
    'last_scanned_at, created_at, updated_at';

const String _workColumns =
    'id, doi, arxiv_id, pmid, openalex_id, s2_paper_id, title_fingerprint, '
    'title, abstract, authors, venue, published_at, oa_url, fulltext_source, '
    'fulltext_storage_path, metadata, created_at, updated_at';

const String _questionColumns =
    'id, area_id, question_text, short_title, rationale, status, momentum_score, '
    'archetype, tier_profile, impact_score, impact_rationale, '
    'feasibility_score, feasibility_rationale, unlock_summary, first_wedge, '
    'bridge_recipe, is_pinned, researcher_note, boundary_reason, '
    'created_at, updated_at';

const String _questionColumnsV2Compat =
    'id, area_id, question_text, rationale, status, momentum_score, '
    'archetype, tier_profile, impact_score, impact_rationale, '
    'feasibility_score, feasibility_rationale, unlock_summary, first_wedge, '
    'bridge_recipe, is_pinned, researcher_note, boundary_reason, '
    'created_at, updated_at';

const String _questionColumnsV1 =
    'id, area_id, question_text, rationale, status, momentum_score, '
    'created_at, updated_at';

class SkimRepository {
  SkimRepository(this._client);

  final SupabaseClient _client;

  User? get currentUser => _client.auth.currentUser;

  Stream<AuthState> get authStateChanges => _client.auth.onAuthStateChange;

  Future<AuthResponse> signInWithPassword({
    required String email,
    required String password,
  }) {
    return _client.auth.signInWithPassword(
      email: email.trim(),
      password: password,
    );
  }

  Future<AuthResponse> signUp({
    required String email,
    required String password,
  }) {
    return _client.auth.signUp(
      email: email.trim(),
      password: password,
    );
  }

  Future<void> signOut() => _client.auth.signOut();

  bool _isMissingSchemaError(Object error) {
    if (error is PostgrestException) {
      final code = error.code ?? '';
      if (code == '42703' ||
          code == '42P01' ||
          code == 'PGRST204' ||
          code == 'PGRST205') {
        return true;
      }
      final msg = error.message.toLowerCase();
      return msg.contains('does not exist') || msg.contains('could not find');
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('42703') ||
        msg.contains('42p01') ||
        msg.contains('pgrst204') ||
        msg.contains('pgrst205');
  }

  // --- Scientific Areas ---

  Future<List<ScientificArea>> listAreas() async {
    try {
      final rows = await _client
          .from('scientific_areas')
          .select(_areaColumns)
          .order('created_at', ascending: true);
      return rows.map(ScientificArea.fromJson).toList();
    } catch (e) {
      if (!_isMissingSchemaError(e)) rethrow;
      final rows = await _client
          .from('scientific_areas')
          .select(_areaColumnsV1)
          .order('created_at', ascending: true);
      return rows.map(ScientificArea.fromJson).toList();
    }
  }

  Future<ScientificArea> createArea({
    required String name,
    required String description,
    required Map<String, dynamic> queryConfig,
    bool scanEnabled = true,
  }) async {
    final user = currentUser;
    if (user == null) {
      throw const AuthException('You must be signed in to create an area.');
    }
    final payload = <String, dynamic>{
      'user_id': user.id,
      'name': name.trim(),
      'description': description.trim(),
      'query_config': queryConfig,
      'scan_enabled': scanEnabled,
    };
    try {
      final row = await _client
          .from('scientific_areas')
          .insert(payload)
          .select(_areaColumns)
          .single();
      return ScientificArea.fromJson(row);
    } catch (e) {
      if (!_isMissingSchemaError(e)) rethrow;
      final row = await _client
          .from('scientific_areas')
          .insert(payload)
          .select(_areaColumnsV1)
          .single();
      return ScientificArea.fromJson(row);
    }
  }

  Future<ScientificArea> updateArea({
    required String areaId,
    required String name,
    required String description,
    required Map<String, dynamic> queryConfig,
    required bool scanEnabled,
  }) async {
    final payload = <String, dynamic>{
      'name': name.trim(),
      'description': description.trim(),
      'query_config': queryConfig,
      'scan_enabled': scanEnabled,
    };
    try {
      final row = await _client
          .from('scientific_areas')
          .update(payload)
          .eq('id', areaId)
          .select(_areaColumns)
          .single();
      return ScientificArea.fromJson(row);
    } catch (e) {
      if (!_isMissingSchemaError(e)) rethrow;
      final row = await _client
          .from('scientific_areas')
          .update(payload)
          .eq('id', areaId)
          .select(_areaColumnsV1)
          .single();
      return ScientificArea.fromJson(row);
    }
  }

  Future<ScientificArea> updateAreaFrontierConfig({
    required ScientificArea area,
    QuestionHorizon? horizon,
    List<String>? frontierConstraints,
  }) async {
    final nextConfig = Map<String, dynamic>.from(area.queryConfig);
    if (horizon != null) {
      nextConfig['question_horizon'] = horizon.value;
    }
    if (frontierConstraints != null) {
      final cleaned = frontierConstraints
          .map((String s) => s.trim())
          .where((String s) => s.isNotEmpty)
          .toList();
      if (cleaned.isEmpty) {
        nextConfig.remove('frontier_constraints');
      } else {
        nextConfig['frontier_constraints'] = cleaned;
      }
    }
    return updateArea(
      areaId: area.id,
      name: area.name,
      description: area.description,
      queryConfig: nextConfig,
      scanEnabled: area.scanEnabled,
    );
  }

  Future<void> toggleAreaScanEnabled({
    required String areaId,
    required bool scanEnabled,
  }) async {
    await _client
        .from('scientific_areas')
        .update(<String, dynamic>{'scan_enabled': scanEnabled})
        .eq('id', areaId);
  }

  Future<void> deleteArea(String areaId) async {
    await _client.from('scientific_areas').delete().eq('id', areaId);
  }

  Future<AreaRefinementSuggestion> requestAreaRefinement({
    required String areaId,
    String? model,
    String? userGuidance,
  }) async {
    final trimmedModel = model?.trim();
    final trimmedGuidance = userGuidance?.trim();
    final body = <String, dynamic>{
      'area_id': areaId,
      if (trimmedModel != null && trimmedModel.isNotEmpty)
        'model': trimmedModel,
      if (trimmedGuidance != null && trimmedGuidance.isNotEmpty)
        'user_guidance': trimmedGuidance,
    };

    final response = await _client.functions.invoke(
      'suggest-area-refinement',
      body: body,
    );

    final data = _decodeJsonMap(response.data);
    if (response.status >= 400 || data['ok'] == false) {
      final err = data['error']?.toString() ?? 'HTTP ${response.status}';
      throw Exception(err);
    }

    final suggestionMap = _decodeJsonMap(data['suggestion']);
    if (suggestionMap.isEmpty) {
      throw Exception(
        'suggest-area-refinement returned an empty suggestion.',
      );
    }

    return AreaRefinementSuggestion.fromJson(suggestionMap);
  }

  Future<ScientificArea> applyAreaSuggestion({
    required ScientificArea area,
    String? acceptedDescription,
    List<String>? acceptedKeywords,
    List<String>? acceptedSearchQueries,
    List<String>? acceptedExcludeTerms,
    List<String>? acceptedArxivCategories,
    List<String>? acceptedBiorxivCategories,
  }) async {
    final nextConfig = Map<String, dynamic>.from(area.queryConfig);
    final fp = area.pendingSuggestions?.fingerprint?.trim();

    if (acceptedKeywords != null) {
      nextConfig['keywords'] = acceptedKeywords;
    }
    if (acceptedSearchQueries != null) {
      if (acceptedSearchQueries.isEmpty) {
        nextConfig.remove('search_queries');
      } else {
        nextConfig['search_queries'] = acceptedSearchQueries;
      }
    }
    if (acceptedExcludeTerms != null) {
      nextConfig['exclude_terms'] = acceptedExcludeTerms;
    }
    if (acceptedArxivCategories != null) {
      if (acceptedArxivCategories.isEmpty) {
        nextConfig.remove('arxiv_categories');
      } else {
        nextConfig['arxiv_categories'] = acceptedArxivCategories;
      }
    }
    if (acceptedBiorxivCategories != null) {
      if (acceptedBiorxivCategories.isEmpty) {
        nextConfig.remove('biorxiv_categories');
      } else {
        nextConfig['biorxiv_categories'] = acceptedBiorxivCategories;
      }
    }

    nextConfig.remove('pending_suggestions');
    if (fp != null && fp.isNotEmpty) {
      nextConfig['last_suggestion_fingerprint'] = fp;
    }

    final nextDescription =
        (acceptedDescription != null && acceptedDescription.trim().isNotEmpty)
            ? acceptedDescription.trim()
            : area.description;

    return updateArea(
      areaId: area.id,
      name: area.name,
      description: nextDescription,
      queryConfig: nextConfig,
      scanEnabled: area.scanEnabled,
    );
  }

  Future<ScientificArea> dismissAreaSuggestion({
    required ScientificArea area,
  }) async {
    final nextConfig = Map<String, dynamic>.from(area.queryConfig);
    final fp = area.pendingSuggestions?.fingerprint?.trim();

    nextConfig.remove('pending_suggestions');
    if (fp != null && fp.isNotEmpty) {
      nextConfig['last_suggestion_fingerprint'] = fp;
    }

    return updateArea(
      areaId: area.id,
      name: area.name,
      description: area.description,
      queryConfig: nextConfig,
      scanEnabled: area.scanEnabled,
    );
  }

  Future<List<AreaScanRun>> listScanRuns(String areaId, {int limit = 5}) async {
    final rows = await _client
        .from('area_scan_runs')
        .select()
        .eq('area_id', areaId)
        .order('started_at', ascending: false)
        .limit(limit);
    return rows.map(AreaScanRun.fromJson).toList();
  }

  /// Fetches recent completed scan runs across all accessible areas.
  Future<List<AreaScanRun>> listRecentCompletedScanRuns({
    int limit = 30,
  }) async {
    final rows = await _client
        .from('area_scan_runs')
        .select()
        .eq('status', ScanRunStatus.completed.value)
        .order('finished_at', ascending: false, nullsFirst: false)
        .order('started_at', ascending: false)
        .limit(limit);
    return rows.map(AreaScanRun.fromJson).toList();
  }

  /// Fetches pending triage candidate counts aggregated by `area_id`.
  Future<Map<String, int>> fetchPendingCandidateCountsByArea() async {
    final rows = await _client
        .from('area_candidates')
        .select('area_id')
        .eq('decision', CandidateDecision.pending.value);
    final counts = <String, int>{};
    for (final row in rows) {
      final areaId = row['area_id']?.toString().trim() ?? '';
      if (areaId.isEmpty) continue;
      counts[areaId] = (counts[areaId] ?? 0) + 1;
    }
    return counts;
  }

  Future<String> addSeedPaper({
    required String areaId,
    String? doi,
    String? arxivId,
    String? title,
  }) async {
    final trimmedDoi = doi?.trim();
    final trimmedArxivId = arxivId?.trim();
    final trimmedTitle = title?.trim();
    final result = await _client.rpc<Object?>(
      'add_seed_paper',
      params: <String, dynamic>{
        'p_area_id': areaId,
        'p_doi':
            (trimmedDoi != null && trimmedDoi.isNotEmpty) ? trimmedDoi : null,
        'p_arxiv_id': (trimmedArxivId != null && trimmedArxivId.isNotEmpty)
            ? trimmedArxivId
            : null,
        'p_title': (trimmedTitle != null && trimmedTitle.isNotEmpty)
            ? trimmedTitle
            : null,
      },
    );
    return result.toString();
  }

  Future<List<AreaCandidate>> listSeedPapers(String areaId) async {
    final rows = await _client
        .from('area_candidates')
        .select('*, works($_workColumns)')
        .eq('area_id', areaId)
        .eq('is_seed', true)
        .order('discovered_at', ascending: false);
    return rows.map(AreaCandidate.fromJson).toList();
  }

  /// Lists manually excluded works (Negative Boundaries), excluding automatic
  /// low-match auto-declines while preserving rows where `exclude_reason` is null.
  Future<List<AreaCandidate>> listExcludedPapers(String areaId) async {
    final rows = await _client
        .from('area_candidates')
        .select('*, works($_workColumns)')
        .eq('area_id', areaId)
        .eq('decision', CandidateDecision.excluded.value)
        .or('exclude_reason.is.null,exclude_reason.neq.auto_declined_low_match')
        .order('decided_at', ascending: false, nullsFirst: false)
        .order('discovered_at', ascending: false);
    return rows
        .map(AreaCandidate.fromJson)
        .where(
          (AreaCandidate c) => c.excludeReason != 'auto_declined_low_match',
        )
        .toList();
  }

  // --- Candidates & Triage ---

  Future<List<AreaCandidate>> listTriageCandidates(String areaId) async {
    final rows = await _client
        .from('area_candidates')
        .select('*, works($_workColumns)')
        .eq('area_id', areaId)
        .eq('decision', CandidateDecision.pending.value)
        .order('relevance_score', ascending: false, nullsFirst: false)
        .order('discovered_at', ascending: false);
    return rows.map(AreaCandidate.fromJson).toList();
  }

  Future<AreaCandidate> updateCandidateDecision({
    required String candidateId,
    required CandidateDecision decision,
    String? excludeReason,
    int? priority,
  }) async {
    final isPending = decision == CandidateDecision.pending;
    final payload = <String, dynamic>{
      'decision': decision.value,
      'exclude_reason':
          decision == CandidateDecision.excluded ? excludeReason : null,
      'decided_at': isPending ? null : DateTime.now().toUtc().toIso8601String(),
      if (priority != null) 'priority': priority,
      if (priority != null) 'is_seed': priority == 1,
    };
    final row = await _client
        .from('area_candidates')
        .update(payload)
        .eq('id', candidateId)
        .select('*, works($_workColumns)')
        .single();
    return AreaCandidate.fromJson(row);
  }

  Future<AreaCandidate> setCandidatePriority({
    required String candidateId,
    required int priority,
  }) async {
    final row = await _client
        .from('area_candidates')
        .update(<String, dynamic>{
          'priority': priority,
          'is_seed': priority == 1,
        })
        .eq('id', candidateId)
        .select('*, works($_workColumns)')
        .single();
    return AreaCandidate.fromJson(row);
  }

  /// Ensures a `queued` analysis record exists when a user includes a paper.
  Future<void> ensureQueuedAnalysis({
    required String areaId,
    required String workId,
  }) async {
    await _client.from('paper_analyses').upsert(
      <String, dynamic>{
        'area_id': areaId,
        'work_id': workId,
        'status': AnalysisStatus.queued.value,
      },
      onConflict: 'area_id,work_id',
      ignoreDuplicates: true,
    );
  }

  /// Resets one or more included papers back to `queued` so the next analyze
  /// run re-analyzes them (including papers previously marked `completed`).
  Future<int> queuePapersForReanalysis({
    required String areaId,
    required List<String> workIds,
  }) async {
    final uniqueIds = <String>{};
    for (final raw in workIds) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty) {
        uniqueIds.add(trimmed);
      }
    }
    if (uniqueIds.isEmpty) return 0;

    final rows = uniqueIds
        .map(
          (String wid) => <String, dynamic>{
            'area_id': areaId,
            'work_id': wid,
            'status': AnalysisStatus.queued.value,
            'error_message': null,
          },
        )
        .toList();

    await _client.from('paper_analyses').upsert(
          rows,
          onConflict: 'area_id,work_id',
        );
    return rows.length;
  }

  // --- Included Papers & Deep Analysis ---

  Future<List<IncludedPaperItem>> listIncludedPapers(String areaId) async {
    final candidateRows = await _client
        .from('area_candidates')
        .select('*, works($_workColumns)')
        .eq('area_id', areaId)
        .eq('decision', CandidateDecision.included.value)
        .order('priority', ascending: true)
        .order('decided_at', ascending: false, nullsFirst: false)
        .order('discovered_at', ascending: false);

    final analysisRows = await _client
        .from('paper_analyses')
        .select()
        .eq('area_id', areaId);

    final analysesByWork = <String, PaperAnalysis>{};
    for (final row in analysisRows) {
      final parsed = PaperAnalysis.fromJson(row);
      analysesByWork[parsed.workId] = parsed;
    }

    return candidateRows.map((Map<String, dynamic> row) {
      final candidate = AreaCandidate.fromJson(row);
      return IncludedPaperItem(
        candidate: candidate,
        analysis: analysesByWork[candidate.workId],
      );
    }).toList();
  }

  Future<List<PaperRelation>> listRelationsForWork({
    required String areaId,
    required String workId,
  }) async {
    final outgoingRows = await _client
        .from('paper_relations')
        .select()
        .eq('area_id', areaId)
        .eq('source_work_id', workId)
        .order('similarity_score', ascending: false, nullsFirst: false);

    final incomingRows = await _client
        .from('paper_relations')
        .select()
        .eq('area_id', areaId)
        .eq('target_work_id', workId)
        .order('similarity_score', ascending: false, nullsFirst: false);

    final allRelations = <PaperRelation>[
      ...outgoingRows.map(PaperRelation.fromJson),
      ...incomingRows.map(PaperRelation.fromJson),
    ];

    if (allRelations.isEmpty) return allRelations;

    final relatedIds = <String>{};
    for (final rel in allRelations) {
      if (rel.sourceWorkId != workId) relatedIds.add(rel.sourceWorkId);
      if (rel.targetWorkId != workId) relatedIds.add(rel.targetWorkId);
    }

    if (relatedIds.isEmpty) return allRelations;

    final workRows = await _client
        .from('works')
        .select(_workColumns)
        .inFilter('id', relatedIds.toList());

    final workMap = <String, Work>{};
    for (final row in workRows) {
      final w = Work.fromJson(row);
      workMap[w.id] = w;
    }

    return allRelations.map((PaperRelation rel) {
      return rel.copyWith(
        sourceWork: workMap[rel.sourceWorkId],
        targetWork: workMap[rel.targetWorkId],
      );
    }).toList();
  }

  /// Records the client-side full-text metadata verification result via RPC,
  /// ignoring missing-schema errors on older database deployments.
  Future<void> recordWorkFulltextMatch({
    required String areaId,
    required String workId,
    required FulltextMetadataMatch match,
  }) async {
    try {
      await _client.rpc<Object?>(
        'record_work_fulltext_match',
        params: <String, dynamic>{
          'p_area_id': areaId,
          'p_work_id': workId,
          'p_match': match.toJson(),
        },
      );
    } catch (e) {
      if (_isMissingSchemaError(e)) return;
      rethrow;
    }
  }

  /// Uploads a PDF or UTF-8 Markdown full-text payload to the private
  /// `paper-fulltext` bucket and queues re-analysis atomically via RPC.
  Future<String> uploadFulltextPayload({
    required String areaId,
    required String workId,
    required Uint8List bytes,
    required bool isPdf,
    String source = 'manual_upload',
    Work? work,
    FulltextMetadataMatch? precomputedMatch,
  }) async {
    final String storagePath;
    final String contentType;

    if (isPdf) {
      if (bytes.length < 4 ||
          bytes[0] != 0x25 || // %
          bytes[1] != 0x50 || // P
          bytes[2] != 0x44 || // D
          bytes[3] != 0x46) {
        // F
        throw const FormatException('Selected file is not a valid PDF.');
      }
      storagePath = 'works/$workId/paper.pdf';
      contentType = 'application/pdf';
    } else {
      if (bytes.isEmpty) {
        throw const FormatException('Full-text markdown payload is empty.');
      }
      final decoded = utf8.decode(bytes);
      if (decoded.trim().isEmpty) {
        throw const FormatException('Full-text markdown payload is empty.');
      }
      storagePath = 'works/$workId/fulltext.md';
      contentType = 'text/markdown; charset=utf-8';
    }

    await _client.storage.from(SupabaseConfig.fulltextBucket).uploadBinary(
          storagePath,
          bytes,
          fileOptions: FileOptions(
            contentType: contentType,
            upsert: true,
          ),
        );

    await _client.rpc<Object?>(
      'attach_manual_fulltext',
      params: <String, dynamic>{
        'p_area_id': areaId,
        'p_work_id': workId,
        'p_storage_path': storagePath,
        'p_source': source,
      },
    );

    try {
      FulltextMetadataMatch? match = precomputedMatch;
      if (match == null) {
        var resolvedWork = work;
        if (resolvedWork == null) {
          final workRow = await _client
              .from('works')
              .select(_workColumns)
              .eq('id', workId)
              .maybeSingle();
          if (workRow != null) {
            resolvedWork = Work.fromJson(workRow);
          }
        }
        if (resolvedWork != null) {
          match = verifyFulltextMatchesWork(
            bytes: bytes,
            isPdf: isPdf,
            work: resolvedWork,
          );
        }
      }
      if (match != null) {
        await recordWorkFulltextMatch(
          areaId: areaId,
          workId: workId,
          match: match,
        );
      }
    } catch (_) {
      // Verification persistence is non-fatal after a successful upload.
    }

    return storagePath;
  }

  /// Uploads a manually selected PDF to the private `paper-fulltext` bucket
  /// and queues re-analysis for the given area/work when possible.
  Future<String> uploadManualPdf({
    required String areaId,
    required String workId,
    required Uint8List bytes,
    Work? work,
    FulltextMetadataMatch? precomputedMatch,
  }) {
    return uploadFulltextPayload(
      areaId: areaId,
      workId: workId,
      bytes: bytes,
      isPdf: true,
      source: 'manual_upload',
      work: work,
      precomputedMatch: precomputedMatch,
    );
  }

  /// Downloads stored full-text bytes (`paper.pdf` or `fulltext.md`) for [work]
  /// from the private `paper-fulltext` bucket.
  Future<
      ({
        Uint8List bytes,
        String storagePath,
        bool isPdf,
        FulltextSource source,
      })> downloadWorkFulltext(Work work) async {
    final candidatePaths = <String>[];
    final seen = <String>{};
    void addPath(String? raw) {
      final cleaned = raw?.trim() ?? '';
      if (cleaned.isNotEmpty && seen.add(cleaned)) {
        candidatePaths.add(cleaned);
      }
    }

    addPath(work.fulltextStoragePath);
    addPath('works/${work.id}/paper.pdf');
    addPath('works/${work.id}/fulltext.md');

    Object? firstError;
    for (final path in candidatePaths) {
      try {
        final bytes = await _client.storage
            .from(SupabaseConfig.fulltextBucket)
            .download(path);
        if (bytes.isEmpty) continue;
        final isPdf = path.toLowerCase().endsWith('.pdf') ||
            (bytes.length >= 4 &&
                bytes[0] == 0x25 && // %
                bytes[1] == 0x50 && // P
                bytes[2] == 0x44 && // D
                bytes[3] == 0x46); // F
        return (
          bytes: bytes,
          storagePath: path,
          isPdf: isPdf,
          source: work.fulltextSource,
        );
      } catch (e) {
        firstError ??= e;
      }
    }

    if (firstError != null) {
      throw firstError;
    }
    throw StateError('No stored full-text file found for this paper.');
  }

  /// Creates a short-lived signed URL for viewing a stored full-text file.
  Future<String> createWorkFulltextSignedUrl(
    String storagePath, {
    int expiresInSeconds = 3600,
  }) {
    return _client.storage
        .from(SupabaseConfig.fulltextBucket)
        .createSignedUrl(storagePath, expiresInSeconds);
  }

  /// Removes stored full-text files for [workId] and resets DB metadata via
  /// `public.clear_work_fulltext`.
  Future<void> removeWorkFulltext({
    required String areaId,
    required String workId,
    String? storagePath,
  }) async {
    final paths = <String>{
      'works/$workId/paper.pdf',
      'works/$workId/fulltext.md',
      if (storagePath != null && storagePath.trim().isNotEmpty)
        storagePath.trim(),
    }.toList();

    try {
      await _client.storage.from(SupabaseConfig.fulltextBucket).remove(paths);
    } catch (_) {
      // Missing storage objects should never block metadata cleanup.
    }

    await _client.rpc<Object?>(
      'clear_work_fulltext',
      params: <String, dynamic>{
        'p_area_id': areaId,
        'p_work_id': workId,
      },
    );
  }

  // --- Living Scientific Questions & Frontier DAG ---

  Future<List<Map<String, dynamic>>> _fetchQuestionRowsWithFallback(
    String areaId,
  ) async {
    try {
      return await _client
          .from('scientific_questions')
          .select(_questionColumns)
          .eq('area_id', areaId)
          .order('momentum_score', ascending: false)
          .order('updated_at', ascending: false);
    } catch (e) {
      if (!_isMissingSchemaError(e)) rethrow;
      try {
        return await _client
            .from('scientific_questions')
            .select(_questionColumnsV2Compat)
            .eq('area_id', areaId)
            .order('momentum_score', ascending: false)
            .order('updated_at', ascending: false);
      } catch (e2) {
        if (!_isMissingSchemaError(e2)) rethrow;
        return await _client
            .from('scientific_questions')
            .select(_questionColumnsV1)
            .eq('area_id', areaId)
            .order('momentum_score', ascending: false)
            .order('updated_at', ascending: false);
      }
    }
  }

  Future<List<Map<String, dynamic>>> _fetchOptionalTableRows(
    Future<List<Map<String, dynamic>>> Function() loader,
  ) async {
    try {
      return await loader();
    } catch (e) {
      if (_isMissingSchemaError(e)) {
        return const <Map<String, dynamic>>[];
      }
      rethrow;
    }
  }

  Future<List<ScientificQuestion>> listQuestions(String areaId) async {
    final results = await Future.wait<List<Map<String, dynamic>>>(
      <Future<List<Map<String, dynamic>>>>[
        _fetchQuestionRowsWithFallback(areaId),
        _fetchOptionalTableRows(
          () => _client
              .from('question_evidence')
              .select('*, works($_workColumns)')
              .eq('area_id', areaId),
        ),
        _fetchOptionalTableRows(
          () => _client
              .from('question_lineage')
              .select()
              .eq('area_id', areaId)
              .order('created_at', ascending: true),
        ),
        _client
            .from('question_events')
            .select()
            .eq('area_id', areaId)
            .order('created_at', ascending: false),
        _client
            .from('area_candidates')
            .select('work_id, priority, is_seed, decision, decided_at')
            .eq('area_id', areaId),
      ],
    );

    final questionRows = results[0];
    final evidenceRows = results[1];
    final lineageRows = results[2];
    final eventRows = results[3];
    final candidateRows = results[4];

    final candidateMetaByWork = <String, ({DateTime? decidedAt, CorpusTier tier})>{};
    for (final row in candidateRows) {
      final workId = row['work_id']?.toString().trim() ?? '';
      if (workId.isEmpty) continue;
      final isSeed = row['is_seed'] is bool ? row['is_seed'] as bool : false;
      final rawPriority = row['priority'];
      final priority = rawPriority is int
          ? rawPriority
          : (rawPriority is num ? rawPriority.toInt() : (isSeed ? 1 : 2));
      final decision = CandidateDecision.fromString(
        row['decision']?.toString(),
      );
      final tier = decision == CandidateDecision.excluded
          ? CorpusTier.negativeBoundary
          : CorpusTier.fromPriority(priority, isSeed: isSeed);
      final rawDecided = row['decided_at']?.toString();
      final decidedAt = (rawDecided != null && rawDecided.trim().isNotEmpty)
          ? DateTime.tryParse(rawDecided.trim())
          : null;
      candidateMetaByWork[workId] = (decidedAt: decidedAt, tier: tier);
    }

    final evidenceByQuestion = <String, List<QuestionEvidenceItem>>{};
    for (final row in evidenceRows) {
      var item = QuestionEvidenceItem.fromJson(row);
      final meta = candidateMetaByWork[item.workId];
      if (meta != null) {
        item = item.copyWith(
          candidateDecidedAt: meta.decidedAt,
          corpusTier: meta.tier,
        );
      }
      evidenceByQuestion
          .putIfAbsent(item.questionId, () => <QuestionEvidenceItem>[])
          .add(item);
    }
    for (final list in evidenceByQuestion.values) {
      list.sort((QuestionEvidenceItem a, QuestionEvidenceItem b) {
        final aDate = (a.workPublishedAt ?? a.createdAt).toUtc();
        final bDate = (b.workPublishedAt ?? b.createdAt).toUtc();
        final cmp = aDate.compareTo(bDate);
        if (cmp != 0) return cmp;
        return a.createdAt.toUtc().compareTo(b.createdAt.toUtc());
      });
    }

    final parentEdgesByChild = <String, List<QuestionLineageEdge>>{};
    final childEdgesByParent = <String, List<QuestionLineageEdge>>{};
    for (final row in lineageRows) {
      final edge = QuestionLineageEdge.fromJson(row);
      parentEdgesByChild
          .putIfAbsent(edge.childQuestionId, () => <QuestionLineageEdge>[])
          .add(edge);
      childEdgesByParent
          .putIfAbsent(edge.parentQuestionId, () => <QuestionLineageEdge>[])
          .add(edge);
    }

    final eventsByQuestion = <String, List<QuestionEvent>>{};
    for (final row in eventRows) {
      final event = QuestionEvent.fromJson(row);
      eventsByQuestion
          .putIfAbsent(event.questionId, () => <QuestionEvent>[])
          .add(event);
    }

    final questions = questionRows.map((Map<String, dynamic> row) {
      final q = ScientificQuestion.fromJson(row);
      return q.copyWith(
        evidence:
            evidenceByQuestion[q.id] ?? const <QuestionEvidenceItem>[],
        parentEdges:
            parentEdgesByChild[q.id] ?? const <QuestionLineageEdge>[],
        childEdges:
            childEdgesByParent[q.id] ?? const <QuestionLineageEdge>[],
        events: eventsByQuestion[q.id] ?? const <QuestionEvent>[],
      );
    }).toList();

    return ScientificQuestion.computeParetoHullFlags(questions);
  }

  Future<void> _recordQuestionEvent({
    required String questionId,
    required String areaId,
    required QuestionEventType eventType,
    required String summary,
    String? workId,
    String? previousText,
    String? newText,
  }) async {
    await _client.from('question_events').insert(<String, dynamic>{
      'question_id': questionId,
      'area_id': areaId,
      'event_type': eventType.value,
      'summary': summary,
      if (workId != null && workId.trim().isNotEmpty) 'work_id': workId.trim(),
      if (previousText != null) 'previous_text': previousText,
      if (newText != null) 'new_text': newText,
    });
  }

  Future<void> toggleQuestionPin(
    String questionId, {
    required String areaId,
    required bool isPinned,
  }) async {
    await _client
        .from('scientific_questions')
        .update(<String, dynamic>{
          'is_pinned': isPinned,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        })
        .eq('id', questionId);
    await _recordQuestionEvent(
      questionId: questionId,
      areaId: areaId,
      eventType:
          isPinned ? QuestionEventType.pinned : QuestionEventType.unpinned,
      summary: isPinned
          ? 'Pinned by researcher as a priority frontier anchor.'
          : 'Unpinned by researcher.',
    );
  }

  Future<void> updateQuestionResearcherNote(
    String questionId, {
    required String areaId,
    String? note,
  }) async {
    final trimmed = note?.trim();
    final stored = (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    await _client
        .from('scientific_questions')
        .update(<String, dynamic>{
          'researcher_note': stored,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        })
        .eq('id', questionId);
    await _recordQuestionEvent(
      questionId: questionId,
      areaId: areaId,
      eventType: QuestionEventType.noteUpdated,
      summary: stored != null
          ? 'Researcher note updated.'
          : 'Researcher note cleared.',
      newText: stored,
    );
  }

  Future<void> dismissQuestionWithBoundary(
    String questionId, {
    required String areaId,
    required String boundaryReason,
  }) async {
    final trimmed = boundaryReason.trim();
    final reasonText =
        trimmed.isNotEmpty ? trimmed : 'Dismissed as out-of-scope boundary.';
    await _client
        .from('scientific_questions')
        .update(<String, dynamic>{
          'status': QuestionStatus.dismissed.value,
          'boundary_reason': reasonText,
          'is_pinned': false,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        })
        .eq('id', questionId);
    await _recordQuestionEvent(
      questionId: questionId,
      areaId: areaId,
      eventType: QuestionEventType.dismissed,
      summary: 'Dismissed with boundary rationale: $reasonText',
      newText: reasonText,
    );
  }

  Future<void> updateQuestionShortTitle({
    required String questionId,
    required String areaId,
    String? shortTitle,
    String? questionText,
  }) async {
    final trimmedShort = shortTitle?.trim();
    final storedShort =
        (trimmedShort != null && trimmedShort.isNotEmpty) ? trimmedShort : null;
    final trimmedQuestion = questionText?.trim();
    final payload = <String, dynamic>{
      'short_title': storedShort,
      if (trimmedQuestion != null && trimmedQuestion.isNotEmpty)
        'question_text': trimmedQuestion,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    try {
      await _client
          .from('scientific_questions')
          .update(payload)
          .eq('id', questionId);
    } catch (e) {
      if (!_isMissingSchemaError(e)) rethrow;
      final fallbackPayload = Map<String, dynamic>.from(payload)
        ..remove('short_title');
      if (fallbackPayload.length > 1) {
        await _client
            .from('scientific_questions')
            .update(fallbackPayload)
            .eq('id', questionId);
      }
    }
    await _recordQuestionEvent(
      questionId: questionId,
      areaId: areaId,
      eventType: QuestionEventType.refined,
      summary: storedShort != null
          ? 'Updated short title to "$storedShort".'
          : 'Cleared short title.',
      newText: (trimmedQuestion != null && trimmedQuestion.isNotEmpty)
          ? trimmedQuestion
          : storedShort,
    );
  }

  Future<void> updateQuestionScores({
    required String questionId,
    required String areaId,
    double? impactScore,
    double? feasibilityScore,
  }) async {
    final snappedImpact = snapParetoHalfStep(impactScore);
    final snappedFeas = snapParetoHalfStep(feasibilityScore);
    await _client
        .from('scientific_questions')
        .update(<String, dynamic>{
          'impact_score': snappedImpact,
          'feasibility_score': snappedFeas,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        })
        .eq('id', questionId);
    await _recordQuestionEvent(
      questionId: questionId,
      areaId: areaId,
      eventType: QuestionEventType.refined,
      summary:
          'Adjusted scores to Impact ${formatParetoScore(snappedImpact)}/5, '
          'Feasibility ${formatParetoScore(snappedFeas)}/5.',
    );
  }

  Future<void> manualMergeQuestions({
    required String areaId,
    required String survivorId,
    required List<String> absorbedIds,
    String? mergedText,
    String? mergedShortTitle,
  }) async {
    final cleanAbsorbed = <String>{
      for (final raw in absorbedIds)
        if (raw.trim().isNotEmpty && raw.trim() != survivorId.trim()) raw.trim(),
    }.toList();
    if (cleanAbsorbed.isEmpty) return;

    final nowIso = DateTime.now().toUtc().toIso8601String();
    final trimmedMergedText = mergedText?.trim();
    final trimmedMergedShort = mergedShortTitle?.trim();
    final survivorPayload = <String, dynamic>{
      if (trimmedMergedText != null && trimmedMergedText.isNotEmpty)
        'question_text': trimmedMergedText,
      if (trimmedMergedShort != null && trimmedMergedShort.isNotEmpty)
        'short_title': trimmedMergedShort,
      'updated_at': nowIso,
    };
    try {
      await _client
          .from('scientific_questions')
          .update(survivorPayload)
          .eq('id', survivorId);
    } catch (e) {
      if (!_isMissingSchemaError(e)) rethrow;
      survivorPayload.remove('short_title');
      await _client
          .from('scientific_questions')
          .update(survivorPayload)
          .eq('id', survivorId);
    }

    final absorbedEvidence = await _client
        .from('question_evidence')
        .select('work_id, evidence_role, polarity, confidence, finding_note')
        .inFilter('question_id', cleanAbsorbed);

    if (absorbedEvidence.isNotEmpty) {
      final upsertRows = <Map<String, dynamic>>[
        for (final row in absorbedEvidence)
          <String, dynamic>{
            'question_id': survivorId,
            'area_id': areaId,
            'work_id': row['work_id'],
            'evidence_role': row['evidence_role'],
            'polarity': row['polarity'] ?? EvidencePolarity.supporting.value,
            'confidence': row['confidence'] ?? 0.8,
            'finding_note': row['finding_note'] ?? 'Merged evidence link.',
            'updated_at': nowIso,
          },
      ];
      await _client.from('question_evidence').upsert(
            upsertRows,
            onConflict: 'question_id,work_id,evidence_role',
          );
    }

    await _client
        .from('scientific_questions')
        .update(<String, dynamic>{
          'status': QuestionStatus.merged.value,
          'is_pinned': false,
          'updated_at': nowIso,
        })
        .inFilter('id', cleanAbsorbed);

    final lineageRows = <Map<String, dynamic>>[
      for (final absId in cleanAbsorbed)
        <String, dynamic>{
          'area_id': areaId,
          'parent_question_id': absId,
          'child_question_id': survivorId,
          'relation_type': LineageRelationType.mergedInto.value,
          'rationale': 'Manual researcher merge.',
        },
    ];
    await _client.from('question_lineage').upsert(
          lineageRows,
          onConflict: 'parent_question_id,child_question_id',
        );

    await _recordQuestionEvent(
      questionId: survivorId,
      areaId: areaId,
      eventType: QuestionEventType.merged,
      summary:
          'Absorbed ${cleanAbsorbed.length} question(s) via manual merge.',
      newText: (trimmedMergedText != null && trimmedMergedText.isNotEmpty)
          ? trimmedMergedText
          : null,
    );
    for (final absId in cleanAbsorbed) {
      await _recordQuestionEvent(
        questionId: absId,
        areaId: areaId,
        eventType: QuestionEventType.merged,
        summary: 'Merged into survivor question $survivorId.',
      );
    }
  }

  Future<List<String>> manualSplitQuestion({
    required String areaId,
    required String parentId,
    required List<({String text, List<String> workIds})> children,
    List<String?>? childShortTitles,
  }) async {
    final validEntries =
        <({String text, String? shortTitle, List<String> workIds})>[];
    for (var i = 0; i < children.length; i++) {
      final c = children[i];
      final trimmedText = c.text.trim();
      if (trimmedText.isEmpty) continue;
      final rawShort = (childShortTitles != null && i < childShortTitles.length)
          ? childShortTitles[i]?.trim()
          : null;
      validEntries.add((
        text: trimmedText,
        shortTitle:
            (rawShort != null && rawShort.isNotEmpty) ? rawShort : null,
        workIds: c.workIds,
      ));
    }
    if (validEntries.length < 2) {
      throw ArgumentError('Manual split requires at least 2 child questions.');
    }

    final nowIso = DateTime.now().toUtc().toIso8601String();
    final parentRow = await _client
        .from('scientific_questions')
        .select(
          'rationale, archetype, tier_profile, impact_score, feasibility_score',
        )
        .eq('id', parentId)
        .maybeSingle();

    final parentEvidenceRows = await _client
        .from('question_evidence')
        .select('work_id, evidence_role, polarity, confidence, finding_note')
        .eq('question_id', parentId);

    final evidenceByWork = <String, List<Map<String, dynamic>>>{};
    for (final row in parentEvidenceRows) {
      final wid = row['work_id']?.toString() ?? '';
      if (wid.isEmpty) continue;
      evidenceByWork
          .putIfAbsent(wid, () => <Map<String, dynamic>>[])
          .add(row);
    }

    final childIds = <String>[];
    for (final child in validEntries) {
      final childText = child.text;
      final insertPayload = <String, dynamic>{
        'area_id': areaId,
        'question_text': childText,
        if (child.shortTitle != null) 'short_title': child.shortTitle,
        'status': QuestionStatus.open.value,
        if (parentRow?['rationale'] != null)
          'rationale': parentRow!['rationale'],
        if (parentRow?['archetype'] != null)
          'archetype': parentRow!['archetype'],
        if (parentRow?['tier_profile'] != null)
          'tier_profile': parentRow!['tier_profile'],
        if (parentRow?['impact_score'] != null)
          'impact_score': parentRow!['impact_score'],
        if (parentRow?['feasibility_score'] != null)
          'feasibility_score': parentRow!['feasibility_score'],
        'updated_at': nowIso,
      };
      Map<String, dynamic> inserted;
      try {
        inserted = await _client
            .from('scientific_questions')
            .insert(insertPayload)
            .select('id')
            .single();
      } catch (e) {
        if (!_isMissingSchemaError(e)) rethrow;
        insertPayload.remove('short_title');
        inserted = await _client
            .from('scientific_questions')
            .insert(insertPayload)
            .select('id')
            .single();
      }
      final childId = inserted['id'].toString();
      childIds.add(childId);

      await _client.from('question_lineage').upsert(
        <String, dynamic>{
          'area_id': areaId,
          'parent_question_id': parentId,
          'child_question_id': childId,
          'relation_type': LineageRelationType.splitInto.value,
          'rationale': 'Manual researcher split.',
        },
        onConflict: 'parent_question_id,child_question_id',
      );

      final childEvidenceRows = <Map<String, dynamic>>[];
      final seenWorkIds = <String>{};
      for (final rawWid in child.workIds) {
        final wid = rawWid.trim();
        if (wid.isEmpty || !seenWorkIds.add(wid)) continue;
        final existing = evidenceByWork[wid];
        if (existing != null && existing.isNotEmpty) {
          for (final row in existing) {
            childEvidenceRows.add(<String, dynamic>{
              'question_id': childId,
              'area_id': areaId,
              'work_id': wid,
              'evidence_role': row['evidence_role'],
              'polarity':
                  row['polarity'] ?? EvidencePolarity.supporting.value,
              'confidence': row['confidence'] ?? 0.8,
              'finding_note':
                  row['finding_note'] ?? 'Partitioned from parent question.',
              'updated_at': nowIso,
            });
          }
        } else {
          childEvidenceRows.add(<String, dynamic>{
            'question_id': childId,
            'area_id': areaId,
            'work_id': wid,
            'evidence_role': EvidenceRole.motivates.value,
            'polarity': EvidencePolarity.supporting.value,
            'confidence': 0.8,
            'finding_note': 'Assigned during manual split.',
            'updated_at': nowIso,
          });
        }
      }
      if (childEvidenceRows.isNotEmpty) {
        await _client.from('question_evidence').upsert(
              childEvidenceRows,
              onConflict: 'question_id,work_id,evidence_role',
            );
      }

      await _recordQuestionEvent(
        questionId: childId,
        areaId: areaId,
        eventType: QuestionEventType.created,
        summary: 'Split from parent question $parentId.',
        newText: childText,
      );
    }

    await _client
        .from('scientific_questions')
        .update(<String, dynamic>{
          'status': QuestionStatus.split.value,
          'is_pinned': false,
          'updated_at': nowIso,
        })
        .eq('id', parentId);

    await _recordQuestionEvent(
      questionId: parentId,
      areaId: areaId,
      eventType: QuestionEventType.split,
      summary: 'Split into ${childIds.length} child questions.',
    );

    return childIds;
  }

  Future<ScientificQuestion> createBridgeOrPromotedQuestion({
    required String areaId,
    required String questionText,
    String? shortTitle,
    String? rationale,
    QuestionArchetype? archetype,
    QuestionTierProfile? tierProfile,
    double? impactScore,
    double? feasibilityScore,
    String? unlockSummary,
    String? firstWedge,
    BridgeRecipe? bridgeRecipe,
    List<String> parentQuestionIds = const <String>[],
    LineageRelationType parentRelationType = LineageRelationType.bridgedInto,
    List<String> citedWorkIds = const <String>[],
  }) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final trimmedText = questionText.trim();
    final trimmedShort = shortTitle?.trim();
    final trimmedRationale = rationale?.trim();
    final trimmedUnlock = unlockSummary?.trim();
    final trimmedWedge = firstWedge?.trim();
    final snappedImpact = snapParetoHalfStep(impactScore);
    final snappedFeas = snapParetoHalfStep(feasibilityScore);

    final insertPayload = <String, dynamic>{
      'area_id': areaId,
      'question_text': trimmedText,
      if (trimmedShort != null && trimmedShort.isNotEmpty)
        'short_title': trimmedShort,
      if (trimmedRationale != null && trimmedRationale.isNotEmpty)
        'rationale': trimmedRationale,
      'status': QuestionStatus.open.value,
      if (archetype != null) 'archetype': archetype.value,
      if (tierProfile != null) 'tier_profile': tierProfile.value,
      if (snappedImpact != null) 'impact_score': snappedImpact,
      if (snappedFeas != null) 'feasibility_score': snappedFeas,
      if (trimmedUnlock != null && trimmedUnlock.isNotEmpty)
        'unlock_summary': trimmedUnlock,
      if (trimmedWedge != null && trimmedWedge.isNotEmpty)
        'first_wedge': trimmedWedge,
      if (bridgeRecipe != null && bridgeRecipe.isNotEmpty)
        'bridge_recipe': bridgeRecipe.toJson(),
      'updated_at': nowIso,
    };
    Map<String, dynamic> row;
    try {
      row = await _client
          .from('scientific_questions')
          .insert(insertPayload)
          .select(_questionColumns)
          .single();
    } catch (e) {
      if (!_isMissingSchemaError(e)) rethrow;
      insertPayload.remove('short_title');
      row = await _client
          .from('scientific_questions')
          .insert(insertPayload)
          .select(_questionColumnsV2Compat)
          .single();
    }
    final created = ScientificQuestion.fromJson(row);

    final cleanParents = <String>{
      for (final p in parentQuestionIds)
        if (p.trim().isNotEmpty && p.trim() != created.id) p.trim(),
    }.toList();
    if (cleanParents.isNotEmpty) {
      final edgeRows = <Map<String, dynamic>>[
        for (final parentId in cleanParents)
          <String, dynamic>{
            'area_id': areaId,
            'parent_question_id': parentId,
            'child_question_id': created.id,
            'relation_type': parentRelationType.value,
            'rationale':
                parentRelationType == LineageRelationType.bridgedInto
                    ? 'Researcher-created Pareto bridge.'
                    : 'Researcher-created lineage link.',
          },
      ];
      await _client.from('question_lineage').upsert(
            edgeRows,
            onConflict: 'parent_question_id,child_question_id',
          );
    }

    final cleanWorks = <String>{
      for (final w in citedWorkIds)
        if (w.trim().isNotEmpty) w.trim(),
    }.toList();
    if (cleanWorks.isNotEmpty) {
      final evidenceRows = <Map<String, dynamic>>[
        for (final workId in cleanWorks)
          <String, dynamic>{
            'question_id': created.id,
            'area_id': areaId,
            'work_id': workId,
            'evidence_role': EvidenceRole.motivates.value,
            'polarity': EvidencePolarity.supporting.value,
            'confidence': 0.8,
            'finding_note': cleanParents.isNotEmpty
                ? 'Cited when bridging frontier questions.'
                : 'Cited when promoting to frontier question.',
            'updated_at': nowIso,
          },
      ];
      await _client.from('question_evidence').upsert(
            evidenceRows,
            onConflict: 'question_id,work_id,evidence_role',
            ignoreDuplicates: true,
          );
    }

    final isBridge = parentRelationType == LineageRelationType.bridgedInto &&
        cleanParents.isNotEmpty;
    await _recordQuestionEvent(
      questionId: created.id,
      areaId: areaId,
      eventType:
          isBridge ? QuestionEventType.bridged : QuestionEventType.created,
      summary: isBridge
          ? 'Bridged from ${cleanParents.length} parent frontier question(s).'
          : 'Created manually by researcher.',
      newText: trimmedText,
    );

    return created;
  }

  // --- Extraction Questions & Per-Paper Answers ---

  Future<List<AreaExtractionQuestion>> listExtractionQuestions(
    String areaId, {
    bool activeOnly = false,
  }) async {
    var query = _client
        .from('area_extraction_questions')
        .select()
        .eq('area_id', areaId);
    if (activeOnly) {
      query = query.eq('is_active', true);
    }
    final rows = await query
        .order('display_order', ascending: true)
        .order('created_at', ascending: true);
    return rows.map(AreaExtractionQuestion.fromJson).toList();
  }

  Future<AreaExtractionQuestion> upsertExtractionQuestion({
    required String areaId,
    String? id,
    required String key,
    required String label,
    required String questionText,
    int displayOrder = 10,
    bool isActive = true,
  }) async {
    final trimmedId = id?.trim();
    final payload = <String, dynamic>{
      'area_id': areaId,
      'key': key.trim(),
      'label': label.trim(),
      'question_text': questionText.trim(),
      'display_order': displayOrder,
      'is_active': isActive,
    };
    final row = (trimmedId != null && trimmedId.isNotEmpty)
        ? await _client
            .from('area_extraction_questions')
            .update(payload)
            .eq('id', trimmedId)
            .select()
            .single()
        : await _client
            .from('area_extraction_questions')
            .upsert(payload, onConflict: 'area_id,key')
            .select()
            .single();
    return AreaExtractionQuestion.fromJson(row);
  }

  Future<void> deleteExtractionQuestion(String questionId) async {
    await _client
        .from('area_extraction_questions')
        .delete()
        .eq('id', questionId);
  }

  Future<List<PaperQuestionAnswer>> listPaperQuestionAnswers(
    String areaId,
  ) async {
    final rows = await _client
        .from('paper_question_answers')
        .select()
        .eq('area_id', areaId);
    return rows.map(PaperQuestionAnswer.fromJson).toList();
  }

  // --- Area-Wide Synthesis Questions & Answers ---

  Future<List<AreaSynthesisQuestion>> listSynthesisQuestions(
    String areaId, {
    bool activeOnly = false,
  }) async {
    var query = _client
        .from('area_synthesis_questions')
        .select()
        .eq('area_id', areaId);
    if (activeOnly) {
      query = query.eq('is_active', true);
    }
    final rows = await query
        .order('display_order', ascending: true)
        .order('created_at', ascending: true);
    return rows.map(AreaSynthesisQuestion.fromJson).toList();
  }

  Future<AreaSynthesisQuestion> upsertSynthesisQuestion({
    required String areaId,
    String? id,
    required String key,
    required String questionText,
    int displayOrder = 10,
    bool isActive = true,
  }) async {
    final trimmedId = id?.trim();
    final payload = <String, dynamic>{
      'area_id': areaId,
      'key': key.trim(),
      'question_text': questionText.trim(),
      'display_order': displayOrder,
      'is_active': isActive,
    };
    final row = (trimmedId != null && trimmedId.isNotEmpty)
        ? await _client
            .from('area_synthesis_questions')
            .update(payload)
            .eq('id', trimmedId)
            .select()
            .single()
        : await _client
            .from('area_synthesis_questions')
            .upsert(payload, onConflict: 'area_id,key')
            .select()
            .single();
    return AreaSynthesisQuestion.fromJson(row);
  }

  Future<void> deleteSynthesisQuestion(String questionId) async {
    await _client
        .from('area_synthesis_questions')
        .delete()
        .eq('id', questionId);
  }

  Future<Map<String, AreaSynthesisAnswer>> listLatestSynthesisAnswers(
    String areaId,
  ) async {
    final rows = await _client
        .from('area_synthesis_answers')
        .select()
        .eq('area_id', areaId)
        .order('generated_at', ascending: false);
    final latest = <String, AreaSynthesisAnswer>{};
    for (final row in rows) {
      final parsed = AreaSynthesisAnswer.fromJson(row);
      latest.putIfAbsent(parsed.questionId, () => parsed);
    }
    return latest;
  }

  // --- Interactive Area Chat ---

  Future<List<AreaChatSession>> listChatSessions(
    String areaId, {
    String chatKind = 'insights',
  }) async {
    final rows = await _client
        .from('area_chat_sessions')
        .select()
        .eq('area_id', areaId)
        .eq('chat_kind', chatKind)
        .order('updated_at', ascending: false);
    return rows.map(AreaChatSession.fromJson).toList();
  }

  Future<List<AreaChatMessage>> listChatMessages(String sessionId) async {
    final rows = await _client
        .from('area_chat_messages')
        .select()
        .eq('session_id', sessionId)
        .order('created_at', ascending: true);
    return rows.map(AreaChatMessage.fromJson).toList();
  }

  Future<({String sessionId, AreaChatMessage assistantMessage})>
      sendAreaChatMessage({
    required String areaId,
    String? sessionId,
    required String message,
    String scope = 'all_included',
    String chatKind = 'insights',
    String? model,
  }) async {
    final trimmedModel = model?.trim();
    final body = <String, dynamic>{
      'area_id': areaId,
      'message': message.trim(),
      'scope': scope,
      'chat_kind': chatKind,
      if (sessionId != null && sessionId.trim().isNotEmpty)
        'session_id': sessionId.trim(),
      if (trimmedModel != null && trimmedModel.isNotEmpty)
        'model': trimmedModel,
    };

    final response = await _client.functions.invoke(
      'area-chat',
      body: body,
    );

    final data = _decodeJsonMap(response.data);
    if (response.status >= 400 || data['ok'] == false) {
      final err = data['error']?.toString() ?? 'HTTP ${response.status}';
      throw Exception(err);
    }

    final resolvedSessionId = data['session_id']?.toString() ?? sessionId ?? '';
    final rawMessage = data['message'];
    final messageMap = _decodeJsonMap(rawMessage);
    if (messageMap.isEmpty) {
      throw const FormatException('area-chat returned an empty message.');
    }

    return (
      sessionId: resolvedSessionId,
      assistantMessage: AreaChatMessage.fromJson(messageMap),
    );
  }

  // --- User LLM Settings ---

  Future<UserLlmSettings> getUserLlmSettings() async {
    final user = currentUser;
    if (user == null) {
      return UserLlmSettings.empty();
    }
    final row = await _client
        .from('user_llm_settings')
        .select()
        .eq('user_id', user.id)
        .maybeSingle();
    if (row == null) {
      return UserLlmSettings.empty(user.id);
    }
    return UserLlmSettings.fromJson(row);
  }

  Future<UserLlmSettings> saveUserLlmSettings({
    required Map<String, String> models,
    required Map<String, String> prompts,
    Map<String, String> thinkingLevels = const <String, String>{},
    InstitutionalAccessSettings? institutional,
  }) async {
    final user = currentUser;
    if (user == null) {
      throw const AuthException(
        'You must be signed in to save LLM settings.',
      );
    }
    final cleanModels = <String, String>{};
    models.forEach((String key, String value) {
      final k = key.trim();
      final v = value.trim();
      if (k.isNotEmpty && v.isNotEmpty) {
        cleanModels[k] = v;
      }
    });
    final cleanPrompts = <String, String>{};
    prompts.forEach((String key, String value) {
      final k = key.trim();
      final v = value.trim();
      if (k.isNotEmpty && v.isNotEmpty) {
        cleanPrompts[k] = v;
      }
    });
    final cleanThinkingLevels = <String, String>{};
    thinkingLevels.forEach((String key, String value) {
      final k = key.trim();
      final v = value.trim().toLowerCase();
      if (k.isNotEmpty && v.isNotEmpty) {
        cleanThinkingLevels[k] = v;
      }
    });

    final payload = <String, dynamic>{
      'user_id': user.id,
      'models': cleanModels,
      'prompts': cleanPrompts,
      'thinking_levels': cleanThinkingLevels,
      if (institutional != null) 'institutional': institutional.toJson(),
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };

    try {
      final row = await _client
          .from('user_llm_settings')
          .upsert(
            payload,
            onConflict: 'user_id',
          )
          .select()
          .single();
      return UserLlmSettings.fromJson(row);
    } catch (e) {
      if (!_isMissingSchemaError(e)) rethrow;
      final legacyPayload = Map<String, dynamic>.from(payload)
        ..remove('thinking_levels');
      final row = await _client
          .from('user_llm_settings')
          .upsert(
            legacyPayload,
            onConflict: 'user_id',
          )
          .select()
          .single();
      return UserLlmSettings.fromJson(row);
    }
  }

  // --- Pipeline Triggers (Edge Function -> GitHub Actions) ---

  /// Triggers the `trigger-pipeline` Supabase Edge Function to dispatch
  /// `daily-scan.yml` via GitHub Actions `workflow_dispatch`.
  Future<Map<String, dynamic>> triggerPipeline({
    String mode = 'run-daily',
    String? areaId,
    String? workId,
    int? lookbackDays,
    int? maxCandidates,
    double? autoDeclineThreshold,
    String? synthesisTarget,
    String? modelOverride,
    String? thinkingLevel,
  }) async {
    final trimmedWorkId = workId?.trim();
    final trimmedTarget = synthesisTarget?.trim();
    final trimmedModelOverride = modelOverride?.trim();
    final trimmedThinkingLevel = thinkingLevel?.trim().toLowerCase();
    final body = <String, dynamic>{
      'mode': mode,
      if (areaId != null && areaId.trim().isNotEmpty) 'area_id': areaId.trim(),
      if (trimmedWorkId != null && trimmedWorkId.isNotEmpty)
        'work_id': trimmedWorkId,
      if (lookbackDays != null) 'lookback_days': lookbackDays,
      if (maxCandidates != null) 'max_candidates': maxCandidates,
      if (autoDeclineThreshold != null)
        'auto_decline_threshold': autoDeclineThreshold,
      if (trimmedTarget != null && trimmedTarget.isNotEmpty)
        'synthesis_target': trimmedTarget,
      if (trimmedModelOverride != null && trimmedModelOverride.isNotEmpty)
        'model_override': trimmedModelOverride,
      if (trimmedThinkingLevel != null && trimmedThinkingLevel.isNotEmpty)
        'thinking_level': trimmedThinkingLevel,
    };

    final response = await _client.functions.invoke(
      'trigger-pipeline',
      body: body,
    );

    final data = _decodeJsonMap(response.data);

    if (response.status >= 400 || data['ok'] == false) {
      final err = data['error']?.toString() ?? 'HTTP ${response.status}';
      throw Exception(err);
    }

    return data;
  }

  Map<String, dynamic> _decodeJsonMap(Object? rawData) {
    if (rawData is Map<String, dynamic>) {
      return rawData;
    }
    if (rawData is Map<Object?, Object?>) {
      return rawData.map(
        (Object? k, Object? v) => MapEntry<String, dynamic>(k.toString(), v),
      );
    }
    if (rawData is String && rawData.trim().isNotEmpty) {
      final decoded = jsonDecode(rawData);
      if (decoded is Map<Object?, Object?>) {
        return decoded.map(
          (Object? k, Object? v) => MapEntry<String, dynamic>(k.toString(), v),
        );
      }
      return <String, dynamic>{'raw': rawData};
    }
    return <String, dynamic>{};
  }
}
