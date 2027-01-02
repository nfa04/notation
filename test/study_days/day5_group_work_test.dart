import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/block_editor/block_editor.dart';
import 'package:notes/collab/collab_service.dart';
import 'package:notation_content/collab/transport.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';

import '../close_editor.dart';
import '../ink_prefetch_test.dart' show FakeReader, word;
import '../support/fake_model.dart';
import '../support/selection_more.dart';
import '../support/temp_dir.dart';
import 'study_day.dart';

/// Day 5 of Part A, group work: the host reads the writing and the guest gets the readings, the guest corrects a misreading (every
/// other device takes it), and on a phone a paragraph and handwriting are asked about from the same actions.
const _misread = 'the eigen rector keeps its direction';
const _meant = 'the eigenvector keeps its direction';
const _meantAfter = 'the eigenvector keeps its own direction';
const _paragraph = 'The determinant is zero exactly when the matrix is singular.';

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('Day 5: the guest reads what the host read, corrects it, and asks on a phone', (tester) async {
    screen(tester, const Size(1000, 1800));
    late NoteRepository repo, guestRepo, otherRepo;
    late CollabService host, guest, other;
    late String id;
    final hub = LoopbackHub();
    late Directory dir;
    await tester.runAsync(() async {
      dir = Directory.systemTemp.createTempSync('day5_');
      repo = NoteRepository(await AppDatabase.open(path: '${dir.path}/a.db'));
      guestRepo = NoteRepository(await AppDatabase.open(path: '${dir.path}/b.db'));
      host = CollabService(repo, builtInServer: '', hostTransport: (_) async => hub.host, joinTransport: (_) => hub.guest, supportDirectory: () async => Directory('${dir.path}/a')..createSync());
      guest = CollabService(guestRepo, builtInServer: '', hostTransport: (_) async => hub.host, joinTransport: (_) => hub.guest, supportDirectory: () async => Directory('${dir.path}/b')..createSync());
      otherRepo = NoteRepository(await AppDatabase.open(path: '${dir.path}/c.db'));
      other = CollabService(otherRepo, builtInServer: '', hostTransport: (_) async => hub.host, joinTransport: (_) => hub.guest, supportDirectory: () async => Directory('${dir.path}/c')..createSync());
      await host.load();
      await guest.load();
      await other.load();
      await other.setName('Cara');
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
    final guestId = attempt.noteId!;
    // (a second guest, who does not open the note yet)
    late JoinAttempt second;
    await tester.runAsync(() async {
      second = other.join(host.inviteFor(id)!);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tapReal(find.text('Let in'), 'the second guest asks to join');
    await waitUntil(tester, () => second.noteId != null, 'the second guest is in');
    await tapReal(find.text('Close'), 'the panel closes');
    final otherId = second.noteId!;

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
    await tapWhenThere(tester, find.byKey(const ValueKey('ink-correct-save')), 'step 2: the correction can be saved');
    Future<List<(String, bool)>> hostReadings() async => [for (final t in await repo.text.inkTexts(id)) (t.text, t.corrected)];
    bool corrected(List<(String, bool)> rows) => rows.length == 1 && rows.single == (_meant, true);
    for (var i = 0; i < 40 && !corrected((await tester.runAsync(hostReadings))!); i++) {
      await settle(100);
    }
    expect((await tester.runAsync(hostReadings))!, [(_meant, true)], reason: 'step 2: the correction reached the host');
    await waitStored(tester, () async => [for (final t in await guestRepo.text.inkTexts(guestId)) (t.text, t.corrected)], corrected, 'step 2: the guest keeps it too');

    // and a second time, from the lasso: the later correction takes the place of the earlier one, on the host as well
    Finder ofGuest(Finder f) => find.descendant(of: find.byKey(const ValueKey('guest-editor')), matching: f);
    Future<void> guestDraws() async {
      final menu = ofGuest(find.byKey(const ValueKey('mode-menu')));
      if (menu.evaluate().isNotEmpty) {
        await tester.tap(menu);
        await settle(100);
        await tester.tap(find.byKey(const ValueKey('mode-item-draw')));
      } else {
        await tester.tap(ofGuest(find.text('Draw')));
      }
      await settle(100);
    }

    await guestDraws();
    // (the bar with the drawing tools slides in from the side of the page: it is waited for where it can be tapped)
    final picker = ofGuest(find.byTooltip(lassoTooltip)).hitTestable();
    await waitFor(tester, picker, 'step 2: the drawing tools have slid in');
    await tester.tap(picker);
    await settle(100);
    final sheet = ofGuest(find.byKey(const ValueKey('page-0')));
    Offset at(double x, double y) => tester.getTopLeft(sheet) + Offset(x, y) * ((tester.getTopRight(sheet).dx - tester.getTopLeft(sheet).dx) / 800);
    final round = await tester.startGesture(at(110, 260), kind: PointerDeviceKind.touch);
    for (final p in [at(320, 260), at(320, 370), at(110, 370), at(110, 265)]) {
      await round.moveTo(p);
      await tester.pump();
    }
    await round.up();
    await settle(100);
    await tapReal(ofGuest(find.byKey(const ValueKey('correct-reading'))), 'step 2: a lassoed block can be corrected again');
    await waitFor(tester, field, 'step 2: the field comes again');
    await tester.enterText(field, _meantAfter);
    await tapWhenThere(tester, find.byKey(const ValueKey('ink-correct-save')), 'step 2: the correction can be saved');
    bool again(List<(String, bool)> rows) => rows.length == 1 && rows.single == (_meantAfter, true);
    for (var i = 0; i < 40 && !again((await tester.runAsync(hostReadings))!); i++) {
      await settle(100);
    }
    expect((await tester.runAsync(hostReadings))!, [(_meantAfter, true)], reason: 'step 2: the second correction reached the host');

    // every other guest has it too, also one who opens the note only now
    await tester.pumpWidget(editors(MaterialApp(key: const ValueKey('other-app'), home: FixedPageNoteEditor(key: const ValueKey('other-editor'), noteId: otherId, repository: otherRepo, collab: other, handwriting: guestReader, inkIdle: const Duration(milliseconds: 40)))));
    Future<List<(String, bool)>> otherReadings() async => [for (final t in await otherRepo.text.inkTexts(otherId)) (t.text, t.corrected)];
    for (var i = 0; i < 60 && !again((await tester.runAsync(otherReadings))!); i++) {
      await settle(100);
    }
    expect((await tester.runAsync(otherReadings))!, [(_meantAfter, true)], reason: 'step 2: the other guest was given the correction');
    expect(guestReader.calls, isEmpty, reason: 'step 2: without reading the writing');

    var ended = false;
    Future.wait([guest.end(guestId), other.end(otherId), host.end(id)]).then((_) => ended = true);
    for (var i = 0; i < 30 && !ended; i++) {
      await settle(100);
    }
    expect(ended, isTrue);
    await tester.pumpWidget(const SizedBox());
    await settle();

    // the host reads the note again, with a changed reader that still misreads: new writing is read, the correction stays
    await tester.runAsync(() async {
      final note = (await repo.loadNote(id))!;
      note.strokes = {0: [...note.strokes[0]!, ...word('x', 150, 700)]};
      await repo.saveNote(note);
    });
    final changed = FakeReader((s) => _misread)..tag = 'v2';
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: const ValueKey('host-again'), noteId: id, repository: repo, handwriting: changed, inkIdle: const Duration(milliseconds: 40))));
    await waitStored(tester, hostReadings, (rows) => rows.length == 2, 'step 2: the new writing is read');
    expect(changed.calls, isNotEmpty);
    expect([for (final r in (await tester.runAsync(hostReadings))!) if (r.$2) r], [(_meantAfter, true)], reason: 'step 2: the host reading again does not undo the correction');
    await closeEditor(tester);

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
    await waitFor(tester, find.byType(BlockEditor), 'step 3: the paragraph is there');
    final written = tester.state<BlockEditorState>(find.byType(BlockEditor).first);
    Offset letter(int i) => written.screenRectOf(TextRange(start: i, end: i + 1))!.center;
    // a finger held on the first word and drawn to the last selects the paragraph
    final held = await tester.startGesture(letter(0));
    await tester.pump(const Duration(milliseconds: 700));
    await held.moveTo(letter(_paragraph.length - 1));
    await tester.pump();
    await held.up();
    await tester.pumpAndSettle();
    final ask = selectionMenuItem('Ask about this');
    expect(ask, findsOneWidget, reason: 'step 3: a selection in the written document offers to ask about it, first in its menu');
    await tester.tap(ask);
    await waitFor(tester, find.byKey(const ValueKey('assistant-quote')), 'step 3: what was selected is quoted');
    expect(find.descendant(of: find.byKey(const ValueKey('assistant-quote')), matching: find.text(_paragraph)), findsOneWidget, reason: 'step 3: the whole paragraph');
    await tapWhenThere(tester, find.byKey(const ValueKey('assistant-close')), 'step 3: the assistant has slid in and can be closed');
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
    for (final action in ['selection-ask', 'selection-explain', 'link-from-ink', 'selection-copy']) {
      expect(tester.getSize(find.byKey(ValueKey(action))).height, 44, reason: 'step 3: $action is a row a finger lands on');
    }
    await tester.tap(find.byKey(const ValueKey('selection-ask')));
    await waitFor(tester, find.byKey(const ValueKey('assistant-quote')), 'step 3: the handwriting is quoted');
    expect(find.descendant(of: find.byKey(const ValueKey('assistant-quote')), matching: find.text(_meantAfter)), findsOneWidget, reason: 'step 3: with the corrected reading');
    await tapWhenThere(tester, find.byKey(const ValueKey('assistant-close')), 'step 3: the assistant has slid in and can be closed');
    await tester.pumpAndSettle();
    await letRead(tester, 500);
    await closeEditor(tester);
  });
}
