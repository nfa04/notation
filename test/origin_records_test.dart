import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/origin.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/devicesync/note_merge.dart';
import 'package:notes/editor/origin_spans.dart';
import 'package:notes/editor/text_box_editing.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notes/margin/margin_used.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/mcp/stored_note_api.dart';
import 'package:notation_content/models/rich_text.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

/// The records of where the assistant's text came from, in the database and in note files.
class _Vault implements PassphraseVault {
  final Map<String, String> kept = {};
  @override
  Future<String?> read(String id) async => kept[id];
  @override
  Future<void> write(String id, String s) async => kept[id] = s;
  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class _Device implements DeviceAuth {
  @override
  Future<bool> available() async => true;
  @override
  Future<bool> authenticate(String reason) async => true;
}

const made = 'Greece had many small city-states.';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Database db;
  late NoteRepository repo;
  late NoteFileService files;
  late Directory dir;
  late String id, other;

  Future<void> write(String note, {String? document, String? box}) async {
    final n = (await repo.loadNote(note))!;
    if (document != null) n.documentText = document;
    if (box != null) {
      n.textBoxes = {
        0: [TextBoxWidgetModel(id: 'b', position: const Offset(10, 10), initialText: box)],
      };
    }
    await repo.saveNote(n);
  }

  /// Puts [made] into [id] as something taken from note [from], and keeps its record.
  Future<OriginRecord> place(String from) async {
    final n = (await repo.loadNote(id))!;
    n.documentText = made;
    n.documentSpans = [TextSpanAttribute(start: 0, end: made.length, type: AttributeType.origin, value: 'r1')];
    await repo.saveNote(n);
    await repo.keepAi(NoteAiRow(noteId: id, kind: 'summary', content: made, createdAt: DateTime(2026), cites: [CitedPlace(from, page: 0)]));
    final row = (await originRow(repo, id, 'r1', made, raw: made, ask: 'Summarise'))!;
    await repo.keepAi(row);
    return OriginRecord.fromRow(row)!;
  }

