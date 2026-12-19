import 'dart:convert';
import 'dart:typed_data';

import 'glm_ocr.dart';
import 'glm_word_bias.dart' show glmWordByte;
import 'math_decoder.dart' show MathVocab;

/// Whether the dictionary re-pick of unsure words is used at all (it also needs a dictionary: see [GlmRepick.dictionary]). A switch for
/// tests that want the plain reading; there is no setting.
const glmRepickEnabled = true;

/// The dictionary re-pick of unsure words, built into the decoding of the handwriting reader. GLM-OCR sometimes writes a word that is
/// no word ("Shotcut", "recieve") with a token it was unsure of, where the right word was nearly as likely. While the model writes, the
/// state before each word is kept (the cache is a set of immutable values: keeping them is only not letting go of them yet). When a
/// word ends and the model was unsure of it and the dictionary does not know it, the dictionary words near it are tried from the kept
/// state: the log probability of their tokens, plus that of the token that ended the word. One that scores at least the reading's own
/// score minus [margin] replaces the word, and the reading goes on from there, so the rest of the line is read after the right word.
///
/// Measured on the 68 benchmark lines of a person's hand with the release files (2026-12-19, `tool/handwriting_bench/glm_onnx/lora/repick_live.py`):
/// margin 1.0 took 10.8 % CER to 10.6 %, four words changed, all four right; margin 0 changes nothing (a candidate that scores below the
/// reading never wins), and it costs about three decoder steps a line.
class GlmRepick {
  /// How much worse than the reading a dictionary word may score and still replace it (a log probability: 1.0 is a factor of about 2.7).
  /// A constant, not a setting: 0.0 changes nothing, and with a larger one the model's own reading is overruled too easily.
  static const margin = 1.0;

  /// At most this many dictionary words are tried for one word.
  static const maxCandidates = 8;

  /// Words of up to this many letters are tried with one edit, longer ones with two.
  static const shortWord = 4;

  /// A token with a log probability under this makes its word unsure (the reader's limit, see `GlmOcrService.unsureLimit`).
  final double unsureBelow;

  /// For the letters of a word (see [glmRepickLetters]): null when the dictionary knows the word or there is no dictionary, else the words
  /// it offers for it, likeliest first (they are filtered by [glmRepickCandidates]).
  final Future<List<String>?> Function(String letters) dictionary;

  /// The token ids of a text (the tokenizer of the model).
  final List<int> Function(String text) encode;

  /// The bytes of every token (see [glmTokenBytes]).
  final List<Uint8List?> bytes;

  const GlmRepick({required this.unsureBelow, required this.dictionary, required this.encode, required this.bytes});
}

/// What the decoding of a reading is run on: the state of the model after some tokens, whatever that is ([S]). The real one holds
/// ONNX values, a test one numbers. A state is let go of by [release] exactly once.
abstract class GlmDecodeHost<S extends Object> {
  /// The best token of [state]'s scores and its log probability. [soFar] are the tokens written until now. Does not let go of [state].
  Future<({int token, double logProb})> pick(S state, List<int> soFar);

  /// The log probability that [state]'s scores give [token]. Does not let go of [state].
  Future<double> logProbOf(S state, int token);

  /// The state after [token] was written from [from]. With [keepFrom] [from] stays as it was (it is kept for later); without, [from] is let
  /// go of by this call, even when it fails.
  Future<S> feed(S from, int token, {required bool keepFrom});

  /// Lets go of what [state] holds.
  Future<void> release(S state);

  /// [token] was written (the end of the text is not).
  void accepted(int token) {}

  /// The tokens written so far were replaced by [tokens] (a word was put right).
  void replaced(List<int> tokens) {}
}

/// A word that [glmDecode] put right: [from] was read, [to] was written, [score] is how much better (+) or worse (-) than the reading the
/// dictionary word scored.
typedef GlmRepicked = ({String from, String to, double score});

typedef GlmDecoded = ({List<int> tokens, List<double> logProbs, List<GlmRepicked> repicked});

