import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Color, Offset, Rect;

import 'package:notation_content/models/canvas_models.dart';

/// Writing typed text out in the person's own hand, from letters they wrote themselves on a calibration sheet. No learned model and no
/// outside handwriting data is used: a letter is one of the person's own samples, scaled, leaned and moved a little by as much as they
/// vary themselves (measured on the same sheet), and set in a line with their own spacing.
///
/// What it is for: a typed note, a heading or a label that should look as if it was written by hand. What it must never be used for:
/// a signature (there is no signature field or feature that uses it, and none should: a signature has to be the person's own act, and
/// writing that looks like theirs, made by the app, is exactly what a forger wants).
///
/// What it does not do: join letters. Each letter is its own sample, so cursive written on the sheet will look stitched together (the
/// ends of the letters do not meet); print and loose hands look natural. A character the person did not write is left out (see
/// [HandWriter.skipped]).
///
/// The lines it makes are marked [DrawingStroke.synthetic] (see [handStrokes]): what learns from the person's handwriting (the reader's
/// personal adapter) or searches their ink must leave those lines out.
///
/// Pure Dart apart from the last function, which makes strokes of the note's own model.

/// The letters whose height, in the person's hand, is their x-height: they sit on the baseline and do not reach above or below the
/// body of the writing. The sheet's measure of size and of the baseline comes from these.
const String bodyLetters = 'acemnorsuvwxz';

/// The characters the calibration sheet asks for: what the person writes three times each. (German letters because the app is used in
/// German; the marks are the common ones in running text.)
const String calibrationCharacters = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.,!?-:;()äöüßÄÖÜ';

/// A line the person writes on the sheet to measure the space between letters and between words.
const String calibrationWords = 'the quick brown fox jumps over the lazy dog';

/// A line of ink: x and y of each point, flat, and (for a pen that reports it) the pressure of each point, 0 to 255.
class HandStroke {
  /// x0, y0, x1, y1, ...
  final List<double> xy;

  /// One for each point; null for a finger or a mouse.
  final List<int>? pressure;

  HandStroke(this.xy, [this.pressure])
      : assert(xy.length.isEven),
        assert(pressure == null || pressure.length * 2 == xy.length);

  int get length => xy.length ~/ 2;
  double x(int i) => xy[2 * i];
  double y(int i) => xy[2 * i + 1];

  HandStroke map(double Function(double x, double y) fx, double Function(double x, double y) fy) {
    final out = List<double>.filled(xy.length, 0);
    for (var i = 0; i < length; i++) {
      out[2 * i] = fx(x(i), y(i));
      out[2 * i + 1] = fy(x(i), y(i));
    }
    return HandStroke(out, pressure);
  }

  Map<String, Object?> toJson() => {'xy': [for (final v in xy) _round(v)], if (pressure != null) 'p': pressure};

  static HandStroke fromJson(Map<String, Object?> j) => HandStroke(
        [for (final v in j['xy'] as List) (v as num).toDouble()],
        j['p'] == null ? null : [for (final v in j['p'] as List) (v as num).toInt()],
      );
}

double _round(double v) => (v * 10000).roundToDouble() / 10000;

/// One way the person wrote one character: its strokes in glyph space and how much room it takes.
///
/// Glyph space: x runs from 0 at the left end of the ink, y from 0 at the baseline, both in x-heights of the writer (1 is the height of
/// their small letters). y grows downward as on a page, so the top of a small letter is at about -1, a capital reaches to about -1.5 and a
/// tail hangs to about +0.7.
class GlyphSample {
  final List<HandStroke> strokes;

  /// The width of the ink, in x-heights.
  final double advance;

  const GlyphSample(this.strokes, this.advance);

  Map<String, Object?> toJson() => {'adv': _round(advance), 's': [for (final s in strokes) s.toJson()]};

  static GlyphSample fromJson(Map<String, Object?> j) => GlyphSample([for (final s in j['s'] as List) HandStroke.fromJson((s as Map).cast())], (j['adv'] as num).toDouble());
}

/// How the person writes, measured on their sheet. Distances are in x-heights except [xHeight].
class HandMetrics {
  /// The height of their small letters on the sheet, in the units of the page the sheet was written on (logical pixels).
  final double xHeight;

