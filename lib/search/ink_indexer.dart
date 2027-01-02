import 'package:notation_content/data/ink_read.dart' show InkRead;
import '../data/note_repository.dart';
import '../ink/ink_clusters.dart';
import '../ink/ink_prefetcher.dart' show onlyMaths;
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/search/search_query.dart';

/// The setting that switches reading the writing for the search off (`0`); it is on otherwise.
const inkIndexSetting = 'index_handwriting';

/// Reads the handwriting of the notes with the handwriting reader and keeps the text, so that the search can look in it (see
/// `ink_text`). Goes through the notes one after the other, reads the blocks of strokes that have no text yet, and stops when
/// [stop] says so. A note that is open is read by its editor as it is written (see `InkPrefetcher`); this is for all the others.
class InkIndexer {
  final NoteRepository repository;

  /// Reads the strokes of a block as text.
  final Future<String> Function(List<DrawingStroke> strokes) read;

  /// Reads the strokes of a block as LaTeX (the formula reader): for the blocks the text reader took for maths, once all the text is
  /// read (null: none are read as formulas). A block that is only a formula then has `$...$` of this reading as its text, and the
  /// reading is kept beside it (`ink_reads`) as the note's own reader keeps it.
  final Future<String> Function(List<DrawingStroke> strokes)? readMath;

  /// The tag of the reader that makes the texts (see `InkRecognizer.readerTag`); null or empty: the plain reader.
  final Future<String> Function()? readerTag;

  InkIndexer(this.repository, this.read, {this.readMath, this.readerTag});

  bool _running = false;

  /// Reads what is not read yet; [progress] is told (done, all) after each note. Returns how many blocks were read.
  /// With [only], just those notes, in that order.
  Future<int> run({bool Function()? stop, void Function(int done, int all)? progress, List<String>? only}) async {
    if (_running) return 0;
    _running = true;
    var blocks = 0;
    try {
      final ids = only ?? await repository.text.noteIdsWithInk();
      final tag = await _tag();
      var done = 0;
      progress?.call(0, ids.length);
      for (final id in ids) {
        if (stop?.call() ?? false) break;
        blocks += await _index(id, stop, tag);
        progress?.call(++done, ids.length);
      }
      // (the formulas come last: the text of every note first, then the slower reader for the blocks that are maths)
      if (readMath != null) {
        for (final id in ids) {
          if (stop?.call() ?? false) break;
          try {
            await _indexMath(id, stop, tag);
          } catch (_) {
            // a note whose formulas cannot be read keeps its text; the next run tries again
          }
        }
      }
    } finally {
      _running = false;
    }
    return blocks;
  }

  Future<String> _tag() async {
    try {
      return await readerTag?.call() ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<int> _index(String id, bool Function()? stop, String tag) async {
    final note = await repository.loadNote(id);
    if (note == null) return 0;
    final clusters = [for (final e in note.strokes.entries) ...clusterStrokes(e.key, e.value)];
    final have = {for (final t in await repository.text.inkTexts(id)) t.key: t};
    final fresh = <InkText>[];
    for (final c in clusters) {
      if (have.containsKey(c.key)) continue;
      if (stop?.call() ?? false) break;
      try {
        fresh.add(InkText(key: c.key, page: c.page, text: (await read(c.strokes)).trim(), bounds: c.bounds, reader: tag));
      } catch (_) {
        // a block the reader cannot read is left; the next run tries again
      }
    }
    final alive = {for (final c in clusters) c.key};
    if (fresh.isNotEmpty || have.keys.any((k) => !alive.contains(k))) await repository.text.saveInkText(id, fresh, alive);
    return fresh.length;
  }

  /// Reads the blocks of [id] that say maths with the formula reader and keeps what it read (see [readMath]).
  Future<void> _indexMath(String id, bool Function()? stop, String tag) async {
    final note = await repository.loadNote(id);
    if (note == null) return;
    final clusters = [for (final e in note.strokes.entries) ...clusterStrokes(e.key, e.value)];
    final texts = {for (final t in await repository.text.inkTexts(id)) t.key: t};
    final reads = await repository.text.inkReads(id);
    final haveFormula = {for (final r in reads) if (r.ids.isEmpty && r.latex != null) r.key};
    final found = <InkRead>[];
    final retexted = <InkText>[];
    for (final c in clusters) {
      final t = texts[c.key];
      if (t == null || t.corrected || haveFormula.contains(c.key)) continue;
      final maths = onlyMaths(t.text);
      if (!maths && !looksLikeMaths(c, text: t.text)) continue;
      if (stop?.call() ?? false) break;
      String latex;
      try {
        latex = (await readMath!(c.strokes)).trim();
      } catch (_) {
        continue;
      }
      if (latex.isEmpty) continue;
      found.add((key: c.key, ids: '', text: null, latex: latex, place: (page: c.page, top: c.bounds.top, left: c.bounds.left)));
      if (maths) retexted.add(InkText(key: c.key, page: t.page, text: '\$$latex\$', bounds: t.bounds, reader: t.reader));
    }
    if (found.isEmpty) return;
    await repository.text.saveInkReads(id, [...reads, ...found], reader: tag);
    if (retexted.isNotEmpty) await repository.text.saveInkText(id, retexted, {for (final c in clusters) c.key});
  }
}
