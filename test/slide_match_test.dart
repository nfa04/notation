// Which slide of a corrected file is which, and what the pages of the note are after it (invented slides).
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/pdf/slide_match.dart';
import 'package:notes/pdf/slide_replace.dart';
import 'package:notes/core/page_moves.dart';

// (words without digits, none shared between slides: lines that differ only in their numbers count as one footer)
String _w(int i, String stem) => '$stem${String.fromCharCodes([97 + i % 26, 97 + i ~/ 26 % 26])}';

String _slide(int i, [String extra = '']) =>
    '${_w(i, 'topic')} ${_w(i, 'part')}\n${_w(i, 'keeps')} ${_w(i, 'items')} ${_w(i, 'ordered')} ${_w(i, 'before')} ${_w(i, 'others')}\n${_w(i, 'worst')} ${_w(i, 'case')} ${_w(i, 'grows')} ${_w(i, 'slowly')} $extra';

List<SlidePage> _deck(List<String> texts) => [for (final t in texts) SlidePage(t)];

List<int?> _to(SlideMatching m) => [for (final o in m.old) o.to];

/// A picture with dark bars at [bars] (columns), four bytes a pixel.
Uint8List _picture(List<int> bars) {
  final out = Uint8List(slidePrintWidth * slidePrintHeight * 4)..fillRange(0, slidePrintWidth * slidePrintHeight * 4, 255);
  for (var y = 0; y < slidePrintHeight; y++) {
    for (final x in bars) {
      final at = (y * slidePrintWidth + x) * 4;
      out[at] = out[at + 1] = out[at + 2] = 0;
    }
  }
  return out;
}

