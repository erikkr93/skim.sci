import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/skim_models.dart';
import '../repositories/skim_repository.dart';
import '../services/scan_notification_service.dart';

const String _selectedAreaPrefKey = 'skim_selected_area_id';
const String themeModePrefKey = 'skim_theme_mode';

/// Persisted application theme mode (`system`, `light`, `dark`).
final themeModeProvider =
    StateNotifierProvider<ThemeModeNotifier, ThemeMode>((ref) {
  return ThemeModeNotifier();
});

class ThemeModeNotifier extends StateNotifier<ThemeMode> {
  ThemeModeNotifier() : super(ThemeMode.system) {
    _restore();
  }

  bool _explicitlySet = false;

  static String toStorageValue(ThemeMode mode) {
    return switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    };
  }

  static ThemeMode fromStorageValue(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  Future<void> _restore() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(themeModePrefKey);
    if (saved != null && !_explicitlySet && mounted) {
      state = fromStorageValue(saved);
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _explicitlySet = true;
    state = mode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(themeModePrefKey, toStorageValue(mode));
  }

  Future<void> toggleBrightness(Brightness currentBrightness) async {
    final nextMode = currentBrightness == Brightness.dark
        ? ThemeMode.light
        : ThemeMode.dark;
    await setThemeMode(nextMode);
  }
}

final supabaseClientProvider = Provider<SupabaseClient>((ref) {
  return Supabase.instance.client;
});

final skimRepositoryProvider = Provider<SkimRepository>((ref) {
  return SkimRepository(ref.watch(supabaseClientProvider));
});

final authStateProvider = StreamProvider<AuthState>((ref) {
  return ref.watch(skimRepositoryProvider).authStateChanges;
});

final currentUserProvider = Provider<User?>((ref) {
  // Rebuild whenever auth state changes.
  ref.watch(authStateProvider);
  return ref.watch(skimRepositoryProvider).currentUser;
});

/// Active bottom-nav / rail tab index:
/// 0 = Triage, 1 = Included, 2 = Insights, 3 = Frontier, 4 = Areas.
final activeTabIndexProvider = StateProvider<int>((ref) => 0);

/// Persisted selected scientific area ID.
final selectedAreaIdProvider =
    StateNotifierProvider<SelectedAreaIdNotifier, String?>((ref) {
  return SelectedAreaIdNotifier();
});

class SelectedAreaIdNotifier extends StateNotifier<String?> {
  SelectedAreaIdNotifier() : super(null) {
    _restore();
  }

  Future<void> _restore() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_selectedAreaPrefKey);
    if (saved != null && saved.isNotEmpty && state == null) {
      state = saved;
    }
  }

  Future<void> select(String? areaId) async {
    state = areaId;
    final prefs = await SharedPreferences.getInstance();
    if (areaId == null || areaId.isEmpty) {
      await prefs.remove(_selectedAreaPrefKey);
    } else {
      await prefs.setString(_selectedAreaPrefKey, areaId);
    }
  }
}

final areasProvider = FutureProvider<List<ScientificArea>>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return const <ScientificArea>[];
  return ref.watch(skimRepositoryProvider).listAreas();
});

/// Resolves the currently active area, falling back to the first available area.
final activeAreaProvider = Provider<ScientificArea?>((ref) {
  final areas = ref.watch(areasProvider).valueOrNull ?? const <ScientificArea>[];
  if (areas.isEmpty) return null;
  final selectedId = ref.watch(selectedAreaIdProvider);
  if (selectedId != null) {
    for (final area in areas) {
      if (area.id == selectedId) return area;
    }
  }
  return areas.first;
});

final scanNotificationServiceProvider = Provider<ScanNotificationService>(
  (ref) => ScanNotificationService(),
);

final pendingCountsByAreaProvider =
    FutureProvider<Map<String, int>>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return const <String, int>{};
  return ref.watch(skimRepositoryProvider).fetchPendingCandidateCountsByArea();
});

final triageCandidatesProvider =
    FutureProvider.family<List<AreaCandidate>, String>(
  (ref, String areaId) async {
    return ref.watch(skimRepositoryProvider).listTriageCandidates(areaId);
  },
);

final includedPapersProvider =
    FutureProvider.family<List<IncludedPaperItem>, String>(
  (ref, String areaId) async {
    return ref.watch(skimRepositoryProvider).listIncludedPapers(areaId);
  },
);

