import 'package:flutter/material.dart' hide Text;
import 'package:flutter/scheduler.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/language.dart';
import '../l10n/text.dart';
import 'package:notation_content/models/canvas_models.dart';
import '../painters/canvas_painters.dart';
import '../replay/replay_timeline.dart';

/// The lines of [pages] (page index to lines, in drawing order) as one list in replay order: page after page.
List<(int, DrawingStroke)> replayLinesOf(Map<int, List<DrawingStroke>> pages) {
  final keys = pages.keys.toList()..sort();
  return [
    for (final k in keys)
      for (final s in pages[k]!)
        if (s.points.isNotEmpty) (k, s),
  ];
}

/// The first [fraction] of [s] as a line of its own (a copy: [s] is never touched), for the line that is being drawn.
DrawingStroke partOfStroke(DrawingStroke s, double fraction) {
  final n = (s.points.length * fraction).ceil().clamp(1, s.points.length);
  return DrawingStroke(
    id: s.id,
    color: s.color,
    width: s.width,
    points: s.points.sublist(0, n),
    dash: s.dash,
    synthetic: s.synthetic,
    fill: n == s.points.length ? s.fill : null,
    pressures: s.pressures?.sublist(0, n.clamp(0, s.pressures!.length)),
    brush: s.brush,
    layer: s.layer,
  );
}

/// "Replay writing": a note or a page written again line by line in the order it was drawn, with play and pause, a speed, a scrubber
/// and "Skip pauses". It only looks: it never changes the lines it is given.
class ReplayScreen extends StatefulWidget {
  /// The lines in drawing order with their page (see [replayLinesOf]).
  final List<(int, DrawingStroke)> lines;

  /// Where some lines were written in a lecture recording, by id (see [ReplayTimeline]); empty if not known.
  final Map<String, int> anchorsMs;
  final double pressureSensitivity;

  const ReplayScreen({super.key, required this.lines, this.anchorsMs = const {}, this.pressureSensitivity = 0.6});

  @override
  State<ReplayScreen> createState() => _ReplayScreenState();
}

class _ReplayScreenState extends State<ReplayScreen> with SingleTickerProviderStateMixin {
  static const _speeds = [1, 2, 5, 10];

  late Ticker _ticker;
  late ReplayTimeline _timeline;
  bool _skipPauses = false;
  int _speed = 1;
  bool _playing = true;
  double _posMs = 0;
  Duration _last = Duration.zero;
  final ValueNotifier<int> _frame = ValueNotifier(0);

  @override
  void initState() {
    super.initState();
    _timeline = _makeTimeline();
    _ticker = createTicker(_tick);
    if (_timeline.length > 0) _ticker.start();
  }

  ReplayTimeline _makeTimeline() => ReplayTimeline.build(widget.lines, anchorsMs: widget.anchorsMs, skipPauses: _skipPauses);

  void _tick(Duration elapsed) {
    final dt = elapsed - _last;
    _last = elapsed;
    if (!_playing) return;
    _posMs += dt.inMicroseconds / 1000 * _speed;
    if (_posMs >= _timeline.totalMs) {
      _posMs = _timeline.totalMs.toDouble();
      _playing = false;
      setState(() {});
    }
    _frame.value++;
  }

  void _togglePlay() {
    setState(() {
      if (!_playing && _posMs >= _timeline.totalMs) _posMs = 0; // (a finished replay starts again)
      _playing = !_playing;
    });
    _frame.value++;
  }

