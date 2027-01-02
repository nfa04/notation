// Cross-version check of the sync through a cloud folder: this file is the NEW side (steps a and c); the OLD side (step b) is the same
// idea in a checkout of the last release. Runs only when CROSS_VERSION_DIR is set (CI skips it); XV_STEP is `a` or `c`, XV_PLAIN=1
// uses plain (unsealed) files.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';

import '../devicesync/harness.dart';
import 'directory_cloud_folder.dart';

void main() {
  final base = Platform.environment['CROSS_VERSION_DIR'];
  final step = Platform.environment['XV_STEP'] ?? 'a';
  final plain = Platform.environment['XV_PLAIN'] == '1';
  setUpAll(AppDatabase.initFfi);

  test('cross version, new side, step $step', () async {
    final xv = Directory('$base/${plain ? 'plain' : 'sealed'}')..createSync(recursive: true);
    final mine = Directory('${xv.path}/new')..createSync(recursive: true);
    final folder = DirectoryCloudFolder(Directory('${xv.path}/cloud'));
    final d = await Device.create('Laptop', mine, profileId: 'aaaaaaaaaaaaaaaa');
    final secretFile = File('${xv.path}/secret.hex');
    late SyncSecret secret;
    if (step == 'a') {
      secret = SyncSecret.create();
      secretFile.writeAsStringSync(base64.encode(secret.bytes));
    } else {
      secret = SyncSecret(base64.decode(secretFile.readAsStringSync()));
      expect(File('${xv.path}/new_id.txt').readAsStringSync(), d.identity.id, reason: 'the same identity in both steps');
    }
    await d.book.add(PairedDevice(id: d.identity.id, name: d.name, publicKey: d.identity.publicKey, addedAt: 1));
    final oldIdFile = File('${xv.path}/old_identity.json');
    if (oldIdFile.existsSync()) {
      final j = jsonDecode(oldIdFile.readAsStringSync()) as Map;
      await d.book.add(PairedDevice(id: j['id'] as String, name: 'Old', publicKey: base64.decode(j['key'] as String), addedAt: 1));
    }
    Future<FolderSyncResult> sync() async {
      final r = await FolderSync(
        folder: folder,
        library: d.library,
        book: d.book,
        settings: d.settings,
        deviceId: d.identity.id,
        deviceName: d.name,
        key: secret.cloudKey,
        encrypted: !plain,
      ).run();
      expect(r.problems, isEmpty);
      return r;
    }

    final cards = CardRepository(d.db);
    if (step == 'a') {
      File('${xv.path}/new_id.txt').writeAsStringSync(d.identity.id);
      File('${xv.path}/new_identity.json').writeAsStringSync(jsonEncode({'id': d.identity.id, 'key': base64.encode(d.identity.publicKey)}));
      final f1 = await d.repo.createFolder('Uni');
      final f2 = await d.repo.createFolder('Maths', parentId: f1);
      final plainNote = await d.note('Plain note', 'hello from new');
      final inFolder = await d.repo.createNote(title: 'Linear algebra #uni', folderId: f2);
      await d.edit(inFolder, 'matrices and #tags');
      final trashed = await d.note('Trashed', 'gone');
      await d.repo.deleteNote(trashed);
      // flashcards with reviews and a picture
      final png = Uint8List.fromList(List.generate(70, (i) => i));
      final pid = sha1.convert(png).toString();
      await d.library.cards.applyPicture(pid, png, 4, 4);
      await cards.addAll(plainNote, [const Flashcard('Q1', 'A1'), const Flashcard('Q2', 'A2')]);
      await cards.addAll('anki:deck', [const Flashcard('Q3', 'A3')]);
      final first = (await cards.all()).first;
      await cards.review(first, Recall.good);
      // courses, a study plan, a mock exam: settings with the new key prefixes
      await d.settings.set('course:c1', jsonEncode({'name': 'Algebra', 'id': 'c1'}));
      await d.settings.set('study_plan:p1', jsonEncode({'id': 'p1', 'title': 'Plan'}));
      await d.settings.set('mock_exam:m1', jsonEncode({'id': 'm1'}));
      await d.settings.set('card_retention', '0.85');
      File('${xv.path}/expect.json').writeAsStringSync(jsonEncode({'plain': plainNote, 'folder': inFolder, 'trashed': trashed}));
      await sync();
      File('${xv.path}/after_a.json').writeAsStringSync(jsonEncode(folder.snapshot()));
    } else {
      final exp = jsonDecode(File('${xv.path}/expect.json').readAsStringSync()) as Map;
      final before = {for (final e in (jsonDecode(File('${xv.path}/after_a.json').readAsStringSync()) as Map).entries) e.key as String: e.value as int};
      final old = {for (final e in (jsonDecode(File('${xv.path}/after_b.json').readAsStringSync()) as Map).entries) e.key as String: e.value as int};
      final myDir = FolderSync.directory(secret.cloudKey, d.identity.id, !plain);
      // nothing of this device's own files changed while the old one ran
      for (final e in before.entries.where((e) => e.key.startsWith('$myDir/'))) {
        expect(old[e.key], e.value, reason: 'old version touched ${e.key}');
      }
      expect(old.keys.where((k) => k.startsWith('$myDir/')).toSet(), before.keys.where((k) => k.startsWith('$myDir/')).toSet());
      await sync();
      final b = jsonDecode(File('${xv.path}/old_made.json').readAsStringSync()) as Map;
      expect(await d.text(b['edited'] as String), 'edited by old');
      expect(await d.text(b['added'] as String), 'added by old');
      expect(await d.text(exp['folder'] as String), 'matrices and #tags');
      final all = await cards.all();
      expect(all.map((c) => c.card.front), unorderedEquals(['Q1', 'Q2', 'Q3']));
      expect(all.where((c) => c.schedule.reps > 0), hasLength(1));
      expect(await d.library.cards.pictureIds(), hasLength(1));
      expect(await d.settings.get('course:c1'), isNotNull);
      expect(await d.settings.get('study_plan:p1'), isNotNull);
      expect(await d.settings.get('mock_exam:m1'), isNotNull);
      // and the folder still has every file of the first run (the card folders too)
      final now = folder.snapshot();
      for (final e in before.entries.where((e) => e.key.startsWith('$myDir/k/') || e.key.startsWith('$myDir/q/'))) {
        expect(now[e.key], e.value, reason: 'card file ${e.key} lost or changed');
      }
      expect(now.keys.where((k) => k.startsWith('$myDir/k/')), isNotEmpty);
      expect(now.keys.where((k) => k.startsWith('$myDir/q/')), isNotEmpty);
      // the old device's notes: the note the old device edited on this device
      expect(await d.text(exp['plain'] as String), 'edited by old');
    }
    await d.db.close();
  }, skip: base == null ? 'set CROSS_VERSION_DIR to run' : false, timeout: const Timeout(Duration(minutes: 3)));
}
