import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../editor/text_box_editing.dart';
import '../markdown/live_markdown.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/rich_text.dart';

// Text boxes that run on from page to page, as in a layout program.
//
// One text, several frames: the text of the chain is the text of its first frame (chain order 0), as one text that merges
// with other devices' edits like any box text. The later frames keep no text, only the chain's id, their place in it and their
// geometry; what they show is the part of the text that does not fit in the frames before them, worked out here from the text
// and the frames' sizes each time either changes. So a change in any frame is a change of the one text, and nothing is stored
// twice.
//
// Where the text is cut: only at the end of a line of the Markdown source (a paragraph, a list item, a heading, a line of code), so
// a list goes on as a list and a heading is never torn from its words; not inside a fenced block of code, and not between two rows
// of a table, as long as some other place fits. Only a line that is taller than a whole frame by itself is cut inside, at a space.
// The line break (or space) at the cut belongs to neither part.

/// A part of the text of a chain: `text.substring(start, end)`. The character at [end] (the line break the text was cut at) is
/// in no part; the next one starts after it.
class ChainSlice {
  final int start;
  final int end;
  const ChainSlice(this.start, this.end);

  int get length => end - start;

  @override
  bool operator ==(Object other) => other is ChainSlice && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'ChainSlice($start, $end)';
}

/// How tall the text between [start] and [end] is in frame number [frame].
typedef ChainHeight = double Function(int frame, int start, int end);

/// Cuts [text] into one part for each of [room] (the height each frame holds); the last frame takes all that is left whatever its
/// room, so the text is all there is. [height] is how tall a part is when it is laid out in the width of frame number `frame`.
List<ChainSlice> splitChainText(String text, List<double> room, ChainHeight height) {
  final out = <ChainSlice>[];
  var start = 0;
  final lineEnds = <int>[for (var i = 0; i < text.length; i++) if (text.codeUnitAt(i) == 0x0A) i];
  final keep = _keepable(text, lineEnds);
  for (var f = 0; f < room.length; f++) {
    if (f == room.length - 1 || start >= text.length) {
      out.add(ChainSlice(math.min(start, text.length), text.length));
      start = text.length;
      continue;
    }
    if (height(f, start, text.length) <= room[f]) {
      out.add(ChainSlice(start, text.length));
      start = text.length;
      continue;
    }
    final end = _cut(text, start, room[f], (a, b) => height(f, a, b), lineEnds, keep);
    out.add(ChainSlice(start, end));
    start = math.min(end + 1, text.length);
  }
  return out;
}

/// For each line break (by its place in [lineEnds]): whether the text may be cut there without breaking a block that has to stay
/// together (code in a fence, a table).
List<bool> _keepable(String text, List<int> lineEnds) {
  final lines = text.split('\n');
  final ok = <bool>[];
  var fenced = false;
  for (var i = 0; i < lineEnds.length; i++) {
    final line = lines[i].trimLeft();
    if (line.startsWith('```') || line.startsWith('~~~')) fenced = !fenced;
    final next = i + 1 < lines.length ? lines[i + 1].trimLeft() : '';
    final inTable = line.startsWith('|') && next.startsWith('|');
    ok.add(!fenced && !inTable);
  }
  return ok;
}

