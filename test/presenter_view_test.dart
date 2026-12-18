import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/screens/presentation_view.dart';

void main() {
  Widget view({Map<int, String> notes = const {}, void Function(int, String)? onNotes, int pages = 3, bool start = false, VoidCallback? onClose}) => MaterialApp(
        home: PresentationView(
          pageCount: pages,
          pageSize: (i) => const Size(800, 1100),
          pageBuilder: (context, i) => Center(child: Text('Slide ${i + 1}', style: const TextStyle(fontSize: 60))),
          onClose: onClose ?? () {},
          speakerNotes: (i) => notes[i] ?? '',
          onSpeakerNotes: onNotes,
          startInPresenter: start,
        ),
      );

  void wide(WidgetTester tester) {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets('P turns the presenter view on and off: the next page, the notes, the time and the page number', (tester) async {
    wide(tester);
    await tester.pumpWidget(view(notes: {0: 'Say hello'}, onNotes: (_, _) {}));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('presenter-notes')), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('presenter-notes')), findsOneWidget);
    expect(find.text('Say hello'), findsOneWidget);
    expect(find.text('Page 1 of 3'), findsWidgets);
    expect(find.byKey(const ValueKey('presenter-clock')), findsOneWidget);
    // the page large and the next one small
    expect(find.descendant(of: find.byKey(const ValueKey('presenter-current')), matching: find.text('Slide 1')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('presenter-next')), matching: find.text('Slide 2')), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byKey(const ValueKey('presenter-current')), matching: find.text('Slide 2')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('presenter-next')), matching: find.text('Slide 3')), findsOneWidget);
    expect(find.text('Say hello'), findsNothing, reason: 'the notes of the page shown');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('presenter-next')), findsNothing);
    expect(find.byKey(const ValueKey('presenter-end')), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('presenter-notes')), findsNothing);
    expect(find.text('Slide 3'), findsOneWidget, reason: 'the swiping pages start at the page shown');
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('the button turns it on too, and notes can be typed: they are handed on at the turn of the page, and keys then type', (tester) async {
    wide(tester);
    final got = <(int, String)>[];
    var closed = 0;
    await tester.pumpWidget(view(onNotes: (i, t) => got.add((i, t)), onClose: () => closed++));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('presentation-presenter-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('presenter-notes')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('presenter-notes')));
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('presenter-notes')), 'Remember p and b');
    await tester.pump();
    // the keys are the text's while typing: P does not leave the presenter view and Escape lets go of the field first
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.pump();
    expect(find.byKey(const ValueKey('presenter-notes')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(closed, 0);
    expect(got, [(0, 'Remember p and b')]);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const ValueKey('presenter-notes'))).controller!.text, '');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(closed, 1);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('without a way to keep notes the notes are read only, and with none it says so; it also works on a phone', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(view(start: true));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('presenter-no-notes')), findsOneWidget);
    expect(find.byKey(const ValueKey('presenter-next')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 4));
  });
}
