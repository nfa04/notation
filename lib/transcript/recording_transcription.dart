import 'dart:async';

import 'package:flutter/foundation.dart';

import '../audio/lecture_recorder.dart';
import '../data/audio_repository.dart';
import '../ink/note_ink_reader.dart';
import '../l10n/language.dart';
import '../search/background_ink_reader.dart' show UserActivity, backgroundReadingMayRun;
import '../util/user_message.dart';
import 'recording_transcriber.dart';
import '../models/recording_transcript.dart';

/// The setting that switches writing recordings down without being asked on (`1`); it is off otherwise, as a recording may hold what other people said.
const transcribeRecordingsSetting = 'transcribe_recordings';

enum TranscriptionPhase {
  /// Nothing is written down and nothing will be without being asked.
  none,

  /// It will be written down, when its turn or a good moment comes.
  waiting,
  running,
  done,
  failed,
}

/// Where a recording stands: [fraction] (0 to 1) while running, [reason] when it failed.
class TranscriptionState {
  final TranscriptionPhase phase;
  final double fraction;
  final String reason;
  const TranscriptionState(this.phase, {this.fraction = 0, this.reason = ''});
}

/// Writes the recordings of the notes down, one at a time. By itself only those made with *Record while writing* (or that have lines tied to
/// their moments), under the rule of the background reading of handwriting: the app is left alone, no note is open, nothing is being
/// recorded, and a phone or a tablet is charging (a laptop on its battery writes nothing down, a browser never does; see
/// [backgroundReadingMayRun]). It gives way as soon as one of these ends, and goes on later from the piece it got to. [transcribeNow] does a
/// recording at once, whatever the rule says. Locked notes are never written down, open or not. No model is ever downloaded here.
class RecordingTranscription extends ChangeNotifier {
  final AudioRepository audio;
  final RecordingTranscriber transcriber;

  /// Whether the person wants recordings written down by themselves (the setting and the tools that are on).
  final Future<bool> Function() wanted;
  final Future<bool> Function() onPower;

  /// Whether something is going on that this should not run beside.
  final bool Function() busy;
  final UserActivity activity;
  final Duration quiet, every;

  /// Whether this device writes down by itself at all (not a browser, where the model is too slow).
  final bool background;
  final DateTime Function() _now;

  RecordingTranscription({
    required this.audio,
    required this.transcriber,
    required this.wanted,
    Future<bool> Function()? onPower,
    bool Function()? busy,
    UserActivity? activity,
    this.quiet = const Duration(minutes: 2),
    this.every = const Duration(seconds: 30),
    this.background = !kIsWeb,
    DateTime Function()? now,
  })  : onPower = onPower ?? backgroundReadingMayRun,
        busy = busy ?? (() => NoteInkReader.anyOpen || LectureRecorder.anyRecording),
        activity = activity ?? UserActivity(),
        _now = now ?? DateTime.now;

  Timer? _timer;
  bool _disposed = false, _looking = false, _powerOk = true, _enabled = true;

  /// The recording being written down ('note/sound'), whether the person asked for it, and whether they said stop.
  String? _current;
  bool _manual = false, _stopAsked = false, _stopped = false;
  double _fraction = 0;

  /// Asked for and not started yet; stopped by hand (not taken up again by itself before the app starts again); failed, with why.
  final Set<String> _queued = {}, _held = {};
  final Map<String, String> _failed = {};
  Future<void> _lane = Future.value();

  static String keyOf(NoteAudio a) => '${a.noteId}/${a.id}';

  /// Whether a recording is being written down now.
  bool get running => _current != null;

  /// Whether this device can write down (the model is installed).
  bool get canTranscribe => transcriber.ready;

  void start() {
    if (background) _timer ??= Timer.periodic(every, (_) => unawaited(tick()));
  }

  /// Reads the setting again (for what the screens say).
  Future<void> refresh() async {
    final on = await wanted();
    if (_disposed || on == _enabled) return;
    _enabled = on;
    notifyListeners();
  }

  /// Whether [a] was asked for and waits its turn.
  bool isQueued(NoteAudio a) => _queued.contains(keyOf(a));

  TranscriptionState stateOf(NoteAudio a, RecordingTranscript? transcript, {bool marked = false}) {
    final key = keyOf(a);
    if (_current == key) return TranscriptionState(TranscriptionPhase.running, fraction: _fraction);
    if (_queued.contains(key)) return const TranscriptionState(TranscriptionPhase.waiting);
    final reason = _failed[key];
    if (reason != null) return TranscriptionState(TranscriptionPhase.failed, reason: reason);
    if (transcript?.complete ?? false) return const TranscriptionState(TranscriptionPhase.done);
    final due = background && _enabled && transcriber.ready && !_held.contains(key) && ((transcript?.wanted ?? false) || marked);
    return TranscriptionState(due ? TranscriptionPhase.waiting : TranscriptionPhase.none);
  }

