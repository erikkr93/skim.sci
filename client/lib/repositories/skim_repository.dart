import 'dart:convert';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/supabase_config.dart';
import '../models/skim_models.dart';

/// Column projections that omit 768-dim pgvector blobs to keep client payloads small.
const String _areaColumns =
    'id, user_id, name, description, query_config, scan_enabled, '
    'last_scanned_at, created_at, updated_at';

const String _workColumns =
    'id, doi, arxiv_id, pmid, openalex_id, s2_paper_id, title_fingerprint, '
    'title, abstract, authors, venue, published_at, oa_url, fulltext_source, '
    'fulltext_storage_path, metadata, created_at, updated_at';

const String _questionColumns =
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

  // --- Scientific Areas ---

  Future<List<ScientificArea>> listAreas() async {
    final rows = await _client
        .from('scientific_areas')
        .select(_areaColumns)
        .order('created_at', ascending: true);
    return rows.map(ScientificArea.fromJson).toList();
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
    final row = await _client
        .from('scientific_areas')
        .insert(<String, dynamic>{
          'user_id': user.id,
          'name': name.trim(),
          'description': description.trim(),
          'query_config': queryConfig,
          'scan_enabled': scanEnabled,
        })
        .select(_areaColumns)
        .single();
    return ScientificArea.fromJson(row);
  }

  Future<ScientificArea> updateArea({
    required String areaId,
    required String name,
    required String description,
    required Map<String, dynamic> queryConfig,
    required bool scanEnabled,
  }) async {
    final row = await _client
        .from('scientific_areas')
        .update(<String, dynamic>{
          'name': name.trim(),
          'description': description.trim(),
          'query_config': queryConfig,
          'scan_enabled': scanEnabled,
        })
        .eq('id', areaId)
        .select(_areaColumns)
        .single();
    return ScientificArea.fromJson(row);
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

  /// Uploads a PDF or UTF-8 Markdown full-text payload to the private
  /// `paper-fulltext` bucket and queues re-analysis atomically via RPC.
  Future<String> uploadFulltextPayload({
    required String areaId,
    required String workId,
    required Uint8List bytes,
    required bool isPdf,
    String source = 'manual_upload',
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

    return storagePath;
  }

  /// Uploads a manually selected PDF to the private `paper-fulltext` bucket
  /// and queues re-analysis for the given area/work when possible.
  Future<String> uploadManualPdf({
    required String areaId,
    required String workId,
    required Uint8List bytes,
  }) {
    return uploadFulltextPayload(
      areaId: areaId,
      workId: workId,
      bytes: bytes,
      isPdf: true,
      source: 'manual_upload',
    );
  }

  // --- Living Scientific Questions ---

  Future<List<ScientificQuestion>> listQuestions(String areaId) async {
    final questionRows = await _client
        .from('scientific_questions')
        .select(_questionColumns)
        .eq('area_id', areaId)
        .order('momentum_score', ascending: false)
        .order('updated_at', ascending: false);

    final eventRows = await _client
        .from('question_events')
        .select()
        .eq('area_id', areaId)
        .order('created_at', ascending: false);

    final eventsByQuestion = <String, List<QuestionEvent>>{};
    for (final row in eventRows) {
      final event = QuestionEvent.fromJson(row);
      eventsByQuestion.putIfAbsent(event.questionId, () => <QuestionEvent>[]);
      eventsByQuestion[event.questionId]!.add(event);
    }

    return questionRows.map((Map<String, dynamic> row) {
      final q = ScientificQuestion.fromJson(row);
      return q.copyWith(events: eventsByQuestion[q.id] ?? const <QuestionEvent>[]);
    }).toList();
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

    final payload = <String, dynamic>{
      'user_id': user.id,
      'models': cleanModels,
      'prompts': cleanPrompts,
      if (institutional != null) 'institutional': institutional.toJson(),
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };

    final row = await _client
        .from('user_llm_settings')
        .upsert(
          payload,
          onConflict: 'user_id',
        )
        .select()
        .single();
    return UserLlmSettings.fromJson(row);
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
  }) async {
    final trimmedWorkId = workId?.trim();
    final trimmedTarget = synthesisTarget?.trim();
    final trimmedModelOverride = modelOverride?.trim();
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
