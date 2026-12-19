import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../data/settings_repository.dart';
import '../ink/hand_synth.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';
import '../widgets/paper.dart';

/// The person's own hand, as far as this device knows it: null until it is loaded, or while there is no sheet yet. One for the whole app
/// (it is a setting of the device, not of a note); the editor's button listens to it and the sheet sets it when it is saved.
final ValueNotifier<HandProfile?> currentHandProfile = ValueNotifier<HandProfile?>(null);

/// The sheet the person writes their own letters on, so that typed text can be written out in their hand (see `hand_synth.dart`): a box
/// for each character, three boxes each, and a line of words for the spacing. Every box says which character it holds, so nothing has to
/// be recognised: what is written in it is that character's sample. Samples come only from this sheet, from the person using it.
///
/// The writing surface here is small and its own (a pointer listener that keeps points and pen pressure as the editor does, in the same
/// 0-255 range): the editor's canvas is a whole page with zoom, layers and tools, which a box on a sheet has no use for. Strokes are kept
/// as [HandStroke]s and become the note's own strokes only when text is written out (see [handStrokes]).
///
/// A box can be cleared and written again. Saving makes the profile out of what is filled in and keeps it on this device (see
/// [HandProfile.settingsKey]); it replaces an earlier one (a sheet is quick to write again; merging two would mix two days' hands).
class HandCalibrationScreen extends StatefulWidget {
  final SettingsRepository settings;

  /// Which characters to ask for (the whole sheet by default); a test asks for a few.
  final String characters;

  const HandCalibrationScreen({super.key, required this.settings, this.characters = calibrationCharacters});

  @override
  State<HandCalibrationScreen> createState() => _HandCalibrationScreenState();
}

/// How the sheet's boxes are drawn: the box, and where the guide lines are in it (the baseline, and the top of a small letter). The
/// person's own size and baseline are measured from what they write, not from these; the guides only keep the boxes alike.
const double _boxW = 96, _boxH = 110, _baselineY = 74, _bodyTopY = 46;
const int _perCharacter = 3;
const String _wordsKey = 'words';

class _HandCalibrationScreenState extends State<HandCalibrationScreen> {
  /// What is written, by box: 'a#0', 'a#1', 'a#2', and 'words'.
  final Map<String, List<HandStroke>> _ink = {};
  bool _saving = false;

  int get _filledBoxes => _ink.entries.where((e) => e.key != _wordsKey && e.value.isNotEmpty).length;

  /// A stroke began in a box (it grows in place afterwards: the box asks for a repaint), or the box was cleared.
  void _begin(String key, HandStroke stroke) => setState(() => (_ink[key] ??= []).add(stroke));
  void _clear(String key) => setState(() => _ink[key] = []);

  HandProfile? _profile() {
    final boxes = <CalibrationBox>[];
    for (final c in widget.characters.split('')) {
      for (var i = 0; i < _perCharacter; i++) {
        final s = _ink['$c#$i'];
        if (s != null && s.isNotEmpty) boxes.add(CalibrationBox(c, s));
      }
    }
    return buildHandProfile(boxes, words: _ink[_wordsKey] ?? const []);
  }