/// Writes the text of one picture greedily from the state [first] (the prompt read), at most [maxTokens] tokens, and with [repick] puts
/// unsure words that are no dictionary words right (see [GlmRepick]). Without it this is the plain loop: pick, stop at an end token,
/// feed. Every state it makes or keeps is let go of through the [host], also when something fails; [first] is let go of too.
Future<GlmDecoded> glmDecode<S extends Object>(GlmDecodeHost<S> host, S first, int maxTokens, GlmRepick? repick) async {
  final result = <int>[];
  var logProbs = <double>[];
  final repicked = <GlmRepicked>[];
  S? state = first;
  // (the state before the word being written, and the place in [result] of its first token)
  ({S state, int at})? word;
  try {
    while (result.length < maxTokens) {
      final picked = await host.pick(state!, result);
      final t = picked.token;
      final isEnd = glmEndTokens.contains(t);
      final b = repick == null || t < 0 || t >= repick.bytes.length ? null : repick.bytes[t];
      final open = word;
      if (open != null && glmWordInterrupted(b, isEnd)) {
        word = null;
        var done = false;
        try {
          // (a token that holds the end of the word and more is left alone: the word ends inside it)
          if (repick != null && glmWordEndsCleanly(b, isEnd) && logProbs.skip(open.at).any((x) => x < repick.unsureBelow)) {
            final better = await _repick(host, repick, open.state, result, logProbs, open.at, t, picked.logProb);
            if (better != null) {
              // (the token that ended the word is dropped: the next one is picked anew from the state after the dictionary word)
              final old = state;
              state = null;
              await host.release(old);
              result.removeRange(open.at, result.length);
              logProbs.removeRange(open.at, logProbs.length);
              result.addAll(better.tokens);
              logProbs.addAll(List.filled(better.tokens.length, 0.0));
              state = better.state;
              repicked.add(better.what);
              host.replaced(List.of(result));
              done = true;
            }
          }
        } finally {
          // (the word is decided: its kept state is not needed any more)
          await host.release(open.state);
        }
        if (done) continue;
      }
      if (isEnd) break;
      var keep = false;
      if (repick != null && word == null && glmStartsWord(b, result.isEmpty ? null : repick.bytes[result.last])) {
        word = (state: state, at: result.length);
        keep = true;
      }
      result.add(t);
      logProbs.add(picked.logProb);
      host.accepted(t);
      // (a state that was kept stays the word's to let go of if the feed fails; one that was not, the host lets go of)
      final old = state;
      state = null;
      state = await host.feed(old, t, keepFrom: keep);
    }
  } finally {
    final last = state;
    final saved = word;
    if (last != null) await host.release(last);
    if (saved != null) await host.release(saved.state);
  }
  return (tokens: result, logProbs: logProbs, repicked: repicked);
}

/// Tries the dictionary words near the word that is [result] from [at] on, from [from] (the state before it); [ended] is the token that
/// ended it, with the log probability [endedLogProb] in the reading. The best one that scores at least the reading minus
/// [GlmRepick.margin]: its tokens, the state after them, and what was done; or null (nothing was kept: every state made is let go of).
Future<({List<int> tokens, S state, GlmRepicked what})?> _repick<S extends Object>(
  GlmDecodeHost<S> host,
  GlmRepick repick,
  S from,
  List<int> result,
  List<double> logProbs,
  int at,
  int ended,
  double endedLogProb,
) async {
  final text = _textOf(repick.bytes, result.skip(at));
  final lead = RegExp(r'^\s*').stringMatch(text)!;
  final word = text.trim();
  final letters = glmRepickLetters(word);
  if (letters == null) return null;
  final offered = await repick.dictionary(letters);
  if (offered == null) return null;
  final candidates = glmRepickCandidates(word, letters, offered);
  if (candidates.isEmpty) return null;
  final base = logProbs.skip(at).fold(0.0, (a, b) => a + b) + endedLogProb;
  ({double score, List<int> tokens, S state, String word})? best;
  try {
    for (final c in candidates) {
      final tokens = repick.encode(lead + c);
      if (tokens.isEmpty) continue;
      final tried = await glmScoreWord(host, from, tokens, ended, base - GlmRepick.margin);
      if (tried == null) continue;
      if (best == null || tried.score > best.score) {
        final old = best;
        best = (score: tried.score, tokens: tokens, state: tried.state, word: c);
        if (old != null) await host.release(old.state);
      } else {
        await host.release(tried.state);
      }
    }
  } catch (_) {
    if (best != null) await host.release(best.state);
    rethrow;
  }
  if (best == null) return null;
  return (tokens: best.tokens, state: best.state, what: (from: word, to: best.word, score: best.score - base));
}

/// The score of writing [tokens] from [from] and then [ended]: the sum of their log probabilities. Null as soon as it is under [floor]
/// (a log probability is never above 0, so the score only goes down: it cannot make it any more). Otherwise the score and the state after
/// [tokens] (the one [ended] was scored in), which is the caller's to let go of. [from] is kept. Every other state made is let go of.
Future<({double score, S state})?> glmScoreWord<S extends Object>(GlmDecodeHost<S> host, S from, List<int> tokens, int ended, double floor) async {
  var score = 0.0;
  var current = from;
  var own = false;
  try {
    for (final x in tokens) {
      score += await host.logProbOf(current, x);
      if (score < floor) return null;
      final before = current, ownBefore = own;
      try {
        current = await host.feed(before, x, keepFrom: !ownBefore);
      } catch (_) {
        if (ownBefore) own = false; // (let go of by the failed call)
        rethrow;
      }
      own = true;
    }
    score += await host.logProbOf(current, ended);
    if (score < floor) return null;
    final out = (score: score, state: current);
    own = false;
    return out;
  } finally {
    if (own) await host.release(current);
  }
}