final questionsProvider =
    FutureProvider.family<List<ScientificQuestion>, String>(
  (ref, String areaId) async {
    return ref.watch(skimRepositoryProvider).listQuestions(areaId);
  },
);

final areaQuestionsProvider = questionsProvider;

final scanRunsProvider = FutureProvider.family<List<AreaScanRun>, String>(
  (ref, String areaId) async {
    return ref.watch(skimRepositoryProvider).listScanRuns(areaId);
  },
);

final seedPapersProvider = FutureProvider.family<List<AreaCandidate>, String>(
  (ref, String areaId) async {
    return ref.watch(skimRepositoryProvider).listSeedPapers(areaId);
  },
);

final excludedPapersProvider =
    FutureProvider.family<List<AreaCandidate>, String>(
  (ref, String areaId) async {
    return ref.watch(skimRepositoryProvider).listExcludedPapers(areaId);
  },
);

final extractionQuestionsProvider =
    FutureProvider.family<List<AreaExtractionQuestion>, String>(
  (ref, String areaId) async {
    return ref
        .watch(skimRepositoryProvider)
        .listExtractionQuestions(areaId);
  },
);

final paperQuestionAnswersProvider =
    FutureProvider.family<List<PaperQuestionAnswer>, String>(
  (ref, String areaId) async {
    return ref
        .watch(skimRepositoryProvider)
        .listPaperQuestionAnswers(areaId);
  },
);

final synthesisQuestionsProvider =
    FutureProvider.family<List<AreaSynthesisQuestion>, String>(
  (ref, String areaId) async {
    return ref
        .watch(skimRepositoryProvider)
        .listSynthesisQuestions(areaId);
  },
);

final synthesisAnswersProvider =
    FutureProvider.family<Map<String, AreaSynthesisAnswer>, String>(
  (ref, String areaId) async {
    return ref
        .watch(skimRepositoryProvider)
        .listLatestSynthesisAnswers(areaId);
  },
);

final userLlmSettingsProvider = FutureProvider<UserLlmSettings>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return UserLlmSettings.empty();
  return ref.watch(skimRepositoryProvider).getUserLlmSettings();
});

final institutionalSettingsProvider =
    Provider<InstitutionalAccessSettings>((ref) {
  return ref.watch(userLlmSettingsProvider).valueOrNull?.institutional ??
      const InstitutionalAccessSettings();
});

const String _tdmElsevierApiKeyPref = 'skim_tdm_elsevier_api_key';
const String _tdmElsevierInstTokenPref = 'skim_tdm_elsevier_inst_token';
const String _tdmWileyTokenPref = 'skim_tdm_wiley_tdm_token';
const String _tdmSpringerApiKeyPref = 'skim_tdm_springer_api_key';

/// Publisher TDM API credentials stored strictly on the local device via
/// `SharedPreferences`. Never uploaded to Supabase.
class LocalTdmCredentials {
  const LocalTdmCredentials({
    this.elsevierApiKey = '',
    this.elsevierInstToken = '',
    this.wileyTdmToken = '',
    this.springerApiKey = '',
  });

  final String elsevierApiKey;
  final String elsevierInstToken;
  final String wileyTdmToken;
  final String springerApiKey;

  bool get hasAnyKey =>
      elsevierApiKey.trim().isNotEmpty ||
      elsevierInstToken.trim().isNotEmpty ||
      wileyTdmToken.trim().isNotEmpty ||
      springerApiKey.trim().isNotEmpty;

  LocalTdmCredentials copyWith({
    String? elsevierApiKey,
    String? elsevierInstToken,
    String? wileyTdmToken,
    String? springerApiKey,
  }) {
    return LocalTdmCredentials(
      elsevierApiKey: elsevierApiKey ?? this.elsevierApiKey,
      elsevierInstToken: elsevierInstToken ?? this.elsevierInstToken,
      wileyTdmToken: wileyTdmToken ?? this.wileyTdmToken,
      springerApiKey: springerApiKey ?? this.springerApiKey,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is LocalTdmCredentials &&
        other.elsevierApiKey == elsevierApiKey &&
        other.elsevierInstToken == elsevierInstToken &&
        other.wileyTdmToken == wileyTdmToken &&
        other.springerApiKey == springerApiKey;
  }

  @override
  int get hashCode => Object.hash(
        elsevierApiKey,
        elsevierInstToken,
        wileyTdmToken,
        springerApiKey,
      );
}

class LocalTdmCredentialsNotifier extends StateNotifier<LocalTdmCredentials> {
  LocalTdmCredentialsNotifier() : super(const LocalTdmCredentials()) {
    _restore();
  }

