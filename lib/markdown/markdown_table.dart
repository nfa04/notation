import 'package:flutter/services.dart';

import 'table_formulas.dart';

/// Tables in Markdown: `| a | b |` rows, with a `|---|---|` line below the first
/// one. A table made by the table tool is always in this form; the same text is
/// what is saved, shown ([MarkdownView]) and exported.

/// A line that separates the head of a table from its rows: `|---|:--:|`.
final tableSeparator = RegExp(r'^\s*\|?\s*:?-{1,}:?\s*(\|\s*:?-{1,}:?\s*)*\|?\s*$');

bool isTableRow(String line) => line.trimLeft().startsWith('|');

/// Where the cells of [line] begin and end, between its unescaped bars
/// (`\|` is a bar inside a cell); the outer bars are not cells.
List<(int, int)> cellSpans(String line) {
  final bars = <int>[];
  for (var i = 0; i < line.length; i++) {
    if (line[i] == r'\') {
      i++;
    } else if (line[i] == '|') {
      bars.add(i);
    }
  }
  if (bars.isEmpty) return [(0, line.length)];
  final spans = <(int, int)>[];
  // text before the first bar is no cell when it is only space (the usual `| a |`)
  if (line.substring(0, bars.first).trim().isNotEmpty) spans.add((0, bars.first));
  for (var k = 0; k + 1 < bars.length; k++) {
    spans.add((bars[k] + 1, bars[k + 1]));
  }
  if (line.substring(bars.last + 1).trim().isNotEmpty) spans.add((bars.last + 1, line.length));
  return spans;
}

/// The text of one cell, unescaped.
String cellText(String line, (int, int) span) =>
    line.substring(span.$1, span.$2).trim().replaceAll(r'\|', '|');

String _escape(String cell) => cell.replaceAll('\n', ' ').replaceAll('|', r'\|');

/// The rows of [text] when all of it is one table, else null. Ragged rows are
/// filled up to the widest.
List<List<String>>? parseTableText(String text) {
  final lines = text.split('\n').where((l) => l.trim().isNotEmpty).toList();
  if (lines.length < 2 || !lines.every(isTableRow) || !tableSeparator.hasMatch(lines[1])) return null;
  final rows = <List<String>>[
    for (var i = 0; i < lines.length; i++)
      if (i != 1) [for (final s in cellSpans(lines[i])) cellText(lines[i], s)],
  ];
  final width = rows.fold<int>(0, (w, r) => r.length > w ? r.length : w);
  for (final r in rows) {
    while (r.length < width) {
      r.add('');
    }
  }
  return rows;
}

bool isTableText(String text) => parseTableText(text) != null;

/// A dash in the separator line of a table with column widths stands for this many ems of text.
const double emPerDash = 0.5;

/// A column at least this many dashes wide has a width of its own (the usual `---` is no width), and none is narrower.
const int minWidthDashes = 10;
const int _maxWidthDashes = 200;

/// The narrowest and the widest a column is dragged to, and the width a new column of a table with widths gets, in ems.
const double minColumnEm = minWidthDashes * emPerDash;
const double maxColumnEm = _maxWidthDashes * emPerDash;
const double newColumnEm = 10;

/// How wide the columns of a table are, in ems of its text, from its separator line: a column's width is the number of dashes in its
/// cell of that line times [emPerDash]. Only when every column has at least [minWidthDashes] dashes (the table then has widths; the
/// `---` of any other table says none): null otherwise. The line stays a separator line to every other reader of Markdown.
List<double>? columnWidths(String separator) {
  final spans = cellSpans(separator);
  if (spans.isEmpty) return null;
  final out = <double>[];
  for (final s in spans) {
    final dashes = '-'.allMatches(separator.substring(s.$1, s.$2)).length;
    if (dashes < minWidthDashes) return null;
    out.add(dashes.clamp(minWidthDashes, _maxWidthDashes) * emPerDash);
  }
  return out;
}

