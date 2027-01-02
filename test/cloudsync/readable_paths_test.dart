import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/cloudsync/readable_paths.dart';
import 'package:notes/devicesync/sync_library.dart';

SyncFolder folder(String id, String name, [String? parent]) => SyncFolder(id, parent, name, null, 0, 1);
SyncNote note(String id, [String? folderId, bool locked = false, int? deletedAt]) => SyncNote(id, 1, 1, folderId, false, deletedAt, locked: locked);

ReadablePaths build(List<SyncFolder> folders, List<SyncNote> notes, Map<String, String> titles) => ReadablePaths.compute(folders: folders, notes: notes, titles: titles);

String clean(String s, {String fallback = 'Untitled', int max = 100}) => ReadablePaths.cleanName(s, fallback: fallback, maxUnits: max);

void main() {
  group('paths', () {
    test('nesting, top level notes and folder paths', () {
      final p = build([folder('f1', 'Biology'), folder('f2', 'Cells', 'f1')], [note('n1', 'f2'), note('n2'), note('n3', 'f1')], {'n1': 'Cell structure', 'n2': 'Inbox', 'n3': 'Plants'});
      expect(p.notes['n1'], 'Biology/Cells/Cell structure.$noteFileExtension');
      expect(p.notes['n2'], 'Inbox.$noteFileExtension');
      expect(p.notes['n3'], 'Biology/Plants.$noteFileExtension');
      expect(p.folders, {'f1': 'Biology', 'f2': 'Biology/Cells'});
    });

    test('a missing parent or a missing folder puts things at the top', () {
      final p = build([folder('f2', 'Orphan', 'gone')], [note('n1', 'f2'), note('n2', 'nofolder')], {'n1': 'A', 'n2': 'B'});
      expect(p.folders['f2'], 'Orphan');
      expect(p.notes['n1'], 'Orphan/A.$noteFileExtension');
      expect(p.notes['n2'], 'B.$noteFileExtension');
    });

    test('a cycle is cut at the smallest id, the same whichever way the list is ordered', () {
      final fs = [folder('b', 'B', 'a'), folder('a', 'A', 'b'), folder('c', 'C', 'b')];
      final p1 = build(fs, [note('n', 'c')], {'n': 'x'});
      final p2 = build(fs.reversed.toList(), [note('n', 'c')], {'n': 'x'});
      expect(p1.folders, {'a': 'A', 'b': 'A/B', 'c': 'A/B/C'});
      expect(p2.folders, p1.folders);
      expect(p2.notes, p1.notes);
      expect(build([folder('s', 'Self', 's')], [], {}).folders['s'], 'Self');
    });

    test('locked and trashed notes get no path', () {
      final p = build([], [note('a', null, true), note('b', null, false, 5), note('c')], {'a': 'A', 'b': 'B', 'c': 'C'});
      expect(p.notes, {'c': 'C.$noteFileExtension'});
    });

    test('a note without a title is Untitled, a folder with an empty name is Folder', () {
      final p = build([folder('f', '  ')], [note('n', 'f'), note('m', 'f')], {'n': '  '});
      expect(p.folders['f'], 'Folder');
      expect(p.notes['m'], 'Folder/Untitled.$noteFileExtension');
      expect(p.notes['n'], 'Folder/Untitled (2).$noteFileExtension');
    });
  });

  group('cleanName', () {
    test('illegal characters are replaced', () {
      expect(clean(r'a/b\c:d*e?f"g<h>i|j'), 'a_b_c_d_e_f_g_h_i_j');
    });
    test('control and invisible characters go, whitespace collapses, ends are trimmed', () {
      expect(clean('a\u200bb\u202ec\ufeffd'), 'abcd');
    });
    test('hash and percent become underscores, for every provider', () {
      expect(clean('C# basics'), 'C_ basics');
      expect(clean('100% sure'), '100_ sure');
    });
    test('a leading tilde is escaped and _vti_ goes from anywhere, in any case', () {
      expect(clean('~\$draft'), '_~\$draft');
      expect(clean('~notes'), '_~notes');
      expect(clean('a_VTI_b'), 'a_vti-b');
      expect(clean('a#vti#b'), 'a_vti-b');
      expect(clean('_vti_'), '_vti-');
    });
    test('reserved names are escaped in any case, also COM0 and LPT0 and desktop.ini', () {
      expect(clean('com0'), '_com0');
      expect(clean('LPT0.txt'), '_LPT0.txt');
      expect(clean('Desktop.INI'), '_Desktop.INI');
      expect(clean('.lock'), '_.lock');
      expect(clean('NUL'), '_NUL');
      expect(clean('desktop.ini notes'), 'desktop.ini notes');
    });
    test('trailing dots and spaces are stripped', () {
      expect(clean('Chapter 1. . '), 'Chapter 1');
      expect(clean('...', fallback: 'Folder'), 'Folder');
    });
    test('names that start with a dot are escaped, also the bookkeeping folder in any case', () {
      expect(clean('.hidden'), '_.hidden');
      expect(clean('.notation-sync'), '_.notation-sync');
      expect(clean('.NOTATION-SYNC'), '_.NOTATION-SYNC');
      expect(clean('..'), 'Untitled');
      final p = build([folder('f', '.Notation-Sync')], [note('n', 'f'), note('m')], {'n': '.notation-sync', 'm': '.x'});
      expect(p.folders['f'], '_.Notation-Sync');
      expect(p.notes['n'], '_.Notation-Sync/_.notation-sync.$noteFileExtension');
      expect(p.notes['m'], '_.x.$noteFileExtension');
      for (final v in [...p.notes.values, ...p.folders.values]) {
        expect(v.split('/').first.startsWith('.'), isFalse);
      }
    });
    test('Windows device names, with or without extension', () {
      for (final n in ['CON', 'con', 'PRN', 'AUX', 'NUL', 'COM0', 'COM1', 'com9', 'LPT1', 'LPT9', 'CON.txt', 'nul.tar.gz', 'CON .x']) {
        expect(clean(n).startsWith('_'), isTrue, reason: n);
      }
      for (final n in ['CONSOLE', 'COM10', 'my CON', 'LPT']) {
        expect(clean(n), n);
      }
      final p = build([], [note('n')], {'n': 'aux'});
      expect(p.notes['n'], '_aux.$noteFileExtension');
    });
    test('long names are cut, and never in the middle of an emoji', () {
      final long = 'a' * 150;
      expect(clean(long).length, 100);
      // 99 letters then an emoji: the emoji straddles the cut at 100 units.
      final s = '${'a' * 99}\u{1F600}\u{1F600}';
      final c = clean(s);
      expect(c, 'a' * 99);
      final s2 = '${'a' * 98}\u{1F600}\u{1F600}';
      expect(clean(s2), '${'a' * 98}\u{1F600}');
      for (final u in clean(s2).codeUnits.indexed) {
        if (u.$2 >= 0xD800 && u.$2 <= 0xDBFF) expect(u.$1 + 1 < clean(s2).length, isTrue);
      }
      // A cut that leaves a trailing space is trimmed.
      expect(clean('${'a' * 99} bbb'), 'a' * 99);
    });
    test('the whole path stays short, also in a deep tree', () {
      final fs = <SyncFolder>[];
      String? parent;
      for (var i = 0; i < 12; i++) {
        fs.add(folder('f${i.toString().padLeft(2, '0')}', 'F' * 120, parent));
        parent = 'f${i.toString().padLeft(2, '0')}';
      }
      final p = build(fs, [note('n', parent)], {'n': 'T' * 300});
      expect(p.notes['n']!.length <= ReadablePaths.maxPath + 12, isTrue, reason: '${p.notes['n']!.length}');
      for (final seg in p.notes['n']!.split('/')) {
        expect(seg.length <= 105, isTrue);
      }
    });
    test('a title that already ends in the extension is not doubled', () {
      final p = build([], [note('a'), note('b')], {'a': 'Plan.$noteFileExtension', 'b': 'Plan'});
      expect(p.notes['a'], 'Plan.$noteFileExtension');
      expect(p.notes['b'], 'Plan (2).$noteFileExtension');
    });
  });

  group('clashes', () {
    test('the smaller id keeps the plain name whatever the input order', () {
      final ns = [note('c'), note('a'), note('b')];
      final t = {'a': 'Same', 'b': 'same', 'c': 'SAME'};
      final p1 = build([], ns, t);
      final p2 = build([], ns.reversed.toList(), t);
      expect(p1.notes, {'a': 'Same.$noteFileExtension', 'b': 'same (2).$noteFileExtension', 'c': 'SAME (3).$noteFileExtension'});
      expect(p2.notes, p1.notes);
    });
    test('folders clash by case, not across parents', () {
      final p = build([folder('z', 'Maths'), folder('y', 'maths'), folder('x', 'Maths', 'z')], [note('n', 'y'), note('m', 'x')], {'n': 'A', 'm': 'A'});
      expect(p.folders, {'y': 'maths', 'z': 'Maths (2)', 'x': 'Maths (2)/Maths'});
      expect(p.notes['n'], 'maths/A.$noteFileExtension');
      expect(p.notes['m'], 'Maths (2)/Maths/A.$noteFileExtension');
    });
    test('a suffix never lands on a name that is taken', () {
      final p = build([], [note('1'), note('2'), note('3')], {'1': 'A', '2': 'A', '3': 'A (2)'});
      expect(p.notes.values.toSet().length, 3);
      expect(p.notes['1'], 'A.$noteFileExtension');
      expect(p.notes['2'], 'A (2).$noteFileExtension');
    });
    test('a folder named like a note file clashes with it', () {
      final p = build([folder('b', 'X.$noteFileExtension')], [note('a')], {'a': 'X.$noteFileExtension'});
      expect(p.notes['a'], 'X.$noteFileExtension');
      expect(p.folders['b'], 'X.$noteFileExtension (2)');
    });
  });

  group('planMoves', () {
    ReadablePaths paths(Map<String, String> notes, [Map<String, String> folders = const {}]) => ReadablePaths(notes, folders);

    test('nothing changed, nothing moved; new and gone notes are not moves', () {
      expect(ReadablePaths.planMoves(paths({'a': 'A.$noteFileExtension'}), paths({'a': 'A.$noteFileExtension'})), isEmpty);
      expect(ReadablePaths.planMoves(paths({'a': 'A.$noteFileExtension'}), paths({'b': 'B.$noteFileExtension'})), isEmpty);
    });
    test('a renamed note is one move', () {
      final m = ReadablePaths.planMoves(paths({'a': 'F/A.$noteFileExtension'}, {'f': 'F'}), paths({'a': 'F/B.$noteFileExtension'}, {'f': 'F'}));
      expect(m, [const PathMove('F/A.$noteFileExtension', 'F/B.$noteFileExtension', id: 'a')]);
    });
    test('a note moved to another folder is one move', () {
      final m = ReadablePaths.planMoves(paths({'a': 'F/A.$noteFileExtension'}), paths({'a': 'G/A.$noteFileExtension'}));
      expect(m, [const PathMove('F/A.$noteFileExtension', 'G/A.$noteFileExtension', id: 'a')]);
    });
    test('a renamed folder is one directory move, whatever it holds', () {
      final before = paths({'a': 'F/A.$noteFileExtension', 'b': 'F/S/B.$noteFileExtension', 'c': 'Z.$noteFileExtension'}, {'f': 'F', 's': 'F/S'});
      final after = paths({'a': 'G/A.$noteFileExtension', 'b': 'G/S/B.$noteFileExtension', 'c': 'Z.$noteFileExtension'}, {'f': 'G', 's': 'G/S'});
      expect(ReadablePaths.planMoves(before, after), [const PathMove('F', 'G', id: 'f', isDirectory: true)]);
    });
    test('a folder moved under another is one directory move', () {
      final before = paths({'a': 'F/A.$noteFileExtension'}, {'f': 'F', 'p': 'P'});
      final after = paths({'a': 'P/F/A.$noteFileExtension'}, {'f': 'P/F', 'p': 'P'});
      expect(ReadablePaths.planMoves(before, after), [const PathMove('F', 'P/F', id: 'f', isDirectory: true)]);
    });
    test('a renamed folder whose note was also renamed falls back to file moves', () {
      final before = paths({'a': 'F/A.$noteFileExtension', 'b': 'F/B.$noteFileExtension'}, {'f': 'F'});
      final after = paths({'a': 'G/A.$noteFileExtension', 'b': 'G/C.$noteFileExtension'}, {'f': 'G'});
      final m = ReadablePaths.planMoves(before, after);
      expect(m, [const PathMove('F/A.$noteFileExtension', 'G/A.$noteFileExtension', id: 'a'), const PathMove('F/B.$noteFileExtension', 'G/C.$noteFileExtension', id: 'b')]);
    });
    test('swapping two titles goes through a temporary name', () {
      final m = ReadablePaths.planMoves(paths({'a': 'A.$noteFileExtension', 'b': 'B.$noteFileExtension'}), paths({'a': 'B.$noteFileExtension', 'b': 'A.$noteFileExtension'}));
      expect(m.length, 3);
      expect(_simulate({'A.$noteFileExtension': 'a', 'B.$noteFileExtension': 'b'}, m), {'B.$noteFileExtension': 'a', 'A.$noteFileExtension': 'b'});
      expect(m.any((x) => x.to.contains('.moving-') || x.from.contains('.moving-')), isTrue);
    });
    test('a three-way rotation is carried out safely', () {
      final m = ReadablePaths.planMoves(
          paths({'a': 'A.$noteFileExtension', 'b': 'B.$noteFileExtension', 'c': 'C.$noteFileExtension'}), paths({'a': 'B.$noteFileExtension', 'b': 'C.$noteFileExtension', 'c': 'A.$noteFileExtension'}));
      expect(_simulate({'A.$noteFileExtension': 'a', 'B.$noteFileExtension': 'b', 'C.$noteFileExtension': 'c'}, m), {'B.$noteFileExtension': 'a', 'C.$noteFileExtension': 'b', 'A.$noteFileExtension': 'c'});
    });
    test('a title taken over by another note: the one that vacates goes first', () {
      final m = ReadablePaths.planMoves(paths({'a': 'A.$noteFileExtension', 'b': 'B.$noteFileExtension'}), paths({'a': 'C.$noteFileExtension', 'b': 'A.$noteFileExtension'}));
      expect(m, [const PathMove('A.$noteFileExtension', 'C.$noteFileExtension', id: 'a'), const PathMove('B.$noteFileExtension', 'A.$noteFileExtension', id: 'b')]);
    });
    test('a case-only rename goes through a temporary name', () {
      final m = ReadablePaths.planMoves(paths({'a': 'abc.$noteFileExtension'}), paths({'a': 'ABC.$noteFileExtension'}));
      expect(m.length, 2);
      expect(m.last, const PathMove('abc.$noteFileExtension.moving-a', 'ABC.$noteFileExtension', id: 'a'));
      expect(_simulate({'abc.$noteFileExtension': 'a'}, m), {'ABC.$noteFileExtension': 'a'});
    });
    test('a file moved into a folder that another move creates waits for the folder', () {
      // Folder F is renamed to G (a directory move) and a note that was elsewhere lands in G.
      final before = paths({'a': 'F/A.$noteFileExtension', 'x': 'X.$noteFileExtension'}, {'f': 'F'});
      final after = paths({'a': 'G/A.$noteFileExtension', 'x': 'G/X.$noteFileExtension'}, {'f': 'G'});
      final m = ReadablePaths.planMoves(before, after);
      expect(m.first, const PathMove('F', 'G', id: 'f', isDirectory: true));
      expect(m.last, const PathMove('X.$noteFileExtension', 'G/X.$noteFileExtension', id: 'x'));
    });
    test('the order does not depend on map order', () {
      final b1 = paths({'a': 'A.$noteFileExtension', 'b': 'B.$noteFileExtension', 'c': 'C.$noteFileExtension'});
      final b2 = paths({'c': 'C.$noteFileExtension', 'b': 'B.$noteFileExtension', 'a': 'A.$noteFileExtension'});
      final a1 = paths({'a': 'B.$noteFileExtension', 'b': 'C.$noteFileExtension', 'c': 'A.$noteFileExtension'});
      final a2 = paths({'b': 'C.$noteFileExtension', 'c': 'A.$noteFileExtension', 'a': 'B.$noteFileExtension'});
      expect(ReadablePaths.planMoves(b1, a1), ReadablePaths.planMoves(b2, a2));
    });
  });
}

/// Carries out the moves on a pretend folder (path to note id) and fails the test when one lands on something that is still there or moves
/// something that is not there.
Map<String, String> _simulate(Map<String, String> start, List<PathMove> moves) {
  final fs = Map<String, String>.from(start);
  for (final m in moves) {
    final v = fs.remove(m.from);
    expect(v, isNotNull, reason: 'nothing at ${m.from}');
    expect(fs.keys.map((k) => k.toLowerCase()).contains(m.to.toLowerCase()), isFalse, reason: '${m.to} is taken');
    fs[m.to] = v!;
  }
  return fs;
}