  bool _explicitlySet = false;

  Future<void> _restore() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted || _explicitlySet) return;
    state = LocalTdmCredentials(
      elsevierApiKey: prefs.getString(_tdmElsevierApiKeyPref)?.trim() ?? '',
      elsevierInstToken:
          prefs.getString(_tdmElsevierInstTokenPref)?.trim() ?? '',
      wileyTdmToken: prefs.getString(_tdmWileyTokenPref)?.trim() ?? '',
      springerApiKey: prefs.getString(_tdmSpringerApiKeyPref)?.trim() ?? '',
    );
  }

  Future<void> _writeOrRemove(
    SharedPreferences prefs,
    String key,
    String value,
  ) async {
    if (value.isEmpty) {
      await prefs.remove(key);
    } else {
      await prefs.setString(key, value);
    }
  }

  Future<void> save(LocalTdmCredentials next) async {
    _explicitlySet = true;
    final clean = LocalTdmCredentials(
      elsevierApiKey: next.elsevierApiKey.trim(),
      elsevierInstToken: next.elsevierInstToken.trim(),
      wileyTdmToken: next.wileyTdmToken.trim(),
      springerApiKey: next.springerApiKey.trim(),
    );
    state = clean;
    final prefs = await SharedPreferences.getInstance();
    await _writeOrRemove(prefs, _tdmElsevierApiKeyPref, clean.elsevierApiKey);
    await _writeOrRemove(
      prefs,
      _tdmElsevierInstTokenPref,
      clean.elsevierInstToken,
    );
    await _writeOrRemove(prefs, _tdmWileyTokenPref, clean.wileyTdmToken);
    await _writeOrRemove(prefs, _tdmSpringerApiKeyPref, clean.springerApiKey);
  }

  Future<void> clear() async {
    _explicitlySet = true;
    state = const LocalTdmCredentials();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tdmElsevierApiKeyPref);
    await prefs.remove(_tdmElsevierInstTokenPref);
    await prefs.remove(_tdmWileyTokenPref);
    await prefs.remove(_tdmSpringerApiKeyPref);
  }
}

final localTdmCredentialsProvider =
    StateNotifierProvider<LocalTdmCredentialsNotifier, LocalTdmCredentials>(
  (ref) => LocalTdmCredentialsNotifier(),
);

class ChatSessionsQuery {
  const ChatSessionsQuery({
    required this.areaId,
    this.chatKind = 'insights',
  });

  final String areaId;
  final String chatKind;

  @override
  bool operator ==(Object other) {
    return other is ChatSessionsQuery &&
        other.areaId == areaId &&
        other.chatKind == chatKind;
  }

  @override
  int get hashCode => Object.hash(areaId, chatKind);
}

final areaChatSessionsProvider =
    FutureProvider.family<List<AreaChatSession>, ChatSessionsQuery>(
  (ref, ChatSessionsQuery query) async {
    return ref.watch(skimRepositoryProvider).listChatSessions(
          query.areaId,
          chatKind: query.chatKind,
        );
  },
);

final chatSessionsProvider =
    FutureProvider.family<List<AreaChatSession>, String>(
  (ref, String areaId) async {
    return ref
        .watch(skimRepositoryProvider)
        .listChatSessions(areaId, chatKind: 'insights');
  },
);

final chatMessagesProvider =
    FutureProvider.family<List<AreaChatMessage>, String>(
  (ref, String sessionId) async {
    return ref.watch(skimRepositoryProvider).listChatMessages(sessionId);
  },
);

class PaperRelationsQuery {
  const PaperRelationsQuery({required this.areaId, required this.workId});

  final String areaId;
  final String workId;

  @override
  bool operator ==(Object other) {
    return other is PaperRelationsQuery &&
        other.areaId == areaId &&
        other.workId == workId;
  }

  @override
  int get hashCode => Object.hash(areaId, workId);
}

final paperRelationsProvider =
    FutureProvider.family<List<PaperRelation>, PaperRelationsQuery>(
  (ref, PaperRelationsQuery query) async {
    return ref.watch(skimRepositoryProvider).listRelationsForWork(
          areaId: query.areaId,
          workId: query.workId,
        );
  },
);

final selectedPaperWorkIdProvider = StateProvider<String?>((ref) => null);

