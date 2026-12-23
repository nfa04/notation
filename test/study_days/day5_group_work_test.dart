import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/collab/collab_service.dart';
import 'package:notes/collab/transport.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';

import '../close_editor.dart';
import '../ink_prefetch_test.dart' show FakeReader, word;
import '../support/fake_model.dart';
import '../support/temp_dir.dart';
import 'study_day.dart';

/// Day 5 of Part A, group work: the host reads the writing and the guest gets the readings, the guest corrects a misreading, and on a
/// phone a paragraph and handwriting are asked about from the same actions.
const _misread = 'the eigen rector keeps its direction';
const _meant = 'the eigenvector keeps its direction';
const _paragraph = 'The determinant is zero exactly when the matrix is singular.';

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('Day 5: the guest reads what the host read, corrects it, and asks on a phone', (tester) async {
    screen(tester, const Size(1800, 1800));
    late NoteRepository repo, guestRepo;
    late CollabService host, guest;
    late String id;
    final hub = LoopbackHub();
    late Directory dir;
    await tester.runAsync(() async {
      dir = Directory.systemTemp.createTempSync('day5_');
      repo = NoteRepository(await AppDatabase.open(path: '${dir.path}/a.db'));
      guestRepo = NoteRepository(await AppDatabase.open(path: '${dir.path}/b.db'));
      host = CollabService(repo, builtInServer: '', hostTransport: (_) async => hub.host, joinTransport: (_) => hub.guest, supportDirectory: () async => Directory('${dir.path}/a')..createSync());
      guest = CollabService(guestRepo, builtInServer: '', hostTransport: (_) async => hub.host, joinTransport: (_) => hub.guest, supportDirectory: () async => Directory('${dir.path}/b')..createSync());
      await host.load();
      await guest.load();
      await host.setName('Anna');
      await guest.setName('Ben');
      id = await repo.createNote(title: 'Group work');
      final note = (await repo.loadNote(id))!;
      note.strokes = {0: word('w', 150, 300, n: 6)};
      note.documentText = _paragraph;
      await repo.saveNote(note);
    });
    addTearDown(() => deleteTreeSync(dir));

    final hostReader = FakeReader((s) => _misread, unsure: const ['rector']);
    final guestReader = FakeReader((s) => 'guest read');
    Widget editors(Widget second) => Column(textDirection: TextDirection.ltr, children: [
          Expanded(child: MaterialApp(home: FixedPageNoteEditor(key: const ValueKey('host-editor'), noteId: id, repository: repo, collab: host, handwriting: hostReader, inkIdle: const Duration(milliseconds: 40)))),
          Expanded(child: second),
        ]);

    /// Real time for the sockets and the database, and test time for the editors' timers.
    Future<void> settle([int ms = 200]) async {
      await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> tapReal(Finder f, String step) async {
      await waitFor(tester, f, step);
      await tester.ensureVisible(f);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() async {
        await tester.tap(f);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump(const Duration(milliseconds: 300));
    }

    await tester.pumpWidget(editors(const SizedBox()));
    await settle();
    await settle();

    // the host starts a session on the open note and lets the guest in
    await tapReal(find.byKey(const ValueKey('share-button')), 'the note can be shared');
    await tapReal(find.byKey(const ValueKey('live-button')), 'live');
    await tapReal(find.byKey(const ValueKey('live-start')), 'start');
    await waitFor(tester, find.byKey(const ValueKey('live-server')), 'a server is asked for');
    await tester.enterText(find.byKey(const ValueKey('live-server')), 'ws://localhost:8787');
    await tapReal(find.byKey(const ValueKey('live-start')), 'start again');
    await waitFor(tester, find.byKey(const ValueKey('live-link')), 'the session is on');
    late JoinAttempt attempt;
    await tester.runAsync(() async {
      attempt = guest.join(host.inviteFor(id)!);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tapReal(find.text('Let in'), 'the guest asks to join');
    await waitUntil(tester, () => attempt.noteId != null, 'the guest is in and has the note');
    await tapReal(find.text('Close'), 'the panel closes');
    final guestId = attempt.noteId!;

    // 1. The host reads the ink, and the guest gets the readings without reading
    await tester.pumpWidget(editors(MaterialApp(key: const ValueKey('guest-app'), home: FixedPageNoteEditor(key: const ValueKey('guest-editor'), noteId: guestId, repository: guestRepo, collab: guest, handwriting: guestReader, inkIdle: const Duration(milliseconds: 40)))));
    final unsure = find.descendant(of: find.byKey(const ValueKey('guest-editor')), matching: find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('margin-mark-read:')));
    for (var i = 0; i < 40 && unsure.evaluate().isEmpty; i++) {
      await settle(100);
    }
    expect(unsure, findsOneWidget, reason: 'step 1: the guest sees what the host read, with the word it was not sure of');
    expect(guestReader.calls, isEmpty, reason: 'step 1: the guest did not read the writing itself');

    // 2. The guest corrects the misreading: the host has the correction, and keeps it
    await tester.tap(unsure);
    await settle(100);
    await tester.tap(find.byKey(const ValueKey('margin-edit')));
    final field = find.byKey(const ValueKey('ink-correct-field'));
    await waitFor(tester, field, 'step 2: the guest can say what is written');
    await tester.enterText(field, _meant);
    await tester.tap(find.byKey(const ValueKey('ink-correct-save')));
    Future<List<(String, bool)>> hostReadings() async => [for (final t in await repo.text.inkTexts(id)) (t.text, t.corrected)];
    bool corrected(List<(String, bool)> rows) => rows.length == 1 && rows.single == (_meant, true);
    for (var i = 0; i < 40 && !corrected((await tester.runAsync(hostReadings))!); i++) {
      await settle(100);
    }
    expect((await tester.runAsync(hostReadings))!, [(_meant, true)], reason: 'step 2: the correction reached the host');
    await settle(600);
    await settle(600);
    expect((await tester.runAsync(hostReadings))!, [(_meant, true)], reason: 'step 2: and the host reading again does not undo it');
    await waitStored(tester, () async => [for (final t in await guestRepo.text.inkTexts(guestId)) (t.text, t.corrected)], corrected, 'step 2: the guest keeps it too');

    var ended = false;
    Future.wait([guest.end(guestId), host.end(id)]).then((_) => ended = true);
    for (var i = 0; i < 30 && !ended; i++) {
      await settle(100);
    }
    expect(ended, isTrue);
    await tester.pumpWidget(const SizedBox());
    await settle();

    // 3. On a phone, a paragraph is selected to ask about it, and handwriting has the same actions in a sheet
    screen(tester, const Size(400, 900));
    final model = FakeModel()..respond = (_) => 'Because its columns are dependent.';
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: const ValueKey('phone-editor'), noteId: guestId, repository: guestRepo, handwriting: guestReader, ai: AiService(providers: [model]))));
    await settleEditor(tester);

    Future<void> mode(String name, String label) async {
      final menu = find.byKey(const ValueKey('mode-menu'));
      if (menu.evaluate().isNotEmpty) {
        await tester.tap(menu);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('mode-item-$name')));
      } else {
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
      }
      await tester.pumpAndSettle();
    }

    await mode('document', 'Document');
    final line = find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().startsWith('The determinant'));
    await waitFor(tester, line, 'step 3: the paragraph is there');
    await tester.longPressAt(tester.getRect(line).centerLeft + const Offset(30, 0));
    await tester.pumpAndSettle();
    final ask = find.text('Ask about this');
    expect(ask, findsOneWidget, reason: 'step 3: a selection in the written document offers to ask about it');
    await tester.tap(ask);
    await waitFor(tester, find.byKey(const ValueKey('assistant-quote')), 'step 3: what was selected is quoted');
    final quoted = tester.widget<Text>(find.descendant(of: find.byKey(const ValueKey('assistant-quote')), matching: find.byType(Text)).first).data!;
    expect(quoted.trim(), isNotEmpty);
    expect(_paragraph, contains(quoted.trim()), reason: 'step 3: from the paragraph');
    await tester.tap(find.byKey(const ValueKey('assistant-close')));
    await tester.pumpAndSettle();

    await mode('draw', 'Draw');
    final lasso = find.byTooltip(lassoTooltip);
    await tester.ensureVisible(lasso);
    await tester.pumpAndSettle();
    await tester.tap(lasso);
    await tester.pumpAndSettle();
    final g = await tester.startGesture(onPage(tester, const Offset(110, 260)), kind: PointerDeviceKind.touch);
    for (final p in const [Offset(320, 260), Offset(320, 370), Offset(110, 370), Offset(110, 265)]) {
      await g.moveTo(onPage(tester, p));
      await tester.pump();
    }
    await g.up();
    await tester.pumpAndSettle();
    final open = find.byKey(const ValueKey('selection-sheet-open'));
    await waitFor(tester, open, 'step 3: on a phone the selection has one button, not a crowded bar');
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('selection-sheet')), findsOneWidget);
    for (final action in ['ask', 'explain', 'link', 'copy']) {
      expect(tester.getSize(find.byKey(ValueKey('selection-$action'))).height, 44, reason: 'step 3: $action is a row a finger lands on');
    }
    await tester.tap(find.byKey(const ValueKey('selection-ask')));
    await waitFor(tester, find.byKey(const ValueKey('assistant-quote')), 'step 3: the handwriting is quoted');
    expect(find.descendant(of: find.byKey(const ValueKey('assistant-quote')), matching: find.text(_meant)), findsOneWidget, reason: 'step 3: with the corrected reading');
    await tester.tap(find.byKey(const ValueKey('assistant-close')));
    await tester.pumpAndSettle();
    await letRead(tester, 500);
    await closeEditor(tester);
  });
}
