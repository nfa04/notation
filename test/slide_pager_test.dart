import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/screens/note_pages.dart';
import 'package:notes/screens/slide_pager.dart';

/// Pages that are only boxes.
class _Pages implements NotePages {
  @override
  final int count;
  _Pages(this.count);

  @override
  Widget page(int index, {Size? pixels}) => SizedBox(key: ValueKey('preview-page-$index'), width: 800, height: 600);

  @override
  Widget thumb(int index) => const SizedBox(width: 800, height: 600);
}

void main() {
  Finder key(String k) => find.byKey(ValueKey(k));
  String counter(WidgetTester tester) => tester.widget<Text>(find.descendant(of: key('slide-counter'), matching: find.byType(Text), matchRoot: true).first).data!;

  var past = 0;
  String? place;

  Future<void> show(WidgetTester tester, {int slides = 12, Size size = const Size(800, 700), double textScale = 1, String? initial, Widget? above}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    past = 0;
    place = null;
    final pages = _Pages(slides);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)), child: child!),
      home: Scaffold(
        body: Column(children: [
          ?above,
          Expanded(
            child: SlidePager(
              slides: [for (var i = 0; i < slides; i++) Slide.page('s$i', pages, i)],
              initial: initial,
              onPlace: (id) => place = id,
              onPastEnd: () => past++,
              header: (context, i) => Text('Part of slide ${i + 1}', maxLines: 2),
            ),
          ),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await tester.pumpAndSettle();
  }

  testWidgets('arrows on screen, swipes and keys turn the slides, and the place is told', (tester) async {
    await show(tester);
    expect(counter(tester), '1 / 12');
    expect(key('preview-page-0'), findsOneWidget);
    expect(tester.widget<IconButton>(key('slide-prev')).onPressed, isNull);

    await tester.tap(key('slide-next'));
    await tester.pumpAndSettle();
    expect(counter(tester), '2 / 12');
    expect(place, 's1');
    await tester.drag(key('slide-pages'), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(counter(tester), '3 / 12');

    await press(tester, LogicalKeyboardKey.arrowRight);
    await press(tester, LogicalKeyboardKey.pageDown);
    await press(tester, LogicalKeyboardKey.space);
    expect(counter(tester), '6 / 12');
    await press(tester, LogicalKeyboardKey.arrowLeft);
    await press(tester, LogicalKeyboardKey.pageUp);
    expect(counter(tester), '4 / 12');
    await press(tester, LogicalKeyboardKey.end);
    expect(counter(tester), '12 / 12');
    await press(tester, LogicalKeyboardKey.home);
    expect(counter(tester), '1 / 12');

    // quick presses all count, also while the page is still turning
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 20));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(counter(tester), '3 / 12');
    expect(past, 0);
  });

  testWidgets('forward from the last slide goes on, by a button, a key or a swipe', (tester) async {
    await show(tester, slides: 2, initial: 's1');
    expect(counter(tester), '2 / 2');
    await tester.tap(key('slide-next'));
    await tester.pump();
    expect(past, 1);
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(past, 2);
    await tester.drag(key('slide-pages'), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(past, 3);
  });

  testWidgets('the grid shows the slides, and a tap goes to one', (tester) async {
    await show(tester);
    await tester.tap(key('slide-grid'));
    await tester.pumpAndSettle();
    expect(key('slide-cell-0'), findsOneWidget);
    await tester.tap(key('slide-cell-7'));
    await tester.pumpAndSettle();
    expect(key('slide-grid-view'), findsNothing);
    expect(counter(tester), '8 / 12');
    expect(key('slide-thumb-7'), findsOneWidget, reason: 'the strip follows');

    await tester.tap(key('slide-grid'));
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.escape);
    expect(key('slide-grid-view'), findsNothing);
    expect(counter(tester), '8 / 12');
  });

  testWidgets('a text field elsewhere keeps its keys', (tester) async {
    await show(tester, above: const TextField(key: ValueKey('field')));
    await tester.tap(key('field'));
    await tester.pump();
    await press(tester, LogicalKeyboardKey.arrowRight);
    await press(tester, LogicalKeyboardKey.space);
    expect(counter(tester), '1 / 12');
  });

  testWidgets('a narrow screen with large text holds it', (tester) async {
    await show(tester, size: const Size(320, 480), textScale: 2);
    expect(tester.takeException(), isNull);
    await tester.tap(key('slide-grid'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
