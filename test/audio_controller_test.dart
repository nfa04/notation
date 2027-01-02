import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/audio/sound_marks.dart';
import 'package:notes/audio/sound_player.dart';
import 'package:notes/screens/audio_controller.dart';

class _Player extends ChangeNotifier implements SoundPlayer {
  @override
  String? path;
  @override
  bool playing = false, paused = false;
  @override
  Duration position = Duration.zero, length = Duration.zero;
  @override
  bool canSeek = true;

  void move({String? file, Duration? to}) {
    if (file != null) path = file;
    if (to != null) position = to;
    playing = path != null;
    notifyListeners();
  }

  @override
  Future<void> play(String path, {Duration from = Duration.zero, Duration? length}) async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> seek(Duration to) async {}
  @override
  Future<void> stop() async {}
}

void main() {
  test('the lines of the moment are lit as the sound plays, and the editor is told only when they are others', () async {
    final player = _Player();
    final told = <Set<String>>[];
    final c = AudioController(makePlayer: () => player, recordingOf: (path) async => path == 'a.wav' ? 'A' : null, onLit: told.add);
    expect(c.player, isNull);
    expect(c.sounds, same(player));
    expect(c.sounds, same(player)); // (made once)
    c.marks = {'s1': const SoundPoint('A', 1000), 's2': const SoundPoint('A', 20000), 'other': const SoundPoint('B', 500)};

    // a sound that is not followed yet lights nothing
    player.move(file: 'a.wav', to: const Duration(milliseconds: 1500));
    await Future<void>.delayed(Duration.zero);
    expect(c.followedAudioId, 'A');
    expect(c.lit.value, {'s1'});
    expect(told, [
      {'s1'}
    ]);

    // the position ticks inside the same moment: nothing new, nobody told
    var litChanges = 0;
    c.lit.addListener(() => litChanges++);
    for (var i = 0; i < 40; i++) {
      player.move(to: Duration(milliseconds: 1500 + i * 10));
    }
    expect(litChanges, 0);
    expect(told.length, 1);

    // the next line comes up
    player.move(to: const Duration(seconds: 21));
    expect(c.lit.value, {'s2'});
    expect(told.length, 2);

    // another file that is none of the note's recordings: nothing is lit
    player.move(file: 'else.wav', to: const Duration(seconds: 1));
    await Future<void>.delayed(Duration.zero);
    expect(c.followedAudioId, isNull);
    expect(c.lit.value, isEmpty);
    expect(c.timeline, isNull);

    // the marks change (a recording was deleted): worked out again
    player.move(file: 'a.wav', to: const Duration(milliseconds: 1500));
    await Future<void>.delayed(Duration.zero);
    expect(c.lit.value, {'s1'});
    c.marks = const {};
    expect(c.lit.value, isEmpty);
    c.dispose();
  });

  test('a recording found after the sound was stopped is not taken', () async {
    final player = _Player();
    final c = AudioController(
      makePlayer: () => player,
      recordingOf: (path) => Future<String?>.delayed(const Duration(milliseconds: 20), () => 'A'),
      onLit: (_) {},
    );
    c.sounds;
    c.marks = {'s1': const SoundPoint('A', 0)};
    player.move(file: 'a.wav');
    player.path = null;
    player.notifyListeners();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(c.followedAudioId, isNull);
    c.dispose();
  });
}
