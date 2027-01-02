import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../data/settings_repository.dart';
import '../ink/ink_predictor.dart';
import '../ink/pad_strokes.dart';
import '../ink/palm.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import 'package:notation_content/models/canvas_models.dart';
import '../painters/canvas_painters.dart';
import '../style/paper_tokens.dart';
import '../style/stylus_settings.dart';

/// A strip to write on by hand, with the pen as it is on a page (the line is shown a little ahead of the pen, a resting palm does not
/// write, the eraser end and the side button rub out) and buttons to rub out, take back and clear. It never scrolls what is behind it.
/// Fingers write on it while no pen has been seen, as the pen settings say.
class WritingPad extends StatefulWidget {
  final PadStrokes ink;
  final double height;

  /// False: the writing is shown and nothing can be changed (an answer that is being marked).
  final bool enabled;

  /// The pen as the person set it; null: as it comes.
  final StylusSettings? stylus;

  /// Where it is remembered that a pen has been used (the same note of it as the editor's).
  final SettingsRepository? settings;

  /// What the pad is called for a screen reader.
  final String? label;

  const WritingPad({super.key, required this.ink, required this.height, this.enabled = true, this.stylus, this.settings, this.label});

  @override
  State<WritingPad> createState() => _WritingPadState();
}

class _WritingPadState extends State<WritingPad> {
  static const _penSeenKey = 'pen_seen';
  static const _eraserRadius = 10.0;

  final _tick = ValueNotifier<int>(0);
  bool _penSeen = false, _eraser = false, _refused = false;
  final _palms = PalmFilter();

  /// Whether the pen has been on this pad: a touch after that is the hand that holds it, and is told nothing.
  bool _penHere = false;

  int? _pointer;
  bool _finger = false, _rubbing = false, _rubbed = false;
  DrawingStroke? _stroke;
  Offset _last = Offset.zero;
  InkPredictor? _predictor;
  double? _lastPressure;
  Size _size = Size.zero;

  @override
  void initState() {
    super.initState();
    unawaited(_loadPenSeen());
  }

  Future<void> _loadPenSeen() async {
    final seen = await widget.settings?.get(_penSeenKey) == '1';
    if (mounted && seen) setState(() => _penSeen = true);
  }

  @override
  void didUpdateWidget(WritingPad old) {
    super.didUpdateWidget(old);
    if (old.ink != widget.ink || !widget.enabled) _letGoLater(old.ink);
  }

  @override
  void dispose() {
    _letGoLater(widget.ink);
    _tick.dispose();
    super.dispose();
  }

  /// Lets go of the line that is being drawn.
  void _drop() {
    if (_pointer == null) return;
    _pointer = null;
    _stroke = null;
    _predictor = null;
    _tick.value++;
    widget.ink.drawing = false;
  }

  /// [_drop] while the tree is being built or taken down: what listens to [ink] is told when that is done.
  void _letGoLater(PadStrokes ink) {
    if (_pointer == null) return;
    _pointer = null;
    _stroke = null;
    _predictor = null;
    WidgetsBinding.instance.addPostFrameCallback((_) => ink.drawing = false);
  }

  static bool _isPen(PointerEvent e) => e.kind == PointerDeviceKind.stylus || e.kind == PointerDeviceKind.invertedStylus;

  bool _drawsWith(PointerEvent e) {
    if (_isPen(e)) {
      _penHere = true;
      if (_refused) setState(() => _refused = false);
      if (!_penSeen) {
        _penSeen = true;
        unawaited(widget.settings?.set(_penSeenKey, '1'));
      }
      return true;
    }
    if (e.kind != PointerDeviceKind.touch) return true;
    if (_palms.isPalm(e, penUsed: _penSeen)) return false;
    return switch (widget.stylus?.fingers ?? FingerMode.auto) { FingerMode.draw => true, FingerMode.scroll => false, FingerMode.auto => !_penSeen };
  }

  Offset _inside(Offset p) => Offset(p.dx.clamp(0.0, _size.width), p.dy.clamp(0.0, _size.height));

  double? _pressureOf(PointerEvent e) {
    if (e.kind != PointerDeviceKind.stylus || !(widget.stylus?.pressure ?? true)) return null;
    final range = e.pressureMax - e.pressureMin;
    if (range <= 0) return null;
    final raw = ((e.pressure - e.pressureMin) / range).clamp(0.0, 1.0);
    final p = widget.stylus?.response(raw, lean: (e.tilt / 1.5708).clamp(0.0, 1.0)) ?? raw;
    _lastPressure = _lastPressure == null ? p : _lastPressure! * 0.6 + p * 0.4;
    return _lastPressure;
  }

  bool _rubsWith(PointerEvent e) =>
      _eraser ||
      e.kind == PointerDeviceKind.invertedStylus ||
      (e.kind == PointerDeviceKind.stylus && (e.buttons & (kPrimaryStylusButton | kSecondaryStylusButton)) != 0 && (widget.stylus?.barrel ?? BarrelAction.erase) == BarrelAction.erase);

