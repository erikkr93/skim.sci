import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

import '../models/skim_models.dart';
import 'scan_notification_models.dart';

/// SharedPreferences keys used by both foreground and background isolates.
abstract final class ScanNotificationPrefKeys {
  static const String enabled = 'skim_scan_notif_enabled';
  static const String includeZero = 'skim_scan_notif_include_zero';
  static const String initializedUserId = 'skim_scan_notif_initialized_user_id';
  static const String seenRunIds = 'skim_scan_notif_seen_run_ids';
  static const String lastCheckedAt = 'skim_scan_notif_last_checked_at';
  static const String permissionPrompted = 'skim_scan_notif_perm_prompted';
  static const String cachedSupabaseUrl = 'skim_cached_supabase_url';
  static const String cachedSupabaseAnonKey = 'skim_cached_supabase_anon_key';
}

/// Pure Dart evaluator for scan-completion detection, cross-isolate
/// deduplication, and notification copy formatting.
class ScanNotificationEvaluator {
  const ScanNotificationEvaluator._();

  static const int maxTrackedRunIds = 200;

  static Future<void> reloadQuietly(SharedPreferences prefs) async {
    try {
      await prefs.reload();
    } catch (_) {
      // Some in-memory test fakes do not implement reload().
    }
  }

  static Future<void> cacheSupabaseConfig({
    required SharedPreferences prefs,
    required String url,
    required String anonKey,
  }) async {
    final cleanUrl = url.trim();
    final cleanKey = anonKey.trim();
    if (cleanUrl.isNotEmpty) {
      await prefs.setString(ScanNotificationPrefKeys.cachedSupabaseUrl, cleanUrl);
    }
    if (cleanKey.isNotEmpty) {
      await prefs.setString(
        ScanNotificationPrefKeys.cachedSupabaseAnonKey,
        cleanKey,
      );
    }
  }

  static bool isEnabled(SharedPreferences prefs) {
    return prefs.getBool(ScanNotificationPrefKeys.enabled) ?? true;
  }

  static bool shouldNotifyOnZeroNew(SharedPreferences prefs) {
    return prefs.getBool(ScanNotificationPrefKeys.includeZero) ?? true;
  }

  static DateTime? getLastCheckedAt(SharedPreferences prefs) {
    final raw = prefs.getString(ScanNotificationPrefKeys.lastCheckedAt);
    if (raw == null || raw.trim().isEmpty) return null;
    return DateTime.tryParse(raw.trim());
  }

  static List<String> _trimSeenIds(Iterable<String> ids) {
    final seen = <String>{};
    final ordered = <String>[];
    for (final raw in ids) {
      final clean = raw.trim();
      if (clean.isEmpty || !seen.add(clean)) continue;
      ordered.add(clean);
    }
    if (ordered.length <= maxTrackedRunIds) return ordered;
    return ordered.sublist(ordered.length - maxTrackedRunIds);
  }

  /// Evaluates completed scan runs against persisted state and returns a
  /// notification message if one or more new scans finished since the last check.
  ///
  /// On the first run for [userId], historical completed runs are seeded as the
  /// baseline and `null` is returned so existing history never triggers alerts.
  static Future<ScanNotificationMessage?> evaluateAndPersist({
    required SharedPreferences prefs,
    required String userId,
    required List<ScientificArea> areas,
    required List<AreaScanRun> completedRuns,
    required Map<String, int> pendingCountsByArea,
    DateTime? now,
    bool reloadBeforeRead = true,
  }) async {
    if (reloadBeforeRead) {
      await reloadQuietly(prefs);
    }

    final cleanUserId = userId.trim();
    if (cleanUserId.isEmpty) return null;

    final nowUtc = (now ?? DateTime.now()).toUtc();
    final areaById = <String, ScientificArea>{
      for (final area in areas) area.id: area,
    };

    final userCompletedRuns = completedRuns
        .where(
          (AreaScanRun run) =>
              run.status == ScanRunStatus.completed &&
              areaById.containsKey(run.areaId),
        )
        .toList();

    final initializedUser =
        prefs.getString(ScanNotificationPrefKeys.initializedUserId)?.trim();
    if (initializedUser != cleanUserId) {
      final baselineIds = _trimSeenIds(
        userCompletedRuns.map((AreaScanRun r) => r.id),
      );
      await prefs.setString(
        ScanNotificationPrefKeys.initializedUserId,
        cleanUserId,
      );
      await prefs.setStringList(
        ScanNotificationPrefKeys.seenRunIds,
        baselineIds,
      );
      await prefs.setString(
        ScanNotificationPrefKeys.lastCheckedAt,
        nowUtc.toIso8601String(),
      );
      return null;
    }

    final previousSeen =
        prefs.getStringList(ScanNotificationPrefKeys.seenRunIds) ??
            const <String>[];
    final previousSeenSet = previousSeen.toSet();
    final newRuns = userCompletedRuns
        .where((AreaScanRun run) => !previousSeenSet.contains(run.id))
        .toList();

    // Always persist seen run IDs + check timestamp before returning a message
    // so concurrent foreground/background isolates cannot double-notify.
    final updatedSeen = _trimSeenIds(<String>[
      ...previousSeen,
      ...newRuns.map((AreaScanRun r) => r.id),
    ]);
    await prefs.setStringList(
      ScanNotificationPrefKeys.seenRunIds,
      updatedSeen,
    );
    await prefs.setString(
      ScanNotificationPrefKeys.lastCheckedAt,
      nowUtc.toIso8601String(),
    );

    if (newRuns.isEmpty || !isEnabled(prefs)) {
      return null;
    }

    return buildMessageForRuns(
      newRuns: newRuns,
      areaById: areaById,
      pendingCountsByArea: pendingCountsByArea,
      notifyOnZeroNew: shouldNotifyOnZeroNew(prefs),
    );
  }

