import 'recording_transcript.dart';
import 'transcript.dart' show clockText;

/// What starts the mark of something that was said: `[▶ 14:32]` in what the model is given and in what it cites.
const spokenMark = '▶ ';

/// How much of a recording one passage holds at most (characters and time): short enough that its moment leads to what was cited.
const spokenPassageChars = 500, spokenPassageMs = 45000;

/// A stretch of what was said in a recording of a note, as the assistant, the search and what is made from speech read it.
class SpokenPassage {
  final String noteId, audioId;
  final int startMs, endMs;

  /// How it is cited: `▶ 14:32`, with the number of the recording when the note has several (`▶ 14:32 (2)`).
  final String label;

  /// The lines, with the person's corrections in place of what was heard.
  final String text;

  const SpokenPassage({required this.noteId, required this.audioId, required this.startMs, required this.endMs, required this.label, required this.text});
}

/// The mark of the moment [ms] of the [number]th recording (from 1) of a note with [recordings] of them.
String spokenLabel(int ms, {int number = 1, int recordings = 1}) => '$spokenMark${clockText(ms / 1000)}${recordings > 1 ? ' ($number)' : ''}';

/// [lines] of one recording put together into passages.
List<SpokenPassage> passagesOfLines(String noteId, String audioId, List<TranscriptLine> lines, {int number = 1, int recordings = 1}) {
  final out = <SpokenPassage>[];
  final text = StringBuffer();
  var start = 0, end = 0;
  void flush() {
    if (text.isEmpty) return;
    out.add(SpokenPassage(noteId: noteId, audioId: audioId, startMs: start, endMs: end, label: spokenLabel(start, number: number, recordings: recordings), text: text.toString()));
    text.clear();
  }

  for (final l in lines) {
    final said = l.text.trim();
    if (said.isEmpty) continue;
    if (text.isNotEmpty && (text.length + said.length >= spokenPassageChars || l.endMs - start > spokenPassageMs)) flush();
    if (text.isEmpty) {
      start = l.startMs;
    } else {
      text.write(' ');
    }
    text.write(said);
    end = l.endMs;
  }
  flush();
  return out;
}
