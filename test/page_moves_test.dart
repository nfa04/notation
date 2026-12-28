// Where what is kept by page number is after pages of a note were moved (lib/core/page_moves.dart): pure.
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/core/page_moves.dart';
import 'package:notes/review/study_material.dart';

/// A move of a note of [count] pages at time [at].
PageMove _move(String id, int at, int count, int? Function(int page) to, {bool live = false}) =>
    PageMove.of(id: id, noteId: 'n', at: at, count: count, page: to, live: live);

PageMove _undo(String id, int at, String of) => PageMove(id: id, noteId: 'n', at: at, undoes: of);

PageMove _insert(String id, int at, int where, {int count = 6}) => _move(id, at, count, (i) => i >= where ? i + 1 : i);
PageMove _delete(String id, int at, int page, {int count = 6}) => _move(id, at, count, (i) => i == page ? null : (i > page ? i - 1 : i));

List<int?> _now(PageMoves moves, {int since = 0, int count = 6}) => [for (var p = 0; p < count; p++) moves.current(p, since)];

void main() {
  test('without moves every page is where it was', () {
    expect(PageMoves.empty.current(3, 0), 3);
    expect(PageMoves.empty.current(null, 0), isNull);
    expect(PageMoves.empty.range(2, 4, 0), (2, 4));
  });

  test('insert, move, delete and arrange', () {
    expect(_now(PageMoves([_insert('a', 10, 0)])), [1, 2, 3, 4, 5, 6]);
    expect(_now(PageMoves([_delete('a', 10, 2)])), [0, 1, null, 2, 3, 4]);
    expect(_now(PageMoves([_move('a', 10, 6, (i) => i == 0 ? 3 : (i <= 3 ? i - 1 : i))])), [3, 0, 1, 2, 4, 5]);
    expect(_now(PageMoves([_move('a', 10, 4, (i) => i >= 4 ? i - 1 : [2, null, 0, 1][i])])), [2, null, 0, 1, 3, 4]);
  });

  test('pages after the ones a move names go by its shift', () {
    expect(PageMoves([_insert('a', 10, 0, count: 2)]).current(40, 0), 41);
    expect(PageMoves([_delete('a', 10, 0, count: 2)]).current(40, 0), 39);
  });

  test('only what was written before a move is moved by it', () {
    final moves = PageMoves([_insert('a', 10, 0)]);
    expect(moves.current(2, 9), 3);
    expect(moves.current(2, 11), 2);
  });

  test('several in a row, in the order they were made whatever the order they come in', () {
    final list = [_insert('a', 10, 0), _delete('b', 20, 3, count: 7), _insert('c', 30, 0)];
    expect(_now(PageMoves(list)), _now(PageMoves(list.reversed)));
    expect(_now(PageMoves(list)), [2, 3, null, 4, 5, 6]);
    // (written between the first and the second)
    expect(PageMoves(list).current(3, 15), isNull);
  });

  test('undo and redo of each, and a deleted page comes back where it was', () {
    for (final move in [_insert('a', 10, 2), _delete('a', 10, 2), _move('a', 10, 6, (i) => i < 6 ? 5 - i : i)]) {
      final after = _now(PageMoves([move]));
      expect(_now(PageMoves([move, _undo('u', 20, 'a')])), [0, 1, 2, 3, 4, 5]);
      expect(_now(PageMoves([move, _undo('u', 20, 'a'), _undo('r', 30, 'u')])), after);
      expect(_now(PageMoves([move, _undo('u', 20, 'a'), _undo('r', 30, 'u'), _undo('v', 40, 'r')])), [0, 1, 2, 3, 4, 5]);
    }
  });

  test('what was written on a page that was put in goes when that is taken back, and comes again with it', () {
    final insert = _insert('a', 10, 2);
    expect(PageMoves([insert, _undo('u', 20, 'a')]).current(2, 15), isNull);
    expect(PageMoves([insert, _undo('u', 20, 'a'), _undo('r', 30, 'u')]).current(2, 15), 2);
  });

  test('a move that takes back one that has not come does nothing', () {
    expect(PageMoves([_undo('u', 20, 'gone')]).current(2, 0), 2);
  });

  test('a change of a live session that another device of the person wrote down too counts once', () {
    final mine = _insert('a', 1000000, 0);
    final live = _insert('b', 1000500, 0, count: 6);
    final twice = PageMoves([mine, _move('b', 1000500, 6, (i) => i + 1, live: true)]);
    expect(twice.current(2, 0), 3);
    // (two changes the person made themselves are two, also when they are the same)
    expect(PageMoves([mine, live]).current(2, 0), 4);
  });

  test('what is in force since a time leaves out what was taken back', () {
    final moves = PageMoves([_insert('a', 10, 0), _insert('b', 30, 0), _undo('u', 40, 'b'), _delete('c', 50, 1, count: 8)]);
    expect([for (final m in moves.inForceSince(20)) m.id], ['c']);
    expect([for (final m in moves.inForceSince(0)) m.id], ['a', 'c']);
  });

  test('a run of pages: a page put in among them is part of it, one taken far away is not', () {
    expect(PageMoves([_insert('a', 10, 0, count: 12)]).range(2, 4, 0), (3, 5));
    expect(PageMoves([_insert('a', 10, 3, count: 12)]).range(2, 4, 0), (2, 5));
    expect(PageMoves([_move('a', 10, 12, (i) => i == 3 ? 11 : (i > 3 && i <= 11 ? i - 1 : i))]).range(2, 4, 0), (2, 3));
    expect(PageMoves([_delete('a', 10, 3, count: 12)]).range(2, 4, 0), (2, 3));
    expect(PageMoves([_delete('a', 10, 3, count: 12)]).range(3, 3, 0), isNull);
    expect(PageMoves([_delete('a', 10, 3, count: 12), _undo('u', 20, 'a')]).range(2, 4, 0), (2, 4));
  });

  test('a move survives JSON, and what is not one is refused', () {
    final m = _delete('a', 10, 2);
    final back = PageMove.fromJson('a', 'n', 10, m.dataJson())!;
    expect(back.to, m.to);
    expect(back.delta, m.delta);
    expect(PageMove.fromJson('u', 'n', 10, _undo('u', 10, 'a').dataJson())!.undoes, 'a');
    for (final bad in [null, const {}, const {'to': [-1], 'd': 0}, const {'to': [0], 'd': 'x'}, const {'u': 3}]) {
      expect(PageMove.fromJson('a', 'n', 1, bad), isNull, reason: '$bad');
    }
  });

  test('a voided move never happened, for anything, also what was written after it', () {
    final moves = PageMoves([_insert('a', 10, 0), const PageMove(id: 'x', noteId: 'n', at: 30, voids: 'a'), _undo('u', 20, 'a')]);
    expect([moves.current(2, 0), moves.current(2, 15), moves.current(2, 40)], [2, 2, 2]);
    expect(PageMove.fromJson('x', 'n', 1, const {'x': 'a'})!.voids, 'a');
    expect(const PageMove(id: 'x', noteId: 'n', at: 1, voids: 'a').dataJson(), {'x': 'a'});
  });

  test('the moves a note does not have any more are told from where its things are now', () {
    final moves = PageMoves([_insert('a', 10, 0), _insert('b', 20, 0, count: 7)]);
    List<String> lost(Map<String, int> now, int count) => [for (final m in moves.lost(here: {'s': 3, 't': 5}, now: now, hereCount: 8, nowCount: count)) m.id];
    expect(lost({'s': 3, 't': 5}, 8), isEmpty);
    expect(lost({'s': 2, 't': 4}, 7), ['b']);
    expect(lost({'s': 1, 't': 3}, 6), ['a', 'b']);
    // (nothing on the pages: by how many pages there are)
    expect([for (final m in moves.lost(here: {}, now: {}, hereCount: 8, nowCount: 6)) m.id], ['a', 'b']);
    expect(moves.lost(here: {}, now: {}, hereCount: 8, nowCount: 8), isEmpty);
  });

  test('pages of two orders are matched by what they are, blank ones in turn', () {
    final to = pageMapBetween(['a', null, 'b'], ['b', 'new', 'a', null]);
    expect([to(0), to(1), to(2), to(3)], [2, 3, 0, 4]);
  });

  test('a study part keeps where it was, so that it can be told twice', () {
    const unit = StudyUnit(id: 'n#0', noteId: 'n', title: 'Cells', fromPage: 3, toPage: 5, minutes: 10, base: (2, 4, 0));
    final back = StudyUnit.fromJson(unit.toJson())!;
    expect(back.base, (2, 4, 0));
    expect(back.copyWith(title: 'x').base, (2, 4, 0));
    expect(StudyUnit.fromJson({...unit.toJson()}..remove('base'))!.base, isNull);
  });
}
