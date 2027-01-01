import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/server_path.dart';
import 'package:notes/collab/collab_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/collab_ui.dart';

Future<String?> Function(String) settings(Map<String, String> m) => (k) async => m[k];

Map<String, String> published({String mode = 'plain@notation-server/Notation Sync#shared', String? file = 'Biology/Cell.notation'}) => {
      'cloud_published_mode': mode,
      'cloud_published': jsonEncode({if (file != null) 'n:a': {'v': 1, 'f': file, 'h': 'x'}}),
    };

Future<String?> path(Map<String, String> m, {String? provider = 'notation-server', bool encrypted = false, bool rooms = true, String id = 'a'}) =>
    serverPathOfNote(id, providerId: provider, liveRooms: provider == notationServerProviderId, encrypted: encrypted, folder: 'Notation Sync', roomsPossible: rooms, get: settings(m));

void main() {
  setUpAll(AppDatabase.initFfi);

  group('serverPathOfNote', () {
    test('the store path is the folder and file for readable sync, and blind/<id> for sealed sync', () async {
      expect(await path(published()), 'Notation Sync/Biology/Cell.notation');
      expect(await path({}, encrypted: true, id: 'note-42'), 'blind/note-42');
    });
    test('null when it cannot be', () async {
      expect(await path(published(file: null)), isNull); // not uploaded yet
      expect(await path(published(), id: 'b'), isNull); // another note
      expect(await path({}), isNull); // never synced
      expect(await path(published(), provider: 'nextcloud'), isNull);
      expect(await path(published(), provider: null), isNull); // sync off
      expect(await path(published(), rooms: false), isNull); // server without rooms
      expect(await path(published(), encrypted: true, rooms: false), isNull);
      expect(await path(published(mode: 'plain@notation-server/Other#shared')), isNull); // published to another folder
      expect(await path(published(mode: 'enc@notation-server/Notation Sync#shared')), isNull);
    });
  });

  group('the live panel', () {
    late NoteRepository repo;
    late CollabService service;
    setUp(() async {
      final db = await AppDatabase.open(path: ':memory:');
      addTearDown(db.close);
      repo = NoteRepository(db);
      service = CollabService(repo, builtInServer: '');
      addTearDown(service.dispose);
    });

    Future<void> open(WidgetTester t) async {
      await t.pumpWidget(MaterialApp(home: Scaffold(body: LivePanel(service: service, noteId: 'n1', onStart: () async {}))));
      await t.pump();
      await t.pump();
    }

    testWidgets('no button without a link, or when the server cannot be used', (t) async {
      await open(t);
      expect(find.byKey(const ValueKey('live-server-room')), findsNothing);
      service.serverRoom = ServerRoomLink(offered: () => false, pathOf: (_) async => 'x/a', join: (_, _) => throw StateError('no'));
      await open(t);
      expect(find.byKey(const ValueKey('live-server-room')), findsNothing);
    });

    testWidgets('a note that is not up yet says it syncs first, and cannot be pressed', (t) async {
      service.serverRoom = ServerRoomLink(offered: () => true, pathOf: (_) async => null, join: (_, _) => throw StateError('no'));
      await open(t);
      final b = find.byKey(const ValueKey('live-server-room'));
      expect(b, findsOneWidget);
      expect(t.widget<OutlinedButton>(b).onPressed, isNull);
      expect(find.textContaining('uploaded with the next sync'), findsOneWidget);
    });

    testWidgets('the button joins with the real path of the note', (t) async {
      final calls = <(String, String)>[];
      service.serverRoom = ServerRoomLink(
        offered: () => true,
        pathOf: (id) async => 'Notation Sync/Biology/Cell.notation',
        join: (p, id) async {
          calls.add((p, id));
          throw StateError('stop here');
        },
      );
      await t.binding.setSurfaceSize(const Size(800, 1400));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await open(t);
      await t.tap(find.byKey(const ValueKey('live-server-room')));
      await t.pump();
      await t.pump();
      expect(calls, [('Notation Sync/Biology/Cell.notation', 'n1')]);
      expect(find.byKey(const ValueKey('live-problem')), findsOneWidget);
    });
  });
}