  /// How far their writing leans: the sideways step for each step up, averaged over the letters (positive leans to the right). The
  /// samples already lean this way; it is kept to tell the person (and a later tool) what was found.
  final double slant;

  /// How much the lean differs from one letter to the next (standard deviation).
  final double slantSpread;

  /// How far the bottoms of the small letters wander from the baseline, and how much their height differs (standard deviations).
  final double baselineJitter, sizeJitter;

  /// The gap between two letters of a word (mean), and how much it differs; the gap between two words (mean).
  final double letterSpacing, spacingJitter, wordSpacing;

  const HandMetrics({
    required this.xHeight,
    this.slant = 0,
    this.slantSpread = 0.04,
    this.baselineJitter = 0.05,
    this.sizeJitter = 0.05,
    this.letterSpacing = 0.15,
    this.spacingJitter = 0.06,
    this.wordSpacing = 0.7,
  });

  Map<String, Object?> toJson() => {
        'xh': _round(xHeight),
        'slant': _round(slant),
        'slantSd': _round(slantSpread),
        'baseSd': _round(baselineJitter),
        'sizeSd': _round(sizeJitter),
        'gap': _round(letterSpacing),
        'gapSd': _round(spacingJitter),
        'word': _round(wordSpacing),
      };

  static HandMetrics fromJson(Map<String, Object?> j) => HandMetrics(
        xHeight: (j['xh'] as num).toDouble(),
        slant: (j['slant'] as num?)?.toDouble() ?? 0,
        slantSpread: (j['slantSd'] as num?)?.toDouble() ?? 0.04,
        baselineJitter: (j['baseSd'] as num?)?.toDouble() ?? 0.05,
        sizeJitter: (j['sizeSd'] as num?)?.toDouble() ?? 0.05,
        letterSpacing: (j['gap'] as num?)?.toDouble() ?? 0.15,
        spacingJitter: (j['gapSd'] as num?)?.toDouble() ?? 0.06,
        wordSpacing: (j['word'] as num?)?.toDouble() ?? 0.7,
      );
}

/// The person's samples and measures: what is kept (per profile, on this device) and what [HandWriter] writes from.
class HandProfile {
  /// The setting the app keeps it in. Not in the list of settings that sync (see `syncedSetting`): it stays on this device.
  static const String settingsKey = 'hand_profile';

  static const int version = 1;

  final HandMetrics metrics;

  /// Each character with the ways the person wrote it (one or more).
  final Map<String, List<GlyphSample>> glyphs;

  const HandProfile(this.metrics, this.glyphs);

  /// Whether there is enough to write with: small letters at least. (A person who wrote only the sheet's first half can still write
  /// lower-case text; what is missing is left out, see [HandWriter.skipped].)
  bool get usable => [for (final c in bodyLetters.split('')) glyphs[c]?.isNotEmpty ?? false].where((b) => b).length >= 6;

  String toJsonText() => jsonEncode({
        'v': version,
        'metrics': metrics.toJson(),
        'glyphs': {for (final e in glyphs.entries) e.key: [for (final s in e.value) s.toJson()]},
      });

  /// Reads what [toJsonText] wrote; null for text that is not that (damaged, or from a newer version).
  static HandProfile? fromJsonText(String? text) {
    if (text == null || text.isEmpty) return null;
    try {
      final j = (jsonDecode(text) as Map).cast<String, Object?>();
      if (j['v'] != version) return null;
      return HandProfile(
        HandMetrics.fromJson((j['metrics'] as Map).cast()),
        {
          for (final e in (j['glyphs'] as Map).entries)
            e.key as String: [for (final s in e.value as List) GlyphSample.fromJson((s as Map).cast())],
        },
      );
    } catch (_) {
      return null;
    }
  }
}

/// One box of the sheet: the character the person was asked to write and what they wrote, in the coordinates of the sheet (all boxes
/// share one, and their baselines line up roughly; the person's own baseline is found from what they wrote).
class CalibrationBox {
  final String char;
  final List<HandStroke> strokes;

  const CalibrationBox(this.char, this.strokes);
}