/// The separator line of a table: `|---|:-:|`, with the alignment [aligns] says for each column ('left', 'center', 'right', else none),
/// and the widths [widths] say (ems for each column; see [columnWidths]) when given.
String tableSeparatorLine(int width, [List<String> aligns = const [], List<double>? widths]) {
  final wide = widths != null && widths.length >= width && width > 0;
  String dashes(int c) => wide ? '-' * (widths[c] / emPerDash).round().clamp(minWidthDashes, _maxWidthDashes) : '';
  String cell(int c) {
    final a = c < aligns.length ? aligns[c] : '';
    if (wide) return ' ${a == 'center' || a == 'left' ? ':' : ''}${dashes(c)}${a == 'center' || a == 'right' ? ':' : ''} ';
    return switch (a) { 'center' => ' :-: ', 'right' => ' --: ', 'left' => ' :-- ', _ => ' --- ' };
  }

  return '|${[for (var c = 0; c < width; c++) cell(c)].join('|')}|';
}

/// Markdown for [rows] (the first is the head), the columns aligned as [aligns] says (see [columnAligns]) and as wide as [widths] say.
String tableText(List<List<String>> rows, {List<String> aligns = const [], List<double>? widths}) {
  final width = rows.isEmpty ? 1 : rows.first.length;
  String line(List<String> r) => '| ${r.map(_escape).join(' | ')} |';
  return [
    line(rows.first),
    tableSeparatorLine(width, aligns, widths),
    for (final r in rows.skip(1)) line(r),
  ].join('\n');
}

/// A table with [rows] rows of [columns] empty cells (the head included).
String emptyTable(int rows, int columns) => tableText([
      for (var r = 0; r < rows.clamp(1, 50); r++) List.filled(columns.clamp(1, 12), r == 0 ? 'Column' : ''),
    ]);

/// [v] with [block] inserted at the cursor, on lines of its own.
TextEditingValue insertBlock(TextEditingValue v, String block) {
  final text = v.text;
  final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: text.length);
  final before = text.substring(0, sel.start), after = text.substring(sel.end);
  final lead = before.isEmpty || before.endsWith('\n\n') ? '' : (before.endsWith('\n') ? '\n' : '\n\n');
  final trail = after.startsWith('\n\n') ? '' : (after.startsWith('\n') ? '\n' : '\n\n');
  final inserted = '$lead$block$trail';
  return TextEditingValue(
    text: before + inserted + after,
    selection: TextSelection.collapsed(offset: before.length + lead.length + block.length),
  );
}

/// [v] with a table inserted at the cursor, on lines of its own.
TextEditingValue insertTable(TextEditingValue v, int rows, int columns) => insertBlock(v, emptyTable(rows, columns));

/// How the columns of a table are aligned, from its separator line (`:--` left, `:-:` centre, `--:` right, `---` as usual).
List<String> columnAligns(String separator) => [
      for (final s in cellSpans(separator))
        switch ((separator.substring(s.$1, s.$2).trim().startsWith(':'), separator.substring(s.$1, s.$2).trim().endsWith(':'))) {
          (true, true) => 'center',
          (false, true) => 'right',
          (true, false) => 'left',
          _ => '',
        },
    ];

/// What can be done to the table the caret is in.
enum TableAction { rowAbove, rowBelow, deleteRow, columnLeft, columnRight, deleteColumn, alignLeft, alignCenter, alignRight, sortAscending, sortDescending, totals }

/// [rows] (the head first) with the rows under the head put in order of column [column] (zero-based): numbers by value, other text
/// alphabetically without regard to case, empty cells last. Rows of equal key stay in their order. Rows at the end that add up a
/// range (a row of totals) stay at the end. A formula that names a cell of its own row (`=B3*C3`) follows its row to the new place.
List<List<String>> sortedTable(List<List<String>> rows, int column, {bool descending = false}) {
  if (rows.length < 3) return rows;
  var end = rows.length;
  while (end > 2 && _addsUp(rows[end - 1])) {
    end--;
  }
  final shown = worked(rows);
  final order = [for (var r = 1; r < end; r++) r];
  String text(int r) => column < shown[r].length ? shown[r][column] : '';
  int compare(int a, int b) {
    final ta = text(a).trim(), tb = text(b).trim();
    // (empty cells are last whichever way it goes)
    if (ta.isEmpty || tb.isEmpty) return ta.isEmpty && tb.isEmpty ? 0 : (ta.isEmpty ? 1 : -1);
    final na = parseCellNumber(ta), nb = parseCellNumber(tb);
    int c;
    if (na != null && nb != null) {
      c = na.compareTo(nb);
    } else if (na != null || nb != null) {
      c = na != null ? -1 : 1; // numbers before words
    } else {
      c = ta.toLowerCase().compareTo(tb.toLowerCase());
    }
    return descending ? -c : c;
  }

  order.sort((a, b) {
    final c = compare(a, b);
    return c != 0 ? c : a.compareTo(b);
  });
  final out = <List<String>>[rows.first];
  for (var i = 0; i < order.length; i++) {
    final from = order[i], to = i + 1;
    out.add(from == to ? rows[from] : [for (final cell in rows[from]) isFormula(cell) ? _moveRow(cell, from + 1, to + 1) : cell]);
  }
  out.addAll(rows.sublist(end));
  return out;
}

