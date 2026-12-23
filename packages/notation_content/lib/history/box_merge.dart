/// Putting together two changes of one text box.
library;

import 'dart:convert';

import '../collab/text_diff.dart';

/// The data of a text box put together from what it was ([base]) and what two sides made of it, or null when that cannot be done (one
/// side removed it, or both changed the same part of it in different ways).
Map<String, Object?>? mergeBoxData(Map<String, Object?>? base, Map<String, Object?>? local, Map<String, Object?>? theirs) {
  if (base == null || local == null || theirs == null) return null;
  final out = <String, Object?>{...theirs};
  // every part but the text is changed by one device only, or the same on both
  for (final field in {...base.keys, ...local.keys, ...theirs.keys}) {
    if (field == 'text' || field == 'spans') continue;
    final bv = jsonEncode(base[field]), lv = jsonEncode(local[field]), tv = jsonEncode(theirs[field]);
    if (lv == tv || lv == bv) continue; // (theirs is in already)
    if (tv == bv) {
      if (local.containsKey(field)) {
        out[field] = local[field];
      } else {
        out.remove(field);
      }
      continue;
    }
    return null;
  }
  final text = _text(base['text'] as String? ?? '', local['text'] as String? ?? '', theirs['text'] as String? ?? '', base['spans'], local['spans'], theirs['spans']);
  if (text == null) return null;
  out['text'] = text.text;
  out['spans'] = text.spans;
  return out;
}

/// The texts [a] and [b] (made from [base]) put together, with their formatting; null when the same place was changed on both sides.
({String text, List<Map<String, Object?>> spans})? _text(String base, String a, String b, Object? baseSpans, Object? aSpans, Object? bSpans) {
  final ea = diffText(base, a), eb = diffText(base, b);
  final edits = <TextEdit>[];
  var i = 0, j = 0;
  while (i < ea.length || j < eb.length) {
    if (j >= eb.length) {
      edits.add(ea[i++]);
    } else if (i >= ea.length) {
      edits.add(eb[j++]);
    } else {
      final x = ea[i], y = eb[j];
      if (x == y) {
        edits.add(x); // the same change on both sides
        i++;
        j++;
      } else if (x.start + x.removed <= y.start && x.start != y.start) {
        edits.add(x);
        i++;
      } else if (y.start + y.removed <= x.start && x.start != y.start) {
        edits.add(y);
        j++;
      } else {
        return null; // both changed the same place
      }
    }
  }
  var text = base;
  for (final e in edits.reversed) {
    text = text.replaceRange(e.start, e.start + e.removed, e.inserted);
  }
  // the formatting is made for the text of the side that made it: it moves with the other side's edits only while that side did not edit
  final bj = jsonEncode(baseSpans), aj = jsonEncode(aSpans), cj = jsonEncode(bSpans);
  final List<Map<String, Object?>> spans;
  if (aj == bj && cj == bj) {
    spans = _moved(baseSpans, edits);
  } else if (cj == bj && a == base) {
    spans = _moved(aSpans, eb);
  } else if (aj == bj && b == base) {
    spans = _moved(bSpans, ea);
  } else if (aj == cj && a == b) {
    spans = _moved(aSpans, const []);
  } else {
    return null; // formatted on one side and the text changed on the other, or formatted differently on both
  }
  return (text: text, spans: spans);
}

/// The spans [json] with their places moved as the [edits] (in the text they were made for) move the text.
List<Map<String, Object?>> _moved(Object? json, List<TextEdit> edits) {
  int at(int p) {
    var shift = 0;
    for (final e in edits) {
      if (p <= e.start) break;
      if (p >= e.start + e.removed) {
        shift += e.inserted.length - e.removed;
      } else {
        return e.start + shift + e.inserted.length;
      }
    }
    return p + shift;
  }

  // (what the assistant made does not grow at its start: what was put right before it is the person's)
  int startOf(Map<Object?, Object?> m) {
    final s = (m['s'] as num).toInt();
    return at(s) + (m['t'] != 'origin' ? 0 : edits.where((e) => e.removed == 0 && e.start == s).fold(0, (n, e) => n + e.inserted.length));
  }

  return [
    for (final m in (json is List ? json : const []).whereType<Map>())
      if (startOf(m) < at((m['e'] as num).toInt())) {...m.cast<String, Object?>(), 's': startOf(m), 'e': at((m['e'] as num).toInt())},
  ];
}
