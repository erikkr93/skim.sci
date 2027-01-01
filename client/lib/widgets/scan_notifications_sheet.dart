import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../providers/skim_providers.dart';
import '../services/scan_notification_models.dart';
import '../theme/skim_theme.dart';

class ScanNotificationsSheet extends ConsumerStatefulWidget {
  const ScanNotificationsSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext ctx) => const ScanNotificationsSheet(),
    );
  }

  @override
  ConsumerState<ScanNotificationsSheet> createState() =>
      _ScanNotificationsSheetState();
}

class _ScanNotificationsSheetState
    extends ConsumerState<ScanNotificationsSheet> {
  ScanNotificationSettings? _settings;
  bool _loading = true;
  bool _busy = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final service = ref.read(scanNotificationServiceProvider);
    final loaded = await service.loadSettings();
    if (!mounted) return;
    setState(() {
      _settings = loaded;
      _loading = false;
    });
  }

  Future<void> _toggleEnabled(bool value) async {
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    final service = ref.read(scanNotificationServiceProvider);
    final updated = await service.setEnabled(value);
    if (!mounted) return;
    setState(() {
      _settings = updated;
      _busy = false;
      _statusMessage = value
          ? 'Post-scan alerts enabled.'
          : 'Post-scan alerts paused.';
    });
  }

  Future<void> _toggleZeroNew(bool value) async {
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    final service = ref.read(scanNotificationServiceProvider);
    final updated = await service.setNotifyOnZeroNew(value);
    if (!mounted) return;
    setState(() {
      _settings = updated;
      _busy = false;
    });
  }

  Future<void> _requestPermission() async {
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    final service = ref.read(scanNotificationServiceProvider);
    final updated = await service.requestPermission();
    if (!mounted) return;
    setState(() {
      _settings = updated;
      _busy = false;
      _statusMessage = updated.permissionGranted
          ? 'Notification permission granted.'
          : 'Permission denied. Enable it in Android app settings.';
    });
  }

  Future<void> _checkNow() async {
    final user = ref.read(currentUserProvider);
    if (user == null) return;
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    final service = ref.read(scanNotificationServiceProvider);
    final repo = ref.read(skimRepositoryProvider);
    final emitted = await service.checkNow(repo: repo, userId: user.id);
    ref.invalidate(pendingCountsByAreaProvider);
    final updated = await service.loadSettings();
    if (!mounted) return;
    setState(() {
      _settings = updated;
      _busy = false;
      _statusMessage = emitted != null
          ? 'New scan detected: "${emitted.title}".'
          : 'Checked completed scans — no new unnotified scans found.';
    });
  }

  Future<void> _sendTest() async {
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    final service = ref.read(scanNotificationServiceProvider);
    final repo = ref.read(skimRepositoryProvider);
    final activeArea = ref.read(activeAreaProvider);
    final message = await service.sendTestNotification(
      repo: repo,
      activeAreaId: activeArea?.id,
      activeAreaName: activeArea?.name,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _statusMessage = service.isSupported
          ? 'Sent test notification: "${message.title}".'
          : 'System notifications run on the Android app. Preview: "${message.title}" — ${message.body}';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final service = ref.read(scanNotificationServiceProvider);
    final isAndroidSupported = service.isSupported;
    final settings = _settings ?? const ScanNotificationSettings();
    final lastCheckedLabel = settings.lastCheckedAt != null
        ? DateFormat.yMMMd().add_Hm().format(settings.lastCheckedAt!.toLocal())
        : 'Not checked yet';

    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          20 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: skimColors.elevatedBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: skimColors.glowBorder),
                  ),
                  child: Icon(
                    settings.enabled
                        ? Icons.notifications_active_outlined
                        : Icons.notifications_off_outlined,
                    size: 20,
                    color: settings.enabled
                        ? scheme.primary
                        : skimColors.subtleText,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Scan Notifications',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        isAndroidSupported
                            ? 'Android background alerts after each completed scan'
                            : 'Configured for Android app background alerts',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: skimColors.subtleText,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: CircularProgressIndicator()),
              )
            else ...<Widget>[
              if (!isAndroidSupported) ...<Widget>[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: skimColors.elevatedBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: skimColors.border),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        Icons.phone_android_rounded,
                        size: 18,
                        color: skimColors.info,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Background post-scan notifications are active on the '
                          'Android app via WorkManager (no external push server '
                          'needed). You can still preview alerts here.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  if (isAndroidSupported)
                    _StatusChip(
                      icon: settings.permissionGranted
                          ? Icons.check_circle_outline_rounded
                          : Icons.notifications_paused_outlined,
                      label: settings.permissionGranted
                          ? 'Permission allowed'
                          : 'Permission needed',
                      color: settings.permissionGranted
                          ? skimColors.include
                          : skimColors.defer,
                    ),
                  _StatusChip(
                    icon: Icons.sync_rounded,
                    label: settings.backgroundWorkerActive
                        ? 'Background check: ~15 min'
                        : 'Background check: off',
                    color: settings.backgroundWorkerActive
                        ? skimColors.info
                        : skimColors.subtleText,
                  ),
                  _StatusChip(
                    icon: Icons.schedule_rounded,
                    label: 'Last check: $lastCheckedLabel',
                    color: skimColors.subtleText,
                  ),
                ],
              ),
              if (isAndroidSupported && !settings.permissionGranted) ...<Widget>[
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _requestPermission,
                  icon: const Icon(Icons.notifications_active_outlined, size: 18),
                  label: const Text('Allow notifications'),
                ),
              ],
              const SizedBox(height: 12),
              Card(
                margin: EdgeInsets.zero,
                child: Column(
                  children: <Widget>[
                    SwitchListTile(
                      value: settings.enabled,
                      onChanged: _busy ? null : _toggleEnabled,
                      title: const Text('Notify after each scan'),
                      subtitle: const Text(
                        'Show how many new papers are awaiting triage decision.',
                      ),
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      value: settings.notifyOnZeroNew,
                      onChanged: (_busy || !settings.enabled)
                          ? null
                          : _toggleZeroNew,
                      title: const Text('Include scans with 0 new papers'),
                      subtitle: const Text(
                        'Report scan completion even when no new papers were added.',
                      ),
                    ),
                  ],
                ),
              ),
              if (_statusMessage != null) ...<Widget>[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: skimColors.elevatedBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: skimColors.border),
                  ),
                  child: Text(
                    _statusMessage!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _checkNow,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Check now'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _sendTest,
                      icon: const Icon(Icons.send_rounded, size: 18),
                      label: const Text('Send test'),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
          ),
        ],
      ),
    );
  }
}
