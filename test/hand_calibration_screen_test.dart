import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/ink/hand_synth.dart';
import 'package:notes/screens/hand_calibration_screen.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('writing letters in the boxes and saving keeps a profile; a box can be written again', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = (await tester.runAsync(() => AppDatabase.open(path: ':memory:')))!;
    final settings = SettingsRepository(db);
    HandProfile? saved;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => TextButton(onPressed: () async => saved = await Navigator.of(context).push<HandProfile>(MaterialPageRoute(builder: (_) => HandCalibrationScreen(settings: settings, characters: 'aceo'))), child: const Text('open')))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    Future<void> write(String key) async {
      final at = tester.getTopLeft(find.byKey(ValueKey(key)));
      final g = await tester.startGesture(at + const Offset(20, 74));
      await g.moveBy(const Offset(0, -28));
      await g.moveBy(const Offset(20, 0));
      await g.up();
      await tester.pump();
    }

    // too little: saving says why and keeps nothing
    await write('hand-box-a#0');
    expect(find.text('1 boxes written'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hand-save')));
    await tester.pump();
    expect(find.textContaining('at least three small letters'), findsOneWidget);
    expect(saved, isNull);

    await write('hand-box-c#0');
    await write('hand-box-e#0');
    await write('hand-box-o#0');
    await write('hand-box-o#1');
    expect(find.text('5 boxes written'), findsOneWidget);
    // write a box again: clear it
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('hand-box-o#1')), matching: find.byKey(const ValueKey('hand-box-clear'))), warnIfMissed: false);
    await tester.pump();
    expect(find.text('4 boxes written'), findsOneWidget);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('hand-save')));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    expect(saved, isNotNull);
    expect(saved!.glyphs.keys.toSet(), {'a', 'c', 'e', 'o'});
    final stored = await tester.runAsync(() => settings.get(HandProfile.settingsKey));
    expect(HandProfile.fromJsonText(stored)!.glyphs['a']!.length, 1);
    expect(currentHandProfile.value, isNotNull);
  });
}
