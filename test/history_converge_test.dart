// Two and three devices that work on one note, meet in any order, and must end up with one story: the same content and heads, every saved
// version and tag everywhere, nothing that was at the end of a line lost, and then nothing left to send.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/core/hlc.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/history/note_history.dart';

import 'support/history_fixture.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late List<Bench> devices;
  late String id;

  Future<void> make(int count) async {
    devices = [for (var i = 0; i < count; i++) await Bench.open()];
    id = await devices.first.notes.createNote(title: 'Plan');
    for (final d in devices.skip(1)) {
      await d.db.insert('notes', (await devices.first.db.query('notes', where: 'id = ?', whereArgs: [id])).single);
    }
  }

  tearDown(() async {
    for (final d in devices) {
      await d.close();
    }
  });

  String name(Bench d) => 'D${devices.indexOf(d)}';

  Future<int> send(Bench from, Bench to) async {
    final state = HistoryState.fromJson((await from.history.historyState(id))!.toJson());
    final wanted = await to.history.wantedCommits(id, state);
    for (final c in wanted) {
      await to.history.takeCommit(id, (await from.history.packCommit(id, c))!);
    }
    await to.history.takeRefs(id, state, from: name(from));
    return wanted.length;
  }

  Future<void> keepAsItIs(Bench d) async {
    if ((await d.history.list(id)).isNotEmpty) await d.history.snapshot(id);
  }

  /// A meeting: the note goes [from] one side to the other (or nowhere), then the histories.
  Future<int> meet(Bench x, Bench y, {Bench? from}) async {
    await keepAsItIs(x);
    await keepAsItIs(y);
    // (as a sync does: kept as it was, then replaced, and no version of the arrived note by itself)
    if (from != null) await (from == x ? y : x).notes.saveNote(await from.load(id));
    return await send(x, y) + await send(y, x);
  }

  Future<void> draw(Bench d, String stroke, double at) => d.commit(id, (n) => n.strokes = {0: [...?n.strokes[0], line(stroke, at)]});

  Future<String?> headOf(Bench d, String branch) async => (await d.history.head(id, branch))?.commit;

  Future<Map<String, String?>> heads(Bench d) async => {for (final b in await d.history.branches(id)) b.name: await headOf(d, b.name)};

  test('the same content reached on two devices becomes one version that both make alike', () async {
    await make(2);
    final [a, b] = devices;
    await draw(a, 'base', 10);
    await meet(a, b, from: a);
    await draw(a, 'x', 40);
    await draw(b, 'x', 40);
    await meet(a, b);
    await meet(a, b);
    expect(await headOf(a, 'main'), await headOf(b, 'main'));
    expect((await a.history.branches(id)).map((x) => x.name), ['main']);
    expect((await b.history.head(id, 'main'))!.parents, hasLength(2));
    expect(await meet(a, b), 0);
    await a.checkGraph(id);
    await b.checkGraph(id);
  });

  test('a version named on two devices in the same millisecond ends with one name', () async {
    await make(2);
    final [a, b] = devices;
    await draw(a, 'base', 10);
    await meet(a, b, from: a);
    final wall = Hlc.wall;
    final at = wall();
    Hlc.wall = () => at;
    try {
      await a.history.keep((await a.history.head(id, 'main'))!, 'one');
      await b.history.keep((await b.history.head(id, 'main'))!, 'two');
    } finally {
      Hlc.wall = wall;
    }
    await meet(a, b);
    await meet(b, a);
    expect([for (final d in devices) (await d.history.head(id, 'main'))!.label], ['two', 'two']);
  });

  test('the branch the note is on travels with it', () async {
    await make(2);
    final [a, b] = devices;
    await draw(a, 'base', 10);
    await meet(a, b, from: a);
    await a.history.createBranch(id, 'idea');
    await draw(a, 'i', 40);
    final main = await headOf(b, 'main');
    await meet(a, b, from: a);
    expect(await b.history.activeBranch(id), 'idea');
    expect(await headOf(b, 'idea'), await headOf(a, 'idea'));
    expect(await headOf(b, 'main'), main, reason: 'the line left behind did not move');
  });

  test('refs that cannot all be written are not written at all', () async {
    await make(2);
    final [a, b] = devices;
    await draw(a, 'base', 10);
    await meet(a, b, from: a);
    await a.history.createBranch(id, 'idea');
    await draw(a, 'i', 40);
    await a.history.addTag((await a.history.head(id, 'idea'))!, 'tag');
    await b.db.execute("CREATE TRIGGER no_refs BEFORE INSERT ON note_refs BEGIN SELECT RAISE(ABORT, 'full'); END");
    final before = await heads(b);
    await expectLater(meet(a, b), throwsA(anything));
    expect(await heads(b), before);
    await b.db.execute('DROP TRIGGER no_refs');
    await meet(a, b);
    expect((await heads(b)).keys, contains('idea'));
    await b.checkGraph(id);
  });

  test('a version made with a file missing is still marked as that where it arrives', () async {
    await make(2);
    final [a, b] = devices;
    final v = await a.commit(id, (n) {
      n.pdfName = 'a.pdf';
      n.pdfPath = '${a.support}/not-there.pdf';
      n.pdfPageCount = 1;
    });
    expect(v.complete, isFalse);
    await send(a, b);
    expect((await b.history.list(id)).single.complete, isFalse);
  });

  for (var seed = 0; seed < 12; seed++) {
    test('whatever is done and however they meet, the devices end with one story (seed $seed)', () async {
      final random = Random(seed);
      await make(2 + seed % 2);
      await draw(devices.first, 'base', 10);
      for (final d in devices.skip(1)) {
        await meet(devices.first, d, from: devices.first);
      }
      var made = 0;
      final log = <String>[];
      Future<void> step() async {
        final d = devices[random.nextInt(devices.length)];
        final n = made++;
        switch (random.nextInt(7)) {
          case 0 || 1:
            log.add('${name(d)} draws s$n');
            await draw(d, 's$n', 20.0 + n * 7);
          case 2:
            final v = await d.history.head(id, await d.history.activeBranch(id));
            if (v == null) return;
            log.add('${name(d)} saves and tags $n');
            await d.history.keep(v, 'saved $n');
            await d.history.addTag(v, 'tag $n');
          case 3:
            log.add('${name(d)} branches b$n');
            await d.history.createBranch(id, 'b$n');
          case 4:
            final all = await d.history.branches(id);
            final to = all[random.nextInt(all.length)].name;
            log.add('${name(d)} switches to $to');
            final head = await d.history.switchTo(id, to);
            if (head != null) await d.becomes(head);
          default:
            final other = devices.where((x) => x != d).toList()[random.nextInt(devices.length - 1)];
            final from = [d, other, null][random.nextInt(3)];
            log.add('${name(d)} meets ${name(other)}, note from ${from == null ? 'neither' : name(from)}');
            await meet(d, other, from: from);
        }
      }

      for (var i = 0; i < 30; i++) {
        await step();
      }
      final why = 'seed $seed:\n${log.join('\n')}';

      // one of them makes a branch for the note, and then they meet until there is nothing left to say
      final first = devices.first;
      await first.history.createBranch(id, 'final');
      await draw(first, 'last', 999);
      var moved = 1;
      for (var round = 0; round < 6 && moved > 0; round++) {
        moved = 0;
        for (final d in devices.skip(1)) {
          moved += await meet(first, d, from: first);
        }
        for (final d in devices.skip(1)) {
          moved += await meet(d, first, from: first);
        }
      }
      expect(moved, 0, reason: 'they never stop sending\n$why');

      final saved = <String, String?>{}, tags = <String, String>{};
      final ends = <String>{};
      for (final d in devices) {
        final versions = await d.history.list(id);
        final byId = {for (final v in versions) v.id: v.commit!};
        for (final v in versions) {
          if (v.manual) saved[v.commit!] = v.label;
        }
        for (final e in (await d.history.tags(id)).entries) {
          for (final t in e.value) {
            tags[t] = byId[e.key]!;
          }
        }
        ends.addAll((await heads(d)).values.whereType<String>());
      }
      for (final d in devices) {
        final versions = await d.history.list(id);
        final byId = {for (final v in versions) v.id: v.commit!};
        final here = {for (final v in versions) v.commit!: v};
        expect(await d.history.activeBranch(id), 'final', reason: '${name(d)}\n$why');
        expect(await headOf(d, 'final'), await headOf(first, 'final'), reason: '${name(d)}\n$why');
        for (final e in saved.entries) {
          expect(here[e.key]?.manual, isTrue, reason: '${name(d)} lost a saved version\n$why');
          expect(here[e.key]!.label, e.value, reason: why);
        }
        expect({for (final e in (await d.history.tags(id)).entries) for (final t in e.value) t: byId[e.key]}, tags, reason: '${name(d)}\n$why');
        expect(here.keys, containsAll(ends), reason: '${name(d)} lacks the end of a line\n$why');
        await d.checkGraph(id, after: why);
      }
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
}
