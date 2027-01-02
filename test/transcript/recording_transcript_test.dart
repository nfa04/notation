import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/audio/sound_marks.dart';
import 'package:notes/models/recording_transcript.dart';
import 'package:notes/models/said_around.dart';

/// A hearing of [count] lines of five seconds, one every ten.
RecordingTranscript heard(int count, {String word = 'line', String model = 'm', int madeAt = 1000, bool complete = true}) => RecordingTranscript(
    language: 'en',
    model: model,
    madeAt: madeAt,
    complete: complete,
    doneMs: count * 10000,
    segments: [for (var i = 0; i < count; i++) HeardSegment(i * 10000, i * 10000 + 5000, '$word $i')]);

List<String> texts(RecordingTranscript t) => [for (final l in t.lines()) l.text];

void main() {
  group('corrections', () {
    test('a corrected line is marked, and can be taken back', () {
      final t = heard(3);
      final fixed = t.correct(t.lines()[1], '  eigen   vector ', 5);
      expect(texts(fixed), ['line 0', 'eigen vector', 'line 2']);
      expect([for (final l in fixed.lines()) l.corrected], [false, true, false]);
      final back = fixed.correct(fixed.lines()[1], '', 4);
      expect(texts(back), ['line 0', 'line 1', 'line 2']);
      expect(back.corrections.single.at, greaterThan(fixed.corrections.single.at), reason: 'taking back is later than what it takes back, whatever the clock says');
    });

    test('a corrected line stays when another hearing cuts the lines elsewhere', () {
      final t = heard(3);
      final fixed = t.correct(t.lines()[1], 'eigenvector', 5);
      const again = RecordingTranscript(model: 'other', madeAt: 9000, complete: true, doneMs: 30000, segments: [
        HeardSegment(100, 5100, 'new 0'),
        HeardSegment(9800, 12000, 'eigen'),
        HeardSegment(12000, 15200, 'rector'),
        HeardSegment(20000, 25000, 'new 2'),
      ]);
      final merged = RecordingTranscript.merge(fixed, again);
      expect(merged.model, 'other');
      expect(texts(merged), ['new 0', 'eigenvector', 'new 2']);
    });

    test('a heard line that only begins where a correction ends is not lost', () {
      const t = RecordingTranscript(complete: true, segments: [HeardSegment(0, 2000, 'a'), HeardSegment(2000, 2000, 'b'), HeardSegment(2000, 4000, 'c')]);
      expect(texts(t.correct(const TranscriptLine(0, 2000, 'a'), 'A', 1)), ['A', 'b', 'c']);
    });
  });

  group('two devices', () {
    test('the merge is the same whichever is first', () {
      final whole = heard(3, madeAt: 2000);
      final later = heard(3, word: 'later', madeAt: 3000);
      final part = heard(1, complete: false, madeAt: 9000).copyWith(wanted: true);
      for (final (a, b) in [(whole, later), (whole, part), (later, part), (const RecordingTranscript(wanted: true), part)]) {
        expect(RecordingTranscript.merge(a, b).encode(), RecordingTranscript.merge(b, a).encode());
      }
      expect(RecordingTranscript.merge(whole, part).segments, hasLength(3), reason: 'a whole hearing before a part, however late');
      expect(texts(RecordingTranscript.merge(whole, later)), ['later 0', 'later 1', 'later 2']);
      expect(RecordingTranscript.merge(whole, part).wanted, isTrue);
    });

    test('of two corrections of one line the later wins, and others are all kept', () {
      final t = heard(3);
      final a = t.correct(t.lines()[0], 'from a', 10).correct(t.lines()[1], 'only a', 10);
      final b = t.correct(t.lines()[0], 'from b', 20).correct(t.lines()[2], 'only b', 5);
      final m = RecordingTranscript.merge(a, b);
      expect(texts(m), ['from b', 'only a', 'only b']);
      expect(m.encode(), RecordingTranscript.merge(b, a).encode());
    });

    test('a part heard so far stays on its device; the wish for it and corrections travel', () {
      final part = heard(2, complete: false);
      expect(part.forTravel(), isNull);
      final wanted = part.copyWith(wanted: true).forTravel()!;
      expect((wanted.wanted, wanted.segments.length, wanted.doneMs), (true, 0, 0));
      expect(part.correct(part.lines()[0], 'x', 1).forTravel()!.segments, hasLength(2));
      expect(heard(2).forTravel()!.segments, hasLength(2));
    });
  });

  group('the file', () {
    test('it comes back as it was written', () {
      final t = heard(2).copyWith(wanted: true);
      final fixed = t.correct(t.lines()[0], 'ü "quoted"', 7);
      final back = RecordingTranscript.decode(fixed.encode())!;
      expect(back.encode(), fixed.encode());
      expect((back.language, back.model, back.madeAt, back.complete, back.doneMs, back.wanted), ('en', 'm', 1000, true, 20000, true));
    });

    test('what is not well formed is left out; a later version is not read', () {
      final t = RecordingTranscript.fromJson({
        'version': 1,
        'complete': 'yes',
        'segments': [
          [0, 5, 'ok'],
          [5, 1, 'backwards'],
          [-1, 1, 'before the start'],
          [1, 2],
          'rubbish',
        ],
        'corrections': [
          [0, 5, 'x'],
        ],
      })!;
      expect(t.complete, isFalse);
      expect(t.segments.map((s) => s.text), ['ok']);
      expect(t.corrections, isEmpty);
      final newer = const RecordingTranscript().encode();
      expect(RecordingTranscript.isNewer(newer), isFalse);
      expect(RecordingTranscript.fromJson({'version': 2, 'segments': []}), isNull);
    });
  });

  group('what was said around a block', () {
    MarkedRecording recording(String id, List<(String, int)> marks, {int seconds = 600, RecordingTranscript? transcript}) => MarkedRecording(
        audioId: id, durationMs: seconds * 1000, marks: [for (final m in marks) SoundMark(m.$1, 0, m.$2 * 1000)], transcript: transcript ?? heard(seconds ~/ 10));

    test('thirty seconds before and after', () {
      final said = saidAround({'s1'}, [recording('r', [('s1', 100), ('other', 300)])]).single;
      expect((said.audioId, said.fromMs, said.toMs, said.atMs), ('r', 70000, 130000, 100000));
      expect(said.lines.first.startMs, 70000);
      expect(said.lines.last.startMs, 120000);
      expect(said.text, startsWith('line 7 line 8'));
    });

    test('strokes close together are one stretch, a line added after a pause is another', () {
      final said = saidAround({'a', 'b', 'c'}, [recording('r', [('a', 10), ('b', 50), ('c', 400)])]);
      expect([for (final s in said) (s.fromMs, s.toMs, s.atMs)], [(0, 80000, 10000), (370000, 430000, 400000)]);
    });

    test('several recordings, in the order given; one without a transcript or without the block adds nothing', () {
      final said = saidAround({'a', 'b'}, [
        recording('first', [('a', 100)]),
        const MarkedRecording(audioId: 'none', durationMs: 60000, marks: [SoundMark('b', 0, 1000)]),
        recording('other', [('z', 100)]),
        recording('last', [('b', 20)]),
      ]);
      expect([for (final s in said) s.audioId], ['first', 'last']);
    });

    test('what was written while nothing was recorded has no mark and nothing said', () {
      expect(saidAround({'before'}, [recording('r', [('a', 100)])]), isEmpty);
      expect(saidAround({}, [recording('r', [('a', 100)])]), isEmpty);
    });

    test('a recording that was cut: the stretch ends with the sound, and a moment far past it says nothing', () {
      final cut = recording('r', [('a', 110), ('b', 500)], seconds: 120);
      final said = saidAround({'a'}, [cut]).single;
      expect(said.toMs, 120000);
      expect(said.lines.last.startMs, 110000);
      expect(saidAround({'b'}, [cut]), isEmpty);
    });

    test('a stretch in which nothing was said is left out; corrected lines are what was said', () {
      final quiet = heard(1);
      expect(saidAround({'a'}, [recording('r', [('a', 300)], transcript: quiet)]), isEmpty);
      final fixed = quiet.correct(quiet.lines()[0], 'fixed', 1);
      expect(saidAround({'a'}, [recording('r', [('a', 2)], transcript: fixed)]).single.text, 'fixed');
    });
  });
}
