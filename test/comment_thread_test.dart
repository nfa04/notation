import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/export/note_pdf_export.dart';
import 'package:notation_content/models/authorship.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/models/pdf_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _ana = 'aaaaaaaaaaaaaaaa:Ana';

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late String id;

  group('the thread under a comment is kept with it', () {
    test('replies and the resolved state survive saving and loading', () async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      final thread = CommentThread(
        replies: [CommentReply(id: 'r1', at: DateTime.fromMillisecondsSinceEpoch(1700000000000), text: 'Agreed', author: _ana)],
        resolved: true,
        resolvedBy: _ana,
        resolvedAt: DateTime.fromMillisecondsSinceEpoch(1700000100000),
      );
      note.textBoxes[0] = [TextBoxWidgetModel(id: 'c1', position: const Offset(10, 10), initialText: 'Comment: x', style: TextBoxStyle.defaults.withThread(thread))];
      await repo.saveNote(note);
      final back = (await repo.loadNote(id))!.textBoxes[0]!.single;
      expect(back.style.thread, thread);
      expect(back.style.thread!.replies.single.author, _ana);
      expect(back.style.thread!.resolvedAt, DateTime.fromMillisecondsSinceEpoch(1700000100000));
    });

    test('a comment written before threads reads as open with no replies, and an unreadable thread is ignored', () {
      // the look as an older version saved it: no `th`
      final old = TextBoxStyle.fromJson(jsonDecode('{"bg":4294967295,"op":0.95,"bc":4290624957,"bw":1,"r":8,"tc":3707764736}'));
      expect(old.thread, isNull);
      expect(old.isDefault, isTrue); // (and so it is still not written at all)
      expect(TextBoxStyle.fromJson({'th': 'rubbish'}).thread, isNull);
      expect(TextBoxStyle.fromJson({'th': {'rp': [5, {'x': 1}], 'rs': 3}}).thread, isNull); // (the replies that cannot be read are left out)
      // a thread with nothing in it is no thread
      expect(TextBoxStyle.defaults.withThread(const CommentThread()).isDefault, isTrue);
    });

    test('what an older version keeps of a look with a thread is the look; the thread is extra', () {
      final withThread = TextBoxStyle.defaults.withThread(CommentThread(replies: [CommentReply(id: 'r', at: DateTime.fromMillisecondsSinceEpoch(5), text: 'hi')]));
      final json = withThread.toJson();
      expect(json.keys, containsAll(['bg', 'op', 'bc', 'bw', 'r', 'tc', 'th'])); // (the old keys are all still there)
      expect(withThread, isNot(TextBoxStyle.defaults)); // so that a change of the thread is a change of the box (sync, undo)
      expect(withThread.copyWith(opacity: 0.5).thread, withThread.thread); // restyling the box keeps what was said
    });

    test('an export puts the replies under the comment, and says when it was settled', () {
      final thread = CommentThread(
        replies: [CommentReply(id: 'r', at: DateTime(2026, 12, 18, 9, 30), text: 'Fixed', author: _ana)],
        resolved: true,
        resolvedBy: _ana,
        resolvedAt: DateTime(2026, 12, 18, 10),
      );
      final text = commentTextWithThread('Check this', thread);
      expect(text, startsWith('Check this\n\nAna ('));
      expect(text, contains('): Fixed'));
      expect(text, endsWith('Resolved by Ana'));
      expect(commentTextWithThread('Check this', null), 'Check this');
    });
  });

  Future<NoteData> reload() async => (await repo.loadNote(id))!;

  Future<void> open(WidgetTester tester, {Authorship? authorship}) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.highlights[0] = [PdfHighlight(rect: const Rect.fromLTRB(100, 300, 300, 330), color: Colors.blue.withValues(alpha: 0.3), commentBox: 'c1', author: 'bbbbbbbbbbbbbbbb:Ben')];
      note.textBoxes[0] = [TextBoxWidgetModel(id: 'c1', position: const Offset(320, 280), initialText: 'Comment: the first remark', author: 'bbbbbbbbbbbbbbbb:Ben')];
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, authorship: authorship)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
  }

  Future<void> saved(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
  }

  Future<void> undo(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('undo-any')));
    await tester.pumpAndSettle();
  }

  testWidgets('a reply goes under the comment with a name and a time, is saved, and is one step to take back', (tester) async {
    await open(tester, authorship: Authorship()..set('Ana')..setId('aaaaaaaaaaaaaaaa'));
    expect(find.byKey(const ValueKey('comment-author-c1')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('comment-card-c1')), matching: find.text('Ben')), findsOneWidget); // who wrote the comment

    await tester.tap(find.byKey(const ValueKey('comment-reply-c1')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('comment-reply-field-c1')), 'I agree with this');
    await tester.tap(find.byKey(const ValueKey('comment-reply-send-c1')));
    await tester.pumpAndSettle();

    expect(find.text('I agree with this'), findsOneWidget);
    expect(find.textContaining('Ana  '), findsOneWidget); // the name of the person replying, and the time after it
    expect(find.byKey(const ValueKey('comment-reply-field-c1')), findsNothing); // the box to write in closed
    await saved(tester);
    var box = (await tester.runAsync(reload))!.textBoxes[0]!.single;
    expect(box.style.thread!.replies.single.text, 'I agree with this');
    expect(box.style.thread!.replies.single.author, 'aaaaaaaaaaaaaaaa:Ana');

    await undo(tester);
    expect(find.text('I agree with this'), findsNothing);
    await saved(tester);
    box = (await tester.runAsync(reload))!.textBoxes[0]!.single;
    expect(box.style.thread, isNull);
  });

  testWidgets('a comment is settled and opened again; settled ones hide until asked for; each is one step', (tester) async {
    await open(tester, authorship: Authorship()..set('Ana')..setId('aaaaaaaaaaaaaaaa'));
    expect(find.byKey(const ValueKey('comment-show-resolved')), findsNothing); // nothing is settled yet

    await tester.tap(find.byKey(const ValueKey('comment-resolve-c1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('comment-card-c1')), findsNothing); // gone from the strip
    expect(find.byKey(const ValueKey('comment-show-resolved')), findsOneWidget);
    expect(find.text('Show 1 resolved'), findsOneWidget);
    await saved(tester);
    var box = (await tester.runAsync(reload))!.textBoxes[0]!.single;
    expect(box.style.thread!.resolved, isTrue);
    expect(box.style.thread!.resolvedBy, 'aaaaaaaaaaaaaaaa:Ana');

    await tester.tap(find.byKey(const ValueKey('comment-show-resolved')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('comment-card-c1')), findsOneWidget);
    expect(find.text('Resolved by Ana'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('comment-resolve-c1'))); // (it says Reopen now)
    await tester.pumpAndSettle();
    expect(find.text('Resolved by Ana'), findsNothing);
    expect(find.byKey(const ValueKey('comment-show-resolved')), findsNothing); // nothing is settled again
    await saved(tester);
    box = (await tester.runAsync(reload))!.textBoxes[0]!.single;
    expect(box.style.thread, isNull);

    // taking back the reopening settles it again, in one step
    await undo(tester);
    expect(find.text('Resolved by Ana'), findsOneWidget);
    await undo(tester);
    expect(find.text('Resolved by Ana'), findsNothing);
    expect(find.byKey(const ValueKey('comment-show-resolved')), findsNothing);
    expect(find.byKey(const ValueKey('comment-card-c1')), findsOneWidget);
  });

  testWidgets('deleting a comment is a step that can be taken back, and brings the marks back', (tester) async {
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('comment-delete-c1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('comment-card-c1')), findsNothing);
    await undo(tester);
    expect(find.byKey(const ValueKey('comment-card-c1')), findsOneWidget);
    await saved(tester);
    final back = (await tester.runAsync(reload))!;
    expect(back.textBoxes[0]!.map((b) => b.id), ['c1']);
    expect(back.highlights[0]!.map((h) => h.commentBox), ['c1']);
  });
}
