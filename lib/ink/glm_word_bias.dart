import 'dart:convert';
import 'dart:typed_data';

import 'glm_ocr.dart';
import 'math_decoder.dart' show MathVocab;

/// Whether the byte [b] of UTF-8 text is part of a word for [GlmWordBias]: a letter, a digit, an apostrophe, a hyphen, or any byte of a
/// letter outside ASCII (ä is two bytes, both of a word). `tool/make_pick_token.py` marks the tokens that end a word with the same rule.
bool glmWordByte(int b) => (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 0x27 || b == 0x2D || b >= 0x80;

/// The words a person writes, so the handwriting reader keeps to them: while GLM-OCR writes a word that begins like one of them, the
/// tokens that go on with one of them get [strength] more score (and ending the word, once it is one of them, [endBoost]). It "corrects" German to
/// English (Subtraktion becomes Subtraction) because it saw more English: the person's own words weigh against that. A word that is
/// not in the list is not held back: the bias only steers between the ways of going on that the model itself scores.
///
/// The words are kept as a sorted list of their UTF-8 bytes: a beginning of a word is a range of it, narrowed one byte at a time.
/// ~100,000 words take about a megabyte, where a tree of nodes took fifty.
class GlmWordBias {
  /// How much score a token that goes on with a known word gets (a log probability: 0.75 is a factor of about 2).
  final double strength;

  /// How much score ending a word gets once it is a whole known word. 0 by default: on the 68 benchmark lines (2026-12-19) any end boost
  /// split unknown words at a known beginning (Shootcut read as "Shoot cut").
  final double endBoost;

  /// The longest list of tokens one step sends to the picker; past it the step is not steered (a beginning shared by very many words
  /// steers nothing anyway).
  final int maxTokens;

  final List<Uint8List> _words;
  final _TokenNode _tokens;

  /// The bytes of every ordinary token of the model (null: a token with none).
  final List<Uint8List?> _bytes;

  GlmWordBias._(this._words, this._tokens, this._bytes, this.strength, this.endBoost, this.maxTokens);

  /// [words] as they are written (a capitalised and a lower-case form of each are known too); [vocabulary] is the model's.
  factory GlmWordBias(GlmVocabulary vocabulary, Iterable<String> words, {double strength = 0.75, double endBoost = 0, int maxTokens = 4096}) {
    final set = <String>{};
    for (final w in words) {
      final word = w.trim();
      if (word.isEmpty) continue;
      set
        ..add(word)
        ..add(word.toLowerCase())
        ..add(word[0].toUpperCase() + word.substring(1));
    }
    final encoded = <Uint8List>[];
    for (final w in set) {
      final bytes = utf8.encode(w);
      if (bytes.length < 2 || bytes.length > 48 || !bytes.every(glmWordByte)) continue;
      encoded.add(bytes);
    }
    encoded.sort(_compare);
    final (tokens, bytes) = _TokenNode.of(vocabulary);
    return GlmWordBias._(encoded, tokens, bytes, strength, endBoost, maxTokens);
  }

  /// How many words are known (each form counted).
  int get size => _words.length;

  /// The bias of one reading, which follows the tokens the model writes.
  GlmBiasState start() => GlmBiasState._(this);

  /// The words of [texts] that are written at least [atLeast] times (split where [glmWordByte] says a word ends; numbers left out): the
  /// words of a person's typed notes, for [GlmWordBias].
  static Iterable<String> wordsOf(Iterable<String> texts, {int atLeast = 2}) {
    final counts = <String, int>{};
    final word = StringBuffer();
    void take() {
      if (word.isEmpty) return;
      final w = word.toString();
      word.clear();
      if (w.length < 2 || RegExp(r'^[0-9\-]+$').hasMatch(w)) return;
      counts[w] = (counts[w] ?? 0) + 1;
    }

    for (final t in texts) {
      for (final rune in t.runes) {
        final letter = rune >= 0x80 ? _isLetter(rune) : glmWordByte(rune);
        if (letter) {
          word.writeCharCode(rune);
        } else {
          take();
        }
      }
      take();
    }
    return [for (final e in counts.entries) if (e.value >= atLeast) e.key];
  }

  // (outside ASCII: letters, not marks such as „ “ – … that the bytes alone would take for part of a word)
  static bool _isLetter(int rune) => RegExp(r'\p{L}|\p{M}', unicode: true).hasMatch(String.fromCharCode(rune));

  static int _compare(Uint8List a, Uint8List b) {
    final n = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < n; i++) {
      if (a[i] != b[i]) return a[i] - b[i];
    }
    return a.length - b.length;
  }

  /// The range of words that have [byte] at [depth], within [from, to) (words that all agree up to [depth]).
  (int, int) _narrow(int from, int to, int depth, int byte) {
    int lower(int target) {
      var lo = from, hi = to;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        final w = _words[mid];
        // (a word that ends before depth sorts first)
        final v = w.length > depth ? w[depth] : -1;
        if (v < target) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      return lo;
    }

    return (lower(byte), lower(byte + 1));
  }
}

