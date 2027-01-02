import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/history/document_merge.dart';
import 'package:notation_content/history/three_way.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/layers.dart';
import 'package:notes/core/page_moves.dart';

DrawingStroke line(String id, double y, {String? layer}) =>
    DrawingStroke(id: id, color: Colors.black, width: 3, points: [for (var i = 0; i < 6; i++) Offset(10.0 + i * 5, y + i)])..layer = layer ?? '';

NoteData note(Map<int, List<DrawingStroke>> strokes, {LayerStack layers = LayerStack.plain, String text = ''}) =>
    NoteData(id: 'n', strokes: strokes, layers: layers, documentText: text);

NoteData apply(NoteData to, List<CollabOp> ops) {
  final raw = Replica('test');
  for (final op in ops) {
    raw.apply(to, op,
        makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero), saveImage: (id, bytes, ext) => id, onNoteField: (f, d) => Replica.applyNoteField(to, f, d));
  }
  return to;
}

Map<String, int> pages(NoteData n) => {for (final e in n.strokes.entries) for (final s in e.value) s.id: e.key};

void main() {
  test('a page put in on one side does not move the other side\'s ink to the wrong page', () {
    final base = note({0: [line('a', 10)], 1: [line('b', 10)]});
    NoteData ours() => note({0: [line('a', 10)], 1: [line('b', 10), line('mine', 100)]});
    final theirs = note({0: [line('a', 10)], 1: [line('new', 10)], 2: [line('b', 10)]});
    final result = threeWay(base, ours(), theirs);
    expect(result.conflicts, isEmpty);
    expect(pages(apply(ours(), result.ops)), {'a': 0, 'new': 1, 'b': 2, 'mine': 2});
    // and the other way round: taking in mine where the page was put in
    final back = threeWay(base, theirs, ours());
    expect(pages(apply(theirs, back.ops)), {'a': 0, 'new': 1, 'b': 2, 'mine': 2});
  });

  test('a merge says where the pages went, for what is kept by page number', () {
    final base = note({0: [line('a', 10)], 1: [line('b', 10)]});
    final theirs = note({0: [line('a', 10)], 1: [line('new', 10)], 2: [line('b', 10)]});
    final to = pageMapOf(threeWay(base, note({0: [line('a', 10)], 1: [line('b', 10)]}), theirs).oursPages);
    // (also the pages after the last one with something on it)
    expect([to(0), to(1), to(2)], [0, 2, 3]);
    expect(pageMapOf(const {})(4), 4);
    expect([for (var i = 0; i < 4; i++) pageMapOf(const {0: 0, 1: -1, 2: 1})(i)], [0, null, 1, 2]);
  });

  test('both sides writing on a new page: one page if they do not cover each other, else two', () {
    final base = note({0: [line('a', 10)]});
    NoteData ours() => note({0: [line('a', 10)], 1: [line('mine', 10)]});
    expect(pages(apply(ours(), threeWay(base, ours(), note({0: [line('a', 10)], 1: [line('far', 300)]})).ops)), {'a': 0, 'mine': 1, 'far': 1});
    expect(pages(apply(ours(), threeWay(base, ours(), note({0: [line('a', 10)], 1: [line('over', 10)]})).ops)), {'a': 0, 'mine': 1, 'over': 2});
  });

  test('a conflict is left as it is here until it is settled: ours, theirs, or both', () {
    final base = note({0: [line('s', 10)]});
    NoteData ours() => note({0: [line('s', 50)]});
    final theirs = note({0: [line('s', 90)]});
    final open = threeWay(base, ours(), theirs);
    expect(open.conflicts.single.key, 'stroke:s');
    expect(open.ops, isEmpty);
    double y(NoteData n, String id) => n.strokes[0]!.firstWhere((s) => s.id == id).points.first.dy;
    expect(y(apply(ours(), threeWay(base, ours(), theirs, choices: {'stroke:s': MergeSide.theirs}).ops), 's'), 90);
    final both = apply(ours(), threeWay(base, ours(), theirs, choices: {'stroke:s': MergeSide.both}).ops);
    expect((y(both, 's'), y(both, 's~theirs')), (50, 90));
    // erased on one side and changed on the other is a conflict too
    expect(threeWay(base, ours(), note({0: []})).conflicts, hasLength(1));
  });

  test('only what is picked comes in, with the layer it is drawn on', () {
    final inked = LayerStack([const NoteLayer('', 'Layer 1'), const NoteLayer('red', 'Red')]);
    final base = note({0: [line('a', 10)]});
    final theirs = note({0: [line('a', 10), line('on-red', 40, layer: 'red'), line('other', 70)]}, layers: inked);
    final ours = note({0: [line('a', 10)]});
    final result = threeWay(base, ours, theirs, only: {'stroke:on-red'});
    expect(result.pulledIn, {'note:setup'});
    final merged = apply(ours, result.ops);
    expect(pages(merged).keys, unorderedEquals(['a', 'on-red']));
    expect(merged.layers.byId('red').name, 'Red');
    expect(result.changes.map((c) => c.key), containsAll(['stroke:other', 'stroke:on-red']));
  });

  test('cherry-picking a change and then reverting it gives back the start', () {
    final before = note({0: [line('a', 10)]}, text: 'one\ntwo');
    final after = note({0: [line('a', 40), line('b', 70)]}, text: 'one\n2');
    NoteData here() => note({0: [line('a', 10)]}, text: 'one\ntwo');
    final picked = apply(here(), threeWay(before, here(), after).ops);
    expect(picked.documentText, 'one\n2');
    final back = apply(picked, threeWay(after, picked, before).ops);
    expect(pages(back), {'a': 0});
    expect(back.strokes[0]!.single.points.first.dy, 10);
    expect(back.documentText, 'one\ntwo');
    expect(threeWay(before, after, after).ops, isEmpty);
  });

  test('the written document: different lines are put together, the same line is a conflict', () {
    Map<String, Object?> doc(String t, [List<Map<String, Object?>> spans = const []]) => {'text': t, 'spans': spans};
    final base = doc('title\nfirst\nsecond');
    final both = mergeDocumentData(base, doc('Title\nfirst\nsecond'), doc('title\nfirst\nsecond\nthird', [{'s': 6, 'e': 11, 't': 'bold'}]));
    expect(both.conflict, isFalse);
    expect(both.data['text'], 'Title\nfirst\nsecond\nthird');
    expect(both.data['spans'], [{'s': 6, 'e': 11, 't': 'bold'}]);
    final clash = mergeDocumentData(base, doc('title\nmine\nsecond'), doc('title\nyours\nsecond'));
    expect((clash.conflict, clash.data['text']), (true, 'title\nmine\nsecond'));
    expect(mergeDocumentData(base, doc('title\nmine\nsecond'), doc('title\nyours\nsecond'), take: 'both').data['text'], 'title\nmine\nyours\nsecond');
  });

  test('a new page both sides have already is one page, not two', () {
    final base = note({0: [line('a', 10)]});
    NoteData with1() => note({0: [line('a', 10)], 1: [line('x', 10)]});
    expect(threeWay(base, with1(), with1()).ops, isEmpty);
    // picked here, and more written there since: only the more comes
    final theirs = note({0: [line('a', 10)], 1: [line('x', 10), line('y', 100)]});
    final result = threeWay(base, with1(), theirs);
    expect([for (final op in result.ops) op.id], ['y']);
    expect(pages(apply(with1(), result.ops)), {'a': 0, 'x': 1, 'y': 1});
  });
}