/// Makes a [HandProfile] from a finished sheet. Null when the small letters are too few to tell how big and where the baseline is.
HandProfile? buildHandProfile(List<CalibrationBox> boxes, {List<HandStroke> words = const []}) {
  final filled = [for (final b in boxes) if (b.strokes.any((s) => s.length > 0)) b];
  final body = [for (final b in filled) if (bodyLetters.contains(b.char)) b];
  if (body.length < 3) return null;

  final heights = [for (final b in body) _bounds(b.strokes).height];
  final bottoms = [for (final b in body) _bounds(b.strokes).bottom];
  final xh = _median(heights);
  if (xh <= 1e-6) return null;
  final baseline = _median(bottoms);

  final glyphs = <String, List<GlyphSample>>{};
  final slants = <double>[];
  for (final b in filled) {
    final r = _bounds(b.strokes);
    final strokes = [for (final s in b.strokes) if (s.length > 0) s.map((x, y) => (x - r.left) / xh, (x, y) => (y - baseline) / xh)];
    glyphs.putIfAbsent(b.char, () => []).add(GlyphSample(strokes, math.max(0.1, r.width / xh)));
    final lean = _slantOf(strokes);
    if (lean != null) slants.add(lean);
  }

  final sizes = [for (final h in heights) h / xh];
  final wander = [for (final v in bottoms) (v - baseline) / xh];
  var metrics = HandMetrics(
    xHeight: xh,
    slant: slants.isEmpty ? 0 : _mean(slants),
    slantSpread: slants.length < 3 ? 0.04 : _sd(slants),
    baselineJitter: _sd(wander),
    sizeJitter: _sd(sizes),
  );
  final spacing = _measureSpacing(words, xh);
  if (spacing != null) {
    metrics = HandMetrics(
      xHeight: metrics.xHeight,
      slant: metrics.slant,
      slantSpread: metrics.slantSpread,
      baselineJitter: metrics.baselineJitter,
      sizeJitter: metrics.sizeJitter,
      letterSpacing: spacing.letter,
      spacingJitter: spacing.letterSd,
      wordSpacing: spacing.word,
    );
  }
  return HandProfile(metrics, glyphs);
}

typedef _Spacing = ({double letter, double letterSd, double word});

/// The gaps along a written line: strokes that overlap sideways belong to one letter, the gaps between those letters are small (between
/// the letters of a word) or large (between words; more than half an x-height).
_Spacing? _measureSpacing(List<HandStroke> words, double xh) {
  final ink = [for (final s in words) if (s.length > 0) _bounds([s])]..sort((a, b) => a.left.compareTo(b.left));
  if (ink.length < 4) return null;
  final gaps = <double>[];
  var right = ink.first.right;
  for (final r in ink.skip(1)) {
    if (r.left <= right) {
      right = math.max(right, r.right);
    } else {
      gaps.add((r.left - right) / xh);
      right = r.right;
    }
  }
  final letter = [for (final g in gaps) if (g <= 0.5) g];
  final word = [for (final g in gaps) if (g > 0.5) g];
  if (letter.isEmpty && word.isEmpty) return null;
  return (
    letter: letter.isEmpty ? 0.15 : _mean(letter),
    letterSd: letter.length < 3 ? 0.06 : _sd(letter),
    word: word.isEmpty ? 0.7 : _mean(word),
  );
}

/// The lean of one letter: the sideways step for each step up along its strokes that are within 45 degrees of upright, weighted by their
/// length; null when the letter has too little upright stroke to say (a dot, a dash).
double? _slantOf(List<HandStroke> strokes) {
  var sum = 0.0, weight = 0.0;
  for (final s in strokes) {
    for (var i = 1; i < s.length; i++) {
      var dx = s.x(i) - s.x(i - 1), dy = s.y(i) - s.y(i - 1);
      if (dy.abs() <= dx.abs() || dy == 0) continue;
      if (dy > 0) {
        dx = -dx;
        dy = -dy;
      }
      final len = math.sqrt(dx * dx + dy * dy);
      sum += dx / -dy * len;
      weight += len;
    }
  }
  return weight < 0.5 ? null : sum / weight;
}

({double left, double right, double top, double bottom}) _boundsRaw(List<HandStroke> strokes) {
  var l = double.infinity, r = -double.infinity, t = double.infinity, b = -double.infinity;
  for (final s in strokes) {
    for (var i = 0; i < s.length; i++) {
      l = math.min(l, s.x(i));
      r = math.max(r, s.x(i));
      t = math.min(t, s.y(i));
      b = math.max(b, s.y(i));
    }
  }
  return (left: l, right: r, top: t, bottom: b);
}

