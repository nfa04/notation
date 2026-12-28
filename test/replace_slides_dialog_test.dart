// The list of old and new slides: on a narrow phone with large text, choosing another slide, and what it gives back.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/pdf/slide_match.dart';
import 'package:notes/screens/replace_slides_dialog.dart';

void main() {
  for (final width in [400.0, 320.0]) {
    testWidgets('fits $width pixels with large text, and gives what was chosen', (tester) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      Map<int, int?>? result;
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.6)), child: child!),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await showReplaceSlidesDialog(
              context,
              oldName: 'lecture-04.pdf',
              newName: 'lecture-04-corrected.pdf',
              rows: const [
                ReplaceRow(slide: 0, match: SlideMatch(0, SlideSure.same, 1), mine: true),
                ReplaceRow(slide: 1, match: SlideMatch(2, SlideSure.unsure, 0.5), mine: true, lostHighlights: true),
                ReplaceRow(slide: 2, match: SlideMatch(null, SlideSure.changed), mine: true),
                ReplaceRow(slide: 3, match: SlideMatch(2, SlideSure.unsure, 0.5, true), mine: false),
              ],
              slides: 3,
              thumbnail: (fresh, i) => ColoredBox(color: Theme.of(context).colorScheme.surfaceContainerHighest),
              warnings: const ['The new slides have another shape: check where your writing lands.'],
            ),
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // (scrolled to, and drawn there before it is tapped: what is only just built is still under the buttons below the list)
      Future<void> reach(String key, Finder list) async {
        final it = find.byKey(ValueKey(key));
        await tester.scrollUntilVisible(it, 100, scrollable: list);
        await tester.pumpAndSettle();
        await tester.ensureVisible(it);
        await tester.pumpAndSettle();
      }

      // (on a phone with large text the line is below the title and what is said under it)
      final list = find.byType(Scrollable).first;
      await reach('replace-summary', list);
      // (the fourth slide, a step of an animation with nothing of the person's on it, only goes: it is not one to check)
      expect(find.text('1 slide matches · 1 new · 1 to check · 1 kept · 1 old slide without your writing goes'), findsOneWidget);
      // (what is to be checked comes first)
      await reach('replace-change-1', list);
      expect(find.text('To check'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('replace-change-1')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await reach('replace-keep', find.byType(Scrollable).last);
      await tester.tap(find.byKey(const ValueKey('replace-keep')));
      await tester.pumpAndSettle();
      expect(find.text('To check'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('replace-go')));
      await tester.pumpAndSettle();
      expect(result, {0: 0, 1: null, 2: null, 3: null});
    });
  }
}
