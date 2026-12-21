import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/skim_models.dart';
import '../repositories/skim_repository.dart';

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
