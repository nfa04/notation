import '../util/user_message.dart';
import 'dart:convert';
import 'dart:io' show File;
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart' show DioException;
import 'package:flutter/foundation.dart' show debugPrint;

import 'package:notation_content/collab/compression.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notation_content/util/apart.dart';
import 'package:notation_content/collab/secure_box.dart';
import '../data/settings_repository.dart';
import '../devicesync/device_trust.dart';
import '../core/hlc.dart';
import '../devicesync/sealed_lock.dart';
import '../devicesync/sync_devices.dart';
import '../devicesync/sync_library.dart';
import '../l10n/language.dart';
import 'cloud_folder.dart';
import 'outside_changes.dart';
import 'outside_intake.dart';
import 'readable_paths.dart';
import '../data/card_sync.dart';

// These run on another isolate. They are functions of their own, not closures made in a method: a closure carries what its method
// captured - here the whole sync with the library and the database - and that is copied along with the call.
Future<({Uint8List slim, List<NoteBlob> blobs})?> _splitApart(Uint8List bytes) => runApart(() => splitNoteFile(bytes));
Future<Map<String, Uint8List>> _attachmentsApart(Uint8List bytes, Set<int> lengths) => runApart(() => noteAttachmentsByHash(bytes, lengths));
Future<String> _hashApart(Uint8List bytes) => runApart(() => sha256.convert(bytes).toString());
Future<Uint8List> _joinApart(Uint8List slim, Map<String, Uint8List> parts) => runApart(() => joinNoteFile(slim, parts));

/// Another participant of a folder sync: a device of the profile, or (in a shared folder) a device of someone it is shared with.
class SyncPeer {
  final String id, name;
  const SyncPeer(this.id, this.name);
}

/// What a run of [FolderSync] did.
class FolderSyncResult {
  /// Notes, folders and settings taken in (or deleted) here.
  final int taken;

  /// Notes and images put in the folder.
  final int put;

  /// Devices whose state was read.
  final int devices;

  /// What went wrong for some device or file, in words (the rest was done).
  final List<String> problems;

  const FolderSyncResult(this.taken, this.put, this.devices, this.problems);

  bool get ok => problems.isEmpty;
}

/// What another device published: its directory, its manifest and the files the manifest points to.
typedef _Theirs = ({
  String dir,
  bool sealed,

  /// A manifest of the shared layout (format 3): the files of notes, graphs, decks, evidence and folder pictures are named from the root
  /// of the folder and have a hash each; the big files and card pictures are still named from [dir].
  bool rooted,

  /// The newest kind of lock the device says it reads (see [SealedLock]); 0: it does not say.
  int locks,
  Map<String, String> hashes,
  SyncManifest manifest,
  Map<String, String> notes,
  Map<String, ({String file, String ext})> images,
  Map<String, String> graphs,
  List<PairedDevice> devices,

  /// The files of the decks of flashcards (source -> file) and of the card pictures (id -> file and size).
  Map<String, String> cardDecks,
  Map<String, ({String file, int width, int height})> cardPictures,

  /// The files of the evidence rows (note -> file).
  Map<String, String> masteryFiles,

  /// The files of the study content (group -> file, see LearningSync).
  Map<String, String> learnFiles,

  /// The files of the changes of pages (note -> file, see PageMoveSync).
  Map<String, String> moveFiles,

  /// The lecture recordings: note -> the file of the description (recordings and marks) and the ids of the recordings the device says are up
  /// there (where they are is worked out from the description, see [FolderSync._recordingName]; the manifest says nothing a reader trusts).
  Map<String, ({String file, Set<String> recordings})> audioFiles,

  /// The big files kept apart from a note file: note -> name in the note file -> where it is, its hash and its length.
  Map<String, Map<String, ({String file, String hash, int length})>> blobs,
});

/// How a [FolderSync] lays its files out. Which one is chosen for the profile's own cloud sync and which for a shared folder is not a
/// matter of taste: a shared folder must keep the kind of files the other participants' apps write and read.
enum FolderLayout {
  /// Every device has a directory of its own at the top of the folder, and every new version of a note is a new file in it (what a
  /// shared folder does, and what the apps before the shared layout did).
  perDevice,

  /// One file for every note, graph, deck, evidence file and folder picture, named from what it is and not from the version, shared
  /// by all the devices and written over in place (so the service shows "changed" and not a created and a deleted file with every
  /// edit); what is a device's own - its manifest, the big files of notes, the card pictures - sits in a directory of its own in
  /// [FolderSync.syncDir]. A reader takes a shared file only if its bytes are the ones a manifest claims (see [SyncManifest] 'hashes').
  shared,
}

/// Removes `live` and `shareKey` secrets from every share entry inside a serialized `native_shares` setting.
String stripNativeShareSecrets(String json) {
  try {
    final decoded = jsonDecode(json);
    if (decoded is! Map) return json;
    final shares = decoded['shares'];
    if (shares is! List) return json;
    final cleaned = <Object?>[];
    var changed = false;
    for (final entry in shares) {
      if (entry is Map && entry['data'] is Map) {
        final data = Map<Object?, Object?>.from(entry['data'] as Map);
        if (data.containsKey('live') || data.containsKey('shareKey')) {
          data.remove('live');
          data.remove('shareKey');
          changed = true;
          cleaned.add({...entry, 'data': data});
          continue;
        }
      }
      cleaned.add(entry);
    }
    if (!changed) return json;
    return jsonEncode({...decoded, 'shares': cleaned});
  } catch (_) {
    return '';
  }
}

/// Syncing the library through a folder on cloud storage that all the devices of the profile can reach, for when they are not
/// online at the same time.
///
/// Each device only ever writes to a directory of its own and reads those of the others, so two devices never write the same
/// file. In its directory a device keeps its **manifest** (the same lines as in a sync between two devices: a line for every
/// folder, note, setting and deletion), the **note files** (`n/<id>.<version>`, one per note, named by version so that a manifest
/// always points to files that are complete) and the folder pictures. A run first takes in what the others published - with the
/// same plan as a sync over a direct connection, so conflicts are kept twice, deletions travel, newer replaces older - and then
/// publishes what changed here: new files first, the manifest last, old files after that.
///
/// With [encrypted] every file is sealed with a key from the secret of the profile and the names say nothing: the cloud holds
/// files nobody can read. Without it the files are plain: manifests are JSON and notes are note files (named `.uninote`, as older versions look for that) that can be opened
/// anywhere. A run reads either kind, so changing the choice on one device needs no care on the others.
class FolderSync {
  static const _kPublished = 'cloud_published';
  static const _kPublishedMode = 'cloud_published_mode';
  static const _kPublishedHash = 'cloud_published_hash';

  /// Which devices of the folder sync the lecture recordings themselves (their manifest has `audio`): device -> yes/no, as last read.
  static const _kAudioDevices = 'cloud_audio_devices';

  /// How big a piece of a recording is in the folder: a recording is up there as files of this size (the last one is shorter), each
  /// sealed on its own, so that no more than one piece is in memory at a time, up or down.
  static const audioPieceBytes = 4 * 1024 * 1024;

  /// The most pieces one recording may have (2 GB, the most a recording is taken in at, see `AudioSync`).
  static const maxAudioPieces = 2 * 1024 * 1024 * 1024 ~/ audioPieceBytes + 1;
  static const formatVersion = 1;

  /// What a manifest of the [FolderLayout.shared] layout says. An app that does not know it refuses the manifest ("update the app"),
  /// and the one that migrated leaves such a stub where the old manifest was, so that an older app says so instead of finding nothing.
  static const sharedFormatVersion = 3;

  /// The directory at the top of the folder that holds everything of the shared layout.
  static const syncDir = kSyncDir;
  static const _kMigrated = 'cloud_layout_migrated';
  static const _kOutside = 'cloud_outside_scan';
  static const _kSweptBlobs = 'cloud_swept_blobs';

  /// Set on this device when the kind of files was changed (sealed or plain) and what the old kind left in the folder is not taken away
  /// yet: which kind, and what this device had published in it (path -> hash). Kept until the cleanup went through (see [_cleanOldKind]).
  static const _kSwitch = 'cloud_mode_cleanup';

  /// What a manifest says when notes in it are kept without their big files (see [_splitMin]): a device of an older version refuses it
  /// ("update the app") instead of taking in a note without its PDF.
  static const blobFormatVersion = 2;

  /// A note file of this size or more is put in the folder without its PDF, pictures and sounds (sealed folders only: a plain note file
  /// is one that can be opened anywhere, whole). Those are files of their own, named by what is in them, written once, and read by the
  /// other device only when it does not have them: drawing on a PDF of 20 MB writes the strokes again and not the PDF.
  static const _splitMin = 256 * 1024;

  final CloudFolder folder;
  final SyncLibrary library;
  /// The devices of the profile: who is read from, and (sealed) who is told of. A sync of a shared folder has none, and says who takes
  /// part with [peers].
  final DeviceBook? book;

  /// Who takes part besides this device; without it, the devices of [book] that are on.
  final List<SyncPeer>? peers;

  /// What the settings keys that say what was published start with: one sync of a shared folder must not take another's for its own.
  final String keyPrefix;

  /// Only plain files are read (a shared folder has no key of the profile to seal with, so a sealed directory in it is not from a
  /// participant).
  final bool plainOnly;
  final SettingsRepository settings;

  /// The id of this device, its name, and the key files are sealed with (from the secret of the profile).
  final String deviceId;
  final String deviceName;
  final Uint8List key;
  final bool encrypted;

  /// Whether an encrypted sync may read a legacy unencrypted (`manifest.json`) manifest from another device (for one-time migration only).
  final bool allowPlainFallback;

  /// What went wrong for single files in the run (a note that would not upload, one that would not be taken in): the run goes on
  /// with the rest, since one bad file must not keep every other change from travelling.
  final List<String> _problems = [];

  /// Writes what went wrong with one note, with where in the code, to the console (the message the person sees has no place in it): a
  /// service that said no is no bug and is left out.
  void _trace(String what, Object e, StackTrace s) {
    if (e is CloudFolderException || e is DioException) return;
    debugPrint('cloud sync, $what: $e\n$s');
  }

  String _why(Object e) => userMessage(e);

  /// Which folder this is (the service and the name), to tell when the files are to be put somewhere else: nothing that was published
  /// to another place counts as published here.
  final String place;

  /// How many files are read or written at the same time. A sync is many small requests, and each waits for the round trip to the
  /// service: one after the other, a hundred notes take a hundred round trips; four at a time, a quarter of that.
  final int parallel;

  /// Asks whether [count] deletions that the device [from] made may be applied (asked above [bulkDeleteLimit]); null: no question.
  final Future<bool> Function(int count, String from)? confirmBulkDelete;

  FolderSync({
    required this.folder,
    required this.library,
    this.book,
    this.peers,
    this.keyPrefix = '',
    this.plainOnly = false,
    required this.settings,
    required this.deviceId,
    required this.deviceName,
    required this.key,
    required this.encrypted,
    this.allowPlainFallback = false,
    this.place = '',
    this.parallel = 4,
    this.devicesByNewest = true,
    this.confirmBulkDelete,
    this.layout = FolderLayout.perDevice,
    this.orphanGrace = const Duration(hours: 24),
    this.clock = DateTime.now,
  }) : assert(book != null || peers != null, 'who takes part?');

  final FolderLayout layout;
  bool get _shared => layout == FolderLayout.shared;

  /// What this run took in from a shared file and would have written itself: the entry of the published list for the item, so that the
  /// publishing that follows does not write the same bytes again under the same name just because they were read here.
  final Map<String, Map<String, Object?>> _adopted = {};

  /// Whether the device whose newest note is the newest is taken in first (the notes within a device always are).
  final bool devicesByNewest;

  List<SyncPeer> get _others => [
        for (final d in (peers ?? [for (final d in book!.active) SyncPeer(d.id, d.name)]))
          if (d.id != deviceId) d,
      ];

  // ---- names

  String _mac(String what) => Hmac(sha256, key).convert(utf8.encode(what)).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  static String _safe(String s) => s.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  /// The directory of a device.
  String dirOf(String id, {bool? encrypted}) => directory(key, id, encrypted ?? this.encrypted);

  /// The directory of the device [id] for the kind of files and the key of the profile.
  static String directory(Uint8List key, String id, bool encrypted) =>
      encrypted ? 'x${Hmac(sha256, key).convert(utf8.encode('dir:$id')).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join().substring(0, 20)}' : 'd-${_safe(id)}';

  String _manifestName(bool encrypted) => encrypted ? 'm' : 'manifest.json';

  /// Where the device [id] keeps what is its own (its manifest, big files and card pictures) in the kind of files [enc].
  String _dirOfDevice(String id, bool enc) => _shared ? '$syncDir/${dirOf(id, encrypted: enc)}' : dirOf(id, encrypted: enc);

  /// The place of a file the manifest names [ref]: in the shared layout the name is from the root of the folder, otherwise from the
  /// directory of the device that published it. A name from a manifest that is not under [syncDir] is not followed (anyone who reaches
  /// a plain folder can write a manifest).
  ///
  /// In every layout a name that is absolute or has an empty or `.`/`..` part is refused: in a folder shared with others it would lead
  /// out of the share, to any file of the account this device is signed in to. Every name that comes from a manifest goes through here.
  ///
  /// A note of a plain shared folder may also be named from the root (`Biology/Cell structure.notation`: the readable tree, see
  /// [ReadablePaths]; [note] says the ref is one of a note). That is refused when it is absolute, has an empty or `.`/`..` part, does not
  /// end in a note file ending, or would land in the directory of a device or of the recordings.
  String _refPath(_Theirs t, String ref, {bool note = false}) {
    final own = _ownPath(t, ref);
    if (!t.rooted) return own;
    final refused = StateError(tr('A file in the folder is not sealed with the key of this profile; it was not taken.'));
    final parts = ref.split('/');
    if (parts.first == syncDir) {
      // (only the directories of shared files, never one of a device's own: its manifest and big files are not notes)
      if (parts.length < 3 || !const {'n', 'g', 'k', 'm', 'l', 'a', 'f'}.contains(parts[1])) throw refused;
      return ref;
    }
    if (!note || !isNoteFilePath(ref)) throw refused;
    if (parts.first == _recordingDirFor(false) || RegExp(r'^x[0-9a-f]{20}$').hasMatch(parts.first)) throw refused;
    if (parts.length > 1 && [dirOf(deviceId, encrypted: false), for (final d in _others) dirOf(d.id, encrypted: false)].contains(parts.first)) throw refused;
    return ref;
  }