/// Whether [row] is a row of totals: a formula in it works on a range of cells (`=SUM(B2:B9)`).
bool _addsUp(List<String> row) => row.any((c) => isFormula(c) && c.contains(':'));

/// The formula [cell] with the cells named in row [from] named in row [to] instead (rows counted as the cell names count them).
String _moveRow(String cell, int from, int to) => cell.replaceAllMapped(RegExp(r'\b([A-Za-z]{1,3})(\d{1,5})\b'), (m) {
      final n = int.parse(m.group(2)!);
      if (n != from) return m.group(0)!;
      // (not a cell of a range: the range keeps its ends)
      final after = cell.substring(m.end);
      final before = cell.substring(0, m.start);
      if (after.trimLeft().startsWith(':') || before.trimRight().endsWith(':')) return m.group(0)!;
      return '${m.group(1)}$to';
    });

/// [rows] with a row of totals added: "Total" in the first column and the sum of every column that holds numbers only (a row of
/// totals already there is not added again).
List<List<String>> withTotals(List<List<String>> rows) {
  if (rows.length < 2) return rows;
  final width = rows.first.length;
  if (_addsUp(rows.last)) return rows;
  final shown = worked(rows);
  final last = rows.length; // the spreadsheet number of the last row
  bool numbers(int c) {
    final cells = [for (var r = 1; r < rows.length; r++) if (c < shown[r].length && shown[r][c].trim().isNotEmpty) shown[r][c]];
    return cells.isNotEmpty && cells.every((t) => parseCellNumber(t) != null);
  }

  final total = <String>[
    for (var c = 0; c < width; c++)
      if (c == 0) 'Total' else if (numbers(c)) '=SUM(${columnName(c)}2:${columnName(c)}$last)' else '',
  ];
  return [...rows, total];
}

/// Where the table the caret is in is: its lines, the row and column of the caret (the head is row 0; on the separator line, the
/// head). Null: the caret is not in a table.
({int start, int end, List<String> lines, int row, int column})? tableAt(String text, int caret) {
  if (caret > text.length) return null;
  // (only the lines around the caret are looked at: this is asked for at each key)
  int lineStart(int at) => at <= 0 ? 0 : text.lastIndexOf('\n', at - 1) + 1;
  int lineEnd(int from) {
    final e = text.indexOf('\n', from);
    return e < 0 ? text.length : e;
  }

  final offset = lineStart(caret);
  final caretEnd = lineEnd(offset);
  final here = text.substring(offset, caretEnd);
  if (!isTableRow(here)) return null;
  var start = offset;
  final block = [here];
  while (start > 0) {
    final from = lineStart(start - 1);
    final line = text.substring(from, start - 1);
    if (!isTableRow(line)) break;
    block.insert(0, line);
    start = from;
  }
  final above = block.length - 1;
  var end = caretEnd;
  while (end < text.length) {
    final to = lineEnd(end + 1);
    final line = text.substring(end + 1, to);
    if (!isTableRow(line)) break;
    block.add(line);
    end = to;
  }
  if (block.length < 2 || !tableSeparator.hasMatch(block[1])) return null;
  // the column: how many cells start before the caret on its line
  final at = caret - offset;
  final spans = cellSpans(here);
  var column = 0;
  for (var k = 0; k < spans.length; k++) {
    if (at >= spans[k].$1) column = k;
  }
  return (start: start, end: end, lines: block, row: above <= 1 ? 0 : above - 1, column: column);
}

