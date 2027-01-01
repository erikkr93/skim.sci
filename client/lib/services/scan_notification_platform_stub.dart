import 'scan_notification_models.dart';

class PlatformScanNotificationAdapter
    implements ScanNotificationPlatformAdapter {
  @override
  bool get isSupported => false;

  @override
  Future<void> initialize({
    required void Function(ScanNotificationPayload payload) onTap,
  }) async {}

  @override
  Future<ScanNotificationPayload?> consumeLaunchPayload() async => null;

  @override
  Future<bool> areNotificationsPermitted() async => false;

  @override
  Future<bool> requestPermission() async => false;

  @override
  Future<void> syncBackgroundWorker({required bool enabled}) async {}

  @override
  Future<void> showNotification(ScanNotificationMessage message) async {}
}
