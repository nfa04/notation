/// The compact form in which the passages of all notes are held for a search: the words of a passage as hashes with how often each is
/// there, and its vector in eight bits. The text and the exact vector stay in the database and are read for the passages a question
/// comes to (see `NoteKnowledge`). No word of a note is kept, neither in the column that stores this (`note_chunks.terms`) nor in memory.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// The form of [PassageTerms.toBytes]. Counted up when `rankTerms` or this form changes: what was stored in another one is made again.
const passageTermsVersion = 1;

/// The 32-bit FNV-1a hash of [term]. Two words of one library share one about once in forty thousand words asked for.
int termHash(String term) {
  var h = 0x811c9dc5;
  for (var i = 0; i < term.length; i++) {
    h = (h ^ term.codeUnitAt(i)) % 0x100000000;
    // (h * 16777619 modulo 2^32, in parts that stay exact also in a browser, where a number has 53 bits)
    h = ((h % 256) * 0x1000000 + h * 403) % 0x100000000;
  }
  return h;
}

/// The words of a passage: their hashes in order, and how often each is in it (255 at most).
class PassageTerms {
  final Uint32List hashes;
  final Uint8List counts;

  PassageTerms._(this.hashes, this.counts);

  /// Of the words [terms] (see `rankTerms`).
  factory PassageTerms(Iterable<String> terms) {
    final by = <int, int>{};
    for (final t in terms) {
      final h = termHash(t);
      by[h] = math.min(255, (by[h] ?? 0) + 1);
    }
    final hashes = Uint32List.fromList(by.keys.toList()..sort());
    return PassageTerms._(hashes, Uint8List.fromList([for (final h in hashes) by[h]!]));
  }

  /// What [toBytes] wrote; null for nothing and for another form.
  static PassageTerms? fromBytes(Uint8List? bytes) {
    if (bytes == null || bytes.isEmpty || bytes[0] != passageTermsVersion || (bytes.length - 1) % 5 != 0) return null;
    final n = (bytes.length - 1) ~/ 5;
    final data = ByteData.sublistView(bytes);
    final hashes = Uint32List(n);
    final counts = Uint8List(n);
    for (var i = 0; i < n; i++) {
      hashes[i] = data.getUint32(1 + i * 5, Endian.little);
      counts[i] = bytes[5 + i * 5];
    }
    return PassageTerms._(hashes, counts);
  }

  Uint8List toBytes() {
    final out = Uint8List(1 + hashes.length * 5);
    final data = ByteData.sublistView(out);
    out[0] = passageTermsVersion;
    for (var i = 0; i < hashes.length; i++) {
      data.setUint32(1 + i * 5, hashes[i], Endian.little);
      out[5 + i * 5] = counts[i];
    }
    return out;
  }

  /// How often the word with [hash] is in the passage.
  int count(int hash) {
    var low = 0, high = hashes.length - 1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      final at = hashes[mid];
      if (at == hash) return counts[mid];
      if (at < hash) {
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return 0;
  }

  bool has(int hash) => count(hash) > 0;

  /// The share of the words two passages have in common (Jaccard).
  double alike(PassageTerms other) {
    if (hashes.isEmpty || other.hashes.isEmpty) return 0;
    var shared = 0;
    for (final h in hashes) {
      if (other.has(h)) shared++;
    }
    return shared / (hashes.length + other.hashes.length - shared);
  }
}

/// A vector of the sentence model in eight bits: enough to say which passages are worth reading the exact one of.
class SmallVector {
  final Int8List values;

  /// What the sum over [values] times another vector is multiplied by to give their product.
  final double scale;

  SmallVector._(this.values, this.scale);

  factory SmallVector(Float32List v) {
    var most = 0.0;
    for (final x in v) {
      most = math.max(most, x.abs());
    }
    final out = Int8List(v.length);
    if (most == 0) return SmallVector._(out, 0);
    for (var i = 0; i < v.length; i++) {
      out[i] = (v[i] / most * 127).round();
    }
    return SmallVector._(out, most / 127);
  }

  /// About `cosine(other, v)` (the sum of the products) of the vector this was made of.
  double dot(Float32List other) {
    var sum = 0.0;
    final n = math.min(other.length, values.length);
    for (var i = 0; i < n; i++) {
      sum += other[i] * values[i];
    }
    return sum * scale;
  }
}