/// [v] with [action] done to the table the caret is in; null when the caret is in no table (or it cannot be done: the head and the
/// last column stay).
TextEditingValue? editTable(TextEditingValue v, TableAction action) {
  final caret = v.selection.isValid ? v.selection.start : v.text.length;
  final t = tableAt(v.text, caret);
  if (t == null) return null;
  final rows = <List<String>>[
    for (var i = 0; i < t.lines.length; i++)
      if (i != 1) [for (final s in cellSpans(t.lines[i])) cellText(t.lines[i], s)],
  ];
  final width = rows.fold<int>(0, (w, r) => r.length > w ? r.length : w);
  for (final r in rows) {
    while (r.length < width) {
      r.add('');
    }
  }
  final aligns = columnAligns(t.lines[1]);
  while (aligns.length < width) {
    aligns.add('');
  }
  var widths = columnWidths(t.lines[1]);
  if (widths != null) {
    widths = [...widths];
    while (widths.length < width) {
      widths.add(newColumnEm);
    }
  }
  var row = t.row, column = t.column.clamp(0, width - 1);
  switch (action) {
    case TableAction.rowAbove:
      if (row == 0) return null;
      rows.insert(row, List.filled(width, ''));
    case TableAction.rowBelow:
      rows.insert(row + 1, List.filled(width, ''));
      row++;
    case TableAction.deleteRow:
      if (row == 0 || rows.length < 2) return null;
      rows.removeAt(row);
      row = row.clamp(0, rows.length - 1);
    case TableAction.columnLeft || TableAction.columnRight:
      final at = action == TableAction.columnLeft ? column : column + 1;
      for (final r in rows) {
        r.insert(at, '');
      }
      aligns.insert(at, '');
      widths?.insert(at, newColumnEm);
      column = at;
    case TableAction.deleteColumn:
      if (width < 2) return null;
      for (final r in rows) {
        r.removeAt(column);
      }
      aligns.removeAt(column);
      widths?.removeAt(column);
      column = column.clamp(0, width - 2);
    case TableAction.sortAscending || TableAction.sortDescending:
      if (rows.length < 3) return null;
      final sorted = sortedTable(rows, column, descending: action == TableAction.sortDescending);
      rows
        ..clear()
        ..addAll(sorted);
      row = 0;
    case TableAction.totals:
      final more = withTotals(rows);
      if (more.length == rows.length) return null;
      rows.add(more.last);
      row = rows.length - 1;
    case TableAction.alignLeft || TableAction.alignCenter || TableAction.alignRight:
      final want = switch (action) { TableAction.alignCenter => 'center', TableAction.alignRight => 'right', _ => 'left' };
      aligns[column] = aligns[column] == want ? '' : want;
  }
  return _rewritten(v, t, rows, aligns, widths, row, column);
}

/// [v] with the table [t] (as [tableAt] found it) written again from [rows], the caret in the cell at [row] and [column].
TextEditingValue _rewritten(TextEditingValue v, ({int start, int end, List<String> lines, int row, int column}) t, List<List<String>> rows, List<String> aligns,
    List<double>? widths, int row, int column) {
  String line(List<String> r) => '| ${r.map(_escape).join(' | ')} |';
  final sep = tableSeparatorLine(rows.first.length, aligns, widths);
  final out = [line(rows.first), sep, for (final r in rows.skip(1)) line(r)];
  final table = out.join('\n');
  // the caret goes into the cell it is about
  final lineIndex = row == 0 ? 0 : row + 1;
  var at = t.start;
  for (var k = 0; k < lineIndex; k++) {
    at += out[k].length + 1;
  }
  final cells = cellSpans(out[lineIndex]);
  final cell = cells[column.clamp(0, cells.length - 1)];
  at += cell.$1 + 1;
  return TextEditingValue(
    text: v.text.replaceRange(t.start, t.end, table),
    selection: TextSelection.collapsed(offset: at.clamp(0, t.start + table.length)),
  );
}

