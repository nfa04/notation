import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/audio/sound_marks.dart';
import 'package:notes/audio/wav.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/search/background_ink_reader.dart';
import 'package:notes/speech/speech_to_text.dart';
import 'package:notes/speech/whisper_timestamps.dart';
import 'package:notes/transcript/recording_transcriber.dart';
import 'package:notes/transcript/recording_transcription.dart';
import 'package:notes/models/transcript.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

/// Writes a line every ten seconds, `said <n>`, as far as [pieces].
class Scripted implements RecordingTranscriber {
  @override
  bool ready = true;
  @override
  String model = 'scripted';
  int pieces = 3;
  String word = 'said';
  Object? failWith;
  Future<void> Function(int piece)? before;

  /// Where each run began, and how many ran at once at most.
  final froms = <double>[];
  int running = 0, most = 0;

  @override
  Future<void> transcribe(Uint8List wav,
      {required double from, String? language, required void Function(List<TranscriptSegment> heard, double done, String language) onPiece, required bool Function() shouldStop}) async {
    froms.add(from);
    most = math.max(most, ++running);
    try {
      if (failWith != null) throw failWith!;
      final heard = <TranscriptSegment>[];
      for (var i = from ~/ 10; i < pieces; i++) {
        await before?.call(i);
        await Future<void>.delayed(Duration.zero);
        if (shouldStop()) return;
        heard.add(TranscriptSegment(i * 10.0, i * 10.0 + 5, '$word $i'));
        onPiece(List.of(heard), (i + 1) * 10.0, language ?? 'en');
      }
    } finally {
      running--;
    }
  }
}

class _Engine implements WhisperEngine {
  int windows = 0;
  @override
  Future<String> transcribe(Float32List window, {String? language, void Function(String language)? detected, bool Function()? shouldStop}) async => '';
  @override
  Future<List<TimedText>> transcribeTimed(Float32List window, {String? language, void Function(String language)? detected, bool Function()? shouldStop}) async {
    if (language == null) detected?.call('de');
    return [TimedText(0, 2, 'w${++windows}')];
  }

