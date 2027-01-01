import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/screens/selection_actions.dart';
import 'package:notes/style/zoomed_selection.dart';

void main() {
  for (final scale in const [0.5, 1.0, 2.0]) {
    testWidgets('SelectionMoreButton popup opens next to button at scale=$scale', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: Transform.scale(
              scale: scale,
              alignment: Alignment.topLeft,
              child: Builder(builder: (textContext) {
                return Padding(
                  padding: EdgeInsets.only(left: scale > 1 ? 300 : 500, top: scale > 1 ? 150 : 200),
                  child: SizedBox(
                    width: 300,
                    height: 200,
                    child: SelectableRegion(
                      selectionControls: selectionControlsAtZoom(() => scale)!,
                      contextMenuBuilder: (context, state) => menuAtScreenSize(
                        state.context,
                        selectionPillMenu(
                          context,
                          state.contextMenuAnchors,
                          [
                            ContextMenuButtonItem(label: 'Ask about this', onPressed: () {}),
                            ContextMenuButtonItem(label: 'Explain', onPressed: () {}),
                            ContextMenuButtonItem(label: 'Make cards', onPressed: () {}),
                            ContextMenuButtonItem(label: 'Simplify', onPressed: () {}),
                            ContextMenuButtonItem(label: 'Quiz me', onPressed: () {}),
                          ],
                        ),
                      ),
                      child: const Text('hello world test selection'),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      // Long press to open the context menu toolbar
      await tester.longPress(find.text('hello world test selection'));
      await tester.pumpAndSettle();

      final more = find.byKey(const ValueKey('selection-more'));
      expect(more, findsOneWidget);
      final pill = find.byType(SelectionPill);
      final collapsedSize = tester.getSize(pill);
      expect(find.byTooltip('Simplify'), findsNothing);
      await tester.tap(more);
      await tester.pumpAndSettle();

      // Expanded inline to the side inside the same pill (same height/flow, wider)
      final simplify = find.descendant(of: pill, matching: find.byTooltip('Simplify'));
      expect(simplify, findsOneWidget);
      final expandedSize = tester.getSize(pill);
      expect(expandedSize.width, greaterThan(collapsedSize.width));
      expect(expandedSize.height, closeTo(collapsedSize.height, 1.0));

      // Tapping again collapses smoothly back
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Simplify'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('on a narrow screen "More" shows what has no icon as its words, each of them on the screen and to be pressed', (tester) async {
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const words = ['receive', 'relieve', 'deceive', 'Add to dictionary', 'Ignore', 'Search the web', 'Wikipedia'];
    final pressed = <String>[];
    // (near the top there is no room above for all the rows: the pill goes below; at the bottom it stays above)
    for (final y in [40.0, 680.0]) {
      pressed.clear();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            key: ValueKey(y),
            builder: (context) => selectionPillMenu(context, TextSelectionToolbarAnchors(primaryAnchor: Offset(180, y)), [
              for (final l in ['Ask about this', 'Explain', 'Make cards', 'Link to...', 'Copy as text', ...words, 'Highlight'])
                ContextMenuButtonItem(label: l, onPressed: () => pressed.add(l)),
            ]),
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('selection-more')));
      await tester.pumpAndSettle();
      for (final l in words) {
        expect(find.text(l).hitTestable(), findsOneWidget, reason: '$l at $y');
        await tester.tap(find.text(l));
      }
      expect(pressed, words);
      expect(find.byTooltip('Highlight').hitTestable(), findsOneWidget, reason: 'what has an icon stays one');
      final pill = tester.getRect(find.byType(SelectionPill));
      expect(const Rect.fromLTWH(0, 0, 360, 700).expandToInclude(pill), const Rect.fromLTWH(0, 0, 360, 700));
      expect(pill.contains(Offset(180, y)), isFalse, reason: 'the selection is not covered');
    }
  });

  testWidgets('an action without an icon is there with its words, and with nothing selected "More" is open from the start', (tester) async {
    Future<void> pump(List<String> labels) => tester.pumpWidget(MaterialApp(
          home: Builder(
            builder: (context) => selectionPillMenu(
              context,
              const TextSelectionToolbarAnchors(primaryAnchor: Offset(400, 300)),
              [for (final l in labels) ContextMenuButtonItem(label: l, onPressed: () {})],
              key: ValueKey(labels.join()),
            ),
          ),
        ));
    // the cursor in a misspelled word: what it may have been meant to be can be read at once
    await pump(['the', 'ten', 'Add to dictionary']);
    for (final l in ['the', 'ten', 'Add to dictionary']) {
      expect(find.text(l).hitTestable(), findsOneWidget);
    }

    await pump(['Explain', 'Simplify', 'Shout: Make it loud']);
    expect(find.text('Shout: Make it loud'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('selection-more')));
    await tester.pumpAndSettle();
    expect(find.text('Shout: Make it loud').hitTestable(), findsOneWidget);
    expect(find.byTooltip('Simplify').hitTestable(), findsOneWidget);
  });
}
