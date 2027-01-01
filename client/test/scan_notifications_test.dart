import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skim_sci/models/skim_models.dart';
import 'package:skim_sci/services/scan_notification_evaluator.dart';
import 'package:skim_sci/services/scan_notification_models.dart';

void main() {
  final now = DateTime.utc(2027, 1, 2, 6, 0);

  ScientificArea makeArea(String id, String name) {
    return ScientificArea(
      id: id,
      userId: 'user-1',
      name: name,
      description: 'Test area $name',
      createdAt: now.subtract(const Duration(days: 30)),
      updatedAt: now,
    );
  }

  AreaScanRun makeRun({
    required String id,
    required String areaId,
    required int added,
    ScanRunStatus status = ScanRunStatus.completed,
    DateTime? finishedAt,
  }) {
    final finish = finishedAt ?? now;
    return AreaScanRun(
      id: id,
      areaId: areaId,
      startedAt: finish.subtract(const Duration(minutes: 2)),
      finishedAt: status == ScanRunStatus.completed ? finish : null,
      status: status,
      candidatesFound: added + 3,
      candidatesAdded: added,
    );
  }

  group('ScanNotificationPayload', () {
    test('round-trips JSON and handles malformed/plain payloads gracefully', () {
      const payload = ScanNotificationPayload(areaId: 'area-42', tabIndex: 0);
      final encoded = payload.toJsonString();
      expect(ScanNotificationPayload.tryParse(encoded), payload);

      final plain = ScanNotificationPayload.tryParse('area-99');
      expect(plain?.areaId, 'area-99');
      expect(plain?.tabIndex, 0);

      expect(ScanNotificationPayload.tryParse(null), isNull);
      expect(ScanNotificationPayload.tryParse('   '), isNull);
      expect(ScanNotificationPayload.tryParse('{}'), isNull);
    });
  });

  group('ScanNotificationEvaluator', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    test('seeds baseline on first run without alerting historical scans', () async {
      final prefs = await SharedPreferences.getInstance();
      final areas = <ScientificArea>[makeArea('a1', 'Horizontal Gene Transfer')];
      final runs = <AreaScanRun>[
        makeRun(id: 'run-old-1', areaId: 'a1', added: 7),
        // Running scan must NOT be added to baseline so it notifies when finished.
        makeRun(
          id: 'run-active',
          areaId: 'a1',
          added: 0,
          status: ScanRunStatus.running,
        ),
      ];

      final firstResult = await ScanNotificationEvaluator.evaluateAndPersist(
        prefs: prefs,
        userId: 'user-1',
        areas: areas,
        completedRuns: runs,
        pendingCountsByArea: const <String, int>{'a1': 7},
        now: now,
        reloadBeforeRead: false,
      );

      expect(firstResult, isNull);
      expect(
        prefs.getStringList(ScanNotificationPrefKeys.seenRunIds),
        <String>['run-old-1'],
      );

      // Once the active scan finishes, it triggers a notification.
      final secondResult = await ScanNotificationEvaluator.evaluateAndPersist(
        prefs: prefs,
        userId: 'user-1',
        areas: areas,
        completedRuns: <AreaScanRun>[
          makeRun(id: 'run-old-1', areaId: 'a1', added: 7),
          makeRun(id: 'run-active', areaId: 'a1', added: 4),
        ],
        pendingCountsByArea: const <String, int>{'a1': 11},
        now: now.add(const Duration(minutes: 5)),
        reloadBeforeRead: false,
      );

      expect(secondResult, isNotNull);
      expect(secondResult!.title, '4 new papers awaiting decision');
      expect(
        secondResult.body,
        'Horizontal Gene Transfer · 11 total awaiting triage',
      );
      expect(secondResult.payload.areaId, 'a1');
      expect(secondResult.payload.tabIndex, 0);

      // Repeat check is idempotent and does not double-notify.
      final thirdResult = await ScanNotificationEvaluator.evaluateAndPersist(
        prefs: prefs,
        userId: 'user-1',
        areas: areas,
        completedRuns: <AreaScanRun>[
          makeRun(id: 'run-old-1', areaId: 'a1', added: 7),
          makeRun(id: 'run-active', areaId: 'a1', added: 4),
        ],
        pendingCountsByArea: const <String, int>{'a1': 11},
        now: now.add(const Duration(minutes: 10)),
        reloadBeforeRead: false,
      );
      expect(thirdResult, isNull);
    });

    test('consolidates multi-area daily scans and targets highest-pending area', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        ScanNotificationPrefKeys.initializedUserId,
        'user-1',
      );
      await prefs.setStringList(
        ScanNotificationPrefKeys.seenRunIds,
        <String>['run-prev'],
      );

      final areas = <ScientificArea>[
        makeArea('a1', 'Protein Diffusion'),
        makeArea('a2', 'Horizontal Gene Transfer'),
      ];
      final completedRuns = <AreaScanRun>[
        makeRun(id: 'run-prev', areaId: 'a1', added: 1),
        makeRun(id: 'run-a1', areaId: 'a1', added: 2),
        makeRun(id: 'run-a2', areaId: 'a2', added: 5),
      ];

      final msg = await ScanNotificationEvaluator.evaluateAndPersist(
        prefs: prefs,
        userId: 'user-1',
        areas: areas,
        completedRuns: completedRuns,
        pendingCountsByArea: const <String, int>{'a1': 3, 'a2': 9},
        now: now,
        reloadBeforeRead: false,
      );

      expect(msg, isNotNull);
      expect(msg!.title, '7 new papers awaiting decision');
      expect(msg.body, '2 areas scanned · 12 total awaiting triage');
      expect(msg.expandedBody, contains('Horizontal Gene Transfer: +5 new (9 awaiting)'));
      expect(msg.expandedBody, contains('Protein Diffusion: +2 new (3 awaiting)'));
      expect(msg.payload.areaId, 'a2');
    });

    test('respects notifyOnZeroNew toggle for 0-new-paper scans', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        ScanNotificationPrefKeys.initializedUserId,
        'user-1',
      );
      await prefs.setStringList(ScanNotificationPrefKeys.seenRunIds, <String>[]);
      await prefs.setBool(ScanNotificationPrefKeys.includeZero, false);

      final areas = <ScientificArea>[makeArea('a1', 'Area One')];

      final muted = await ScanNotificationEvaluator.evaluateAndPersist(
        prefs: prefs,
        userId: 'user-1',
        areas: areas,
        completedRuns: <AreaScanRun>[makeRun(id: 'r-zero-1', areaId: 'a1', added: 0)],
        pendingCountsByArea: const <String, int>{'a1': 2},
        now: now,
        reloadBeforeRead: false,
      );
      expect(muted, isNull);

      await prefs.setBool(ScanNotificationPrefKeys.includeZero, true);
      final allowed = await ScanNotificationEvaluator.evaluateAndPersist(
        prefs: prefs,
        userId: 'user-1',
        areas: areas,
        completedRuns: <AreaScanRun>[
          makeRun(id: 'r-zero-1', areaId: 'a1', added: 0),
          makeRun(id: 'r-zero-2', areaId: 'a1', added: 0),
        ],
        pendingCountsByArea: const <String, int>{'a1': 2},
        now: now.add(const Duration(minutes: 15)),
        reloadBeforeRead: false,
      );
      expect(allowed, isNotNull);
      expect(allowed!.title, 'Scan complete · 2 papers awaiting decision');
      expect(allowed.body, 'Area One · 0 new added, 2 earlier in queue');
    });

    test('suppresses alerts when disabled while still advancing seen runs', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        ScanNotificationPrefKeys.initializedUserId,
        'user-1',
      );
      await prefs.setBool(ScanNotificationPrefKeys.enabled, false);

      final areas = <ScientificArea>[makeArea('a1', 'Area One')];
      final msg = await ScanNotificationEvaluator.evaluateAndPersist(
        prefs: prefs,
        userId: 'user-1',
        areas: areas,
        completedRuns: <AreaScanRun>[makeRun(id: 'r-1', areaId: 'a1', added: 3)],
        pendingCountsByArea: const <String, int>{'a1': 3},
        now: now,
        reloadBeforeRead: false,
      );

      expect(msg, isNull);
      expect(
        prefs.getStringList(ScanNotificationPrefKeys.seenRunIds),
        <String>['r-1'],
      );
    });
  });
}