  /// The place of a file that is always in the directory of the device that published it (big files, card pictures), whatever the layout.
  String _ownPath(_Theirs t, String ref) {
    final parts = ref.split('/');
    if (ref.isEmpty || ref.contains('\\') || parts.any((s) => s.isEmpty || s == '.' || s == '..')) {
      throw StateError(tr('A file in the folder is not sealed with the key of this profile; it was not taken.'));
    }
    return '${t.dir}/$ref';
  }

  static Future<String> _hashOf(Uint8List bytes) => bytes.length > 64 * 1024 ? _hashApart(bytes) : Future.value(sha256.convert(bytes).toString());

  /// The shared file [ref] of [t] as it is stored, or null when it is not up there or is not the one the manifest claims: another
  /// device wrote it over after this manifest was written, and its own manifest will say so - like a file that is not up there yet.
  Future<Uint8List?> _readShared(_Theirs t, String ref, {bool note = false}) async {
    final path = _refPath(t, ref, note: note);
    final raw = await folder.read(path);
    if (raw == null) return null;
    final want = t.hashes[path];
    if (want != null && await _hashOf(raw) != want) return null;
    return raw;
  }

  /// The names of the files of items. In the shared layout they are from the root of the folder and say nothing of the version: the file
  /// of an item is written over. (The name of a note is worked out here and nowhere else.)
  // (the names of the perDevice layout keep `.uninote`: devices on an older version look for notes under that name)
  ///
  /// A plain note of the shared layout is at its place in the readable [tree] (`Biology/Cell structure.notation`); one that is not in it -
  /// locked, in the trash, or a note that is only listed here - stays under [syncDir], and so does every note when there is no tree.
  String _noteName(String id, int version, {ReadablePaths? tree}) => _shared
      ? (encrypted ? '$syncDir/n/${_mac('note:$id').substring(0, 24)}' : (tree?.notes[id] ?? '$syncDir/n/${_safe(id)}.$noteFileExtension'))
      : (encrypted ? 'n/${_mac('note:$id:$version').substring(0, 24)}' : 'n/${_safe(id)}.$version.uninote');

  /// The file of a graph: its picture as JSON (sealed, compressed first, like the manifest), named by the graph and the time it was made.
  String _graphName(String uid, int at) => _shared
      ? (encrypted ? '$syncDir/g/${_mac('graph:$uid').substring(0, 24)}' : '$syncDir/g/${_safe(uid)}.json')
      : (encrypted ? 'g/${_mac('graph:$uid:$at').substring(0, 24)}' : 'g/${_safe(uid)}.$at.json');

  /// The file of a deck of cards as its digest says it is, and the file of a card picture (named by its bytes: written once).
  String _deckName(String source, String digest) => _shared
      ? (encrypted ? '$syncDir/k/${_mac('cards:$source').substring(0, 24)}' : '$syncDir/k/${_mac('cards:$source').substring(0, 16)}.json')
      : (encrypted ? 'k/${_mac('cards:$source:$digest').substring(0, 24)}' : 'k/${_mac('cards:$source').substring(0, 16)}.$digest.json');
  String _masteryName(String noteId, String digest) => _shared
      ? (encrypted ? '$syncDir/m/${_mac('mastery:$noteId').substring(0, 24)}' : '$syncDir/m/${_mac('mastery:$noteId').substring(0, 16)}.json')
      : (encrypted ? 'm/${_mac('mastery:$noteId:$digest').substring(0, 24)}' : 'm/${_mac('mastery:$noteId').substring(0, 16)}.$digest.json');
  /// The file of the changes of pages of a note: beside the evidence files, so that an app of an older version takes it for one of the
  /// app's own.
  String _movesName(String noteId, String digest) => _shared
      ? (encrypted ? '$syncDir/m/${_mac('moves:$noteId').substring(0, 24)}' : '$syncDir/m/${_mac('moves:$noteId').substring(0, 16)}.json')
      : (encrypted ? 'm/${_mac('moves:$noteId:$digest').substring(0, 24)}' : 'm/${_mac('moves:$noteId').substring(0, 16)}.$digest.json');
  String _learnName(String grp, String digest) => _shared
      ? (encrypted ? '$syncDir/l/${_mac('learn:$grp').substring(0, 24)}' : '$syncDir/l/${_mac('learn:$grp').substring(0, 16)}.json')
      : (encrypted ? 'l/${_mac('learn:$grp:$digest').substring(0, 24)}' : 'l/${_mac('learn:$grp').substring(0, 16)}.$digest.json');
  String _audioMetaName(String noteId, String digest) => _shared
      ? (encrypted ? '$syncDir/a/${_mac('audio:$noteId').substring(0, 24)}' : '$syncDir/a/${_mac('audio:$noteId').substring(0, 16)}.json')
      : (encrypted ? 'a/${_mac('audio:$noteId:$digest').substring(0, 24)}' : 'a/${_mac('audio:$noteId').substring(0, 16)}.$digest.json');
  /// The directory the recordings are in: one for the whole folder, not one for each device, so that a recording is up there once
  /// however many devices hold it. Its name is the same on every device of the profile (it comes from the key they share).
  String get _recordingDir => _recordingDirFor(encrypted);
  String _recordingDirFor(bool sealed) => sealed ? 'x${_mac('recdir').substring(0, 20)}' : 'r-shared';

  /// The name of a recording in the folder, which every device that holds it works out the same: from the note, the recording and the
  /// SHA-256 of its sound, under the key of the profile (the key is not the same for a profile and for a share, and never a hash of the
  /// run). Its pieces are `<name>.<n>` and `<name>.i` says the pieces are all there (written last, see [_putRecording]).
  String _recordingName(String noteId, String id, String sha) => _recordingNameIn(encrypted, noteId, id, sha);
  String _recordingNameIn(bool sealed, String noteId, String id, String sha) => '${_recordingDirFor(sealed)}/${_mac('rec:$noteId:$id:$sha').substring(0, 24)}';

  /// How many pieces a recording of [length] bytes has.
  static int piecesOf(int length) => length <= 0 ? 1 : (length + audioPieceBytes - 1) ~/ audioPieceBytes;
  String _cardPictureName(String id) => encrypted ? 'q/${_mac('cardpic:$id').substring(0, 24)}' : 'q/$id.png';

  String _imageName(String id, int at, String ext) => _shared
      ? (encrypted ? '$syncDir/f/${_mac('image:$id').substring(0, 24)}' : '$syncDir/f/${_safe(id)}.${_safe(ext)}')
      : (encrypted ? 'f/${_mac('image:$id:$at').substring(0, 24)}' : 'f/${_safe(id)}.$at.${_safe(ext)}');

  // ---- sealing

  /// What a sealed file is tied to: the place it is stored at. Whoever runs the storage cannot then put one sealed file where another
  /// belongs (a note's file under another note's name) and have it taken for the right one.
  static List<int> _placeOf(String path) => utf8.encode('notation-cloud-file-v1|$path');

  Future<Uint8List> _wrap(Uint8List plain, String path) => encrypted ? sealApart(key, plain, aad: _placeOf(path)) : Future.value(plain);

  // ---- doing several things at once

  /// Runs [job] for the [items] with at most [parallel] at a time. The results are in the order of the items; an item that was not
  /// started because [stop] said so has none (null). An error of one job is its result, not the end of the others.
  Future<List<({R? value, Object? error})?>> _pool<T, R>(List<T> items, Future<R> Function(T item) job, {bool Function()? stop}) async {
    final out = List<({R? value, Object? error})?>.filled(items.length, null);
    var next = 0, halted = false;
    Future<void> worker() async {
      while (next < items.length && !halted && !(stop?.call() ?? false)) {
        final i = next++;
        try {
          out[i] = (value: await job(items[i]), error: null);
        } catch (e) {
          out[i] = (value: null, error: e);
          if (e is CloudAccountMissing) halted = true; // (the others would fail the same way)
        }
      }
    }

    await Future.wait([for (var w = 0; w < min(parallel, items.length); w++) worker()]);
    return out;
  }

  /// Starts [job] for the [items] up to [parallel] ahead of the one that is being used, and hands the results over one by one in the
  /// order of the items (so the things that are done with them - they change the library, one at a time - keep their order, while the
  /// waiting for the service overlaps). Only [parallel] results are ever held at once.
  Stream<({T item, R? value, Object? error})> _ahead<T, R>(List<T> items, Future<R> Function(T item) job) async* {
    final started = <Future<({R? value, Object? error})>>[];
    for (var i = 0; i < items.length; i++) {
      while (started.length < items.length && started.length < i + parallel) {
        final item = items[started.length];
        started.add(Future.sync(() => job(item)).then((v) => (value: v, error: null), onError: (Object e) => (value: null, error: e)));
      }
      final done = await started[i];
      started[i] = Future.value((value: null, error: null)); // (let go of the bytes)
      yield (item: items[i], value: done.value, error: done.error);
    }
  }


  /// The file as it was meant: from the directory of a device that seals ([sealed]) it must open with the key of the profile - one
  /// that does not was not written by a device of the profile (anyone who reaches the folder can put files there) and is refused;
  /// from a plain directory it is taken as it is.
  Future<Uint8List> _unwrap(Uint8List bytes, String path, {required bool sealed, bool allowUnbound = true}) async {
    if (!sealed) return bytes;
    try {
      return await openApart(key, bytes, aad: _placeOf(path));
    } catch (_) {
      // (files written before they were tied to their place open without; the next time they are written they are tied)
    }
    if (allowUnbound) {
      try {
        return await openApart(key, bytes);
      } catch (_) {}
    }
    throw StateError(tr('A file in the folder is not sealed with the key of this profile; it was not taken.'));
  }

  // ---- a run

  /// Whether the last [run] left nothing for later: no file that was not up there yet (so that what [run] was told was unchanged can
  /// be taken as read).
  bool get complete => !_incomplete;
  bool _incomplete = false;

  /// Takes in what the other devices published, then publishes what changed here (unless [publish] is false: someone who may only
  /// read). [stop] is asked between files. The devices in [unchanged] are known to have published nothing since the last time they
  /// were read in full (the service said so by the stamp of their directory): their manifests are not read again.
  Future<FolderSyncResult> run({bool Function()? stop, bool publish = true,
    Set<String>? unchanged,}) async {
    final problems = <String>[];
    _problems.clear();
    _incomplete = false;
    _adopted.clear(); // (only what this run takes in counts: a file that was moved or written since is not where it said)
    var taken = 0, devices = 0;
    // The manifests come first (one small file for each device), so that the device with the newest work is taken in first: what was
    // changed last is what the person most likely wants to go on with.
    final others = [
    for (final d in _others)
        if (!(unchanged?.contains(d.id) ?? false)) d,
    ];
    final read = <String, _Theirs?>{};
    final unreadable = <String, Object>{};
    for (final d in others) {
      try {
        read[d.id] = await _readManifest(d.id);
      } catch (e) {
        unreadable[d.id] = e;
      }
    }
    // (which devices sync the lecture recordings, kept for the runs that do not read their manifests again)
    final audioDevices = await _readAudioDevices();
    var audioChanged = false;
    for (final e in read.entries) {
      final theirs = e.value;
      if (theirs != null && audioDevices[e.key] != (theirs.manifest.audio != null)) {
        audioDevices[e.key] = theirs.manifest.audio != null;
        audioChanged = true;
      }
      if (theirs != null) {
        await library.rememberPeerSound(e.key, theirs.manifest.audio != null);
        // (0.3.0 reads the locks and does not say so; only when it has transcripts is it known from its manifest)
        await library.rememberPeerLocks(e.key, theirs.locks >= SealedLock.writtenVersion || (SealedLock.writtenVersion == SealedLock.versionArgon2 && theirs.manifest.transcripts != null) ? true : null, theirs: theirs.manifest);
      }
    }
    if (audioChanged) await settings.set('$keyPrefix$_kAudioDevices', jsonEncode(audioDevices));
    int newest(String id) =>
        read[id]?.manifest.allNotes.fold<int>(
          0,
          (m, n) => n.deletedAt == null && Hlc.compare(n.version, m) > 0 ? n.version : m,
        ) ??
        0;
    // (a stable sort: devices with nothing keep their order. A shared folder keeps the order it was given: what a device published may
    // build on what another one did - a note in a folder - and that one has to be taken in first)
    final order = devicesByNewest
        ? ([...others]..sort((x, y) => Hlc.compare(newest(y.id), newest(x.id))))
        : others;
    for (final d in order) {
      if (stop?.call() ?? false) break;
      try {
        if (unreadable[d.id] case final Object e) throw e;
        if (!read.containsKey(d.id)) continue;
        final n = await _pull(d.id, stop, read[d.id]);
        if (n != null) {
          devices++;
          taken += n;
        }
      } catch (e) {
        problems.add('${d.name}: ${userMessage(e)}');
      }
    }
    // (after all of them: what one device published last may be behind another's, and the two together make no circle)
    if (taken > 0) await library.notes.cutFolderCircles();
    // what was changed in the readable tree outside the app (only when the person asked for it): taken in before publishing, so that the
    // publish writes the notes as they are now
    _deferred = {};
    _etags = {};
    if (publish && _shared && !encrypted && !(stop?.call() ?? false) && await takesOutsideChanges(settings)) {
      try {
        final got = await _takeOutside(read);
        taken += got.taken;
        _deferred = got.deferred;
        _etags = got.etags;
      } catch (e) {
        if (e is CloudAccountMissing) rethrow;
        problems.add(userMessage(e));
      }
    }
    var put = 0;
    if (publish && !(stop?.call() ?? false)) {
      try {
        put = await _publish(stop);
      } catch (e) {
        problems.add(userMessage(e));
      }
    }
    // (what the sync keeps and no longer needs; a reader of the folder never acknowledges, so its tombstones are kept for 180 days)
    if (book != null && publish) {
      try {
        await library.pruneSyncData([for (final d in book!.active) if (d.id != deviceId) d.id]);
      } catch (e) {
        _trace('pruning', e, StackTrace.current);
      }
    }
    problems.addAll(_problems);
    return FolderSyncResult(taken, put, devices, problems);
  }

  // ---- big files of notes

  String _blobName(String hash) => 'b/${_mac('blob:$hash').substring(0, 32)}';

