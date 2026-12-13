import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'support/fake_model.dart';
import 'support/native_libs.dart';

void main() {
  setUpAll(AppDatabase.initFfi);
  final pdfium = pdfiumLibrary();
  Future<void> settle(WidgetTester tester, [bool Function()? done]) async {
    for (var i = 0; i < 40 && !(done?.call() ?? false); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }
  for (final pdf in [true, false]) {
    for (final target in ['add-target-page']) {
      testWidgets('a summary taken out again leaves its page deletable (pdf: $pdf)', skip: !pdfium.existsSync(), (tester) async {
        tester.view.physicalSize = const Size(1600, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        Pdfrx.pdfiumModulePath = pdfium.absolute.path;
        late NoteRepository repo;
        late String id;
        await tester.runAsync(() async {
          final dir = await Directory.systemTemp.createTemp('pz_');
          repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
          id = await repo.createNote(title: 'L');
          if (pdf) {
            final doc = pw.Document();
            for (var i = 0; i < 2; i++) { doc.addPage(pw.Page(build: (_) => pw.Text('slide $i'))); }
            final file = File('${dir.path}/s.pdf')..writeAsBytesSync(await doc.save());
            final note = (await repo.loadNote(id))!;
            note.pdfName = 's.pdf'; note.pdfPath = file.path; note.pdfPageCount = 2;
            await repo.saveNote(note);
          }
        });
        final model = FakeModel()..respond = (_) => 'Cells divide.';
        await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, ai: AiService(providers: [model]))));
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('assistant-button')));
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('assistant-tab-made')));
        await settle(tester, () => find.byKey(const ValueKey('generated-make-summary')).evaluate().isNotEmpty);
        await tester.tap(find.byKey(const ValueKey('generated-make-summary')));
        await settle(tester, () => find.byKey(const ValueKey('note-ai-make-summary')).evaluate().isNotEmpty); // (the length is chosen first)
        await tester.tap(find.byKey(const ValueKey('note-ai-make-summary')));
        final add = find.byKey(const ValueKey('note-ai-add-text'));
        await settle(tester, () => add.evaluate().isNotEmpty);
        await tester.tap(add);
        await settle(tester);
        await tester.tap(find.byKey(ValueKey(target)));
        await settle(tester);
        await tester.pump(const Duration(seconds: 2));
        final expectedEnabled = <String, bool>{};
        Future<void> menu(String when) async {
          await tester.tap(find.byKey(const ValueKey('pages-menu')));
          await settle(tester);
          final del = find.widgetWithText(PopupMenuItem<VoidCallback>, 'Delete page');
          expectedEnabled[when] = tester.widget<PopupMenuItem<VoidCallback>>(del).enabled;
          await tester.tapAt(const Offset(5, 5));
          await settle(tester);
        }
        await menu('after add');
        await tester.tap(find.byKey(const ValueKey('mode-document-label')));
        await settle(tester);
        await tester.tap(find.textContaining('Cells divide.', findRichText: true).first);
        await settle(tester);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await settle(tester);
        await tester.pump(const Duration(seconds: 2));
        await menu('after clear');
        expect(expectedEnabled, {'after add': false, 'after clear': true});

      });
    }
  }
}
