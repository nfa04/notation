import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';

import '../devicesync/harness.dart';
import 'directory_cloud_folder.dart';
import '../support/temp_dir.dart';

/// `test/fixtures/cloud_folder_v003/{sealed,plain}`: what the last release (0.0.3) left in a cloud folder (one device, "Tablet", made
/// with synthetic notes: a folder Uni/Maths, three notes, one deleted), with the key of its profile and its public key. The new version
/// must take it in, and must write what 0.0.3 does not know (flashcards) only where 0.0.3 does not look.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  setUp(() async => root = await Directory.systemTemp.createTemp('v003_folder_'));
  tearDown(() async => deleteTree(root));

  void copy(Directory from, Directory to) {
    to.createSync(recursive: true);
    for (final e in from.listSync()) {
      final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (e is Directory) {
        copy(e, Directory('${to.path}/$name'));
      } else if (e is File) {
        e.copySync('${to.path}/$name');
      }
    }
  }

  for (final plain in [false, true]) {
    final mode = plain ? 'plain' : 'sealed';

    Future<(Device, DirectoryCloudFolder, SyncSecret, String)> setUpNew() async {
      final fx = Directory('test/fixtures/cloud_folder_v003/$mode');
      final cloudDir = Directory('${root.path}/cloud');
      copy(Directory('${fx.path}/cloud'), cloudDir);
      final secret = SyncSecret(base64.decode(File('${fx.path}/secret.hex').readAsStringSync()));
      final old = jsonDecode(File('${fx.path}/old_identity.json').readAsStringSync()) as Map;
      final d = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
      await d.book.add(PairedDevice(id: d.identity.id, name: d.name, publicKey: d.identity.publicKey, addedAt: 1));
      await d.book.add(PairedDevice(id: old['id'] as String, name: 'Tablet', publicKey: base64.decode(old['key'] as String), addedAt: 1));
      addTearDown(d.db.close);
      return (d, DirectoryCloudFolder(cloudDir), secret, old['id'] as String);
    }

    FolderSync syncOf(Device d, DirectoryCloudFolder f, SyncSecret s, {FolderLayout layout = FolderLayout.perDevice}) => FolderSync(
          layout: layout,
          folder: f,
          library: d.library,
          book: d.book,
          settings: d.settings,
          deviceId: d.identity.id,
          deviceName: d.name,
          key: s.cloudKey,
          encrypted: !plain,
        );

    test('a $mode folder written by 0.0.3 is taken in by a new device: notes, folders, deletions', () async {
      final (d, folder, secret, _) = await setUpNew();
      final r = await syncOf(d, folder, secret).run();
      expect(r.problems, isEmpty);
      expect(r.devices, 1);
      final notes = await d.repo.listNotes();
      expect({for (final n in notes) n.title}, {'Plain note', 'Linear algebra #uni', 'From old'});
      String idOf(String title) => notes.firstWhere((n) => n.title == title).id;
      expect(await d.text(idOf('Plain note')), 'edited by old');
      expect(await d.text(idOf('Linear algebra #uni')), 'matrices and #tags');
      expect(await d.text(idOf('From old')), 'added by old');
      final folders = {for (final f in await d.repo.listFolders()) f.name: f};
      expect(folders.keys, {'Uni', 'Maths'});
      expect(folders['Maths']!.parentId, folders['Uni']!.id);
      expect(notes.firstWhere((n) => n.title == 'Linear algebra #uni').folderId, folders['Maths']!.id);
      expect(await CardRepository(d.db).all(), isEmpty, reason: '0.0.3 has no flashcards');
    });

    test('a new device with flashcards puts them where 0.0.3 does not look and leaves what 0.0.3 wrote alone', () async {
      final (d, folder, secret, oldId) = await setUpNew();
      await syncOf(d, folder, secret).run();
      final oldDir = FolderSync.directory(secret.cloudKey, oldId, !plain);
      Map<String, int> oldFiles() => {for (final e in folder.snapshot().entries) if (e.key.startsWith('$oldDir/')) e.key: e.value};
      final before = oldFiles();
      expect(before, isNotEmpty);
      await CardRepository(d.db).addAll('some-note', [const Flashcard('Q', 'A')]);
      await d.library.cards.applyPicture('da39a3ee5e6b4b0d3255bfef95601890afd80709', Uint8List(0), 1, 1); // (refused: not its hash)
      await d.settings.set('course:c1', '{"name":"Algebra"}');
      final r = await syncOf(d, folder, secret).run();
      expect(r.problems, isEmpty);
      expect(oldFiles(), before, reason: 'the files of the older device are as it left them');
      final mine = FolderSync.directory(secret.cloudKey, d.identity.id, !plain);
      final names = folder.snapshot().keys.where((k) => k.startsWith('$mine/')).map((k) => k.substring(mine.length + 1).split('/').first).toSet();
      expect(names, containsAll(['k']), reason: 'the decks are in a folder of their own');
      expect(names.difference({'k', 'q', 'n', 'f', 'g', 'b', plain ? 'manifest.json' : 'm'}), isEmpty);
      // the manifest is still of the format 0.0.3 reads (a higher one it refuses), and it gets the cards under keys it ignores
      final manifestName = plain ? 'manifest.json' : null;
      if (manifestName != null) {
        final j = jsonDecode(File('${folder.root.path}/$mine/$manifestName').readAsStringSync()) as Map;
        expect(j['v'], 1);
        expect((j['m'] as Map).keys, containsAll(['folders', 'notes', 'settings', 'tombs', 'cards']));
      }
    });

    test('a $mode folder written by 0.0.3 is taken in by a device of the shared layout, which writes only under .notation-sync and leaves 0.0.3 alone', () async {
      final (d, folder, secret, oldId) = await setUpNew();
      final oldDir = FolderSync.directory(secret.cloudKey, oldId, !plain);
      final before = {for (final e in folder.snapshot().entries) if (e.key.startsWith('$oldDir/')) e.key: e.value};
      final r = await syncOf(d, folder, secret, layout: FolderLayout.shared).run();
      expect(r.problems, isEmpty);
      expect({for (final n in await d.repo.listNotes()) n.title}, {'Plain note', 'Linear algebra #uni', 'From old'});
      final after = folder.snapshot();
      expect({for (final e in after.entries) if (e.key.startsWith('$oldDir/')) e.key: e.value}, before, reason: 'the files of the older device are as it left them');
      final mine = FolderSync.directory(secret.cloudKey, d.identity.id, !plain);
      // (plain files: the notes are at their readable places at the top, nothing else is outside .notation-sync)
      expect(after.keys.where((k) => !k.startsWith('$oldDir/')).every((k) => k.startsWith('.notation-sync/') || (plain && k.endsWith('.notation'))), isTrue);
      expect(after.keys, contains('.notation-sync/$mine/${plain ? 'manifest.json' : 'm'}'));
      expect(after.keys.where((k) => k.startsWith('$mine/')), isEmpty, reason: 'it never had a directory of the old kind, so no stub');
    });
  }
}
