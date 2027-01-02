import 'dart:async';

import 'package:flutter/foundation.dart';

import '../audio/lecture_recorder.dart';
import 'package:notation_content/audio/sound_marks.dart';
import '../audio/sound_player.dart';

/// The sound of a note in the editor: the player (made when first needed), the recording that goes on while the note is written, where
/// each line was written in the recordings, and which lines are lit at this moment of the sound that plays. The editor owns it.
///
/// A sound that plays moves its position many times a second: that reaches [lit] (which changes only when another line is lit) and the
/// widgets that listen to the player themselves, never the editor's own build.
class AudioController extends ChangeNotifier {
  /// [recordingOf] says which recording the file [path] is (null: not one of this note's); [onLit] is told when other lines are lit.
  AudioController({required this.makePlayer, required this.recordingOf, required this.onLit});

  final SoundPlayer Function() makePlayer;
  final Future<String?> Function(String path) recordingOf;
  final void Function(Set<String> ids) onLit;

  SoundPlayer? _player;

  /// The recording that goes on while the note is written (the lecture button), and how many elements each page had when it last looked.
  LectureRecorder? lecture;
  final Map<int, int> lectureCounts = {};

  /// Where each element was written in the recordings that were made (by the element's id).
  Map<String, SoundPoint> _marks = const {};

  /// Following the sound that plays: which file, which recording it is (null: not one with marks, or not known yet), its marks in order.
  String? _followPath, _followAudioId;
  SoundTimeline? _timeline;

  /// The elements lit at this moment of the sound.
  final ValueNotifier<Set<String>> lit = ValueNotifier(const {});

  bool _closed = false;

  /// The player, if one was made.
  SoundPlayer? get player => _player;

  /// The player, made now if there is none.
  SoundPlayer get sounds {
    var player = _player;
    if (player == null) {
      player = _player = makePlayer();
      player.addListener(_tick);
    }
    return player;
  }

  Map<String, SoundPoint> get marks => _marks;

  /// The recording that is being followed (null: none, or not known yet).
  String? get followedAudioId => _followAudioId;

  /// The marks changed (a recording was made, or deleted): the lines that are lit are worked out again from these.
  set marks(Map<String, SoundPoint> value) {
    _marks = value;
    _timeline = null;
    update();
  }

  /// The timeline of the recording that is followed (null when there is none).
  SoundTimeline? get timeline {
    final id = _followAudioId;
    return id == null ? null : (_timeline ??= SoundTimeline(id, _marks));
  }

  /// The sound being played changes or moves on: the lines written at this moment of it are lit.
  void _tick() {
    final player = _player;
    if (player == null) return;
    final path = player.path;
    if (path != _followPath) {
      // another sound (or none): which recording is it?
      _followPath = path;
      _followAudioId = null;
      _timeline = null;
      lit.value = const {};
      if (path != null) unawaited(_findRecording(path));
      return;
    }
    update();
  }

  Future<void> _findRecording(String path) async {
    final found = await recordingOf(path);
    if (_closed || _followPath != path) return; // (it has changed since)
    _followAudioId = found;
    update();
  }

  /// Lights the lines of this moment of the sound; tells [onLit] when they are others than before.
  void update() {
    final player = _player;
    Set<String> ids = const {};
    if (player != null && player.path != null && _followAudioId != null && _marks.isNotEmpty) {
      ids = timeline!.idsAt(player.position);
    }
    if (setEquals(ids, lit.value)) return;
    lit.value = ids;
    onLit(ids);
  }

  /// A page's change of what was written is not this controller's: the editor asks which page [followedPage] was lit on itself.
  int? followedPage;

  @override
  void dispose() {
    _closed = true;
    _player?.removeListener(_tick);
    _player?.dispose();
    lit.dispose();
    super.dispose();
  }
}