  /// The note file [slim] of [noteId] with the big files it was published without put back in; null when one of them is not up there
  /// yet (the next run). A file this device has already - in its own copy of the note - is not fetched: after a stroke on a PDF only the
  /// strokes come over.
  Future<Uint8List?> _assemble(_Theirs theirs, String noteId, Uint8List slim) async {
    final refs = theirs.blobs[noteId];
    if (refs == null || refs.isEmpty) return slim;
    final parts = <String, Uint8List>{};
    final here = await library.noteInfo(noteId) == null ? null : await library.files.exportBytes(noteId, recordings: false);
    final lengths = {for (final r in refs.values) r.length};
    final Map<String, Uint8List> mine = here == null ? const {} : await _attachmentsApart(here, lengths);
    for (final e in refs.entries) {
      final ref = e.value;
      var bytes = mine[ref.hash];
      if (bytes == null) {
        final raw = await folder.read(_ownPath(theirs, ref.file));
        if (raw == null) return null;
        bytes = await _unwrap(raw, _ownPath(theirs, ref.file), sealed: theirs.sealed);
        final got = bytes;
        if (got.length != ref.length || await _hashApart(got) != ref.hash) {
          throw StateError(tr('A file in the folder is not sealed with the key of this profile; it was not taken.'));
        }
      }
      parts[e.key] = bytes;
    }
    return _joinApart(slim, parts);
  }

  // ---- taking

  /// Notes down that the note [info] was taken in from the shared file [file] as it is (its version here is the one the file says), so that
  /// the publishing does not write the file again with the same bytes. Not for a note whose big files or recordings are kept apart: they
  /// are in the other device's directory, and this device publishes its own. With [persist] it is kept in the list of what was published
  /// at once (a look at one note is not followed by a publish of the same object).
  Future<void> _adoptNote(_Theirs theirs, SyncNote info, String file, Uint8List raw, {bool persist = false}) async {
    if (!theirs.rooted || !_shared) return;
    if ((theirs.blobs[info.id]?.isNotEmpty ?? false) || (theirs.manifest.audio?.containsKey(info.id) ?? false)) return;
    if ((await library.noteInfo(info.id))?.version != info.version) return; // (merged with a copy made here: a new version, to be written)
    _adopted['n:${info.id}'] = {'v': info.version, 'f': file, 'h': await _hashOf(raw)};
    if (persist) {
      final published = await _readPublished();
      published['n:${info.id}'] = _adopted['n:${info.id}']!;
      await settings.set('$keyPrefix$_kPublished', jsonEncode(published));
    }
  }

  /// Looks whether another device published a newer copy of the note [noteId] and takes it in if so (only that note, and only if
  /// [allow] says yes at the moment it would be written, as the person may have started to change the note meanwhile). Reads one small
  /// file for each other device, and the note's file only when it is newer. True if the note was replaced.
  Future<bool> pullNote(String noteId, {bool Function()? allow,
    Set<String>? unchanged,}) async {
    for (final d in _others) {
      if (unchanged?.contains(d.id) ?? false) continue;
      final theirs = await _readManifest(d.id);
      if (theirs == null) continue;
      final info = theirs.manifest.notes.where((n) => n.id == noteId).firstOrNull;
      if (info == null) continue;
      final here = (await library.noteInfo(noteId))?.version;
      final want = (await library.plan(d.id, deviceId, theirs.manifest, asked: noteId)).notes[noteId];
      if (want == null || !want.data) continue; // not newer
      final file = theirs.notes[noteId];
      final raw = file == null ? null : await _readShared(theirs, file, note: true);
      if (raw == null) continue;
      final slim = await _unwrap(raw, _refPath(theirs, file!, note: true), sealed: theirs.sealed);
      final bytes = await _assemble(theirs, noteId, slim);
      if (bytes == null) continue;
      // (saved, or taken in by another sync, while it was fetched: the plan was made for what was here before)
      if ((await library.noteInfo(noteId))?.version != here) continue;
      var taken = false;
      await library.applyNote(d.id, info, bytes, data: true, meta: want.meta, allow: () => taken = allow?.call() ?? true);
      if (!taken) continue;
      await _adoptNote(theirs, info, file, raw, persist: true);
      return true;
    }
    return false;
  }

  Future<_Theirs?> _readManifest(String id, {List<bool>? kinds}) async {
    for (final enc in kinds ?? (plainOnly ? [false] : (encrypted ? (allowPlainFallback ? [true, false] : [true]) : [false, true]))) {
      // (the shared layout: where it keeps its manifest now, then where the apps before it did - a device that did not move yet)
      for (final moved in _shared ? [true, false] : [false]) {
        final dir = moved ? _dirOfDevice(id, enc) : dirOf(id, encrypted: enc);
        final manifestPath = '$dir/${_manifestName(enc)}';
        final raw = await folder.read(manifestPath);
        if (raw == null) continue;
        final Map<String, Object?> json;
        var bound = true;
        try {
          Uint8List unwrapped;
          if (!enc) {
            unwrapped = raw;
          } else {
            try {
              unwrapped = await _unwrap(raw, manifestPath, sealed: true, allowUnbound: false);
            } catch (_) {
              if (moved) rethrow;
              bound = false;
              unwrapped = await _unwrap(raw, manifestPath, sealed: true, allowUnbound: true);
            }
          }
          json = (jsonDecode(utf8.decode(await unpackMessage(unwrapped))) as Map).cast<String, Object?>();
        } catch (_) {
          throw StateError(tr('The manifest of the device {dir} cannot be read (is it from another profile?).', {'dir': dir}));
        }
        if (_shared && !moved && json['v'] == sharedFormatVersion && json['moved'] != null) continue; // (what a device that moved leaves for older apps to read: no manifest)
        final v = json['v'];
        if (v != formatVersion && v != blobFormatVersion && !(moved && _shared && v == sharedFormatVersion)) throw StateError(tr('The other device writes a newer kind of sync files: update the app.'));
        if (enc && !bound && v is int && v >= sharedFormatVersion) {
          throw StateError(tr('The manifest of the device {dir} cannot be read (is it from another profile?).', {'dir': dir}));
        }
        final rooted = v == sharedFormatVersion;
      final manifest = SyncManifest.fromJson(json['m'] as Map);
      // (a manifest older than one seen before is refused: only for sealed files, which the profile's devices wrote; plain ones are not trusted anyway)
      if (enc) await ManifestWatermarks(settings.get, settings.set, prefix: keyPrefix).check(id, _nameOf(id), manifest);
      return (
        dir: dir,
        sealed: enc,
        manifest: manifest,
        notes: {for (final e in (json['notes'] as Map? ?? const {}).entries) e.key as String: e.value as String},
        graphs: {
          for (final e in (json['graphs'] as Map? ?? const {}).entries)
            e.key as String: e.value as String,
        },
        cardDecks: {
          for (final e in (json['cardFiles'] as Map? ?? const {}).entries)
            if (e.key is String && e.value is String) e.key as String: e.value as String,
        },
        cardPictures: {
          for (final e in (json['cardPicFiles'] as Map? ?? const {}).entries)
            if (e.key is String && e.value is Map && (e.value as Map)['f'] is String && (e.value as Map)['w'] is int && (e.value as Map)['h'] is int)
              e.key as String: (file: (e.value as Map)['f'] as String, width: (e.value as Map)['w'] as int, height: (e.value as Map)['h'] as int),
        },
        masteryFiles: {
          for (final e in (json['masteryFiles'] as Map? ?? const {}).entries)
            if (e.key is String && e.value is String) e.key as String: e.value as String,
        },
        moveFiles: {
          for (final e in (json['moveFiles'] as Map? ?? const {}).entries)
            if (e.key is String && e.value is String) e.key as String: e.value as String,
        },
        learnFiles: {
          for (final e in (json['learnFiles'] as Map? ?? const {}).entries)
            if (e.key is String && e.value is String) e.key as String: e.value as String,
        },
        audioFiles: {
          for (final e in (json['audioFiles'] as Map? ?? const {}).entries)
            if (e.key is String && e.value is Map && (e.value as Map)['f'] is String)
              e.key as String: (
                file: (e.value as Map)['f'] as String,
                recordings: {
                  for (final r in (e.value as Map)['r'] as List? ?? const [])
                    if (r is String) r,
                },
              ),
        },
        blobs: {
          for (final e in (json['blobs'] as Map? ?? const {}).entries)
            e.key as String: {
              for (final b in (e.value as Map).entries)
                b.key as String: (file: (b.value as Map)['f'] as String, hash: (b.value as Map)['h'] as String, length: (b.value as Map)['n'] as int),
            },
        },
        images: {for (final e in (json['images'] as Map? ?? const {}).entries) e.key as String: (file: (e.value as Map)['f'] as String, ext: (e.value as Map)['e'] as String? ?? 'png')},
        // the list of devices counts only from the manifest of the device itself, and only when the files are sealed with the key of
        // the profile (plain files can be written by anyone who reaches the folder)
        devices: enc && json['device'] == id ? <PairedDevice>[for (final j in (json['devices'] as List? ?? const [])) ?PairedDevice.fromJson(j)] : const <PairedDevice>[],
        rooted: rooted,
        locks: json['locks'] is int ? json['locks'] as int : 0,
        hashes: {for (final e in (json['hashes'] as Map? ?? const {}).entries) if (e.key is String && e.value is String) e.key as String: e.value as String},
      );
      }
    }
    return null;
  }

  /// The list of devices the device [id] published in its manifest (sealed with the key of the profile); null when it published nothing.
  Future<List<PairedDevice>?> deviceListOf(String id) async {
    final theirs = await _readManifest(id);
    return theirs?.devices;
  }

  String _titleOf(SyncNote n) => n.id;

  String _nameOf(String id) => book?.all.where((d) => d.id == id).firstOrNull?.name ?? id;