  /// Pure message formatter for newly completed scan runs.
  static ScanNotificationMessage? buildMessageForRuns({
    required List<AreaScanRun> newRuns,
    required Map<String, ScientificArea> areaById,
    required Map<String, int> pendingCountsByArea,
    required bool notifyOnZeroNew,
    int notificationId = ScanNotificationMessage.scanSummaryNotificationId,
  }) {
    if (newRuns.isEmpty) return null;

    var newAddedTotal = 0;
    final addedByArea = <String, int>{};
    final latestTimestampByArea = <String, DateTime>{};

    for (final run in newRuns) {
      final added = math.max(0, run.candidatesAdded);
      newAddedTotal += added;
      addedByArea[run.areaId] = (addedByArea[run.areaId] ?? 0) + added;
      final runTime = (run.finishedAt ?? run.startedAt).toUtc();
      final existingTime = latestTimestampByArea[run.areaId];
      if (existingTime == null || runTime.isAfter(existingTime)) {
        latestTimestampByArea[run.areaId] = runTime;
      }
    }

    if (newAddedTotal == 0 && !notifyOnZeroNew) {
      return null;
    }

    final scannedAreaIds = addedByArea.keys.toList();
    scannedAreaIds.sort((String a, String b) {
      final pendingA = pendingCountsByArea[a] ?? 0;
      final pendingB = pendingCountsByArea[b] ?? 0;
      final byPending = pendingB.compareTo(pendingA);
      if (byPending != 0) return byPending;

      final addedA = addedByArea[a] ?? 0;
      final addedB = addedByArea[b] ?? 0;
      final byAdded = addedB.compareTo(addedA);
      if (byAdded != 0) return byAdded;

      final timeA = latestTimestampByArea[a] ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final timeB = latestTimestampByArea[b] ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      return timeB.compareTo(timeA);
    });

    final targetAreaId = scannedAreaIds.first;
    final totalPendingAllAreas = pendingCountsByArea.values.fold<int>(
      0,
      (int sum, int count) => sum + math.max(0, count),
    );

    if (scannedAreaIds.length == 1) {
      final areaId = scannedAreaIds.first;
      final areaName = areaById[areaId]?.name.trim().isNotEmpty == true
          ? areaById[areaId]!.name.trim()
          : 'Research area';
      final areaPendingCount = pendingCountsByArea[areaId] ?? 0;

      final String title;
      final String body;
      if (newAddedTotal > 0) {
        final paperWord = newAddedTotal == 1 ? 'paper' : 'papers';
        title = '$newAddedTotal new $paperWord awaiting decision';
        body = areaPendingCount > newAddedTotal
            ? '$areaName · $areaPendingCount total awaiting triage'
            : '$areaName · Tap to triage';
      } else if (areaPendingCount > 0) {
        final paperWord = areaPendingCount == 1 ? 'paper' : 'papers';
        title = 'Scan complete · $areaPendingCount $paperWord awaiting decision';
        body = '$areaName · 0 new added, $areaPendingCount earlier in queue';
      } else {
        title = 'Scan complete · 0 new papers awaiting decision';
        body = '$areaName · Triage queue is all caught up';
      }

      return ScanNotificationMessage(
        id: notificationId,
        title: title,
        body: body,
        expandedBody: body,
        payload: ScanNotificationPayload(areaId: areaId, tabIndex: 0),
      );
    }

    // Multi-area scan summary (e.g., daily scheduled scan across areas).
    final String title;
    if (newAddedTotal > 0) {
      final paperWord = newAddedTotal == 1 ? 'paper' : 'papers';
      title = '$newAddedTotal new $paperWord awaiting decision';
    } else if (totalPendingAllAreas > 0) {
      title = 'Daily scan complete · $totalPendingAllAreas awaiting decision';
    } else {
      title = 'Daily scan complete · 0 new papers';
    }

    final body =
        '${scannedAreaIds.length} areas scanned · $totalPendingAllAreas total awaiting triage';

    final lines = <String>[
      for (final areaId in scannedAreaIds)
        '• ${areaById[areaId]?.name.trim().isNotEmpty == true ? areaById[areaId]!.name.trim() : 'Research area'}: '
            '+${addedByArea[areaId] ?? 0} new (${pendingCountsByArea[areaId] ?? 0} awaiting)',
      'Total awaiting triage: $totalPendingAllAreas',
    ];

    return ScanNotificationMessage(
      id: notificationId,
      title: title,
      body: body,
      expandedBody: lines.join('\n'),
      payload: ScanNotificationPayload(areaId: targetAreaId, tabIndex: 0),
    );
  }

  static ScanNotificationMessage buildTestMessage({
    required String? targetAreaId,
    required String? targetAreaName,
    required int totalPending,
    required int areaPending,
  }) {
    final safeAreaId = (targetAreaId != null && targetAreaId.trim().isNotEmpty)
        ? targetAreaId.trim()
        : '';
    final safeName =
        (targetAreaName != null && targetAreaName.trim().isNotEmpty)
            ? targetAreaName.trim()
            : 'All areas';
    final paperWord = totalPending == 1 ? 'paper' : 'papers';
    final title = totalPending > 0
        ? 'Test alert · $totalPending $paperWord awaiting decision'
        : 'Test alert · Triage queue is all caught up';
    final body = safeAreaId.isNotEmpty
        ? '$safeName ($areaPending awaiting) · Tap to open Triage'
        : 'Post-scan notifications are working properly.';
    return ScanNotificationMessage(
      id: ScanNotificationMessage.testNotificationId,
      title: title,
      body: body,
      expandedBody: body,
      payload: ScanNotificationPayload(areaId: safeAreaId, tabIndex: 0),
    );
  }
}
