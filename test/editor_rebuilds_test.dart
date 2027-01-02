import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/audio/sound_player.dart';
import 'package:notes/audio/wav.dart';
import 'package:notes/collab/collab_service.dart';
import 'package:notation_content/collab/transport.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/painters/canvas_painters.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/spelling/hunspell.dart';
import 'package:notes/spelling/spell_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'ink_prefetch_test.dart' show FakeReader, word;
import 'spelling/hunspell_test.dart' show english, englishWords;
import 'support/temp_dir.dart';

/// How often the editor's own State is built on the hot paths of the controllers that were taken out of it (text boxes, layers,
/// audio, the live session): typing, dragging an opacity slider, a playing sound's position, somebody else's page coming and going.
void main() {
  setUpAll(AppDatabase.initFfi);

  var editorBuilds = 0;
  void count() {
    editorBuilds = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element is StatefulElement && element.state.runtimeType.toString() == '_FixedPageNoteEditorState') editorBuilds++;
    };
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
  }

  Future<void> idle(WidgetTester tester) async {
    debugOnRebuildDirtyWidget = null;
    await tester.pump(const Duration(seconds: 3));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
  }

  Future<void> clicks(WidgetTester tester, Offset at, int n) async {
    for (var i = 0; i < n; i++) {
      final g = await tester.startGesture(at, kind: PointerDeviceKind.mouse, buttons: kPrimaryMouseButton);
      await g.up();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump(const Duration(milliseconds: 80));
    }
  }

  testWidgets('text box: 30 keystrokes', (tester) async {
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await settle(tester);
    final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await clicks(tester, origin + const Offset(300, 300), 3);
    await tester.pumpAndSettle();
    expect(find.text('Type text...'), findsOneWidget);
    count();
    var text = '';
    for (var i = 0; i < 30; i++) {
      text += 'a';
      await tester.enterText(find.descendant(of: find.byKey(const ValueKey('page-0')), matching: find.byType(TextField)), text);
      await tester.pump();
    }
    final typing = editorBuilds;
    await idle(tester);
    // pulling the corner of the box
    final corner = find.byWidgetPredicate((w) => w.key is ValueKey && RegExp(r'^resize-box-[^-]+$').hasMatch((w.key as ValueKey).value.toString()));
    expect(corner, findsOneWidget);
    final box = find.descendant(of: find.byKey(const ValueKey('page-0')), matching: find.byType(TextField));
    final sizeBefore = tester.getSize(find.ancestor(of: box, matching: find.byType(Container)).first);
    count();
    final g = await tester.startGesture(tester.getCenter(corner));
    for (var i = 0; i < 30; i++) {
      await g.moveBy(const Offset(2, 3));
      await tester.pump();
    }
    await g.up();
    await tester.pump();
    final resizing = editorBuilds;
    await idle(tester);
    final sizeAfter = tester.getSize(find.ancestor(of: box, matching: find.byType(Container)).first);
    expect(sizeAfter.width, greaterThan(sizeBefore.width + 40)); // (the box did follow the pull)
    // ignore: avoid_print
    print('TEXTBOX builds: 30 keystrokes $typing, 30 corner moves $resizing');
    expect(typing, 0);
  });

  testWidgets('layers: drag the opacity slider', (tester) async {
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await settle(tester);
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('layers-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('layers-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('layer-opacity')), findsOneWidget);
    count();
    final g = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('layer-opacity'))));
    for (var i = 0; i < 30; i++) {
      await g.moveBy(const Offset(-3, 0));
      await tester.pump();
    }
    await g.up();
    await tester.pump();
    final dragging = editorBuilds;
    await idle(tester);
    // (and the pages do show it: their ink is drawn with the new opacity)
    final painters = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is InkLayerPainter);
    expect(painters, findsWidgets);
    for (final p in painters.evaluate()) {
      expect(((p.widget as CustomPaint).painter as InkLayerPainter).layers!.byId('').opacity, lessThan(0.95));
    }
    expect(find.text('100%'), findsNothing);
    // ignore: avoid_print
    print('LAYERS builds: 30 slider moves $dragging');
  });

  testWidgets('audio: 60 position updates of a playing sound', (tester) async {
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Database db;
    late Directory dir;
    late AudioRepository audio;
    late NoteRepository notes;
    late String id;
    final wav = wavFromMuLaw(Uint8List.fromList(List.filled(8000 * 65, 0xFF)), 8000);
    await tester.runAsync(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      dir = await Directory.systemTemp.createTemp('rebuilds_');
      audio = AudioRepository(db, root: () async => dir);
      notes = NoteRepository(db);
      id = await notes.createNote(title: 'Lecture');
      await audio.add(id, wav, title: 'Whole lecture');
    });
    addTearDown(() => tester.runAsync(() async {
          await db.close();
          await deleteTree(dir);
        }));
    final player = _Player();
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: notes, audio: audio, soundPlayer: () => player)));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('sound-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sound-mode-sounds')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await settle(tester);
    final listed = (await tester.runAsync(() => audio.list(id)))!;
    await tester.tap(find.byKey(ValueKey('audio-play-${listed.single.id}')));
    await settle(tester);
    expect(player.playing, isTrue);
    count();
    for (var i = 1; i <= 60; i++) {
      player.move(Duration(milliseconds: 500 * i));
      await tester.pump(const Duration(milliseconds: 16));
    }
    final ticks = editorBuilds;
    await idle(tester);
    // ignore: avoid_print
    print('AUDIO builds: 60 position updates $ticks');
    expect(ticks, 0);
  });

  testWidgets('handwriting reader: eight lines read one after the other, each underlined', (tester) async {
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    late SpellService spell;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      for (final t in ['ink_text', 'ink_reads', 'notes']) {
        await db.delete(t);
      }
      repo = NoteRepository(db);
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      for (var i = 0; i < 8; i++) {
        note.strokes[0] = [...?note.strokes[0], ...word('w$i', 100, 120.0 + i * 90)];
      }
      await repo.saveNote(note);
      spell = SpellService((k) async => null, (k, v) async {}, languages: const []);
      spell.checker.dictionaries = [await HunspellDictionary.parse(utf8.encode(english), utf8.encode(englishWords))];
    });
    final text = FakeReader((s) => 'the hapy dog', delay: const Duration(milliseconds: 60));
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: UniqueKey(), noteId: id, repository: repo, handwriting: text, spell: spell, inkIdle: const Duration(milliseconds: 40))));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    count();
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    final reading = editorBuilds;
    debugOnRebuildDirtyWidget = null;
    // ignore: avoid_print
    print('INK builds: reading 8 lines ${text.calls.length} reads, ${find.byKey(const ValueKey('ink-spell-hapy')).evaluate().length} underlines: $reading');
    expect(reading, 0);
    expect(find.byKey(const ValueKey('ink-spell-hapy')), findsWidgets, reason: 'the underlines show');
    await closeEditor(tester);
  });

  testWidgets('live session: a guest comes onto pages and goes again 12 times', (tester) async {
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    tester.view.physicalSize = const Size(1800, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo, guestRepo;
    late CollabService service, guestService;
    late String id;
    final hub = LoopbackHub();
    late Directory dir;
    await tester.runAsync(() async {
      dir = Directory.systemTemp.createTempSync('rebuilds_live_');
      repo = NoteRepository(await AppDatabase.open(path: '${dir.path}/a.db'));
      guestRepo = NoteRepository(await AppDatabase.open(path: '${dir.path}/b.db'));
      service = CollabService(repo, builtInServer: '', hostTransport: (_) async => hub.host, joinTransport: (_) => hub.guest, supportDirectory: () async => Directory('${dir.path}/a')..createSync());
      guestService = CollabService(guestRepo, builtInServer: '', hostTransport: (_) async => hub.host, joinTransport: (_) => hub.guest, supportDirectory: () async => Directory('${dir.path}/b')..createSync());
      await service.load();
      await guestService.load();
      await service.setName('Anna');
      await guestService.setName('Ben');
      id = await repo.createNote(title: 'Shared');
    });
    addTearDown(() => deleteTreeSync(dir));
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, collab: service)));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('share-button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('live-button')));
    await tester.tap(find.byKey(const ValueKey('live-button')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('live-server')), 'ws://localhost:8787');
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('live-start')));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    final invite = service.inviteFor(id)!;
    late JoinAttempt attempt;
    await tester.runAsync(() async {
      attempt = guestService.join(invite);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Let in'));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    count();
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() async {
        attempt.session!.announcePage(i.isEven ? 0 : 3);
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      await tester.pump();
      // (what shows it is built, though not the editor)
      expect(find.byKey(const ValueKey('presence-frame')), i.isEven ? findsOneWidget : findsNothing);
    }
    final presence = editorBuilds;
    await idle(tester);
    // ignore: avoid_print
    print('LIVE builds: 12 page announcements $presence');
    expect(presence, 0);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
  });
}

class _Player extends ChangeNotifier implements SoundPlayer {
  @override
  String? path;
  @override
  bool playing = false, paused = false;
  @override
  Duration position = Duration.zero, length = Duration.zero;
  @override
  bool canSeek = true;

  void move(Duration to) {
    position = to;
    notifyListeners();
  }

  @override
  Future<void> play(String path, {Duration from = Duration.zero, Duration? length}) async {
    this.path = path;
    playing = true;
    paused = false;
    position = from;
    this.length = length ?? Duration.zero;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    playing = false;
    paused = true;
    notifyListeners();
  }

  @override
  Future<void> resume() async {
    playing = true;
    paused = false;
    notifyListeners();
  }

  @override
  Future<void> seek(Duration to) async {
    position = to;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    path = null;
    playing = paused = false;
    notifyListeners();
  }
}
