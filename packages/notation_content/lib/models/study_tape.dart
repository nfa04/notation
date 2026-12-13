import 'package:notation_content/ui_types.dart';

import 'canvas_models.dart';

/// Study tape: an opaque strip over part of a page (like masking tape over an answer). It is a line of the page that is a closed
/// rectangle with a brush id of its own, so it is saved, synced, sent in live sessions, moved, resized, copied and taken back like
/// any other line, and nothing about how notes are stored changes. A tape that is [tapeBrushId] hides what is under it; one that is
/// [tapePeeledBrushId] has been peeled back and shows only its outline.
const String tapeBrushId = 'tape';
const String tapePeeledBrushId = 'tape-peeled';

/// The colour of a new strip (opaque, so that what is under it is not seen).
const Color studyTapeColor = Color(0xFFE8C766);

/// Whether the brush [id] is that of a study tape.
bool isTapeBrush(String id) => id == tapeBrushId || id == tapePeeledBrushId;

/// A new strip over [area]. A strip is a rectangle of at least a few units each way.
DrawingStroke newStudyTape(Rect area, {String? author, String layer = baseLayerId, Color color = studyTapeColor}) => DrawingStroke(
      color: color,
      width: 1,
      fill: color,
      points: [area.topLeft, area.topRight, area.bottomRight, area.bottomLeft, area.topLeft],
      author: author,
      brush: tapeBrushId,
      layer: layer,
    );

extension StudyTapeStroke on DrawingStroke {
  /// Whether this line is a study tape.
  bool get isTape => isTapeBrush(brush);

  /// Whether this tape has been peeled back (it shows what is under it).
  bool get isPeeled => brush == tapePeeledBrushId;

  /// The place a tape covers.
  Rect get tapeArea {
    if (points.isEmpty) return Rect.zero;
    var l = points.first.dx, t = points.first.dy, r = l, b = t;
    for (final p in points) {
      if (p.dx < l) l = p.dx;
      if (p.dx > r) r = p.dx;
      if (p.dy < t) t = p.dy;
      if (p.dy > b) b = p.dy;
    }
    return Rect.fromLTRB(l, t, r, b);
  }
}

/// The topmost tape of [strokes] that [at] is on, or null.
DrawingStroke? studyTapeAt(Iterable<DrawingStroke> strokes, Offset at) {
  DrawingStroke? found;
  for (final s in strokes) {
    if (s.isTape && s.tapeArea.contains(at)) found = s;
  }
  return found;
}

/// Peels a tape back, or puts it on again. The answer is whether it is peeled now.
bool toggleStudyTape(DrawingStroke tape) {
  tape.brush = tape.isPeeled ? tapeBrushId : tapePeeledBrushId;
  return tape.isPeeled;
}

/// Puts every tape of [strokes] on ([peeled] false) or peels it back; the answer is the tapes that changed.
List<DrawingStroke> setStudyTapes(Iterable<DrawingStroke> strokes, {required bool peeled}) {
  final changed = <DrawingStroke>[];
  for (final s in strokes) {
    if (s.isTape && s.isPeeled != peeled) {
      s.brush = peeled ? tapePeeledBrushId : tapeBrushId;
      changed.add(s);
    }
  }
  return changed;
}

/// The lines of a note without its study tape (what an export holds by default). With [hidden] the tapes that are on stay in (a tape
/// that has been peeled back is no longer in the way of what is under it, so it is left out either way).
Map<int, List<DrawingStroke>> withoutStudyTape(Map<int, List<DrawingStroke>> strokes, {bool hidden = false}) {
  if (!strokes.values.any((l) => l.any((s) => s.isTape))) return strokes;
  return {
    for (final e in strokes.entries) e.key: [for (final s in e.value) if (!s.isTape || (hidden && !s.isPeeled)) s],
  };
}

/// The parts of [area] that [tapes] cover, as left, top, width and height in parts of [area] (what a picture card's covers are made of).
List<List<double>> tapeCovers(Iterable<DrawingStroke> tapes, Rect area) => [
      for (final t in tapes)
        if (t.tapeArea.overlaps(area))
          () {
            final r = t.tapeArea.intersect(area);
            return [(r.left - area.left) / area.width, (r.top - area.top) / area.height, r.width / area.width, r.height / area.height];
          }(),
    ];
