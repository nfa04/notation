import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:notation_content/models/canvas_models.dart';
import 'ink_clusters.dart' show linesOfWriting;
import 'ink_prefetcher.dart' show InkReading, onlyMaths;
import 'ink_recognizer.dart';
import 'pad_strokes.dart';

/// Reads what is written on a writing pad: line by line with the handwriting reader [text], and a line that it took for nothing but
/// maths with the formula reader [math] as well, as the writing of a note is read (see [InkReading.bestText]). One at a time.
class PadReader {
  final InkRecognizer? text, math;

  /// How long the pen rests before the writing is read.
  final Duration rest;

  PadReader({this.text, this.math, this.rest = const Duration(milliseconds: 900)});

  /// Whether writing can be read at all (without the handwriting model an answer is marked by the person, from the writing).
  bool get canRead => text?.status == HandwritingStatus.installed;

  Future<void> _turn = Future.value();

  Future<String> read(List<DrawingStroke> strokes) {
    final job = _turn.then((_) => _read(strokes));
    _turn = job.then<void>((_) {}, onError: (_) {});
    return job;
  }

  Future<String> _read(List<DrawingStroke> strokes) async {
    double top(List<DrawingStroke> line) => line.map((s) => s.points.box.top).reduce((a, b) => a < b ? a : b);
    final lines = linesOfWriting(strokes)..sort((a, b) => top(a).compareTo(top(b)));
    final out = <String>[];
    for (final line in lines) {
      final reading = InkReading()..text = (await text!.recognize(line)).trim();
      if (math?.status == HandwritingStatus.installed && onlyMaths(reading.text!)) {
        try {
          reading.latex = (await math!.recognize(line)).trim();
        } catch (e) {
          debugPrint('[ink] the formula of an answer could not be read: $e'); // (what the text reader made of it stays)
        }
      }
      final said = reading.bestText!;
      if (said.isNotEmpty) out.add(said);
    }
    return out.join('\n');
  }
}

/// A written answer: the lines on a pad and what they say. The writing is read when the pen has rested; the person can correct what was
/// read, and it stays so until the writing changes. [text] is only ever the reading of the writing as it is now, so what is marked is
/// what is shown, never a reading of older writing.
class PadAnswer extends ChangeNotifier {
  final PadStrokes ink = PadStrokes();
  final PadReader reader;

  PadAnswer(this.reader) {
    ink.addListener(_inkChanged);
  }

  Timer? _timer;
  bool _reading = false, _disposed = false;

  /// The writing (see [PadStrokes.revision]) that [_text] is of, and the one that was last seen.
  int _textOf = -1, _seen = 0;
  String _text = '';
  bool _failed = false;

  /// What the writing says, as read or as corrected; empty while it is not known.
  String get text => ink.isNotEmpty && _textOf == ink.revision ? _text : '';

  /// Whether a reading of the writing as it is now is still to come.
  bool get busy => reader.canRead && ink.isNotEmpty && (ink.drawing || _textOf != ink.revision);

  /// Whether reading the writing as it is now failed, or found nothing.
  bool get failed => _failed && !busy && ink.isNotEmpty;

  /// Whether there is writing whose words are not known: it is not to be marked as if nothing had been written.
  bool get unread => ink.isNotEmpty && (busy || text.trim().isEmpty);

  /// The person says what the writing says.
  void correct(String said) {
    if (ink.isEmpty) return;
    _textOf = ink.revision;
    _text = said;
    notifyListeners();
  }

  void _inkChanged() {
    if (ink.revision != _seen) {
      _seen = ink.revision;
      _failed = false;
      _timer?.cancel();
      if (reader.canRead && ink.isNotEmpty) _timer = Timer(reader.rest, _read);
    }
    notifyListeners();
  }

  Future<void> _read() async {
    if (_disposed || _reading || ink.isEmpty || _textOf == ink.revision) return;
    if (ink.drawing) {
      _timer = Timer(reader.rest, _read);
      return;
    }
    _reading = true;
    final of = ink.revision;
    var said = '';
    var failed = false;
    try {
      said = await reader.read([...ink.strokes]);
      failed = said.isEmpty;
    } catch (e) {
      debugPrint('[ink] could not read a written answer: $e');
      failed = true;
    }
    _reading = false;
    if (_disposed) return;
    if (of != ink.revision) {
      // (written on while it was read: what came is of the writing as it was)
      if (ink.isNotEmpty && !(_timer?.isActive ?? false)) _timer = Timer(reader.rest, _read);
      return;
    }
    if (_textOf == of) return; // (the person said what it says meanwhile)
    _textOf = of;
    _text = said;
    _failed = failed;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    ink.dispose();
    super.dispose();
  }
}
