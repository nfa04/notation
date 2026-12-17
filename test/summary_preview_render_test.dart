import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/screens/assistant_panel.dart' show ChatText;

void main() {
  testWidgets('a preview draws a table and a formula as widgets, not as source', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SizedBox(width: 460, child: SingleChildScrollView(child: ChatText('**Bold**\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nSo \\(x^2\\) and\n\n\\[ y = 1 \\]', color: Colors.black))),
      ),
    ));
    await tester.pump();
    expect(find.byType(Table), findsWidgets);
    expect(find.textContaining('|---'), findsNothing);
    expect(find.textContaining('\\('), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
