import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ink/glm_ocr.dart';
import 'package:notes/ink/glm_repick.dart';

Uint8List b(String s) => Uint8List.fromList(utf8.encode(s));

/// A state of the fake model: the tokens written until it.
class _State {
  final List<int> history;
  bool released = false;
  _State(this.history);
}

/// A model that is a table: the log probabilities of the tokens after a history (any other token has -30). It counts what is made and let
/// go of, so a test can say that every state made is let go of exactly once, and what was kept.
class _Fake implements GlmDecodeHost<_State> {
  final Map<String, Map<int, double>> table;
  final List<_State> made = [];
  final List<String> events = [];
  final List<List<int>> replacedWith = [];
  int feeds = 0;
  int failOnFeed = -1;

  _Fake(this.table);

  static String key(List<int> h) => h.join(',');

  _State fresh(List<int> h) {
    final s = _State(List.of(h));
    made.add(s);
    return s;
  }

  int get live => made.where((s) => !s.released).length;

  Map<int, double> scores(_State s) => table[key(s.history)] ?? const {};

  @override
  Future<({int token, double logProb})> pick(_State state, List<int> soFar) async {
    expect(state.released, isFalse, reason: 'picked from a state that was let go of');
    final m = scores(state);
    final best = m.entries.reduce((a, c) => c.value > a.value || (c.value == a.value && c.key < a.key) ? c : a);
    return (token: best.key, logProb: best.value);
  }

  @override
  Future<double> logProbOf(_State state, int token) async {
    expect(state.released, isFalse, reason: 'asked a state that was let go of');
    return scores(state)[token] ?? -30.0;
  }

  @override
  Future<_State> feed(_State from, int token, {required bool keepFrom}) async {
    expect(from.released, isFalse, reason: 'fed from a state that was let go of');
    feeds++;
    events.add('feed $token ${keepFrom ? 'keep' : 'drop'}');
    if (!keepFrom) from.released = true;
    if (feeds == failOnFeed) throw StateError('feed failed');
    return fresh([...from.history, token]);
  }

  @override
  Future<void> release(_State state) async {
    expect(state.released, isFalse, reason: 'let go of twice');
    state.released = true;
  }

  @override
  void accepted(int token) {}

  @override
  void replaced(List<int> tokens) => replacedWith.add(tokens);
}

// The fake vocabulary (bytes of the tokens; 59246 is the end of the text).
const end = 59246;
const space = 1, the = 2, cxt = 3, cat = 4, cut = 5, comma = 6, atComma = 7, dot = 8, umlaut = 9;
List<Uint8List?> vocabularyBytes() {
  final out = List<Uint8List?>.filled(12, null);
  out[space] = b(' ');
  out[the] = b(' the');
  out[cxt] = b(' cxt');
  out[cat] = b(' cat');
  out[cut] = b(' cut');
  out[comma] = b(',');
  out[atComma] = b('a,'); // (holds the end of a word and more)
  out[dot] = b('.');
  out[umlaut] = b('ä');
  return out;
}

List<int> encodeFake(String text) => switch (text) {
      ' cat' => [cat],
      ' cut' => [cut],
      _ => throw StateError('no tokens for "$text"'),
    };

GlmRepick repickWith(Future<List<String>?> Function(String) dictionary, {double unsure = -0.5}) =>
    GlmRepick(unsureBelow: unsure, dictionary: dictionary, encode: encodeFake, bytes: vocabularyBytes());

