import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:workmanager/workmanager.dart';

import '../config/supabase_config.dart';
import '../repositories/skim_repository.dart';
import 'scan_notification_evaluator.dart';
import 'scan_notification_models.dart';

const String kScanCheckUniqueName = 'skim_periodic_scan_check';
const String kScanCheckTaskName = 'check_completed_scans';
const String kScanAlertChannelId = 'skim_scan_alerts';
const String kScanAlertChannelName = 'Literature Scan Alerts';
const String kScanAlertChannelDescription =
    'Notifications after each literature scan showing papers awaiting triage decision.';

bool get _isAndroid =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

NotificationDetails _buildNotificationDetails(ScanNotificationMessage message) {
  final androidDetails = AndroidNotificationDetails(
    kScanAlertChannelId,
    kScanAlertChannelName,
    channelDescription: kScanAlertChannelDescription,
    importance: Importance.high,
    priority: Priority.high,
    category: AndroidNotificationCategory.status,
    styleInformation: BigTextStyleInformation(
      message.expandedBody,
      contentTitle: message.title,
    ),
  );
  return NotificationDetails(android: androidDetails);
}

Future<void> _showOnPlugin(
  FlutterLocalNotificationsPlugin plugin,
  ScanNotificationMessage message,
) async {
  await plugin.show(
    id: message.id,
    title: message.title,
    body: message.body,
    notificationDetails: _buildNotificationDetails(message),
    payload: message.payload.toJsonString(),
  );
}

@pragma('vm:entry-point')
void scanNotificationCallbackDispatcher() {
  Workmanager().executeTask(
    (String task, Map<String, dynamic>? inputData) async {
      WidgetsFlutterBinding.ensureInitialized();
      if (task != kScanCheckTaskName) {
        return true;
      }

      try {
        final prefs = await SharedPreferences.getInstance();
        await ScanNotificationEvaluator.reloadQuietly(prefs);
        if (!ScanNotificationEvaluator.isEnabled(prefs)) {
          return true;
        }

        final url = SupabaseConfig.isConfigured
            ? SupabaseConfig.url.trim()
            : (prefs.getString(ScanNotificationPrefKeys.cachedSupabaseUrl) ??
                    '')
                .trim();
        final anonKey = SupabaseConfig.isConfigured
            ? SupabaseConfig.anonKey.trim()
            : (prefs.getString(ScanNotificationPrefKeys.cachedSupabaseAnonKey) ??
                    '')
                .trim();
        if (url.isEmpty || anonKey.isEmpty) {
          return true;
        }

        SupabaseClient client;
        try {
          client = Supabase.instance.client;
        } catch (_) {
          await Supabase.initialize(
            url: url,
            publishableKey: anonKey,
          );
          client = Supabase.instance.client;
        }

        final user = client.auth.currentUser;
        if (user == null) {
          return true;
        }

        final repo = SkimRepository(client);
        final areas = await repo.listAreas();
        final completedRuns = await repo.listRecentCompletedScanRuns(limit: 30);
        final pendingCounts = await repo.fetchPendingCandidateCountsByArea();

        final message = await ScanNotificationEvaluator.evaluateAndPersist(
          prefs: prefs,
          userId: user.id,
          areas: areas,
          completedRuns: completedRuns,
          pendingCountsByArea: pendingCounts,
          reloadBeforeRead: false,
        );

        if (message != null) {
          final plugin = FlutterLocalNotificationsPlugin();
          await plugin.initialize(
            settings: const InitializationSettings(
              android: AndroidInitializationSettings('@mipmap/ic_launcher'),
            ),
          );
          await _showOnPlugin(plugin, message);
        }
      } catch (_) {
        // Swallow transient network/background errors so WorkManager stays healthy.
      }
      return true;
    },
  );
}

class PlatformScanNotificationAdapter
    implements ScanNotificationPlatformAdapter {
  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _pluginInitialized = false;
  bool _workerInitialized = false;

  @override
  bool get isSupported => _isAndroid;

  @override
  Future<void> initialize({
    required void Function(ScanNotificationPayload payload) onTap,
  }) async {
    if (!_isAndroid || _pluginInitialized) return;
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
      onDidReceiveNotificationResponse: (NotificationResponse response) {
        final payload = ScanNotificationPayload.tryParse(response.payload);
        if (payload != null) {
          onTap(payload);
        }
      },
    );
    _pluginInitialized = true;
  }

  @override
  Future<ScanNotificationPayload?> consumeLaunchPayload() async {
    if (!_isAndroid) return null;
    try {
      final details = await _plugin.getNotificationAppLaunchDetails();
      if (details == null || !details.didNotificationLaunchApp) {
        return null;
      }
      return ScanNotificationPayload.tryParse(
        details.notificationResponse?.payload,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> areNotificationsPermitted() async {
    if (!_isAndroid) return false;
    try {
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      return await android?.areNotificationsEnabled() ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> requestPermission() async {
    if (!_isAndroid) return false;
    try {
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      return await android?.requestNotificationsPermission() ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> syncBackgroundWorker({required bool enabled}) async {
    if (!_isAndroid) return;
    try {
      if (!_workerInitialized) {
        await Workmanager().initialize(scanNotificationCallbackDispatcher);
        _workerInitialized = true;
      }
      if (enabled) {
        await Workmanager().registerPeriodicTask(
          kScanCheckUniqueName,
          kScanCheckTaskName,
          frequency: const Duration(minutes: 15),
          existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
          constraints: Constraints(
            networkType: NetworkType.connected,
          ),
        );
      } else {
        await Workmanager().cancelByUniqueName(kScanCheckUniqueName);
      }
    } catch (_) {
      // Guarded so unsupported devices or test environments never fail.
    }
  }

  @override
  Future<void> showNotification(ScanNotificationMessage message) async {
    if (!_isAndroid) return;
    if (!_pluginInitialized) {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        ),
      );
      _pluginInitialized = true;
    }
    await _showOnPlugin(_plugin, message);
  }
}
