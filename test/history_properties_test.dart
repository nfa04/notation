// What has to hold whatever the note and whatever is done with it. Everything random is seeded: a failure names its seed.
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/note_delta.dart';
import 'package:notation_content/history/three_way.dart';
import 'package:notation_content/models/page_background.dart';
import 'package:notation_content/models/page_format.dart';
import 'package:notation_content/models/pdf_models.dart';
import 'package:notation_content/models/rich_text.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/history/note_history.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/layers.dart';

import 'support/history_fixture.dart';

// ---- merging

/// A note made afresh from a description, so that no two share a thing (changes are applied to the objects themselves).
class Spec {
  String title = 't';
  String text = 'one\ntwo\nthree';
  final Map<String, (int, double)> strokes = {}; // id -> page, y
  final Map<String, (int, double, String)> boxes = {}; // id -> page, y, text
  final Map<String, List<String>> form = {};

  Spec copy() => Spec()
    ..title = title
    ..text = text
    ..strokes.addAll(strokes)
    ..boxes.addAll(boxes)
    ..form.addAll(form);

  NoteData note() {
    final n = NoteData(id: 'n', title: title, documentText: text, formValues: {...form});
    for (final e in strokes.entries) {
      n.strokes.putIfAbsent(e.value.$1, () => []).add(line(e.key, e.value.$2));
    }
    for (final e in boxes.entries) {
      n.textBoxes.putIfAbsent(e.value.$1, () => []).add(TextBoxWidgetModel(id: e.key, position: Offset(20, e.value.$2), initialText: e.value.$3));
    }
    return n;
  }

  static Spec random(Random r) {
    final s = Spec();
    for (var i = 0; i < r.nextInt(8); i++) {
      s.strokes['s$i'] = (r.nextInt(3), 10.0 + 50 * i);
    }
    for (var i = 0; i < r.nextInt(3); i++) {
      s.boxes['b$i'] = (r.nextInt(3), 500.0 + 60 * i, 'box $i');
    }
    return s;
  }

  /// Some changes. [mine]: which of the things there are may be touched, and what new ones are called.
  Spec changed(Random r, String tag, {bool Function(String id)? mine, bool fields = true, bool pages = true}) {
    final out = copy();
    bool may(String id) => mine == null || mine(id);
    for (var i = 0; i < 1 + r.nextInt(5); i++) {
      final strokeIds = out.strokes.keys.where(may).toList();
      final boxIds = out.boxes.keys.where(may).toList();
      switch (r.nextInt(fields ? 9 : 6)) {
        case 0:
          out.strokes['$tag$i'] = (r.nextInt(3), r.nextDouble() * 700);
        case 1 when strokeIds.isNotEmpty:
          out.strokes.remove(strokeIds[r.nextInt(strokeIds.length)]);
        case 2 when strokeIds.isNotEmpty:
          final id = strokeIds[r.nextInt(strokeIds.length)];
          out.strokes[id] = (out.strokes[id]!.$1, r.nextDouble() * 700);
        case 3 when boxIds.isNotEmpty:
          final id = boxIds[r.nextInt(boxIds.length)];
          out.boxes[id] = (out.boxes[id]!.$1, out.boxes[id]!.$2, '${out.boxes[id]!.$3} $tag');
        case 4 when boxIds.isNotEmpty:
          out.boxes.remove(boxIds[r.nextInt(boxIds.length)]);
        case 5 when pages:
          final at = r.nextInt(3); // a page is put in
          for (final e in [...out.strokes.entries]) {
            if (e.value.$1 >= at) out.strokes[e.key] = (e.value.$1 + 1, e.value.$2);
          }
          for (final e in [...out.boxes.entries]) {
            if (e.value.$1 >= at) out.boxes[e.key] = (e.value.$1 + 1, e.value.$2, e.value.$3);
          }
        case 6:
          out.title = '$title $tag';
        case 7:
          out.text = '${out.text}\n$tag $i';
        case 8:
          out.form['f${r.nextInt(3)}'] = ['$tag$i'];
      }
    }
    return out;
  }
}

Map<String, String> digests(NoteData n) => NoteDelta.digests(n);

NoteData merged(Spec base, Spec ours, Spec theirs, {Map<String, MergeSide> choices = const {}}) =>
    applyOps(ours.note(), threeWay(base.note(), ours.note(), theirs.note(), choices: choices).ops);

