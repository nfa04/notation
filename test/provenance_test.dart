import 'dart:convert';
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/ai/origin.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/cited_places_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/extensions/command_api.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/mcp/mcp_notes.dart';
import 'package:notes/mcp/mcp_protocol.dart';
import 'package:notation_content/models/rich_text.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

/// What extensions and MCP are told, read only, of readings, origins and cited places.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Database db;
  late NoteRepository repo;
  late String id, other;
  const made = 'Greece had many small city-states.';

  CommandApi api([String? open]) => CommandApi(repo, isOpen: (_) => false, noteId: open ?? id);
  Future<void> lock(String note) => db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [note]);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('provenance');
    db = await AppDatabase.open(path: '${dir.path}/notes.db');
    repo = NoteRepository(db);
    id = await repo.createNote(title: 'History');
    other = await repo.createNote(title: 'Lecture');
    final n = (await repo.loadNote(id))!;
    n.documentText = made;
    n.documentSpans = [TextSpanAttribute(start: 0, end: made.length, type: AttributeType.origin, value: 'r1')];
    await repo.saveNote(n);
    await repo.keepAi(NoteAiRow(noteId: id, kind: 'summary', content: made, createdAt: DateTime(2026), cites: [CitedPlace(other, page: 0)]));
    await repo.keepAi((await originRow(repo, id, 'r1', made, raw: made))!);
  });
  tearDown(() async {
    await db.close();
    await deleteTree(dir);
  });

  test('a corrected reading is marked, and a locked note gives none', () async {
    await repo.text.saveInkText(id, [const InkText(key: 'k', page: 0, text: 'Pythagoras', bounds: Rect.fromLTRB(10, 20, 100, 40), corrected: true, ids: 'a')], {'k'});
    expect(await api().inkReadings(), [{'page': 1, 'top': 20.0, 'left': 10.0, 'text': 'Pythagoras', 'corrected': true}]);
    expect(await api().inkReadings(page: 2), isEmpty);
    await lock(id);
    await expectLater(api().inkReadings(), throwsA(isA<ExtensionError>()));
    // (also when the person has unlocked it for themselves: the note an event is about need not be one they are looking at)
    repo.locks.unlocked.add(id);
    await expectLater(api().inkReadings(), throwsA(isA<ExtensionError>()));
  });

  test('origins name the sources that may be named', () async {
    final told = (await api().textOrigins(null)).single;
    expect((told['in'], told['page'], told['text'], told['from']), ('document', 1, made, 'answer'));
    expect(told['sources'], [{'n': 1, 'noteId': other, 'title': 'Lecture', 'page': 1}]);
    await lock(other);
    final hidden = (await api().textOrigins(null)).single;
    expect(hidden['sources'], [{'n': 1, 'named': false}]);
    expect(jsonEncode(hidden), isNot(contains('Lecture')));
    expect(jsonEncode(hidden), isNot(contains(other)));
  });

  test('cited places leave out what is kept with a locked note', () async {
    final told = await api().citedPlaces(other);
    expect(told, contains(equals({'kind': 'ai', 'keptWith': id, 'page': 1})));
    // (two cards of one page are two things)
    final cards = CardRepository(db);
    await cards.addAll(id, [const Flashcard('One?', '1'), const Flashcard('Two?', '2')]);
    for (final c in await cards.all()) {
      await repo.cited.put(CitedPlacesRepository.card, c.id, [CitedPlace(other, page: 2)]);
    }
    expect([for (final m in await api().citedPlaces(other)) if (m['kind'] == 'card') m], List.filled(2, {'kind': 'card', 'keptWith': id, 'page': 3}));
    await lock(id);
    expect(await api(other).citedPlaces(null), isEmpty);
    await expectLater(api(other).citedPlaces(id), throwsA(isA<ExtensionError>()));
    await expectLater(api(other).textOrigins(id), throwsA(isA<ExtensionError>()));
  });

  test('MCP tells the same, and nothing of a locked note', () async {
    final notes = McpNotes(repository: repo, tasks: TaskRepository(db));
    final protocol = McpProtocol(tools: () => notes.tools, canChange: () => false, allowDeletions: () => false);
    var next = 0;
    Future<(String, bool)> call(String name, String note) async {
      final r = await protocol.handle({'jsonrpc': '2.0', 'id': ++next, 'method': 'tools/call', 'params': {'name': name, 'arguments': {'note_id': note}}});
      final result = (r!.body['result'] as Map);
      return (((result['content'] as List).single as Map)['text'] as String, result['isError'] == true);
    }

    final (origins, failed) = await call('list_text_origins', id);
    expect(failed, isFalse, reason: origins);
    expect(origins, contains('Lecture'));
    await lock(id);
    for (final name in ['read_handwriting', 'list_text_origins', 'list_cited_places']) {
      final (said, refused) = await call(name, id);
      expect(refused, isTrue, reason: name);
      expect(said, contains('locked'));
    }
  });
}
