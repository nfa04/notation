// Pages moved on one device while the note is changed on another: after they sync, the ink and what is studied from the pages are on
// the same page on both, whether the two were merged or one replaced the other.
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/page_move_repository.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/devicesync/sync_session.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:flutter/painting.dart';

import 'devicesync/harness.dart';
import 'support/temp_dir.dart';

DrawingStroke _line() => DrawingStroke(color: const Color(0xFF000000), width: 2, points: const [Offset(0, 0), Offset(10, 10)]);

void main() {
  setUpAll(AppDatabase.initFfi);
  late Directory root;
  late Device a, b;
  final secret = SyncSecret.create(Random(3));
  late String room;

  setUp(() async {
    room = (await secret.roomKeys()).room;
    root = await Directory.systemTemp.createTemp('move_merge');
    a = await Device.create('a', root);
    b = await Device.create('b', root);
  });
  tearDown(() async {
    await a.db.close();
    await b.db.close();
    await deleteTree(root);
  });

  Future<void> meet(Device x, Device y, {bool pairing = false}) async {
    final (c1, c2) = await pipe();
    final sx = x.session(c1, secret, room, offer: pairing ? PairingOffer((n, code) async => true) : null);
    final sy = y.session(c2, secret, room,
        join: pairing
            ? PairingJoin((code) async => true, (id, name) async {
                y.profile
                  ..id = id
                  ..name = name;
              })
            : null);
    final r = await Future.wait([sx.run(), sy.run()]);
    expect(r.every((o) => o.ok), isTrue, reason: '${r[0].problem} ${r[1].problem}');
  }

  /// The page of the ink written on the second page at the start, and the page of the evidence about it.
  Future<(int, int?)> where(Device d, String note, String ink) async {
    final n = (await d.repo.loadNote(note))!;
    final page = n.strokes.entries.singleWhere((e) => e.value.any((s) => s.id == ink)).key;
    return (page, (await MasteryRepository(d.db).all()).where((e) => e.noteId == note).single.page);
  }

  for (final merged in [true, false]) {
    for (final aFirst in [true, false]) {
      test('a page put in front on A, the note written on B: ${merged ? 'merged' : 'one replaces the other'}, ${aFirst ? 'A' : 'B'} meets first', () async {
        final note = await a.repo.createNote(title: 'n');
        final start = (await a.repo.loadNote(note))!;
        final ink = _line();
        start.strokes[0] = [_line()];
        start.strokes[1] = [ink];
        await a.repo.saveNote(start);
        await MasteryRepository(a.db).add(MasteryEntry.now(note, 1, page: 1));
        await meet(a, b, pairing: true);
        await meet(a, b);
        expect(await where(b, note, ink.id), (1, 1));
        if (!merged) {
          // (marks without a base, as an older version of the app left them: nothing to merge from, so the newer note replaces the
          // older one whole, which is kept as a copy)
          for (final d in [a, b]) {
            expect(await d.db.update('sync_marks', {'base': null}, where: "kind = 'note'"), greaterThan(0));
            await d.db.update('sync_digest', {'base': null});
          }
        }

        await Future<void>.delayed(const Duration(milliseconds: 5));
        await PageMoveStore(a.db).record(note, 2, (i) => i + 1);
        final moved = (await a.repo.loadNote(note))!;
        moved.strokes
          ..clear()
          ..addAll({1: start.strokes[0]!, 2: start.strokes[1]!});
        await a.repo.saveNote(moved);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        final written = (await b.repo.loadNote(note))!;
        written.strokes[0] = [...written.strokes[0]!, _line()];
        await b.repo.saveNote(written);

        for (var i = 0; i < 3; i++) {
          await meet(aFirst ? a : b, aFirst ? b : a);
        }
        // (merged: A's pages stay; replaced: B's, the newer, and the move is taken back)
        final expected = merged ? (2, 2) : (1, 1);
        for (final d in [a, b]) {
          expect((await d.db.query('notes', where: 'deleted_at IS NULL')).length, merged ? 1 : 2, reason: 'a copy is kept only of what was replaced');
          final moves = await d.db.query('page_moves');
          expect(moves.where((r) => (r['data'] as String).startsWith('{"x"')).length, merged ? 0 : 1);
          if (!merged) {
            // (B's pages: its second line on the first page, and no page in front)
            final n = (await d.repo.loadNote(note))!;
            expect(n.strokes[0], hasLength(2));
          }
          expect(await where(d, note, ink.id), expected);
        }
      });
    }
  }
}
