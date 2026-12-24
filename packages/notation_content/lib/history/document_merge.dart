/// Putting together two changes of the written document, line by line.
library;

import 'line_match.dart';

typedef _Span = Map<String, Object?>;

/// A line with its line break (the last one has none) and the formatting on it, counted from its start.
typedef _Line = ({String text, List<_Span> spans});

List<_Line> _lines(String text, Object? spans) {
  final out = <_Line>[];
  final all = [for (final m in (spans is List ? spans : const []).whereType<Map>()) m.cast<String, Object?>()];
  var start = 0;
  while (start < text.length) {
    final nl = text.indexOf('\n', start);
    final end = nl < 0 ? text.length : nl + 1;
    out.add((
      text: text.substring(start, end),
      spans: [
        for (final s in all)
          if ((s['s'] as num).toInt() < end && (s['e'] as num).toInt() > start)
            {...s, 's': ((s['s'] as num).toInt() < start ? start : (s['s'] as num).toInt()) - start, 'e': ((s['e'] as num).toInt() > end ? end : (s['e'] as num).toInt()) - start},
      ],
    ));
    start = end;
  }
  return out;
}

/// The document put together from what it was and what two sides made of it, each as `{text, spans}`. A stretch of lines that only one
/// side changed is that side's. Where both changed the same stretch differently, [conflict] is true and it is taken as [take] says:
/// `ours`, `theirs`, or `both` (ours, then theirs).
({Map<String, Object?> data, bool conflict}) mergeDocumentData(Map<String, Object?> base, Map<String, Object?> ours, Map<String, Object?> theirs, {String take = 'ours'}) {
  final b = _lines(base['text'] as String? ?? '', base['spans']);
  final o = _lines(ours['text'] as String? ?? '', ours['spans']);
  final t = _lines(theirs['text'] as String? ?? '', theirs['spans']);
  // (a line that gained or lost its line break because another came after it is the same line)
  String bare(_Line l) => l.text.endsWith('\n') ? l.text.substring(0, l.text.length - 1) : l.text;
  List<String> texts(List<_Line> l) => [for (final x in l) bare(x)];
  final inOurs = List<int>.filled(b.length, -1), inTheirs = List<int>.filled(b.length, -1);
  for (final (j, i) in matchLines(texts(b), texts(o)).indexed) {
    if (i >= 0) inOurs[i] = j;
  }
  for (final (j, i) in matchLines(texts(b), texts(t)).indexed) {
    if (i >= 0) inTheirs[i] = j;
  }

  String sig(List<_Line> l) => [for (final x in l) '${bare(x)}${[for (final s in x.spans) '${s['t']}:${s['s']}:${s['e']}:${s['v']}']}'].join('\n');

  final out = <_Line>[];
  var conflict = false;
  var bi = 0, oi = 0, ti = 0;
  void stretch(int bEnd, int oEnd, int tEnd) {
    final was = b.sublist(bi, bEnd), mine = o.sublist(oi, oEnd), other = t.sublist(ti, tEnd);
    if (sig(other) == sig(was) || sig(other) == sig(mine)) {
      out.addAll(mine);
    } else if (sig(mine) == sig(was)) {
      out.addAll(other);
    } else {
      conflict = true;
      if (take == 'theirs') {
        out.addAll(other);
      } else {
        out.addAll(mine);
        if (take == 'both') out.addAll(other);
      }
    }
  }

  // the lines both sides still have hold the stretches between them apart
  for (var i = 0; i < b.length; i++) {
    final j = inOurs[i], k = inTheirs[i];
    if (j < oi || k < ti) continue;
    stretch(i, j, k);
    // (the line itself may have been formatted on one side)
    bi = i;
    oi = j;
    ti = k;
    stretch(i + 1, j + 1, k + 1);
    bi = i + 1;
    oi = j + 1;
    ti = k + 1;
  }
  stretch(b.length, o.length, t.length);

  final text = StringBuffer();
  final spans = <_Span>[];
  for (final (i, line) in out.indexed) {
    var words = line.text;
    if (i < out.length - 1 && !words.endsWith('\n')) words = '$words\n';
    final at = text.length;
    for (final s in line.spans) {
      final span = {...s, 's': at + (s['s'] as int), 'e': at + (s['e'] as int)};
      // (a span that was cut at a line break goes on where it stopped)
      final before = spans.lastIndexWhere((x) => x['t'] == span['t'] && x['v'] == span['v'] && x['e'] == span['s']);
      if (before >= 0) {
        spans[before] = {...spans[before], 'e': span['e']};
      } else {
        spans.add(span);
      }
    }
    text.write(words);
  }
  return (data: {'text': text.toString(), 'spans': spans}, conflict: conflict);
}
