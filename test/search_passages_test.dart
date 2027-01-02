import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/note_ai.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/ai/notes_agent_api.dart';
import 'package:notes/ai/search_passages.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/editor/text_box_editing.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'note_sorting_test.dart' show FakeEmbedder;

void main() {
  setUpAll(AppDatabase.initFfi);
  late NoteRepository repo;
  setUp(() async {
    repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    await repo.database.delete('notes');
  });

  InkText ink(int i, String text, {int page = 0}) => InkText(key: 'k$page-$i', page: page, text: text, bounds: Rect.fromLTWH(20, 40.0 * i, 300, 30));

  test('the handwriting of a page is one passage in reading order, a long page is cut between two lines', () async {
    final id = await repo.createNote(title: 'Lecture');
    await repo.text.saveInkText(id, [ink(2, 'closes the loop'), ink(1, 'The controller'), ink(3, 'and settles.')], {'k0-1', 'k0-2', 'k0-3'});
    final chunks = await passagesForSearch(repo, id);
    expect(chunks.map((c) => c.text), ['Lecture', '✎ The controller\n✎ closes the loop\n✎ and settles.']);
    // (what summaries and facts are kept by still has each block for itself)
    expect(await chunksOfNote(repo, id), hasLength(4));

    final long = await repo.createNote(title: 'Long');
    await repo.text.saveInkText(long, [for (var i = 0; i < 40; i++) ink(i, 'line $i ${'word ' * 6}')], {for (var i = 0; i < 40; i++) 'k0-$i'});
    final parts = (await passagesForSearch(repo, long)).skip(1).toList();
    expect(parts.length, greaterThan(1));
    expect(parts.every((c) => c.text.length <= 720 && c.text.startsWith('✎ line')), isTrue);
  });

  test('many notes are read the same way as one: after a new start nothing counts as not read', () async {
    final id = await repo.createNote(title: 'Mixed');
    final n = (await repo.loadNote(id))!;
    n.textBoxes[0] = [for (final t in ['One.', 'Two.']) TextBoxWidgetModel(id: t, position: const Offset(10, 10), initialText: t)];
    await repo.saveNote(n);
    await repo.text.saveInkText(id, [ink(3, 'third'), ink(1, 'first'), ink(2, 'second'), ink(0, 'next page', page: 1)], {'k0-1', 'k0-2', 'k0-3', 'k1-0'});
    await repo.database.update('notes', {'pdf_name': 'a_b.pdf', 'pdf_path': '/nowhere.pdf', 'pdf_page_count': 3, 'native_pages': '[2]', 'document_text': 'After the PDF.'}, where: 'id = ?', whereArgs: [id]);
    for (var i = 0; i < 12; i++) {
      await repo.createNote(title: 'Other $i');
    }
    final embedder = FakeEmbedder();
    NoteKnowledge start() => NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    expect(await start().indexInBackground(batch: 100, pdf: false), 0);
    final read = embedder.calls;
    expect((await start().retrieve('What comes after the PDF?')).byWords, 0);
    expect(embedder.calls, read + 1);
  });

  test('the text of a note does not change for what is kept by its hash', () async {
    final id = await repo.createNote(title: 'Biology');
    final n = (await repo.loadNote(id))!;
    n.textBoxes[0] = [for (final t in ['One.', 'Two.']) TextBoxWidgetModel(id: t, position: const Offset(10, 10), initialText: t)];
    await repo.saveNote(n);
    expect((await chunksOfNote(repo, id)).map((c) => c.text), ['Biology', 'One.', 'Two.']);
    expect(await NoteAi(repo, AiService(providers: const [])).currentHash(id), NoteSorter.hashOf('Biology\nOne.\nTwo.'));
    expect((await passagesForSearch(repo, id)).map((c) => c.text), ['Biology', 'One.\nTwo.']);
  });

  test('a text written after a PDF is on its own page, for the search and for reading, and the name of the PDF is found', () async {
    final id = await repo.createNote(title: 'Paper');
    await repo.database.update('notes', {'pdf_name': 'attention_is_all.pdf', 'pdf_path': '/nowhere.pdf', 'pdf_page_count': 4, 'native_pages': '[3]', 'document_text': 'My summary: transformers.'}, where: 'id = ?', whereArgs: [id]);
    expect((await passagesForSearch(repo, id)).last.page, 3);
    final knowledge = NoteKnowledge(repo, const NoEmbedder(), NoteSorter(repo, const NoEmbedder(), ready: () => false), ready: () => false);
    final found = await knowledge.retrieve('transformers summary', relevant: true);
    expect((found.passages.single.page, found.passages.single.label), (3, 'Page 4'));
    // (many notes are read another way: the page is the same)
    for (var i = 0; i < 12; i++) {
      await repo.createNote(title: 'Other $i');
    }
    knowledge.forgetIndex();
    expect((await knowledge.retrieve('transformers summary', relevant: true)).passages.single.page, 3);
    expect((await knowledge.retrieve('attention all', relevant: true)).notes.first.id, id);
    final api = NotesAgentApi(repo, isOpen: (_) => false);
    expect('${(await api.readNote(id, page: 4))['text']}', contains('transformers'));
  });

  test('the sentence model reads the title and the heading with a passage; a new title is read again, a changed line is not the whole note', () async {
    expect(
      textsToEmbed([(page: null, said: false, text: 'Physics'), (page: 0, said: false, text: '# Waves\nintro'), (page: 0, said: false, text: 'They add up.'), (page: 1, said: false, text: 'They bend.'), (page: null, said: true, text: 'he said')]),
      ['Physics', 'Physics\n# Waves\nintro', 'Physics > Waves\nThey add up.', 'Physics\nThey bend.', 'Physics\nhe said'],
    );
    final id = await repo.createNote(title: 'Physics');
    final n = (await repo.loadNote(id))!;
    n.textBoxes[0] = [TextBoxWidgetModel(id: 'a', position: const Offset(10, 10), initialText: 'They add up.')];
    n.textBoxes[1] = [TextBoxWidgetModel(id: 'b', position: const Offset(10, 10), initialText: 'They bend.')];
    await repo.saveNote(n);
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    await knowledge.indexInBackground(pdf: false);
    expect(embedder.calls, 3);
    n.textBoxes[1]!.single.controller.text = 'They break.';
    await repo.saveNote(n);
    await knowledge.indexInBackground(pdf: false);
    expect(embedder.calls, 4);
    n.title = 'Optics';
    await repo.saveNote(n);
    await knowledge.indexInBackground(pdf: false);
    expect(embedder.calls, 7);
  });
}
