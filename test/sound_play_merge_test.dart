import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/features/feature.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/speech/speech_to_text.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';
import 'audio_ui_test.dart' show FakeVoice;

void main() {
  setUpAll(AppDatabase.initFfi);

  late Database db;
  late Directory dir;
  late NoteRepository notes;
  late AudioRepository audio;
  late SpeechToText speech;
  late String id;

  Future<void> open(WidgetTester tester, {String? layout}) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      dir = await Directory.systemTemp.createTemp('sound_play_');
      audio = AudioRepository(db, root: () async => dir);
      notes = NoteRepository(db);
      speech = SpeechToText(settings: SettingsRepository(db), modelsRoot: () async => dir, download: (url, path, progress) async {});
      id = await notes.createNote(title: 'Merge');
      if (layout != null) await notes.settings.set('toolbar_layout', layout);
    });
    addTearDown(() => tester.runAsync(() async {
          await db.close();
          await deleteTree(dir);
        }));
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: notes, audio: audio, speech: speech, readAloud: FakeVoice())));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
  }

  testWidgets('one Sound button offers the four modes, and the old separate buttons are gone', (tester) async {
    await open(tester);
    for (final old in ['audio-button', 'lecture-button', 'dictate', 'read-aloud']) {
      expect(find.byKey(ValueKey(old)), findsNothing, reason: old);
    }
    expect(find.byKey(const ValueKey('sound-button')), findsOneWidget);
    expect(tester.getSize(find.byKey(const ValueKey('sound-button'))).height, greaterThanOrEqualTo(44));
    await tester.tap(find.byKey(const ValueKey('sound-button')));
    await tester.pumpAndSettle();
    for (final mode in ['record', 'dictate', 'read', 'sounds']) {
      expect(find.byKey(ValueKey('sound-mode-$mode')), findsOneWidget, reason: mode);
    }
  });

  testWidgets('one Play pages button offers slides, animation and the onion skin', (tester) async {
    await open(tester);
    for (final old in ['present-note', 'flipbook-note', 'onion-skin']) {
      expect(find.byKey(ValueKey(old)), findsNothing, reason: old);
    }
    expect(find.byKey(const ValueKey('play-pages-button')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('play-pages-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('play-mode-slides')), findsOneWidget);
    expect(find.byKey(const ValueKey('play-mode-animation')), findsOneWidget);
    expect(find.byKey(const ValueKey('onion-next')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('play-mode-animation')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('flipbook-play')), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('a saved toolbar layout from before the merge shows each of the two buttons once', (tester) async {
    await open(tester, layout: '{"top":["tools","note","mode","insert","page","history","files","more"],"bottom":[],"hidden":[]}');
    expect(find.byKey(const ValueKey('sound-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('play-pages-button')), findsOneWidget);
  });

  test('the old tool ids of dictation, reading aloud and the flipbook load as the merged tools', () {
    expect(Feature.byId('dictate'), Feature.audio);
    expect(Feature.byId('readAloud'), Feature.audio);
    expect(Feature.byId('flipbook'), Feature.present);
  });
}
