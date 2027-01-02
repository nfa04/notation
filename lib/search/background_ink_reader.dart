import 'dart:async';

import 'package:flutter/foundation.dart';

import '../collab/device_budget.dart' show DeviceBudget;
import '../data/note_repository.dart';
import '../ink/note_ink_reader.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'ink_indexer.dart';

/// When the person last touched the app (the screen, the pen, a key): the app is idle when it was a while ago.
class UserActivity {
  /// The single process-wide activity tracker shared by background ink reading, recording transcription, graph reading, and adapter training.
  static final UserActivity shared = UserActivity();

  DateTime _last;
  final DateTime Function() _now;
  UserActivity({DateTime Function()? now})
      : _now = now ?? DateTime.now,
        _last = (now ?? DateTime.now)();

  void touch() => _last = _now();

  Duration get since => _now().difference(_last);
}

/// Whether reading in the background may use this device's power now: a phone or a tablet only while it is charging; a computer unless
/// it says it runs on its battery (a laptop off the charger reads nothing; a computer that tells nothing of a battery reads); a browser
/// never.
Future<bool> backgroundReadingMayRun({TargetPlatform? platform, Future<bool?> Function()? charging}) async {
  if (kIsWeb && platform == null) return false;
  final p = platform ?? defaultTargetPlatform;
  final mobile = p == TargetPlatform.android || p == TargetPlatform.iOS;
  try {
    final on = await (charging ?? () async => (await DeviceBudget.readPlatform()).charging)();
    return on ?? !mobile;
  } catch (_) {
    return !mobile;
  }
}

/// Reads the handwriting of the notes that were not opened since the reader was installed (imported ones, old ones) while the app is
/// idle, so that the search, the assistant and the cards find it (the notes that are open are read by their editors, see
/// [NoteInkReader]). It goes through the library with [InkIndexer], the notes changed last first, and gives way at once when the person
/// does something, opens a note or the device leaves the charger (a phone or a tablet reads only while charging, see
/// [backgroundReadingMayRun]). It follows the setting that switches reading for the search off ([inkIndexSetting]).
class BackgroundInkReading {
  final NoteRepository repository;

  /// Reads strokes as text; as LaTeX ([readMath], when [mathReady]: the formula reader is installed).
  final Future<String> Function(List<DrawingStroke> strokes) read;
  final Future<String> Function(List<DrawingStroke> strokes)? readMath;
  final bool Function() mathReady;
  final Future<String> Function()? readerTag;

  /// Whether there is a reader to read with (the AI and the handwriting are on and the model is installed).
  final bool Function() canRead;

  /// Whether the person wants the writing read for the search (the setting is not off).
  final Future<bool> Function() wanted;

  /// Whether the power is right (see [backgroundReadingMayRun]).
  final Future<bool> Function() onPower;

  /// Whether a note is open in an editor (it reads its own writing).
  final bool Function() editorOpen;
  final UserActivity activity;

  /// How long the app has to be left alone before this starts, and how often it looks.
  final Duration quiet, every;

  BackgroundInkReading({
    required this.repository,
    required this.read,
    required this.canRead,
    required this.wanted,
    this.readMath,
    this.mathReady = _no,
    this.readerTag,
    Future<bool> Function()? onPower,
    bool Function()? editorOpen,
    UserActivity? activity,
    this.quiet = const Duration(minutes: 2),
    this.every = const Duration(seconds: 30),
  })  : onPower = onPower ?? backgroundReadingMayRun,
        editorOpen = editorOpen ?? (() => NoteInkReader.anyOpen),
        activity = activity ?? UserActivity();

  static bool _no() => false;

  Timer? _timer;
  bool _running = false, _disposed = false, _powerOk = true;

  /// The notes read completely, by the time they were last changed at: a note is looked at again only when it changed.
  final Map<String, int> _doneAt = {};

  /// How many blocks were read since this started (for the tests and the log).
  int blocksRead = 0;

  /// Whether it is reading now (other heavy work waits for it).
  bool get running => _running;

  void start() => _timer ??= Timer.periodic(every, (_) => unawaited(tick()));

  bool get _quiet => !_disposed && !editorOpen() && activity.since >= quiet;

  /// One look: reads, when it is a good moment and there is something to read. Returns how many blocks were read.
  Future<int> tick() async {
    if (_running || _disposed || !canRead() || !_quiet) return 0;
    _running = true;
    final watch = Timer.periodic(const Duration(seconds: 20), (_) async => _powerOk = await _may());
    try {
      if (!await wanted() || !await _may()) return 0;
      _powerOk = true;
      final notes = [for (final n in await repository.text.noteIdsWithInkByRecent()) if (_doneAt[n.id] != n.updatedAt) n];
      if (notes.isEmpty) return 0;
      final math = mathReady() ? readMath : null;
      var stopped = false;
      bool stop() => stopped = stopped || _disposed || !canRead() || !_quiet || !_powerOk;
      final n = await InkIndexer(repository, read, readMath: math, readerTag: readerTag).run(stop: stop, only: [for (final n in notes) n.id]);
      blocksRead += n;
      if (!stopped) {
        for (final note in notes) {
          _doneAt[note.id] = note.updatedAt;
        }
      }
      return n;
    } catch (e) {
      debugPrint('[ink] reading the library in the background failed: $e');
      return 0;
    } finally {
      watch.cancel();
      _running = false;
    }
  }

  Future<bool> _may() async {
    try {
      return await onPower();
    } catch (_) {
      return false;
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
  }
}
