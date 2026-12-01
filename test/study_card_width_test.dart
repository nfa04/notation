import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/screens/study_card.dart';

void main() {
  Future<void> pump(WidgetTester tester, Size size, {bool flipped = true}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StudyCard(
          cardKey: 'a',
          front: 'What is an eigenvalue?',
          back: 'A scalar with A v = λ v',
          flipped: flipped,
          onFlip: () {},
          ratings: [for (final i in [1, 2, 3, 4]) StudyRating(key: ValueKey('r$i'), label: 'Rate $i')],
          onRate: (_) {},
          progress: 0.3,
          header: const Text('Review'),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('on a wide window the card is a page wide, not the window', (tester) async {
    await pump(tester, const Size(1600, 1000));
    final card = tester.getRect(find.byKey(const ValueKey('flashcard')));
    final rating = tester.getRect(find.byKey(const ValueKey('r1'))).expandToInclude(tester.getRect(find.byKey(const ValueKey('r4'))));
    // ignore: avoid_print
    print('CARD $card ratings $rating');
    expect(card.width, lessThanOrEqualTo(720));
    expect(card.height, inInclusiveRange(320, 500));
    expect(card.center.dx, closeTo(800, 1));
    expect(rating.width, closeTo(card.width, 1));
  });

  testWidgets('a phone keeps the whole screen', (tester) async {
    await pump(tester, const Size(360, 720));
    final card = tester.getRect(find.byKey(const ValueKey('flashcard')));
    expect(card.width, 328);
    expect(card.height, greaterThan(400));
  });
}
