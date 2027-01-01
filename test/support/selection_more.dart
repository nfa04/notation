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

/// The pill over selected text (not the one of the text box it is in, which has the same buttons and can be there too).
final Finder selectionMenu = find.descendant(
  of: find.byWidgetPredicate((w) => w is CustomSingleChildLayout && w.delegate is TextSelectionToolbarLayoutDelegate),
  matching: find.byType(SelectionPill),
);

/// A button of the pill over selected text: an icon with the tooltip [label], or the words themselves.
Finder selectionMenuItem(String label) => find.descendant(
      of: selectionMenu,
      matching: find.byWidgetPredicate((w) => w is IconButton && w.tooltip == label || w is Text && w.data == label),
    );

/// Opens "More" of the pill over selected text, if it has one that is not open yet, so that [selectionMenuItem] finds everything that is
/// offered. (Pumped by hand: a page still being read shows a spinner, which never settles.)
Future<void> openSelectionMenuMore(WidgetTester tester) async {
  final more = selectionMenuItem('More');
  if (more.evaluate().isEmpty) return;
  await tester.tap(more);
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Presses the button [label] of the pill over selected text (it may be behind "More").
Future<void> tapSelectionMenu(WidgetTester tester, String label) async {
  if (selectionMenuItem(label).evaluate().isEmpty) await openSelectionMenuMore(tester);
  await tester.tap(selectionMenuItem(label));
}