  void _setSkip(bool v) {
    final count = _timeline.countAt(_posMs.round());
    final atEnd = _posMs >= _timeline.totalMs;
    setState(() {
      _skipPauses = v;
      _timeline = _makeTimeline();
      _posMs = atEnd ? _timeline.totalMs.toDouble() : (count == 0 ? 0 : _timeline.steps[count - 1].startMs.toDouble());
    });
    _frame.value++;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final empty = _timeline.length == 0;
    return Scaffold(
      key: const ValueKey('replay-screen'),
      appBar: AppBar(title: Text(tr('Replay writing'))),
      body: SafeArea(
        child: Column(children: [
          Expanded(
            child: empty
                ? Center(child: Text(tr('There is no writing to replay yet.')))
                : Padding(
                    padding: const EdgeInsets.all(12),
                    child: ValueListenableBuilder<int>(
                      valueListenable: _frame,
                      builder: (context, _, _) {
                        final ms = _posMs.round();
                        final count = _timeline.countAt(ms);
                        final page = _timeline.steps[(count == 0 ? 1 : count) - 1].page;
                        return Column(children: [
                          Expanded(
                            child: DecoratedBox(
                              decoration: BoxDecoration(color: scheme.surfaceContainerLowest, border: Border.all(color: scheme.outlineVariant)),
                              child: ClipRect(
                                child: CustomPaint(
                                  key: const ValueKey('replay-canvas'),
                                  size: Size.infinite,
                                  painter: _ReplayPainter(_timeline, ms, count, page, widget.pressureSensitivity),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(tr('Page {n}', {'n': '${page + 1}'}), style: textTheme.labelMedium),
                        ]);
                      },
                    ),
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Column(children: [
              ValueListenableBuilder<int>(
                valueListenable: _frame,
                builder: (context, _, _) {
                  final ms = _posMs.round();
                  return Row(children: [
                    Expanded(
                      child: Slider(
                        key: const ValueKey('replay-scrubber'),
                        value: _timeline.fractionAt(ms),
                        onChanged: empty
                            ? null
                            : (f) {
                                _posMs = _timeline.msAtFraction(f).toDouble();
                                _frame.value++;
                              },
                      ),
                    ),
                    Text.verbatim('${_timeline.countAt(ms)} / ${_timeline.length}', style: textTheme.labelMedium),
                  ]);
                },
              ),
              Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                IconButton.filled(
                  key: const ValueKey('replay-play'),
                  tooltip: tr(_playing ? 'Pause' : 'Play'),
                  icon: Icon(_playing ? Symbols.pause : Symbols.play_arrow),
                  onPressed: empty ? null : _togglePlay,
                ),
                for (final s in _speeds)
                  ChoiceChip(
                    key: ValueKey('replay-speed-$s'),
                    label: Text.verbatim('${s}x'),
                    selected: _speed == s,
                    onSelected: (_) => setState(() => _speed = s),
                  ),
                FilterChip(
                  key: const ValueKey('replay-skip-pauses'),
                  label: Text(tr('Skip pauses')),
                  selected: _skipPauses,
                  onSelected: empty ? null : _setSkip,
                ),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _ReplayPainter extends CustomPainter {
  final ReplayTimeline timeline;
  final int ms, count, page;
  final double sensitivity;

  _ReplayPainter(this.timeline, this.ms, this.count, this.page, this.sensitivity);

  @override
  void paint(Canvas canvas, Size size) {
    // the room of the page: all lines of it, so that the view does not jump while they are drawn
    Rect? box;
    for (final s in timeline.steps) {
      if (s.page != page) continue;
      final b = s.stroke.points.box.inflate(s.stroke.width);
      box = box == null ? b : box.expandToInclude(b);
    }
    if (box == null || box.isEmpty) return;
    final scale = (size.width / box.width).clamp(0.0, size.height / box.height);
    final dx = (size.width - box.width * scale) / 2, dy = (size.height - box.height * scale) / 2;
    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(scale);
    canvas.translate(-box.left, -box.top);
    final done = <DrawingStroke>[];
    DrawingStroke? partial;
    for (var i = 0; i < count; i++) {
      final s = timeline.steps[i];
      if (s.page != page) continue;
      final p = timeline.progressOf(i, ms);
      if (p >= 1) {
        done.add(s.stroke);
      } else {
        partial = partOfStroke(s.stroke, p);
      }
    }
    if (partial != null) done.add(partial);
    paintStrokes(canvas, done, sensitivity);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ReplayPainter old) => old.ms != ms || old.count != count || old.page != page || !identical(old.timeline, timeline);
}
