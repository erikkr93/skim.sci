import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skim_sci/models/skim_models.dart';
import 'package:skim_sci/theme/skim_theme.dart';
import 'package:skim_sci/widgets/status_badges.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CorpusTierBadge & ChannelBadge hover tooltips', () {
    testWidgets('renders all three tier badges in light and dark themes', (
      WidgetTester tester,
    ) async {
      for (final theme in <ThemeData>[SkimTheme.light(), SkimTheme.dark()]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: const Scaffold(
              body: Column(
                children: <Widget>[
                  CorpusTierBadge(tier: CorpusTier.coreAnchor),
                  CorpusTierBadge(tier: CorpusTier.peripheralBridging),
                  CorpusTierBadge(tier: CorpusTier.negativeBoundary),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Core Anchor · Tier 1 Defining'), findsOneWidget);
        expect(
          find.text('Peripheral / Partial · Tier 2 Bridging'),
          findsOneWidget,
        );
        expect(find.text('Excluded Work · Negative Boundary'), findsOneWidget);
      }
    });

    testWidgets('shows full report explanation on mouse hover for each tier', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SkimTheme.light(),
          home: const Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  CorpusTierBadge(tier: CorpusTier.coreAnchor),
                  SizedBox(height: 16),
                  CorpusTierBadge(tier: CorpusTier.peripheralBridging),
                  SizedBox(height: 16),
                  CorpusTierBadge(tier: CorpusTier.negativeBoundary),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: Offset.zero);
      await tester.pump();

      for (final tier in CorpusTier.values) {
        final badgeFinder = find.text(tier.fullLabel);
        expect(badgeFinder, findsOneWidget);
        await gesture.moveTo(tester.getCenter(badgeFinder));
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text(tier.tooltipMessage), findsOneWidget);

        await gesture.moveTo(Offset.zero);
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('ChannelBadge for seed displays Core Anchor with hover tooltip',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SkimTheme.dark(),
          home: const Scaffold(
            body: Center(
              child: ChannelBadge(channel: 'seed'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final labelFinder = find.text('Core Anchor');
      expect(labelFinder, findsOneWidget);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: Offset.zero);
      await gesture.moveTo(tester.getCenter(labelFinder));
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text(CorpusTier.coreAnchor.tooltipMessage), findsOneWidget);
    });
  });
}