  /// Writes [a] down at once (again, if it was already; corrected lines stay). One at a time: behind what is asked for already, and before
  /// what was running by itself, which gives way.
  Future<void> transcribeNow(NoteAudio a) {
    final key = keyOf(a);
    _held.remove(key);
    _failed.remove(key);
    // (the touch that asks may already have stopped what ran by itself: then it is queued, and goes on from where it got to)
    if (_current == key && !_stopped) {
      _manual = true;
      _stopAsked = false;
      return _lane;
    }
    if (!_queued.add(key)) return _lane;
    notifyListeners();
    return _lane = _lane.then((_) async {
      if (_queued.remove(key)) await _run(a, manual: true);
    });
  }

  /// Stops [a], whether it runs or waits.
  void stop(NoteAudio a) {
    final key = keyOf(a);
    _queued.remove(key);
    _held.add(key);
    if (_current == key) _stopAsked = true;
    notifyListeners();
  }

  bool get _quiet => !_disposed && !busy() && activity.since >= quiet;

  /// One look: writes down what is due, when it is a good moment. Returns how many recordings were finished.
  Future<int> tick() async {
    if (_looking || _disposed || !background || _current != null || _queued.isNotEmpty || !transcriber.ready || !_quiet) return 0;
    _looking = true;
    var done = 0;
    final watch = Timer.periodic(const Duration(seconds: 20), (_) async {
      _powerOk = await _may();
      await refresh();
    });
    try {
      await refresh();
      if (!_enabled || !await _may()) return 0;
      _powerOk = true;
      for (final c in await audio.transcriptionCandidates()) {
        if (!_quiet || !_powerOk || !_enabled || _queued.isNotEmpty) break;
        final key = keyOf(c.audio);
        if (_held.contains(key) || _failed.containsKey(key)) continue;
        final have = await audio.transcriptOf(c.audio.noteId, c.audio.id);
        if ((have?.complete ?? false) || (!c.marked && !(have?.wanted ?? false))) continue;
        var finished = false;
        await (_lane = _lane.then((_) async => finished = await _run(c.audio, manual: false)));
        if (finished) done++;
      }
    } catch (e) {
      debugPrint('[transcript] writing recordings down in the background failed: $e');
    } finally {
      watch.cancel();
      _looking = false;
    }
    return done;
  }

  Future<bool> _may() async {
    try {
      return await onPower();
    } catch (_) {
      return false;
    }
  }

  /// Writes one recording down; true when it was heard whole. Never throws.
  Future<bool> _run(NoteAudio a, {required bool manual}) async {
    if (_disposed) return false;
    final key = keyOf(a);
    _current = key;
    _manual = manual;
    _stopAsked = false;
    _fraction = 0;
    // (once said, stop stays said: a piece the model was interrupted in is not taken for heard)
    _stopped = false;
    bool stop() => _stopped = _stopped || _disposed || _stopAsked || (!_manual && (_queued.isNotEmpty || !_quiet || !_powerOk || !_enabled));
    notifyListeners();
    Future<void>? saving;
    try {
      if (!await audio.mayTranscribe(a.noteId, a.id)) return false;
      if (!transcriber.ready) throw StateError(tr('The speech model is not installed (see the settings).'));
      final old = await audio.transcriptOf(a.noteId, a.id);
      final file = await audio.fileOf(a);
      if (file == null) throw StateError(tr('The file of this sound is missing.'));
      final model = transcriber.model;
      // a whole hearing stays until the new one is whole; a part is gone on from, unless another model made it
      final again = old?.complete ?? false;
      final resume = old != null && !again && old.model == model && old.doneMs > 0;
      final before = resume ? old.segments : const <HeardSegment>[];
      var heard = before;
      var language = resume ? old.language : '';
      var from = resume ? old.doneMs : 0;
      final length = a.duration.inMilliseconds;
      if (length > 0) _fraction = (from / length).clamp(0.0, 1.0);
      notifyListeners();
      var gone = false;
      await transcriber.transcribe(
        await file.readAsBytes(),
        from: from / 1000,
        language: language.isEmpty ? null : language,
        onPiece: (segments, done, spoken) {
          if (gone || stop()) return;
          heard = [...before, for (final s in segments) HeardSegment.of(s)];
          from = (done * 1000).round();
          language = spoken;
          if (length > 0) _fraction = (from / length).clamp(0.0, 1.0);
          if (!again) {
            final part = (heard: heard, language: language, done: from);
            saving = audio
                .updateTranscript(a.noteId, a.id,
                    (t) => (t ?? const RecordingTranscript()).copyWith(segments: part.heard, language: part.language, model: model, madeAt: _now().millisecondsSinceEpoch, complete: false, doneMs: part.done),
                    unlockedOnly: true, announce: false)
                .then((ok) {
              gone = gone || !ok;
              if (!_disposed) notifyListeners();
            }, onError: (Object e) => debugPrint('[transcript] a part could not be kept: $e'));
          }
          notifyListeners();
        },
        shouldStop: () => gone || stop(),
      );
      await saving;
      if (_stopped || gone) return false;
      return await audio.updateTranscript(
          a.noteId,
          a.id,
          (t) => (t ?? const RecordingTranscript())
              .copyWith(segments: heard, language: language, model: model, madeAt: _now().millisecondsSinceEpoch, complete: true, doneMs: length > from ? length : from),
          unlockedOnly: true);
    } catch (e) {
      if (!_stopped) _failed[key] = userMessage(e);
      return false;
    } finally {
      _current = null;
      _fraction = 0;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