  Future<List<NoteAiRow>> records(String note) => repo.ai.of(note, kind: NoteAiRow.originKind);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('origin');
    db = await AppDatabase.open(path: inMemoryDatabasePath);
    repo = NoteRepository(db);
    files = NoteFileService(repo, supportDirectory: () async => dir);
    id = await repo.createNote(title: 'History');
    other = await repo.createNote(title: 'Lecture');
    await write(other, box: 'Athens and Sparta were city states.');
  });

  tearDown(() async {
    await db.close();
    await deleteTree(dir);
  });

  test('the record names places and no titles, and nothing that was asked where another note was drawn on', () async {
    final record = await place(other);
    expect(record.sources.single.note, other);
    expect(record.ask, '');
    expect((await records(id)).single.content, isNot(contains('Lecture')));
    expect((await records(id)).single.content, isNot(contains('Athens')));
  });

  test('it is out of date when the cited place changes, and not when the made text does', () async {
    final record = await place(other);
    expect(await originStale(repo, id, record), isFalse);
    await write(id, document: '$made And more.');
    expect(await originStale(repo, id, record), isFalse);
    await write(other, box: 'Athens, Sparta and Corinth were city states.');
    expect(await originStale(repo, id, record), isTrue);
  });

  test('one pass over several records and sources of one note loads it once', () async {
    OriginRecord record(String r) => OriginRecord(id: r, at: DateTime(2026), sources: [OriginSource(1, other, page: 0, digest: 't:old'), OriginSource(2, other, page: 1, digest: 't:old'), OriginSource(3, other, digest: 't:old')]);
    final reader = OriginReader(repo);
    expect(await originStaleOf(reader, id, [record('a'), record('b'), record('c')]), {'a', 'b', 'c'});
    // (and a record whose sources all match reads each of them, from the same load)
    final kept = OriginRecord(id: 'd', at: DateTime(2026), sources: [for (var i = 0; i < 3; i++) OriginSource(i + 1, other, page: 0, digest: await placeDigest(repo, other, 0, '', reader: reader))]);
    expect(await originStaleOf(reader, id, [kept]), isEmpty);
    expect(reader.loads, 1);
    await reader.dispose();
  });

  test('the open note is taken from memory and says what the saved one says', () async {
    await write(other, box: 'Athens was a city state.');
    final saved = await placeDigest(repo, other, 0, '');
    final held = (await repo.loadNote(other))!;
    final reader = OriginReader(repo, open: (note) => note == other ? held : null);
    expect(await placeDigest(repo, other, 0, '', reader: reader), saved);
    expect(reader.loads, 0);
    await reader.dispose();
  });

  test('span and record go through a note file', () async {
    await place(other);
    final bytes = (await files.exportBytes(id))!;
    final copy = (await files.importBytes(bytes, id: 'copy')).noteId;
    expect(originRuns((await repo.loadNote(copy))!.documentText, (await repo.loadNote(copy))!.documentSpans).single.id, 'r1');
    expect(await records(copy), hasLength(1));
  });

  test('a record alone is a change of the note file, so device sync carries it', () async {
    final n = (await repo.loadNote(id))!;
    n.documentText = made;
    await repo.saveNote(n);
    final before = (await files.exportBytes(id))!;
    await repo.keepAi(NoteAiRow(noteId: id, kind: NoteAiRow.originKind, key: 'r1', content: OriginRecord(id: 'r1', at: DateTime(2026)).content, createdAt: DateTime(2026)));
    expect(sameNoteContent(before, (await files.exportBytes(id))!), isFalse);
  });

  test('edits of one marked text box made on two devices are merged, the span still on it', () async {
    final n = (await repo.loadNote(id))!;
    final box = TextBoxWidgetModel(id: 'b', position: const Offset(10, 10), initialText: made);
    box.attributes.add(TextSpanAttribute(start: 0, end: made.length, type: AttributeType.origin, value: 'r1'));
    n.textBoxes = {0: [box]};
    await repo.saveNote(n);
    final base = (await files.exportBytes(id))!;
    Future<Uint8List> changed(String value) async {
      await files.restoreInto(id, base);
      final edit = (await repo.loadNote(id))!;
      edit.textBoxes[0]!.single.controller.text = value;
      await repo.saveNote(edit);
      return (await files.exportBytes(id))!;
    }

    final local = await changed('Mine first. $made');
    final theirs = await changed('Greece had very many small city-states.');
    final merged = decodeNoteFile(NoteMerge.merge(base: NoteMerge.slim(base)!, local: local, theirs: theirs)!.bytes).note;
    final both = merged.textBoxes[0]!.single;
    final run = originRuns(both.text, both.attributes).single;
    expect(both.text.substring(run.start, run.end), 'Greece had very many small city-states.');
  });

  test('an app that does not know a kind of span keeps the text', () async {
    await write(id, box: made);
    await db.update('text_boxes', {'spans': jsonEncode([{'start': 0, 'end': 6, 'type': 'somethingNewer', 'value': 'x'}])}, where: 'note_id = ?', whereArgs: [id]);
    final box = (await repo.loadNote(id))!.textBoxes[0]!.single;
    expect((box.text, box.attributes.length), (made, 0));
  });

  test('locking a source takes what the record kept of it, and no export names it', () async {
    await place(other);
    final locks = NoteLockService(repo, files, deviceAuth: _Device(), vault: _Vault(), iterations: 1000, onSealed: (_) async {});
    await locks.lockEncrypted(other, 'correct horse');
    final record = OriginRecord.fromRow((await records(id)).single)!;
    expect((record.sources.single.page, record.sources.single.quote, record.sources.single.digest), (null, '', ''));
    expect((await originNames(repo)).containsKey(other), isFalse);
    expect(originSourceName(record.sources.single, id, await originNames(repo)), isNot(contains('Lecture')));
    await repo.settings.set(originFootnotesSetting, '1');
    expect((await originFootnotes(repo, id))!['r1'], isNot(contains('Lecture')));
  });

  test('footnotes are only made when asked for, and do not name a note somebody else shared', () async {
    await place(other);
    expect(await originFootnotes(repo, id), isNull);
    await repo.settings.set(originFootnotesSetting, '1');
    expect((await originFootnotes(repo, id))!['r1'], contains('Lecture'));
    await repo.settings.set('shared_with_me', jsonEncode({other: {}}));
    expect((await originFootnotes(repo, id))!['r1'], isNot(contains('Lecture')));
  });

  test('"Used in" at the source says the text was added to a note, while it is there', () async {
    await place(other);
    expect((await usedInOf(repo, other)).map((u) => u.what), contains('Added to a note'));
    final n = (await repo.loadNote(id))!;
    n.documentSpans = [];
    await repo.saveNote(n);
    expect((await usedInOf(repo, other)).map((u) => u.what), isNot(contains('Added to a note')));
  });

  test('what another program writes through MCP is marked', () async {
    final api = StoredNoteApi(repo, id);
    await api.insertText(made);
    await api.addTextBox('A box with a whole sentence in it.');
    final n = (await repo.loadNote(id))!;
    expect(originRuns(n.documentText, n.documentSpans), hasLength(1));
    expect(hasOrigin(n.textBoxes[0]!.single.attributes), isTrue);
    expect(await records(id), isNotEmpty);
  });
}
