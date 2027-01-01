import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/screens/selection_actions.dart';

/// Opens the "More" menu of the selection's tools (the rarely used actions are behind it).
Future<void> openSelectionMore(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('selection-more')));
  await tester.pumpAndSettle();
}

/// Opens "More" when the tool [key] is not on the selection's tools themselves (which tools are there depends on whether the card has
/// helpers to offer for what is selected).
Future<void> revealSelectionTool(WidgetTester tester, String key) async {
  if (find.byKey(ValueKey(key)).evaluate().isNotEmpty || find.byKey(const ValueKey('selection-more')).evaluate().isEmpty) return;
  await openSelectionMore(tester);
}

/// The button [label] of the menu at a text selection: an icon with that tooltip, or the words where it has no icon.
Finder selectionMenuButton(String label) => find.descendant(
      of: find.byType(SelectionPill),
      matching: find.byWidgetPredicate((w) => w is Tooltip && w.message == label || w is Text && w.data == label),
    );

/// Unfolds "More" of the menu at a text selection, when it has one that is folded. (It pumps for a fixed time: a page that is still
/// being read shows a spinner, which never settles.)
Future<void> unfoldSelectionMenu(WidgetTester tester) async {
  final more = selectionMenuButton('More').hitTestable();
  if (more.evaluate().isEmpty) return;
  await tester.tap(more.last);
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Presses the button [label] of the menu at a text selection, which may be behind "More".
Future<void> pressInSelectionMenu(WidgetTester tester, String label) async {
  if (selectionMenuButton(label).hitTestable().evaluate().isEmpty) await unfoldSelectionMenu(tester);
  await tester.tap(selectionMenuButton(label).hitTestable().first);
}
