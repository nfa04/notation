import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/collab/compression.dart';
import 'package:notes/collab/secure_box.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/graph/graph_model.dart';

import '../devicesync/harness.dart';
import '../support/temp_dir.dart';
import 'memory_cloud_folder.dart';
import 'recording_cloud_folder.dart';

/// The shared layout (format 3): one file for each item, written over in place, and what is a device's own in `.notation-sync`.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Device a, b;
  late MemoryCloudFolder memory;
  late RecordingCloudFolder cloud;
  late SyncSecret secret;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sharedlayout_');
    secret = SyncSecret.create(Random(7));
    memory = MemoryCloudFolder();
    cloud = RecordingCloudFolder(memory);
    a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa');
    for (final d in [a, b]) {
      for (final other in [a, b]) {
        await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
      }
    }
  });
  tearDown(() async {
    await a.db.close();
    await b.db.close();
    await deleteTree(root);
  });

  FolderSync syncOf(Device d, {bool encrypted = true, FolderLayout layout = FolderLayout.shared}) => FolderSync(
        folder: cloud,
        library: d.library,
        book: d.book,
        settings: d.settings,
        deviceId: d.identity.id,
        deviceName: d.name,
        key: secret.cloudKey,
        encrypted: encrypted,
        layout: layout,
      );

  Future<FolderSyncResult> run(Device d, {bool encrypted = true, FolderLayout layout = FolderLayout.shared}) async {
    final r = await syncOf(d, encrypted: encrypted, layout: layout).run();
    expect(r.problems, isEmpty);
    return r;
  }

  String manifestOf(Device d, {bool encrypted = true}) => '.notation-sync/${FolderSync.directory(secret.cloudKey, d.identity.id, encrypted)}/${encrypted ? 'm' : 'manifest.json'}';
  Iterable<String> filesUnder(String prefix) => memory.files.keys.where((k) => k.startsWith(prefix));
  Future<void> later() => Future<void>.delayed(const Duration(milliseconds: 5)); // (the sync tells "newer" by the millisecond)
  Future<List<String>> texts(Device d) async => [for (final n in await d.repo.listNotes()) await d.text(n.id)]..sort();

  for (final encrypted in [true, false]) {
    final mode = encrypted ? 'sealed' : 'plain';

    test('$mode: an edited note is written over in place: each run writes the note file and the manifest, and removes nothing', () async {
      final id = await a.note('Cells', 'one');
      await run(a, encrypted: encrypted);
      final noteFiles = filesUnder('.notation-sync/n/').toList();
      expect(noteFiles, hasLength(1));
      expect(memory.files.keys.where((k) => !k.startsWith('.notation-sync/')), isEmpty, reason: 'everything is in the sync directory');
      for (final text in ['two', 'three', 'four']) {
        await later();
        await a.edit(id, text);
        cloud.reset();
        await run(a, encrypted: encrypted);
        expect(cloud.written.keys.toSet(), {noteFiles.single, manifestOf(a, encrypted: encrypted)}, reason: 'the note and the manifest');
        expect(cloud.removed, isEmpty);
        expect(filesUnder('.notation-sync/n/').toList(), noteFiles, reason: 'the same name every time');
      }
    });
  }

  test('a note taken in from the shared file is not written again by the device that took it; when that one edits it, the same file is written', () async {
    final id = await a.note('Cells', 'one');
    await run(a);
    final file = filesUnder('.notation-sync/n/').single;
    cloud.reset();
    await run(b);
    expect(await b.text(id), 'one');
    expect(cloud.written.containsKey(file), isFalse, reason: 'it would be the same bytes');
    await run(b);
    await run(a);
    expect(cloud.written.containsKey(file), isFalse);
    await later();
    await b.edit(id, 'two');
    cloud.reset();
    await run(b);
    expect(cloud.written.keys, contains(file));
    expect(filesUnder('.notation-sync/n/'), hasLength(1));
    await run(a);
    expect(await a.text(id), 'two');
  });

  test('two devices that edit the same note while apart lose nothing, and the folder settles', () async {
    final id = await a.note('Cells', 'start');
    await run(a);
    await run(b);
    await later();
    await a.edit(id, 'edit by laptop');
    await b.edit(id, 'edit by tablet');
    for (final d in [a, b, a, b, a, b]) {
      await run(d);
      await later();
    }
    final onA = await texts(a), onB = await texts(b);
    expect(onA, onB);
    expect(onA.join('|'), contains('edit by laptop'));
    expect(onA.join('|'), contains('edit by tablet'));
    for (final d in [a, b]) {
      final r = await run(d);
      expect(r.put, 0, reason: '${d.name}: nothing left to write');
    }
  });

  test('a shared file that no longer is what the manifest says is skipped quietly, and the newer one is taken once its writer says so', () async {
    final id = await a.note('Cells', 'one');
    await run(a);
    final file = filesUnder('.notation-sync/n/').single;
    final good = memory.files[file]!;
    // another device wrote the file over after this manifest was written (here: something else is there)
    memory.files[file] = Uint8List.fromList([...good]..[good.length - 1] ^= 1);
    final sync = syncOf(b);
    final r = await sync.run();
    expect(r.problems, isEmpty);
    expect(await b.repo.listNotes(), isEmpty);
    expect(sync.complete, isFalse, reason: 'like a file that is not up there yet');
    await later();
    await a.edit(id, 'two');
    await run(a);
    await run(b);
    expect(await b.text(id), 'two');
  });

  test('a note that is deleted for good, a graph that is deleted and a deck that is gone take their files out of the folder; the others stay', () async {
    final keep = await a.note('Keep', 'k');
    final gone = await a.note('Gone', 'g');
    final graph = KnowledgeGraph(mode: 'facts', builtAt: DateTime.fromMillisecondsSinceEpoch(1700000000000), nodes: [GraphNode(id: 'f1', kind: GraphNodeKind.fact, label: 'x', cluster: 0, x: 1, y: 2)], edges: const [], clusters: const [GraphCluster(0, 'things', 1)]).encode();
    final graphId = await a.repo.knowledge.saveGraph(name: 'G', mode: 'facts', folderId: null, payload: graph);
    await CardRepository(a.db).addAll('src', [const Flashcard('Q', 'A')]);
    await run(a);
    expect(filesUnder('.notation-sync/n/'), hasLength(2));
    expect(filesUnder('.notation-sync/g/'), hasLength(1));
    expect(filesUnder('.notation-sync/k/'), hasLength(1));
    final noteFiles = filesUnder('.notation-sync/n/').toSet();
    cloud.reset();
    await a.repo.deleteNote(gone);
    await a.repo.knowledge.deleteGraph(graphId);
    await CardRepository(a.db).removeSource('src');
    await later();
    await run(a);
    expect(filesUnder('.notation-sync/n/'), hasLength(1));
    expect(filesUnder('.notation-sync/g/'), isEmpty);
    expect(filesUnder('.notation-sync/k/'), isEmpty);
    expect(cloud.removed.keys.where((k) => k.startsWith('.notation-sync/n/')), hasLength(1));
    expect(noteFiles, containsAll(filesUnder('.notation-sync/n/')));
    await run(b);
    expect((await b.repo.listNotes()).map((n) => n.id), [keep]);
  });

  for (final encrypted in [true, false]) {
    final mode = encrypted ? 'sealed' : 'plain';
    test('$mode: a device that moves to the shared layout removes its old directory and leaves a stub where an older app looks, which says to update', () async {
      final id = await a.note('Cells', 'one');
      final old = FolderSync.directory(secret.cloudKey, a.identity.id, encrypted);
      await run(a, encrypted: encrypted, layout: FolderLayout.perDevice);
      expect(filesUnder('$old/').length, greaterThan(1));
      // an older app on the other device still reads the folder the old way
      expect((await run(b, encrypted: encrypted, layout: FolderLayout.perDevice)).taken, greaterThan(0));
      await later();
      await a.edit(id, 'two');
      await run(a, encrypted: encrypted);
      expect(filesUnder('$old/').toList(), ['$old/${encrypted ? 'm' : 'manifest.json'}'], reason: 'only the stub is left');
      expect(filesUnder('.notation-sync/n/'), hasLength(1));
      final others = FolderSync.directory(secret.cloudKey, b.identity.id, encrypted);
      expect(memory.files.keys.where((k) => !k.startsWith('.notation-sync/') && !k.startsWith('$old/') && !k.startsWith('$others/')), isEmpty);
      if (!encrypted) {
        final stub = jsonDecode(utf8.decode(memory.files['$old/manifest.json']!)) as Map;
        expect(stub, {'v': 3, 'device': a.identity.id, 'name': 'Laptop', 'moved': '.notation-sync'});
      }
      // the other device, not yet updated, says so instead of reading nothing or writing over it
      final r = await syncOf(b, encrypted: encrypted, layout: FolderLayout.perDevice).run();
      expect(r.problems.join(), contains('update the app'));
      // and one that is updated reads the new place, with the same result for the person
      await run(b, encrypted: encrypted);
      expect(await b.text(id), 'two');
      // moved once: another run does not look at the old place again
      cloud.reset();
      await run(a, encrypted: encrypted);
      expect(cloud.removed, isEmpty);
    });
  }

  test('a device in the shared layout still reads a device that has not moved yet (the old directory)', () async {
    final id = await b.note('From tablet', 'old way');
    await run(b, layout: FolderLayout.perDevice);
    await run(a);
    expect(await a.text(id), 'old way');
    expect(filesUnder('.notation-sync/n/'), hasLength(1), reason: 'what it took in from the old kind of files it publishes as its own, in the new');
  });

  test('the layout of a shared folder is unchanged: a directory for each device, a new file for each version, the old one removed', () async {
    final id = await a.note('Cells', 'one');
    await run(a, layout: FolderLayout.perDevice);
    expect(memory.files.keys.where((k) => k.startsWith('.notation-sync')), isEmpty);
    final dir = FolderSync.directory(secret.cloudKey, a.identity.id, true);
    final first = filesUnder('$dir/n/').single;
    await later();
    await a.edit(id, 'two');
    cloud.reset();
    await run(a, layout: FolderLayout.perDevice);
    final second = filesUnder('$dir/n/').single;
    expect(second, isNot(first));
    expect(cloud.removed.keys, contains(first));
    final j = jsonDecode(utf8.decode(await unpackMessage(await openApart(secret.cloudKey, memory.files['$dir/m']!, aad: utf8.encode('notation-cloud-file-v1|$dir/m'))))) as Map;
    expect(j['v'], 1);
    expect(j.containsKey('hashes'), isFalse);
  });

  test('the manifest of the shared layout is format 3, with a hash for every shared file it points to', () async {
    await a.note('Cells', 'one');
    await run(a, encrypted: false);
    final j = jsonDecode(utf8.decode(memory.files[manifestOf(a, encrypted: false)]!)) as Map;
    expect(j['v'], 3);
    final file = (j['notes'] as Map).values.single as String;
    expect(file, startsWith('.notation-sync/n/'));
    expect((j['hashes'] as Map)[file], sha256.convert(memory.files[file]!).toString());
  });
}
