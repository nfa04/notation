// Putting a branch on top of another: everything of both, or nothing touched.
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/history/commit_graph.dart';
import 'package:notes/data/app_database.dart';

import 'support/history_fixture.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Bench bench;
  late String id;
  setUp(() async {
    bench = await Bench.open();
    id = await bench.notes.createNote(title: 'Plan');
  });
  tearDown(() => bench.close());

  Future<Set<String>> strokes() async => {for (final s in (await bench.load(id)).strokes[0] ?? const []) s.id};

  Future<int> rebase(String onto) => bench.history.rebase(id, onto,
      current: () => bench.load(id),
      applyVersion: bench.becomes,
      applyChanges: (ops) async {
        final note = await bench.load(id);
        applyOps(note, ops, saveImage: await bench.history.pictureSaver());
        await bench.notes.saveNote(note);
      },
      tag: 'before rebase');

  /// main: base, then 'main1'. side (from base): 'side1' saved, then 'side2'. The note is on side.
  Future<void> twoLines() async {
    await bench.commit(id, (n) => n.strokes = {0: [line('base', 10)]});
    await bench.history.createBranch(id, 'side');
    await bench.commit(id, (n) => n.strokes = {0: [line('base', 10), line('side1', 100)]});
    await bench.history.snapshot(id, manual: true, label: 'halfway');
    await bench.commit(id, (n) => n.strokes = {0: [line('base', 10), line('side1', 100), line('side2', 200)]});
    await bench.becomes((await bench.history.switchTo(id, 'main'))!);
    await bench.commit(id, (n) => n.strokes = {0: [line('base', 10), line('main1', 300)]});
    await bench.becomes((await bench.history.switchTo(id, 'side'))!);
  }

  test('the branch gets what the other has, with its own on top, and where it was is tagged', () async {
    await twoLines();
    final old = (await bench.history.head(id, 'side'))!;
    final target = (await bench.history.head(id, 'main'))!;
    expect(await rebase('main'), 2);
    expect(await strokes(), {'base', 'main1', 'side1', 'side2'});
    final now = (await bench.history.head(id, 'side'))!;
    final parents = (await bench.history.graph(id)).parents;
    expect(isAncestor(parents, target.id, of: now.id), isTrue);
    expect(isAncestor(parents, old.id, of: now.id), isFalse);
    expect((await bench.history.tags(id))[old.id]!.single, startsWith('before rebase'));
    expect((await bench.history.head(id, 'main'))!.id, target.id);
    expect((await bench.history.list(id)).where((v) => v.label == 'halfway'), hasLength(2));
    await bench.checkGraph(id);
    await expectLater(rebase('main'), throwsStateError);
  });

  test('where both changed the same thing, nothing at all is changed', () async {
    await bench.commit(id, (n) => n.strokes = {0: [line('base', 10)]});
    await bench.history.createBranch(id, 'side');
    await bench.commit(id, (n) => n.strokes = {0: [line('base', 100)]});
    await bench.becomes((await bench.history.switchTo(id, 'main'))!);
    await bench.commit(id, (n) => n.strokes = {0: [line('base', 300)]});
    await bench.becomes((await bench.history.switchTo(id, 'side'))!);
    final old = (await bench.history.head(id, 'side'))!;
    await expectLater(rebase('main'), throwsStateError);
    expect((await bench.history.head(id, 'side'))!.id, old.id);
    expect((await bench.load(id)).strokes[0]!.single.points.first.dy, 100);
    expect(await bench.history.tags(id), isEmpty);
  });

  test('a failure half way puts the branch and the note back', () async {
    await twoLines();
    final old = (await bench.history.head(id, 'side'))!;
    var applied = 0;
    await expectLater(
        bench.history.rebase(id, 'main',
            current: () => bench.load(id),
            applyVersion: bench.becomes,
            applyChanges: (ops) async {
              if (applied++ == 1) throw StateError('broke');
              final note = await bench.load(id);
              applyOps(note, ops);
              await bench.notes.saveNote(note);
            },
            tag: 'before rebase'),
        throwsStateError);
    expect((await bench.history.head(id, 'side'))!.id, old.id);
    expect(await strokes(), {'base', 'side1', 'side2'});
    await bench.checkGraph(id);
  });
}
