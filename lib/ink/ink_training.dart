import 'dart:typed_data';
import 'dart:ui' show Color;

import '../data/note_text_repository.dart' show InkTrainingPair, NoteTextRepository;
import 'package:notation_content/data/point_codec.dart';
import '../models/brush.dart';
import 'package:notation_content/models/canvas_models.dart';
import '../util/whole_number.dart';
import 'glm_adapter_trainer.dart' show GlmTrainingPair, GlmTrainingPairs;
import 'glm_ocr.dart' show GlmPicture;
import 'ink_grouping.dart';
import 'ink_image.dart' show renderInkForGlmOcr;

/// One picture the handwriting reader gets, with the text the person says it shows: what the reader is trained on.
typedef InkTrainingSample = ({GlmPicture picture, String text});

/// The strokes of [pair] as they are stored (see [NoteTextRepository.inkStrokeRows]): only what the reader's picture is made of (the
/// points and the line's width, colour and brush). Empty when the note is locked or the strokes are gone (the pair is out of date).
Future<List<DrawingStroke>> strokesOfTrainingPair(NoteTextRepository text, InkTrainingPair pair) async {
  final rows = await text.inkStrokeRows(pair.noteId, pair.strokeIds);
  return [
    for (final r in rows)
      DrawingStroke(
        id: r['uid'] as String?,
        color: Color(wholeNumber(r['color'])),
        width: realNumber(r['width']),
        points: decodePoints(r['points'] as Uint8List),
        brush: (r['brush'] as String?) ?? penBrushId,
        author: r['author'] as String?, // (a name with the old mark on it still says the line is synthetic)
        synthetic: r['synthetic'] != null && wholeNumber(r['synthetic']) == 1,
      ),
  ];
}

/// The pictures of [pair] the reader is trained with, each with its text, drawn exactly as the reader draws what it reads
/// ([renderInkForGlmOcr], the same lines [groupIntoLines] finds in it). The text has one line for each line of writing: each line of the
/// text goes with the picture of its line. A text of one line goes with the picture of all the strokes (the person may have corrected a
/// block that was cut into lines wrongly). A text whose lines are not as many as the lines of the writing cannot be told apart and gives
/// nothing: the pair is of no use then.
///
/// The reader cuts a line wider than [GlmOcrService.widestPiece] times its height into pieces and reads each; here a line is always one
/// picture (drawn smaller when it is very wide), since the text of a piece is not known. [rows], [pad] and [padTo] are those of
/// [renderInkForGlmOcr] (the quality the reader runs at, and the widths an accelerator wants).
///
/// [strokes] are the strokes of the pair ([strokesOfTrainingPair] loads them, or take them from an open note).
Future<List<InkTrainingSample>> inkTrainingSamples(InkTrainingPair pair, List<DrawingStroke> strokes, {int rows = 10, bool pad = false, List<int>? padTo}) async => [
      for (final line in inkTrainingLines(pair, strokes)) (picture: await renderInkForGlmOcr(line.strokes, rows: rows, pad: pad, padTo: padTo), text: line.text),
    ];

/// The lines of [pair] as strokes with their text, before they are drawn (see [inkTrainingSamples], which draws them): for the trainer,
/// which draws them itself at the quality the reader runs at.
List<({List<DrawingStroke> strokes, String text})> inkTrainingLines(InkTrainingPair pair, List<DrawingStroke> strokes) {
  final wanted = pair.strokeIds.toSet();
  final writing = [for (final s in strokes) if (wanted.contains(s.id) && s.color.a > 0.9 && Brushes.writes(s.brush)) s]; // (not the highlighter, as the reader)
  final texts = [for (final l in pair.text.split('\n')) if (l.trim().isNotEmpty) l.trim()];
  if (writing.isEmpty || texts.isEmpty) return const [];
  if (texts.length == 1) return [(strokes: writing, text: texts.single)];
  final lines = groupIntoLines(writing);
  if (lines.length != texts.length) return const [];
  return [
    for (var i = 0; i < lines.length; i++) (strokes: [for (final chunk in lines[i]) ...chunk.strokes], text: texts[i]),
  ];
}

/// The person's corrected readings as the trainer wants them ([GlmTrainingPairs]): one pair for each line of writing, keyed by the
/// reading's key and the line, so that the pictures' vectors kept for a line are found again while its strokes stay the same.
class RepositoryGlmTrainingPairs implements GlmTrainingPairs {
  final NoteTextRepository text;
  const RepositoryGlmTrainingPairs(this.text);

  @override
  Future<List<GlmTrainingPair>> pairs() async {
    final out = <GlmTrainingPair>[];
    for (final pair in await text.inkTrainingPairs()) {
      final lines = inkTrainingLines(pair, await strokesOfTrainingPair(text, pair));
      for (var i = 0; i < lines.length; i++) {
        // (a line with strokes the app wrote in the person's hand is no example of their writing: never trained on)
        out.add(GlmTrainingPair(key: lines.length == 1 ? pair.key : '${pair.key}#$i', strokes: lines[i].strokes, text: lines[i].text, synthetic: lines[i].strokes.any((s) => s.synthetic)));
      }
    }
    return out;
  }
}

/// [strokesOfTrainingPair] and [inkTrainingSamples] together: the pictures of [pair] with their texts; empty when the pair's strokes are
/// not there any more.
Future<List<InkTrainingSample>> inkTrainingSamplesOf(NoteTextRepository text, InkTrainingPair pair, {int rows = 10, bool pad = false, List<int>? padTo}) async =>
    inkTrainingSamples(pair, await strokesOfTrainingPair(text, pair), rows: rows, pad: pad, padTo: padTo);
