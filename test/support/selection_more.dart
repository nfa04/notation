import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Opens the "More" menu of the selection's tools (the rarely used actions are behind it).
Future<void> openSelectionMore(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('selection-more')));
  await tester.pumpAndSettle();
}
