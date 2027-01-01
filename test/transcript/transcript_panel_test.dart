import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/audio/wav.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/audio_panel.dart';
import 'package:notes/transcript/recording_transcript.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../audio_ui_test.dart' show FakePlayer;
import '../support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('the lines of a transcript: a press plays from there, the line being said is lit, a correction is kept', (tester) async {
    late Database db;
    late Directory dir;
    late AudioRepository audio;
    late String id;
    late NoteAudio rec;
    await tester.runAsync(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      dir = await Directory.systemTemp.createTemp('transcript_ui_');
      audio = AudioRepository(db, root: () async => dir);
      id = await NoteRepository(db).createNote(title: 'Lecture');
      rec = await audio.add(id, wavFromMuLaw(Uint8List.fromList(List.filled(8000 * 65, 0xFF)), 8000), title: 'Monday');
      await audio.updateTranscript(id, rec.id, (_) => const RecordingTranscript(complete: true, doneMs: 65000, segments: [HeardSegment(0, 4000, 'first line'), HeardSegment(20000, 25000, 'second line')]));
    });
    addTearDown(() => tester.runAsync(() async {
          await db.close();
          await deleteTree(dir);
        }));

    Future<void> settle() async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
      await tester.pumpAndSettle();
    }

    final player = FakePlayer();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: AudioPanel(noteId: id, audio: audio, player: player, canMakeReading: Future.value(false)))));
    // (the transcript is a file of its own, read in its own time; a spinner that turns until then never settles)
    for (var i = 0; i < 100 && find.byKey(ValueKey('transcript-toggle-${rec.id}')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('second line'), findsNothing);
    await tester.tap(find.byKey(ValueKey('transcript-toggle-${rec.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('second line'));
    await settle();
    expect(player.played.single, endsWith('${rec.id}.wav'));
    expect(player.position, const Duration(seconds: 20));

    Color lit(int ms) => ((tester.widget<Container>(find.byKey(ValueKey('line-${rec.id}-$ms'))).decoration! as BoxDecoration).border! as BorderDirectional).start.color;
    final primary = Theme.of(tester.element(find.text('second line'))).colorScheme.primary;
    expect(lit(20000), primary);
    expect(lit(0), isNot(primary));
    player.position = const Duration(seconds: 1);
    player.notifyListeners();
    await tester.pump();
    expect(lit(0), primary);

    await tester.tap(find.byKey(ValueKey('line-menu-${rec.id}-20000')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Correct'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('transcript-line-field')), 'what was really said');
    await tester.tap(find.byKey(const ValueKey('transcript-line-ok')));
    // (each step on the way takes a round of its own here: the row, the file read and written, then the list anew, so it is waited for and not counted)
    for (var i = 0; i < 60 && find.text('Corrected').evaluate().isEmpty; i++) {
      await settle();
    }
    expect(find.text('what was really said'), findsOneWidget);
    expect(find.text('Corrected'), findsOneWidget);
    final kept = (await tester.runAsync(() => audio.transcriptOf(id, rec.id)))!;
    expect(kept.corrections.single.text, 'what was really said');
    expect(tester.getSize(find.byKey(ValueKey('line-${rec.id}-0'))).height, greaterThanOrEqualTo(44));
  });
}
