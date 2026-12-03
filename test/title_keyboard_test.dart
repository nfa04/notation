import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/features/feature.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/shortcuts/shortcut_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() async {
    AppDatabase.initFfi();
    // (Inter, as the app sets its text: the test font is far wider and hides how much room the title really has)
    final loader = FontLoader('Inter');
    for (final f in ['Light', 'Regular', 'Medium']) {
      loader.addFont(Future.value(ByteData.sublistView(File('assets/fonts/Inter-$f.ttf').readAsBytesSync())));
    }
    await loader.load();
  });

  testWidgets('on a phone the title keeps the keyboard when it opens', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(360, 720) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final features = FeatureSettings((k) async => null, (k, v) async {});
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      await db.delete('settings');
      repo = NoteRepository(db);
      await repo.settings.set('index_handwriting', '0');
      await repo.settings.set('pdf_handwriting_text', '0');
      id = await repo.createNote(title: 'Lecture 4');
    });
    await tester.pumpWidget(MaterialApp(theme: ThemeData(fontFamily: 'Inter'), home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, onLeave: () {}, repository: repo, features: features, shortcuts: ShortcutService.inMemory(mac: false))));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    final field = find.descendant(of: find.byType(AppBar), matching: find.byType(EditableText));
    await tester.tap(field);
    await tester.pump();
    final node = tester.widget<EditableText>(field).focusNode;
    expect(node.hasFocus, isTrue, reason: 'the tap focuses the title');
    // the keyboard comes up: the bottom of the screen is taken
    tester.view.viewInsets = const FakeViewPadding(bottom: 300 * 3);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    expect(node.hasFocus, isTrue, reason: 'the title keeps the focus when the keyboard is up');
    expect(find.descendant(of: find.byType(AppBar), matching: find.byType(EditableText)), findsOneWidget);
    await tester.enterText(find.descendant(of: find.byType(AppBar), matching: find.byType(EditableText)), 'Lecture 5');
    await tester.pump();
    expect(tester.widget<EditableText>(find.descendant(of: find.byType(AppBar), matching: find.byType(EditableText))).controller.text, 'Lecture 5');
    debugDefaultTargetPlatformOverride = null;
  });
}
