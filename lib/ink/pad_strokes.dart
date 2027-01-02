import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'package:notation_content/models/canvas_models.dart';
import '../painters/canvas_painters.dart' show paintStrokes;

/// The writing of one writing pad: its lines, what can be taken back, and whether the pen is down. The pad draws into it, what reads the
/// writing listens to it (see `PadAnswer`).
class PadStrokes extends ChangeNotifier {
  final List<DrawingStroke> strokes = [];

  /// Goes up with every change of the lines: what a reading was made of.
  int get revision => _revision;
  int _revision = 0;

  /// Whether a line is being drawn.
  bool get drawing => _drawing;
  bool _drawing = false;

  final _history = <List<DrawingStroke>>[];

  bool get isEmpty => strokes.isEmpty;
  bool get isNotEmpty => strokes.isNotEmpty;
  bool get canUndo => _history.isNotEmpty;

  set drawing(bool v) {
    if (_drawing == v || _disposed) return; // (a pad taken away with the pen down ends its line after the answer is gone)
    _drawing = v;
    notifyListeners();
  }

  void add(DrawingStroke s) {
    _keep();
    strokes.add(s);
    _changed();
  }

  /// Takes the lines the eraser touched away, between [from] and [to] (the sweep of the pen); true when there was one. All that one
  /// pull of the eraser took ([first]: it begins now) comes back with one undo.
  bool erase(ui.Offset from, ui.Offset to, double radius, {required bool first}) {
    final hit = [for (final s in strokes) if (s.isNear(to, radius, from: from)) s];
    if (hit.isEmpty) return false;
    if (first) _keep();
    strokes.removeWhere(hit.contains);
    _changed();
    return true;
  }

  void clear() {
    if (strokes.isEmpty) return;
    _keep();
    strokes.clear();
    _changed();
  }

  void undo() {
    if (_history.isEmpty) return;
    strokes
      ..clear()
      ..addAll(_history.removeLast());
    _changed();
  }

  void _keep() {
    _history.add([...strokes]);
    if (_history.length > 100) _history.removeAt(0);
  }

  void _changed() {
    _revision++;
    notifyListeners();
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// The writing of several pads as one, each under the one before.
List<DrawingStroke> stackedWriting(Iterable<List<DrawingStroke>> pads) {
  final out = <DrawingStroke>[];
  var top = 0.0;
  for (final strokes in pads) {
    if (strokes.isEmpty) continue;
    var box = strokes.first.points.box;
    for (final s in strokes.skip(1)) {
      box = box.expandToInclude(s.points.box);
    }
    final by = ui.Offset(0, top - box.top);
    out.addAll([for (final s in strokes) DrawingStroke(color: s.color, width: s.width, points: [for (final p in s.points) p + by], pressures: s.pressures == null ? null : [...s.pressures!], brush: s.brush)]);
    top += box.height + 24;
  }
  return out;
}

/// A picture of writing: a PNG and its size in pixels.
typedef PadPicture = ({Uint8List png, int width, int height});

/// [strokes] as a small picture, black on white and cut to the writing: what is kept with an answer. Null: there is nothing.
Future<PadPicture?> padPicture(List<DrawingStroke> strokes, {double sensitivity = 0.6, int widest = 900, int tallest = 600}) async {
  final drawn = [
    for (final s in strokes)
      if (s.points.length >= 2)
        DrawingStroke(color: const ui.Color(0xFF000000), width: s.width, points: [...s.points], pressures: s.pressures == null ? null : [...s.pressures!], brush: s.brush),
  ];
  if (drawn.isEmpty) return null;
  var box = drawn.first.points.box;
  for (final s in drawn.skip(1)) {
    box = box.expandToInclude(s.points.box);
  }
  box = box.inflate(10);
  final scale = math.min(2.0, math.min(widest / box.width, tallest / box.height));
  final width = math.max(1, (box.width * scale).round()), height = math.max(1, (box.height * scale).round());
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()), ui.Paint()..color = const ui.Color(0xFFFFFFFF));
  canvas.scale(scale);
  canvas.translate(-box.left, -box.top);
  paintStrokes(canvas, drawn, sensitivity);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data == null ? null : (png: data.buffer.asUint8List(), width: width, height: height);
  } finally {
    image.dispose();
  }
}