  /// Takes in what [peer] published; null if it published nothing (yet).
  Future<int?> _pull(String peer, bool Function()? stop,
    _Theirs? theirs,) async {
    if (theirs == null) return null;
    // a device that was added through another device is known here from the list of the device that published this manifest (devices
    // that sync through the folder never meet directly, so they could not tell each other otherwise)
    if (theirs.devices.isNotEmpty) await book?.merge(theirs.devices);
    final plan = await library.plan(peer, deviceId, theirs.manifest);
    var taken = 0;
    final bulk = plan.deleteNotes.length + plan.deleteFolders.length + plan.deleteGraphs.length;
    if (confirmBulkDelete != null && bulk > bulkDeleteLimit && !await confirmBulkDelete!(bulk, _nameOf(peer))) {
      // (declined, or nobody to ask: nothing is deleted; the next run asks again)
      plan.deleteNotes.clear();
      plan.deleteFolders.clear();
      plan.deleteGraphs.clear();
    }
    for (final id in plan.deleteNotes) {
      await library.deleteNote(id, at: plan.deletedAt['note:$id']);
      taken++;
    }
    for (final id in plan.deleteFolders) {
      await library.deleteFolder(id, at: plan.deletedAt['folder:$id']);
      taken++;
    }
    for (final id in plan.deleteGraphs) {
      await library.deleteGraph(id, at: plan.deletedAt['graph:$id']!);
      taken++;
    }
    // folders: parents first
    final wanted = [for (final f in theirs.manifest.folders) if (plan.folders.contains(f.id)) f];
    final byId = {for (final f in theirs.manifest.folders) f.id: f};
    int depth(SyncFolder f) {
      var d = 0;
      // (the count only stops a folder that is its own ancestor from looping: a chain may be as deep as the folders are many - a cap of
      // 100 put a folder before its parent, which then was not there to be put under)
      for (var p = f.parentId; p != null && byId[p] != null && d < byId.length; p = byId[p]!.parentId) {
        d++;
      }
      return d;
    }

    wanted.sort((a, b) => depth(a).compareTo(depth(b)));
    final dir = theirs.dir;
    for (final f in wanted) {
      ({String ext, Uint8List bytes})? image;
      final entry = theirs.images[f.id];
      if (entry != null) {
        final raw = await _readShared(theirs, entry.file);
        if (raw != null) {
          image = (ext: entry.ext, bytes: await _unwrap(raw, _refPath(theirs, entry.file), sealed: theirs.sealed));
          if (_shared && theirs.rooted) _adopted['i:${f.id}'] = {'v': f.updatedAt, 'f': entry.file, 'e': entry.ext, 'h': await _hashOf(raw)};
        }
      }
      await library.applyFolder(f, image: image);
      taken++;
    }
    // graphs: their pictures are small beside notes, and each is one file
    final graphInfo = {for (final g in theirs.manifest.graphs) g.uid: g};
    for (final id in plan.graphs) {
      if (stop?.call() ?? false) return taken;
      final info = graphInfo[id], file = theirs.graphs[id];
      if (info == null) continue;
      try {
        final raw = file == null ? null : await _readShared(theirs, file);
        if (raw == null) {
          _incomplete = true; // not up there (yet): the next run
          continue;
        }
        final plain = await _unwrap(raw, _refPath(theirs, file!), sealed: theirs.sealed);
        await library.applyGraph(
          info,
          utf8.decode(theirs.sealed ? await unpackMessage(plain) : plain),
        );
        if (theirs.rooted) _adopted['g:$id'] = {'v': info.at, 'f': file, 'h': await _hashOf(raw)};
        taken++;
      } catch (err, st) {
        if (err is CloudAccountMissing) rethrow;
        _trace('taking in the graph $id', err, st);
        _problems.add('${info.name}: ${_why(err)}');
      }
    }
    // the flashcards: what was deleted there, then the decks that differ (merged, see CardSync), with the pictures they need
    if (plan.deleteCards.isNotEmpty) taken += await library.cards.applyDeletions(plan.deleteCards);
    if (plan.cardDecks.isNotEmpty) {
      for (final source in plan.cardDecks) {
        if (stop?.call() ?? false) return taken;
        final file = theirs.cardDecks[source];
        try {
          final raw = file == null ? null : await _readShared(theirs, file);
          if (raw == null) {
            _incomplete = true; // not up there (yet): the next run
            continue;
          }
          final plain = await _unwrap(raw, _refPath(theirs, file!), sealed: theirs.sealed);
          final deck = jsonDecode(utf8.decode(theirs.sealed ? await unpackMessage(plain) : plain));
          if (deck is! List) continue;
          await library.cards.applyDeck(source, deck);
          // (after the cards, and only what one here shows: nothing of a note that is put away here is stored)
          final shown = CardSync.picturesOf([for (final c in deck) if (c is Map) c.cast<String, Object?>()]);
          for (final id in shown.isEmpty ? const <String>{} : shown.intersection(await library.cards.missingPictures())) {
            final pic = theirs.cardPictures[id];
            final bytes = pic == null ? null : await folder.read(_ownPath(theirs, pic.file));
            if (pic == null || bytes == null) continue;
            await library.cards.applyPicture(id, await _unwrap(bytes, _ownPath(theirs, pic.file), sealed: theirs.sealed), pic.width, pic.height);
          }
          if (theirs.rooted && theirs.manifest.cards?[source] != null) _adopted['k:$source'] = {'v': theirs.manifest.cards![source], 'f': file, 'h': await _hashOf(raw)};
          taken++;
        } catch (err, st) {
          if (err is CloudAccountMissing) rethrow;
          _trace('taking in the cards of $source', err, st);
          _problems.add('${tr('Flashcards')}: ${_why(err)}');
        }
      }
    }
    // the evidence of what is known: the rows of the notes that differ, merged as a union (see MasterySync)
    for (final noteId in plan.masteryNotes) {
      if (stop?.call() ?? false) return taken;
      final file = theirs.masteryFiles[noteId];
      try {
        final raw = file == null ? null : await _readShared(theirs, file);
        if (raw == null) {
          _incomplete = true; // not up there (yet): the next run
          continue;
        }
        final plain = await _unwrap(raw, _refPath(theirs, file!), sealed: theirs.sealed);
        final rows = jsonDecode(utf8.decode(theirs.sealed ? await unpackMessage(plain) : plain));
        if (rows is! List) continue;
        await library.mastery.applyRows(noteId, rows);
        if (theirs.rooted && theirs.manifest.mastery?[noteId] != null) _adopted['m:$noteId'] = {'v': theirs.manifest.mastery![noteId], 'f': file, 'h': await _hashOf(raw)};
        taken++;
      } catch (err, st) {
        if (err is CloudAccountMissing) rethrow;
        _trace('taking in the evidence of $noteId', err, st);
        _problems.add('${tr('Flashcards')}: ${_why(err)}');
      }
    }
    // the study content: the groups that differ, merged row by row (see LearningSync)
    for (final grp in plan.learnGroups) {
      if (stop?.call() ?? false) return taken;
      final file = theirs.learnFiles[grp];
      try {
        final raw = file == null ? null : await _readShared(theirs, file);
        if (raw == null) {
          _incomplete = true; // not up there (yet): the next run
          continue;
        }
        final plain = await _unwrap(raw, _refPath(theirs, file!), sealed: theirs.sealed);
        final rows = jsonDecode(utf8.decode(theirs.sealed ? await unpackMessage(plain) : plain));
        if (rows is! List) continue;
        await library.learning.applyRows(grp, rows);
        if (theirs.rooted && theirs.manifest.learn?[grp] != null) _adopted['l:$grp'] = {'v': theirs.manifest.learn![grp], 'f': file, 'h': await _hashOf(raw)};
        taken++;
      } catch (err, st) {
        if (err is CloudAccountMissing) rethrow;
        _trace('taking in the study content of $grp', err, st);
        _problems.add('${tr('Learning hub')}: ${_why(err)}');
      }
    }
    final notes = {for (final n in theirs.manifest.allNotes) n.id: n};
    // the newest first (what is in the trash last): somebody who just signed in can open and write in the latest notes while the
    // older ones are still coming in; the sort is stable, so notes of the same time keep their order
    final wantedNotes = [for (final e in plan.notes.entries) if (notes[e.key] != null) e]..sort((x, y) {
          final a = notes[x.key]!, b = notes[y.key]!;
          if ((a.deletedAt != null) != (b.deletedAt != null)) return a.deletedAt != null ? 1 : -1;
          return b.version.compareTo(a.version);
        });
    // the files are fetched (and opened) a few at a time ahead of the one that is being taken in; taking them in is one by one
    final fetched = _ahead(wantedNotes, (e) async {
      if (!e.value.data) return (bytes: null, missing: false, file: null, raw: null);
      final file = theirs.notes[e.key];
      final raw = file == null ? null : await _readShared(theirs, file, note: true);
      if (raw == null) return (bytes: null, missing: true, file: null, raw: null); // not up there (yet): the next run
      final whole = await _assemble(theirs, e.key, await _unwrap(raw, _refPath(theirs, file!, note: true), sealed: theirs.sealed));
      return whole == null ? (bytes: null, missing: true, file: null, raw: null) : (bytes: whole, missing: false, file: file, raw: raw);
    });
    await for (final f in fetched) {
      if (stop?.call() ?? false) return taken;
      final e = f.item;
      final info = notes[e.key]!;
      if (f.error is CloudAccountMissing) throw f.error!; // (the run of this device ends here, with one message)
      try {
        if (f.error != null) throw f.error!;
        final got = f.value!;
        if (got.missing) {
          _incomplete = true; continue;
        }
        await library.applyNote(peer, info, got.bytes, data: e.value.data, meta: e.value.meta);
        if (e.value.data && got.file != null) await _adoptNote(theirs, info, got.file!, got.raw!);
        taken++;
      } catch (err, st) {
        _trace('taking in ${info.id}', err, st);
        _problems.add('${_titleOf(info)}: ${_why(err)}'); // (the other notes are still taken in)
      }
    }
    // the changes of pages, the same way (see PageMoveSync); after the notes, so that a note taken in is compared with the
    // moves that were here (see keepMovesInStep)
    for (final noteId in plan.moveNotes) {
      if (stop?.call() ?? false) return taken;
      final file = theirs.moveFiles[noteId];
      try {
        final raw = file == null ? null : await _readShared(theirs, file);
        if (raw == null) {
          _incomplete = true; // not up there (yet): the next run
          continue;
        }
        final plain = await _unwrap(raw, _refPath(theirs, file!), sealed: theirs.sealed);
        final rows = jsonDecode(utf8.decode(theirs.sealed ? await unpackMessage(plain) : plain));
        if (rows is! List) continue;
        await library.moves.applyRows(noteId, rows);
        if (theirs.rooted && theirs.manifest.moves?[noteId] != null) _adopted['v:$noteId'] = {'v': theirs.manifest.moves![noteId], 'f': file, 'h': await _hashOf(raw)};
        taken++;
      } catch (err, st) {
        if (err is CloudAccountMissing) rethrow;
        _trace('taking in the changes of pages of $noteId', err, st);
        _problems.add('${tr('Flashcards')}: ${_why(err)}');
      }
    }
    for (final s in theirs.manifest.settings) {
      if (plan.settings.contains(s.key)) {
        await library.applySetting(s);
        taken++;
      }
    }
    // the pictures of written answers, which the rows of quiz attempts and practice exams taken in above name
    for (final id in await library.cards.missingPictures()) {
      if (stop?.call() ?? false) return taken;
      final pic = theirs.cardPictures[id];
      if (pic == null) continue;
      try {
        final bytes = await folder.read(_ownPath(theirs, pic.file));
        if (bytes != null) await library.cards.applyPicture(id, await _unwrap(bytes, _ownPath(theirs, pic.file), sealed: theirs.sealed), pic.width, pic.height);
      } catch (err, st) {
        if (err is CloudAccountMissing) rethrow;
        _trace('taking in the picture of an answer', err, st);
        _problems.add('${tr('Flashcards')}: ${_why(err)}');
      }
    }
    taken += await _takeAudio(plan, theirs, dir, stop);
    await library.markAgreed(peer, theirs.manifest);
    return taken;
  }

  /// The lecture recordings: what the other device removed, then the description and the recordings of the notes that differ (see AudioSync).
  Future<int> _takeAudio(SyncPlan plan, _Theirs theirs, String dir, bool Function()? stop) async {
    var taken = 0;
    if (plan.deleteAudio.isNotEmpty) taken += await library.audio.applyDeletions(plan.deleteAudio);
    if (plan.audioNotes.isEmpty) {
      await library.audio.sweep();
      return taken;
    }
    final intake = library.audio.intake();
    try {
      for (final noteId in plan.audioNotes) {
        if (stop?.call() ?? false) break;
        final files = theirs.audioFiles[noteId];
        try {
          final raw = files == null ? null : await _readShared(theirs, files.file);
          if (files == null || raw == null) {
            _incomplete = true; // not up there (yet): the next run
            continue;
          }
          final plain = await _unwrap(raw, _refPath(theirs, files.file), sealed: theirs.sealed);
          final desc = jsonDecode(utf8.decode(theirs.sealed ? await unpackMessage(plain) : plain));
          final need = await intake.meta(noteId, desc);
          for (final id in need) {
            final rec = desc is Map && desc['rec'] is List ? (desc['rec'] as List).whereType<Map>().where((r) => r['id'] == id).firstOrNull : null;
            final sha = rec?['sha'], length = rec?['b'];
            var whole = files.recordings.contains(id) && sha is String && length is int && length > 0;
            // the recording counts only when its marker is there (written after the last piece) and says what the description says; then
            // piece by piece: each is read, opened and written to the .part file before the next is read (one piece in memory), and the
            // whole is checked by SHA-256 and length when the last is in
            final name = whole ? _recordingNameIn(theirs.sealed, noteId, id, sha) : '';
            final pieces = whole ? piecesOf(length) : 0;
            if (whole && pieces <= maxAudioPieces && await _recordingUp(name, sealed: theirs.sealed, sha: sha, length: length, pieces: pieces)) {
              for (var i = 0; i < pieces; i++) {
                if (stop?.call() ?? false) {
                  whole = false;
                  break;
                }
                final path = '$name.$i';
                final bytes = await folder.read(path);
                if (bytes == null) {
                  whole = false;
                  break;
                }
                var body = await _unwrap(bytes, path, sealed: theirs.sealed);
                if (theirs.sealed) body = await unpackMessage(body);
                final ok = await intake.piece(noteId, id, body, last: i == pieces - 1);
                if (i == pieces - 1 && !ok) whole = false;
              }
            } else {
              whole = false;
            }
            if (!whole) {
              await intake.abandon(noteId, id);
              _incomplete = true; // not up there (yet): the next run
            }
          }
          taken++;
        } catch (err, st) {
          if (err is CloudAccountMissing) rethrow;
          _trace('taking in the recordings of $noteId', err, st);
          _problems.add('${tr('Recording while you write')}: ${_why(err)}');
        }
      }
    } finally {
      await intake.close();
    }
    await library.audio.sweep(); // (a note taken in may have brought a recording that was removed here since)
    return taken;
  }

  // ---- publishing

  /// Writes the file of a recording into the folder as pieces `<name>.<n>` of [audioPieceBytes], each sealed on its own (when sealing) -
  /// the file is read as a stream and only one piece is ever in memory. Answers how many pieces, or null when [stop] said stop between two.
  Future<int?> _putPieces(File file, String name, bool Function()? stop) async {
    var n = 0;
    final buffer = BytesBuilder(copy: false);
    Future<bool> flush() async {
      if (stop?.call() ?? false) return false;
      final path = '$name.$n';
      final piece = buffer.takeBytes();
      await folder.write(path, await _wrap(encrypted ? await packMessage(piece) : piece, path));
      n++;
      return true;
    }

    await for (final read in file.openRead()) {
      final chunk = read is Uint8List ? read : Uint8List.fromList(read);
      var from = 0;
      while (from < chunk.length) {
        final take = min(chunk.length - from, audioPieceBytes - buffer.length);
        buffer.add(Uint8List.sublistView(chunk, from, from + take));
        from += take;
        if (buffer.length >= audioPieceBytes && !await flush()) return null;
      }
    }
    if (buffer.length > 0 || n == 0) {
      if (!await flush()) return null;
    }
    return n;
  }

  /// Whether the recording at [name] is up there whole: its marker (`<name>.i`, written after the last piece) is there, opens, and says
  /// the same SHA-256, length and number of pieces as the description of the recording. A copy whose pieces were being written when the
  /// device stopped has no marker and does not count.
  Future<bool> _recordingUp(String name, {required bool sealed, required String sha, required int length, required int pieces}) async {
    try {
      final path = '$name.i';
      final raw = await folder.read(path);
      if (raw == null) return false;
      var body = await _unwrap(raw, path, sealed: sealed);
      if (sealed) body = await unpackMessage(body);
      final j = jsonDecode(utf8.decode(body));
      return j is Map && j['v'] == 1 && j['sha'] == sha && j['b'] == length && j['n'] == pieces;
    } catch (e) {
      if (e is CloudAccountMissing) rethrow;
      return false;
    }
  }

  /// Puts the recording [file] (of [length] bytes, with the SHA-256 [sha]) up as [name] unless a whole copy is up there already - one put
  /// there by this device or by any other: there is one copy of a recording in the folder. The pieces go first and the marker last, so
  /// that a reader never takes a half-written copy for a whole one. Answers how many files were written (0: it was up already), or null
  /// when [stop] said stop.
  Future<int?> _putRecording(File file, String name, String sha, int length, bool Function()? stop) async {
    final pieces = piecesOf(length);
    if (await _recordingUp(name, sealed: encrypted, sha: sha, length: length, pieces: pieces)) return 0;
    try {
      final written = await _putPieces(file, name, stop);
      if (written == null) {
        await _noteOrphan(name);
        return null;
      }
      if (written != pieces) throw StateError(tr('The recording changed while it was sent'));
      final marker = Uint8List.fromList(utf8.encode(jsonEncode({'v': 1, 'sha': sha, 'b': length, 'n': pieces})));
      await folder.write('$name.i', await _wrap(encrypted ? await packMessage(marker) : marker, '$name.i'));
      return written + 1;
    } catch (e) {
      if (e is! CloudAccountMissing) await _noteOrphan(name); // (pieces may be up there without a marker: looked for by a later run)
      rethrow;
    }
  }

  /// Takes the recording [name] of [pieces] pieces out of the folder: the marker first (from then on nobody takes it for whole), then the pieces.
  Future<void> _deleteRecording(String name, int pieces) async {
    await folder.delete('$name.i');
    final results = await _pool([for (var i = 0; i < pieces; i++) i], (i) => folder.delete('$name.$i'));
    for (final r in results) {
      if (r?.error != null) throw r!.error!;
    }
  }

  /// Whether every other device of the folder is known to sync the lecture recordings (so that they need not be in the note files).
  Future<bool> _recordingsApart(SyncManifest mine) async {
    if (plainOnly || mine.audio == null) return false;
    final others = _others;
    if (others.isEmpty) return false;
    final known = await _readAudioDevices();
    return others.every((d) => known[d.id] == true);
  }

  Future<Map<String, bool>> _readAudioDevices() async {
    try {
      final text = await settings.get('$keyPrefix$_kAudioDevices');
      if (text == null) return {};
      return {for (final e in (jsonDecode(text) as Map).entries) if (e.key is String && e.value is bool) e.key as String: e.value as bool};
    } catch (_) {
      return {};
    }
  }

