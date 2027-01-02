import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/ink/hand_synth.dart';
import 'package:notation_content/models/authorship.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

/// A letter written as a vertical stroke 20 high (the x-height) and a bar 10 wide at its top, standing on y = 100, from x = [x].
CalibrationBox box(String c, {double x = 10, double top = 80, double bottom = 100, double lean = 0}) =>
    CalibrationBox(c, [
      HandStroke([x + lean, bottom, x, top, x + 10, top], [90, 120, 150]),
    ]);

/// A line of ten pieces 10 wide with gaps of 3 (inside a word) and 14 (between words), all standing on y = 100.
List<HandStroke> wordsLine() {
  final out = <HandStroke>[];
  var x = 0.0;
  for (final gap in [3, 3, 3, 14, 3, 3, 3, 14, 3]) {
    out.add(HandStroke([x, 100, x, 80, x + 10, 80]));
    x += 10 + gap;
  }
  out.add(HandStroke([x, 100, x, 80, x + 10, 80]));
  return out;
}

/// (an 'e' a little taller and an 'm' a little lower: a hand that is not a machine)
HandProfile sheet() => buildHandProfile([for (final c in 'acemno'.split('')) box(c), box('a', x: 30), box('e', x: 30, top: 79), box('m', x: 30, top: 81, bottom: 101), box('l', top: 40), box('.', top: 98)], words: wordsLine())!;

/// Samples with no variation at all, so that positions are exact sums.
HandProfile exact({Map<String, List<GlyphSample>>? extra}) {
  GlyphSample g(double adv) => GlyphSample([HandStroke([0, 0, 0, -1, adv, -1])], adv);
  return HandProfile(
    const HandMetrics(xHeight: 20, slantSpread: 0, baselineJitter: 0, sizeJitter: 0, spacingJitter: 0, letterSpacing: 0.15, wordSpacing: 0.7),
    {'a': [g(0.5)], 'b': [g(0.5)], ...?extra},
  );
}