  void _down(PointerDownEvent e) {
    if (!widget.enabled) return;
    if (_isPen(e) && _pointer != null && _finger) _drop(); // (the hand came down before the pen did)
    if (_pointer != null) return; // (a palm, or a second finger)
    if (e.kind == PointerDeviceKind.mouse && e.buttons != kPrimaryButton) return;
    if (!_drawsWith(e)) {
      if (!_palms.isPalm(e, penUsed: _penSeen) && !_refused && !_penHere) setState(() => _refused = true);
      return;
    }
    _pointer = e.pointer;
    _finger = e.kind == PointerDeviceKind.touch;
    _rubbing = _rubsWith(e);
    _rubbed = false;
    final at = _inside(e.localPosition);
    _last = at;
    _lastPressure = null;
    widget.ink.drawing = true;
    if (_rubbing) return _rub(at);
    final stroke = DrawingStroke(color: Theme.of(context).colorScheme.onSurface, width: _finger ? 3 : 2.2, points: [at]);
    final pressure = _pressureOf(e);
    if (pressure != null) stroke.pressures = [(pressure * 255).round()];
    _stroke = stroke;
    final frames = widget.stylus?.effectivePredictFrames ?? 1.5;
    _predictor = frames > 0 && e.kind == PointerDeviceKind.stylus ? (InkPredictor(frames: frames)..add(at, e.timeStamp, pressure: pressure)) : null;
    _tick.value++;
  }

  void _rub(Offset at) {
    _rubbed = widget.ink.erase(_last, at, _eraserRadius, first: !_rubbed) || _rubbed;
    _last = at;
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer != _pointer) return;
    final at = _inside(e.localPosition);
    if (_rubbing) return _rub(at);
    final stroke = _stroke;
    if (stroke == null) return;
    _predictor?.add(at, e.timeStamp, pressure: _lastPressure);
    if ((at - stroke.points.last).distance < 0.5) return;
    stroke.points.add(at);
    final pr = stroke.pressures;
    if (pr != null) pr.add(((_pressureOf(e) ?? pr.last / 255) * 255).round());
    _tick.value++;
  }

  void _up(PointerEvent e) {
    _palms.forget(e.pointer);
    if (e.pointer != _pointer) return;
    final stroke = _stroke;
    _pointer = null;
    _stroke = null;
    _predictor = null;
    _tick.value++; // (the layer of the line being drawn shows it no more)
    if (stroke != null) {
      // (a dot: of an i, a full stop, the point of a decimal)
      if (stroke.points.length < 2) stroke.points.add(stroke.points.first + const Offset(0.1, 0));
      final pr = stroke.pressures;
      if (pr != null && pr.length != stroke.points.length) stroke.pressures = null;
      stroke.simplify(0.25);
      widget.ink.add(stroke);
    }
    widget.ink.drawing = false;
  }

  Widget _button(String key, String tip, IconData icon, VoidCallback? onPressed, {bool? on}) => IconButton(
        key: ValueKey(key),
        tooltip: tip,
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        isSelected: on,
        icon: Icon(icon, size: 18, fill: on == true ? 1 : 0),
        onPressed: onPressed,
      );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final sensitivity = widget.stylus?.effectiveSensitivity ?? 0.6;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        height: widget.height,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(color: scheme.surface, border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(Paper.radius)),
        child: LayoutBuilder(builder: (context, box) {
          _size = box.biggest;
          return ListenableBuilder(
            listenable: widget.ink,
            builder: (context, _) => Stack(fit: StackFit.expand, children: [
              Positioned(left: Paper.gapXL, right: Paper.gapXL, bottom: Paper.gapXL, child: Container(height: 1, color: scheme.outlineVariant)),
              Semantics(
                container: true,
                label: widget.label ?? tr('Writing pad: write your answer with a pen or a finger'),
                child: RawGestureDetector(
                  // (claimed at once, so that nothing behind the pad scrolls or goes back while it is written on)
                  gestures: {
                    if (widget.enabled) EagerGestureRecognizer: GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(EagerGestureRecognizer.new, (_) {}),
                  },
                  behavior: HitTestBehavior.opaque,
                  child: Listener(
                    key: const ValueKey('writing-pad'),
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: _down,
                    onPointerMove: _move,
                    onPointerUp: _up,
                    onPointerCancel: _up,
                    child: Stack(fit: StackFit.expand, children: [
                      RepaintBoundary(child: CustomPaint(painter: InkLayerPainter(strokes: widget.ink.strokes, pressureSensitivity: sensitivity))),
                      RepaintBoundary(
                        child: CustomPaint(
                          painter: ActiveInkPainter(
                            () => _stroke,
                            repaint: _tick,
                            pressureSensitivity: sensitivity,
                            tail: () {
                              final ahead = _predictor?.predict();
                              if (ahead == null || ahead.isEmpty) return null;
                              final pr = [for (final p in ahead) if (p.pressure != null) (p.pressure! * 255).round()];
                              return (points: [for (final p in ahead) _inside(p.at)], pressures: pr.length == ahead.length ? pr : null);
                            },
                          ),
                        ),
                      ),
                    ]),
                  ),
                ),
              ),
              if (widget.enabled)
                Positioned(
                  top: 0,
                  right: 0,
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    _button('pad-eraser', tr('Eraser'), Symbols.ink_eraser, () => setState(() => _eraser = !_eraser), on: _eraser),
                    _button('pad-undo', tr('Undo'), Symbols.undo, widget.ink.canUndo ? widget.ink.undo : null),
                    _button('pad-clear', tr('Clear'), Symbols.close, widget.ink.isNotEmpty ? widget.ink.clear : null),
                  ]),
                ),
            ]),
          );
        }),
      ),
      if (_refused && widget.enabled)
        Padding(
          padding: const EdgeInsets.only(top: Paper.gapM),
          child: Text('Write with the pen. To write with a finger, change it in the pen settings.', key: const ValueKey('pad-pen-only'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
        ),
    ]);
  }
}