  /// The file this device last published the note [noteId] in, from the root of the folder (`Biology/Cell structure.notation`), when it
  /// did so as readable files of the shared layout in the folder [place] (`service/name`, as the sync of that folder was given). Null:
  /// the note was never published there, or the files are sealed (their names say nothing). Reads only the settings.
  static Future<String?> publishedNoteFile(Future<String?> Function(String key) get, String noteId, {required String place, String keyPrefix = ''}) async {
    try {
      if (await get('$keyPrefix$_kPublishedMode') != 'plain@$place#shared') return null;
      final text = await get('$keyPrefix$_kPublished');
      if (text == null) return null;
      final f = ((jsonDecode(text) as Map)['n:$noteId'] as Map?)?['f'];
      return f is String && f.isNotEmpty ? f : null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, Map<String, Object?>>> _readPublished() async {
    try {
      final text = await settings.get('$keyPrefix$_kPublished');
      if (text == null) return {};
      return {for (final e in (jsonDecode(text) as Map).entries) e.key as String: (e.value as Map).cast<String, Object?>()};
    } catch (_) {
      return {};
    }
  }

  /// Puts what changed here in the folder. Returns how many files were written.
  Future<int> _publish(bool Function()? stop) async {
    final mode = encrypted ? 'enc' : 'plain';
    // (the shared layout counts as another place: what was published in the files of the older layout is not where a manifest of this
    // one points)
    final where = '$mode@$place${_shared ? '#shared' : ''}';
    var published = await _readPublished();
    final was = await settings.get('$keyPrefix$_kPublishedMode');
    if (was != where) {
      // the kind of files changed, or the folder: everything is written again (and the old kind is taken away below)
      if (was?.split('@').first != mode) {
        if (_shared && was != null) {
          // (the files of the shared layout are other devices' too: they are taken away at the end of this run, by what the manifests
          // claim, see [_cleanOldKind]; what this device had published is kept for that)
          await settings.set('$keyPrefix$_kSwitch', jsonEncode({
            'old': encrypted ? 'plain' : 'enc',
            'claims': {for (final e in published.entries) if (e.value['f'] is String && e.value['h'] is String) e.value['f'] as String: e.value['h'] as String},
          }));
        } else {
          await _removeAll(oldMode: !encrypted, learnUp: published.keys.any((k) => k.startsWith('l:')));
        }
      }
      published = {};
      await settings.set('$keyPrefix$_kPublishedHash', ''); // (the manifest is written whatever it says)
      await settings.set('$keyPrefix$_kSweptBlobs', '');
    }
    // what was up there when this run began (what a file that is no longer needed is looked for in), and then what this run took in from
    // the shared files and would have written itself
    final before = {...published};
    for (final e in _adopted.entries) {
      published[e.key] = e.value;
    }
    final manifest = await library.manifest();
    final dir = _dirOfDevice(deviceId, encrypted);
    var put = 0;
    // The readable tree (plain files of the shared layout only): where every note that is not locked or in the trash goes, worked out from
    // the library alone, so that every device gets the same. Notes that changed their place are moved before anything is written.
    ReadablePaths? tree;
    var vacated = <String>{}, movesFailed = <String>{};
    if (_shared && !encrypted) {
      tree = await _readableTree(manifest);
      final moved = await _moveNotes(published, tree, {for (final n in manifest.allNotes) n.id}, _deferred);
      vacated = moved.vacated;
      movesFailed = moved.failed;
    }
    /// The place of a file of an item: in the shared layout its name is from the root of the folder, otherwise it is in the directory of this device.
    String shared(String ref) => _shared ? ref : '$dir/$ref';
    /// Writes the file of an item under its name; its hash as it is stored (the shared layout only: a reader checks it).
    Future<String?> putShared(String name, Uint8List body) async {
      final stored = await _wrap(body, shared(name));
      // (a readable file that a scan saw is replaced only while it still is what the scan saw: an edit made outside since is not lost)
      final etag = _shared ? _etags[name] : null;
      if (etag != null && folder is ConditionalFolder) {
        await (folder as ConditionalFolder).writeIfMatch(shared(name), stored, etag);
      } else {
        await folder.write(shared(name), stored);
      }
      return _shared ? await _hashOf(stored) : null;
    }

    final noteFiles = <String, String>{};
    // the big files kept apart from the note files: note -> name in the note file -> {f: file, h: hash, n: length}
    final blobRefs = <String, Map<String, Map<String, Object?>>>{};
    // what is up there already (a file is written once, whichever notes hold it), and what is being written now
    final blobWrites = <String, Future<void>>{
      for (final k in published.keys)
        if (k.startsWith('b:')) k.substring(2): Future<void>.value(),
    };
    final failed = <String>{};
    final nextPublished = <String, Map<String, Object?>>{};
    final toWrite = <SyncNote>[];
    // The lecture recordings go up on their own (pieces in r/); they are left out of the note files only when that is safe for every
    // device that reads the folder: each of the other devices has said, in its manifest, that it syncs them. One that has not (an older
    // version, one never heard from) could not get the sound any other way, so the note files keep it then. A note file published without
    // them is written again with them when such a device turns up (`s` is false in what was published).
    final soundApart = await _recordingsApart(manifest);
    final recorded = manifest.audio?.keys.toSet() ?? const <String>{};
    for (final n in manifest.allNotes) {
      final have = published['n:${n.id}'];
      if (_deferred.contains(n.id)) {
        // its file was changed outside the app and that is not taken in yet: not written now, and left out of the manifest like a note
        // that could not be written (what was published for it stays on record, so the next scan still knows the file)
        failed.add(n.id);
        if (have != null) nextPublished['n:${n.id}'] = have;
        continue;
      }
      if (have != null && have['v'] == n.version && have['f'] is String && (tree == null || have['f'] == _noteName(n.id, n.version, tree: tree)) && !(have['s'] == false && !soundApart && recorded.contains(n.id))) {
        noteFiles[n.id] = have['f'] as String;
        nextPublished['n:${n.id}'] = have;
        if (have['b'] is Map) {
          blobRefs[n.id] = {
            for (final e in (have['b'] as Map).entries) e.key as String: (e.value as Map).cast<String, Object?>(),
          };
        }
      } else {
        toWrite.add(n);
      }
    }
    // (the first goes on its own: it makes the directories, which several uploads at once could each try to do)
    Future<({String name, String? hash})?> upload(SyncNote n) async {
      try {
      final bytes = await library.noteBytes(n.id, withRecordings: !soundApart);
      if (bytes == null) return null; // locked or gone meanwhile
      var body = bytes;
      if (encrypted && !plainOnly && !n.locked && bytes.length >= _splitMin) {
        final split = await _splitApart(bytes);
        if (split != null) {
          final refs = <String, Map<String, Object?>>{};
          for (final b in split.blobs) {
            final file = _blobName(b.hash);
            refs[b.name] = {'f': file, 'h': b.hash, 'n': b.bytes.length};
            await blobWrites.putIfAbsent(file, () async => folder.write('$dir/$file', await _wrap(b.bytes, '$dir/$file')));
          }
          blobRefs[n.id] = refs;
          body = split.slim;
        } else {
          blobRefs.remove(n.id);
        }
      }
      final name = _noteName(n.id, n.version, tree: tree);
      return (name: name, hash: await putShared(name, body));
    } catch (e, s) {
        if (e is! CloudWriteConflict) _trace('publishing ${n.id}', e, s);
        rethrow;
      }
    }

    final results = [
      ...await _pool(toWrite.take(1).toList(), upload, stop: stop),
      ...await _pool(toWrite.skip(1).toList(), upload, stop: stop),
    ];
    for (final r in results) {
      if (r?.error is CloudAccountMissing) throw r!.error!; // (one message, not one for every note)
    }
    if (stop?.call() ?? false) return put + results.where((r) => r?.value != null).length;
    for (var i = 0; i < toWrite.length; i++) {
      final n = toWrite[i], r = results[i];
      if (r == null) continue;
      if (r.error is CloudWriteConflict) {
        // the file was changed outside since the scan: not written over, and seen as an outside change by the next scan
        failed.add(n.id);
        final have = published['n:${n.id}'];
        if (have != null) nextPublished['n:${n.id}'] = have;
      } else if (r.error != null) {
        // this note stays out of the manifest for now (the others are not held back by it) and is tried again next run
        failed.add(n.id);
        _problems.add('${n.id}: ${_why(r.error!)}');
      } else if (r.value != null) {
        put++;
        noteFiles[n.id] = r.value!.name;
        nextPublished['n:${n.id}'] = {'v': n.version, 'f': r.value!.name, 'h': ?r.value!.hash, if (blobRefs[n.id] != null) 'b': blobRefs[n.id], if (soundApart && recorded.contains(n.id)) 's': false};
      }
    }
    if (tree != null) nextPublished['p:folders'] = {'m': tree.folders}; // (where the folders were, for moving one as a whole next time)
    // the graphs: one file each, written again when the graph was made again or renamed
    final graphFiles = <String, String>{};
    final failedGraphs = <String>{};
    for (final g in manifest.graphs) {
      if (stop?.call() ?? false) break;
      final have = published['g:${g.uid}'];
      final stamp = await library.graphStamp(g);
      if (have != null && have['v'] == stamp && have['f'] is String) {
        graphFiles[g.uid] = have['f'] as String;
        nextPublished['g:${g.uid}'] = have;
        continue;
      }
      try {
        final got = await library.graphFor(g.uid);
        if (got == null) {
          failedGraphs.add(g.uid); // (gone meanwhile)
          continue;
        }
        final name = _graphName(g.uid, g.at);
        final bytes = Uint8List.fromList(utf8.encode(got.payload));
        final h = await putShared(name, encrypted ? await packMessage(bytes) : bytes);
        put++;
        graphFiles[g.uid] = name;
        nextPublished['g:${g.uid}'] = {'v': stamp, 'f': name, 'h': ?h};
      } catch (e, st) {
        if (e is CloudAccountMissing) rethrow;
        _trace('publishing the graph ${g.uid}', e, st);
        failedGraphs.add(g.uid);
        _problems.add('${g.name}: ${_why(e)}');
      }
    }
    // the flashcards: a file for each deck (written again when its digest changes) and one for each picture (written once)
    final cardFiles = <String, String>{};
    final failedDecks = <String>{};
    for (final MapEntry(key: source, value: digest) in (manifest.cards ?? const <String, String>{}).entries) {
      if (stop?.call() ?? false) break;
      final have = published['k:$source'];
      if (have != null && have['v'] == digest && have['f'] is String) {
        cardFiles[source] = have['f'] as String;
        nextPublished['k:$source'] = have;
        continue;
      }
      try {
        final name = _deckName(source, digest);
        final bytes = Uint8List.fromList(utf8.encode(jsonEncode(await library.deckFor(source))));
        final h = await putShared(name, encrypted ? await packMessage(bytes) : bytes);
        put++;
        cardFiles[source] = name;
        nextPublished['k:$source'] = {'v': digest, 'f': name, 'h': ?h};
      } catch (e, st) {
        if (e is CloudAccountMissing) rethrow;
        _trace('publishing the cards of $source', e, st);
        failedDecks.add(source);
        _problems.add('${tr('Flashcards')}: ${_why(e)}');
      }
    }
    final cardPicFiles = <String, Map<String, Object?>>{};
    for (final id in manifest.cardPictures ?? const <String>[]) {
      if (stop?.call() ?? false) break;
      final have = published['q:$id'];
      if (have != null && have['f'] is String) {
        cardPicFiles[id] = have;
        nextPublished['q:$id'] = have;
        continue;
      }
      try {
        final p = await library.cards.picture(id);
        if (p == null) continue;
        final name = _cardPictureName(id);
        await folder.write('$dir/$name', await _wrap(p.png, '$dir/$name'));
        put++;
        cardPicFiles[id] = nextPublished['q:$id'] = {'f': name, 'w': p.width, 'h': p.height};
      } catch (e, st) {
        if (e is CloudAccountMissing) rethrow;
        _trace('publishing a card picture', e, st);
        _problems.add('${tr('Flashcards')}: ${_why(e)}');
      }
    }
    // the evidence of what is known: a file for each note that has rows (written again when its digest changes)
    final masteryFiles = <String, String>{};
    final failedMastery = <String>{};
    for (final MapEntry(key: noteId, value: digest) in (manifest.mastery ?? const <String, String>{}).entries) {
      if (stop?.call() ?? false) break;
      final have = published['m:$noteId'];
      final stamp = (await library.outgoing()).evidenceStamp(noteId, digest);
      if (have != null && have['v'] == stamp && have['f'] is String) {
        masteryFiles[noteId] = have['f'] as String;
        nextPublished['m:$noteId'] = have;
        continue;
      }
      try {
        final name = _masteryName(noteId, stamp);
        final bytes = Uint8List.fromList(utf8.encode(jsonEncode(await library.evidenceFor(noteId))));
        final h = await putShared(name, encrypted ? await packMessage(bytes) : bytes);
        put++;
        masteryFiles[noteId] = name;
        nextPublished['m:$noteId'] = {'v': stamp, 'f': name, 'h': ?h};
      } catch (e, st) {
        if (e is CloudAccountMissing) rethrow;
        _trace('publishing the evidence of $noteId', e, st);
        failedMastery.add(noteId);
        _problems.add('${tr('Flashcards')}: ${_why(e)}');
      }
    }
    // the changes of pages: a file for each note that has some
    final moveFiles = <String, String>{};
    final failedMoves = <String>{};
    for (final MapEntry(key: noteId, value: digest) in (manifest.moves ?? const <String, String>{}).entries) {
      if (stop?.call() ?? false) break;
      final have = published['v:$noteId'];
      if (have != null && have['v'] == digest && have['f'] is String) {
        moveFiles[noteId] = have['f'] as String;
        nextPublished['v:$noteId'] = have;
        continue;
      }
      try {
        final name = _movesName(noteId, digest);
        final bytes = Uint8List.fromList(utf8.encode(jsonEncode(await library.moves.rows(noteId))));
        final h = await putShared(name, encrypted ? await packMessage(bytes) : bytes);
        put++;
        moveFiles[noteId] = name;
        nextPublished['v:$noteId'] = {'v': digest, 'f': name, 'h': ?h};
      } catch (e, st) {
        if (e is CloudAccountMissing) rethrow;
        _trace('publishing the changes of pages of $noteId', e, st);
        failedMoves.add(noteId);
        _problems.add('${tr('Flashcards')}: ${_why(e)}');
      }
    }
    // the study content made by hand: a file for each group (written again when its digest changes)
    final learnFiles = <String, String>{};
    final failedLearn = <String>{};
    for (final MapEntry(key: grp, value: digest) in (manifest.learn ?? const <String, String>{}).entries) {
      if (stop?.call() ?? false) break;
      final have = published['l:$grp'];
      if (have != null && have['v'] == digest && have['f'] is String) {
        learnFiles[grp] = have['f'] as String;
        nextPublished['l:$grp'] = have;
        continue;
      }
      try {
        final name = _learnName(grp, digest);
        final bytes = Uint8List.fromList(utf8.encode(jsonEncode(await library.learnRowsFor(grp))));
        final h = await putShared(name, encrypted ? await packMessage(bytes) : bytes);
        put++;
        learnFiles[grp] = name;
        nextPublished['l:$grp'] = {'v': digest, 'f': name, 'h': ?h};
      } catch (e, st) {
        if (e is CloudAccountMissing) rethrow;
        _trace('publishing the study content of $grp', e, st);
        failedLearn.add(grp);
        _problems.add('${tr('Learning hub')}: ${_why(e)}');
      }
    }
    // the lecture recordings: a description for each note (written again when its digest changes) and, for each recording, one copy in the
    // folder's recordings directory (found there when another device put it up; written once otherwise, the marker last). What the manifest
    // points to is all there. A recording that was removed (not one this device merely lets go of) is taken out of the folder.
    final audioFiles = <String, Map<String, Object?>>{};
    final failedAudio = <String>{};
    final removals = <String, int>{
      for (final e in published.entries)
        if (e.key.startsWith('x:') && e.value['n'] is int) e.key.substring(2): e.value['n'] as int,
    };
    // (what this device put up or found up for a note, and is no longer in its recordings: gone for good, or only not held/shared here)
    Future<void> noteRemoved(String noteId, Object? before, Map<String, Map<String, Object?>> now) async {
      if (before is! Map) return;
      for (final e in before.entries) {
        final v = e.value;
        if (e.key is! String || now.containsKey(e.key) || v is! Map || v['f'] is! String || v['n'] is! int) continue;
        if (await library.audio.gone(noteId, e.key as String)) removals[v['f'] as String] = v['n'] as int;
      }
    }

    for (final MapEntry(key: noteId, value: digest) in (manifest.audio ?? const <String, String>{}).entries) {
      if (stop?.call() ?? false) break;
      final have = published['a:$noteId'];
      // (a new transcript or a corrected line writes the description again, under a new name; without one it is named as before)
      final transcript = manifest.transcripts?[noteId];
      final version = transcript == null ? digest : sha1.convert(utf8.encode('$digest|$transcript')).toString().substring(0, 20);
      if (have != null && have['v'] == version && have['f'] is String) {
        audioFiles[noteId] = {'f': have['f'], 'r': have['r'] ?? const {}};
        nextPublished['a:$noteId'] = have;
        continue;
      }
      try {
        final meta = await library.audio.meta(noteId);
        if (meta == null) {
          failedAudio.add(noteId);
          continue;
        }
        final before = published['a:$noteId']?['r'];
        final recs = <String, Map<String, Object?>>{
          if (before is Map)
            for (final e in before.entries)
              if (e.key is String && e.value is Map) e.key as String: (e.value as Map).cast<String, Object?>(),
        };
        final now = <String, Map<String, Object?>>{};
        var halted = false;
        for (final r in meta['rec'] as List) {
          final id = (r as Map)['id'] as String;
          final sha = r['sha'] as String, length = r['b'] as int;
          final name = _recordingName(noteId, id, sha);
          final have = recs[id];
          if (have != null && have['f'] == name && have['n'] is int) {
            now[id] = have;
            continue;
          }
          final file = await library.audio.fileOf(noteId, id);
          if (file == null) continue;
          final written = await _putRecording(file, name, sha, length, stop);
          if (written == null) {
            halted = true;
            break;
          }
          put += written;
          now[id] = {'f': name, 'n': piecesOf(length)};
        }
        if (halted) {
          failedAudio.add(noteId); // (stopped between two pieces: the next run writes it again)
          continue;
        }
        await noteRemoved(noteId, before, now);
        final name = _audioMetaName(noteId, version);
        final body = Uint8List.fromList(utf8.encode(jsonEncode({'rec': [for (final r in meta['rec'] as List) if (now.containsKey((r as Map)['id'])) r], 'marks': meta['marks']})));
        final h = await putShared(name, encrypted ? await packMessage(body) : body);
        put++;
        audioFiles[noteId] = {'f': name, 'r': now};
        nextPublished['a:$noteId'] = {'v': version, 'f': name, 'r': now, 'h': ?h};
      } catch (e, st) {
        if (e is CloudAccountMissing) rethrow;
        _trace('publishing the recordings of $noteId', e, st);
        failedAudio.add(noteId);
        _problems.add('${tr('Recording while you write')}: ${_why(e)}');
      }
    }
    // notes that have no recording to tell of any more: what they had up there goes if the recordings were removed (a locked note's stay)
    for (final e in published.entries) {
      if (!e.key.startsWith('a:') || (manifest.audio?.containsKey(e.key.substring(2)) ?? false) || (stop?.call() ?? false)) continue;
      try {
        await noteRemoved(e.key.substring(2), e.value['r'], const {});
      } catch (err) {
        if (err is CloudAccountMissing) rethrow;
      }
    }
    if (removals.isNotEmpty) {
      final names = removals.keys.toList();
      final done = await _pool(names, (name) => _deleteRecording(name, removals[name]!));
      for (var i = 0; i < names.length; i++) {
        final result = done[i];
        if (result?.error != null) {
          _problems.add('${tr('Recording while you write')}: ${_why(result!.error!)}');
          nextPublished['x:${names[i]}'] = {'n': removals[names[i]]}; // (taken away by the next run)
        } else if (result == null) {
          nextPublished['x:${names[i]}'] = {'n': removals[names[i]]};
        } else {
          put++;
        }
      }
    }
    final images = <String, ({String file, String ext})>{};
    for (final f in manifest.folders) {
      final have = published['i:${f.id}'];
      if (have != null && have['v'] == f.updatedAt) {
        if (have['f'] is String) images[f.id] = (file: have['f'] as String, ext: have['e'] as String? ?? 'png');
        nextPublished['i:${f.id}'] = have;
        continue;
      }
      try {
        final image = await library.folderImage(f.id);
        if (image == null) {
          nextPublished['i:${f.id}'] = {'v': f.updatedAt};
          continue;
        }
        final name = _imageName(f.id, f.updatedAt, image.ext);
        final h = await putShared(name, image.bytes);
        put++;
        images[f.id] = (file: name, ext: image.ext);
        nextPublished['i:${f.id}'] = {'v': f.updatedAt, 'f': name, 'e': image.ext, 'h': ?h};
      } catch (e) {
        if (e is CloudAccountMissing) rethrow;
        _problems.add('${f.name}: ${_why(e)}');
      }
    }

    // the manifest comes last: what it points to is all there
    blobRefs.removeWhere((id, _) => !noteFiles.containsKey(id)); // (a note that is not in the manifest keeps nothing up there)
    for (final refs in blobRefs.values) {
      for (final ref in refs.values) {
        nextPublished['b:${ref['f']}'] = const {};
      }
    }
    // what a reader checks a shared file against: the hash of the bytes as this device stored them
    final hashes = <String, String>{
      if (_shared)
        for (final e in nextPublished.entries)
          if (e.value['f'] is String && e.value['h'] is String) e.value['f'] as String: e.value['h'] as String,
    };
    final outSettings = encrypted
        ? manifest.settings
        : [
            for (final s in manifest.settings)
              s.key == 'native_shares'
                  ? SyncSettingValue(s.key, stripNativeShareSecrets(s.value), s.at, hlc: s.hlc)
                  : s,
          ];
    final body = <String, Object?>{
      'v': _shared ? sharedFormatVersion : (blobRefs.isEmpty ? formatVersion : blobFormatVersion),
      'device': deviceId,
      'name': deviceName,
      if (library.carriesLocks) 'locks': SealedLock.versionAad,
      if (encrypted && book != null) 'devices': [for (final d in book!.published) d.toJson()],
      'm': (encrypted && failed.isEmpty && failedGraphs.isEmpty && failedDecks.isEmpty && failedMastery.isEmpty && failedMoves.isEmpty && failedLearn.isEmpty && failedAudio.isEmpty ? manifest : SyncManifest(manifest.folders, [for (final n in manifest.notes) if (!failed.contains(n.id)) n], outSettings, manifest.tombs,
                      lockedNotes: [for (final n in manifest.lockedNotes) if (!failed.contains(n.id)) n],
                      graphs: [
                        for (final g in manifest.graphs)
                          if (!failedGraphs.contains(g.uid)) g,
                      ],
                      cards: manifest.cards == null ? null : {for (final e in manifest.cards!.entries) if (!failedDecks.contains(e.key)) e.key: e.value},
                      cardPictures: manifest.cardPictures,
                      mastery: manifest.mastery == null ? null : {for (final e in manifest.mastery!.entries) if (!failedMastery.contains(e.key)) e.key: e.value},
                      moves: manifest.moves == null ? null : {for (final e in manifest.moves!.entries) if (!failedMoves.contains(e.key)) e.key: e.value},
                      learn: manifest.learn == null ? null : {for (final e in manifest.learn!.entries) if (!failedLearn.contains(e.key)) e.key: e.value},
                      audio: manifest.audio == null ? null : {for (final e in manifest.audio!.entries) if (!failedAudio.contains(e.key)) e.key: e.value},
                      transcripts: manifest.transcripts == null ? null : {for (final e in manifest.transcripts!.entries) if (!failedAudio.contains(e.key)) e.key: e.value})).toJson(),
      'notes': noteFiles,
      if (graphFiles.isNotEmpty) 'graphs': graphFiles,
      if (cardFiles.isNotEmpty) 'cardFiles': cardFiles,
      if (cardPicFiles.isNotEmpty) 'cardPicFiles': cardPicFiles,
      if (masteryFiles.isNotEmpty) 'masteryFiles': masteryFiles,
      if (moveFiles.isNotEmpty) 'moveFiles': moveFiles,
      if (learnFiles.isNotEmpty) 'learnFiles': learnFiles,
      if (audioFiles.isNotEmpty) 'audioFiles': {for (final e in audioFiles.entries) e.key: {'f': e.value['f'], 'r': (e.value['r'] as Map).keys.toList()}},
      if (blobRefs.isNotEmpty) 'blobs': blobRefs,
      if (hashes.isNotEmpty) 'hashes': hashes,
      'images': {for (final e in images.entries) e.key: {'f': e.value.file, 'e': e.value.ext}},
    };
    final text = jsonEncode(body);
    final hash = sha256.convert(utf8.encode(text)).toString();
    if (put > 0 || await settings.get('$keyPrefix$_kPublishedHash') != hash) {
      // (sealed, it is compressed first, as a sealed file cannot be; a plain one stays JSON that can be read anywhere)
      final bytes = Uint8List.fromList(utf8.encode(text));
      await folder.write('$dir/${_manifestName(encrypted)}', await _wrap(encrypted ? await packMessage(bytes) : bytes, '$dir/${_manifestName(encrypted)}'));
      put++;
    }
    if (_shared) {
      // The shared files are written over, so nothing is listed to find old ones: a file goes when its item is gone from the library (or
      // has a file of another name now: a picture of another kind), and is looked for by name. What could not be removed is tried again.
      final present = {
        for (final n in manifest.allNotes) 'n:${n.id}',
        for (final g in manifest.graphs) 'g:${g.uid}',
        for (final k in manifest.cards?.keys ?? const <String>[]) 'k:$k',
        for (final k in manifest.mastery?.keys ?? const <String>[]) 'm:$k',
        for (final k in manifest.moves?.keys ?? const <String>[]) 'v:$k',
        for (final k in manifest.learn?.keys ?? const <String>[]) 'l:$k',
        for (final k in manifest.audio?.keys ?? const <String>[]) 'a:$k',
        for (final f in manifest.folders) 'i:${f.id}',
      };
      final live = {for (final e in nextPublished.values) if (e['f'] is String) e['f'] as String};
      final gone = <String>{};
      for (final e in before.entries) {
        final f = e.value['f'];
        if (f is! String || live.contains(f) || vacated.contains(f)) continue;
        if (!f.startsWith('$syncDir/')) {
          // A readable file goes with its note, or when moving it failed. Not just because this device's claim is now another path: the
          // device that renamed the note moved the file, and the old name may by now be another note's.
          if (e.key.startsWith('d:') || (e.key.startsWith('n:') && (!present.contains(e.key) || movesFailed.contains(f)))) gone.add(f);
          continue;
        }
        if (e.key.startsWith('d:')) {
          gone.add(f); // (could not be removed before)
        } else if (RegExp(r'^[ngkmlai]:').hasMatch(e.key) && (!present.contains(e.key) || nextPublished[e.key] != null)) {
          gone.add(f);
        }
      }
      final removed = await _pool(gone.toList(), (path) => folder.delete(path));
      final goneList = gone.toList();
      final left = <String>{};
      for (var i = 0; i < goneList.length; i++) {
        if (removed[i]?.error is CloudAccountMissing) throw removed[i]!.error!;
        if (removed[i]?.error != null) {
          _problems.add(_why(removed[i]!.error!));
          nextPublished['d:${goneList[i]}'] = {'f': goneList[i]};
        } else if (!goneList[i].startsWith('$syncDir/')) {
          left.add(goneList[i]);
        }
      }
      // the directories the notes left (moved, deleted, locked or put in the trash) and the ones above them, when nothing is in them any more
      if (tree != null && !(stop?.call() ?? false)) {
        await _removeEmptyDirs({for (final f in [...vacated, ...left]) if (!f.startsWith('$syncDir/')) _dirOf(f)}, _mappedDirs(tree));
      }
    }
    await settings.set('$keyPrefix$_kPublished', jsonEncode(nextPublished));
    await settings.set('$keyPrefix$_kPublishedMode', where);
    await settings.set('$keyPrefix$_kPublishedHash', hash);
    if (_shared && !(stop?.call() ?? false)) await _cleanOldKind();

    if (_shared) {
      // What is this device's own - the big files of notes and the card pictures here, and the recordings (the folder's) - is named by
      // what is in it and written once, so it is only looked for when what is referenced changed since the last look (or an upload that
      // was cut left something to find).
      final mine = {
        for (final r in blobRefs.values) for (final ref in r.values) '$dir/${ref['f']}',
        for (final p in cardPicFiles.values) '$dir/${p['f']}',
      }.toList()
        ..sort();
      final audioUp = audioFiles.isNotEmpty || published.keys.any((k) => k.startsWith('a:') || k.startsWith('x:')) || (await _orphans()).isNotEmpty;
      final stamp = sha256.convert(utf8.encode('${mine.join('|')}#${audioUp ? 1 : 0}')).toString();
      if (await settings.get('$keyPrefix$_kSweptBlobs') != stamp || removals.isNotEmpty || (await _orphans()).isNotEmpty) {
        try {
          final cardsUp = cardPicFiles.isNotEmpty || published.keys.any((k) => k.startsWith('q:'));
          final places = [
            '$dir/b',
            if (cardsUp) '$dir/q',
            if (audioUp) _recordingDir,
          ];
          final listed = [
            for (var i = 0; i < places.length; i += 4)
              ...await Future.wait([for (final place in places.skip(i).take(4)) folder.list(place).then((names) => [for (final name in names) '$place/$name'])]),
          ];
          final keep = mine.toSet();
          final stale = [for (final names in listed) for (final name in names) if (!name.startsWith('$_recordingDir/') && !keep.contains(name)) name];
          final deleted = await _pool(stale, (name) => folder.delete(name));
          var clean = true;
          for (final d in deleted) {
            if (d?.error != null) {
              clean = false;
              _problems.add(_why(d!.error!)); // (a file that stays is taken away by a later run)
            }
          }
          if (audioUp) await _sweepRecordings([for (final names in listed) for (final name in names) if (name.startsWith('$_recordingDir/')) name]);
          if (clean) await settings.set('$keyPrefix$_kSweptBlobs', stamp);
        } catch (e) {
          if (e is CloudAccountMissing) rethrow;
          _problems.add(_why(e));
        }
      }
      await _migrate();
    }

    // files no manifest points to any more (older versions, deleted notes). Only looked for when something was written: the folder is
    // listed then, and an idle run - most of them - asks for nothing but the manifests of the others.
    if (put > 0 && !_shared) {
      final keep = {...noteFiles.values, ...graphFiles.values, ...cardFiles.values, ...masteryFiles.values, ...moveFiles.values, ...learnFiles.values,
        for (final a in audioFiles.values) a['f'] as String,
        for (final p in cardPicFiles.values) p['f'] as String,
        ...images.values.map((i) => i.file),
        for (final refs in blobRefs.values) for (final ref in refs.values) ref['f'] as String,};
      // (the folders of cards only where there are or were cards; at most four listed at once)
      final cardsUp = cardFiles.isNotEmpty || cardPicFiles.isNotEmpty || published.keys.any((k) => k.startsWith('k:') || k.startsWith('q:'));
      final masteryUp = masteryFiles.isNotEmpty || moveFiles.isNotEmpty || published.keys.any((k) => k.startsWith('m:') || k.startsWith('v:'));
      final learnUp = learnFiles.isNotEmpty || published.keys.any((k) => k.startsWith('l:'));
      // (and those of recordings only where there are or were recordings)
      final audioUp = audioFiles.isNotEmpty || published.keys.any((k) => k.startsWith('a:') || k.startsWith('x:')) || (await _orphans()).isNotEmpty;
      final subs = ['n', 'f', 'g', 'b', if (cardsUp) ...['k', 'q'], if (masteryUp) 'm', if (learnUp) 'l', if (audioUp) 'a'];
      // (the recordings directory is the folder's, not this device's: it is listed with the others, at most four at once)
      final places = [for (final sub in subs) '$dir/$sub', if (audioUp) _recordingDir];
      final listed = [
        for (var i = 0; i < places.length; i += 4)
          ...await Future.wait([for (final place in places.skip(i).take(4)) folder.list(place).then((names) => [for (final name in names) '$place/$name'])]),
      ];
      final mine = {for (final k in keep) '$dir/$k'};
      final stale = [for (final names in listed) for (final name in names) if (!name.startsWith('$_recordingDir/') && !mine.contains(name)) name];
      final deleted = await _pool(stale, (name) => folder.delete(name));
      for (final d in deleted) {
        if (d?.error != null) _problems.add(_why(d!.error!)); // (a file that stays is taken away by the next run)
      }
      if (audioUp) await _sweepRecordings([for (final names in listed) for (final name in names) if (name.startsWith('$_recordingDir/')) name]);
    }
    return put;
  }

  /// The readable tree of the library: where each note that is not locked or in the trash goes (a note that is only listed here is left out,
  /// its title is not known: devices that know it and devices that do not would otherwise work out other names).
  Future<ReadablePaths> _readableTree(SyncManifest manifest) async {
    final stubs = await library.stubIds();
    return ReadablePaths.compute(folders: manifest.folders, notes: [for (final n in manifest.allNotes) if (!stubs.contains(n.id)) n], titles: await library.noteTitles());
  }

  /// The notes whose file was changed outside the app and not taken in yet, and the ETags the files of the readable tree had in the scan
  /// that found that (both from the last run's intake; empty when it did not run). A deferred note is not written or moved: the outside
  /// change would be written over before the next scan could take it in. A file whose ETag is known is replaced only if it still has it.
  Set<String> _deferred = {};
  Map<String, String?> _etags = {};

  /// Looks for what was done to the readable tree outside the app and takes it in (see [OutsideIntake]). The claims are what the manifests
  /// of all the devices (and this device's own last publish) say about where each note is and what its file looked like.
  Future<IntakeResult> _takeOutside(Map<String, _Theirs?> read) async {
    final manifest = await library.manifest();
    final tree = await _readableTree(manifest);
    final published = await _readPublished();
    for (final e in _adopted.entries) {
      published[e.key] = e.value;
    }
    final byNote = <String, List<({int version, String path, String? hash})>>{};
    final own = <String, int>{};
    for (final e in published.entries) {
      final f = e.value['f'], v = e.value['v'];
      if (!e.key.startsWith('n:') || f is! String || v is! int) continue;
      final id = e.key.substring(2);
      own[id] = v;
      (byNote[id] ??= []).add((version: v, path: f, hash: e.value['h'] as String?));
    }
    for (final d in _others) {
      // (a manifest that cannot be read leaves claims out: nothing is judged then)
      final theirs = read[d.id] ?? await _readManifest(d.id);
      if (theirs == null || !theirs.rooted) continue;
      for (final n in theirs.manifest.allNotes) {
        final f = theirs.notes[n.id];
        if (f != null) (byNote[n.id] ??= []).add((version: n.version, path: f, hash: theirs.hashes[f]));
      }
    }
    final claims = <String, NoteClaim>{};
    final ignore = {for (final n in manifest.allNotes) if (n.locked || n.deletedAt != null) n.id};
    for (final e in byNote.entries) {
      final list = e.value;
      var newest = list.first;
      for (final c in list) {
        if (Hlc.compare(c.version, newest.version) > 0) newest = c;
      }
      if (newest.path.startsWith('$syncDir/')) {
        ignore.add(e.key); // (in the trash or locked on the device that changed it last: its old readable file is on its way out)
        continue;
      }
      claims[e.key] = NoteClaim(
        newest.path,
        {for (final c in list) ?c.hash},
        otherPaths: {for (final c in list) if (c.path != newest.path && !c.path.startsWith('$syncDir/')) c.path},
      );
    }
    final intake = OutsideIntake(
      folder: folder,
      library: library,
      settings: settings,
      stateKey: '$keyPrefix$_kOutside',
      place: place,
      confirmBulkDelete: confirmBulkDelete,
      from: folder.label,
    );
    return intake.run(claims: claims, ignoreIds: ignore, published: own, folders: tree.folders, titlePath: tree.notes);
  }

  /// Moves the files of the notes whose place in the readable [tree] is not the one this device last published them at (a title or folder
  /// was changed, or the note was locked, put in the trash or taken out again), and notes the new place in [published]. A whole folder that
  /// moved is one directory move ([ReadablePaths.planMoves]); a note the cloud service no longer has at its old place (another device moved it
  /// first) is no error. Returns the old places that were left ([vacated]) and those of notes whose move failed ([failed]: the note is
  /// written at its new place and the old file taken away).
  Future<({Set<String> vacated, Set<String> failed})> _moveNotes(Map<String, Map<String, Object?>> published, ReadablePaths tree, Set<String> ids, [Set<String> hold = const {}]) async {
    bool inSync(String f) => f.startsWith('$syncDir/');
    final oldFolders = <String, String>{};
    if (published['p:folders']?['m'] case final Map m) {
      for (final e in m.entries) {
        if (e.key is String && e.value is String) oldFolders[e.key as String] = e.value as String;
      }
    }
    final beforeNotes = <String, String>{}, afterNotes = <String, String>{}, wanted = <String, String>{};
    final toHidden = <PathMove>[], toReadable = <PathMove>[];
    for (final e in published.entries) {
      if (!e.key.startsWith('n:')) continue;
      final id = e.key.substring(2), f = e.value['f'];
      if (f is! String) continue;
      final want = _noteName(id, 0, tree: tree);
      if (!inSync(f)) {
        beforeNotes[id] = f; // (also a note that is gone: its file is not moved, so a folder with it is not moved as a whole)
        if (ids.contains(id) && !inSync(want)) afterNotes[id] = want;
      }
      if (!ids.contains(id)) continue;
      wanted[id] = want;
      if (f == want) continue;
      if (inSync(f) && !inSync(want)) {
        toReadable.add(PathMove(f, want, id: id));
      } else if (!inSync(f) && inSync(want)) {
        toHidden.add(PathMove(f, want, id: id));
      }
    }
    final plan = ReadablePaths.planMoves(ReadablePaths(beforeNotes, oldFolders), ReadablePaths(afterNotes, tree.folders));
    if (plan.isEmpty && toHidden.isEmpty && toReadable.isEmpty) return (vacated: <String>{}, failed: <String>{});

    final bad = <String>{};
    final touched = <String>{};
    Future<void> go(PathMove m, Iterable<String> ids) async {
      if (!m.isDirectory && hold.contains(m.id)) return; // (its file was changed outside: not touched until that is taken in)
      touched.addAll(ids);
      try {
        await folder.move(m.from, m.to);
      } catch (e) {
        if (e is CloudAccountMissing) rethrow;
        _problems.add(_why(e));
        bad.addAll(ids);
      }
    }

    for (final m in toHidden) {
      await go(m, [m.id]);
    }
    for (final m in plan) {
      if (!m.isDirectory) {
        await go(m, [m.id]);
        continue;
      }
      final under = [for (final e in beforeNotes.entries) if (e.value.startsWith('${m.from}/')) e.key];
      // (a directory that is already there at the target - another device made it - is not replaced as a whole: its files are moved one by one)
      var occupied = false;
      try {
        occupied = (await folder.list(m.to)).isNotEmpty;
      } catch (e) {
        if (e is CloudAccountMissing) rethrow;
      }
      if (!occupied) {
        await go(m, under);
      } else {
        for (final id in under) {
          await go(PathMove(beforeNotes[id]!, '${m.to}${beforeNotes[id]!.substring(m.from.length)}', id: id), [id]);
        }
      }
    }
    for (final m in toReadable) {
      await go(m, [m.id]);
    }

    final vacated = <String>{}, failed = <String>{};
    for (final id in touched) {
      final have = published['n:$id']!;
      final old = have['f'] as String;
      if (bad.contains(id)) {
        failed.add(old);
        continue;
      }
      vacated.add(old);
      published['n:$id'] = {...have, 'f': wanted[id]!};
    }
    return (vacated: vacated, failed: failed);
  }

  static String _dirOf(String path) {
    final i = path.lastIndexOf('/');
    return i < 0 ? '' : path.substring(0, i);
  }

  /// The directories the library puts a note in, and the ones above them: they are never taken away, empty or not.
  Set<String> _mappedDirs(ReadablePaths tree) {
    final out = <String>{};
    void add(String dir) {
      for (var d = dir; d.isNotEmpty && out.add(d); d = _dirOf(d)) {}
    }

    for (final path in tree.notes.values) {
      add(_dirOf(path));
    }
    return out;
  }

  /// Takes away the directories in [dirs], and those above them, that have nothing in them (the files that notes were moved or removed
  /// from leave their directory behind). Never the root, never [syncDir], never one in [keep] (where the library puts a note).
  ///
  /// A directory is removed only when the service lists nothing at all in it (a file somebody put there, a directory below it: all count) and
  /// only if it still is the directory that was listed ([ConditionalFolder.deleteIfMatch], the ETag of the directory the listing gave): on
  /// WebDAV removing a directory removes what is below it, so a file that another device writes into it at that moment must not be lost
  /// with it, and a directory that changed since the listing is refused and left. A service that cannot list directories ([CloudFolder.stamps]
  /// null) or cannot remove one conditionally gets no removal at all, and a request that fails is no problem for the run: the directory stays
  /// (nothing is reported, and nothing in the folder is lost by it).
  ///
  /// This does not disturb the scan of outside changes ([OutsideIntake]): it keeps files and the stamps of directories, and a directory that
  /// is gone is not a change of a file; the stamp of its parent changed, so the parent is looked at again.
  Future<void> _removeEmptyDirs(Iterable<String> dirs, Set<String> keep) async {
    final all = <String>{};
    for (final d in dirs) {
      for (var p = d; p.isNotEmpty && p != syncDir; p = _dirOf(p)) {
        all.add(p);
      }
    }
    final order = [for (final d in all) if (!keep.contains(d)) d]..sort((x, y) => '/'.allMatches(y).length.compareTo('/'.allMatches(x).length));
    final f = folder;
    if (order.isEmpty || f is! ConditionalFolder) return;
    for (final dir in order) {
      try {
        final seen = await folder.stamps(dir);
        if (seen == null) return; // (the service cannot say what is in a directory)
        final etag = seen[''];
        if (etag == null || seen.length > 1) continue; // (not there, or something is in it)
        await (f as ConditionalFolder).deleteIfMatch(dir, etag);
      } on CloudAccountMissing {
        rethrow;
      } catch (e) {
        debugPrint('[cloud] a directory was not removed ($dir): $e');
      }
    }
  }

  /// Whether [path] may be taken away by [_cleanOldKind]: a note file of the readable tree, or a shared file of one of the sync's own
  /// directories. Never a manifest, the recordings, the files of a device, or what belongs to the cloud sign-in.
  bool _cleanable(String path) {
    final parts = path.split('/');
    if (path.isEmpty || path.contains('\\') || parts.any((s) => s.isEmpty || s == '.' || s == '..')) return false;
    if (parts.first == syncDir) return parts.length >= 3 && const {'n', 'g', 'k', 'm', 'l', 'a', 'f'}.contains(parts[1]);
    if (!isNoteFilePath(path)) return false;
    return parts.first != _recordingDirFor(false) && parts.first != _recordingDirFor(true) && !RegExp(r'^x[0-9a-f]{20}$').hasMatch(parts.first);
  }

  /// After the kind of files was changed on this device (plain notes and sealed files): takes away what the kind it left has put in the folder,
  /// as far as the manifests of the devices (this one's and the others', as they are up there) and what this device itself had published say.
  /// A file is removed only while it still is what was written (the hash the manifest says), so a file that was changed outside the app since
  /// stays, and is told to the person once. The manifests, big files and card pictures of the old kind go last, once the files are gone, so
  /// that a run that was cut is done again by the next one (nothing is done twice that matters: a file that is gone is no error).
  ///
  /// A device that has not heard of the change yet and writes files of the old kind again does the same itself when it learns of it: this runs
  /// once on each device after its own switch, so the tree does not come back for good. The folder of the cloud sign-in (`_profile`) and files
  /// nobody claims are never touched.
  Future<void> _cleanOldKind() async {
    final text = await settings.get('$keyPrefix$_kSwitch');
    if (text == null || text.isEmpty) return;
    final Map<String, Object?> plan;
    try {
      plan = (jsonDecode(text) as Map).cast<String, Object?>();
    } catch (_) {
      await settings.set('$keyPrefix$_kSwitch', '');
      return;
    }
    final oldSealed = plan['old'] == 'enc';
    if (oldSealed == encrypted) {
      await settings.set('$keyPrefix$_kSwitch', ''); // (switched back before this ran: that kind is the one in use)
      return;
    }
    final claims = <String, Set<String>>{};
    if (plan['claims'] is Map) {
      for (final e in (plan['claims'] as Map).entries) {
        if (e.key is String && e.value is String) (claims[e.key as String] ??= {}).add(e.value as String);
      }
    }
    final deviceDirs = <String>{};
    final oldManifests = <_Theirs>[];
    var complete = true;
    for (final id in [deviceId, for (final d in _others) d.id]) {
      try {
        final t = await _readManifest(id, kinds: [oldSealed]);
        if (t == null) continue;
        if (!t.rooted || !t.dir.startsWith('$syncDir/')) continue; // (a manifest of the older layout: not this layout's files)
        deviceDirs.add(t.dir);
        oldManifests.add(t);
        for (final e in t.hashes.entries) {
          (claims[e.key] ??= {}).add(e.value);
        }
      } on CloudAccountMissing {
        rethrow;
      } catch (e) {
        complete = false; // (its files stay, and are looked for again)
        _problems.add(_why(e));
      }
    }
    var changedOutside = 0, errors = 0;
    final removedDirs = <String>{};
    // the lecture recordings of the old kind, before the files that say where they are (their descriptions) go
    final kept = <String>{};
    try {
      final done = await _cleanOldRecordings(oldManifests, claims, oldSealed, kept);
      errors += done.errors;
      if (done.kept) complete = false;
      removedDirs.addAll(done.dirs);
    } on CloudAccountMissing {
      rethrow;
    } catch (e) {
      errors++;
      _problems.add(_why(e));
    }
    final paths = [for (final p in claims.keys) if (_cleanable(p) && !kept.contains(p)) p];
    final results = await _pool(paths, (path) async {
      final raw = await folder.read(path);
      if (raw == null) return 0;
      if (!claims[path]!.contains(await _hashOf(raw))) return 1; // (not what was written: left)
      await folder.delete(path);
      return 2;
    });
    for (var i = 0; i < paths.length; i++) {
      final r = results[i];
      if (r?.error is CloudAccountMissing) throw r!.error!;
      if (r == null || r.error != null) {
        errors++;
        if (r?.error != null) _problems.add(_why(r!.error!));
      } else if (r.value == 1) {
        changedOutside++;
      } else if (r.value == 2 && !paths[i].startsWith('$syncDir/')) {
        removedDirs.add(_dirOf(paths[i]));
      }
    }
    if (errors == 0 && complete) {
      try {
        for (final dir in deviceDirs) {
          await folder.delete('$dir/${_manifestName(oldSealed)}');
          await _removeSubs(dir, ['b', 'q']);
        }
      } catch (e) {
        if (e is CloudAccountMissing) rethrow;
        errors++;
        _problems.add(_why(e));
      }
    }
    await _removeEmptyDirs({...removedDirs, ...deviceDirs}, const {});
    if (changedOutside > 0) {
      _problems.add(trCount(
        changedOutside,
        'One file of the earlier kind of sync files was left in the cloud folder, because it was changed outside Notation. Delete it there if you do not need it.',
        '{n} files of the earlier kind of sync files were left in the cloud folder, because they were changed outside Notation. Delete them there if you do not need them.',
      ));
    }
    if (errors == 0 && complete) {
      await settings.set('$keyPrefix$_kSwitch', '');
      await settings.set('$keyPrefix$_kOutside', ''); // (what the scan saw of the readable tree is not true any more)
    }
  }

  /// The lecture recordings of the old kind (see [_cleanOldKind]): a recording is the one a description in a manifest of the old kind names
  /// (the description is read only while it still has the hash the manifest claims, and the name of the recording is worked out from what it
  /// says: the note, the recording and its SHA-256, so it is the recording that was claimed and nothing else in the directory). It goes only
  /// when (a) its marker, if it still is there, says the SHA-256, length and number of pieces of the description, and (b) the recording is
  /// whole in the new kind as well: a device that lacks the file (not taken in yet, or not shared there) cannot have put it up, and until
  /// some device has, the old copy may be the only one. Then the description stays too (in [kept], the path of it) and so do the old
  /// manifests, and the next run looks again. A recording that was cut while it was taken away (marker gone, pieces left) is finished by
  /// the next run, the description being still there. Pieces without a marker that nothing claims are never touched here.
  Future<({int errors, bool kept, Set<String> dirs})> _cleanOldRecordings(List<_Theirs> manifests, Map<String, Set<String>> claims, bool oldSealed, Set<String> kept) async {
    final doomed = <String, int>{}; // old name -> number of pieces
    final owner = <String, Set<String>>{}; // old name -> the descriptions that name it
    var errors = 0;
    for (final t in manifests) {
      for (final MapEntry(key: noteId, value: files) in t.audioFiles.entries) {
        if (files.recordings.isEmpty) continue;
        final String path;
        try {
          path = _refPath(t, files.file);
        } on StateError {
          continue; // (a name that is not one of the sync's own)
        }
        if (!_cleanable(path)) continue;
        final raw = await folder.read(path);
        if (raw == null || !(claims[path]?.contains(await _hashOf(raw)) ?? false)) continue; // (not what the manifest claims: nothing is known of its recordings)
        final Object? desc;
        try {
          final plain = await _unwrap(raw, path, sealed: oldSealed);
          desc = jsonDecode(utf8.decode(oldSealed ? await unpackMessage(plain) : plain));
        } on CloudAccountMissing {
          rethrow;
        } catch (_) {
          continue;
        }
        for (final r in desc is Map && desc['rec'] is List ? (desc['rec'] as List).whereType<Map>() : const <Map>[]) {
          final id = r['id'], sha = r['sha'], length = r['b'];
          if (id is! String || sha is! String || length is! int || length <= 0 || !files.recordings.contains(id)) continue;
          final pieces = piecesOf(length);
          if (pieces > maxAudioPieces) continue;
          final old = _recordingNameIn(oldSealed, noteId, id, sha);
          if (doomed.containsKey(old)) {
            owner[old]!.add(path);
            continue;
          }
          try {
            // (a marker that is there must be the claimed recording's; one that is gone is what a cut removal leaves)
            final marker = await folder.read('$old.i');
            if (marker != null && !await _recordingUp(old, sealed: oldSealed, sha: sha, length: length, pieces: pieces)) continue;
            if (!await _recordingUp(_recordingNameIn(encrypted, noteId, id, sha), sealed: encrypted, sha: sha, length: length, pieces: pieces)) {
              kept.add(path); // (not up in the new kind yet: the old copy stays, and so does what names it)
              continue;
            }
            doomed[old] = pieces;
            owner[old] = {path};
          } on CloudAccountMissing {
            rethrow;
          } catch (e) {
            errors++;
            kept.add(path);
            _problems.add('${tr('Recording while you write')}: ${_why(e)}');
          }
        }
      }
    }
    final names = doomed.keys.toList();
    final results = await _pool(names, (name) => _deleteRecording(name, doomed[name]!));
    for (var i = 0; i < names.length; i++) {
      final r = results[i];
      if (r?.error is CloudAccountMissing) throw r!.error!;
      if (r == null || r.error != null) {
        errors++;
        kept.addAll(owner[names[i]]!);
        if (r?.error != null) _problems.add('${tr('Recording while you write')}: ${_why(r!.error!)}');
      }
    }
    return (errors: errors, kept: kept.isNotEmpty, dirs: {if (names.isNotEmpty) _recordingDirFor(oldSealed)});
  }

  /// How long a recording that has pieces but no marker is left alone before it is taken away: the device that is writing it may be
  /// slow, or the connection may be down for a while.
  final Duration orphanGrace;

  /// What time it is (a test sets it).
  final DateTime Function() clock;

  static const _kOrphans = 'cloud_audio_orphans';

  /// Takes out of the recordings directory what an upload that was cut left: pieces of a recording that has no marker. They are noted the
  /// first time they are seen and taken away when they are still there, still without a marker, after [orphanGrace] (the device that
  /// writes the recording gets that long to finish it). A recording with a marker is whole and is never touched here: it goes only when the
  /// recording is removed (see [_deleteRecording]).
  Future<Map<String, int>> _orphans() async {
    try {
      final text = await settings.get('$keyPrefix$_kOrphans');
      if (text != null) return {for (final e in (jsonDecode(text) as Map).entries) if (e.key is String && e.value is int) e.key as String: e.value as int};
    } catch (_) {
      // not readable: nothing noted
    }
    return {};
  }

  /// Notes down that a recording was being written and the writing did not end: the next run that writes looks in the recordings
  /// directory for what it left (and does so only because of this, when nothing else says there are recordings).
  Future<void> _noteOrphan(String name) async {
    final seen = await _orphans();
    seen.putIfAbsent(name, () => clock().millisecondsSinceEpoch);
    await settings.set('$keyPrefix$_kOrphans', jsonEncode(seen));
  }

  Future<void> _sweepRecordings(List<String> names) async {
    final groups = <String, List<String>>{};
    final marked = <String>{};
    for (final path in names) {
      final cut = path.lastIndexOf('.');
      if (cut < 0) continue;
      final base = path.substring(0, cut);
      (groups[base] ??= []).add(path);
      if (path.substring(cut + 1) == 'i') marked.add(base);
    }
    final seen = await _orphans();
    final now = clock().millisecondsSinceEpoch;
    final next = <String, int>{};
    final doomed = <String>[];
    for (final base in groups.keys) {
      if (marked.contains(base)) continue;
      final first = seen[base] ?? now;
      if (now - first >= orphanGrace.inMilliseconds) {
        doomed.addAll(groups[base]!);
      } else {
        next[base] = first;
      }
    }
    final deleted = await _pool(doomed, (path) => folder.delete(path));
    for (var i = 0; i < doomed.length; i++) {
      if (deleted[i]?.error != null) {
        _problems.add(_why(deleted[i]!.error!));
        final cut = doomed[i].lastIndexOf('.');
        next[doomed[i].substring(0, cut)] = seen[doomed[i].substring(0, cut)] ?? now; // (tried again by the next run)
      }
    }
    if (jsonEncode(next) != jsonEncode(seen)) await settings.set('$keyPrefix$_kOrphans', jsonEncode(next));
  }

  /// Removes what this device published in the kind of files that is not used any more. In the shared layout the shared files are left (the
  /// other devices use them, and one that is still in the old kind would find them gone); this device's manifest, big files and card
  /// pictures go.
  Future<void> _removeAll({required bool oldMode, bool learnUp = false}) async {
    final dir = _dirOfDevice(deviceId, oldMode);
    await folder.delete('$dir/${_manifestName(oldMode)}');
    final subs = _shared ? ['b', 'q'] : ['n', 'f', 'g', 'b', 'k', 'q', 'm', if (learnUp) 'l', 'a']; // (the recordings are the folder's: other devices use them)
    await _removeSubs(dir, subs);
  }

  Future<void> _removeSubs(String dir, List<String> subs) async {
    final listed = [
      for (var i = 0; i < subs.length; i += 4)
        ...await Future.wait([for (final sub in subs.skip(i).take(4)) folder.list('$dir/$sub').then((names) => [for (final name in names) '$sub/$name'])]),
    ];
    final results = await _pool([for (final names in listed) ...names], (name) => folder.delete('$dir/$name'));
    for (final r in results) {
      if (r?.error != null) throw r!.error!;
    }
  }

  /// Once for each place, after the first publish in the shared layout: what this device had put in the folder the way the apps before
  /// it did - a directory of its own at the top - is removed, and where its manifest was a stub is left that says a newer kind of files
  /// is used, so that an app that is not updated yet says "update the app" and does not find nothing and write its files there again.
  Future<void> _migrate() async {
    if (await settings.get('$keyPrefix$_kMigrated') == place) return;
    var stub = false;
    try {
      for (final enc in plainOnly ? [false] : [true, false]) {
        final old = dirOf(deviceId, encrypted: enc);
        final name = '$old/${_manifestName(enc)}';
        final raw = await folder.read(name);
        if (raw == null) continue;
        await _removeSubs(old, ['n', 'f', 'g', 'b', 'k', 'q', 'm', 'a']);
        await folder.delete(name);
        if (enc == encrypted) stub = true;
      }
      if (stub) {
        final name = '${dirOf(deviceId)}/${_manifestName(encrypted)}';
        final bytes = Uint8List.fromList(utf8.encode(jsonEncode({'v': sharedFormatVersion, 'device': deviceId, 'name': deviceName, 'moved': syncDir})));
        await folder.write(name, await _wrap(encrypted ? await packMessage(bytes) : bytes, name));
      }
      await settings.set('$keyPrefix$_kMigrated', place);
    } catch (e) {
      if (e is CloudAccountMissing) rethrow;
      _problems.add(_why(e)); // (the next run tries again)
    }
  }
}
