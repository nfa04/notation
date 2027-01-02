import 'dart:math' as math;

import 'package:notation_content/models/canvas_models.dart';

/// One line of a replay: which line, on which page, when it starts and how long it takes to draw (in milliseconds of replay time).
class ReplayStep {
  final DrawingStroke stroke;
  final int page;
  final int startMs;
  final int durationMs;

  const ReplayStep(this.stroke, this.page, this.startMs, this.durationMs);

  int get endMs => startMs + durationMs;
}

/// The order and the times of a replay of how a note was written ("Replay writing"). Pure: it reads the lines and never changes them.
///
/// What is known about the writing order:
///  * The note keeps its lines in the order they were drawn (page after page, each page in drawing order): that is always the order of
///    the replay.
///  * Lines have no time of their own. When the note has a lecture recording with sound marks (see `sound_marks.dart`), the marks say
///    at which moment of the recording some lines were written: those are the anchors ([build]'s `anchorsMs`, by line id) and the
///    lines between two anchors are spread evenly between them.
///  * Without anchors every line gets a time from its length: a short line is quick, a long one slower, with a small gap between lines
///    (see [strokeMs] and [gapMs]).
///
/// `skipPauses` shortens every wait longer than `maxPauseMs` to `shortPauseMs`, so that a lecture with minutes of listening between
/// two lines does not replay as minutes of nothing.
class ReplayTimeline {
  final List<ReplayStep> steps;

  /// The replay time, in milliseconds, from the first line's start to the last line's end.
  final int totalMs;

  const ReplayTimeline._(this.steps, this.totalMs);

  static const int defaultMaxPauseMs = 2000;
  static const int defaultShortPauseMs = 300;

  /// How long a line takes to draw when nothing says: by its points, between about a tenth of a second and 2.5 seconds.
  static int strokeMs(DrawingStroke s) => (s.points.length * 8).clamp(120, 2500);

  /// The gap between two lines when nothing says.
  static const int gapMs = 250;

  /// [lines] are the lines in drawing order with the page each is on. [anchorsMs]: the moment (ms) some lines were written at, by id.
  factory ReplayTimeline.build(List<(int page, DrawingStroke stroke)> lines, {Map<String, int> anchorsMs = const {}, bool skipPauses = false, int maxPauseMs = defaultMaxPauseMs, int shortPauseMs = defaultShortPauseMs}) {
    final n = lines.length;
    if (n == 0) return const ReplayTimeline._([], 0);
    final dur = [for (final (_, s) in lines) strokeMs(s)];
    final start = List<double?>.filled(n, null);
    for (var i = 0; i < n; i++) {
      final a = anchorsMs[lines[i].$2.id];
      if (a != null) start[i] = a.toDouble();
    }
    // An anchor that goes back in time (a line written again later, or marks of another recording) rises to the one before it: a replay
    // never runs backwards.
    var last = -1.0;
    for (var i = 0; i < n; i++) {
      final s = start[i];
      if (s == null) continue;
      start[i] = math.max(s, last);
      last = start[i]!;
    }
    final anchors = [for (var i = 0; i < n; i++) if (start[i] != null) i];
    if (anchors.isEmpty) {
      start[0] = 0;
    } else {
      // before the first anchor: run back from it
      for (var j = anchors.first - 1; j >= 0; j--) {
        start[j] = math.max(0, start[j + 1]! - dur[j] - gapMs);
      }
      // between two anchors: evenly; after the last one: one after the other
      for (var k = 0; k < anchors.length; k++) {
        final a = anchors[k];
        final b = k + 1 < anchors.length ? anchors[k + 1] : null;
        for (var j = a + 1; j < (b ?? n); j++) {
          start[j] = b == null ? start[j - 1]! + dur[j - 1] + gapMs : start[a]! + (start[b]! - start[a]!) * (j - a) / (b - a);
        }
      }
    }
    if (anchors.isEmpty) {
      for (var i = 1; i < n; i++) {
        start[i] = start[i - 1]! + dur[i - 1] + gapMs;
      }
    }
    final origin = start[0]!;
    final out = <ReplayStep>[];
    var shift = 0.0;
    var prevEnd = 0.0;
    for (var i = 0; i < n; i++) {
      final s = start[i]! - origin;
      final next = i + 1 < n ? start[i + 1]! - origin : double.infinity;
      final d = math.min(dur[i].toDouble(), math.max(next - s, 1.0));
      if (i > 0 && skipPauses) {
        final gap = s - prevEnd;
        if (gap > maxPauseMs) shift += gap - shortPauseMs;
      }
      out.add(ReplayStep(lines[i].$2, lines[i].$1, (s - shift).round(), d.round().clamp(1, 1 << 30)));
      prevEnd = s + d;
    }
    return ReplayTimeline._(out, out.last.endMs);
  }

  int get length => steps.length;

  /// How many lines have started at [ms] (0 to [length]).
  int countAt(int ms) {
    var lo = 0, hi = steps.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (steps[mid].startMs <= ms) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// How much of line [index] is drawn at [ms] (0 to 1): 1 for a line that is done, 0 for one that has not begun.
  double progressOf(int index, int ms) {
    final s = steps[index];
    if (ms >= s.endMs) return 1;
    if (ms <= s.startMs) return 0;
    return (ms - s.startMs) / s.durationMs;
  }

  /// The scrubber: [fraction] (0 to 1) of the way along the bar is this time.
  int msAtFraction(double fraction) => (fraction.clamp(0.0, 1.0) * totalMs).round();

  /// The scrubber the other way: where the bar is at [ms] (0 to 1).
  double fractionAt(int ms) => totalMs == 0 ? 0 : (ms / totalMs).clamp(0.0, 1.0);

  /// The number of lines started at [fraction] of the way along the bar (what the scrubber shows next to it).
  int countAtFraction(double fraction) => countAt(msAtFraction(fraction));
}
