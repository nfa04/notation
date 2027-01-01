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
      final moreRect = tester.getRect(more);
      await tester.tap(more);
      await tester.pumpAndSettle();

      final simplify = find.text('Simplify');
      expect(simplify, findsOneWidget);
      final menuRect = tester.getRect(simplify);
      expect((menuRect.left - moreRect.left).abs(), lessThan(220));
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
