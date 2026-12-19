import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/skim_models.dart';
import '../repositories/skim_repository.dart';

const String _selectedAreaPrefKey = 'skim_selected_area_id';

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
/// 0 = Triage, 1 = Included, 2 = Questions, 3 = Areas.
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

final chatSessionsProvider =
    FutureProvider.family<List<AreaChatSession>, String>(
  (ref, String areaId) async {
    return ref.watch(skimRepositoryProvider).listChatSessions(areaId);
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