  Future<void> _save() async {
    final profile = _profile();
    if (profile == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Write at least three small letters first (for example a, e, o, n), so that your size and baseline can be measured.'))));
      return;
    }
    setState(() => _saving = true);
    await widget.settings.set(HandProfile.settingsKey, profile.toJsonText());
    currentHandProfile.value = profile;
    if (mounted) Navigator.of(context).pop(profile);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final chars = widget.characters.split('');
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Your handwriting')),
        actions: [
          TextButton(key: const ValueKey('hand-save'), onPressed: _saving || _filledBoxes == 0 ? null : _save, child: Text(tr('Save'))),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(Paper.marginPhone),
        children: [
          Text(
            tr('Write each character in its boxes, as you normally would, sitting on the line. Three of each is enough; skip what you do not need. This is only used to write typed text out in your hand, and stays on this device. Do not use it for signatures.'),
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: Paper.gapM),
          Text(tr('{n} boxes written', {'n': _filledBoxes}), key: const ValueKey('hand-count'), style: theme.textTheme.labelMedium),
          const SizedBox(height: Paper.gapL),
          PaperSection(tr('A line of words')),
          Text(tr('Write: {words}', {'words': calibrationWords}), style: theme.textTheme.bodySmall),
          const SizedBox(height: Paper.gapS),
          _CalibrationBoxView(key: const ValueKey('hand-box-words'), width: 760, strokes: _ink[_wordsKey] ?? const [], onBegin: (s) => _begin(_wordsKey, s), onRepaint: () => setState(() {}), onClear: () => _clear(_wordsKey)),
          const SizedBox(height: Paper.gapL),
          PaperSection(tr('Characters')),
          for (final c in chars)
            Padding(
              padding: const EdgeInsets.only(bottom: Paper.gapM),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(width: 40, child: Text.verbatim(c, style: theme.textTheme.headlineSmall)),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (var i = 0; i < _perCharacter; i++)
                            Padding(
                              padding: const EdgeInsets.only(right: Paper.gapM),
                              child: _CalibrationBoxView(key: ValueKey('hand-box-$c#$i'), width: _boxW, strokes: _ink['$c#$i'] ?? const [], onBegin: (s) => _begin('$c#$i', s), onRepaint: () => setState(() {}), onClear: () => _clear('$c#$i')),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// One box: a ruled square the person writes in, with a button to clear it.
class _CalibrationBoxView extends StatelessWidget {
  final double width;
  final List<HandStroke> strokes;
  final ValueChanged<HandStroke> onBegin;
  final VoidCallback onRepaint, onClear;

  const _CalibrationBoxView({super.key, required this.width, required this.strokes, required this.onBegin, required this.onRepaint, required this.onClear});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      children: [
        RawGestureDetector(
          gestures: {
            _InkRecognizer: GestureRecognizerFactoryWithHandlers<_InkRecognizer>(
              () => _InkRecognizer(),
              (r) {
                r.onStart = onBegin;
                r.onChange = onRepaint;
              },
            ),
          },
          child: Container(
            width: width,
            height: _boxH,
            decoration: BoxDecoration(
              color: scheme.surface,
              border: Border.all(color: scheme.outlineVariant),
              borderRadius: BorderRadius.circular(Paper.radius),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(Paper.radius),
              child: CustomPaint(painter: _BoxPainter(strokes, scheme.onSurface, scheme.outlineVariant)),
            ),
          ),
        ),
        if (strokes.isNotEmpty)
          Positioned(
            right: 0,
            top: 0,
            child: IconButton(
              key: const ValueKey('hand-box-clear'),
              tooltip: tr('Write this again'),
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              icon: const Icon(Symbols.close),
              onPressed: onClear,
            ),
          ),
      ],
    );
  }
}

class _BoxPainter extends CustomPainter {
  final List<HandStroke> strokes;
  final Color ink, guide;

  _BoxPainter(this.strokes, this.ink, this.guide);

  @override
  void paint(Canvas canvas, Size size) {
    final g = Paint()
      ..color = guide
      ..strokeWidth = 1;
    canvas.drawLine(const Offset(0, _baselineY), Offset(size.width, _baselineY), g);
    canvas.drawLine(const Offset(0, _bodyTopY), Offset(size.width, _bodyTopY), g..color = guide.withValues(alpha: 0.5));
    final p = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (final s in strokes) {
      if (s.length == 0) continue;
      if (s.length == 1) {
        canvas.drawCircle(Offset(s.x(0), s.y(0)), 1.4, p..style = PaintingStyle.fill);
        p.style = PaintingStyle.stroke;
        continue;
      }
      final path = Path()..moveTo(s.x(0), s.y(0));
      for (var i = 1; i < s.length; i++) {
        path.lineTo(s.x(i), s.y(i));
      }
      canvas.drawPath(path, p);
    }
  }

  @override
  bool shouldRepaint(_BoxPainter old) => true;
}

/// Takes a pointer at once (so a list that scrolls does not take a finger that writes) and makes one [HandStroke] of it, with the pen's
/// pressure in 0..255 (null for a finger or a mouse). The stroke is handed over when it starts and is added to in place.
class _InkRecognizer extends OneSequenceGestureRecognizer {
  void Function(HandStroke stroke)? onStart;
  VoidCallback? onChange;

  List<double>? _xy;
  List<int>? _pressure;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    startTrackingPointer(event.pointer, event.transform);
    resolve(GestureDisposition.accepted);
    _xy = [event.localPosition.dx, event.localPosition.dy];
    _pressure = event.kind == PointerDeviceKind.stylus && event.pressureMax > event.pressureMin ? [_press(event)] : null;
    onStart?.call(HandStroke(_xy!, _pressure));
  }

  int _press(PointerEvent e) => (((e.pressure - e.pressureMin) / (e.pressureMax - e.pressureMin)).clamp(0.0, 1.0) * 255).round();

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent) {
      final xy = _xy;
      if (xy == null) return;
      final dx = event.localPosition.dx - xy[xy.length - 2], dy = event.localPosition.dy - xy[xy.length - 1];
      if (dx * dx + dy * dy < 0.25) return;
      xy
        ..add(event.localPosition.dx)
        ..add(event.localPosition.dy);
      _pressure?.add(_press(event));
      onChange?.call();
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      stopTrackingPointer(event.pointer);
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _xy = null;
    _pressure = null;
  }

  @override
  String get debugDescription => 'ink';
}
