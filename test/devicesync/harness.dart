import 'dart:io';
import 'dart:typed_data';
import 'dart:math';

import 'package:notes/history/note_history.dart';
import 'package:notation_content/collab/transport.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/devicesync/device_sync_service.dart';
import 'package:notes/devicesync/sync_accounts.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/devicesync/sync_library.dart';
import 'package:notes/devicesync/sync_session.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class TestProfile implements SyncProfile {
  @override
  String id;
  @override
  String name;
  TestProfile(this.id, this.name);

  @override
  Future<void> adopt(String id, String name) async {
    this.id = id;
    this.name = name;
  }
}

/// A library of the version before lecture recordings were synced: its manifest has no `audio` (it may keep the sound all the same, as
/// the note files of that version carried it).
class _BeforeAudioSync extends SyncLibrary {
  _BeforeAudioSync(super.db, super.notes, super.files, super.settings, {super.busy});

  @override
  Future<SyncManifest> manifest() async {
    final m = await super.manifest();
    return SyncManifest(m.folders, m.notes, m.settings, m.tombs,
        lockedNotes: m.lockedNotes, graphs: m.graphs, cards: m.cards, cardPictures: m.cardPictures, mastery: m.mastery, incremental: m.incremental, watermark: m.watermark);
  }
}

/// One device with its own database, files, device list and keys.
class Device {
  final String name;
  late final Database db;
  late final NoteRepository repo;
  late final SettingsRepository settings;
  late final NoteFileService files;
  late SyncLibrary library;
  late final DeviceIdentity identity;
  final Map<String, String> store = {};
  late final DeviceBook book = DeviceBook((k) async => store[k], (k, v) async => store[k] = v);
  final Directory dir;
  Set<String> busy = {};

  /// Only a device that was given this syncs the histories of its notes.
  NoteHistory? history;

  Device withHistory() {
    final kept = history = NoteHistory(db, repo, supportDirectory: () async => Directory('${dir.path}/history'));
    // (as the app wires it, see main.dart)
    library
      ..beforeContent = (id) async {
        if ((await kept.list(id)).isNotEmpty) await kept.snapshot(id);
      }
      ..afterContent = kept.markArrived
      ..onLockChanged = (id, {required locked}) async {
        if (locked) await kept.forgetNote(id);
      };
    return this;
  }
  late final TestProfile profile;

  /// The sounds kept with notes; only a device that was given them ([withAudio]) syncs lecture recordings.
  AudioRepository? audio;

  Device withAudio() {
    audio = AudioRepository(db, root: () async => Directory('${dir.path}/audio'));
    files.audio = audio;
    return this;
  }

  Device._(this.name, this.dir);

  static Future<Device> create(String name, Directory root, {String profileId = '0000000000000000', bool hideAudioSync = false}) async {
    final d = Device._(name, await Directory('${root.path}/$name').create());
    d.db = await AppDatabase.open(path: '${d.dir.path}/n.db');
    d.repo = NoteRepository(d.db);
    d.settings = SettingsRepository(d.db);
    d.files = NoteFileService(d.repo, supportDirectory: () async => d.dir);
    d.library = hideAudioSync ? _BeforeAudioSync(d.db, d.repo, d.files, d.settings, busy: () => d.busy) : SyncLibrary(d.db, d.repo, d.files, d.settings, busy: () => d.busy);
    d.library.otherDevices = () => {for (final x in d.book.active) if (x.id != d.identity.id) x.id};
    d.identity = await DeviceIdentity.create(random: Random(name.hashCode));
    d.profile = TestProfile(profileId, name);
    return d;
  }

  Future<String> note(String title, String text) async {
    final id = await repo.createNote(title: title);
    final n = (await repo.loadNote(id))!;
    n.documentText = text;
    await repo.saveNote(n);
    return id;
  }

  Future<void> edit(String id, String text) async {
    final n = (await repo.loadNote(id))!;
    n.documentText = text;
    await repo.saveNote(n);
  }

  Future<String> text(String id) async => (await repo.loadNote(id))!.documentText;

  SyncSession session(PeerChannel channel, SyncSecret secret, String room, {PairingOffer? offer, PairingJoin? join, Duration step = const Duration(seconds: 60), String? liveNote, Future<Uint8List?> Function(String, String)? liveSecretFor, SyncedAccounts? accounts, bool visiting = false, bool Function(String peerId)? isVisitor, bool lazyNotes = false, bool splitFiles = true, Future<bool> Function(int count, String from)? confirmBulkDelete, Uint8List? Function(String peerId)? rotationFor, Future<void> Function(String peerId)? rotationDelivered, Future<void> Function(Uint8List secret, String peerId)? onRotation}) => SyncSession(
        channel: channel,
        secret: secret,
        roomName: room,
        identity: identity,
        deviceName: name,
        book: book,
        profile: profile,
        library: library,
        offer: offer,
        join: join,
        step: step,
        liveNote: liveNote,
        liveSecretFor: liveSecretFor,
        accounts: accounts,
        visiting: visiting,
        isVisitor: isVisitor,
        lazyNotes: lazyNotes,
        splitFiles: splitFiles,
        history: history,
        confirmBulkDelete: confirmBulkDelete,
        rotationFor: rotationFor,
        rotationDelivered: rotationDelivered,
        onRotation: onRotation,
      );
}

Future<(PeerChannel, PeerChannel)> pipe() async {
  final hub = LoopbackHub();
  final host = hub.host;
  final incoming = host.incoming.first;
  final a = await hub.guest.connect();
  return (a, await incoming);
}


/// A link whose two ends can be told to see another connection than they are on (what a device in the middle causes).
class BoundChannel implements PeerChannel {
  final PeerChannel inner;
  final String seen;
  BoundChannel(this.inner, this.seen);

  @override
  Future<String> binding() async => seen;

  @override
  Stream<Uint8List> get messages => inner.messages;

  @override
  Future<void> send(Uint8List message) => inner.send(message);

  @override
  Future<void> get closed => inner.closed;

  @override
  Future<void> close() => inner.close();
}

/// A link that is cut after [after] messages were sent over it (the network drops).
class CuttingChannel implements PeerChannel {
  final PeerChannel inner;
  int after;
  CuttingChannel(this.inner, this.after);

  @override
  Future<String> binding() => inner.binding();

  @override
  Stream<Uint8List> get messages => inner.messages;

  @override
  Future<void> send(Uint8List message) async {
    if (after-- <= 0) {
      await inner.close();
      throw StateError('the link is closed');
    }
    return inner.send(message);
  }

  @override
  Future<void> get closed => inner.closed;

  @override
  Future<void> close() => inner.close();
}
