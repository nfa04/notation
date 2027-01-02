import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/audio/wav.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notation_content/data/note_file.dart' show sameNoteContent;
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/export/library_backup.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notes/models/recording_transcript.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../cloudsync/memory_cloud_folder.dart';
import '../devicesync/harness.dart';
import '../support/quick_seal.dart';
import '../support/temp_dir.dart';

const _secret = 'the lecturer whispered xylophone';

class _Vault implements PassphraseVault {
  final Map<String, String> kept = {};
  @override
  Future<String?> read(String id) async => kept[id];
  @override
  Future<void> write(String id, String s) async => kept[id] = s;
  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class _Auth implements DeviceAuth {
  @override
  Future<bool> available() async => true;
  @override
  Future<bool> authenticate(String reason) async => true;
}

class _Lib {
  final Directory dir;
  final Database db;
  final NoteRepository repo;
  final NoteFileService files;
  final AudioRepository audio;
  _Lib(this.dir, this.db, this.repo, this.files, this.audio);

  static Future<_Lib> make(String name, Directory root) async {
    final dir = await Directory('${root.path}/$name').create(recursive: true);
    final db = await AppDatabase.open(path: '${dir.path}/n.db');
    final repo = NoteRepository(db);
    final files = NoteFileService(repo, supportDirectory: () async => dir);
    final audio = AudioRepository(db, root: () async => Directory('${dir.path}/audio'));
    files.audio = audio;
    return _Lib(dir, db, repo, files, audio);
  }
}

final _wav = wavFromMuLaw(Uint8List.fromList(List.generate(8000, (i) => 0x80 + i % 40)), 8000);

RecordingTranscript _whole({int madeAt = 1000, String text = _secret}) =>
    RecordingTranscript(language: 'en', model: 'm', madeAt: madeAt, complete: true, doneMs: 1000, segments: [HeardSegment(0, 500, text), const HeardSegment(500, 1000, 'and more')]);

Future<void> _keep(AudioRepository audio, String note, String sound, RecordingTranscript t) => audio.updateTranscript(note, sound, (_) => t);

Future<List<String>> _lines(AudioRepository audio, String note, String sound) async => [for (final l in (await audio.transcriptOf(note, sound))?.lines() ?? const <TranscriptLine>[]) l.text];

void main() {
  setUpAll(AppDatabase.initFfi);

  group('note files and backups', () {
    late Directory root;
    late _Lib a, b;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('transcript_travel');
      a = await _Lib.make('a', root);
      b = await _Lib.make('b', root);
    });
    tearDown(() async {
      await a.db.close();
      await b.db.close();
      await deleteTree(root);
    });

    Future<(String, String)> recorded(RecordingTranscript? t) async {
      final id = await a.repo.createNote(title: 'Lecture');
      final rec = await a.audio.add(id, _wav, title: 'L');
      if (t != null) await _keep(a.audio, id, rec.id, t);
      return (id, rec.id);
    }

    test('a note file carries the transcript beside the recording', () async {
      final (id, rec) = await recorded(_whole());
      final bytes = (await a.files.exportBytes(id))!;
      final zip = ZipDecoder().decodeBytes(bytes);
      expect(zip.find('media/audio/$rec.transcript.json'), isNotNull);
      final manifest = jsonDecode(utf8.decode(zip.find('manifest.json')!.content)) as Map;
      expect((manifest['audio'] as List).single['transcript'], 'media/audio/$rec.transcript.json');

      final got = await b.files.importBytes(bytes);
      expect(got.warnings, isEmpty);
      expect((await b.audio.transcriptOf(got.noteId, rec))!.encode(), (await a.audio.transcriptOf(id, rec))!.encode());
    });

    test('a file without one, as older versions write it, opens; with and without are the same note', () async {
      final (id, rec) = await recorded(null);
      final plain = (await a.files.exportBytes(id))!;
      expect(ZipDecoder().decodeBytes(plain).find('media/audio/$rec.transcript.json'), isNull);
      final got = await b.files.importBytes(plain);
      expect(got.warnings, isEmpty);
      expect(await b.audio.transcriptOf(got.noteId, rec), isNull);
      await _keep(a.audio, id, rec, _whole());
      expect(sameNoteContent(plain, (await a.files.exportBytes(id))!), isTrue);
    });

    test('opening a file again keeps what was corrected here since', () async {
      final (id, rec) = await recorded(_whole());
      final old = (await a.files.exportBytes(id))!;
      await a.audio.correctLine(id, rec, (await a.audio.transcriptOf(id, rec))!.lines()[0], 'corrected here');
      await a.files.restoreInto(id, old);
      expect(await _lines(a.audio, id, rec), ['corrected here', 'and more']);
    });

    test('a library backup brings it back', () async {
      final (id, rec) = await recorded(_whole());
      await a.audio.correctLine(id, rec, (await a.audio.transcriptOf(id, rec))!.lines()[1], 'fixed');
      final backup = LibraryBackup(a.repo, a.files)..sealKdf = quickSealKdf;
      final summary = await backup.write('${root.path}/out/all.notationbackup');
      await (LibraryBackup(b.repo, b.files)..sealKdf = quickSealKdf).restore(summary.path);
      expect(await _lines(b.audio, id, rec), [_secret, 'fixed']);
    });

    test('a locked note keeps no transcript in the open, and gets it back when opened', () async {
      final (id, rec) = await recorded(_whole());
      final locks = NoteLockService(a.repo, a.files, deviceAuth: _Auth(), vault: _Vault(), iterations: 1000, onSealed: (id) => a.audio.removeAllFor(id, wipe: true));
      await locks.lockEncrypted(id, 'open sesame');
      expect(await a.audio.transcriptOf(id, rec), isNull);
      expect(await a.files.exportBytes(id), isNull);
      await for (final f in a.dir.list(recursive: true)) {
        if (f is File) expect(latin1.decode(await f.readAsBytes(), allowInvalid: true).contains(_secret), isFalse, reason: f.path);
      }
      final summary = await (LibraryBackup(a.repo, a.files)..sealKdf = quickSealKdf).write('${root.path}/out/locked.notationbackup');
      for (final f in ZipDecoder().decodeBytes(await File(summary.path).readAsBytes())) {
        expect(latin1.decode(f.content, allowInvalid: true).contains(_secret), isFalse, reason: f.name);
      }

      expect(await locks.unlock(id, 'open sesame'), isTrue);
      expect(await _lines(a.audio, id, rec), [_secret, 'and more']);
      await locks.seal(id);
      expect(await a.audio.transcriptOf(id, rec), isNull);
    });
  });

  group('between devices', () {
    late Directory root;
    late SyncSecret secret;
    late String room;
    late Device a, b;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('transcript_sync');
      secret = SyncSecret.create(Random(7));
      room = (await secret.roomKeys()).room;
      a = (await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa')).withAudio();
      b = (await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa')).withAudio();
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

    Future<void> meet() async {
      final (c1, c2) = await pipe();
      final r = await Future.wait([a.session(c1, secret, room).run(), b.session(c2, secret, room).run()]);
      expect(r[0].ok && r[1].ok, isTrue, reason: '${r[0].problem} ${r[1].problem}');
    }

    Future<void> story(Future<void> Function() sync) async {
      final n = await a.note('Lecture', 'text');
      await sync();
      final rec = await a.audio!.add(n, _wav, title: 'Monday');
      await _keep(a.audio!, n, rec.id, _whole());
      await sync();
      expect(await _lines(b.audio!, n, rec.id), [_secret, 'and more'], reason: 'with a new recording');

      // corrected on the tablet: only the transcript changed
      await b.audio!.correctLine(n, rec.id, (await b.audio!.transcriptOf(n, rec.id))!.lines()[1], 'from the tablet');
      await sync();
      expect(await _lines(a.audio!, n, rec.id), [_secret, 'from the tablet']);

      // heard again on the laptop: the correction stays on both
      await a.audio!.updateTranscript(n, rec.id, (t) => RecordingTranscript.merge(t!, _whole(madeAt: 2000, text: 'heard again')));
      await sync();
      for (final d in [a, b]) {
        expect(await _lines(d.audio!, n, rec.id), ['heard again', 'from the tablet'], reason: d.name);
      }
      expect((await a.library.manifest()).transcripts, (await b.library.manifest()).transcripts);
      expect((await a.library.manifest()).audio, (await b.library.manifest()).audio);
    }

    test('two devices that meet', () async {
      await story(() async {
        await meet();
        await meet();
      });
    });

    for (final encrypted in [true, false]) {
      test('through a cloud folder (${encrypted ? 'sealed' : 'plain'})', () async {
        final cloud = MemoryCloudFolder();
        Future<void> run(Device d) async {
          final r = await FolderSync(folder: cloud, library: d.library, book: d.book, settings: d.settings, deviceId: d.identity.id, deviceName: d.name, key: secret.cloudKey, encrypted: encrypted).run();
          expect(r.problems, isEmpty);
        }

        await story(() async {
          await run(a);
          await run(b);
          await run(a);
          await run(b);
        });
      });
    }

    test('a locked note says nothing of its transcripts', () async {
      final n = await a.note('Secret', 'x');
      final rec = await a.audio!.add(n, _wav);
      await _keep(a.audio!, n, rec.id, _whole());
      expect((await a.library.manifest()).transcripts, hasLength(1));
      await a.db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [n]);
      expect((await a.library.manifest()).transcripts, isNull);
      expect(await a.library.audio.meta(n), isNull);
    });
  });
}
