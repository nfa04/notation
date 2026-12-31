import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/features/feature.dart';
import 'package:notes/features/toolbar_profiles.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/shortcuts/shortcut_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';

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

  testWidgets('a phone keeps the room of the app bar for the title', (tester) async {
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
      final a = ToolbarProfile(id: 'a', name: 'Lecture handwriting', top: ['mode', 'note'], bottom: [], hidden: {}, tools: {Feature.highlighter});
      final b = ToolbarProfile(id: 'b', name: 'Maths', top: ['note'], bottom: [], hidden: {}, tools: {Feature.solve});
      await repo.settings.set('toolbar_profiles', encodeToolbarProfiles([a, b], 'a'));
      id = await repo.createNote(title: 'Lecture 4 — Eigenvalues');
    });
    await tester.pumpWidget(MaterialApp(theme: ThemeData(fontFamily: 'Inter'), home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, onLeave: () {}, repository: repo, features: features, shortcuts: ShortcutService.inMemory(mac: false))));
    await settleEditor(tester);
    final field = find.descendant(of: find.byType(AppBar), matching: find.byType(TextField));
    expect(find.byKey(const ValueKey('toolbar-more-menu')), findsOneWidget);
    final fieldRect = tester.getRect(field);
    final back = tester.getRect(find.byKey(const ValueKey('editor-back')));
    final undo = tester.getRect(find.byKey(const ValueKey('undo-any')));
    // ignore: avoid_print
    print('back $back field $fieldRect undo $undo');
    // the title starts right after the back button, and the field ends where the first action begins
    expect(fieldRect.left - back.right, lessThan(24));
    // (on a phone this narrow the save icon takes no place of its own: it is over the end of the title while there is something to say)
    expect(undo.left - fieldRect.right, lessThan(40));
    final editable = tester.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText)));
    expect(editable.controller.text, 'Lecture 4 — Eigenvalues');
    final painter = TextPainter(text: TextSpan(text: 'Lecture 4', style: editable.style), textDirection: TextDirection.ltr)..layout();
    final visible = tester.getSize(find.descendant(of: field, matching: find.byType(EditableText))).width;
    // ignore: avoid_print
    print('"Lecture 4" ${painter.width} dp in a field of $visible dp');
    expect(painter.width, lessThan(visible));
    painter.dispose();
    // every button of the bar is in reach: the strip scrolls and the arrange button is in the app bar
    await tester.tap(find.byKey(const ValueKey('toolbar-more-menu')));
    await tester.pumpAndSettle();
    // (the profiles are read from the database after the note is shown, which takes a slow machine a while: the menu is opened again)
    for (var i = 0; i < 40 && find.byKey(const ValueKey('toolbar-profile-b')).evaluate().isEmpty; i++) {
      await tester.tapAt(const Offset(5, 700));
      await tester.pumpAndSettle();
      await settleEditor(tester);
      await tester.tap(find.byKey(const ValueKey('toolbar-more-menu')));
      await tester.pumpAndSettle();
    }
    expect(find.byKey(const ValueKey('customize-toolbar')), findsOneWidget);
    expect(find.byKey(const ValueKey('toolbar-profile-b')), findsOneWidget);
    expect(find.byKey(const ValueKey('bottom-strip')), findsOneWidget);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });
}