enum PipelineJobKind {
  scan,
  runDaily,
  analyze,
  synthesize;

  static PipelineJobKind fromMode(String mode) {
    return switch (mode.trim().toLowerCase()) {
      'scan' => PipelineJobKind.scan,
      'analyze' => PipelineJobKind.analyze,
      'synthesize' => PipelineJobKind.synthesize,
      _ => PipelineJobKind.runDaily,
    };
  }
}

@immutable
class ActivePipelineJob {
  const ActivePipelineJob({
    required this.id,
    required this.areaId,
    required this.areaName,
    required this.kind,
    required this.label,
    required this.startedAt,
    this.workId,
    this.synthesisTarget,
    this.workflowUrl,
    this.completedAt,
    this.completionSummary,
  });

  final String id;
  final String areaId;
  final String areaName;
  final PipelineJobKind kind;
  final String label;
  final DateTime startedAt;
  final String? workId;
  final String? synthesisTarget;
  final String? workflowUrl;
  final DateTime? completedAt;
  final String? completionSummary;

  bool get isCompleted => completedAt != null;
  bool get isRunning => completedAt == null;
  bool get isScanLike =>
      kind == PipelineJobKind.scan || kind == PipelineJobKind.runDaily;
  bool get isAnalyzeLike =>
      kind == PipelineJobKind.analyze || kind == PipelineJobKind.runDaily;
  bool get isSynthesize => kind == PipelineJobKind.synthesize;

  ActivePipelineJob copyWith({
    DateTime? completedAt,
    String? completionSummary,
  }) {
    return ActivePipelineJob(
      id: id,
      areaId: areaId,
      areaName: areaName,
      kind: kind,
      label: label,
      startedAt: startedAt,
      workId: workId,
      synthesisTarget: synthesisTarget,
      workflowUrl: workflowUrl,
      completedAt: completedAt ?? this.completedAt,
      completionSummary: completionSummary ?? this.completionSummary,
    );
  }
}

class _JobBaseline {
  const _JobBaseline({
    this.lastScannedAt,
    this.latestScanRunId,
    this.latestScanRunStatus,
    this.pendingTriageCount = 0,
    this.queuedAnalysisCount = 0,
    this.processingAnalysisCount = 0,
    this.maxAnalysisUpdatedAt,
    this.targetWorkStatus,
    this.targetWorkUpdatedAt,
    this.maxSynthesisGeneratedAt,
    this.maxQuestionUpdatedAt,
    this.questionEventCount = 0,
    this.maxQuestionEventCreatedAt,
  });

  final DateTime? lastScannedAt;
  final String? latestScanRunId;
  final ScanRunStatus? latestScanRunStatus;
  final int pendingTriageCount;
  final int queuedAnalysisCount;
  final int processingAnalysisCount;
  final DateTime? maxAnalysisUpdatedAt;
  final AnalysisStatus? targetWorkStatus;
  final DateTime? targetWorkUpdatedAt;
  final DateTime? maxSynthesisGeneratedAt;
  final DateTime? maxQuestionUpdatedAt;
  final int questionEventCount;
  final DateTime? maxQuestionEventCreatedAt;
}

