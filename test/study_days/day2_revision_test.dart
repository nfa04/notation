import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/editor/origin_spans.dart';
import 'package:notes/navigation/navigation_requests.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/search_view.dart';
import 'package:notes/search/background_ink_reader.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:notes/widgets/shown_ink_text.dart';

import '../close_editor.dart';
import '../ink_prefetch_test.dart' show FakeReader, word;
import '../support/fake_model.dart';
import '../support/temp_dir.dart';
import 'study_day.dart';

/// Day 2 of Part A, revision on the laptop: a lecture note written on the tablet is searched, asked about, added to and made readable.
const _misread = 'the eigen rector keeps its direction under the matrix';
const _meant = 'the eigenvector keeps its direction under the matrix';
const _own = 'Things to revise before Friday.';

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('Day 2: search handwriting never opened, ask and see what was read, add the answer, show the writing as text', (tester) async {
    screen(tester, const Size(1600, 1000));
    late NoteRepository repo;
    late String id;
    final reader = FakeReader((s) => _misread);
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('day2');
      addTearDown(() => deleteTree(dir));
      // the note as the tablet wrote it, before the reader was installed there: it travels as a note file, without any reading
      final tabletDb = await AppDatabase.open(path: '${dir.path}/tablet.db');
      final tablet = NoteRepository(tabletDb);
      final written = await tablet.createNote(title: 'Linear algebra lecture');
      final note = (await tablet.loadNote(written))!;
      note.strokes = {0: word('ev', 150, 300, n: 6)};
      note.documentText = _own;
      await tablet.saveNote(note);
      final bytes = (await NoteFileService(tablet, supportDirectory: () async => dir).exportBytes(written))!;
      await tabletDb.close();

      final db = await AppDatabase.open(path: '${dir.path}/laptop.db');
      addTearDown(db.close);
      repo = NoteRepository(db);
      id = (await NoteFileService(repo, supportDirectory: () async => dir).importBytes(bytes)).noteId;
    });

    // 1. Search for a term written by hand, in a note that was imported and never opened: the app reads it while idle
    expect((await tester.runAsync(() => repo.text.inkTexts(id)))!, isEmpty, reason: 'step 1: nothing is read yet');
    final background = BackgroundInkReading(
      repository: repo,
      read: reader.recognize,
      canRead: () => true,
      wanted: () async => true,
      onPower: () async => true,
      editorOpen: () => false,
      quiet: Duration.zero,
    );
    addTearDown(background.dispose);
    expect(await tester.runAsync(background.tick), 1, reason: 'step 1: the imported note is read in the background');

    String? opened;
    var openedPage = -2;
    await tester.pumpWidget(MaterialApp(home: SearchView(repository: repo, onOpen: (note, SearchQuery q, page) {
      opened = note;
      openedPage = page;
    })));
    await tester.enterText(find.byKey(const ValueKey('search-field')), 'keeps its direction');
    await tester.pump(const Duration(milliseconds: 500));
    final hit = find.byKey(ValueKey('search-hit-$id-0'));
    await waitFor(tester, hit, 'step 1: the search finds the handwriting');
    await tester.tap(hit);
    expect((opened, openedPage), (id, 0));
    await tester.pumpWidget(const SizedBox());

    // 2. Ask what the lecture said: the answer cites the handwriting, the place is outlined, and what was read there can be seen
    final model = FakeModel()..respond = (_) => 'A vector like that keeps its direction under the matrix [Page 1].';
    final nav = NavigationRequests();
    addTearDown(nav.dispose);
    Future<void> openNote() async {
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: UniqueKey(), noteId: id, repository: repo, navigation: nav, handwriting: reader, ai: AiService(providers: [model]))));
      await settleEditor(tester);
    }

    Future<void> openAssistant() async {
      await tester.ensureVisible(find.byKey(const ValueKey('assistant-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('assistant-button')));
      await tester.pumpAndSettle();
    }

    await openNote();
    await openAssistant();
    await tester.enterText(find.byKey(const ValueKey('assistant-input')), 'What did the lecture say about eigenvectors?');
    await tester.tap(find.byKey(const ValueKey('assistant-send')));
    final cite = find.byKey(const ValueKey('assistant-cite-1-0'));
    await waitFor(tester, cite, 'step 2: the answer names its source');
    expect(model.prompts.map((p) => '${p.system}\n${p.user}').join('\n'), contains(_misread), reason: 'step 2: the handwriting is what the model was given');
    expect(find.byKey(const ValueKey('assistant-cite-ink-1-0')), findsOneWidget, reason: 'step 2: the source says it was read from handwriting');
    await tester.ensureVisible(cite);
    await tester.pumpAndSettle();
    await tester.tap(cite);
    await waitFor(tester, find.byKey(const ValueKey('cited-outline')), 'step 2: the cited strokes light up');
    await tester.pump(const Duration(seconds: 3));
    expect(find.byKey(const ValueKey('cited-outline')), findsNothing);

    // (what was read is shown beside the writing, so "eigen rector" is seen, and put right)
    final read = find.byKey(const ValueKey('assistant-read-1-0'));
    await tester.ensureVisible(read);
    await tester.pumpAndSettle();
    await tester.tap(read);
    await waitFor(tester, find.byKey(const ValueKey('ai-read-text')), 'step 2: "What the AI read" opens');
    expect(tester.widget<SelectableText>(find.byKey(const ValueKey('ai-read-text'))).data, _misread);
    await tester.tap(find.byKey(const ValueKey('ai-read-edit')));
    final field = find.byKey(const ValueKey('ink-correct-field'));
    await waitFor(tester, field, 'step 2: the reading can be corrected from there');
    await tester.enterText(field, _meant);
    await tester.tap(find.byKey(const ValueKey('ink-correct-save')));
    await letRead(tester, 500);
    await waitStored(tester, () async => [for (final t in await repo.text.inkTexts(id)) (t.text, t.corrected)], (rows) => rows.length == 1 && rows.single == (_meant, true), 'step 2: the correction is kept');

    // 3. Add the answer to the note: a week later it can still be told apart from what the person wrote
    final add = find.byKey(const ValueKey('assistant-add-1'));
    await tester.ensureVisible(add);
    await tester.pumpAndSettle();
    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('add-target-document')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    await waitStored(tester, () async => (await repo.ai.of(id, kind: NoteAiRow.originKind)).length, (n) => n == 1, 'step 3: where the added text came from is kept');
    await closeEditor(tester);

    await openNote(); // (a week later)
    final ai = find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('margin-mark-ai:'));
    await waitFor(tester, ai, 'step 3: the added text has the AI mark');
    expect(ai, findsOneWidget);
    await tester.runAsync(() async {
      final n = (await repo.loadNote(id))!;
      final run = originRuns(n.documentText, n.documentSpans).single;
      final marked = n.documentText.substring(run.start, run.end);
      expect(marked, contains('keeps its direction'), reason: 'step 3: the mark is on the answer');
      expect(marked, isNot(contains(_own)), reason: 'step 3: and not on what the person wrote');
      expect(n.documentText, startsWith(_own));
    });

    // 4. Make the messy definition readable: the text stands where the ink is, and the ink is neither copied nor lost
    await tester.ensureVisible(find.text('Draw'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(lassoTooltip));
    await tester.pumpAndSettle();
    await lassoAround(tester, const Rect.fromLTRB(110, 260, 300, 370));
    // (with an AI the helpers come first over handwriting, and "Show as text" is under "More")
    await tapWhenThere(tester, find.byKey(const ValueKey('selection-more')), 'step 4: the lasso has More');
    await tester.pumpAndSettle();
    final show = find.byKey(const ValueKey('selection-showAsText'));
    await waitFor(tester, show, 'step 4: the lasso offers "Show as text"');
    await tester.tap(show);
    await waitFor(tester, find.byType(ShownInkText), 'step 4: the text is shown over the writing');
    expect(tester.widget<ShownInkText>(find.byType(ShownInkText)).text, _meant, reason: 'step 4: with the corrected reading');
    await tester.pump(const Duration(seconds: 2));
    final looked = await waitStored<NoteData>(tester, () async => (await repo.loadNote(id))!, (n) => n.inkLooks.values.any((l) => l.shown), 'step 4: the look is saved');
    expect(looked.strokes[0], hasLength(6), reason: 'step 4: the ink is kept');
    expect(looked.textBoxes.values.expand((b) => b), isEmpty, reason: 'step 4: no second copy');
    // (a tap shows the ink again, and "Show ink" switches back)
    await tester.tap(find.byTooltip(lassoTooltip)); // (the pen again)
    await tester.pumpAndSettle();
    await tester.tapAt(onPage(tester, const Offset(165, 310)), kind: PointerDeviceKind.touch);
    await waitFor(tester, find.byKey(const ValueKey('ink-look-show-ink')), 'step 4: a tap shows the ink');
    await tester.tap(find.byKey(const ValueKey('ink-look-show-ink')));
    await tester.pumpAndSettle();
    expect(find.byType(ShownInkText), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    await waitStored<NoteData>(tester, () async => (await repo.loadNote(id))!, (n) => n.inkLooks.values.every((l) => !l.shown) && n.strokes[0]!.length == 6, 'step 4: the ink is back');
    await closeEditor(tester);
  });
}
