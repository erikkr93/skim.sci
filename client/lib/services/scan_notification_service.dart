import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import '../config/supabase_config.dart';
import '../models/skim_models.dart';
import '../repositories/skim_repository.dart';
import 'scan_notification_evaluator.dart';
import 'scan_notification_models.dart';
import 'scan_notification_platform.dart';

/// Coordinates foreground initialization, permission requests, tap routing,
/// deduplicated post-scan notification checks, and background WorkManager sync.
class ScanNotificationService {
  ScanNotificationService({ScanNotificationPlatformAdapter? adapter})
      : _adapter = adapter ?? PlatformScanNotificationAdapter();

  final ScanNotificationPlatformAdapter _adapter;

  bool _initialized = false;
  bool _checkInFlight = false;
  void Function(ScanNotificationPayload payload)? _onTapCallback;

  bool get isSupported => _adapter.isSupported;

  Future<void> initializeForSignedInUser({
    required SkimRepository repo,
    required String userId,
    required void Function(ScanNotificationPayload payload) onTap,
  }) async {
    _onTapCallback = onTap;
    final prefs = await SharedPreferences.getInstance();

    if (SupabaseConfig.isConfigured) {
      await ScanNotificationEvaluator.cacheSupabaseConfig(
        prefs: prefs,
        url: SupabaseConfig.url,
        anonKey: SupabaseConfig.anonKey,
      );
    }

    if (_adapter.isSupported) {
      if (!_initialized) {
        await _adapter.initialize(
          onTap: (ScanNotificationPayload payload) {
            _onTapCallback?.call(payload);
          },
        );
        _initialized = true;
      }

      final launchPayload = await _adapter.consumeLaunchPayload();
      if (launchPayload != null) {
        _onTapCallback?.call(launchPayload);
      }

      final alreadyPrompted =
          prefs.getBool(ScanNotificationPrefKeys.permissionPrompted) ?? false;
      if (!alreadyPrompted) {
        await prefs.setBool(ScanNotificationPrefKeys.permissionPrompted, true);
        await _adapter.requestPermission();
      }

      final enabled = ScanNotificationEvaluator.isEnabled(prefs);
      await _adapter.syncBackgroundWorker(enabled: enabled);
    }

    await checkNow(repo: repo, userId: userId);
  }

  Future<ScanNotificationSettings> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await ScanNotificationEvaluator.reloadQuietly(prefs);
    final enabled = ScanNotificationEvaluator.isEnabled(prefs);
    final includeZero = ScanNotificationEvaluator.shouldNotifyOnZeroNew(prefs);
    final lastChecked = ScanNotificationEvaluator.getLastCheckedAt(prefs);
    final permitted =
        _adapter.isSupported ? await _adapter.areNotificationsPermitted() : false;
    return ScanNotificationSettings(
      enabled: enabled,
      notifyOnZeroNew: includeZero,
      permissionGranted: permitted,
      backgroundWorkerActive: _adapter.isSupported && enabled,
      lastCheckedAt: lastChecked,
    );
  }

  Future<ScanNotificationSettings> setEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(ScanNotificationPrefKeys.enabled, enabled);
    if (_adapter.isSupported) {
      if (enabled) {
        final permitted = await _adapter.areNotificationsPermitted();
        if (!permitted) {
          await _adapter.requestPermission();
        }
      }
      await _adapter.syncBackgroundWorker(enabled: enabled);
    }
    return loadSettings();
  }

  Future<ScanNotificationSettings> setNotifyOnZeroNew(bool includeZero) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(ScanNotificationPrefKeys.includeZero, includeZero);
    return loadSettings();
  }

  Future<ScanNotificationSettings> requestPermission() async {
    if (_adapter.isSupported) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(ScanNotificationPrefKeys.permissionPrompted, true);
      await _adapter.requestPermission();
    }
    return loadSettings();
  }

  /// Checks completed scan runs and displays a notification if new scans ended.
  /// Returns the emitted message (if any) so UI callers can report status.
  Future<ScanNotificationMessage?> checkNow({
    required SkimRepository repo,
    required String userId,
    bool showIfSupported = true,
  }) async {
    if (_checkInFlight) return null;
    _checkInFlight = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final results = await Future.wait<Object>(<Future<Object>>[
        repo.listAreas(),
        repo.listRecentCompletedScanRuns(limit: 30),
        repo.fetchPendingCandidateCountsByArea(),
      ]);
      final areas = results[0] as List<ScientificArea>;
      final completedRuns = results[1] as List<AreaScanRun>;
      final pendingCounts = results[2] as Map<String, int>;

      final message = await ScanNotificationEvaluator.evaluateAndPersist(
        prefs: prefs,
        userId: userId,
        areas: areas,
        completedRuns: completedRuns,
        pendingCountsByArea: pendingCounts,
      );

      if (message != null && showIfSupported && _adapter.isSupported) {
        if (!_initialized) {
          await _adapter.initialize(
            onTap: (ScanNotificationPayload payload) {
              _onTapCallback?.call(payload);
            },
          );
          _initialized = true;
        }
        await _adapter.showNotification(message);
      }
      return message;
    } catch (_) {
      return null;
    } finally {
      _checkInFlight = false;
    }
  }

  /// Sends a test notification populated with the user's live pending counts.
  Future<ScanNotificationMessage> sendTestNotification({
    required SkimRepository repo,
    String? activeAreaId,
    String? activeAreaName,
  }) async {
    Map<String, int> pendingCounts = const <String, int>{};
    try {
      pendingCounts = await repo.fetchPendingCandidateCountsByArea();
    } catch (_) {}

    final totalPending = pendingCounts.values.fold<int>(
      0,
      (int sum, int count) => sum + (count > 0 ? count : 0),
    );
    final areaPending = activeAreaId != null
        ? (pendingCounts[activeAreaId] ?? 0)
        : totalPending;

    final message = ScanNotificationEvaluator.buildTestMessage(
      targetAreaId: activeAreaId,
      targetAreaName: activeAreaName,
      totalPending: totalPending,
      areaPending: areaPending,
    );

    if (_adapter.isSupported) {
      if (!_initialized) {
        await _adapter.initialize(
          onTap: (ScanNotificationPayload payload) {
            _onTapCallback?.call(payload);
          },
        );
        _initialized = true;
      }
      final permitted = await _adapter.areNotificationsPermitted();
      if (!permitted) {
        await _adapter.requestPermission();
      }
      await _adapter.showNotification(message);
    }

    return message;
  }
}