class PipelineActivityNotifier
    extends StateNotifier<Map<String, ActivePipelineJob>> {
  PipelineActivityNotifier(this._ref)
      : super(const <String, ActivePipelineJob>{});

  static const Duration pollInterval = Duration(seconds: 6);
  static const Duration jobTimeout = Duration(minutes: 8);
  static const Duration completedRetention = Duration(seconds: 10);

  final Ref _ref;
  final Map<String, _JobBaseline> _baselines = <String, _JobBaseline>{};
  final Map<String, Timer> _cleanupTimers = <String, Timer>{};
  Timer? _pollTimer;
  bool _pollInFlight = false;
  int _jobSeq = 0;

  void recordLaunch({
    required String areaId,
    required String areaName,
    required String mode,
    String? label,
    String? workId,
    String? synthesisTarget,
    Map<String, dynamic>? dispatchResponse,
  }) {
    final kind = PipelineJobKind.fromMode(mode);
    final rawUrl = dispatchResponse?['workflow_url']?.toString().trim();
    final workflowUrl = (rawUrl != null && rawUrl.isNotEmpty) ? rawUrl : null;
    final cleanLabel = label?.trim();
    final effectiveLabel = (cleanLabel != null && cleanLabel.isNotEmpty)
        ? cleanLabel
        : _defaultLabel(
            kind: kind,
            workId: workId,
            synthesisTarget: synthesisTarget,
          );
    final now = DateTime.now().toUtc();
    _jobSeq += 1;

    _cleanupTimers.remove(areaId)?.cancel();
    _baselines[areaId] = _captureBaseline(areaId, workId: workId);

    final job = ActivePipelineJob(
      id: '${areaId}_${now.microsecondsSinceEpoch}_$_jobSeq',
      areaId: areaId,
      areaName: areaName,
      kind: kind,
      label: effectiveLabel,
      startedAt: now,
      workId: workId,
      synthesisTarget: synthesisTarget,
      workflowUrl: workflowUrl,
    );

    state = <String, ActivePipelineJob>{
      ...state,
      areaId: job,
    };
    _ensurePollTimer();
  }

  void dismissAreaJob(String areaId) {
    _cleanupTimers.remove(areaId)?.cancel();
    _baselines.remove(areaId);
    if (!state.containsKey(areaId)) {
      _stopPollTimerIfIdle();
      return;
    }
    final next = Map<String, ActivePipelineJob>.from(state)..remove(areaId);
    state = next;
    _stopPollTimerIfIdle();
  }

  String _defaultLabel({
    required PipelineJobKind kind,
    String? workId,
    String? synthesisTarget,
  }) {
    return switch (kind) {
      PipelineJobKind.scan => 'Scanning literature',
      PipelineJobKind.runDaily => 'Running daily pipeline',
      PipelineJobKind.analyze =>
        workId != null ? 'Analyzing paper' : 'Analyzing included papers',
      PipelineJobKind.synthesize =>
        switch (synthesisTarget?.trim().toLowerCase()) {
          'insights' => 'Synthesizing insights',
          'frontier' => 'Updating frontier questions',
          _ => 'Synthesizing insights & frontier',
        },
    };
  }

  _JobBaseline _captureBaseline(String areaId, {String? workId}) {
    DateTime? lastScannedAt;
    String? latestScanRunId;
    ScanRunStatus? latestScanRunStatus;
    var pendingTriageCount = 0;
    var queuedAnalysisCount = 0;
    var processingAnalysisCount = 0;
    DateTime? maxAnalysisUpdatedAt;
    AnalysisStatus? targetWorkStatus;
    DateTime? targetWorkUpdatedAt;
    DateTime? maxSynthesisGeneratedAt;
    DateTime? maxQuestionUpdatedAt;
    var questionEventCount = 0;
    DateTime? maxQuestionEventCreatedAt;

    try {
      final areas =
          _ref.read(areasProvider).valueOrNull ?? const <ScientificArea>[];
      for (final area in areas) {
        if (area.id == areaId) {
          lastScannedAt = area.lastScannedAt?.toUtc();
          break;
        }
      }
    } catch (_) {}

    try {
      final runs = _ref.read(scanRunsProvider(areaId)).valueOrNull ??
          const <AreaScanRun>[];
      final latestRun = _latestScanRun(runs);
      latestScanRunId = latestRun?.id;
      latestScanRunStatus = latestRun?.status;
    } catch (_) {}

    try {
      pendingTriageCount =
          _ref.read(triageCandidatesProvider(areaId)).valueOrNull?.length ?? 0;
    } catch (_) {}

    try {
      final included = _ref.read(includedPapersProvider(areaId)).valueOrNull ??
          const <IncludedPaperItem>[];
      for (final item in included) {
        final status = item.analysisStatus;
        if (status == AnalysisStatus.queued) queuedAnalysisCount += 1;
        if (status == AnalysisStatus.processing) processingAnalysisCount += 1;
        final updated = item.analysis?.updatedAt.toUtc();
        if (updated != null &&
            (maxAnalysisUpdatedAt == null ||
                updated.isAfter(maxAnalysisUpdatedAt))) {
          maxAnalysisUpdatedAt = updated;
        }
        if (workId != null && item.workId == workId) {
          targetWorkStatus = status;
          targetWorkUpdatedAt = updated;
        }
      }
    } catch (_) {}

    try {
      final answers = _ref.read(synthesisAnswersProvider(areaId)).valueOrNull ??
          const <String, AreaSynthesisAnswer>{};
      for (final answer in answers.values) {
        final generated = answer.generatedAt.toUtc();
        if (maxSynthesisGeneratedAt == null ||
            generated.isAfter(maxSynthesisGeneratedAt)) {
          maxSynthesisGeneratedAt = generated;
        }
      }
    } catch (_) {}

    try {
      final questions = _ref.read(questionsProvider(areaId)).valueOrNull ??
          const <ScientificQuestion>[];
      for (final question in questions) {
        final updated = question.updatedAt.toUtc();
        if (maxQuestionUpdatedAt == null ||
            updated.isAfter(maxQuestionUpdatedAt)) {
          maxQuestionUpdatedAt = updated;
        }
        questionEventCount += question.events.length;
        for (final event in question.events) {
          final created = event.createdAt.toUtc();
          if (maxQuestionEventCreatedAt == null ||
              created.isAfter(maxQuestionEventCreatedAt)) {
            maxQuestionEventCreatedAt = created;
          }
        }
      }
    } catch (_) {}

    return _JobBaseline(
      lastScannedAt: lastScannedAt,
      latestScanRunId: latestScanRunId,
      latestScanRunStatus: latestScanRunStatus,
      pendingTriageCount: pendingTriageCount,
      queuedAnalysisCount: queuedAnalysisCount,
      processingAnalysisCount: processingAnalysisCount,
      maxAnalysisUpdatedAt: maxAnalysisUpdatedAt,
      targetWorkStatus: targetWorkStatus,
      targetWorkUpdatedAt: targetWorkUpdatedAt,
      maxSynthesisGeneratedAt: maxSynthesisGeneratedAt,
      maxQuestionUpdatedAt: maxQuestionUpdatedAt,
      questionEventCount: questionEventCount,
      maxQuestionEventCreatedAt: maxQuestionEventCreatedAt,
    );
  }

  void _ensurePollTimer() {
    if (_pollTimer != null) return;
    _pollTimer = Timer.periodic(pollInterval, (_) {
      unawaited(_pollActiveJobs());
    });
  }

  void _stopPollTimerIfIdle() {
    final hasRunning = state.values.any((ActivePipelineJob j) => j.isRunning);
    if (!hasRunning) {
      _pollTimer?.cancel();
      _pollTimer = null;
    }
  }

  bool _hasAuthenticatedUser() {
    try {
      return _ref.read(currentUserProvider) != null;
    } catch (_) {
      return false;
    }
  }

  void _completeJob(ActivePipelineJob job, String summary, DateTime now) {
    if (!mounted) return;
    final current = state[job.areaId];
    if (current == null || current.id != job.id || current.isCompleted) {
      return;
    }
    state = <String, ActivePipelineJob>{
      ...state,
      job.areaId: current.copyWith(
        completedAt: now,
        completionSummary: summary,
      ),
    };
    _baselines.remove(job.areaId);
    _cleanupTimers.remove(job.areaId)?.cancel();
    _cleanupTimers[job.areaId] = Timer(completedRetention, () {
      if (!mounted) return;
      final latest = state[job.areaId];
      if (latest != null && latest.id == job.id && latest.isCompleted) {
        final next = Map<String, ActivePipelineJob>.from(state)
          ..remove(job.areaId);
        state = next;
      }
      _cleanupTimers.remove(job.areaId);
    });
    _stopPollTimerIfIdle();
  }

  AreaScanRun? _latestScanRun(List<AreaScanRun> runs) {
    if (runs.isEmpty) return null;
    var best = runs.first;
    for (final run in runs.skip(1)) {
      if (run.startedAt.toUtc().isAfter(best.startedAt.toUtc())) {
        best = run;
      }
    }
    return best;
  }

  Future<void> _pollActiveJobs() async {
    if (!mounted || _pollInFlight) return;
    final runningJobs =
        state.values.where((ActivePipelineJob j) => j.isRunning).toList();
    if (runningJobs.isEmpty) {
      _stopPollTimerIfIdle();
      return;
    }

    _pollInFlight = true;
    try {
      final now = DateTime.now().toUtc();
      for (final job in runningJobs) {
        if (!mounted) return;
        final current = state[job.areaId];
        if (current == null || current.id != job.id || current.isCompleted) {
          continue;
        }
        if (now.difference(job.startedAt.toUtc()) >= jobTimeout) {
          _completeJob(
            job,
            'Still finishing in background — tap Refresh to check',
            now,
          );
          continue;
        }
        if (!_hasAuthenticatedUser()) {
          continue;
        }
        final baseline = _baselines[job.areaId] ?? const _JobBaseline();
        await _checkJobProgress(job, baseline, now);
      }
    } finally {
      _pollInFlight = false;
      if (mounted) {
        _stopPollTimerIfIdle();
      }
    }
  }

  Future<void> _checkJobProgress(
    ActivePipelineJob job,
    _JobBaseline baseline,
    DateTime now,
  ) async {
    SkimRepository repo;
    try {
      repo = _ref.read(skimRepositoryProvider);
    } catch (_) {
      return;
    }

    try {
      if (job.isScanLike) {
        await _pollScanJob(repo, job, baseline, now);
      } else if (job.kind == PipelineJobKind.analyze) {
        await _pollAnalyzeJob(repo, job, baseline, now);
      } else if (job.isSynthesize) {
        await _pollSynthesizeJob(repo, job, baseline, now);
      }
    } catch (_) {
      // Transient fetch failures should not crash polling or clear active jobs.
    }
  }

  Future<void> _pollScanJob(
    SkimRepository repo,
    ActivePipelineJob job,
    _JobBaseline baseline,
    DateTime now,
  ) async {
    final areaId = job.areaId;
    final areas = await repo.listAreas();
    final runs = await repo.listScanRuns(areaId);
    final candidates = await repo.listTriageCandidates(areaId);
    if (!mounted) return;

    _ref.invalidate(areasProvider);
    _ref.invalidate(scanRunsProvider(areaId));
    _ref.invalidate(triageCandidatesProvider(areaId));
    _ref.invalidate(pendingCountsByAreaProvider);
    _ref.invalidate(seedPapersProvider(areaId));
    _ref.invalidate(includedPapersProvider(areaId));

    ScientificArea? updatedArea;
    for (final area in areas) {
      if (area.id == areaId) {
        updatedArea = area;
        break;
      }
    }

    final skewStart = job.startedAt.toUtc().subtract(
          const Duration(seconds: 30),
        );
    AreaScanRun? finishedRun;
    for (final run in runs) {
      if (run.status == ScanRunStatus.running) continue;
      final startedNearLaunch = !run.startedAt.toUtc().isBefore(skewStart);
      final isNewRun = run.id != baseline.latestScanRunId;
      final transitionedFromRunning =
          baseline.latestScanRunId == run.id &&
              baseline.latestScanRunStatus == ScanRunStatus.running;
      if ((startedNearLaunch && isNewRun) || transitionedFromRunning) {
        if (finishedRun == null ||
            run.startedAt.toUtc().isAfter(finishedRun.startedAt.toUtc())) {
          finishedRun = run;
        }
      }
    }

    final areaScannedAdvanced = updatedArea?.lastScannedAt != null &&
        (baseline.lastScannedAt == null ||
            updatedArea!.lastScannedAt!
                .toUtc()
                .isAfter(baseline.lastScannedAt!));

    if (finishedRun != null || areaScannedAdvanced) {
      if (job.kind == PipelineJobKind.runDaily) {
        _ref.invalidate(paperQuestionAnswersProvider(areaId));
        _ref.invalidate(paperRelationsProvider);
        _ref.invalidate(synthesisAnswersProvider(areaId));
        _ref.invalidate(questionsProvider(areaId));
      }

      if (finishedRun != null && finishedRun.status == ScanRunStatus.failed) {
        final err = finishedRun.errorMessage?.trim();
        final summary = (err != null && err.isNotEmpty)
            ? 'Scan failed · $err'
            : 'Scan failed';
        _completeJob(job, summary, now);
        return;
      }

      final deltaCandidates = candidates.length - baseline.pendingTriageCount;
      final addedCount = finishedRun != null && finishedRun.candidatesAdded > 0
          ? finishedRun.candidatesAdded
          : (deltaCandidates > 0 ? deltaCandidates : 0);
      final summary = addedCount > 0
          ? 'Scan complete · +$addedCount '
              '${addedCount == 1 ? 'candidate' : 'candidates'} ready for triage'
          : 'Scan finished';
      _completeJob(job, summary, now);

      try {
        final user = _ref.read(currentUserProvider);
        if (user != null) {
          unawaited(
            _ref.read(scanNotificationServiceProvider).checkNow(
                  repo: repo,
                  userId: user.id,
                ),
          );
        }
      } catch (_) {}
    }
  }

  Future<void> _pollAnalyzeJob(
    SkimRepository repo,
    ActivePipelineJob job,
    _JobBaseline baseline,
    DateTime now,
  ) async {
    final areaId = job.areaId;
    final included = await repo.listIncludedPapers(areaId);
    if (!mounted) return;

    _ref.invalidate(includedPapersProvider(areaId));
    _ref.invalidate(paperQuestionAnswersProvider(areaId));
    if (job.workId != null) {
      _ref.invalidate(
        paperRelationsProvider(
          PaperRelationsQuery(areaId: areaId, workId: job.workId!),
        ),
      );
    } else {
      _ref.invalidate(paperRelationsProvider);
    }

    final startedUtc = job.startedAt.toUtc();
    if (job.workId != null) {
      IncludedPaperItem? target;
      for (final item in included) {
        if (item.workId == job.workId) {
          target = item;
          break;
        }
      }
      final analysis = target?.analysis;
      if (analysis != null &&
          analysis.updatedAt.toUtc().isAfter(startedUtc) &&
          (analysis.status == AnalysisStatus.completed ||
              analysis.status == AnalysisStatus.failed)) {
        final summary = analysis.status == AnalysisStatus.failed
            ? 'Analysis failed'
            : 'Analysis complete';
        _completeJob(job, summary, now);
      }
      return;
    }

    var processingCount = 0;
    var queuedCount = 0;
    var updatedAfterStartCount = 0;
    for (final item in included) {
      final status = item.analysisStatus;
      if (status == AnalysisStatus.processing) processingCount += 1;
      if (status == AnalysisStatus.queued) queuedCount += 1;
      final updated = item.analysis?.updatedAt.toUtc();
      if (updated != null && updated.isAfter(startedUtc)) {
        updatedAfterStartCount += 1;
      }
    }

    final queuedSettled =
        queuedCount == 0 || queuedCount < baseline.queuedAnalysisCount;
    if (updatedAfterStartCount > 0 && processingCount == 0 && queuedSettled) {
      final summary = updatedAfterStartCount == 1
          ? 'Analysis complete · 1 paper updated'
          : 'Analysis complete · $updatedAfterStartCount papers updated';
      _completeJob(job, summary, now);
    }
  }

  Future<void> _pollSynthesizeJob(
    SkimRepository repo,
    ActivePipelineJob job,
    _JobBaseline baseline,
    DateTime now,
  ) async {
    final areaId = job.areaId;
    final target = job.synthesisTarget?.trim().toLowerCase();
    final wantsInsights =
        target == null || target.isEmpty || target == 'all' || target == 'insights';
    final wantsFrontier =
        target == null || target.isEmpty || target == 'all' || target == 'frontier';
    final startedUtc = job.startedAt.toUtc();

    var insightsDone = !wantsInsights;
    var frontierDone = !wantsFrontier;

    if (wantsInsights) {
      final answers = await repo.listLatestSynthesisAnswers(areaId);
      if (!mounted) return;
      _ref.invalidate(synthesisAnswersProvider(areaId));
      for (final answer in answers.values) {
        if (answer.generatedAt.toUtc().isAfter(startedUtc)) {
          insightsDone = true;
          break;
        }
      }
    }

    if (wantsFrontier) {
      final questions = await repo.listQuestions(areaId);
      if (!mounted) return;
      _ref.invalidate(questionsProvider(areaId));
      for (final question in questions) {
        if (question.updatedAt.toUtc().isAfter(startedUtc)) {
          frontierDone = true;
          break;
        }
        for (final event in question.events) {
          if (event.createdAt.toUtc().isAfter(startedUtc)) {
            frontierDone = true;
            break;
          }
        }
        if (frontierDone) break;
      }
    }

    if (insightsDone && frontierDone) {
      final summary = switch ((wantsInsights, wantsFrontier)) {
        (true, true) => 'Insights & frontier updated',
        (true, false) => 'Insights updated',
        _ => 'Frontier questions updated',
      };
      _completeJob(job, summary, now);
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _pollTimer = null;
    for (final timer in _cleanupTimers.values) {
      timer.cancel();
    }
    _cleanupTimers.clear();
    _baselines.clear();
    super.dispose();
  }
}

final pipelineActivityProvider = StateNotifierProvider<
    PipelineActivityNotifier, Map<String, ActivePipelineJob>>(
  (ref) => PipelineActivityNotifier(ref),
);

final areaPipelineJobProvider =
    Provider.family<ActivePipelineJob?, String>((ref, String areaId) {
  return ref.watch(pipelineActivityProvider)[areaId];
});