void main() {
  group('word boundaries', () {
    test('a word starts at a token with a byte of a word, after something that is not one', () {
      expect(glmStartsWord(b('hello'), null), isTrue);
      expect(glmStartsWord(b('hello'), b(' ')), isTrue);
      expect(glmStartsWord(b('hello'), b('.')), isTrue);
      expect(glmStartsWord(b('llo'), b('he')), isFalse, reason: 'goes on with the word');
      expect(glmStartsWord(b(' hello'), b('he')), isTrue, reason: 'the space is in the token: a new word');
      expect(glmStartsWord(b(' '), b('he')), isFalse, reason: 'no byte of a word');
      expect(glmStartsWord(null, b('he')), isFalse);
      expect(glmStartsWord(b('x'), Uint8List(0)), isTrue, reason: 'after a token with no bytes');
    });

    test('umlaut bytes are part of a word, the byte-level space is not', () {
      final ae = b('ä');
      expect(ae.length, 2);
      expect(glmStartsWord(ae, b(' ')), isTrue);
      expect(glmStartsWord(b('ä'), b('K')), isFalse);
      expect(glmWordInterrupted(b('ä'), false), isFalse);
      expect(glmWordInterrupted(b(' Äpfel'), false), isTrue, reason: 'the space ends the word');
      expect(glmWordEndsCleanly(b(' Äpfel'), false), isTrue);
    });

    test('a word ends before an end, a token with no bytes, a mark, or a space; inside a token that holds more it is left alone', () {
      expect(glmWordInterrupted(null, true), isTrue);
      expect(glmWordInterrupted(null, false), isTrue);
      expect(glmWordInterrupted(Uint8List(0), false), isTrue);
      expect(glmWordInterrupted(b(','), false), isTrue);
      expect(glmWordEndsCleanly(b(','), false), isTrue);
      expect(glmWordInterrupted(b('ab'), false), isFalse);
      expect(glmWordInterrupted(b('a,'), false), isTrue);
      expect(glmWordEndsCleanly(b('a,'), false), isFalse, reason: 'the word ends inside the token');
      expect(glmWordInterrupted(b("n't"), false), isFalse, reason: 'an apostrophe is part of a word');
      expect(glmWordInterrupted(b('co-op'), false), isFalse);
    });
  });

  group('candidates', () {
    test('the case of the reading is kept', () {
      expect(glmCasedLike('house', 'HOUSE'), 'HOUSE');
      expect(glmCasedLike('house', 'Hosue'), 'House');
      expect(glmCasedLike('house', 'hosue'), 'house');
      expect(glmCasedLike('house', 'H'), 'House', reason: 'one capital is a capital, not all caps');
      expect(glmCasedLike('Haus', 'hous'), 'haus');
      expect(glmCasedLike('ärger', 'ÄRGER'), 'ÄRGER');
    });

    test('the part to look up has marks cut off, three letters or more, letters and inner hyphens only', () {
      expect(glmRepickLetters('(Hello),'), 'Hello');
      expect(glmRepickLetters('"cxt"'), 'cxt');
      expect(glmRepickLetters('ab'), isNull);
      expect(glmRepickLetters('abc1'), isNull);
      expect(glmRepickLetters("don't"), isNull);
      expect(glmRepickLetters('well-known'), 'well-known');
      expect(glmRepickLetters('-abc'), 'abc');
      expect(glmRepickLetters('Äpfel'), 'Äpfel');
      expect(glmRepickLetters('1234'), isNull);
    });

    test('edit distance', () {
      expect(glmEditDistance('kitten', 'sitting', 3), 3);
      expect(glmEditDistance('cat', 'cat', 2), 0);
      expect(glmEditDistance('cat', 'cart', 2), 1);
      expect(glmEditDistance('cat', 'dogs', 2), greaterThan(2));
      expect(glmEditDistance('abcdefgh', 'ab', 2), greaterThan(2));
    });

    test('within two edits, one for words of up to four letters, at most eight, in the order offered, in the case of the reading', () {
      expect(glmRepickCandidates('Shotcut', 'Shotcut', ['Shortcut', 'Shot cut', 'Shotgun', 'Shutout', 'Shortcuts']), ['Shortcut', 'Shotgun', 'Shutout', 'Shortcuts']);
      // (a word of four letters or fewer: one edit)
      expect(glmRepickCandidates('cxt', 'cxt', ['cat', 'cut', 'cost', 'extra', 'ext']), ['cat', 'cut', 'ext']);
      expect(glmRepickCandidates('cxtx', 'cxtx', ['cat', 'cxt']), ['cxt'], reason: 'cat is two edits from cxtx');
      // (the capitals of the reading)
      expect(glmRepickCandidates('CXT', 'CXT', ['cat']), ['CAT']);
      expect(glmRepickCandidates('Cxt', 'Cxt', ['cat']), ['Cat']);
      // (the marks around stay: the word with the letters put in)
      expect(glmRepickCandidates('(cxt),', 'cxt', ['cat']), ['(cat),']);
      // (what is no word in the list is left out; so is the reading itself)
      expect(glmRepickCandidates('cxt', 'cxt', ['c at', "can't", 'cxt', 'CXT']), isEmpty);
      // (at most eight)
      final many = [for (var i = 0; i < 20; i++) 'cat${String.fromCharCode(97 + i)}'];
      expect(glmRepickCandidates('catx', 'catx', many).length, 8);
      expect(glmRepickCandidates('catxy', 'catxy', many).length, 8);
    });
  });

  group('the decision', () {
    // (the reading: " the" " cxt" end; " cxt" is unsure (-0.7, a little ahead of " cat" with -0.9); its candidates are " cat" and " cut")
    Map<String, Map<int, double>> model({double cat1 = -0.9, double catEnd = -0.1, double cut1 = -1.2, double cutEnd = -0.1, double cxt1 = -0.7, double endAfterCxt = -0.05}) => {
          '': {the: -0.1},
          '$the': {cxt: cxt1, cat: cat1, cut: cut1},
          '$the,$cxt': {end: endAfterCxt},
          '$the,$cat': {end: catEnd},
          '$the,$cut': {end: cutEnd},
        };

    test('without a re-pick it is the plain loop: tokens until the end, every state let go of', () async {
      final host = _Fake(model());
      final out = await glmDecode(host, host.fresh([]), 20, null);
      expect(out.tokens, [the, cxt]);
      expect(out.logProbs, [-0.1, -0.7]);
      expect(out.repicked, isEmpty);
      expect(host.live, 0);
      expect(host.events.every((e) => e.endsWith('drop')), isTrue, reason: 'nothing is kept');
    });

    test('an unsure word that is no dictionary word is put right, and the rest is read from after it', () async {
      final host = _Fake(model());
      final asked = <String>[];
      final repick = repickWith((w) async {
        asked.add(w);
        return w == 'the' ? null : ['cat', 'cut'];
      });
      final out = await glmDecode(host, host.fresh([]), 20, repick);
      expect(out.tokens, [the, cat]);
      expect(out.logProbs, [-0.1, 0.0], reason: 'the dictionary word counts as sure');
      expect(out.repicked.single.from, 'cxt');
      expect(out.repicked.single.to, 'cat');
      // (the reading scored -0.75, the word -1.0)
      expect(out.repicked.single.score, closeTo(-0.25, 1e-9));
      expect(host.replacedWith, [[the, cat]]);
      expect(asked, ['cxt'], reason: 'the was sure (-0.1), so the dictionary was not asked');
      expect(host.live, 0, reason: 'every state is let go of, the kept ones and the losing candidates');
      expect(host.events.where((e) => e.endsWith('keep')).length, greaterThan(0));
    });

    test('a word the dictionary knows is left alone, and so is one the model was sure of', () async {
      final host = _Fake(model());
      var asked = 0;
      final known = await glmDecode(host, host.fresh([]), 20, repickWith((w) async {
        asked++;
        return null;
      }));
      expect(known.tokens, [the, cxt]);
      expect(asked, 1);
      expect(host.live, 0);

      final sure = _Fake(model(cxt1: -0.2));
      asked = 0;
      final out = await glmDecode(sure, sure.fresh([]), 20, repickWith((w) async {
        asked++;
        return ['cat'];
      }));
      expect(out.tokens, [the, cxt]);
      expect(asked, 0);
      expect(sure.live, 0);
    });

    test('the unsure limit is the reader\'s', () async {
      final host = _Fake(model(cxt1: -0.8));
      var asked = 0;
      Future<List<String>?> ask(String w) async {
        asked++;
        return ['cat'];
      }

      await glmDecode(host, host.fresh([]), 20, repickWith(ask, unsure: -1.0));
      expect(asked, 0);
      final other = _Fake(model(cxt1: -0.8));
      await glmDecode(other, other.fresh([]), 20, repickWith(ask, unsure: -0.7));
      expect(asked, 1);
      expect(other.live, 0);
    });

    test('a candidate that scores a little under the reading wins within the margin, not beyond it', () async {
      Future<List<String>?> ask(String w) async => w == 'the' ? null : ['cat'];
      // the reading scored -0.75; cat -1.6 is 0.85 under it
      var host = _Fake(model(cat1: -1.0, catEnd: -0.6));
      var out = await glmDecode(host, host.fresh([]), 20, repickWith(ask));
      expect(out.tokens, [the, cat], reason: 'under the reading by 0.85, within the margin of 1.0');
      expect(out.repicked.single.score, closeTo(-0.85, 1e-9));
      expect(host.live, 0);
      // cat -1.9 is 1.15 under it
      host = _Fake(model(cat1: -1.0, catEnd: -0.9));
      out = await glmDecode(host, host.fresh([]), 20, repickWith(ask));
      expect(out.tokens, [the, cxt]);
      expect(out.repicked, isEmpty);
      expect(host.live, 0);
    });

    test('the best candidate wins; the first of equal ones; the losers are let go of', () async {
      final host = _Fake(model(cat1: -1.0, cut1: -0.8));
      final out = await glmDecode(host, host.fresh([]), 20, repickWith((w) async => w == 'the' ? null : ['cat', 'cut']));
      expect(out.tokens, [the, cut]);
      expect(host.live, 0);
      final tie = _Fake(model(cat1: -1.0, cut1: -1.0));
      final t = await glmDecode(tie, tie.fresh([]), 20, repickWith((w) async => w == 'the' ? null : ['cat', 'cut']));
      expect(t.tokens, [the, cat]);
      expect(tie.live, 0);
    });

    test('a candidate that cannot reach the floor any more is not fed on', () async {
      // " cat" has -9 at once: nothing after it can bring the score back, so it is not fed
      final host = _Fake(model(cat1: -9, cut1: -0.8));
      final out = await glmDecode(host, host.fresh([]), 20, repickWith((w) async => w == 'the' ? null : ['cat', 'cut']));
      expect(out.tokens, [the, cut]);
      expect(host.events.where((e) => e.startsWith('feed $cat')), isEmpty);
      expect(host.live, 0);
    });

    test('a word that ends inside a token that holds more is left alone', () async {
      final host = _Fake({
        '': {cxt: -2.0},
        '$cxt': {atComma: -0.2},
        '$cxt,$atComma': {end: -0.1},
      });
      var asked = 0;
      final out = await glmDecode(host, host.fresh([]), 20, repickWith((w) async {
        asked++;
        return ['cat'];
      }));
      expect(out.tokens, [cxt, atComma]);
      expect(asked, 0);
      expect(host.live, 0);
    });

    test('a word that ends at a mark is put right and the mark is read after it', () async {
      final host = _Fake({
        '': {cxt: -2.0, cat: -2.1},
        '$cxt': {comma: -0.1},
        '$cat': {comma: -0.2},
        '$cat,$comma': {end: -0.1},
      });
      final out = await glmDecode(host, host.fresh([]), 20, repickWith((w) async => ['cat']));
      expect(out.tokens, [cat, comma]);
      expect(host.live, 0);
    });

    test('the end of the text ends a word too, and a word at the first place has a state before it', () async {
      final host = _Fake({
        '': {cxt: -2.0, cat: -2.2},
        '$cxt': {end: -0.1},
        '$cat': {end: -0.1},
      });
      final out = await glmDecode(host, host.fresh([]), 20, repickWith((w) async => ['cat']));
      expect(out.tokens, [cat]);
      expect(host.live, 0);
    });

    test('a word still open when the tokens run out is not changed, and its kept state is let go of', () async {
      final host = _Fake({
        '': {cxt: -2.0},
        '$cxt': {the: -0.1},
      });
      var asked = 0;
      final out = await glmDecode(host, host.fresh([]), 1, repickWith((w) async {
        asked++;
        return ['cat'];
      }));
      expect(out.tokens, [cxt]);
      expect(asked, 0);
      expect(host.live, 0);
    });

    test('a failure while a candidate is tried lets go of every state', () async {
      for (var fail = 1; fail <= 4; fail++) {
        final host = _Fake(model())..failOnFeed = fail;
        Object? caught;
        try {
          await glmDecode(host, host.fresh([]), 20, repickWith((w) async => w == 'the' ? null : ['cat', 'cut']));
        } catch (e) {
          caught = e;
        }
        expect(caught, isA<StateError>(), reason: 'feed $fail');
        expect(host.live, 0, reason: 'feed $fail failed and a state was left');
      }
    });

    test('the model with a letter it cannot say (a token with no bytes) ends the word', () async {
      // (token 11 has no bytes in the fake vocabulary)
      final host = _Fake({
        '': {cxt: -2.0, cat: -2.1},
        '$cxt': {11: -0.1},
        '$cat': {11: -0.1},
        '$cat,11': {end: -0.1},
      });
      final out = await glmDecode(host, host.fresh([]), 20, repickWith((w) async => ['cat']));
      expect(out.tokens, [cat, 11]);
      expect(host.live, 0);
    });
  });

  test('the token bytes of a vocabulary follow the byte-level letters (a space is Ġ, ä is two bytes)', () {
    final vocabulary = GlmVocabulary(['a', 'Ġthe', 'Ã¤', 'Ċ']);
    final bytes = glmTokenBytes(vocabulary);
    expect(bytes[0], [0x61]);
    expect(bytes[1], [0x20, 0x74, 0x68, 0x65]);
    expect(bytes[2], [0xC3, 0xA4]);
    expect(bytes[3], [0x0A]);
    expect(bytes[glmOrdinaryTokens], isNull);
    expect(glmStartsWord(bytes[1], bytes[0]), isTrue);
  });
}