/// The text of tokens (their bytes, as UTF-8; tokens with no bytes add nothing). Not trimmed.
String _textOf(List<Uint8List?> bytes, Iterable<int> tokens) {
  final all = <int>[];
  for (final t in tokens) {
    if (t >= 0 && t < bytes.length) {
      final b = bytes[t];
      if (b != null) all.addAll(b);
    }
  }
  return utf8.decode(all, allowMalformed: true);
}

/// The bytes of every ordinary token of the model, null for a token with none (the special ones).
List<Uint8List?> glmTokenBytes(GlmVocabulary vocabulary) {
  final out = List<Uint8List?>.filled(glmTableRows, null);
  for (var id = 0; id < vocabulary.pieces.length && id < glmOrdinaryTokens; id++) {
    final bytes = <int>[];
    for (final rune in vocabulary.pieces[id].runes) {
      final b = MathVocab.byteOfBpeChar[rune];
      if (b != null) bytes.add(b);
    }
    if (bytes.isNotEmpty) out[id] = Uint8List.fromList(bytes);
  }
  return out;
}

/// Whether a word being written ends before the token [b] (its bytes; null: a token with none; [isEnd]: the end of the text): the token
/// is an end, has no bytes, or begins with something that is no part of a word, or has such a byte anywhere (then the word ends inside it).
bool glmWordInterrupted(Uint8List? b, bool isEnd) => isEnd || b == null || b.isEmpty || !glmWordByte(b[0]) || b.any((x) => !glmWordByte(x));

/// Whether a word ends before the token [b] without the token holding more of the word's text: it ends, has no bytes, or begins with a
/// byte that is no part of a word. A word that ends inside a token is left alone.
bool glmWordEndsCleanly(Uint8List? b, bool isEnd) => isEnd || b == null || b.isEmpty || !glmWordByte(b[0]);

/// Whether the token [b] begins a word, after the token [previous] (null: nothing written yet): it has a byte of a word, and either the
/// token before does not end in one, or this one does not begin with one (` Hello` is the space and the word in one token).
bool glmStartsWord(Uint8List? b, Uint8List? previous) {
  if (b == null || b.isEmpty || !b.any(glmWordByte)) return false;
  return previous == null || previous.isEmpty || !glmWordByte(previous.last) || !glmWordByte(b[0]);
}

final _edges = RegExp(r'^[^\p{L}\p{M}\p{N}_]+|[^\p{L}\p{M}\p{N}_]+$', unicode: true);
final _plainWord = RegExp(r'^[\p{L}\p{M}]+(?:-[\p{L}\p{M}]+)*$', unicode: true);

/// The part of [word] to look up: without the marks around it, at least three characters, only letters and hyphens between them (no
/// digits, no apostrophes). Null for any other word.
String? glmRepickLetters(String word) {
  final letters = word.replaceAll(_edges, '');
  if (letters.length < 3 || !_plainWord.hasMatch(letters)) return null;
  return letters;
}

/// [c] written as [like] is: ALL CAPS, Capitalised, or as it is (a reading in capitals stays in capitals).
String glmCasedLike(String c, String like) {
  if (c.isEmpty) return c;
  if (like.length > 1 && like == like.toUpperCase() && like != like.toLowerCase()) return c.toUpperCase();
  final first = like.isEmpty ? '' : like.substring(0, 1);
  if (first != first.toLowerCase()) return c.substring(0, 1).toUpperCase() + c.substring(1);
  return c.toLowerCase();
}

/// How many single-letter edits (one letter more, fewer or another) turn [a] into [b], or more than [limit] when it is more than that.
int glmEditDistance(String a, String b, int limit) {
  if ((a.length - b.length).abs() > limit) return limit + 1;
  var row = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final next = List<int>.filled(b.length + 1, 0);
    next[0] = i;
    var least = next[0];
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      var v = row[j - 1] + cost;
      if (row[j] + 1 < v) v = row[j] + 1;
      if (next[j - 1] + 1 < v) v = next[j - 1] + 1;
      next[j] = v;
      if (v < least) least = v;
    }
    if (least > limit) return limit + 1;
    row = next;
  }
  return row[b.length];
}

/// The words to try for [word] ([letters] is the part of it that is looked up, see [glmRepickLetters]), from the [suggestions] of the
/// dictionary (likeliest first): those within two edits of it (one for [GlmRepick.shortWord] letters or fewer), at most
/// [GlmRepick.maxCandidates], written in the case of the reading (ALL CAPS, Capitalised, lower) and put into [word] where [letters] were.
List<String> glmRepickCandidates(String word, String letters, Iterable<String> suggestions) {
  final lower = letters.toLowerCase();
  final limit = letters.length <= GlmRepick.shortWord ? 1 : 2;
  final out = <String>[];
  for (final s in suggestions) {
    if (out.length >= GlmRepick.maxCandidates) break;
    if (!_plainWord.hasMatch(s)) continue;
    final c = glmCasedLike(s.toLowerCase(), letters);
    if (c == letters || glmEditDistance(lower, s.toLowerCase(), limit) > limit) continue;
    final whole = word.replaceAll(letters, c);
    if (!out.contains(whole)) out.add(whole);
  }
  return out;
}