void main() {
  group('measuring a sheet', () {
    test('size, baseline-relative samples, spacing and word gap come from what was written', () {
      final p = sheet();
      expect(p.metrics.xHeight, 20);
      expect(p.metrics.sizeJitter, greaterThan(0));
      expect(p.metrics.baselineJitter, greaterThan(0));
      expect(p.metrics.letterSpacing, closeTo(0.15, 1e-9));
      expect(p.metrics.wordSpacing, closeTo(0.7, 1e-9));
      expect(p.metrics.slant, 0);
      // the 'o' stands on the baseline (y 0), is one x-height high (top at -1) and 10/20 = 0.5 wide, starting at 0
      final o = p.glyphs['o']!.single;
      expect(o.advance, 0.5);
      expect(o.strokes.single.xy, [0, 0, 0, -1, 0.5, -1]);
      expect(o.strokes.single.pressure, [90, 120, 150]);
      expect(p.glyphs['a']!.length, 2);
      expect(p.glyphs['l']!.single.strokes.single.y(1), -3); // (an ascender: 3 x-heights above the baseline here)
      expect(p.usable, isTrue); // (six different small letters)
      expect(buildHandProfile([box('a'), box('c'), box('e')])!.usable, isFalse);
    });

    test('lean is measured from the upright parts, and its spread from letter to letter', () {
      final p = buildHandProfile([box('a', lean: 5), box('c', lean: 5), box('e', lean: 5), box('o', lean: 5)])!;
      expect(p.metrics.slant, closeTo(-0.25, 1e-9)); // (the foot is 5 to the right of the top: it leans left, 5 across for 20 up)
      expect(p.metrics.slantSpread, closeTo(0, 1e-9));
      final q = buildHandProfile([box('a', lean: 0), box('c', lean: 5), box('e', lean: 0), box('o', lean: 5)])!;
      expect(q.metrics.slantSpread, greaterThan(0.1));
    });

    test('a sheet without small letters measures nothing', () {
      expect(buildHandProfile([box('A'), box('B')]), isNull);
      expect(buildHandProfile([box('a'), box('c')]), isNull); // (two is too few to find a size)
    });

    test('size and baseline wander show in the jitter numbers', () {
      final p = buildHandProfile([box('a'), box('c', top: 78), box('e', top: 82, bottom: 102), box('o', top: 80, bottom: 98), box('n')])!;
      expect(p.metrics.sizeJitter, greaterThan(0));
      expect(p.metrics.baselineJitter, greaterThan(0));
    });
  });

  test('writing goes below its text box, above it at the end of the page, and never off the page', () {
    const box = Rect.fromLTWH(40, 700, 200, 50);
    expect(handOrigin(box, 100, pageHeight: 1000), const Offset(40, 758));
    expect(handOrigin(box, 242, pageHeight: 1000), const Offset(40, 758), reason: 'it just fits');
    expect(handOrigin(box, 300, pageHeight: 1000), const Offset(40, 392));
    expect(handOrigin(box, 900, pageHeight: 1000), isNull);
    expect(handOrigin(box, 900), const Offset(40, 758), reason: 'a page without an end has room');
  });

  group('laying text out', () {
    test('the same seed gives the same strokes, another seed another', () {
      final p = sheet();
      WrittenText w(int seed) => HandWriter(p, seed: seed).write('a.c n', width: 400);
      String key(WrittenText t) => [for (final s in t.strokes) for (final o in s.points) '${o.dx.toStringAsFixed(3)},${o.dy.toStringAsFixed(3)}'].join(' ');
      expect(key(w(7)), key(w(7)));
      expect(key(w(7)), isNot(key(w(8))));
    });

    test('golden numbers with no variation: letters are one advance plus the gap apart, scaled to the x-height', () {
      final w = HandWriter(exact(), seed: 3).write('ab');
      expect(w.strokes.length, 2);
      // baseline of line 1 is ascent (1.7) x-heights down: 34 px; letter height 1 x-height = 20 px
      expect(w.strokes[0].points.map((o) => (o.dx, o.dy)).toList(), [(0.0, 34.0), (0.0, 14.0), (10.0, 14.0)]);
      // the second letter starts after 0.5 + 0.15 = 0.65 x-heights = 13 px
      expect(w.strokes[1].points.first.dx, closeTo(13, 1e-9));
      expect(w.width, closeTo(0.5 * 20 * 2 + 0.15 * 20, 1e-9)); // 23
      expect(w.skipped, isEmpty);
    });

    test('the size follows xHeight, and pressure comes along from the samples', () {
      final p = HandProfile(const HandMetrics(xHeight: 20, slantSpread: 0, baselineJitter: 0, sizeJitter: 0), {
        'a': [GlyphSample([HandStroke([0, 0, 0, -1], [10, 200])], 0.5)],
      });
      final w = HandWriter(p, xHeight: 40).write('a');
      expect(w.strokes.single.points[1].dy - w.strokes.single.points[0].dy, -40);
      expect(w.strokes.single.pressures, [10, 200]);
    });

    test('long text wraps at the width, at spaces; the choice does not change the letters', () {
      final p = exact();
      // a word is 0.5 + 0.15 + 0.5 = 1.15 x-heights = 23 px; a space is 0.7 x-heights = 14 px
      final one = HandWriter(p, seed: 1).write('ab ab ab', width: 60);
      final ys = {for (final s in one.strokes) s.points.first.dy};
      expect(ys, {34.0, 34.0 + 2.6 * 20});
      final third = one.strokes[4]; // first stroke of the third word
      expect(third.points.first.dx, 0);
      expect(one.width, closeTo(60, 1e-9));
      // no width: one line
      final flat = HandWriter(p, seed: 1).write('ab ab ab');
      expect({for (final s in flat.strokes) s.points.first.dy}, {34.0});
      expect(flat.width, closeTo(23 * 3 + 14 * 2, 1e-9));
    });

    test('a line break in the text starts a new line, and tabs are spaces', () {
      final w = HandWriter(exact(), seed: 1).write('a\nb\ta');
      expect(w.strokes.map((s) => s.points.first.dy).toList(), [34.0, 34.0 + 52, 34.0 + 52]);
      expect(w.strokes[2].points.first.dx, closeTo((0.5 + 0.7) * 20, 1e-9));
    });

    test('a word longer than the line is kept whole on a line of its own', () {
      final w = HandWriter(exact(), seed: 1).write('a abababab b', width: 40);
      expect(w.strokes.length, 10);
      expect({for (final s in w.strokes) s.points.first.dy}.length, 3);
    });

    test('unknown characters leave a gap and are named; the other case stands in', () {
      final p = exact(extra: {'B': [GlyphSample([HandStroke([0, 0, 0, -1.5, 0.6, -1.5])], 0.6)]});
      final w = HandWriter(p, seed: 1).write('a€b');
      expect(w.skipped, ['€']);
      expect(w.strokes.length, 2);
      // a (0.5) + gap 0.15, then the missing character's 0.6, then b
      expect(w.strokes[1].points.first.dx, closeTo((0.5 + 0.15 + 0.6 + 0.0) * 20 + 0, 1e-9));
      // 'b' is there itself; 'B' is written with the sample of 'b'; but a capital with only a small one stands in the other way too
      final cap = HandWriter(p, seed: 1).write('Bb');
      expect(cap.skipped, isEmpty);
      expect(cap.strokes[0].points[1].dy - cap.strokes[0].points[0].dy, -30);
      final stand = HandWriter(HandProfile(p.metrics, {'a': p.glyphs['a']!}), seed: 1).write('A');
      expect(stand.strokes.length, 1);
      expect(stand.skipped, isEmpty);
    });

    test('with variation the letters differ but stay near the baseline', () {
      final p = sheet();
      final w = HandWriter(p, seed: 5).write('aaaaaaaa');
      final bottoms = [for (final s in w.strokes) s.points.first.dy];
      expect(bottoms.toSet().length, greaterThan(1));
      for (final b in bottoms) {
        expect(b, closeTo(34, 3));
      }
    });
  });

  group('keeping it', () {
    test('JSON round trip keeps every number, the pressure and the metrics', () {
      final p = sheet();
      final back = HandProfile.fromJsonText(p.toJsonText())!;
      expect(back.toJsonText(), p.toJsonText());
      expect(back.glyphs.keys, p.glyphs.keys);
      expect(back.metrics.wordSpacing, p.metrics.wordSpacing);
      expect(back.glyphs['o']!.single.strokes.single.pressure, [90, 120, 150]);
      // and it writes the same from the copy (to the hundredth of a pixel: numbers are kept to four decimals)
      String key(HandProfile h) => HandWriter(h, seed: 2).write('an om').strokes.map((s) => s.points.map((o) => o.dx.toStringAsFixed(2)).join(',')).join('|');
      expect(key(back), key(p));
    });

    test('damaged or foreign text is no profile', () {
      expect(HandProfile.fromJsonText(null), isNull);
      expect(HandProfile.fromJsonText(''), isNull);
      expect(HandProfile.fromJsonText('{"v":99}'), isNull);
      expect(HandProfile.fromJsonText('not json'), isNull);
      expect(HandProfile.fromJsonText('{"v":1,"metrics":3}'), isNull);
    });
  });

  group('the synthetic mark', () {
    test('handStrokes marks every stroke, keeps the name, the pen and the pressure', () {
      final w = HandWriter(sheet(), seed: 1).write('an');
      final strokes = handStrokes(w, origin: const Offset(100, 200), color: const Color(0xFF112233), penWidth: 2.5, author: 'abcdef0123456789:Ana');
      expect(strokes, isNotEmpty);
      for (final s in strokes) {
        expect(s.synthetic, isTrue);
        expect(Author.parse(s.author)!.name, 'Ana');
        expect(Author.parse(s.author)!.id, 'abcdef0123456789');
        expect(s.width, 2.5);
        expect(s.color, const Color(0xFF112233));
        expect(s.brush, penBrushId);
        expect(s.pressures, isNotNull);
      }
      expect(strokes.first.points.first.dx, greaterThanOrEqualTo(100));
      // a person's own line is not synthetic, with or without a name
      expect(DrawingStroke(color: const Color(0xFF000000), width: 2, points: const [Offset.zero], author: 'Ana').synthetic, isFalse);
      expect(DrawingStroke(color: const Color(0xFF000000), width: 2, points: const [Offset.zero]).synthetic, isFalse);
    });

    test('the flag can be set and cleared, and a copy of a synthetic line is synthetic', () {
      final s = DrawingStroke(color: const Color(0xFF000000), width: 2, points: const [Offset.zero, Offset(5, 5)], author: 'Ana');
      s.synthetic = true;
      expect(s.synthetic, isTrue);
      expect(s.author, 'Ana'); // (the name is not touched: the flag is a field of its own)
      expect(s.copyAt(const Offset(1, 1), author: 'Ben').synthetic, isTrue);
      expect(Author.parse(s.copyAt(const Offset(1, 1), author: 'Ben').author)!.name, 'Ben');
      s.synthetic = false;
      expect(s.author, 'Ana');
      expect(s.synthetic, isFalse);
    });

    test('a name with the old mark on it is read as synthetic and the mark is not kept', () {
      final old = DrawingStroke(color: const Color(0xFF000000), width: 2, points: const [Offset.zero], author: Author.markSynthetic('Ana'));
      expect(old.synthetic, isTrue);
      expect(old.author, 'Ana');
      final markOnly = DrawingStroke(color: const Color(0xFF000000), width: 2, points: const [Offset.zero], author: Author.syntheticMark);
      expect(markOnly.synthetic, isTrue);
      expect(markOnly.author, isNull);
      final late = DrawingStroke(color: const Color(0xFF000000), width: 2, points: const [Offset.zero])..author = Author.markSynthetic('Ben');
      expect(late.synthetic, isTrue);
      expect(late.author, 'Ben');
    });

    test('a person with synthetic and written lines is one name in the labels', () {
      final labels = Author.labels(['abcdef0123456789:Ana', Author.markSynthetic('abcdef0123456789:Ana'), null], unknown: '?', unnamed: '-');
      expect(labels.values.toSet(), {'Ana', '?'});
    });

    group('through the database', () {
      setUpAll(AppDatabase.initFfi);
      late Directory dir;
      late Database db;
      late NoteRepository repo;

      setUp(() async {
        dir = await Directory.systemTemp.createTemp('hand_');
        db = await AppDatabase.open(path: '${dir.path}/n.db');
        repo = NoteRepository(db);
      });
      tearDown(() async {
        await db.close();
        await deleteTree(dir);
      });

      test('the mark is saved with the stroke and read back, next to a written one', () async {
        final id = await repo.createNote(title: 'Hand');
        final n = (await repo.loadNote(id))!;
        final made = handStrokes(HandWriter(sheet(), seed: 1).write('an'), origin: const Offset(10, 10), color: const Color(0xFF000000), penWidth: 2, author: 'Ana');
        final own = DrawingStroke(id: 'own', color: const Color(0xFF000000), width: 2, points: const [Offset(0, 0), Offset(9, 9)], author: 'Ana');
        n.strokes[0] = [...made, own];
        await repo.saveNote(n);
        final back = (await repo.loadNote(id))!.strokes[0]!;
        expect(back.length, made.length + 1);
        expect(back.where((s) => s.synthetic).length, made.length);
        expect(back.singleWhere((s) => !s.synthetic).id, 'own');
        expect(back.first.pressures, isNotNull);
        // saved again unchanged, it stays marked
        final again = (await repo.loadNote(id))!;
        await repo.saveNote(again);
        expect((await repo.loadNote(id))!.strokes[0]!.where((s) => s.synthetic).length, made.length);
      });
    });
  });
}
