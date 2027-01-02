import 'dart:math' as math;

import 'package:notation_content/audio/sound_marks.dart';
import 'recording_transcript.dart';

/// One recording of a note, as [saidAround] needs it.
class MarkedRecording {
  final String audioId;
  final int durationMs;
  final List<SoundMark> marks;
  final RecordingTranscript? transcript;
  const MarkedRecording({required this.audioId, required this.durationMs, required this.marks, this.transcript});
}

/// What was said in one stretch of a recording around the moments something was written.
class SaidAround {
  final String audioId;

  /// The stretch looked at.
  final int fromMs, toMs;

  /// The first moment in it at which one of the elements was written: where to play from.
  final int atMs;

  /// The lines that are (partly) in the stretch, in order.
  final List<TranscriptLine> lines;

  const SaidAround({required this.audioId, required this.fromMs, required this.toMs, required this.atMs, required this.lines});

  String get text => [for (final l in lines) l.text].join(' ');
}

/// What was said around a block: [around] before and after every moment one of its [elementIds] (strokes, text boxes) was written, in each
/// of the [recordings] (given in the order they were made, which is the order of the answer). Stretches that touch are one; a block written
/// at two moments far apart (a pause, a line added later) has two. An element written while no recording ran has no mark and adds nothing.
/// A recording without a transcript, a moment the sound does not reach (the recording was cut) and a stretch in which nothing was said are
/// left out. The written document has no marks, so it is asked for by nothing here.
List<SaidAround> saidAround(Set<String> elementIds, List<MarkedRecording> recordings, {Duration around = const Duration(seconds: 30)}) {
  final out = <SaidAround>[];
  if (elementIds.isEmpty) return out;
  final half = around.inMilliseconds;
  for (final r in recordings) {
    final transcript = r.transcript;
    if (transcript == null) continue;
    final moments = [
      for (final m in r.marks)
        if (elementIds.contains(m.elementId) && (r.durationMs <= 0 || m.offsetMs <= r.durationMs + half)) m.offsetMs,
    ]..sort();
    if (moments.isEmpty) continue;
    final lines = transcript.lines();
    void add(int from, int to, int at) {
      final said = [for (final l in lines) if (l.startMs < to && l.endMs > from) l];
      if (said.isNotEmpty) out.add(SaidAround(audioId: r.audioId, fromMs: from, toMs: to, atMs: at, lines: said));
    }

    int end(int moment) => r.durationMs > 0 ? math.min(moment + half, r.durationMs) : moment + half;
    var from = math.max(0, moments.first - half), to = end(moments.first), at = moments.first;
    for (final m in moments.skip(1)) {
      if (m - half <= to) {
        to = math.max(to, end(m));
      } else {
        add(from, to, at);
        from = math.max(0, m - half);
        to = end(m);
        at = m;
      }
    }
    add(from, to, at);
  }
  return out;
}