/// Where the part that begins at [start] ends: the last place that fits [room]; the end of the first line when even that is more than
/// there is room for, if it is tall, cut inside at a space; always past [start].
int _cut(String text, int start, double room, double Function(int start, int end) height, List<int> lineEnds, List<bool> keep) {
  // the line breaks at or after the start, which end a part of the text
  final first = _firstAtOrAfter(lineEnds, start);
  int? best;
  for (final preferred in [true, false]) {
    var lo = first, hi = lineEnds.length - 1;
    int? found;
    // (the parts get taller the further the cut is: the last place that fits is found by halving; the places that may not be cut are
    // skipped by looking at the nearest that may)
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (height(start, lineEnds[mid]) <= room) {
        found = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (found == null) continue;
    var at = found;
    if (preferred) {
      while (at >= first && !keep[at]) {
        at--;
      }
      if (at < first) continue;
    }
    best = lineEnds[at];
    break;
  }
  if (best != null) return best;
  // not even the first line fits: cut inside it, at a space
  final lineEnd = first < lineEnds.length ? lineEnds[first] : text.length;
  final spaces = <int>[for (var i = start + 1; i < lineEnd; i++) if (text.codeUnitAt(i) == 0x20) i];
  int? found;
  var lo = 0, hi = spaces.length - 1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    if (height(start, spaces[mid]) <= room) {
      found = spaces[mid];
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  if (found != null) return found;
  // (not even one word: that word, so the text goes on)
  return spaces.isNotEmpty ? spaces.first : lineEnd;
}

int _firstAtOrAfter(List<int> sorted, int at) {
  var lo = 0, hi = sorted.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (sorted[mid] < at) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

/// The attributes (formatting) of [all] that fall in `[start, end)`, moved to count from [start].
List<TextSpanAttribute> attributesWithin(List<TextSpanAttribute> all, int start, int end) => [
      for (final a in all)
        if (a.end > start && a.start < end)
          TextSpanAttribute(start: (a.start - start).clamp(0, end - start), end: (a.end - start).clamp(0, end - start), type: a.type, value: a.value),
    ];

/// The frames of the chain [id] among [boxes] (by page), in the order of the chain.
List<TextBoxWidgetModel> chainFrames(Map<int, List<TextBoxWidgetModel>> boxes, String id) {
  final out = <TextBoxWidgetModel>[
    for (final list in boxes.values)
      for (final b in list)
        if (b.chainId == id) b,
  ];
  out.sort((a, b) => a.chainOrder.compareTo(b.chainOrder));
  return out;
}

/// The chains among [boxes]: id to frames in order.
Map<String, List<TextBoxWidgetModel>> chainsOf(Map<int, List<TextBoxWidgetModel>> boxes) {
  final out = <String, List<TextBoxWidgetModel>>{};
  for (final list in boxes.values) {
    for (final b in list) {
      if (b.chainId != null) out.putIfAbsent(b.chainId!, () => []).add(b);
    }
  }
  for (final frames in out.values) {
    frames.sort((a, b) => a.chainOrder.compareTo(b.chainOrder));
  }
  return out;
}

/// What a frame has room for in height: the height it was given, at least a few lines.
double frameRoom(TextBoxWidgetModel frame) => (frame.size.height - _boxPadding).clamp(24.0, double.infinity);

/// The padding of a box (on each side), see the editor's text boxes.
const double boxPadding = 8;
const double _boxPadding = boxPadding * 2;

/// The width the text of [frame] is laid out to.
double frameTextWidth(TextBoxWidgetModel frame) => LiveMarkdownView.textWidth(frame.size.width - _boxPadding);

/// The layout of a chain as it was last worked out: the text it was for, the sizes of the frames, and the parts.
class ChainLayout {
  final String text;
  final List<double> geometry;
  final List<ChainSlice> slices;
  const ChainLayout(this.text, this.geometry, this.slices);

  /// The part of [frame] (by its place in the chain), or null if there is none.
  ChainSlice? of(TextBoxWidgetModel frame) => frame.chainOrder >= 0 && frame.chainOrder < slices.length ? slices[frame.chainOrder] : null;

  /// The frame (a place in the chain) the character at [offset] of the text is in; the one before a cut owns the cut itself.
  int frameAt(int offset) {
    for (var i = 0; i < slices.length; i++) {
      final s = slices[i];
      if (offset <= s.end || i == slices.length - 1) return i;
      if (offset < slices[i + 1].start) return i; // (the cut)
    }
    return 0;
  }
}

/// How tall the text in [start]..[end] of [controller] is laid out in [width] as the live renderer draws it (the pieces one under the
/// other, as `LiveMarkdownView` stacks them). A formula or another widget in the text counts as a line.
double measureChainText(BuildContext context, String text, List<TextSpanAttribute> attributes, double fontSize, Color color, double width) {
  if (text.isEmpty) return 0;
  final c = LiveMarkdownController()..text = text;
  c.attributes.addAll(attributes);
  try {
    final scaler = MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
    var total = 0.0;
    for (final piece in liveMarkdownPieces(context, c, documentTextStyle(fontSize, color: color), width: width)) {
      final painter = TextPainter(text: piece, textDirection: TextDirection.ltr, strutStyle: StrutStyle.disabled, textScaler: scaler);
      var widgets = 0;
      piece.visitChildren((s) {
        if (s is WidgetSpan) widgets++;
        return true;
      });
      if (widgets > 0) painter.setPlaceholderDimensions([for (var i = 0; i < widgets; i++) PlaceholderDimensions(size: Size(fontSize, fontSize * 1.3), alignment: PlaceholderAlignment.middle)]);
      painter.layout(maxWidth: width);
      total += painter.height;
      painter.dispose();
    }
    return total;
  } finally {
    c.dispose();
  }
}

/// A height without the renderer (no place to measure at): the text as plain lines of its characters, laid out as wide as the frame.
double plainChainHeight(TextBoxWidgetModel frame, String text) {
  final painter = TextPainter(text: TextSpan(text: text, style: documentTextStyle(frame.fontSize, color: frame.style.textColor)), textDirection: TextDirection.ltr, strutStyle: StrutStyle.disabled)
    ..layout(maxWidth: frameTextWidth(frame));
  final h = painter.height;
  painter.dispose();
  return h;
}

/// Where the [text] of a chain (with its [attributes]) is cut over [frames] (in the order of the chain): measured at [context] as the
/// live renderer lays it out, or by [measure] (tests), or as plain text when there is no place to measure at.
List<ChainSlice> layoutChain(
  List<TextBoxWidgetModel> frames,
  String text,
  List<TextSpanAttribute> attributes, {
  BuildContext? context,
  double Function(TextBoxWidgetModel frame, String text, List<TextSpanAttribute> attributes)? measure,
}) {
  double height(int f, int start, int end) {
    final part = text.substring(start, end);
    final within = attributesWithin(attributes, start, end);
    final frame = frames[f];
    if (measure != null) return measure(frame, part, within);
    if (context == null || !context.mounted) return plainChainHeight(frame, part);
    return measureChainText(context, part, within, frame.fontSize, frame.style.textColor, frameTextWidth(frame));
  }

  return splitChainText(text, [for (var i = 0; i < frames.length; i++) i == frames.length - 1 ? double.infinity : frameRoom(frames[i])], height);
}

/// [boxes] as the exports draw them: each frame of a chain is a box of its own that has the part of the text that falls in it (so the
/// text is written once, in order, each part on the page of its frame). [layouts] are the cuts the editor has worked out (they are
/// used when they are for the text there is); the rest are worked out here. Without a chain it is [boxes] itself.
Map<int, List<TextBoxWidgetModel>> boxesForExport(Map<int, List<TextBoxWidgetModel>> boxes, {Map<String, ChainLayout> layouts = const {}, BuildContext? context}) {
  final chains = chainsOf(boxes);
  if (chains.isEmpty) return boxes;
  final parts = <TextBoxWidgetModel, TextBoxWidgetModel>{};
  chains.forEach((id, frames) {
    final head = frames.first;
    final text = head.controller.text;
    final attributes = List<TextSpanAttribute>.of(head.controller.attributes);
    final known = layouts[id];
    final slices = known != null && known.text == text && known.slices.length == frames.length ? known.slices : layoutChain(frames, text, attributes, context: context);
    for (var i = 0; i < frames.length; i++) {
      final f = frames[i];
      final r = slices[i];
      final copy = TextBoxWidgetModel(
        id: f.id,
        position: f.position,
        size: f.size,
        initialText: text.substring(r.start, r.end),
        fontSize: f.fontSize,
        style: f.style,
        author: f.author,
        layer: f.layer,
        group: f.group,
      );
      copy.attributes.addAll(attributesWithin(attributes, r.start, r.end));
      parts[f] = copy;
    }
  });
  return {
    for (final e in boxes.entries) e.key: [for (final b in e.value) parts[b] ?? b],
  };
}
