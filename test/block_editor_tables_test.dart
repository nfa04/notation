import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/block_editor/block_editor.dart';
import 'package:notes/markdown/live_markdown.dart';
import 'package:notes/markdown/markdown_parser.dart';
import 'package:notes/markdown/markdown_table.dart';
import 'package:notes/markdown/markdown_view.dart';
import 'package:notes/markdown/writing_shortcuts.dart';

TextEditingValue _at(String text, int caret) => TextEditingValue(text: text, selection: TextSelection.collapsed(offset: caret));

const _plain = '| A | B |\n| --- | --- |\n| 1 | 2 |\n| 3 | 4 |';

void main() {
  group('CSV and TSV in', () {
    test('tab separated cells from a spreadsheet become a table', () {
      final v = pastedAsTable(_at('before\n\nafter', 7), 'Name\tQty\nApple\t3\nPear\t5\n')!;
      expect(v.text, 'before\n\n| Name | Qty |\n| --- | --- |\n| Apple | 3 |\n| Pear | 5 |\n\nafter');
      expect(parseMarkdown(v.text).where((b) => b.type == MdBlockType.table), hasLength(1));
    });

    test('comma separated text with quotes, doubled quotes and line breaks inside a cell', () {
      final rows = parseDelimited('a,b,c\n"x, y","say ""hi""","two\nlines"')!;
      expect(rows, [
        ['a', 'b', 'c'],
        ['x, y', 'say "hi"', 'two lines'],
      ]);
    });

    test('semicolon separated (Excel in many countries)', () {
      expect(parseDelimited('a;b;c\n1;2;3'), [
        ['a', 'b', 'c'],
        ['1', '2', '3'],
      ]);
    });

    test('ordinary writing with commas stays text', () {
      expect(parseDelimited('Hello, world'), isNull);
      expect(parseDelimited('Smith, John\nDoe, Jane'), isNull);
      expect(parseDelimited('one line\twith a tab'), isNull);
      expect(parseDelimited('a,b,c\n1,2'), isNull); // not the same number of cells in each row
      expect(pastedAsTable(_at('x', 1), 'just words'), isNull);
    });

    test('pipes in a cell are escaped and a pasted table gets a separator line', () {
      final v = pastedAsTable(_at('', 0), 'a|b\tc\n1\t2')!;
      expect(v.text, startsWith(r'| a\|b | c |'));
      expect(parseTableText(v.text), [
        ['a|b', 'c'],
        ['1', '2'],
      ]);
    });

    test('into a table: cells go from the caret cell on, and rows and columns are added where it runs over', () {
      // the caret in row 1, column 0 ("1")
      final at = _plain.indexOf('| 1 |') + 2;
      final v = pastedAsTable(_at(_plain, at), 'x\ty\tz\nu\tv\tw\ns\tt\tr')!;
      expect(parseTableText(v.text), [
        ['A', 'B', ''],
        ['x', 'y', 'z'],
        ['u', 'v', 'w'],
        ['s', 't', 'r'],
      ]);
      expect(tableAt(v.text, v.selection.start), isNotNull);
    });

    test('into a table: a column of lines fills down, one value pastes as text', () {
      final at = _plain.indexOf('| 2 |') + 2;
      expect(parseTableText(pastedAsTable(_at(_plain, at), 'p\nq')!.text), [
        ['A', 'B'],
        ['1', 'p'],
        ['3', 'q'],
      ]);
      expect(pastedAsTable(_at(_plain, at), 'one'), isNull);
    });

    test('a page of HTML is left to the HTML reader (no new table made here)', () {
      expect(pastedAsTable(_at('', 0), 'a\tb\n1\t2', intoOnly: true), isNull);
    });
  });

  group('TSV out', () {
    test('the whole table, and rows of it, come out tab separated', () {
      expect(tableCopyText(_plain, TextSelection(baseOffset: 0, extentOffset: _plain.length)), 'A\tB\n1\t2\n3\t4');
      final from = _plain.indexOf('| 1 |'), to = _plain.length;
      expect(tableCopyText(_plain, TextSelection(baseOffset: from, extentOffset: to)), '1\t2\n3\t4');
    });

    test('cells across a row; one cell is an ordinary copy', () {
      final a = _plain.indexOf('| 1 |') + 2, b = _plain.indexOf('| 4 |') + 3;
      expect(tableCopyText(_plain, TextSelection(baseOffset: a, extentOffset: b)), '1\t2\n3\t4');
      final one = _plain.indexOf('| 1 |') + 1;
      expect(tableCopyText(_plain, TextSelection(baseOffset: one, extentOffset: one + 3)), isNull);
      expect(tableCopyText('plain words', const TextSelection(baseOffset: 0, extentOffset: 5)), isNull);
    });

    test('text around the table stays; what is copied pastes back as the same cells', () {
      const doc = 'Intro\n\n$_plain\n\nOutro';
      final out = tableCopyText(doc, TextSelection(baseOffset: 0, extentOffset: doc.length))!;
      expect(out, 'Intro\n\nA\tB\n1\t2\n3\t4\n\nOutro');
      expect(parseDelimited('A\tB\n1\t2\n3\t4'), parseTableText(_plain));
    });
  });

  group('column widths', () {
    test('a table without widths is as before: the usual --- says none', () {
      expect(columnWidths('| --- | :-: |'), isNull);
      expect(columnWidths('|---|---|'), isNull);
      expect(columnWidths('| ------ | ------ |'), isNull); // (padded by another program)
      expect(parseMarkdown(_plain).single.widths, isEmpty);
    });

    test('widths are written in the separator line, read back, and any reader still sees a table', () {
      final text = tableText(parseTableText(_plain)!, aligns: const ['', 'right'], widths: const [8, 12.5]);
      final sep = text.split('\n')[1];
      expect(tableSeparator.hasMatch(sep), isTrue);
      expect(columnWidths(sep), [8, 12.5]);
      expect(columnAligns(sep), ['', 'right']);
      final block = parseMarkdown(text).single;
      expect(block.type, MdBlockType.table);
      expect(block.widths, [8, 12.5]);
      expect(block.aligns, ['', 'right']);
      expect(parseTableText(text), parseTableText(_plain));
    });

    test('widths stay through editing the table (rows, columns, paste)', () {
      final text = tableText(parseTableText(_plain)!, widths: const [6, 9]);
      final caret = text.indexOf('| 1 |') + 2;
      final more = editTable(_at(text, caret), TableAction.columnRight)!;
      expect(columnWidths(more.text.split('\n')[1]), [6, newColumnEm, 9]);
      final fewer = editTable(_at(more.text, more.selection.start), TableAction.deleteColumn)!;
      expect(columnWidths(fewer.text.split('\n')[1]), [6, 9]);
      final row = editTable(_at(text, caret), TableAction.rowBelow)!;
      expect(columnWidths(row.text.split('\n')[1]), [6, 9]);
      final pasted = pastedAsTable(_at(text, caret), 'a\tb\tc')!;
      expect(columnWidths(pasted.text.split('\n')[1]), [6, 9, newColumnEm]);
    });

    test('setColumnWidths changes only the separator line and keeps the caret', () {
      final v = setColumnWidths(_at('Intro\n\n$_plain\n\nOutro', 'Intro\n\n$_plain\n\n'.length + 3), 7, const [7, 11])!;
      final lines = v.text.split('\n');
      expect(columnWidths(lines[3]), [7, 11]);
      expect(lines[2], '| A | B |');
      expect(lines.sublist(4, 6), ['| 1 | 2 |', '| 3 | 4 |']);
      expect(v.text.substring(v.selection.start), 'ro');
      expect(setColumnWidths(_at('no table', 2), 2, const [7, 11]), isNull);
    });

    test('a width is never narrower than the least, and the least is itself a width', () {
      final sep = tableSeparatorLine(2, const [], const [1, 500]);
      expect(columnWidths(sep), [minColumnEm, maxColumnEm]);
    });
  });

  group('the written document', () {
    testWidgets('dragging a column border writes the widths into the text', (tester) async {
      final c = LiveMarkdownController()..value = _at('Intro\n\n${tableText(parseTableText(_plain)!, widths: const [10, 10])}\n\nOutro', 0);
      final focus = FocusNode();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: CustomScrollView(slivers: [
            SliverToBoxAdapter(child: BlockEditor(controller: c, focusNode: focus, style: documentTextStyle(16), width: 700)),
          ]),
        ),
      ));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      final grip = find.byKey(const ValueKey('table-border-0'));
      expect(grip, findsOneWidget);
      final before = c.text;
      await tester.drag(grip, const Offset(40, 0));
      await tester.pump();
      expect(c.text, isNot(before));
      final widths = columnWidths(c.text.split('\n')[3])!;
      // (160 px of 16 px ems is 10; 40 px more is 2.5 ems wider, and the next one that much narrower)
      expect(widths[0], greaterThan(10));
      expect(widths[1], lessThan(10));
      expect(widths[0] + widths[1], closeTo(20, 0.6));
      // and the rest of the table is as it was
      expect(parseTableText(c.text), parseTableText(before));
      focus.dispose();
    });

    testWidgets('no column goes narrower than the least', (tester) async {
      String? last;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 600,
            child: MarkdownBlocksView(
              controller: LiveMarkdownController()..text = tableText(parseTableText(_plain)!, widths: const [10, 10]),
              fontSize: 16,
              onTableWidths: (w) => last = w.join(','),
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.pump();
      await tester.drag(find.byKey(const ValueKey('table-border-0')), const Offset(-500, 0));
      await tester.pump();
      expect(last, '$minColumnEm,${20 - minColumnEm}');
    });
  });

  group('shared keys', () {
    test('the written document and a text box get their formatting keys from one map', () {
      final doc = File('lib/screens/document_sheet.dart').readAsStringSync();
      final box = File('lib/screens/editor_text_boxes.dart').readAsStringSync();
      expect(doc, contains('writingShortcuts('));
      expect(box, contains('writingShortcuts('));
      // (no key of the map is bound a second time by hand in either)
      for (final key in ['keyB', 'keyI', 'keyU', 'LogicalKeyboardKey.tab']) {
        expect(doc, isNot(contains('SingleActivator(LogicalKeyboardKey.$key')));
        expect(box, isNot(contains('SingleActivator(LogicalKeyboardKey.$key')));
      }
    });

    test('Control and Command do the same; bold, italic, headings, lists and Tab change the text', () {
      final c = LiveMarkdownController()..value = _at('word', 0);
      c.selection = const TextSelection(baseOffset: 0, extentOffset: 4);
      final keys = writingShortcuts(c);
      for (final k in [LogicalKeyboardKey.keyB, LogicalKeyboardKey.keyI, LogicalKeyboardKey.keyU]) {
        expect(keys.keys.whereType<SingleActivator>().where((a) => a.trigger == k && a.control && !a.shift && !a.alt), hasLength(1));
        expect(keys.keys.whereType<SingleActivator>().where((a) => a.trigger == k && a.meta && !a.shift && !a.alt), hasLength(1));
      }
      SingleActivator find(LogicalKeyboardKey k, {bool shift = false, bool alt = false}) =>
          keys.keys.whereType<SingleActivator>().firstWhere((a) => a.trigger == k && a.control && a.shift == shift && a.alt == alt);
      keys[find(LogicalKeyboardKey.keyB)]!();
      expect(c.text, '**word**');
      keys[find(LogicalKeyboardKey.keyB)]!();
      expect(c.text, 'word');
      c.selection = const TextSelection.collapsed(offset: 2);
      keys[find(LogicalKeyboardKey.digit2, alt: true)]!();
      expect(c.text, '## word');
      keys[find(LogicalKeyboardKey.digit0, alt: true)]!();
      expect(c.text, 'word');
      keys[find(LogicalKeyboardKey.digit8, shift: true)]!();
      expect(c.text, '- word');
      // Tab in a list goes one step deeper, Shift-Tab out again
      keys[const SingleActivator(LogicalKeyboardKey.tab)]!();
      expect(c.text, startsWith('  -'));
      keys[const SingleActivator(LogicalKeyboardKey.tab, shift: true)]!();
      expect(c.text, '- word');
    });

    test('Tab outside a list writes a tab, Shift-Tab nothing', () {
      final c = LiveMarkdownController()..value = _at('ab', 1);
      final keys = writingShortcuts(c);
      keys[const SingleActivator(LogicalKeyboardKey.tab, shift: true)]!();
      expect(c.text, 'ab');
      keys[const SingleActivator(LogicalKeyboardKey.tab)]!();
      expect(c.text, 'a\tb');
    });
  });
}
