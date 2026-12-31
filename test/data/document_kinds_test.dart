import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/core/deck_keys.dart';
import 'package:notes/core/field_merge.dart';
import 'package:notes/core/setting_registry.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/hidden_text.dart';
import 'package:notes/data/locked_outgoing.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/picture_refs.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Every kind of document says what it holds of notes, and what a lock does goes by what it says.
void main() {
  setUpAll(AppDatabase.initFfi);

  // A new kind is added here too, with a look at what a lock has to do with it.
  const expected = {
    'study_plan:': 'Embeds', 'course:': 'HoldsNothing', 'planpart:': 'HoldsNothing', 'handin:': 'HoldsNothing', 'course_ai:': 'HoldsNothing',
    'course_colors:': 'HoldsNothing', 'quote_source:': 'HoldsNothing', 'quote_headings:': 'KeyedByNote', 'quote_text:': 'KeyedByNote',
    'mock_exam:': 'Embeds', 'focus:': 'HoldsNothing', 'timetable:': 'HoldsNothing', 'timetable_alarm:': 'HoldsNothing', 'deckpub:': 'HoldsNothing',
    'deckshare:': 'KeyedByNote', 'deckin:': 'HoldsNothing', 'courseshare:': 'HoldsNothing', 'automation:': 'HoldsNothing', 'brush:': 'HoldsNothing',
    'view:': 'HoldsNothing', 'cite:': 'HoldsNothing', 'citation_style': 'HoldsNothing', 'assistant_chat:': 'SealedOnDevice',
    'hidden_chat:': 'SealedOnDevice', 'hidden_study:': 'SealedOnDevice',
  };

  test('every kind of document says what it holds', () {
    expect({for (final k in documentKinds) k.prefix: k.holds.runtimeType.toString()}, expected);
  });

  test('what is synced under a prefix is a document, but for two groups of preferences', () {
    final plain = {
      for (final k in settingKeys)
        if (k.prefix && k.synced && !documentKinds.any((d) => d.prefix == k.name)) k.name,
    };
    expect(plain, {'a11y_', 'stylus_'});
  });

  test('HiddenText keeps what is declared as sealed, and the sweep of files reads every document', () {
    expect({for (final k in documentKinds) if (k.holds is SealedOnDevice) k.prefix}, {HiddenText.chatPrefix, HiddenText.messagePrefix, HiddenText.studyPrefix});
    // (a kind that names files is covered because every value is read)
    expect(File('lib/data/file_gc.dart').readAsStringSync(), contains("('settings', 'value')"));
  });

  group('a locked note', () {
    late Database db;
    late String locked;

    setUp(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      locked = await NoteRepository(db).createNote();
      await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [locked]);
    });

    tearDown(() => db.close());

    test('takes every document keyed by it out of what is sent', () async {
      final out = await LockedOutgoing.of(db);
      final keys = {
        'quote_headings:': 'quote_headings:$locked',
        'quote_text:': 'quote_text:$locked/m1',
        'deckshare:': 'deckshare:${deckBundleId(locked)}',
      };
      expect(keys.keys.toSet(), {for (final k in documentKinds) if (k.holds is KeyedByNote) k.prefix});
      for (final key in keys.values) {
        expect(await out.setting(key, '"words"'), isNull, reason: key);
      }
      expect(await out.setting('quote_text:other/m1', '"words"'), '"words"');
    });

    test('is taken out of the documents that hold parts of it, and what comes without it does not remove it', () async {
      final out = await LockedOutgoing.of(db);
      final values = {
        Embedded.exam: (prefix: 'mock_exam:', value: {'id': 'e', 'cards': <String>['c'], 'q': {'c': {'src': locked, 'f': 'SECRET', 'b': 'SECRET'}}, 'answers': {'c': 'SECRET'}}),
        Embedded.plan: (
          prefix: 'study_plan:',
          value: {
            'id': 'p',
            'units': [{'id': 'u', 'note': locked, 'title': 'SECRET'}],
            'material': {'u': {'points': ['SECRET']}},
          }
        ),
      };
      expect(values.keys.toSet(), Embedded.values.toSet());
      for (final v in values.values) {
        final key = '${v.prefix}x', here = jsonEncode(v.value);
        final sent = (await out.setting(key, here))!;
        expect(sent, isNot(contains('SECRET')), reason: key);
        expect(await out.keepLocal(key, sent, here), contains('SECRET'), reason: key);
      }
    });

    test('takes the clocks of what it strips out too, and brings both back', () async {
      final out = await LockedOutgoing.of(db);
      final shape = documentKindFor('mock_exam:x')!.shape!;
      final was = jsonEncode({'id': 'e', 'q': {'c': {'src': locked, 'f': 'SECRET', 'b': 'SECRET'}}, 'answers': <String, String>{}});
      final here = stampDocument(shape, was, 100, jsonEncode({'id': 'e', 'q': {'c': {'src': locked, 'f': 'SECRET', 'b': 'SECRET'}}, 'answers': {'c': 'SECRET'}}), 200);
      final sent = (await out.setting('mock_exam:x', here))!;
      expect(sent, isNot(contains('SECRET')));
      expect(sent, isNot(contains('answers/c')));
      expect(hasClocks(sent), isTrue);
      final back = await out.keepLocal('mock_exam:x', sent, here);
      expect(jsonDecode(back), jsonDecode(here));
    });

    test('the pictures a document names are not cleaned away', () async {
      expect({for (final k in documentKinds) if (k.namesPictures) k.prefix}, {'mock_exam:'});
      await db.insert('settings', {'key': 'mock_exam:x', 'value': jsonEncode({'pics': {'c': 'picture-1'}})});
      expect(await referencedPictures(db), contains('picture-1'));
    });
  });
}
