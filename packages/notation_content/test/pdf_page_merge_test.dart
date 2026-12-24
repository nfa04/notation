// Merging the pages of a note from PDFs: ink stays on the page it was drawn on, whatever either side did to the pages.
import 'dart:math';

import 'package:notation_content/collab/replica.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'package:notation_content/history/pdf_page_merge.dart';
import 'package:notation_content/history/three_way.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/ui_types.dart';
import 'package:test/test.dart';

/// A state of a note: its pages by what is printed on each, all in one file of their own (as a note with one PDF has after a page was
/// moved or taken out), and the ink on them by id.
typedef State = ({List<String> pages, Map<String, String> ink});

String sum(State s) => 'file-${s.pages.join(',')}';

NoteData noteOf(State s) {
  final n = NoteData(id: 'n', pdfName: 'a.pdf', pdfPath: '/a.pdf', pdfSha256: sum(s), pdfPageCount: s.pages.length);
  final strokes = <int, List<DrawingStroke>>{};
  for (final e in s.ink.entries) {
    final at = s.pages.indexOf(e.value);
    (strokes[at] ??= []).add(DrawingStroke(id: e.key, color: const Color(0xFF000000), width: 2, points: [const Offset(1, 1), const Offset(5, 5)]));
  }
  n.strokes = strokes;
  return n;
}

