import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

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
