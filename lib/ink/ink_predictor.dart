import 'dart:math' as math;
import 'dart:ui' show Offset;

/// A point the pen is expected to reach, with the pressure it is expected to have (null when the line has none).
typedef PredictedPoint = ({Offset at, double? pressure});

/// Guesses where the pen will be a frame or two from now, from where it has been: the line being drawn is shown a little further
/// on, so that it does not trail the pen tip by the time the input takes to reach the screen. The guess is only ever painted (see
/// `ActiveInkPainter`); it never becomes a point of a line.
class InkPredictor {
  /// How far ahead, in frames (0: nothing is predicted).
  double frames;

  /// How long a frame is.
  final Duration frame;

  /// The speed below which nothing is predicted (units a second, in the space the points are in).
  final double minSpeed;

  /// The angle between the last two steps (in radians) above which the pen is turning too sharply to guess where it goes.
  final double sharpTurn;

  InkPredictor({this.frames = 1.5, this.frame = const Duration(microseconds: 16667), this.minSpeed = 60, this.sharpTurn = math.pi / 4});

  static const _keep = 6;
  final List<({Offset at, double t})> _samples = [];
  double? _pressure;

  /// How many samples are held.
  int get length => _samples.length;

  /// Forgets everything: the pen went down, went up, or the line ended in some other way.
  void reset() {
    _samples.clear();
    _pressure = null;
  }

  /// Takes a sample of the pen. Two samples at (nearly) the same time count as one, the later one wins.
  void add(Offset at, Duration time, {double? pressure}) {
    final t = time.inMicroseconds / 1e6;
    if (_samples.isNotEmpty && t - _samples.last.t < 0.0005) {
      if (t < _samples.last.t) return; // (time does not run backwards)
      _samples.removeLast();
    }
    _samples.add((at: at, t: t));
    if (_samples.length > _keep) _samples.removeAt(0);
    if (pressure != null) _pressure = pressure;
  }

  /// The points the pen is expected to pass, nearest first, none further than [maxLength] from the last sample in all; empty when
  /// there is nothing to say (too few samples, too slow, a sharp turn, or the setting is off).
  List<PredictedPoint> predict({double maxLength = 20}) {
    final n = _samples.length;
    if (frames <= 0 || maxLength <= 0 || n < 3) return const [];
    // the velocity of each step, and the time in the middle of it
    final vs = <Offset>[], ts = <double>[];
    for (var i = 1; i < n; i++) {
      final dt = _samples[i].t - _samples[i - 1].t;
      if (dt <= 0) continue;
      vs.add((_samples[i].at - _samples[i - 1].at) / dt);
      ts.add((_samples[i].t + _samples[i - 1].t) / 2);
    }
    if (vs.length < 2) return const [];
    // a sharp turn between the last two steps of any length
    final a = _samples[n - 1].at - _samples[n - 2].at, b = _samples[n - 2].at - _samples[n - 3].at;
    if (a.distance > 0.01 && b.distance > 0.01) {
      final cos = (a.dx * b.dx + a.dy * b.dy) / (a.distance * b.distance);
      if (math.acos(cos.clamp(-1.0, 1.0)) > sharpTurn) return const [];
    }
    // the newer half against the older half of the steps (the newest steps weigh most)
    final half = vs.length ~/ 2;
    Offset mean(int from, int to) {
      var sum = Offset.zero;
      var w = 0.0;
      for (var i = from; i < to; i++) {
        final weight = (i + 1).toDouble();
        sum += vs[i] * weight;
        w += weight;
      }
      return sum / w;
    }

    double mid(int from, int to) => ts.sublist(from, to).reduce((x, y) => x + y) / (to - from);
    final v = mean(half, vs.length);
    final speed = v.distance;
    if (speed < minSpeed) return const [];
    final dir = v / speed;
    // acceleration along the way the pen goes (what it does sideways is the turn, left out); halved: it is a guess of a guess
    final dtMid = mid(half, vs.length) - mid(0, half);
    var along = 0.0;
    if (dtMid > 0.001) {
      final old = mean(0, half);
      along = ((v - old).dx * dir.dx + (v - old).dy * dir.dy) / dtMid * 0.5;
    }
    var horizon = frames * frame.inMicroseconds / 1e6;
    // slowing down: no further than where it would stop
    if (along < 0) horizon = math.min(horizon, speed / -along);
    final last = _samples.last.at;
    double reach(double time) => math.max(0.0, speed * time + 0.5 * along * time * time);
    var total = reach(horizon);
    if (total <= 0.05) return const [];
    // never further than the cap
    final scale = total > maxLength ? maxLength / total : 1.0;
    total *= scale;
    return [
      for (final f in const [0.5, 1.0]) (at: last + dir * (total * f), pressure: _pressure),
    ];
  }
}
