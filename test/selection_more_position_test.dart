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