  @override
  Future<void> close() async {}
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Database db;
  late AudioRepository audio;
  late Scripted script;
  late DateTime now;
  late UserActivity activity;
  late bool charging, busy, wanted;
  late RecordingTranscription service;
  final wav = wavFromMuLaw(Uint8List.fromList(List.filled(8000 * 30, 0xFF)), 8000);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('transcribe');
    db = await AppDatabase.open(path: '${dir.path}/n.db');
    await db.insert('notes', {'id': 'n1', 'created_at': 1, 'updated_at': 1});
    audio = AudioRepository(db, root: () async => Directory('${dir.path}/audio'));
    script = Scripted();
    now = DateTime(2026, 5, 1, 12);
    activity = UserActivity(now: () => now);
    now = now.add(const Duration(minutes: 5));
    charging = true;
    busy = false;
    wanted = true;
    service = RecordingTranscription(
      audio: audio,
      transcriber: script,
      wanted: () async => wanted,
      onPower: () => backgroundReadingMayRun(platform: TargetPlatform.android, charging: () async => charging),
      busy: () => busy,
      activity: activity,
      background: true,
    );
  });

  tearDown(() async {
    service.dispose();
    await db.close();
    await deleteTree(dir);
  });

  /// A recording with a line written while it ran.
  Future<NoteAudio> lecture({DateTime? at}) async {
    final a = await audio.add('n1', wav, createdAt: at);
    await audio.saveMarks('n1', a.id, const [SoundMark('s1', 0, 1000)]);
    return a;
  }

  /// Waits until a part of what runs is written: it is written beside the hearing, not before it goes on.
  Future<void> partOf(NoteAudio a) async {
    while (await audio.transcriptOf(a.noteId, a.id) == null) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  Future<List<String>> lines(NoteAudio a) async => [for (final l in (await audio.transcriptOf(a.noteId, a.id))?.lines() ?? const []) l.text];

  test('left alone, charging and with nothing open, a lecture is written down; not otherwise', () async {
    final a = await lecture();
    charging = false;
    expect(await service.tick(), 0);
    charging = true;
    busy = true;
    expect(await service.tick(), 0);
    busy = false;
    activity.touch();
    expect(await service.tick(), 0);
    now = now.add(const Duration(minutes: 5));
    wanted = false;
    expect(await service.tick(), 0);
    wanted = true;
    script.ready = false;
    expect(await service.tick(), 0);
    script.ready = true;
    expect(script.froms, isEmpty);
    expect(await audio.transcriptOf('n1', a.id), isNull);

    expect(await service.tick(), 1);
    final t = (await audio.transcriptOf('n1', a.id))!;
    expect((t.complete, t.model, t.language, t.doneMs), (true, 'scripted', 'en', 30000));
    expect(await lines(a), ['said 0', 'said 1', 'said 2']);
    expect(service.stateOf(a, t).phase, TranscriptionPhase.done);
    expect(await service.tick(), 0, reason: 'once is enough');
  });

  test('only recordings made while writing are taken by themselves, lines or none; not those of a meeting', () async {
    final meeting = await audio.add('n1', wav);
    final silent = await audio.add('n1', wav);
    await audio.wantTranscript('n1', silent.id);
    expect(await service.tick(), 1);
    expect(await audio.transcriptOf('n1', meeting.id), isNull);
    expect((await audio.transcriptOf('n1', silent.id))!.complete, isTrue);
  });

  test('interrupted, it goes on from the piece it got to', () async {
    final a = await lecture();
    script.before = (i) async {
      if (i == 1) activity.touch(); // the person is back
    };
    expect(await service.tick(), 0);
    final part = (await audio.transcriptOf('n1', a.id))!;
    expect((part.complete, part.doneMs), (false, 10000));
    expect(service.stateOf(a, part, marked: true).phase, TranscriptionPhase.waiting);

    script.before = null;
    now = now.add(const Duration(minutes: 5));
    expect(await service.tick(), 1);
    expect(script.froms, [0, 10]);
    expect(await lines(a), ['said 0', 'said 1', 'said 2']);
  });

  test('another model begins again', () async {
    final a = await lecture();
    script.before = (i) async {
      if (i == 1) activity.touch();
    };
    await service.tick();
    script.before = null;
    script.model = 'better';
    await service.transcribeNow(a);
    expect(script.froms, [0, 0]);
  });

  test('transcribe now does not wait for a good moment, and runs one at a time', () async {
    final a = await audio.add('n1', wav), b = await audio.add('n1', wav);
    charging = false;
    busy = true;
    activity.touch();
    await Future.wait([service.transcribeNow(a), service.transcribeNow(b), service.transcribeNow(a)]);
    expect(script.most, 1);
    expect(script.froms, [0, 0]);
    expect(await lines(a), hasLength(3));
    expect(await lines(b), hasLength(3));
  });

  test('stopped by hand it is not taken up again by itself, and transcribe now goes on', () async {
    final a = await lecture();
    script.before = (i) async {
      if (i == 1) service.stop(a);
    };
    await service.transcribeNow(a);
    script.before = null;
    expect(await service.tick(), 0);
    expect(service.stateOf(a, await audio.transcriptOf('n1', a.id), marked: true).phase, TranscriptionPhase.none);
    await service.transcribeNow(a);
    expect(script.froms, [0, 10]);
    expect(await lines(a), hasLength(3));
  });

  test('a failure is told with its reason and not tried again by itself', () async {
    final a = await lecture();
    script.failWith = StateError('the model fell over');
    expect(await service.tick(), 0);
    final state = service.stateOf(a, null, marked: true);
    expect(state.phase, TranscriptionPhase.failed);
    expect(state.reason, isNotEmpty);
    expect(await service.tick(), 0);
    expect(script.froms, hasLength(1));
    script.failWith = null;
    await service.transcribeNow(a);
    expect(await lines(a), hasLength(3));
  });

  test('a corrected line stays through a new transcription, and one made while it runs too', () async {
    final a = await lecture();
    script.before = (i) async {
      if (i != 2) return;
      await partOf(a);
      await audio.correctLine('n1', a.id, (await audio.transcriptOf('n1', a.id))!.lines()[0], 'mine');
    };
    await service.transcribeNow(a);
    expect(await lines(a), ['mine', 'said 1', 'said 2']);
    script.before = null;
    script.word = 'again';
    await service.transcribeNow(a);
    expect(await lines(a), ['mine', 'again 1', 'again 2']);
  });

  test('an interrupted second hearing leaves the first whole', () async {
    final a = await lecture();
    await service.transcribeNow(a);
    script.word = 'again';
    script.before = (i) async {
      if (i == 1) service.stop(a);
    };
    await service.transcribeNow(a);
    expect(await lines(a), ['said 0', 'said 1', 'said 2']);
    expect((await audio.transcriptOf('n1', a.id))!.complete, isTrue);
  });

  test('a locked note is not written down, even when asked; one locked while it runs keeps nothing new', () async {
    final a = await lecture();
    await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: ['n1']);
    expect(await service.tick(), 0);
    await service.transcribeNow(a);
    expect(script.froms, isEmpty);
    expect(await audio.transcriptOf('n1', a.id), isNull);

    await db.update('notes', {'lock_mode': 0}, where: 'id = ?', whereArgs: ['n1']);
    script.before = (i) async {
      if (i != 1) return;
      await partOf(a);
      await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: ['n1']);
    };
    await service.transcribeNow(a);
    expect((await audio.transcriptOf('n1', a.id))!.complete, isFalse);
  });

  test('a transcript goes with its recording, and none is written for one that was removed', () async {
    final a = await lecture();
    script.before = (i) async {
      if (i != 1) return;
      await partOf(a);
      await audio.remove(a);
    };
    await service.transcribeNow(a);
    expect(Directory('${dir.path}/audio/n1').listSync(), isEmpty);

    final b = await lecture();
    script.before = null;
    await service.transcribeNow(b);
    expect(await audio.purgeOrphans(), 0, reason: 'a transcript is not an orphan while its sound is kept');
    await audio.removeAllFor('n1', wipe: true);
    expect(Directory('${dir.path}/audio/n1').listSync(), isEmpty);
  });

  test('skipping the start of the sound', () async {
    Stream<Float32List> blocks() => Stream.fromIterable([Float32List.fromList([0, 1, 2]), Float32List.fromList([3, 4, 5])]);
    Future<List<double>> from(int n) async => [await for (final b in skipSamples(blocks(), n)) ...b];
    expect(await from(0), [0, 1, 2, 3, 4, 5]);
    expect(await from(4), [4, 5]);
    expect(await from(3), [3, 4, 5]);
    expect(await from(9), isEmpty);
  });

  test('with Whisper: the recording is decoded, and going on in the middle gives the times of the whole', () async {
    final models = Directory('${dir.path}/models');
    final speech = SpeechToText(settings: SettingsRepository(db), modelsRoot: () async => models, engine: (_, _) async => _Engine());
    for (final name in speech.spec.files.keys) {
      File('${models.path}/${speech.spec.folder}/$name')
        ..createSync(recursive: true)
        ..writeAsStringSync('x');
    }
    await speech.load();
    addTearDown(speech.unload);
    final random = math.Random(3);
    final noise = wavFromMuLaw(Uint8List.fromList([for (var i = 0; i < 8000 * 40; i++) linearToMuLaw(random.nextInt(16000) - 8000)]), 8000);
    final transcriber = WhisperRecordingTranscriber(speech);
    expect((transcriber.ready, transcriber.model), (true, speech.spec.id));

    final done = <double>[];
    var all = <TranscriptSegment>[];
    var language = '';
    await transcriber.transcribe(noise, from: 0, onPiece: (heard, at, l) {
      all = heard;
      done.add(at);
      language = l;
    }, shouldStop: () => false);
    expect(language, 'de');
    expect(done, hasLength(2));
    expect(done.last, closeTo(40, 0.1));
    expect(all.map((s) => s.start), [0, done.first]);

    var rest = <TranscriptSegment>[];
    await transcriber.transcribe(noise, from: done.first, language: 'de', onPiece: (heard, at, l) => rest = heard, shouldStop: () => false);
    expect(rest.single.start, closeTo(done.first, 0.001));
  });
}
