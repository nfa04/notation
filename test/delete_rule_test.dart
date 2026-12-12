import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/widgets/delete_rule.dart';

Widget _host(void Function(BuildContext) onTap) => MaterialApp(
      home: Scaffold(body: Builder(builder: (context) => TextButton(onPressed: () => onTap(context), child: const Text('go')))),
    );

void main() {
  testWidgets('deleteWithUndo removes at once, asks nothing and Undo puts it back', (tester) async {
    final log = <String>[];
    await tester.pumpWidget(_host((c) => deleteWithUndo(c, message: 'Thing deleted', remove: () async => log.add('removed'), restore: () async => log.add('restored'))));
    await tester.tap(find.text('go'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(log, ['removed']);
    expect(find.text('Thing deleted'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pump();
    expect(log, ['removed', 'restored']);
  });

  testWidgets('a failing removal says why in plain words and offers no Undo', (tester) async {
    await tester.pumpWidget(_host((c) => deleteWithUndo(c, message: 'Thing deleted', remove: () async => throw StateError('It is in use'), restore: () async {})));
    await tester.tap(find.text('go'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('It is in use'), findsOneWidget);
    expect(find.text('Undo'), findsNothing);
  });

  testWidgets('confirmDelete names the verb and returns what was chosen', (tester) async {
    bool? answer;
    await tester.pumpWidget(_host((c) async => answer = await confirmDelete(c, title: 'Stop sharing?', body: 'It cannot be taken back.', verb: 'Stop sharing')));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.text('Stop sharing?'), findsOneWidget);
    expect(find.text('OK'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('confirm-delete')));
    await tester.pumpAndSettle();
    expect(answer, isTrue);

    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(answer, isFalse);
  });
}