class _Box {
  final double left, right, top, bottom;
  const _Box(this.left, this.right, this.top, this.bottom);
  double get width => right - left;
  double get height => bottom - top;
}

_Box _bounds(List<HandStroke> strokes) {
  final b = _boundsRaw(strokes);
  return _Box(b.left, b.right, b.top, b.bottom);
}

double _mean(List<double> v) => v.isEmpty ? 0 : v.reduce((a, b) => a + b) / v.length;

double _sd(List<double> v) {
  if (v.length < 2) return 0;
  final m = _mean(v);
  return math.sqrt(v.map((x) => (x - m) * (x - m)).reduce((a, b) => a + b) / (v.length - 1));
}

double _median(List<double> v) {
  final s = List.of(v)..sort();
  if (s.isEmpty) return 0;
  return s.length.isOdd ? s[s.length ~/ 2] : (s[s.length ~/ 2 - 1] + s[s.length ~/ 2]) / 2;
}

/// A written line as laid out: its points in the space of the text block (x from the left edge, y from the top; the first baseline is
/// [HandWriter.ascent] x-heights down), already in pixels.
class WrittenStroke {
  final List<Offset> points;
  final List<int>? pressures;

  const WrittenStroke(this.points, this.pressures);
}

/// The result of laying a text out.
class WrittenText {
  final List<WrittenStroke> strokes;

  /// The size of what was written (the longest line, and from the top of the first line to the bottom of the last).
  final double width, height;

  /// The characters that were left out because the person never wrote them (and have no other-case form), in order, once each.
  final List<String> skipped;

  const WrittenText(this.strokes, this.width, this.height, this.skipped);
}

/// Sets text in a person's hand. The same [seed] and the same text and settings give the same strokes (a text written again looks the
/// same; a new seed is a new "take").
class HandWriter {
  final HandProfile profile;

  /// Where the sample choices and jitter come from.
  final int seed;

  /// The height of small letters in the result; null: as the person wrote them on the sheet.
  final double? xHeight;

  /// How much of the person's measured variation is added on top of what the samples have of their own (1: all of it; the samples
  /// already differ, so a little less looks right).
  final double variation;

  /// The room above the first baseline for tall letters, and the distance from one baseline to the next, in x-heights.
  final double ascent;
  final double lineHeight;

  HandWriter(this.profile, {this.seed = 1, this.xHeight, this.variation = 0.7, this.ascent = 1.7, this.lineHeight = 2.6});

  /// What stands in for a character the person did not write: its other case, if they wrote that. (Nothing is invented for the rest:
  /// no accent is added to or taken off a letter, since a wrong one reads as a spelling mistake.) A character that has no sample and no
  /// stand-in is left out and leaves a gap of [_missingGap] x-heights, and is named in [WrittenText.skipped].
  List<GlyphSample>? _samplesFor(String c) {
    final own = profile.glyphs[c];
    if (own != null && own.isNotEmpty) return own;
    final other = c == c.toLowerCase() ? c.toUpperCase() : c.toLowerCase();
    final alt = other == c ? null : profile.glyphs[other];
    return alt == null || alt.isEmpty ? null : alt;
  }

  static const double _missingGap = 0.6;