/// The words of a page are its name without what an edit appends to it.
PagePrint printOf(String page) => PagePrint(page, size: '595x842', words: {'the', 'page', for (var i = 0; i < 12; i++) '${page.replaceAll("'", '')}-$i'});

PageState stateOf(State s) {
  final note = noteOf(s);
  return PageState(files: [sum(s)], layout: [for (var i = 0; i < s.pages.length; i++) PdfPageRef(0, i)], prints: [for (final p in s.pages) printOf(p)], things: {
    for (final e in note.strokes.entries) e.key: {for (final x in e.value) 'stroke:${x.id}': 'ink'},
  });
}

/// The merged pages by name, and on which page each piece of ink is.
({List<String> pages, Map<String, String> ink, PageMergeResult merge}) merge(State base, State ours, State theirs, {PageSource take = PageSource.ours}) {
  final m = mergePages(stateOf(base), stateOf(ours), stateOf(theirs), take: take);
  final pages = [for (final s in m.sources) (s.from == PageSource.ours ? ours : theirs).pages[s.page]];
  final result = threeWay(noteOf(base), noteOf(ours), noteOf(theirs), pages: m);
  final note = noteOf(ours);
  final raw = Replica('t');
  for (final op in result.ops) {
    raw.apply(note, op, makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero), saveImage: (id, _, _) => id, onNoteField: (f, d) => Replica.applyNoteField(note, f, d));
  }
  final ink = <String, String>{};
  for (final e in note.strokes.entries) {
    for (final s in e.value) {
      expect(ink.containsKey(s.id), isFalse, reason: '${s.id} is there twice');
      expect(e.key, inInclusiveRange(0, pages.length - 1), reason: '${s.id} is on a page that is not there');
      ink[s.id] = pages[e.key];
    }
  }
  // the table points at the same pages
  for (final (i, ref) in m.layout.indexed) {
    final file = m.files[ref.file];
    expect((file.from == PageSource.ours ? ours : theirs).pages[ref.page], pages[i]);
  }
  return (pages: pages, ink: ink, merge: m);
}

void main() {
  final State base = (pages: ['p1', 'p2', 'p3'], ink: {'a': 'p1', 'b': 'p2', 'c': 'p3'});

  test('a page is taken for an edited one only when nearly all its words are the same', () {
    PagePrint page(String text, {String size = '595x842'}) => PagePrint(text, size: size, words: {for (final w in text.split(' ')) if (w.isNotEmpty) w});
    final slide = page('Course 101 lecture three sorting by merging two runs');
    expect(slide.similar(page('Course 101 lecture three sorting by merging two lists')), isTrue);
    expect(slide.similar(page('Course 101 lecture three heaps and priority queues explained')), isFalse, reason: 'the same template');
    expect(slide.similar(page('Course 101 lecture three sorting by merging two runs', size: '842x595')), isFalse);
    expect(page('').similar(page('')), isFalse, reason: 'a scan has no words to tell by');
  });

  test('each side takes out another page', () {
    final r = merge(base, (pages: ['p2', 'p3'], ink: {'b': 'p2', 'c': 'p3'}), (pages: ['p1', 'p2'], ink: {'a': 'p1', 'b': 'p2'}));
    expect(r.pages, ['p2']);
    expect(r.ink, {'b': 'p2'});
    expect((r.merge.removed, r.merge.added, r.merge.conflict), (1, 0, false));
  });

  test('both put a different page with no ink at the same place: both are there', () {
    final r = merge(base, (pages: ['p1', 'mine', 'p2', 'p3'], ink: base.ink), (pages: ['p1', 'theirs', 'p2', 'p3'], ink: base.ink));
    expect(r.pages, ['p1', 'mine', 'theirs', 'p2', 'p3']);
    expect(r.ink, base.ink);
  });

  test('both put the same page in: it is there once', () {
    final State same = (pages: ['p1', 'new', 'p2', 'p3'], ink: base.ink);
    expect(merge(base, same, same).pages, same.pages);
  });

  test('every page taken out, by one side or the other: the pages of one side stay, and it is asked', () {
    final State two = (pages: ['p1', 'p2'], ink: <String, String>{});
    for (final take in PageSource.values) {
      final r = merge(two, (pages: ['p2'], ink: <String, String>{}), (pages: ['p1'], ink: <String, String>{}), take: take);
      expect(r.pages, [take == PageSource.ours ? 'p2' : 'p1']);
      expect(r.merge.conflict, isTrue);
    }
  });

  test('a conflict about pages alone is not lost, though nothing changes for us', () {
    final m = mergePages(stateOf(base), stateOf((pages: ['p2', 'p1', 'p3'], ink: base.ink)), stateOf((pages: ['p3', 'p1', 'p2'], ink: base.ink)));
    final result = threeWay(noteOf(base), noteOf((pages: ['p2', 'p1', 'p3'], ink: base.ink)), noteOf((pages: ['p3', 'p1', 'p2'], ink: base.ink)), pages: m);
    expect(result.pages?.conflict, isTrue);
  });

  test('a page added on the other side does not leave the note with two copies of the PDF', () {
    final r = merge(base, base, (pages: ['p1', 'new', 'p2', 'p3'], ink: base.ink));
    expect(r.merge.files, hasLength(1));
    final drew = merge(base, (pages: base.pages, ink: {...base.ink, 'd': 'p2'}), (pages: ['p1', "p2'", 'p3'], ink: {...base.ink, 'b': "p2'"}));
    expect(drew.merge.files, hasLength(1), reason: 'we changed no page, theirs has them all');
  });

  test('what is filled into the form stays when the other side added or edited a page, also on the edited page', () {
    NoteData filled(State s, Map<String, List<String>> values) => noteOf(s)..formValues = values;
    NoteData merged(State ours, State theirs, Map<String, List<String>> values) {
      final was = filled(base, values), mine = filled(ours, values), other = filled(theirs, values);
      final m = mergePages(stateOf(base), stateOf(ours), stateOf(theirs));
      final note = filled(ours, {...values});
      final raw = Replica('t');
      for (final op in threeWay(was, mine, other, pages: m).ops) {
        raw.apply(note, op, makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero), saveImage: (id, _, _) => id, onNoteField: (f, d) => Replica.applyNoteField(note, f, d));
      }
      return note;
    }

    final values = {'name': ['Ada']};
    expect(merged(base, (pages: ['p1', 'new', 'p2', 'p3'], ink: base.ink), values).formValues['name'], ['Ada']);
    // a page was added here and another edited there: two files, and the value under both
    final two = merged((pages: ['p1', 'p2', 'p3', 'mine'], ink: base.ink), (pages: ['p1', "p2'", 'p3'], ink: base.ink), values);
    expect(two.formValues['name'], ['Ada']);
    expect(two.formValues['1:name'], ['Ada']);
  });

  test('a page taken out on one side stays when the other side drew on it, with all that was on it', () {
    final State without = (pages: ['p1', 'p3'], ink: {'a': 'p1', 'c': 'p3'});
    final State drew = (pages: base.pages, ink: {...base.ink, 'd': 'p2'});
    for (final r in [merge(base, without, drew), merge(base, drew, without)]) {
      expect(r.pages, ['p1', 'p2', 'p3']);
      expect(r.ink, {'a': 'p1', 'b': 'p2', 'c': 'p3', 'd': 'p2'});
    }
  });

  test('pages moved on one side, drawn on on the other', () {
    final State moved = (pages: ['p3', 'p1', 'p2'], ink: base.ink);
    final State drew = (pages: base.pages, ink: {...base.ink, 'd': 'p3'});
    for (final r in [merge(base, moved, drew), merge(base, drew, moved)]) {
      expect(r.pages, ['p3', 'p1', 'p2']);
      expect(r.ink, {...base.ink, 'd': 'p3'});
    }
  });

  test('a page without ink taken out is a change, with no change to anything else', () {
    final State plain = (pages: ['p1', 'p2', 'empty'], ink: {'a': 'p1'});
    final r = merge(plain, plain, (pages: ['p1', 'p2'], ink: {'a': 'p1'}));
    expect(r.pages, ['p1', 'p2']);
    expect(r.merge.changesOurs, isTrue);
    expect(r.merge.removed, 1);
  });

  test('a page edited on one side is that side\'s page, with the ink of both', () {
    final r = merge(base, (pages: base.pages, ink: {...base.ink, 'd': 'p2'}), (pages: ['p1', "p2'", 'p3'], ink: {...base.ink, 'b': "p2'"}));
    expect(r.pages, ['p1', "p2'", 'p3']);
    expect(r.ink, {'a': 'p1', 'b': "p2'", 'c': 'p3', 'd': "p2'"});
    expect((r.merge.edited, r.merge.conflict), (1, false));
  });

  test('the same page edited differently, or two orders, is a conflict', () {
    final edits = merge(base, (pages: ['p1', "p2'", 'p3'], ink: {...base.ink, 'b': "p2'"}), (pages: ['p1', "p2''", 'p3'], ink: {...base.ink, 'b': "p2''"}), take: PageSource.theirs);
    expect(edits.merge.conflict, isTrue);
    expect(edits.pages, ['p1', "p2''", 'p3']);
    final orders = merge(base, (pages: ['p2', 'p1', 'p3'], ink: base.ink), (pages: ['p3', 'p1', 'p2'], ink: base.ink));
    expect(orders.merge.conflict, isTrue);
    expect(orders.pages, ['p2', 'p1', 'p3']);
    expect(orders.ink, base.ink);
  });

  test('a page taken out and another put in its place is not taken for the same page', () {
    final State other = (pages: ['p1', 'q', 'p3'], ink: {'a': 'p1', 'c': 'p3'});
    // (we drew on the page they replaced: it stays, and theirs is put in beside it)
    final r = merge(base, (pages: base.pages, ink: {...base.ink, 'd': 'p2'}), other);
    expect(r.pages.toSet(), {'p1', 'p2', 'q', 'p3'});
    expect(r.ink['d'], 'p2');
  });

  test('whatever two sides do to the pages, no ink ends up on another page', () {
    final random = Random(7);
    var next = 0;
    State change(State from, String side) {
      final pages = [...from.pages];
      final ink = {...from.ink};
      for (var step = 0; step < 1 + random.nextInt(3); step++) {
        switch (random.nextInt(5)) {
          case 0:
            if (pages.length < 2) break;
            final gone = pages.removeAt(random.nextInt(pages.length));
            ink.removeWhere((_, page) => page == gone);
          case 1:
            pages.insert(random.nextInt(pages.length + 1), '$side${next++}');
          case 2:
            final moved = pages.removeAt(random.nextInt(pages.length));
            pages.insert(random.nextInt(pages.length + 1), moved);
          case 3:
            ink['$side-ink${next++}'] = pages[random.nextInt(pages.length)];
          case 4:
            if (ink.isNotEmpty) ink.remove(ink.keys.elementAt(random.nextInt(ink.length)));
        }
      }
      return (pages: pages, ink: ink);
    }

    for (var run = 0; run < 3000; run++) {
      final pages = [for (var i = 0; i < 1 + random.nextInt(5); i++) 'p${i + 1}'];
      final State start = (pages: pages, ink: {for (var i = 0; i < random.nextInt(5); i++) 'i$i': pages[random.nextInt(pages.length)]});
      final ours = change(start, 'o'), theirs = change(start, 't');
      final why = 'run $run: $start\nours $ours\ntheirs $theirs';
      final take = run.isEven ? PageSource.ours : PageSource.theirs;
      final r = merge(start, ours, theirs, take: take);
      expect(r.pages, isNotEmpty, reason: why);
      // with the pages left as they are, nothing is in conflict that is not offered with all taken
      final all = threeWay(noteOf(start), noteOf(ours), noteOf(theirs), pages: r.merge);
      final left = mergePages(stateOf(start), stateOf(ours), stateOf(theirs), apply: false);
      final kept = threeWay(noteOf(start), noteOf(ours), noteOf(theirs), pages: left);
      expect({for (final c in kept.conflicts) c.key}.difference({for (final c in all.changes) c.key}), isEmpty, reason: why);
      expect(r.pages.toSet().length, r.pages.length, reason: why);
      for (final e in r.ink.entries) {
        expect(e.value, anyOf(ours.ink[e.key], theirs.ink[e.key]), reason: '${e.key} moved to another page, $why');
      }
      // what one side drew is there
      for (final side in [ours, theirs]) {
        for (final e in side.ink.entries) {
          if (!start.ink.containsKey(e.key)) expect(r.ink[e.key], e.value, reason: '${e.key} is lost, $why');
        }
      }
      // a side that did nothing changes nothing
      final alone = merge(start, ours, start);
      expect(alone.pages, ours.pages, reason: why);
      expect(alone.ink, ours.ink, reason: why);
      final taken = merge(start, start, theirs);
      expect(taken.pages, theirs.pages, reason: why);
      expect(taken.ink, theirs.ink, reason: why);
    }
  });
}
