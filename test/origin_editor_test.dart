import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/origin.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/editor/origin_spans.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/rich_text.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'support/fake_model.dart';

/// The *AI* mark in the editor: text whose source changed is made again as one step, or taken for the person's own.
const old = 'Athens was the only city state.';
const again = 'Athens and Sparta were city states.';

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late String id, other;

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      other = await repo.createNote(title: 'Lecture');
      Future<void> lecture(String value) async {
        final n = (await repo.loadNote(other))!;
        n.textBoxes = {
          0: [TextBoxWidgetModel(id: 'b', position: const Offset(10, 10), initialText: value)],
        };
        await repo.saveNote(n);
      }

      await lecture('Athens was a city state.');
      id = await repo.createNote(title: 'History');
      final n = (await repo.loadNote(id))!;
      n.documentText = old;
      n.documentSpans = [TextSpanAttribute(start: 0, end: old.length, type: AttributeType.origin, value: 'r1')];
      await repo.saveNote(n);
      await repo.keepAi(NoteAiRow(noteId: id, kind: 'summary', content: old, createdAt: DateTime(2026), cites: [CitedPlace(other, page: 0)]));
      await repo.keepAi((await originRow(repo, id, 'r1', old, raw: old))!);
      await lecture(again);
    });
    final model = FakeModel()..respond = (_) => again;
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, ai: AiService(providers: [model]))));
    await settleEditor(tester);
    await letRead(tester, 3000);
  }

  Future<void> openMark(WidgetTester tester) async {
    final mark = find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('margin-mark-ai:'));
    expect(mark, findsOneWidget);
    await tester.tap(mark);
    await tester.pumpAndSettle();
  }

  Future<(String, List<OriginRun>)> saved(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 2));
    return (await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final n = (await repo.loadNote(id))!;
      return (n.documentText, originRuns(n.documentText, n.documentSpans));
    }))!;
  }

  testWidgets('out of date, the mark makes the text again, and undo brings the old one back in one step', (tester) async {
    await open(tester);
    await openMark(tester);
    expect(find.byKey(const ValueKey('margin-ai-stale')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('margin-ai-again')));
    await letRead(tester, 2000);
    await tester.pumpAndSettle();
    var (value, runs) = await saved(tester);
    expect(value, again);
    expect(runs.single.id, isNot('r1'));
    await tester.tap(find.byKey(const ValueKey('undo-any')));
    await tester.pumpAndSettle();
    (value, runs) = await saved(tester);
    expect(value, old);
    expect(runs.single.id, 'r1');
    await closeEditor(tester);
  });

  testWidgets('a save of a note no record cites starts no pass; one of a cited note does, after a quiet', (tester) async {
    await open(tester);
    Future<void> save(String? note) => tester.runAsync(() async {
          final of = note ?? await repo.createNote(title: 'Elsewhere');
          final n = (await repo.loadNote(of))!;
          n.documentText = '${n.documentText} More.';
          await repo.saveNote(n);
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
    final before = OriginReader.passes;
    await save(null);
    await tester.pump(const Duration(seconds: 10));
    await letRead(tester, 500);
    expect(OriginReader.passes, before);
    await save(other);
    await tester.pump(const Duration(seconds: 3));
    expect(OriginReader.passes, before, reason: 'not while the person may still be writing');
    await tester.pump(const Duration(seconds: 6));
    await letRead(tester, 1000);
    expect(OriginReader.passes, before + 1);
    await closeEditor(tester);
  });

  testWidgets('"Make it mine" takes the mark off and leaves the words; undo puts it back', (tester) async {
    await open(tester);
    await openMark(tester);
    await tester.tap(find.byKey(const ValueKey('margin-ai-mine')));
    await tester.pumpAndSettle();
    var (value, runs) = await saved(tester);
    expect(value, old);
    expect(runs, isEmpty);
    await tester.tap(find.byKey(const ValueKey('undo-any')));
    await tester.pumpAndSettle();
    (value, runs) = await saved(tester);
    expect(runs.single.id, 'r1');
    await closeEditor(tester);
  });
}