void main() {
  setUpAll(AppDatabase.initFfi);

  test('merging: nothing changed on one side is the other side; the same change twice is once', () {
    for (var seed = 0; seed < 600; seed++) {
      final r = Random(seed);
      final base = Spec.random(r), other = base.changed(r, 'x');
      expect(digests(merged(base, other, base)), digests(other.note()), reason: 'merge(b,x,b), seed $seed');
      expect(digests(merged(base, base, other)), digests(other.note()), reason: 'merge(b,b,x), seed $seed');
      expect(threeWay(base.note(), other.note(), other.note()).ops, isEmpty, reason: 'merge(b,x,x), seed $seed');
    }
  });

  test('merging: nothing of either side goes away unseen, and what is given is not touched', () {
    for (var seed = 0; seed < 1000; seed++) {
      final r = Random(seed);
      final base = Spec.random(r), ours = base.changed(r, 'o'), theirs = base.changed(r, 't');
      final b = base.note(), o = ours.note(), t = theirs.note();
      final before = [digests(b), digests(o), digests(t)];
      final result = threeWay(b, o, t);
      expect([digests(b), digests(o), digests(t)], before, reason: 'an input was changed, seed $seed');

      final out = digests(applyOps(ours.note(), result.ops));
      final told = {for (final c in result.changes) c.key: c};
      for (final key in digests(o).keys) {
        // what is here stays, unless the other side's change took it away and says so
        if (!out.containsKey(key)) expect(told[key]?.type, MergeChangeType.removed, reason: '$key of ours went away, seed $seed');
        if (told[key]?.conflict ?? false) {
          expect(out.containsKey(key), isTrue, reason: '$key: a conflict nobody settled keeps ours, seed $seed');
        }
      }
      for (final key in digests(t).keys) {
        if (!digests(b).containsKey(key) && !key.startsWith('note:')) {
          expect(out.containsKey(key), isTrue, reason: '$key, new on the other side, is not there, seed $seed');
        }
      }
    }
  });

  test('merging: where nothing is touched by both, it comes to the same from either side', () {
    for (var seed = 0; seed < 600; seed++) {
      final r = Random(seed);
      final base = Spec.random(r);
      bool even(String id) => id.codeUnitAt(id.length - 1).isEven;
      final a = base.changed(r, 'a', mine: even, fields: false, pages: false), b = base.changed(r, 'b', mine: (id) => !even(id), fields: false, pages: false);
      expect(threeWay(base.note(), a.note(), b.note()).conflicts, isEmpty, reason: 'seed $seed');
      expect(digests(merged(base, a, b)), digests(merged(base, b, a)), reason: 'seed $seed');
    }
  });

  test('picking a change and then reverting it gives back the start', () {
    for (var seed = 0; seed < 600; seed++) {
      final r = Random(seed);
      final base = Spec.random(r);
      bool even(String id) => id.codeUnitAt(id.length - 1).isEven;
      final here = base.changed(r, 'h', mine: even, fields: false, pages: false), c = base.changed(r, 'c', mine: (id) => !even(id), fields: false, pages: false);
      final picked = applyOps(here.note(), threeWay(base.note(), here.note(), c.note()).ops);
      final back = threeWay(c.note(), picked, base.note());
      expect(digests(applyOps(picked, back.ops)), digests(here.note()), reason: 'seed $seed');
    }
  });

  // ---- every field of a note survives being kept and restored

  NoteData rich(Bench bench, String id) => NoteData(
        id: id,
        title: 'Everything',
        landscape: true,
        marginLeft: 11,
        marginRight: 12,
        marginTop: 13,
        marginBottom: 14,
        background: PageBackground.values.last,
        pageFormat: PageFormat.values.last,
        documentText: 'first line\nsecond line',
        documentSpans: [TextSpanAttribute(start: 0, end: 5, type: AttributeType.bold)],
        layers: LayerStack([...LayerStack.plain.layers, const NoteLayer('top', 'Top')]),
        formValues: {'name': ['A']},
        strokes: {
          0: [
            DrawingStroke(id: 's', color: const Color(0xFF123456), width: 7, author: 'Anna', points: const [Offset(1, 2), Offset(30, 40), Offset(50, 45)])
              ..dash = StrokeDash.values.last
              ..fill = const Color(0x22000000)
              ..layer = 'top'
              ..group = 'g'
          ]
        },
        textBoxes: {0: [TextBoxWidgetModel(id: 't', position: const Offset(5, 6), size: const Size(200, 80), initialText: 'hello', fontSize: 21, author: 'Ben', layer: 'top', group: 'g')]},
        highlights: {0: [PdfHighlight(id: 'h', rect: const Rect.fromLTRB(1, 2, 3, 4), color: const Color(0x55FF0000), commentBox: 't')]},
        images: {0: [bench.image('i', [9, 8, 7])]},
      );

  final edits = <String, void Function(NoteData n, Bench b)>{
    'title': (n, _) => n.title = 'x',
    'landscape': (n, _) => n.landscape = false,
    'left margin': (n, _) => n.marginLeft = 1,
    'right margin': (n, _) => n.marginRight = 1,
    'top margin': (n, _) => n.marginTop = 1,
    'bottom margin': (n, _) => n.marginBottom = 1,
    'background': (n, _) => n.background = PageBackground.values.first,
    'page format': (n, _) => n.pageFormat = PageFormat.values.first,
    'written text': (n, _) => n.documentText = 'other',
    'formatting of the text': (n, _) => n.documentSpans = [],
    'layers': (n, _) => n.layers = LayerStack.plain,
    'form field': (n, _) => n.formValues = {},
    'stroke colour': (n, _) => n.strokes[0]!.single.color = const Color(0xFF000000),
    'stroke width': (n, _) => n.strokes[0]!.single.width = 1,
    'stroke points': (n, _) => n.strokes[0]!.single.points.add(const Offset(60, 60)),
    'stroke dash': (n, _) => n.strokes[0]!.single.dash = StrokeDash.solid,
    'stroke fill': (n, _) => n.strokes[0]!.single.fill = null,
    'stroke layer': (n, _) => n.strokes[0]!.single.layer = baseLayerId,
    'stroke group': (n, _) => n.strokes[0]!.single.group = noGroup,
    'stroke page': (n, _) => n.strokes = {1: n.strokes[0]!},
    'stroke removed': (n, _) => n.strokes = {},
    'box moved': (n, _) => n.textBoxes[0]!.single.position = const Offset(100, 100),
    'box size': (n, _) => n.textBoxes[0]!.single.size = const Size(300, 10),
    'box letter size': (n, _) => n.textBoxes[0]!.single.fontSize = 9,
    'box text': (n, _) => n.textBoxes[0]!.single.text = 'bye',
    'box layer': (n, _) => n.textBoxes[0]!.single.layer = baseLayerId,
    'box removed': (n, _) => n.textBoxes = {},
    'highlight removed': (n, _) => n.highlights = {},
    'picture moved': (n, _) => n.images[0]!.single.position = const Offset(1, 1),
    'picture size': (n, _) => n.images[0]!.single.size = const Size(1, 1),
    'picture removed': (n, _) => n.images = {},
    'another picture': (n, b) => n.images[0]!.add(b.image('j', [1])),
  };

  test('every part of a note is kept in a version and brought back', () async {
    final bench = await Bench.open();
    addTearDown(bench.close);
    final wrong = <String>[];
    for (final e in edits.entries) {
      final id = await bench.notes.createNote();
      await bench.notes.saveNote(rich(bench, id));
      final original = await bench.load(id);
      final v = (await bench.history.snapshot(id))!;
      expect(digests((await bench.history.read(v)).note), digests(original), reason: 'reading back, before "${e.key}"');

      await bench.change(id, (n) => e.value(n, bench));
      final changedNote = await bench.load(id);
      if (NoteHistory.fingerprint(changedNote) == NoteHistory.fingerprint(original)) wrong.add('${e.key}: no version would be made of this change');
      await bench.becomes(v);
      final back = await bench.load(id);
      final a = digests(original), b = digests(back);
      final different = [for (final k in {...a.keys, ...b.keys}) if (a[k] != b[k]) k];
      if (different.isNotEmpty) wrong.add('${e.key}: not restored: $different');
    }
    expect(wrong, isEmpty);
  });

  // ---- anything done with history, in any order

  test('after any sequence of operations the graph is whole, every version opens, and saved ones stay', () async {
    for (var seed = 0; seed < 14; seed++) {
      final bench = await Bench.open();
      final r = Random(seed);
      final history = bench.history;
      final id = await bench.notes.createNote(title: 'Plan');
      var next = 0;
      final done = <String>[];
      final saved = <String>{}; // versions the person kept and has not deleted
      T? any<T>(List<T> l) => l.isEmpty ? null : l[r.nextInt(l.length)];
      List<String> live(List<NoteBranch> b) => [for (final x in b) x.name];
      try {
        for (var step = 0; step < 45; step++) {
          bench.clock = bench.clock.add(Duration(minutes: r.nextInt(10) == 0 ? 60 * 24 * 12 : 3));
          final what = r.nextInt(16);
          done.add('$what');
          try {
            switch (what) {
              case 0 || 1 || 2:
                await bench.change(id, (n) {
                  final list = n.strokes.putIfAbsent(r.nextInt(2), () => []);
                  if (list.isNotEmpty && r.nextBool()) {
                    list.removeAt(r.nextInt(list.length));
                  } else {
                    list.add(line('k${next++}', r.nextDouble() * 700));
                  }
                  if (r.nextInt(6) == 0) n.images = {0: [bench.image('p${next++}', [next, seed])]};
                });
                await history.snapshot(id);
              case 3:
                final v = any(await history.list(id));
                if (v != null) {
                  await history.keep(v, 'kept $step');
                  saved.add(v.id);
                }
              case 4:
                await history.createBranch(id, 'b${next++}');
              case 5:
                final v = any(await history.list(id));
                if (v != null) {
                  await history.createBranch(id, 'b${next++}', from: v);
                  await bench.becomes(v);
                }
              case 6:
                final head = await history.switchTo(id, any(live(await history.branches(id)))!);
                if (head != null) await bench.becomes(head);
              case 7:
                final source = any(live(await history.branches(id)).where((n) => n != 'main').toList()) ?? 'main';
                if (source != await history.activeBranch(id)) {
                  final note = await bench.load(id);
                  final m = await history.mergeChanges(id, source, note);
                  applyOps(note, m.changes, saveImage: await history.pictureSaver());
                  await bench.notes.saveNote(note);
                  await history.completeMerge(id, source, m.head);
                }
              case 8:
                await history.stash(id, 'st${next++}');
              case 9:
                final s = any(await history.stashes(id));
                if (s != null) await history.dropStash(id, s.name);
                if (s != null) saved.remove(s.version.id);
              case 10:
                final v = any(await history.list(id));
                if (v != null) await history.addTag(v, 'tag${next++}');
              case 11:
                final v = any(await history.list(id));
                if (v != null) {
                  await history.delete(v);
                  saved.remove(v.id);
                }
              case 12:
                await history.squash(id, [for (final v in await history.list(id)) if (r.nextBool()) v]);
              case 13:
                final name = any(live(await history.branches(id)).where((n) => n != 'main').toList());
                if (name != null) {
                  final there = [for (final v in await history.list(id, branch: name)) v.id];
                  await history.deleteBranch(id, name);
                  final left = {for (final v in await history.list(id)) v.id};
                  saved.removeWhere((v) => there.contains(v) && !left.contains(v));
                }
              case 14:
                await history.prune(id);
              case 15:
                final v = any(await history.list(id));
                if (v != null) {
                  final note = await bench.load(id);
                  final result = (r.nextBool() ? await history.prepareCherryPick(v) : await history.prepareRevert(v)).run(note);
                  applyOps(note, result.ops, saveImage: await history.pictureSaver());
                  await bench.notes.saveNote(note);
                }
            }
          } on StateError {
            done.add('(refused)'); // (a name that is taken, nothing saved yet, nothing to merge with: said, and nothing done)
          }
          await bench.checkGraph(id, after: 'seed $seed: ${done.join(' ')}');
          final there = {for (final v in await history.list(id)) v.id};
          expect(there.containsAll(saved), isTrue, reason: 'a saved version is gone, seed $seed: ${done.join(' ')}');
        }
      } finally {
        await bench.close();
      }
    }
  }, timeout: const Timeout(Duration(minutes: 8)));
}
