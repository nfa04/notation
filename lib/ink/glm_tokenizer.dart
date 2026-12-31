import 'dart:convert';
import 'dart:typed_data';

import 'glm_ocr.dart';

/// Turns text into the token ids GLM-OCR knows, exactly as the tokenizer of the model does (checked on `test/fixtures/glm_tok_golden.json`,
/// made with the tokenizer of Hugging Face). The reader only ever goes the other way (ids to text, see [GlmVocabulary]); training the
/// reader on a corrected line needs the ids of what the person says is written there.
///
/// It is a byte-level BPE like GPT-2's: the text is cut into pieces by one pattern (a word with the mark before it, a number of up to
/// three digits, a run of other marks, white space), each piece is written as UTF-8 bytes in the model's own letters (`Ġ` is a space,
/// `Ċ` a line break: [GlmVocabulary]), and then pairs of neighbours are joined, the pair that comes first in `merges.txt` first. The
/// model has `ignore_merges`: a piece that is a whole word of the vocabulary is that word, whatever the merges would have made of it.
/// No normalisation is done to the text.
class GlmTokenizer {
  /// The spelling of every ordinary token -> its id (the line it is on in `vocab.txt`).
  final Map<String, int> _ids;

  /// "left right" -> the rank of the merge (the line it is on in `merges.txt`).
  final Map<String, int> _ranks;

  final Map<String, List<int>> _cache = {};

  GlmTokenizer._(this._ids, this._ranks);

  /// From the text of `vocab.txt` and `merges.txt` (the pairs of the second are read when the first piece of text needs them: 106,000
  /// lines, about 60 ms, which a caller that never encodes does not pay).
  factory GlmTokenizer.parse(String vocab, String merges) {
    final pieces = vocab.split('\n');
    if (pieces.isNotEmpty && pieces.last.isEmpty) pieces.removeLast();
    final ids = <String, int>{};
    for (var i = 0; i < pieces.length; i++) {
      ids.putIfAbsent(pieces[i], () => i);
    }
    final ranks = <String, int>{};
    var rank = 0;
    for (final line in merges.split('\n')) {
      if (line.isEmpty || line.startsWith('#version')) continue;
      ranks.putIfAbsent(line, () => rank);
      rank++;
    }
    return GlmTokenizer._(ids, ranks);
  }

  /// From Hugging Face `tokenizer.json` (`model.vocab` and `model.merges`, supporting both `[left, right]` lists and `"left right"` strings).
  factory GlmTokenizer.parseTokenizerJson(String source) {
    final decoded = jsonDecode(source) as Map<String, dynamic>;
    final model = decoded['model'] as Map<String, dynamic>;
    final vocab = model['vocab'] as Map<String, dynamic>;
    final ids = <String, int>{};
    vocab.forEach((piece, value) {
      ids[piece] = (value as num).toInt();
    });
    final ranks = <String, int>{};
    var rank = 0;
    final merges = model['merges'] as List<dynamic>? ?? const [];
    for (final entry in merges) {
      final String key;
      if (entry is List) {
        if (entry.length != 2) continue;
        key = '${entry[0]} ${entry[1]}';
      } else if (entry is String) {
        if (entry.isEmpty || entry.startsWith('#version')) continue;
        key = entry;
      } else {
        continue;
      }
      ranks.putIfAbsent(key, () => rank);
      rank++;
    }
    return GlmTokenizer._(ids, ranks);
  }

  /// The pattern that cuts text into the pieces that are joined on their own (from the model's tokenizer.json; the `(?i:...)` of its first
  /// part is written out, since Dart has no such group).
  static final _pieces = RegExp(
    r"(?:'[sS]|'[tT]|'[rR][eE]|'[vV][eE]|'[mM]|'[lL][lL]|'[dD])|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}{1,3}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+",
    unicode: true,
  );

  /// The ids of [text].
  List<int> encode(String text) {
    final out = <int>[];
    var end = 0;
    for (final m in _pieces.allMatches(text)) {
      // (what no part of the pattern takes is kept as a piece of its own, as the tokenizer's "isolated" way of splitting does)
      if (m.start > end) out.addAll(_word(text.substring(end, m.start)));
      out.addAll(_word(m.group(0)!));
      end = m.end;
    }
    if (end < text.length) out.addAll(_word(text.substring(end)));
    return out;
  }

  List<int> _word(String piece) {
    final known = _cache[piece];
    if (known != null) return known;
    final spelled = _spell(piece);
    final whole = _ids[spelled];
    List<int> ids;
    if (whole != null) {
      ids = [whole];
    } else {
      ids = [for (final s in _merge(spelled)) if (_ids[s] != null) _ids[s]!];
    }
    if (_cache.length > 20000) _cache.clear();
    return _cache[piece] = ids;
  }

  /// [piece] as its bytes in the model's letters.
  static String _spell(String piece) {
    final b = StringBuffer();
    for (final byte in utf8.encode(piece)) {
      b.writeCharCode(_letterOfByte[byte]);
    }
    return b.toString();
  }

  /// The parts [spelled] is joined into: the pair with the lowest rank first, until no pair is left in the merges.
  List<String> _merge(String spelled) {
    final parts = spelled.split('');
    while (parts.length > 1) {
      var best = -1, bestRank = 1 << 30;
      for (var i = 0; i + 1 < parts.length; i++) {
        final r = _ranks['${parts[i]} ${parts[i + 1]}'];
        if (r != null && r < bestRank) {
          bestRank = r;
          best = i;
        }
      }
      if (best < 0) break;
      final joined = parts[best] + parts[best + 1];
      // (every pair of that kind in the word is joined in this turn, from the left, as the reference does)
      final left = parts[best], right = parts[best + 1];
      final next = <String>[];
      var i = 0;
      while (i < parts.length) {
        if (i + 1 < parts.length && parts[i] == left && parts[i + 1] == right) {
          next.add(joined);
          i += 2;
        } else {
          next.add(parts[i]);
          i++;
        }
      }
      parts
        ..clear()
        ..addAll(next);
    }
    return parts;
  }

  /// GPT-2's table of bytes to letters: the printable bytes are themselves, the others (white space, controls) are put at 256 and up.
  static final Uint16List _letterOfByte = () {
    final out = Uint16List(256);
    final printable = <int>[for (var b = 0x21; b <= 0x7E; b++) b, for (var b = 0xA1; b <= 0xAC; b++) b, for (var b = 0xAE; b <= 0xFF; b++) b];
    final set = printable.toSet();
    var extra = 0;
    for (var b = 0; b < 256; b++) {
      out[b] = set.contains(b) ? b : 256 + extra++;
    }
    return out;
  }();

  /// The ids of the text a training example is made of: [text] cut to the most tokens that fit with the end after them ([glmMaxTargetTokens]).
  List<int> encodeTarget(String text) {
    final ids = encode(text.trim());
    return ids.length > glmMaxTargetTokens ? ids.sublist(0, glmMaxTargetTokens) : ids;
  }
}

/// The most tokens of a corrected line a training example holds; the end token comes after them, so a label is at most 256 long.
const glmMaxTargetTokens = 255;