void main() {
  test('slides put in and taken out leave the others where they belong', () {
    final old = [for (var i = 0; i < 8; i++) _slide(i)];
    final now = [old[0], old[1], _slide(20), old[2], old[4], old[5], old[6], old[7], _slide(21)];
    final m = matchSlides(_deck(old), _deck(now));
    expect(_to(m), [0, 1, 3, null, 4, 5, 6, 7]);
    expect(m.isNew, [false, false, true, false, false, false, false, false, true]);
    expect(m.old[0].sure, SlideSure.same);
  });

  test('a slide that moved is found where it went', () {
    final old = [for (var i = 0; i < 8; i++) _slide(i)];
    final now = [old[0], old[2], old[3], old[4], old[5], old[1], old[6], old[7]];
    expect(_to(matchSlides(_deck(old), _deck(now))), [0, 5, 1, 2, 3, 4, 6, 7]);
  });

  test('a reworded slide is changed, one rewritten is not matched', () {
    final old = [for (var i = 0; i < 6; i++) _slide(i)];
    final now = [...old]
      ..[2] = _slide(2, 'on average')
      ..[4] = _slide(30);
    final m = matchSlides(_deck(old), _deck(now));
    expect(m.old[2].to, 2);
    expect(m.old[2].sure, SlideSure.changed);
    expect(m.old[4].to, isNull);
    expect(m.isNew[4], isTrue);
  });

  test('repeated titles are told apart by what is around them', () {
    const agenda = 'Agenda of the lecture\nsorting heaps graphs hashing trees queues';
    final old = [agenda, _slide(0), _slide(1), agenda, _slide(2), agenda];
    final now = [agenda, _slide(0), _slide(1), _slide(9), agenda, _slide(2), agenda];
    expect(_to(matchSlides(_deck(old), _deck(now))), [0, 1, 2, 4, 5, 6]);
  });

  test('footers with numbers and dates do not make slides differ', () {
    String page(int i, int number, String date) => '${_slide(i)}\nAlgorithms 1 · $date\n$number / 40';
    final old = [for (var i = 0; i < 7; i++) page(i, i + 1, '12.03.2025')];
    final now = [page(0, 1, '19.03.2026'), page(50, 2, '19.03.2026'), for (var i = 1; i < 7; i++) page(i, i + 2, '19.03.2026')];
    final m = matchSlides(_deck(old), _deck(now));
    expect(_to(m), [0, 2, 3, 4, 5, 6, 7]);
    expect([for (final o in m.old) o.sure], everyElement(SlideSure.same));
  });

  test('steps of one slide saved as pages share it, and only one is it', () {
    const one = 'Merge sort splits the list', two = 'Merge sort splits the list\nthen sorts both halves', three = '$two\nand merges them again';
    final old = [_slide(0), one, two, three, _slide(1)];
    final m = matchSlides(_deck(old), _deck([_slide(0), three, _slide(1)]));
    expect(m.old[3].to, 1);
    expect([m.old[1].to, m.old[2].to], [1, 1]);
    expect(m.old.where((o) => o.to == 1 && !o.step), hasLength(1));
    final split = matchSlides(_deck([_slide(0), three, _slide(1)]), _deck(old));
    expect(split.old[1].to, 3);
    expect(split.isNew.where((n) => n), hasLength(2));
  });

  test('scans are matched by their pictures', () {
    final pictures = [_picture([2, 3]), _picture([7, 12]), _picture([14]), _picture([5, 9, 13])];
    List<SlidePage> deck(List<int> order) => [for (final i in order) SlidePage('', slidePrint(pictures[i]))];
    final m = matchSlides(deck([0, 1, 2]), deck([0, 3, 1, 2]));
    expect(_to(m), [0, 2, 3]);
    expect(m.isNew, [false, true, false, false]);
  });

  test('empty files and empty pages', () {
    expect(matchSlides(const [], const []).old, isEmpty);
    expect(matchSlides(const [], _deck([_slide(0)])).isNew, [true]);
    expect(_to(matchSlides(_deck([_slide(0)]), const [])), [null]);
    expect(matchSlides(_deck(['', '']), _deck([''])).old, hasLength(2));
  });

  test('300 slides against 300', () {
    final old = [for (var i = 0; i < 300; i++) _slide(i)];
    final now = [...old]..insert(100, _slide(400));
    now.removeLast();
    final watch = Stopwatch()..start();
    final m = matchSlides(_deck(old), _deck(now));
    watch.stop();
    expect(watch.elapsedMilliseconds, lessThan(1000));
    expect(m.old[99].to, 99);
    expect(m.old[100].to, 101);
    expect(m.old[299].to, isNull);
  });

  test('the pages of the note: notebook pages and kept old slides stay after the slide they followed', () {
    // slides 0, a notebook page, 1 (gone, written on), 2, 3 (gone, empty), and a page of another file
    final plan = planReplacement(count: 6, slideOf: {0: 0, 2: 1, 3: 2, 4: 3}, choice: [0, null, 2, null], stuff: {2}, slides: 4);
    expect(plan.items, [(slide: 0, page: null), (slide: null, page: 1), (slide: null, page: 2), (slide: 1, page: null), (slide: 2, page: null), (slide: 3, page: null), (slide: null, page: 5)]);
    expect([for (var k = 0; k < 7; k++) plan.page(k)], [0, 1, 2, 4, null, 6, 7]);
    expect(plan.keptOld, [2]);
  });

  test('a slide taken out of the note does not come back', () {
    final plan = planReplacement(count: 2, slideOf: {0: 0, 1: 2}, choice: [0, 1, 2], stuff: {}, slides: 3);
    expect(plan.items, [(slide: 0, page: null), (slide: 2, page: null)]);
  });

  test('two steps made into one page are two again when it is taken back', () {
    int? both(int p) => p < 2 ? 0 : p - 1;
    final made = PageMove.of(id: 'a', noteId: 'n', at: 10, count: 3, page: both);
    const back = PageMove(id: 'b', noteId: 'n', at: 20, undoes: 'a');
    expect(PageMoves([made]).current(1, 5), 0);
    expect(PageMoves([made, back]).current(1, 5), 1);
    expect(PageMoves([made, back, const PageMove(id: 'c', noteId: 'n', at: 30, undoes: 'b')]).current(1, 5), 0);
  });
}
