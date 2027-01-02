import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/bookmark_repository.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/editor/text_box_editing.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/mcp/stored_note_api.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// A library in which the note is changed by something else (a sync) between the reading of it and the writing.
class _Meddled extends NoteRepository {
  int times = 0;
  _Meddled(super.db);

  @override
  Future<NoteData?> loadNote(String id) async {
    final read = await super.loadNote(id);
    if (times > 0) {
      times--;
      await Future<void>.delayed(const Duration(milliseconds: 3));
      final other = (await super.loadNote(id))!;
      other.documentText = '${other.documentText}\n\nfrom the tablet $times';
      await super.saveNote(other);
      await Future<void>.delayed(const Duration(milliseconds: 3));
    }
    return read;
  }
}

/// The calls an agent makes on a note that is not open, straight on [StoredNoteApi]: what is refused, what is checked in the arguments,
/// and that a refused call changes nothing. (mcp_more_tools_test reaches the same class through the tool names.)
void main() {
  setUpAll(AppDatabase.initFfi);

  late Database db;
  late NoteRepository repo;
  late StoredNoteApi api;
  late String id;

  setUp(() async {
    db = await AppDatabase.open(path: inMemoryDatabasePath);
    repo = NoteRepository(db);
    id = await repo.createNote(title: 'Test');
    api = StoredNoteApi(repo, id, cards: CardRepository(db), bookmarks: BookmarkRepository(db));
  });

  tearDown(() => db.close());

  Future<void> refused(Future<Object?> Function() call, [Pattern? message]) async {
    await expectLater(call(), throwsA(isA<ExtensionError>().having((e) => e.toString(), 'message', message == null ? anything : contains(message))));
  }

  group('a note that is not there', () {
    test('every call says so instead of failing in some other way', () async {
      final gone = StoredNoteApi(repo, 'no-such-note');
      await refused(() => gone.insertText('x'), 'no such note');
      await refused(() => gone.setDocument('x'), 'no such note');
      await refused(() => gone.pages(), 'no such note');
      await refused(() => gone.textBoxes(), 'no such note');
      await refused(() => gone.addTextBox('x'), 'no such note');
      await refused(() => gone.replaceText('a', 'b'), 'no such note');
    });
  });

  group('a note that changes meanwhile', () {
    test('what came in between is kept, and the change is made on top of it', () async {
      final meddled = _Meddled(db)..times = 1;
      final agent = StoredNoteApi(meddled, id);
      await agent.insertText('by the agent');
      final text = (await repo.loadNote(id))!.documentText;
      expect(text, contains('from the tablet 0'));
      expect(text, contains('by the agent'));

      meddled.times = 1;
      await agent.replaceText('by the agent', 'by the assistant');
      final after = (await repo.loadNote(id))!.documentText;
      expect(after, contains('by the assistant'));
      expect('from the tablet'.allMatches(after), hasLength(2));
    });

    test('a note that keeps changing is left alone, and the agent is told', () async {
      final agent = StoredNoteApi(_Meddled(db)..times = 5, id);
      await refused(() => agent.insertText('by the agent'), 'changed');
      expect((await repo.loadNote(id))!.documentText, isNot(contains('by the agent')));
    });
  });

  group('the written document', () {
    test('text is added with a blank line between, and none at the start', () async {
      await api.insertText('First');
      await api.insertText('Second');
      expect((await repo.loadNote(id))!.documentText, 'First\n\nSecond');
    });

    test('a document that already ends in a line break is not given more than a blank line', () async {
      await api.setDocument('One\n');
      await api.insertText('Two');
      expect((await repo.loadNote(id))!.documentText, 'One\n\nTwo');
      await api.setDocument('One\n\n');
      await api.insertText('Two');
      expect((await repo.loadNote(id))!.documentText, 'One\n\nTwo');
    });

    test('replace counts what it changed, only the first unless asked for all', () async {
      await api.setDocument('cat cat cat');
      expect(await api.replaceText('cat', 'dog'), 1);
      expect((await repo.loadNote(id))!.documentText, 'dog cat cat');
      expect(await api.replaceText('cat', 'dog', all: true), 2);
      expect((await repo.loadNote(id))!.documentText, 'dog dog dog');
    });

    test('replacing text that is not there, or an empty text, changes nothing', () async {
      await api.setDocument('hello');
      try {
        expect(await api.replaceText('zzz', 'y', all: true), 0);
      } on ExtensionError {
        // (refusing is as good as counting nothing)
      }
      expect((await repo.loadNote(id))!.documentText, 'hello');
    });

    test('a very long document is kept whole', () async {
      final big = List.filled(5000, 'a long line of words').join('\n');
      await api.setDocument(big);
      expect((await repo.loadNote(id))!.documentText, big);
      final shown = (await api.note())['text'] as String;
      expect(shown.length, lessThanOrEqualTo(20000 + 200), reason: 'what an agent reads is cut at a limit');
    });

    test('tracked changes: none is an error, and accepting leaves the new text', () async {
      await api.setDocument('Plain text.');
      await refused(() => api.resolveChanges(accept: true), 'no tracked changes');
      await api.setDocument('A {++new++}{--old--} word.');
      expect(await api.resolveChanges(accept: true), 2);
      final text = (await repo.loadNote(id))!.documentText;
      expect(text, contains('new'));
      expect(text, isNot(contains('old')));
      expect(text, isNot(contains('{++')));
    });

    test('flashcards are refused when the host gives nowhere to keep them', () async {
      await refused(() => StoredNoteApi(repo, id).addCards([{'front': 'a', 'back': 'b'}]), 'cannot be made');
      expect(await api.addCards([{'front': 'a', 'back': 'b'}, {'front': 'c', 'back': 'd'}]), 2);
    });

    test('flashcards missing front or back throw ExtensionError instead of TypeError', () async {
      final dynamic missingFront = <Map<String, dynamic>>[{'back': 'b'}].map((m) => m.cast<String, String>()).toList();
      final dynamic missingBack = <Map<String, dynamic>>[{'front': 'a'}].map((m) => m.cast<String, String>()).toList();
      await refused(() => api.addCards(missingFront as List<Map<String, String>>), 'front');
      await refused(() => api.addCards(missingBack as List<Map<String, String>>), 'back');
    });

    test('a PDF is not there in a note that is not one, and another note\'s PDF is not read', () async {
      await refused(() => api.readPdf(), 'no PDF');
      await refused(() => api.readPdf(id: 'other'), 'another note');
      await refused(() => api.searchPdf('x', id: 'other'), 'another note');
    });
  });

  group('pages', () {
    test('an empty notebook has one blank page; a written one has its document as the first and one blank after', () async {
      expect((await api.pages()).map((p) => p['kind']), ['notebook']);
      await api.setDocument('Some text');
      final pages = await api.pages();
      expect(pages.map((p) => p['kind']), ['written', 'notebook']);
      expect(pages.first['width'], isA<int>());
    });

    test('a page outside the note is refused with the number there are', () async {
      await refused(() => api.deletePage(0), 'no page 0');
      await refused(() => api.deletePage(99), 'the note has');
      await refused(() => api.movePage(1, 99), 'no page 99');
      await refused(() => api.movePage(-1, 1), 'no page -1');
      await refused(() => api.addPage(at: 99), 'no page 99');
    });

    test('the page that holds the written document cannot be deleted, moved or pushed aside', () async {
      await api.setDocument('Some text');
      await refused(() => api.deletePage(1), 'written document');
      await refused(() => api.movePage(1, 2), 'stays where it is');
      await refused(() => api.addPage(at: 1), 'written document');
    });

    test('text boxes follow their page when a page is added before them, moved or deleted', () async {
      final a = await api.addTextBox('on one', page: 1);
      expect(await api.addPage(at: 1), 1);
      var boxes = {for (final b in await api.textBoxes()) b['id']: b['page']};
      expect(boxes[a], 2);
      await api.movePage(2, 1);
      boxes = {for (final b in await api.textBoxes()) b['id']: b['page']};
      expect(boxes[a], 1);
      await api.deletePage(1);
      expect(await api.textBoxes(), isEmpty, reason: 'the box went with its page');
    });

    test('moving a page to where it is changes nothing', () async {
      await api.addTextBox('x', page: 1);
      await api.movePage(1, 1);
      expect((await api.textBoxes()).single['page'], 1);
    });
  });

  group('setting up the paper', () {
    test('nothing said, or something unknown, is refused and nothing is changed', () async {
      final before = (await repo.loadNote(id))!;
      await refused(() => api.setupPage({}), 'at least one');
      await refused(() => api.setupPage({'paper': 'a99'}), 'one of');
      await refused(() => api.setupPage({'orientation': 'sideways'}), 'portrait or landscape');
      await refused(() => api.setupPage({'background': 'plaid'}), 'one of');
      await refused(() => api.setupPage({'margins': 'wide'}), 'millimetres');
      await refused(() => api.setupPage({'margins': {'left': -1}}), '0 to 80');
      await refused(() => api.setupPage({'margins': {'left': 81}}), '0 to 80');
      await refused(() => api.setupPage({'margins': {'left': double.nan}}), '0 to 80');
      await refused(() => api.setupPage({'margins': {'middle': 5}}), '0 to 80');
      await refused(() => api.setupPage({'margins': {'left': '5'}}), '0 to 80');
      final after = (await repo.loadNote(id))!;
      expect(after.landscape, before.landscape);
      expect(after.marginLeft, before.marginLeft);
      expect(after.pageFormat.name, before.pageFormat.name);
    });

    test('a valid request sets what was asked and says what it did', () async {
      final said = await api.setupPage({'paper': ' A5 ', 'orientation': 'landscape', 'margins': {'left': 20, 'top': 0}});
      expect(said, contains('landscape'));
      expect(said, contains('margins'));
      final n = (await repo.loadNote(id))!;
      expect(n.pageFormat.name, 'a5');
      expect(n.landscape, isTrue);
      expect(n.marginLeft, greaterThan(0));
      expect(n.marginTop, 0);
    });
  });

  group('text boxes', () {
    test('a box is added, listed, moved without leaving the page and deleted', () async {
      final box = await api.addTextBox('hello', x: 10, y: 20, width: 100);
      final listed = (await api.textBoxes()).single;
      expect(listed['id'], box);
      expect(listed['x'], 10);
      expect(listed['width'], 100);
      await api.moveTextBox(box, x: -50, y: -5);
      final moved = (await api.textBoxes()).single;
      expect(moved['x'], 0, reason: 'a box cannot be put off the page');
      expect(moved['y'], 0);
      await api.deleteTextBox(box);
      expect(await api.textBoxes(), isEmpty);
    });

    test('text for the start of the note goes into the topmost box when there is no written text', () async {
      await api.addTextBox('below', x: 10, y: 400);
      await api.addTextBox('first', x: 10, y: 20);
      await api.insertTextAt('on top', atStart: true);
      expect({for (final b in (await repo.loadNote(id))!.textBoxes[0]!) b.controller.text}, {'below', 'on top\nfirst'});
    });

    test('text for the end goes under what stands on the page, not over it as a written document', () async {
      await api.addTextBox('first', x: 10, y: 20);
      await api.addTextBox('- last', x: 10, y: 400);
      await api.insertText('- new');
      final note = (await repo.loadNote(id))!;
      expect(note.documentText, isEmpty);
      expect({for (final b in note.textBoxes[0]!) b.controller.text}, {'first', '- last\n- new'});
    });

    test('a long text is cut in the list, not in the note', () async {
      await api.addTextBox('w' * 500);
      expect((await api.textBoxes()).single['text'], hasLength(203));
    });

    test('an id that is not there is refused with a way to find the right one', () async {
      await refused(() => api.moveTextBox('nope'), 'textBoxes.list');
      await refused(() => api.deleteTextBox('nope'), 'textBoxes.list');
      await refused(() => api.moveImage('nope'), 'images.list');
      await refused(() => api.deleteImage('nope'), 'images.list');
    });

    test('a page that does not exist is refused before the box is made', () async {
      await refused(() => api.addTextBox('x', page: 50), 'no page 50');
      expect(await api.textBoxes(), isEmpty);
    });
  });

  group('drawing', () {
    test('nothing to draw is nothing drawn', () async {
      expect(await api.drawStrokes([]), 0);
    });
  });

  test('the title can be changed, an empty one is allowed to be refused or kept, but never loses the note', () async {
    await api.setTitle('New name');
    expect((await repo.noteInfo(id))!.title, 'New name');
    try {
      await api.setTitle('');
    } catch (_) {}
    expect(await repo.loadNote(id), isNotNull);
  });
}
