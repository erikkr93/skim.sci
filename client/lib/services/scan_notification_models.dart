import 'dart:convert';

import 'package:flutter/foundation.dart';

@immutable
class ScanNotificationPayload {
  const ScanNotificationPayload({
    required this.areaId,
    this.tabIndex = 0,
  });

  final String areaId;
  final int tabIndex;

  String toJsonString() => jsonEncode(<String, dynamic>{
        'area_id': areaId,
        'tab_index': tabIndex,
      });

  static ScanNotificationPayload? tryParse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<Object?, Object?>) {
        final areaId = decoded['area_id']?.toString().trim() ?? '';
        if (areaId.isEmpty) return null;
        final rawTab = decoded['tab_index'];
        final tabIndex = rawTab is int
            ? rawTab
            : (rawTab is num ? rawTab.toInt() : int.tryParse('$rawTab') ?? 0);
        return ScanNotificationPayload(
          areaId: areaId,
          tabIndex: tabIndex,
        );
      }
    } catch (_) {
      // Fallback for plain areaId payloads.
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty) {
        return ScanNotificationPayload(areaId: trimmed);
      }
    }
    return null;
  }

  @override
  bool operator ==(Object other) {
    return other is ScanNotificationPayload &&
        other.areaId == areaId &&
        other.tabIndex == tabIndex;
  }

  @override
  int get hashCode => Object.hash(areaId, tabIndex);
}

@immutable
class ScanNotificationMessage {
  const ScanNotificationMessage({
    required this.id,
    required this.title,
    required this.body,
    required this.expandedBody,
    required this.payload,
  });

  static const int scanSummaryNotificationId = 1001;
  static const int testNotificationId = 1002;

  final int id;
  final String title;
  final String body;
  final String expandedBody;
  final ScanNotificationPayload payload;
}

@immutable
class ScanNotificationSettings {
  const ScanNotificationSettings({
    this.enabled = true,
    this.notifyOnZeroNew = true,
    this.permissionGranted = false,
    this.backgroundWorkerActive = false,
    this.lastCheckedAt,
  });

  final bool enabled;
  final bool notifyOnZeroNew;
  final bool permissionGranted;
  final bool backgroundWorkerActive;
  final DateTime? lastCheckedAt;

  ScanNotificationSettings copyWith({
    bool? enabled,
    bool? notifyOnZeroNew,
    bool? permissionGranted,
    bool? backgroundWorkerActive,
    DateTime? lastCheckedAt,
  }) {
    return ScanNotificationSettings(
      enabled: enabled ?? this.enabled,
      notifyOnZeroNew: notifyOnZeroNew ?? this.notifyOnZeroNew,
      permissionGranted: permissionGranted ?? this.permissionGranted,
      backgroundWorkerActive:
          backgroundWorkerActive ?? this.backgroundWorkerActive,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
    );
  }
}

abstract class ScanNotificationPlatformAdapter {
  bool get isSupported;

  Future<void> initialize({
    required void Function(ScanNotificationPayload payload) onTap,
  });

  Future<ScanNotificationPayload?> consumeLaunchPayload();

  Future<bool> areNotificationsPermitted();

  Future<bool> requestPermission();

  Future<void> syncBackgroundWorker({required bool enabled});

  Future<void> showNotification(ScanNotificationMessage message);
}
