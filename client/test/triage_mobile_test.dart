import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skim_sci/widgets/swipe_card_deck.dart';

void main() {
  testWidgets('vertical drag does not trigger defer when enableUpSwipe is false',
      (WidgetTester tester) async {
    SwipeDirection? swipedDirection;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 390,
            height: 700,
            child: SwipeCardDeck<String>(
              items: const <String>['card-1'],
              itemId: (String id) => id,
              enableUpSwipe: false,
              onSwiped: (String item, SwipeDirection direction) {
                swipedDirection = direction;
              },
              cardBuilder: (BuildContext context, String item, bool isTopCard) {
                return Card(
                  child: SingleChildScrollView(
                    child: Column(
                      children: <Widget>[
                        for (int i = 0; i < 30; i++)
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: Text('Paragraph $i'),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );

    // Drag sharply upward to scroll the card body; must NOT swipe-defer.
    await tester.drag(find.byType(SwipeCardDeck<String>), const Offset(0, -240));
    await tester.pumpAndSettle();
    expect(swipedDirection, isNull);

    // Horizontal swipe right still commits Include cleanly.
    await tester.drag(find.byType(SwipeCardDeck<String>), const Offset(220, 0));
    await tester.pumpAndSettle();
    expect(swipedDirection, SwipeDirection.include);
  });

  testWidgets('vertical drag triggers defer when enableUpSwipe is true',
      (WidgetTester tester) async {
    SwipeDirection? swipedDirection;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 700,
            child: SwipeCardDeck<String>(
              items: const <String>['card-1'],
              itemId: (String id) => id,
              enableUpSwipe: true,
              onSwiped: (String item, SwipeDirection direction) {
                swipedDirection = direction;
              },
              cardBuilder: (BuildContext context, String item, bool isTopCard) {
                return const Card(child: Center(child: Text('Desktop card')));
              },
            ),
          ),
        ),
      ),
    );

    await tester.drag(find.byType(SwipeCardDeck<String>), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(swipedDirection, SwipeDirection.defer);
  });
}