/// [v] with the columns of the table that has [offset] in it as wide as [widths] say (ems, one for each column; see [columnWidths]):
/// only its separator line changes. Null when [offset] is in no table.
TextEditingValue? setColumnWidths(TextEditingValue v, int offset, List<double> widths) {
  final t = tableAt(v.text, offset);
  if (t == null) return null;
  final width = columnAligns(t.lines[1]).length;
  final all = [...widths];
  while (all.length < width) {
    all.add(newColumnEm);
  }
  final aligns = columnAligns(t.lines[1]);
  final sep = tableSeparatorLine(width, aligns, all);
  if (sep == t.lines[1]) return v;
  final from = t.start + t.lines.first.length + 1, to = from + t.lines[1].length;
  int moved(int p) => p >= to ? p + sep.length - t.lines[1].length : (p > from ? from : p);
  final s = v.selection;
  return TextEditingValue(
    text: v.text.replaceRange(from, to, sep),
    selection: s.isValid ? TextSelection(baseOffset: moved(s.baseOffset), extentOffset: moved(s.extentOffset)) : s,
  );
}

// ---- spreadsheets and CSV files

/// The records of delimited [text]: fields between [delimiter]s, records between lines; a field in double quotes may hold the
/// delimiter and line breaks, and `""` in it is one quote. Returns whether any field was quoted.
(List<List<String>>, bool) _records(String text, String delimiter) {
  final rows = <List<String>>[];
  var row = <String>[], field = StringBuffer();
  var quoted = false, anyQuoted = false, started = false;
  void endField() {
    row.add(field.toString());
    field = StringBuffer();
    quoted = false;
    started = false;
  }

  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (quoted) {
      if (ch == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          field.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        field.write(ch);
      }
    } else if (ch == '"' && !started) {
      quoted = anyQuoted = started = true;
    } else if (ch == delimiter) {
      endField();
    } else if (ch == '\n') {
      endField();
      rows.add(row);
      row = <String>[];
    } else {
      started = true;
      field.write(ch);
    }
  }
  if (started || field.isNotEmpty || row.isNotEmpty) {
    endField();
    rows.add(row);
  }
  return (rows, anyQuoted);
}

/// The cells of [text] as a spreadsheet or a CSV file gives them: tab separated, else comma separated, else semicolon separated
/// (the way of Excel in many countries). A table has the same number of cells in each row; null when [text] is not that. What a
/// line break or a tab inside a cell was becomes a space.
///
/// [loose]: also a single row, and a single column of lines (for pasting into a table, where the caret says where it goes). Otherwise
/// at least two rows with two cells each, and for comma or semicolon separated text, which can be ordinary writing, three cells in
/// each row (or quotes around a cell: someone wrote it as a file) and no cell longer than a short line.
List<List<String>>? parseDelimited(String text, {bool loose = false}) {
  final t = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').replaceAll(RegExp(r'\n+$'), '');
  if (t.trim().isEmpty) return null;
  for (final d in const ['\t', ',', ';']) {
    if (!t.contains(d)) continue;
    final (rows, quoted) = _records(t, d);
    final width = rows.first.length;
    if (width < 2 || rows.any((r) => r.length != width)) continue;
    if (!loose) {
      if (rows.length < 2) continue;
      if (d != '\t' && !quoted && (width < 3 || rows.any((r) => r.any((c) => c.length > 80)))) continue;
    } else if (d != '\t' && rows.length < 2) {
      continue;
    }
    return [for (final r in rows) [for (final c in r) c.replaceAll(RegExp(r'[\n\t]+'), ' ').trim()]];
  }
  if (loose) {
    // a column of lines
    final lines = t.split('\n');
    if (lines.length >= 2) return [for (final l in lines) [l.trim()]];
  }
  return null;
}

/// [rows] as a spreadsheet takes them: a tab between the cells of a row, a line break between rows.
String tsvOf(List<List<String>> rows) => [for (final r in rows) r.map((c) => c.replaceAll(RegExp(r'[\t\r\n]+'), ' ')).join('\t')].join('\n');