  /// Lays [text] out, wrapping at [width] (in pixels; null: no wrapping, only line breaks of the text).
  WrittenText write(String text, {double? width}) {
    final rng = math.Random(seed);
    final m = profile.metrics;
    final px = xHeight ?? m.xHeight;
    final last = <String, int>{};
    final skipped = <String>[];

    double gauss() {
      final u = 1 - rng.nextDouble(), v = rng.nextDouble();
      return (math.sqrt(-2 * math.log(u)) * math.cos(2 * math.pi * v)).clamp(-2.5, 2.5).toDouble();
    }

    // Each word is made whole first (in x-heights, from x = 0), so that the choices made do not depend on where the lines break.
    _Word word(String w) {
      final out = _Word();
      var x = 0.0;
      for (final c in w.split('')) {
        final samples = _samplesFor(c);
        if (samples == null) {
          if (!skipped.contains(c)) skipped.add(c);
          x += _missingGap;
          continue;
        }
        var i = rng.nextInt(samples.length);
        if (samples.length > 1 && last[c] == i) i = (i + 1 + rng.nextInt(samples.length - 1)) % samples.length; // (not the same sample twice running)
        last[c] = i;
        final g = samples[i];
        final size = 1 + gauss() * m.sizeJitter * variation;
        final shear = gauss() * m.slantSpread * variation;
        final lift = gauss() * m.baselineJitter * variation;
        for (final s in g.strokes) {
          out.strokes.add(_Stroke([
            for (var k = 0; k < s.length; k++) Offset((x + (s.x(k) - shear * s.y(k)) * size), s.y(k) * size + lift),
          ], s.pressure));
        }
        x += g.advance * size + math.max(0, m.letterSpacing + gauss() * m.spacingJitter * variation);
      }
      out.width = math.max(0, x - m.letterSpacing);
      return out;
    }

    final lines = <List<_Placed>>[[]];
    var lineWidths = <double>[0];
    final limit = width == null ? double.infinity : width / px;
    void newLine() {
      lines.add([]);
      lineWidths.add(0);
    }

    final paragraphs = text.replaceAll('\r\n', '\n').replaceAll('\t', ' ').split('\n');
    for (var pi = 0; pi < paragraphs.length; pi++) {
      if (pi > 0) newLine();
      var first = true;
      for (final w in paragraphs[pi].split(' ')) {
        if (w.isEmpty) continue;
        var made = word(w);
        final space = first ? 0.0 : m.wordSpacing;
        final x0 = lineWidths.last;
        if (!first && x0 + space + made.width > limit && x0 > 0) {
          newLine();
          lines.last.add(_Placed(made, 0));
          lineWidths[lineWidths.length - 1] = made.width;
        } else {
          final at = x0 + (first || x0 == 0 ? 0 : space);
          lines.last.add(_Placed(made, at));
          lineWidths[lineWidths.length - 1] = at + made.width;
        }
        first = false;
      }
    }

    final out = <WrittenStroke>[];
    var widest = 0.0;
    for (var li = 0; li < lines.length; li++) {
      final baseline = ascent + li * lineHeight;
      widest = math.max(widest, lineWidths[li]);
      for (final p in lines[li]) {
        for (final s in p.word.strokes) {
          out.add(WrittenStroke([for (final o in s.points) Offset((o.dx + p.at) * px, (o.dy + baseline) * px)], s.pressure));
        }
      }
    }
    return WrittenText(out, widest * px, (ascent + (lines.length - 1) * lineHeight + 0.8) * px, skipped);
  }
}

class _Stroke {
  final List<Offset> points;
  final List<int>? pressure;
  _Stroke(this.points, this.pressure);
}

class _Word {
  final List<_Stroke> strokes = [];
  double width = 0;
}

class _Placed {
  final _Word word;
  final double at;
  _Placed(this.word, this.at);
}

/// Where writing of [height] that belongs to a text box at [box] goes on a page of [pageHeight] (null: a page without an end): below the
/// box, else above it. Null: it fits on neither side, and would run off the page.
Offset? handOrigin(Rect box, double height, {double? pageHeight}) {
  const gap = 8.0;
  if (pageHeight == null || box.bottom + gap + height <= pageHeight) return Offset(box.left, box.bottom + gap);
  return box.top - gap - height >= 0 ? Offset(box.left, box.top - gap - height) : null;
}

/// The strokes of the note's own model for [text], with the top left of the block at [origin], in the pen the person writes with now.
/// Every one is marked synthetic ([DrawingStroke.synthetic]). Pressure comes along from the samples (for a brush that uses it).
List<DrawingStroke> handStrokes(
  WrittenText text, {
  required Offset origin,
  required Color color,
  required double penWidth,
  String brush = penBrushId,
  String layer = baseLayerId,
  String? author,
}) {
  return [
    for (final s in text.strokes)
      if (s.points.isNotEmpty)
        DrawingStroke(
          color: color,
          width: penWidth,
          points: [for (final p in s.points) p + origin],
          pressures: s.pressures == null ? null : List.of(s.pressures!),
          brush: brush,
          layer: layer,
          author: author,
          synthetic: true,
        ),
  ];
}