/// A place in the known words: the words in [from, to) of the sorted list all begin with the same [depth] bytes.
typedef _Place = ({int from, int to, int depth});

/// What one step of the reading is steered with: [ids] get [values] more score, every token that ends a word gets [endBoost] more.
typedef GlmBias = ({List<int> ids, List<double> values, double endBoost});

/// Follows the tokens of one reading (see [GlmWordBias.start]): [add] each token the model wrote, then [next] says how to steer the
/// next one.
class GlmBiasState {
  final GlmWordBias _of;

  /// Where the word being written is in the known words: null between words, or when it is no known word's beginning.
  _Place? _place;
  bool _inWord = false;

  GlmBiasState._(this._of);

  /// The model wrote [token].
  void add(int token) {
    final bytes = token >= 0 && token < _of._bytes.length ? _of._bytes[token] : null;
    if (bytes == null) {
      // (a special token: a word does not go on over it)
      _inWord = false;
      _place = null;
      return;
    }
    for (final b in bytes) {
      if (!glmWordByte(b)) {
        _inWord = false;
        _place = null;
        continue;
      }
      if (!_inWord) {
        _inWord = true;
        _place = (from: 0, to: _of._words.length, depth: 0);
      }
      final p = _place;
      if (p == null) continue;
      final (from, to) = _of._narrow(p.from, p.to, p.depth, b);
      _place = from < to ? (from: from, to: to, depth: p.depth + 1) : null;
    }
  }

  /// How to steer the next token, or null: not in a word, or in one that no known word begins like.
  GlmBias? next() {
    final p = _place;
    if (!_inWord || p == null) return null;
    final isWord = _of._words[p.from].length == p.depth;
    final ids = <int>[];
    if (!_walk(_of._tokens, p, isWord, ids)) return null;
    final end = isWord ? _of.endBoost : 0.0;
    if (ids.isEmpty && end == 0) return null;
    return (ids: ids, values: List.filled(ids.length, _of.strength), endBoost: end);
  }

  /// Gathers into [out] the tokens under [node] that go on with a known word from [at]; false once there are too many.
  bool _walk(_TokenNode node, _Place at, bool isWord, List<int> out) {
    for (final e in node.children.entries) {
      final b = e.key, child = e.value;
      if (glmWordByte(b)) {
        final (from, to) = _of._narrow(at.from, at.to, at.depth, b);
        if (from >= to) continue;
        final there = (from: from, to: to, depth: at.depth + 1);
        if (child.token >= 0) out.add(child.token);
        if (out.length > _of.maxTokens) return false;
        if (!_walk(child, there, _of._words[from].length == there.depth, out)) return false;
      } else if (isWord) {
        // (the word ends inside the token, and is a whole known word: whatever follows in the token is not looked at)
        child.allTokens(out);
        if (out.length > _of.maxTokens) return false;
      }
    }
    return true;
  }
}

/// The tokens of the model that begin with a byte of a word, as a tree of their bytes.
class _TokenNode {
  final Map<int, _TokenNode> children = {};
  int token = -1;

  /// The tree of [vocabulary]'s tokens, and the bytes of every ordinary token.
  static (_TokenNode, List<Uint8List?>) of(GlmVocabulary vocabulary) {
    final root = _TokenNode();
    final all = List<Uint8List?>.filled(vocabulary.pieces.length, null);
    for (var id = 0; id < vocabulary.pieces.length && id < glmOrdinaryTokens; id++) {
      final out = <int>[];
      for (final rune in vocabulary.pieces[id].runes) {
        final b = MathVocab.byteOfBpeChar[rune];
        if (b != null) out.add(b);
      }
      if (out.isEmpty) continue;
      final bytes = Uint8List.fromList(out);
      all[id] = bytes;
      if (!glmWordByte(bytes[0])) continue;
      var node = root;
      for (final b in bytes) {
        node = node.children.putIfAbsent(b, _TokenNode.new);
      }
      node.token = id;
    }
    return (root, all);
  }

  void allTokens(List<int> out) {
    if (token >= 0) out.add(token);
    for (final c in children.values) {
      c.allTokens(out);
    }
  }
}