/// What copying the selection of [text] puts on the clipboard when it takes in cells of a table: the cells it touches as [tsvOf]
/// says, tab separated for a spreadsheet, which is also how it reads as plain text. The lines of the selection that are not in a
/// table stay as they are. Null when no table is in it, or it is within one cell (an ordinary copy then).
String? tableCopyText(String text, TextSelection selection) {
  if (!selection.isValid || selection.isCollapsed || selection.end > text.length) return null;
  final out = <String>[];
  var anyTable = false, cells = 0;
  var from = selection.start > 0 ? text.lastIndexOf('\n', selection.start - 1) + 1 : 0;
  while (from < selection.end) {
    final nl = text.indexOf('\n', from);
    final to = nl < 0 ? text.length : nl;
    final a = from < selection.start ? selection.start : from, b = to < selection.end ? to : selection.end;
    if (isTableRow(text.substring(from, to)) && tableAt(text, from) != null) {
      anyTable = true;
      if (!_isSeparatorLine(text, from)) {
        final line = text.substring(from, to);
        // (a cell is taken in when the selection reaches from the bar before it into its text)
        final picked = [
          for (final s in cellSpans(line))
            if (a < from + s.$2 && b > from + s.$1 - 1) cellText(line, s).replaceAll(RegExp(r'[\t\r\n]+'), ' '),
        ];
        cells += picked.length;
        if (picked.isNotEmpty) out.add(picked.join('\t'));
      }
    } else {
      out.add(text.substring(a, b));
    }
    if (nl < 0) break;
    from = nl + 1;
  }
  if (!anyTable || (cells < 2 && out.length <= 1)) return null;
  return out.join('\n');
}

/// Whether the line that starts at [from] is the second line of its table (the one under the head).
bool _isSeparatorLine(String text, int from) {
  if (from == 0) return false;
  final prevStart = from < 2 ? 0 : text.lastIndexOf('\n', from - 2) + 1;
  final before = text.substring(prevStart, from - 1);
  if (!isTableRow(before)) return false;
  // the line above is the head when the one above that is not a table row
  if (prevStart == 0) return true;
  final upStart = prevStart < 2 ? 0 : text.lastIndexOf('\n', prevStart - 2) + 1;
  return !isTableRow(text.substring(upStart, prevStart - 1));
}

/// [v] with [data] (cells, as [parseDelimited] gives them) written into the table the caret is in, the first cell where the caret is;
/// rows and columns are added where it runs over. Null when the caret is in no table.
TextEditingValue? pasteIntoTable(TextEditingValue v, List<List<String>> data) {
  final caret = v.selection.isValid ? v.selection.start : v.text.length;
  final t = tableAt(v.text, caret);
  if (t == null || data.isEmpty) return null;
  final rows = <List<String>>[
    for (var i = 0; i < t.lines.length; i++)
      if (i != 1) [for (final s in cellSpans(t.lines[i])) cellText(t.lines[i], s)],
  ];
  var width = rows.fold<int>(0, (w, r) => r.length > w ? r.length : w);
  final aligns = columnAligns(t.lines[1]);
  var widths = columnWidths(t.lines[1]);
  final column = t.column.clamp(0, width - 1);
  // the head is row 0; the caret on the head or the separator line is in the head
  final row = t.row;
  final needWidth = column + data.fold<int>(0, (w, r) => r.length > w ? r.length : w);
  if (needWidth > width) {
    widths = widths == null ? null : [...widths, for (var c = widths.length; c < needWidth; c++) newColumnEm];
    width = needWidth;
  }
  while (aligns.length < width) {
    aligns.add('');
  }
  for (final r in rows) {
    while (r.length < width) {
      r.add('');
    }
  }
  while (rows.length < row + data.length) {
    rows.add(List.filled(width, ''));
  }
  for (var i = 0; i < data.length; i++) {
    for (var j = 0; j < data[i].length; j++) {
      rows[row + i][column + j] = data[i][j];
    }
  }
  return _rewritten(v, t, rows, aligns, widths, row + data.length - 1, column + data.last.length - 1);
}

/// [v] with the spreadsheet or CSV cells in [text] pasted: into the table the caret is in, at its cell (see [pasteIntoTable]); else, unless
/// [intoOnly], as a new table of their own at the caret. Null when [text] is no such cells (paste it as it is).
TextEditingValue? pastedAsTable(TextEditingValue v, String text, {bool intoOnly = false}) {
  final caret = v.selection.isValid ? v.selection.start : v.text.length;
  if (tableAt(v.text, caret) != null) {
    final data = parseDelimited(text, loose: true);
    return data == null ? null : pasteIntoTable(v, data);
  }
  if (intoOnly) return null;
  final data = parseDelimited(text);
  return data == null ? null : insertBlock(v, tableText(data));
}
