import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/features/feature.dart';
import 'package:notes/features/toolbar_profiles.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/shortcuts/shortcut_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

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
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, features: features, shortcuts: ShortcutService.inMemory(mac: false))));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    final field = find.descendant(of: find.byType(AppBar), matching: find.byType(TextField));
    expect(find.byKey(const ValueKey('toolbar-more-menu')), findsOneWidget);
    final width = tester.getSize(field).width;
    // ignore: avoid_print
    print('TITLE WIDTH $width');
    for (final k in ['editor-back', 'undo-any', 'redo-any', 'toolbar-profile-menu', 'customize-toolbar']) {
      final f = find.byKey(ValueKey(k));
      // ignore: avoid_print
      if (f.evaluate().isNotEmpty) print('$k ${tester.getRect(f)}');
    }
    // ignore: avoid_print
    print('field ${tester.getRect(field)}');
    expect(width, greaterThan(150), reason: 'room for "Lecture 4" at least');
    final text = tester.widget<TextField>(field).controller!.text;
    expect(text, 'Lecture 4 — Eigenvalues');
    // (the test font is wide: 9 letters of it need 162 dp; before, with the profile's name and the arrange button, the title got 128)
    // every button of the bar is in reach: the strip scrolls and the arrange button is in the app bar
    await tester.tap(find.byKey(const ValueKey('toolbar-more-menu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('customize-toolbar')), findsOneWidget);
    expect(find.byKey(const ValueKey('toolbar-profile-b')), findsOneWidget);
    expect(find.byKey(const ValueKey('top-strip')), findsOneWidget);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });
}
