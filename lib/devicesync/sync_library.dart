import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint, mapEquals;
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/field_merge.dart';
import '../core/setting_policy.dart';
import '../core/setting_registry.dart';
import '../data/knowledge_repository.dart' show SavedGraph;
import '../data/automation_rules.dart';
import '../data/brush_library.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import '../data/note_file_service.dart';
import '../data/note_repository.dart';
import '../data/repo_write.dart';
import '../data/text_sources.dart' show foreignMarkPrefix;
import '../data/repo_changes.dart';
import '../core/lock_crypto.dart' show sameBytes;
import 'package:notation_content/data/safe_names.dart';
import '../lock/note_lock_service.dart' show NoteLockService;
import '../core/hlc.dart';
import 'page_move_merge.dart';
import '../data/page_move_repository.dart';
import 'note_merge.dart';
import 'sealed_lock.dart';
import 'sync_peers.dart';
import '../util/whole_number.dart';
import '../data/locked_study.dart';
import '../data/locked_outgoing.dart';
import '../core/quote_keys.dart';
import '../data/settings_repository.dart';
import '../graph/graph_model.dart' show GraphMode, KnowledgeGraph;
import '../l10n/language.dart';
import '../core/fsrs.dart';
import '../data/card_repository.dart';
import '../data/card_sync.dart';
import 'audio_sync.dart';
import '../data/learning_sync.dart';
import 'mastery_sync.dart';
import 'page_move_sync.dart';

/// The settings that travel between the devices of a profile: delegated to [SettingPolicy.isSynced] so sync and backup
/// policies stay defined in one place.
bool syncedSetting(String key) => SettingPolicy.isSynced(key);

class SyncFolder {
  final String id;
  final String? parentId;
  final String name;
  final int? color;
  final int sortOrder;
  final int updatedAt;

  /// The version of the folder that the sync compares (a hybrid logical clock, see [Hlc]); a device that sends only the time is taken to have
  /// the version of that time.
  final int hlc;

  const SyncFolder(this.id, this.parentId, this.name, this.color, this.sortOrder, this.updatedAt, {int? hlc}) : hlc = hlc ?? (updatedAt * Hlc.perMs);

  Map<String, Object?> toJson() => {'id': id, 'parent': parentId, 'name': name, 'color': color, 'sort': sortOrder, 'at': Hlc.ms(hlc), 'h': hlc};

  static SyncFolder fromJson(Map j) => SyncFolder(j['id'] as String, j['parent'] as String?, j['name'] as String, j['color'] as int?, (j['sort'] as int?) ?? 0, j['at'] as int,
      hlc: j['h'] is int ? j['h'] as int : null);

  bool sameAs(SyncFolder o) => parentId == o.parentId && name == o.name && color == o.color && sortOrder == o.sortOrder;
}

/// A note as the manifest tells of it: when its content was last edited ([version]) and where it is ([meta]: folder, star, trash).
///
/// Every version here is a hybrid logical clock value ([Hlc]). The manifest carries it as `h` (and the marks as `hb`, the ancestors as `ha`),
/// and also, for devices of an older version that know only times, as `v`, `b` and `a` in milliseconds ([Hlc.ms]). A line without `h` comes
/// from such a device: its times are taken as versions of that time ([Hlc.fromMs]) and [legacy] is set.
class SyncNote {
  final String id;
  final int version;
  final int created;
  final String? folderId;
  final bool favorite;
  final int? deletedAt;

  /// What the device that tells of the note last agreed about it with each other device (by device id): the version and the place
  /// both had then. A device that reads this learns what the other's note grew from - also when the two never agreed directly, as
  /// in a cloud folder, where each only reads what the other published, and not always before the other changes the note again.
  final Map<String, ({int version, String meta})> marks;

  /// The versions this one grew from, newest first (as far as the device that tells of it knows; see `sync_lineage`).
  final List<int> ancestors;

  /// Whether the note is locked on the device that tells of it: what comes of it is its sealed lock ([SealedLock]), never its content.
  final bool locked;

  /// The line came from a device that sends no hybrid logical clock (an older version): its note is compared by time, as it always was, and is
  /// never merged three ways.
  final bool legacy;

  const SyncNote(this.id, this.version, this.created, this.folderId, this.favorite, this.deletedAt,
      {this.marks = const {}, this.ancestors = const [], this.locked = false, this.legacy = false});

  SyncNote asLocked() => locked ? this : SyncNote(id, version, created, folderId, favorite, deletedAt, marks: marks, ancestors: ancestors, locked: true, legacy: legacy);

  /// The same line with only the marks of the devices [keep] says (a share tells its participants only).
  SyncNote withMarksOf(bool Function(String peer) keep) => SyncNote(id, version, created, folderId, favorite, deletedAt,
      marks: {for (final e in marks.entries) if (keep(e.key)) e.key: e.value}, ancestors: ancestors, locked: locked, legacy: legacy);

  /// A text that is the same when the note is in the same place (the trash time is left out: it is when, not whether).
  String get meta => '${folderId ?? ''}|${favorite ? 1 : 0}|${deletedAt == null ? 0 : 1}';

  /// Whether this version of the note grew from [version] (it is one of its ancestors, or the device that tells of it agreed it with
  /// some device at some point).
  bool knows(int version) => ancestors.contains(version) || marks.values.any((m) => m.version == version);

  Map<String, Object?> toJson() => {
        'id': id,
        'v': Hlc.ms(version),
        'h': version,
        'c': created,
        'f': folderId,
        'star': favorite,
        'del': deletedAt,
        if (marks.isNotEmpty) ...{
          'b': {for (final e in marks.entries) e.key: [Hlc.ms(e.value.version), e.value.meta]},
          'hb': {for (final e in marks.entries) e.key: [e.value.version, e.value.meta]},
        },
        if (ancestors.isNotEmpty) ...{'a': [for (final v in ancestors) Hlc.ms(v)], 'ha': ancestors},
        if (locked) 'lock': 1,
      };

  static Map<String, ({int version, String meta})> _marksFrom(Object? json, int Function(int) toVersion) => {
        for (final e in (json is Map ? json : const {}).entries)
          if (e.key is String && e.value is List && (e.value as List).length == 2 && (e.value as List)[0] is int && (e.value as List)[1] is String)
            e.key as String: (version: toVersion((e.value as List)[0] as int), meta: (e.value as List)[1] as String),
      };

  static List<int> _versionsFrom(Object? json, int Function(int) toVersion) => [for (final v in (json is List ? json : const [])) if (v is int) toVersion(v)];

  static SyncNote fromJson(Map j) {
    final modern = j['h'] is int;
    int same(int v) => v;
    return SyncNote(j['id'] as String, modern ? j['h'] as int : Hlc.fromMs(j['v'] as int), (j['c'] as int?) ?? 0, j['f'] as String?, j['star'] == true, j['del'] as int?,
        marks: j['hb'] is Map ? _marksFrom(j['hb'], same) : _marksFrom(j['b'], Hlc.fromMs),
        ancestors: j['ha'] is List ? _versionsFrom(j['ha'], same) : _versionsFrom(j['a'], Hlc.fromMs),
        locked: j['lock'] == 1,
        legacy: !modern);
  }
}

/// A graph that was made on a device as the manifest tells of it (the picture is asked for when it is wanted). [uid] names it on every
/// device; [at] is when it was last made, made again or renamed.
class SyncGraph {
  final String uid, name, mode;
  final String? folderId;
  final int builtAt, at;

  /// The version the sync compares (see [Hlc]); a device that sends only the time is taken to have the version of that time.
  final int hlc;

  const SyncGraph(
    this.uid,
    this.name,
    this.mode,
    this.folderId,
    this.builtAt,
    this.at, {
    int? hlc,
  }) : hlc = hlc ?? (at * Hlc.perMs);

  factory SyncGraph.of(SavedGraph g) => SyncGraph(
    g.uid,
    g.name,
    g.mode,
    g.folderId,
    g.builtAt.millisecondsSinceEpoch,
    g.updatedAt,
    hlc: g.hlc,
  );

  Map<String, Object?> toJson() => {
    'uid': uid,
    'name': name,
    'mode': mode,
    'f': folderId,
    'built': builtAt,
    'at': Hlc.ms(hlc),
    'h': hlc,
  };

  static SyncGraph fromJson(Map j) => SyncGraph(
    j['uid'] as String,
    j['name'] as String,
    j['mode'] as String,
    j['f'] as String?,
    (j['built'] as int?) ?? (j['at'] as int),
    j['at'] as int,
    hlc: j['h'] is int ? j['h'] as int : null,
  );

  bool sameAs(SyncGraph o) =>
      name == o.name &&
      mode == o.mode &&
      folderId == o.folderId &&
      builtAt == o.builtAt;

  SavedGraph toSaved() => SavedGraph(
    id: 0,
    uid: uid,
    name: name,
    mode: mode,
    folderId: folderId,
    builtAt: DateTime.fromMillisecondsSinceEpoch(builtAt),
    updatedAt: at,
    hlc: hlc,
  );
}

class SyncSettingValue {
  final String key, value;
  final int at;

  /// The version the sync compares (see [Hlc]); a device that sends only the time is taken to have the version of that time.
  final int hlc;
  const SyncSettingValue(this.key, this.value, this.at, {int? hlc}) : hlc = hlc ?? (at * Hlc.perMs);

  Map<String, Object?> toJson() => {'k': key, 'v': value, 'at': Hlc.ms(hlc), 'h': hlc};

  static SyncSettingValue fromJson(Map j) =>
      SyncSettingValue(j['k'] as String, j['v'] as String, (j['at'] as int?) ?? 0, hlc: j['h'] is int ? j['h'] as int : null);
}

class SyncTomb {
  final String kind, id;
  final int at;
  const SyncTomb(this.kind, this.id, this.at);

  Map<String, Object?> toJson() => {'kind': kind, 'id': id, 'at': at};

  static SyncTomb fromJson(Map j) => SyncTomb(j['kind'] as String, j['id'] as String, j['at'] as int);
}

/// What one device has to offer: a line for every folder, note, graph, synced setting and thing that was deleted. No content.
class SyncManifest {
  final List<SyncFolder> folders;
  final List<SyncNote> notes;

  /// The notes that are locked on the device: a line each, as for [notes], but in a list of their own (key `locked`). A device of a
  /// version before locks travelled does not know the key and so never sees these as notes: it neither asks for them nor takes their
  /// absence from its own list for a deletion (deletions are [tombs] only).
  final List<SyncNote> lockedNotes;
  final List<SyncSettingValue> settings;
  final List<SyncTomb> tombs;

  /// The graphs that were kept (never part of a share: the library of a share leaves them out).
  final List<SyncGraph> graphs;

  /// The flashcards: a digest of each deck (by its source), and the ids of the card pictures there are. Null from a device that does not
  /// sync cards (an older version, a share): it is sent none.
  final Map<String, String>? cards;
  final List<String>? cardPictures;

  /// The evidence of what is known (quiz answers, exam marks): a digest of the rows of each note. Null from a device that does not sync
  /// it (an older version, a share): it is sent no rows, and no message it does not know.
  final Map<String, String>? mastery;

  /// The digest of the changes of pages of each note (see PageMoveSync); null: the device keeps none.
  final Map<String, String>? moves;

  /// The study content made by hand and what is set on single cards: a digest of each group (see LearningSync). Null from a device that does
  /// not sync it (an older version, a share): it is sent no rows, and no message it does not know.
  final Map<String, String>? learn;

  /// The lecture recordings and their marks: a digest of each note's. Null from a device that does not sync them (an older version, a share).
  final Map<String, String>? audio;

  /// The transcripts of the recordings: a digest of each note's that has any (see [AudioSync.transcriptDigests]). Null from a device that
  /// has none or does not know them.
  final Map<String, String>? transcripts;

  /// An incremental manifest holds only the lines the device it is sent to has not acknowledged (never the decks of cards, which are
  /// whole): what it does not list is unchanged, never gone (a deletion is a tombstone, as ever). [watermark] is the clock the receiver
  /// repeats when it has taken the manifest in. A manifest from a device of an older version has neither.
  final bool incremental;
  final int? watermark;

  const SyncManifest(this.folders, this.notes, this.settings, this.tombs, {
    this.lockedNotes = const [],
    this.graphs = const [],
    this.cards,
    this.cardPictures,
    this.mastery,
    this.moves,
    this.learn,
    this.audio,
    this.transcripts,
    this.incremental = false,
    this.watermark,
  });

  /// Every note the device tells of, locked or not.
  List<SyncNote> get allNotes => lockedNotes.isEmpty ? notes : [...notes, ...lockedNotes];

  Map<String, Object?> toJson() => {
        'folders': [for (final f in folders) f.toJson()],
        'notes': [for (final n in notes) n.toJson()],
        if (lockedNotes.isNotEmpty) 'locked': [for (final n in lockedNotes) n.toJson()],
        'settings': [for (final s in settings) s.toJson()],
        'tombs': [for (final t in tombs) t.toJson()],
    // (graphs of concepts are listed apart: a version before them does not know the key, so it never asks for one it cannot take in,
    // while a removal reaches every device as a tombstone)
    if (graphs.any((g) => g.mode != 'concepts')) 'graphs': [for (final g in graphs) if (g.mode != 'concepts') g.toJson()],
    if (graphs.any((g) => g.mode == 'concepts')) 'cgraphs': [for (final g in graphs) if (g.mode == 'concepts') g.toJson()],
        'cards': ?cards,
        'cardPics': ?cardPictures,
        'mastery': ?mastery,
        'moves': ?moves,
        'learn': ?learn,
        'audio': ?audio,
        'transcripts': ?transcripts,
        if (incremental) 'inc': 1,
        if (watermark != null && watermark != 0) 'w': watermark,
      };

  static SyncManifest fromJson(Map j) => SyncManifest(
        [for (final f in (j['folders'] as List? ?? const [])) SyncFolder.fromJson(f as Map)],
        [for (final n in (j['notes'] as List? ?? const [])) SyncNote.fromJson(n as Map)],
        [for (final s in (j['settings'] as List? ?? const [])) SyncSettingValue.fromJson(s as Map)],
        [for (final t in (j['tombs'] as List? ?? const [])) SyncTomb.fromJson(t as Map)],
        lockedNotes: [for (final n in (j['locked'] is List ? j['locked'] as List : const [])) if (n is Map) SyncNote.fromJson(n).asLocked()],
    graphs: [
      for (final g in (j['graphs'] as List? ?? const []))
        SyncGraph.fromJson(g as Map),
      for (final g in (j['cgraphs'] as List? ?? const []))
        SyncGraph.fromJson(g as Map),
    ],
        cards: j['cards'] is Map ? {for (final e in (j['cards'] as Map).entries) if (e.key is String && e.value is String) e.key as String: e.value as String} : null,
        cardPictures: j['cardPics'] is List ? [for (final id in j['cardPics'] as List) if (id is String) id] : null,
        mastery: j['mastery'] is Map ? {for (final e in (j['mastery'] as Map).entries) if (e.key is String && e.value is String) e.key as String: e.value as String} : null,
        moves: j['moves'] is Map ? {for (final e in (j['moves'] as Map).entries) if (e.key is String && e.value is String) e.key as String: e.value as String} : null,
        learn: j['learn'] is Map ? {for (final e in (j['learn'] as Map).entries) if (e.key is String && e.value is String) e.key as String: e.value as String} : null,
        audio: j['audio'] is Map ? {for (final e in (j['audio'] as Map).entries) if (e.key is String && e.value is String) e.key as String: e.value as String} : null,
        transcripts: j['transcripts'] is Map ? {for (final e in (j['transcripts'] as Map).entries) if (e.key is String && e.value is String) e.key as String: e.value as String} : null,
        incremental: j['inc'] == 1,
        watermark: j['w'] is int ? j['w'] as int : null,
      );
}

/// What this device takes from the other, worked out from both manifests.
class SyncPlan {
  /// Notes to ask for: with their content ([data]) and/or where they are ([meta]).
  final Map<String, ({bool data, bool meta})> notes = {};
  final List<String> folders = [];
  final List<String> settings = [];

  /// Graphs to ask for (by uid), and graphs the other device removed that are removed here too (the time is in [deletedAt] as `graph:<uid>`).
  final List<String> graphs = [];
  final List<String> deleteGraphs = [];

  /// Things the other device deleted that are deleted here too, and when it deleted them (by `note:<id>` and `folder:<id>`): what
  /// is deleted here is deleted at that time, not now.
  final List<String> deleteNotes = [];
  final List<String> deleteFolders = [];
  final Map<String, int> deletedAt = {};

  /// Decks of flashcards to ask for (by source), and cards the other device deleted (id -> when).
  final List<String> cardDecks = [];
  final Map<String, int> deleteCards = {};

  /// Notes whose evidence rows to ask for (see MasterySync).
  final List<String> masteryNotes = [];

  /// Notes whose changes of pages to ask for (see PageMoveSync).
  final List<String> moveNotes = [];

  /// Groups of study content to ask for (see LearningSync).
  final List<String> learnGroups = [];

  /// Notes whose recordings and marks to ask for, and recordings the other device removed (`<note>/<recording>` -> when); see AudioSync.
  final List<String> audioNotes = [];
  final Map<String, int> deleteAudio = {};

  /// Lines (by the keys of `SyncPeers.sigsOf`) of the other device's manifest that were left alone because the note was open or being
  /// written here: they are not acknowledged, so that they are sent again.
  final Set<String> deferred = {};

  bool get isEmpty => notes.isEmpty && folders.isEmpty && settings.isEmpty && deleteNotes.isEmpty && deleteFolders.isEmpty &&
      graphs.isEmpty &&
      deleteGraphs.isEmpty &&
      cardDecks.isEmpty &&
      masteryNotes.isEmpty &&
      moveNotes.isEmpty &&
      learnGroups.isEmpty &&
      audioNotes.isEmpty &&
      deleteAudio.isEmpty &&
      deleteCards.isEmpty;
}

class _SyncState {
  Future<void> Function(String noteId)? beforeContent;
  final Set<String> applying = {};
  final Map<String, Future<void>> writing = {};
}

/// The notes, folders and settings of this device, for syncing: what there is ([manifest]), what to take from another device
/// ([plan]), and taking it in. Notes travel as note files (`.notation`), so everything in a note goes with it.
///
/// A locked note is part of it as its sealed lock only (see [SealedLock] and docs/profile-sync.md): the content never leaves a device in
/// plain. A note, folder or setting is replaced by the newer one; when a note was changed on
/// both devices since they last synced, the newer one wins and the older is kept as a copy next to it, so nothing is lost.
class SyncLibrary {
  final Database _db;
  final NoteRepository notes;
  final NoteFileService files;
  final SettingsRepository settings;

  /// Notes that are open in an editor: they are not replaced under it (they are taken at the next sync).
  Set<String> Function() busy;

  /// Told when the sync took a note's content out of the database because it was locked on another device (`locked`: true; the
  /// history and sound it kept are to go), or took its lock off (false; what the keystore holds for it is to go).
  Future<void> Function(String noteId, {required bool locked})? onLockChanged;

  /// Called just before the content of a note is replaced by what came from another device (the history keeps what was here), and
  /// just after it, for the libraries of the person's own devices (the history waits to hear which version it is).
  set beforeContent(Future<void> Function(String noteId)? hook) => _st.beforeContent = hook;
  Future<void> Function(String noteId)? afterContent;


  /// Whether this library carries locked notes. A share's library does not (shares are plain files): see `ScopedSyncLibrary`.
  bool get carriesLocks => true;

  /// What the syncs are doing to notes right now. A library that sees only part of this one ([SyncLibrary.sharing]) shares it, so that
  /// the two never write the same note at once.
  final _SyncState _st;

  /// What is being written to each note now: a sync through the folder and a direct one may want to change the same note at once, and
  /// each must see what the other left (or one would keep a copy of the wrong version, or none).
  Future<T> _oneAtATime<T>(String id, Future<T> Function() job) {
    final before = _st.writing[id] ?? Future<void>.value();
    final run = before.then((_) => job());
    final done = run.then<void>((_) {}, onError: (Object _) {});
    _st.writing[id] = done;
    done.then((_) {
      if (identical(_st.writing[id], done)) _st.writing.remove(id);
    });
    return run;
  }

  /// Whether a note is being written by a sync now (its save is not news to the service that syncs).
  bool isApplying(String id) => _st.applying.contains(id);

  bool _isBusy(String id) => busy().contains(id);

  SyncLibrary(this._db, this.notes, this.files, this.settings, {Set<String> Function()? busy})
      : busy = busy ?? (() => const {}),
        _st = _SyncState();

  /// A library over the same database, notes and files as [base] that does what it is told to by the subclass (see
  /// `ScopedSyncLibrary`); it counts the notes it is writing in the same books as [base], and is as busy as [base].
  SyncLibrary.sharing(SyncLibrary base)
      : _db = base._db,
        notes = base.notes,
        files = base.files,
        settings = base.settings,
        busy = (() => base.busy()),
        _st = base._st;

  /// The database, for a library that sees only part of this one.
  Database get database => _db;

  /// The flashcards (with the retention that is set: a merged card's answers are given again with it).
  late final CardSync cards = CardSync(_db, scheduler: () async {
    final r = double.tryParse(await settings.get(CardRepository.retentionKey) ?? '');
    return Fsrs(retention: (r ?? 0.9).clamp(CardRepository.minRetention, CardRepository.maxRetention).toDouble());
  });

  /// The evidence of what is known.
  late final MasterySync mastery = MasterySync(_db);
  late final PageMoveSync moves = PageMoveSync(_db);

  /// The study content made by hand and what is set on single cards.
  late final LearningSync learning = LearningSync(_db);

  /// The lecture recordings and their marks (the sounds are kept by [files]).
  late final AudioSync audio = AudioSync(_db, () => files.audio);

  /// The ids of the other devices of the profile that are on (set by the service that keeps the list of devices; none: nothing is known of
  /// any, and the recordings are not put in the version of a note, see [_soundForOlderDevices]).
  Set<String> Function() otherDevices = () => const {};

  static const _kSoundPeers = 'sync_audio_peers';
  static const _kSoundSeen = 'sync_sound_seen';
  static const _kSoundNeeded = 'sync_sound_needed';

  /// Notes that a device which does not sync the lecture recordings itself (an older version) gets them in the note file. Whether another
  /// device does is learnt from its manifest ([rememberPeerSound], by a meeting or a run on a cloud folder); one that was never heard from
  /// counts as one that does not.
  Future<Map<String, bool>> _soundPeers() async {
    try {
      final text = await settings.get(_kSoundPeers);
      if (text == null) return {};
      return {for (final e in (jsonDecode(text) as Map).entries) if (e.key is String && e.value is bool) e.key as String: e.value as bool};
    } catch (_) {
      return {};
    }
  }

  /// Notes down whether the device [peer] syncs the lecture recordings itself (its manifest has `audio`).
  Future<void> rememberPeerSound(String peer, bool syncsSound) async {
    final known = await _soundPeers();
    if (known[peer] == syncsSound) return;
    known[peer] = syncsSound;
    await settings.set(_kSoundPeers, jsonEncode(known));
  }

  static const _kLockPeers = 'sync_lock_peers';

  /// What is known of the other devices and the locks made here (Argon2id, which the app reads from 0.3.0 on; an older one leaves such a note
  /// out without a word, and what it had of it stays readable there). True: the device reads them; false: it does not; a number: it is not
  /// known (it was only seen through a cloud folder), and so many notes locked here are not locked there yet. Not in it: never heard from.
  final ValueNotifier<Map<String, Object>> peerLocks = ValueNotifier(const {});

  Future<void> loadPeerLocks() async {
    try {
      final text = await settings.get(_kLockPeers);
      peerLocks.value = {if (text != null) for (final e in (jsonDecode(text) as Map).entries) if (e.key is String && (e.value is bool || e.value is int)) e.key as String: e.value as Object};
    } catch (e) {
      debugPrint('[sync] what the devices know of locks was not read: $e');
    }
  }

  /// Notes down whether the device [peer] [reads] the locks made here; null: its manifest [theirs] does not say, and what it lacks is counted.
  Future<void> rememberPeerLocks(String peer, bool? reads, {SyncManifest? theirs}) async {
    if (!carriesLocks) return;
    final known = peerLocks.value[peer];
    if (reads == null && known == true) return; // (nobody goes back to an older version)
    Object now = reads ?? 0;
    if (reads == null) {
      final there = {for (final n in theirs?.lockedNotes ?? const <SyncNote>[]) n.id};
      final here = await _db.rawQuery("SELECT note_id FROM note_locks WHERE kdf LIKE 'argon2id:%' OR aad_version >= 1");
      now = here.where((r) => !there.contains(r['note_id'])).length;
    }
    if (known == now) return;
    peerLocks.value = {...peerLocks.value, peer: now};
    await settings.set(_kLockPeers, jsonEncode(peerLocks.value));
  }

  /// A recording that is added, renamed or removed is a change of the note file for a device that gets the sound inside it, but not of
  /// anything the note's version says: the version stays and the older device would wait for the next edit. So when a note's recordings
  /// changed (their ids, lengths and titles) and some other device does not sync them itself, the note's version is made later (its time
  /// of editing is not touched), which sends the note file on - by a meeting and into a cloud folder. When every other device is known to
  /// sync them nothing is changed, so two such devices send no note file for a recording. A device that turns up that does not sync them
  /// has the note versions made later once, for every note with recordings.
  Future<void> _soundForOlderDevices() async {
    if (!audio.available) return;
    final now = await audio.soundDigests();
    if (now == null) return;
    final others = otherDevices();
    final known = await _soundPeers();
    final needed = others.any((id) => known[id] != true);
    final wasNeeded = await settings.get(_kSoundNeeded) == '1';
    Map<String, String> seen;
    try {
      final text = await settings.get(_kSoundSeen);
      seen = text == null ? {} : {for (final e in (jsonDecode(text) as Map).entries) if (e.key is String && e.value is String) e.key as String: e.value as String};
    } catch (_) {
      seen = {};
    }
    if (needed) {
      final changed = [
        for (final e in now.entries)
          if (!wasNeeded || seen[e.key] != e.value) e.key,
        for (final id in seen.keys)
          if (!now.containsKey(id)) id,
      ];
      for (final id in changed) {
        final rows = await _db.query('notes', columns: ['hlc', 'updated_at'], where: 'id = ? AND lock_mode = 0', whereArgs: [id]);
        if (rows.isEmpty) continue;
        await _db.update('notes', {'hlc': Hlc.tick(_versionOf(rows.single))}, where: 'id = ?', whereArgs: [id]);
      }
    }
    if (!mapEquals(seen, now)) await settings.set(_kSoundSeen, jsonEncode(now));
    if (needed != wasNeeded) await settings.set(_kSoundNeeded, needed ? '1' : '0');
  }

  /// What is known of the devices this one syncs with, and what each acknowledged (see [SyncPeers]).
  late final SyncPeers peers = SyncPeers(_db);

  /// Notes that were not written when a sync took them (open in an editor, or being written): the meeting does not acknowledge their lines.
  final Set<String> deferredIds = {};

  /// Whether a manifest may be sent to a peer with only what changed (a share's library says no: it is small and its scope moves).
  bool get sendsIncremental => true;

  /// What holds now of what is left out of everything sent for locked notes.
  Future<LockedOutgoing> outgoing() => LockedOutgoing.of(_db);

  /// The deck of [source] as it is sent.
  Future<List<Map<String, Object?>>> deckFor(String source) async => (await outgoing()).deck(cards, source);

  /// The rows of the group [grp] of study content as they are sent.
  Future<List<Map<String, Object?>>> learnRowsFor(String grp) async => (await outgoing()).learningRows(learning, grp);

  /// The rows of the evidence log of [noteId] as they are sent.
  Future<List<List<Object?>>> evidenceFor(String noteId) async => (await outgoing()).evidence(noteId, await mastery.rows(noteId));

  /// Of the card pictures [ids], those that may be sent.
  Future<Iterable<String>> picturesToSend(Set<String> ids) async {
    final allowed = await (await outgoing()).pictures();
    return allowed == null ? ids : ids.where(allowed.contains);
  }

  /// Study content of an open locked note goes out in its lock only, and cards or answers change no note: an encrypted copy that does
  /// not have them is written again, which counts as an edit of the note.
  Future<void> _sealStudy() async {
    if (!carriesLocks) return;
    for (final id in List.of(notes.locks.unlocked)) {
      try {
        if (await notes.locks.lockModeOf(id) != 0 && await notes.locks.study.stale(id)) await notes.locks.sealNow?.call(id);
      } catch (e) {
        debugPrint('[sync] the copy of a locked note could not be brought up to date: $e');
      }
    }
  }

  Future<SyncManifest> manifest() async {
    await _sealStudy();
    await _soundForOlderDevices();
    final folders = [
      for (final r in await _db.query('folders'))
        SyncFolder(r['id'] as String, r['parent_id'] as String?, r['name'] as String, r['color'] as int?, r['sort_order'] as int, wholeNumber(r['updated_at']),
            hlc: r['hlc'] == null ? null : wholeNumber(r['hlc'])),
    ];
    final noteRows = await _db.query('notes',
        columns: ['id', 'updated_at', 'hlc', 'created_at', 'folder_id', 'favorite', 'deleted_at'], where: 'lock_mode = 0');
    // (the locked notes whose lock can be sent: those with a data key and a current encrypted copy)
    final lockedRows = !carriesLocks
        ? const <Map<String, Object?>>[]
        : await _db.rawQuery('SELECT n.id, n.updated_at, n.hlc, n.created_at, n.folder_id, n.favorite, n.deleted_at FROM notes n JOIN note_locks l ON l.note_id = n.id '
            'WHERE n.lock_mode != 0 AND l.wrapped_key IS NOT NULL AND (l.data IS NOT NULL OR l.data_sha IS NOT NULL) AND l.nonce IS NOT NULL');
    final marks = <String, Map<String, ({int version, String meta})>>{};
    for (final r in await _db.query('sync_marks', where: 'kind = ?', whereArgs: ['note'])) {
      (marks[r['id'] as String] ??= {})[r['peer'] as String] = (version: wholeNumber(r['version']), meta: r['meta'] as String);
    }
    final lineage = await _lineage();
    final noteList = [for (final r in noteRows) await _syncNote(r, marks[r['id']] ?? const {}, lineage[r['id']])];
    final lockedList = [for (final r in lockedRows) await _syncNote(r, marks[r['id']] ?? const {}, lineage[r['id']], locked: true)];
    final out = await outgoing();
    final values = <SyncSettingValue>[];
    for (final e in (await settings.allWhere(syncedSetting)).entries) {
      final value = await out.setting(e.key, e.value.value);
      if (value != null) values.add(SyncSettingValue(e.key, value, e.value.changedAt, hlc: e.value.hlc));
    }
    final allowed = await out.pictures();
    final pictureIds = await cards.pictureIds();
    final tombs = [
      for (final r in await _db.query('sync_tombstones')) SyncTomb(r['kind'] as String, r['id'] as String, r['deleted_at'] as int),
    ];
    final graphs = [
      for (final g in await notes.knowledge.listGraphs()) SyncGraph.of(g),
    ];
    final transcripts = await audio.transcriptDigests();
    return SyncManifest(folders, noteList, transcripts: transcripts == null || transcripts.isEmpty ? null : transcripts, lockedNotes: lockedList, values, tombs,
      graphs: graphs, cards: await cards.digests(skip: out.notes), cardPictures: [for (final id in pictureIds) if (allowed?.contains(id) ?? true) id], mastery: await mastery.digests(), moves: await moves.digests(), learn: await learning.digests(withheld: await out.items()), audio: await audio.digests());
  }

  /// The line of the manifest for the note of row [r] (with its marks and what the sync knew of its versions, [line]).
  Future<SyncNote> _syncNote(Map<String, Object?> r, Map<String, ({int version, String meta})> marks, ({int cur, List<int> anc})? line, {bool locked = false}) async {
    final id = r['id'] as String, version = _versionOf(r);
    if (line == null || line.cur != version) {
      // changed here since the sync last looked (or never looked): the version it saw is what this one grew from
      line = (cur: version, anc: line == null ? const <int>[] : _bounded([line.cur, ...line.anc]));
      await _setLineage(id, line);
    }
    return SyncNote(id, version, r['created_at'] as int, r['folder_id'] as String?, r['favorite'] == 1, r['deleted_at'] as int?,
        marks: marks, ancestors: line.anc, locked: locked);
  }

  /// The version of the note of row [r] (a row with `hlc` and `updated_at`): its hybrid logical clock, or its time as one when it has none.
  static int _versionOf(Map<String, Object?> r) => r['hlc'] != null ? wholeNumber(r['hlc']) : Hlc.fromMs(wholeNumber(r['updated_at']));

  // ---- what each note grew from

  /// How many ancestors of a note are kept (the newest): a device that comes back with a version older than all of them is taken for
  /// one that changed the note on its own, and its version is kept as a copy - nothing is lost, there is a copy too many.
  static const maxAncestors = 64;

  static List<int> _bounded(Iterable<int> versions) => (versions.toSet().toList()..sort((a, b) => b.compareTo(a))).take(maxAncestors).toList();

  Future<Map<String, ({int cur, List<int> anc})>> _lineage() async => {
        for (final r in await _db.query('sync_lineage')) r['id'] as String: (cur: Hlc.norm(wholeNumber(r['cur'])), anc: _decodeAnc(r['anc'])),
      };

  static List<int> _decodeAnc(Object? text) {
    try {
      return [for (final v in jsonDecode(text as String) as List) if (v is int) Hlc.norm(v)];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _setLineage(String id, ({int cur, List<int> anc}) line) =>
      _db.insert('sync_lineage', {'id': id, 'cur': line.cur, 'anc': jsonEncode(line.anc)}, conflictAlgorithm: ConflictAlgorithm.replace);

  Future<({int cur, List<int> anc})?> _lineageOf(String id) async {
    final rows = await _db.query('sync_lineage', where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : (cur: Hlc.norm(wholeNumber(rows.single['cur'])), anc: _decodeAnc(rows.single['anc']));
  }

  // ---- what was agreed at the last sync with a device

  Future<({int version, String meta})?> mark(String peer, String id) async {
    final rows = await _db.query('sync_marks', where: 'peer = ? AND kind = ? AND id = ?', whereArgs: [peer, 'note', id]);
    return rows.isEmpty ? null : (version: wholeNumber(rows.single['version']), meta: rows.single['meta'] as String);
  }

  /// The base of the last agreement with [peer] about the note [id] (a note file without what is big, see [NoteMerge]), or null when there is
  /// none (the first sync, a mark made by an older version, a base that was collected, a note that has none).
  Future<Uint8List?> baseOf(String peer, String id) async {
    final rows = await _db.rawQuery(
        "SELECT b.body FROM sync_marks m JOIN sync_bases b ON b.sha = m.base WHERE m.peer = ? AND m.kind = 'note' AND m.id = ?", [peer, id]);
    if (rows.isEmpty) return null;
    final body = rows.single['body'];
    return body is Uint8List ? body : (body is List<int> ? Uint8List.fromList(body) : null);
  }

  /// The base of the note [id] at [version], kept for any agreement or when the note passed through (null: none). Only the very version:
  /// from an older one, what was added since and then erased on a side would come back.
  Future<Uint8List?> _baseAt(String id, int version) async {
    final rows = await _db.rawQuery(
        "SELECT b.body FROM sync_bases b WHERE b.sha IN (SELECT base FROM sync_marks WHERE kind = 'note' AND id = ? AND version = ? "
        'UNION SELECT base FROM sync_digest WHERE id = ? AND version = ?) LIMIT 1',
        [id, version, id, version]);
    final body = rows.isEmpty ? null : rows.single['body'];
    return body is Uint8List ? body : (body is List<int> ? Uint8List.fromList(body) : null);
  }

  /// The base the sync kept when the note [id] passed through it as [version] (null: none).
  Future<String?> _baseShaOf(String id, int version) async {
    final rows = await _db.query('sync_digest', columns: ['base'], where: 'id = ? AND version = ?', whereArgs: [id, version]);
    return rows.isEmpty ? null : rows.single['base'] as String?;
  }

  /// Writes the mark of [peer] for the note [n] (what was agreed: its version and place, and the base of it).
  Future<void> _setMark(String peer, SyncNote n) async {
    final before = await _db.query('sync_marks', columns: ['version', 'base'], where: 'peer = ? AND kind = ? AND id = ?', whereArgs: [peer, 'note', n.id]);
    final was = before.isEmpty ? null : before.single;
    final base = await _baseShaOf(n.id, n.version) ?? (was != null && wholeNumber(was['version']) == n.version ? was['base'] as String? : null);
    await _db.insert('sync_marks', {'peer': peer, 'kind': 'note', 'id': n.id, 'version': n.version, 'meta': n.meta, 'base': base},
        conflictAlgorithm: ConflictAlgorithm.replace);
    if (was != null && was['base'] != base) await _collectBases([was['base'] as String?]);
  }

  /// After taking in what a device published (or meeting it): the notes that are now as that device has them count as agreed with
  /// it. The others - say, one changed here and not published yet - do not, so that a change by the other device on top
  /// of them is told from a change made here.
  Future<void> markAgreed(String peer, SyncManifest theirs) async {
    await peers.touch(peer);
    final mine = {for (final n in (await manifest()).allNotes) n.id: n};
    final marked = await _marksOf(peer);
    // (only what differs from the mark that is there is written: a run that finds nothing new - most of them - writes nothing, instead of
    // one row for every note of the library)
    final batch = _db.batch();
    final replaced = <String?>[];
    var any = false;
    for (final r in theirs.allNotes) {
      final l = mine[r.id];
      if (l == null || l.version != r.version || l.meta != r.meta) continue;
      final was = marked[l.id];
      if (was != null && was.version == l.version && was.meta == l.meta) continue;
      final base = await _baseShaOf(l.id, l.version) ?? (was != null && was.version == l.version ? was.base : null);
      batch.insert('sync_marks', {'peer': peer, 'kind': 'note', 'id': l.id, 'version': l.version, 'meta': l.meta, 'base': base}, conflictAlgorithm: ConflictAlgorithm.replace);
      if (was != null && was.base != base) replaced.add(was.base);
      any = true;
    }
    if (any) {
      await batch.commit(noResult: true);
      await _collectBases(replaced);
    }
  }

  /// What was agreed with [peer] about each note, in one read (a plan asks for every note of the library, one by one it was a query each).
  Future<Map<String, ({int version, String meta, String? base})>> _marksOf(String peer) async => {
        for (final r in await _db.query('sync_marks', where: 'peer = ? AND kind = ?', whereArgs: [peer, 'note']))
          r['id'] as String: (version: wholeNumber(r['version']), meta: r['meta'] as String, base: r['base'] as String?),
      };

  /// A note was worked on together with other devices (a live session) and they all have it as it is now: it counts as agreed with
  /// [peers], and what it is now is the base of that agreement - so that the copies in a cloud folder that follow are taken for what they
  /// are and not for a change made on both sides, and a change made on two devices after the session is merged from what the session ended on.
  Future<void> markNoteAgreed(String noteId, Iterable<String> peers) async {
    // (the editor may save while this runs, as the host does when a session ends: the version and the content kept for it must be of the
    // same moment, or the mark would be on a version without a base. A note that is changed again and again is left unmarked)
    for (var i = 0; i < 5; i++) {
      final now = await noteInfo(noteId);
      if (now == null) return;
      // (the content as it is now is kept as the base: reading it sets it down against the version it has, see [noteBytes])
      if (!now.locked) await noteBytes(noteId);
      if ((await noteInfo(noteId))?.version != now.version) continue;
      for (final peer in peers) {
        await _setMark(peer, now);
      }
      return;
    }
  }

  DateTime? _lastPruned;

  /// Clears out what the sync keeps and no longer needs (see [SyncPeers.prune]): devices not met for 180 days are forgotten (with their
  /// marks and what was told them: they get a full resync when they come back), then the tombstones and lineage every known device has
  /// acknowledged, or that are older than that. [others] are the other devices of the profile. At most once an hour unless [force].
  Future<void> pruneSyncData(Iterable<String> others, {bool force = false, int? now}) async {
    final last = _lastPruned;
    if (!force && last != null && DateTime.now().difference(last) < const Duration(hours: 1)) return;
    _lastPruned = DateTime.now();
    for (final peer in await peers.silent(now: now)) {
      await forgetMarks(peer);
    }
    await peers.prune(others: others, now: now);
  }

  Future<void> forgetMarks(String peer) async {
    await peers.forget(peer);
    final bases = [for (final r in await _db.query('sync_marks', columns: ['base'], where: 'peer = ? AND base IS NOT NULL', whereArgs: [peer])) r['base'] as String?];
    await _db.delete('sync_marks', where: 'peer = ?', whereArgs: [peer]);
    await _collectBases(bases);
  }

  /// Deletes the bases in [shas] that no mark and no remembered version points to (what is left of agreements that moved on).
  Future<void> _collectBases(Iterable<String?> shas) async {
    for (final sha in {...shas}) {
      if (sha == null) continue;
      await _db.delete('sync_bases',
          where: 'sha = ? AND NOT EXISTS (SELECT 1 FROM sync_marks WHERE base = ?) AND NOT EXISTS (SELECT 1 FROM sync_digest WHERE base = ?)', whereArgs: [sha, sha, sha]);
    }
  }

  /// Deletes every base nothing points to, and those of notes that are gone (a clean-up for the end of a sync).
  Future<void> collectBases() async {
    await _db.update('sync_marks', {'base': null}, where: "kind = 'note' AND base IS NOT NULL AND id NOT IN (SELECT id FROM notes)");
    await _db.update('sync_digest', {'base': null}, where: 'base IS NOT NULL AND id NOT IN (SELECT id FROM notes)');
    await _db.delete('sync_bases',
        where: 'NOT EXISTS (SELECT 1 FROM sync_marks WHERE base = sha) AND NOT EXISTS (SELECT 1 FROM sync_digest WHERE base = sha)');
  }

  // ---- notes that are only listed (a browser that is here for a while)

  /// Notes whose content the person asked for (they are taken at the next sync, see [plan]).
  final Set<String> requested = {};

  /// Asks for the content of [id] at the next sync (nothing if it is here in full).
  void request(String id) => requested.add(id);

  /// Takes back [request] (the content did not come).
  void withdraw(String id) => requested.remove(id);

  /// The notes that are only listed here: they have a title, a place and times, and no content.
  Future<Set<String>> stubIds() async => {for (final r in await _db.query('sync_stubs')) r['id'] as String};

  Future<bool> isStub(String id) async => (await _db.query('sync_stubs', where: 'id = ?', whereArgs: [id])).isNotEmpty;

  /// The title of every note that is not locked, in one read (the readable tree of a cloud folder names its files by them).
  Future<Map<String, String>> noteTitles() async => {
        for (final r in await _db.query('notes', columns: ['id', 'title'], where: 'lock_mode = 0')) r['id'] as String: (r['title'] as String?) ?? '',
      };

  Future<String?> noteTitle(String id) async {
    final rows = await _db.query('notes', columns: ['title'], where: 'id = ? AND lock_mode = 0', whereArgs: [id]);
    return rows.isEmpty ? null : rows.single['title'] as String?;
  }

  // ---- working out what to take

  /// What this device (id [me]) takes from a device (id [peer]) that offers [theirs]. Versions are hybrid logical clocks ([Hlc]): the later
  /// one wins, and only of two equal versions that differ the device with the lower id is the one that does, so that both come to the same
  /// result.
  ///
  /// With [lazy] (a browser that is here for a while only, see `DeviceSyncService.temporary`) a note that is not here yet is only listed
  /// (title, place and times, no content - see [applyNote]), and its content is asked for when the person opens it ([request]).
  /// The note [asked] is planned for although an editor has it open (the editor asked for it itself, see [applyNote]).
  /// Whether documents are merged field by field with what another sends (a shared place is not: see `ScopedSyncLibrary`).
  bool get mergesDocuments => true;

  Future<SyncPlan> plan(String peer, String me, SyncManifest theirs, {bool lazy = false, String? asked}) async {
    final mine = await manifest();
    final stubs = lazy ? await stubIds() : const <String>{};
    final marked = await _marksOf(peer);
    final plan = SyncPlan();
    final theirWin = peer.compareTo(me) < 0;

    final myTombs = {for (final t in mine.tombs) '${t.kind}:${t.id}': t};
    final myNotes = {for (final n in mine.allNotes) n.id: n};
    final myFolders = {for (final f in mine.folders) f.id: f};
    final mySettings = {for (final s in mine.settings) s.key: s};
    final myGraphs = {for (final g in mine.graphs) g.uid: g};

    // deletions that are told
    for (final t in theirs.tombs) {
      if (t.kind == 'note') {
        final n = myNotes[t.id];
        if (n != null && Hlc.compare(Hlc.norm(t.at), n.version) >= 0 && _isBusy(t.id)) plan.deferred.add('t:note:${t.id}');
        if (n != null && Hlc.compare(Hlc.norm(t.at), n.version) >= 0 && !_isBusy(t.id)) {
          plan.deleteNotes.add(t.id);
          plan.deletedAt['note:${t.id}'] = t.at;
        }
      } else if (t.kind == 'graph') {
        // a graph made again or renamed after it was removed elsewhere is kept (and comes back there)
        final g = myGraphs[t.id];
        if (g != null && Hlc.compare(Hlc.norm(t.at), g.hlc) >= 0) {
          plan.deleteGraphs.add(t.id);
          plan.deletedAt['graph:${t.id}'] = t.at;
        }
      } else if (t.kind == 'card') {
        plan.deleteCards[t.id] = t.at;
      } else if (t.kind == 'audio') {
        plan.deleteAudio[t.id] = t.at;
      } else if (t.kind == 'folder') {
        final f = myFolders[t.id];
        if (f != null && Hlc.compare(Hlc.norm(t.at), f.hlc) >= 0) {
          plan.deleteFolders.add(t.id);
          plan.deletedAt['folder:${t.id}'] = t.at;
        }
      }
    }

    for (final r in theirs.folders) {
      final tomb = myTombs['folder:${r.id}'];
      if (tomb != null && Hlc.compare(Hlc.norm(tomb.at), r.hlc) >= 0) continue;
      final l = myFolders[r.id];
      if (l == null) {
        plan.folders.add(r.id);
        continue;
      }
      final c = Hlc.compare(r.hlc, l.hlc);
      if (c > 0 || (c == 0 && !r.sameAs(l) && theirWin)) plan.folders.add(r.id);
    }

    for (final r in theirs.allNotes) {
      final tomb = myTombs['note:${r.id}'];
      if (tomb != null && Hlc.compare(Hlc.norm(tomb.at), r.version) >= 0) continue;
      if (r.locked && (lazy || !carriesLocks)) continue; // (a browser that is here for a while does not take sealed notes)
      final l = myNotes[r.id];
      if (l == null) {
        plan.notes[r.id] = (data: !lazy, meta: true);
        continue;
      }
      final open = r.id != asked && _isBusy(r.id);
      if (open || (l.locked && notes.locks.unlocked.contains(r.id))) plan.deferred.add('${r.locked ? 'l' : 'n'}:${r.id}');
      if (open) continue;
      // A note that is open here (unlocked, its content in the database) is not replaced under the person: it is sealed when it is
      // closed, and at the next sync the newer of the two sealed copies wins (the other is kept as a locked copy, see [_keepLockedCopy]).
      if (l.locked && notes.locks.unlocked.contains(r.id)) continue;
      if (stubs.contains(r.id)) {
        // only listed here: its content comes when it was asked for; until then the list follows the other device (title, times, place)
        if (requested.contains(r.id)) {
          plan.notes[r.id] = (data: true, meta: true);
        } else if (r.version != l.version || r.meta != l.meta) {
          plan.notes[r.id] = (data: false, meta: true);
        }
        continue;
      }
      final b = _newer(marked[r.id], r.marks[me]);
      // newer content is taken - unless what is here grew from it (a clock that is behind); and what grew from what is here is
      // taken even when its time says otherwise. Equal clamped HLCs from concurrent edits break ties via [theirWin] so both sides converge.
      final cmp = Hlc.compare(r.version, l.version);
      var wantData = r.version != l.version && !l.knows(r.version) && (cmp > 0 || r.knows(l.version) || (cmp == 0 && theirWin));
      // (a lock made by a build that did not move the version: at the same version the locked state wins, so the plain copy goes)
      // (and a lock is never undone by a plain edit it did not grow from: the other device takes the lock whatever the two times say, and
      // keeps its own edit as a plain copy)
      if (r.locked && !l.locked && (r.version == l.version || !l.knows(r.version))) wantData = true;
      var wantMeta = false;
      if (r.meta != l.meta) {
        final iChanged = b == null || b.meta != l.meta;
        final theyChanged = b == null || b.meta != r.meta;
        wantMeta = !iChanged || (theyChanged && theirWin);
      }
      if (wantData || wantMeta) plan.notes[r.id] = (data: wantData, meta: wantMeta);
    }

    for (final r in theirs.graphs) {
      final tomb = myTombs['graph:${r.uid}'];
      if (tomb != null && Hlc.compare(Hlc.norm(tomb.at), r.hlc) >= 0) continue;
      final l = myGraphs[r.uid];
      // the newer is taken as a whole (a graph can be made again, so no copy of the older is kept); of two of the same version the device
      // with the lower id wins, on both sides
      final c = l == null ? 1 : Hlc.compare(r.hlc, l.hlc);
      if (c > 0 || (c == 0 && !r.sameAs(l!) && theirWin)) {
        plan.graphs.add(r.uid);
      }
    }

    // the decks of cards that differ (both devices ask for each other's and merge them: see CardSync)
    final myCards = mine.cards, theirCards = theirs.cards;
    if (myCards != null && theirCards != null) {
      // (the deck of a locked note that is put away is not taken in, so it is not asked for again and again)
      final closed = await LockedStudy.closedNotes(_db);
      for (final MapEntry(key: source, value: digest) in theirCards.entries) {
        if (myCards[source] != digest && !closed.contains(source)) plan.cardDecks.add(source);
      }
    }

    // the evidence rows of the notes that differ (a note deleted here is not asked for: it is not coming back)
    final myMastery = mine.mastery, theirMastery = theirs.mastery;
    if (myMastery != null && theirMastery != null) {
      for (final MapEntry(key: noteId, value: digest) in theirMastery.entries) {
        if (myMastery[noteId] != digest && !myTombs.containsKey('note:$noteId')) plan.masteryNotes.add(noteId);
      }
    }

    // the changes of pages, the same way (see PageMoveSync)
    final myMoves = mine.moves, theirMoves = theirs.moves;
    if (myMoves != null && theirMoves != null) {
      for (final MapEntry(key: noteId, value: digest) in theirMoves.entries) {
        if (myMoves[noteId] != digest && !myTombs.containsKey('note:$noteId')) plan.moveNotes.add(noteId);
      }
    }

    // the groups of study content that differ (both devices ask for each other's and merge them row by row: see LearningSync)
    final myLearn = mine.learn, theirLearn = theirs.learn;
    if (myLearn != null && theirLearn != null) {
      for (final MapEntry(key: grp, value: digest) in theirLearn.entries) {
        if (myLearn[grp] != digest) plan.learnGroups.add(grp);
      }
    }

    // the recordings of the notes that differ (only of a note that is here, or comes in this meeting, and is not locked here; a browser
    // that is here for a while takes none)
    final myAudio = mine.audio, theirAudio = theirs.audio;
    if (myAudio != null && theirAudio != null && !lazy) {
      for (final MapEntry(key: noteId, value: digest) in theirAudio.entries) {
        final transcript = theirs.transcripts?[noteId];
        if ((myAudio[noteId] == digest && (transcript == null || transcript == mine.transcripts?[noteId])) || myTombs.containsKey('note:$noteId')) continue;
        final l = myNotes[noteId];
        if (l != null ? l.locked : !plan.notes.containsKey(noteId)) continue;
        plan.audioNotes.add(noteId);
      }
    }

    // (both sides are compared as this device would send them: what only a locked note's block brings is neither asked for, nor does it
    // make two values differ)
    final out = await outgoing();
    for (final r in theirs.settings) {
      final value = await out.setting(r.key, r.value);
      if (value == null) continue;
      final l = mySettings[r.key];
      if (l == null) {
        plan.settings.add(r.key);
        continue;
      }
      final c = Hlc.compare(r.hlc, l.hlc);
      // (a document that is merged field by field may hold something new also when it is the older one)
      final shape = mergesDocuments ? documentKindFor(r.key)?.shape : null;
      if (shape != null && value != l.value && mergeDocuments(shape, l.value, l.hlc, value, r.hlc) != null) {
        plan.settings.add(r.key);
        continue;
      }
      // (the list of automation rules is read into the rules, never put in their place: also an older one may hold a rule that is not
      // here, from a device that knows only the list)
      if (r.key == AutomationRules.listKey) {
        if (r.value != l.value && await AutomationRules(settings).brings(r.value, r.hlc)) plan.settings.add(r.key);
        continue;
      }
      if (c > 0 || (c == 0 && value != l.value && theirWin)) plan.settings.add(r.key);
    }
    return plan;
  }

  /// Of what this device agreed with another about a note, and what that one says it agreed with this one: the later.
  static ({int version, String meta})? _newer(({int version, String meta, String? base})? mine, ({int version, String meta})? theirs) {
    if (mine == null) return theirs;
    if (theirs == null) return (version: mine.version, meta: mine.meta);
    return Hlc.compare(theirs.version, mine.version) > 0 ? theirs : (version: mine.version, meta: mine.meta);
  }

  // ---- giving

  /// The folders in the order they can be made in (parents first).
  Future<List<SyncFolder>> foldersFor(List<String> ids) async {
    final all = {for (final f in (await manifest()).folders) f.id: f};
    final out = [for (final id in ids) if (all[id] != null) all[id]!];
    int depth(SyncFolder f) {
      var d = 0;
      for (var p = f.parentId; p != null && all[p] != null && d < all.length; p = all[p]!.parentId) {
        d++;
      }
      return d;
    }

    out.sort((a, b) => depth(a).compareTo(depth(b)));
    return out;
  }

  /// The line of the manifest for one note (null: there is none, or it is locked and has no lock that can be sent; a locked one is told
  /// of with `locked` set). Read on its own: a sync that sends many notes asks for each, and making the whole manifest each time took as
  /// long as the library is big, for every note.
  Future<SyncNote?> noteInfo(String id) async {
    final rows = await _db.query('notes',
        columns: ['id', 'updated_at', 'hlc', 'created_at', 'folder_id', 'favorite', 'deleted_at', 'lock_mode'], where: 'id = ?', whereArgs: [id]);
    if (rows.isEmpty) return null;
    final locked = rows.single['lock_mode'] != 0;
    if (locked && (!carriesLocks || !SealedLock.sendable(await notes.locks.lockRow(id)))) return null;
    final marks = {
      for (final r in await _db.query('sync_marks', where: 'kind = ? AND id = ?', whereArgs: ['note', id]))
        r['peer'] as String: (version: wholeNumber(r['version']), meta: r['meta'] as String),
    };
    return _syncNote(rows.single, marks, await _lineageOf(id), locked: locked);
  }

  /// The note file of [id] to send. The lecture recordings are left out of it - they travel on their own (see `AudioSync`), and the other
  /// device would get them twice - unless the device it is for does not sync them ([withRecordings]: an older version, whose only way to
  /// get the sound is the note file). What is remembered of the content never has them (the sounds do not count, see `noteContentDigest`).
  Future<Uint8List?> noteBytes(String id, {bool withRecordings = false}) async {
    if (await isStub(id)) return null; // (a note that is only listed here has no content to give)
    if (await notes.locks.lockModeOf(id) != 0) {
      // a locked note gives its sealed lock and nothing else (an open one first has its encrypted copy brought up to its last save)
      if (!carriesLocks) return null;
      if (notes.locks.unlocked.contains(id)) await notes.locks.flushSealed?.call(id);
      final lock = await notes.locks.lockRow(id);
      return SealedLock.sendable(lock) ? SealedLock.encode(lock!) : null;
    }
    final before = await notes.noteHlc(id);
    final bytes = await files.exportBytes(id, recordings: false);
    // (the content is set down against the version only when the note did not change while it was read)
    if (bytes != null && before != null && before == await notes.noteHlc(id)) await _rememberContent(id, before, bytes);
    if (bytes == null || !withRecordings || !await audio.hasRecordings(id)) return bytes;
    return files.exportBytes(id);
  }

  /// How many versions of a note have their content remembered.
  static const _digestsKept = 8;

  /// Keeps what the note [id] held at [version] as it passes through a sync, to tell later whether a newer time on it means a change.
  ///
  /// The note as it is then is kept as the base of an agreement on that version (see [NoteMerge]); only the newest version of a note keeps one.
  Future<void> _rememberContent(String id, int version, Uint8List bytes) async {
    final digest = noteContentDigest(bytes);
    if (digest == null) return;
    // (a version that has a base keeps it: the same note read again gives other bytes, and two bases of one version are one too many)
    final was = await _db.query('sync_digest', columns: ['base'], where: 'id = ? AND version = ?', whereArgs: [id, version]);
    String? sha = was.isEmpty ? null : was.single['base'] as String?;
    if (sha == null) {
      final body = NoteMerge.slim(bytes);
      if (body != null) {
        sha = sha256.convert(body).toString();
        await _db.insert('sync_bases', {'sha': sha, 'body': body}, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    }
    final older = [for (final r in await _db.query('sync_digest', columns: ['base'], where: 'id = ? AND base IS NOT NULL AND version != ?', whereArgs: [id, version])) r['base'] as String?];
    await _db.insert('sync_digest', {'id': id, 'version': version, 'digest': digest, 'base': sha}, conflictAlgorithm: ConflictAlgorithm.replace);
    await _db.update('sync_digest', {'base': null}, where: 'id = ? AND version != ?', whereArgs: [id, version]);
    await _db.delete('sync_digest',
        where: 'id = ? AND version NOT IN (SELECT version FROM sync_digest WHERE id = ? ORDER BY version DESC LIMIT $_digestsKept)', whereArgs: [id, id]);
    await _collectBases(older);
  }

  /// Whether the note [id] holds here what it held at [agreed] (the version both devices had at the last sync): it was saved again
  /// (opened, a page count or a text layer found) but not changed, so it is no change to tell from the other device's.
  Future<bool> _unchangedSince(String id, int? agreed) async {
    if (agreed == null) return false;
    final rows = await _db.query('sync_digest', where: 'id = ? AND version = ?', whereArgs: [id, agreed]);
    if (rows.isEmpty) return false;
    final here = await files.exportBytes(id, recordings: false);
    return here != null && noteContentDigest(here) == rows.single['digest'];
  }

  /// The line of the manifest for the graph [uid], and its picture as text (null: it is gone).
  Future<({SyncGraph info, String payload})?> graphFor(String uid) async {
    final info = (await notes.knowledge.listGraphs())
        .where((g) => g.uid == uid)
        .firstOrNull;
    final payload = info == null
        ? null
        : await notes.knowledge.loadGraphByUid(uid);
    return info == null || payload == null
        ? null
        : (info: SyncGraph.of(info), payload: (await outgoing()).graph(payload));
  }

  /// What says that the graph [g] is up in a folder as it is sent now.
  Future<Object> graphStamp(SyncGraph g) async {
    final out = await outgoing();
    if (out.notes.isEmpty) return g.at;
    final payload = await notes.knowledge.loadGraphByUid(g.uid);
    return payload == null ? g.at : out.graphStamp(g.at, payload);
  }

  Future<SyncSettingValue?> settingValue(String key) async {
    if (!syncedSetting(key)) return null;
    final v = await settings.versioned(key);
    if (v == null) return null;
    final value = await (await outgoing()).setting(key, v.value);
    return value == null ? null : SyncSettingValue(key, value, v.changedAt, hlc: v.hlc);
  }

  // ---- taking

  /// The banner picture of a folder, for sending it along (nothing when it has none or it is very large).
  Future<({String ext, Uint8List bytes})?> folderImage(String id) async {
    final rows = await _db.query('folders', columns: ['theme_image'], where: 'id = ?', whereArgs: [id]);
    final path = rows.isEmpty ? null : rows.single['theme_image'] as String?;
    if (path == null) return null;
    final file = File(path);
    try {
      if (!await file.exists() || await file.length() > maxFolderImageBytes) return null;
      return (ext: p.extension(path).replaceFirst('.', ''), bytes: await file.readAsBytes());
    } on FileSystemException {
      return null;
    }
  }

  /// Pictures larger than this are left on the device that has them.
  static const maxFolderImageBytes = 8 * 1024 * 1024;

  /// Takes a folder over; [image] is its banner picture (none: it has none, and a banner here is taken away).
  Future<void> applyFolder(SyncFolder f, {({String ext, Uint8List bytes})? image}) async {
    final exists = (await _db.query('folders', columns: ['id'], where: 'id = ?', whereArgs: [f.id])).isNotEmpty;
    // a parent that is not here (yet) leaves the folder at the top level
    final parentOk = f.parentId != null && (await _db.query('folders', columns: ['id'], where: 'id = ?', whereArgs: [f.parentId])).isNotEmpty;
    final values = {'parent_id': parentOk ? f.parentId : null, 'name': f.name, 'color': f.color, 'sort_order': f.sortOrder, 'updated_at': f.updatedAt, 'hlc': f.hlc};
    if (exists) {
      await _db.update('folders', values, where: 'id = ?', whereArgs: [f.id]);
    } else {
      await _db.insert('folders', {'id': f.id, 'created_at': f.updatedAt, ...values});
    }
    await _db.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['folder', f.id]);
    await _applyFolderImage(f, image);
    _db.tellWritten((changes) => changes.add(RepoKind.folder, [f.id]));
  }

  Future<void> _applyFolderImage(SyncFolder f, ({String ext, Uint8List bytes})? image) async {
    final old = (await _db.query('folders', columns: ['theme_image'], where: 'id = ?', whereArgs: [f.id])).single['theme_image'] as String?;
    String? path;
    if (image != null) {
      final ext = safeExtension(image.ext);
      final dir = await Directory(p.join((await files.supportDirectory()).path, 'folder_images')).create(recursive: true);
      path = p.join(dir.path, '${safeFileId(f.id)}-${DateTime.now().millisecondsSinceEpoch}.$ext'); // (a new name, so that no old picture is shown from the cache)
      await File(path).writeAsBytes(image.bytes, flush: true);
    }
    if (path == old) return;
    // (the time of the folder stays the one that came with it)
    await _db.update('folders', {'theme_image': path}, where: 'id = ?', whereArgs: [f.id]);
    if (old != null) {
      try {
        await File(old).delete();
      } on FileSystemException {
        // gone already
      }
    }
  }

  /// Takes a graph over (the newer replaces the older). What another device sends is not trusted: a picture that cannot be read is left out.
  Future<void> applyGraph(SyncGraph g, String payload) async {
    final graph = KnowledgeGraph.decode(payload);
    if (graph == null ||
        graph.mode != g.mode ||
        !GraphMode.values.any((m) => m.name == g.mode)) {
      return;
    }
    await notes.knowledge.applySyncedGraph(g.toSaved(), payload);
    _db.tellWritten((changes) => changes.add(RepoKind.graph, [g.uid]));
  }

  Future<void> deleteGraph(String uid, {required int at}) async {
    await notes.knowledge.deleteGraphByUid(uid, at: at);
    _db.tellWritten((changes) => changes.add(RepoKind.graph, [uid]));
  }

  Future<void> applySetting(SyncSettingValue s) async {
    if (!syncedSetting(s.key)) return;
    if (quoteContentNote(s.key) case final note? when (await LockedStudy.closedNotes(_db)).contains(note)) return;
    if (s.key == AutomationRules.listKey) return AutomationRules(settings).take(s.value, s.at, hlc: s.hlc);
    final shape = documentKindFor(s.key)?.shape;
    // Written only over what it was made from: a save between the read and the write is read and merged again.
    while (true) {
      final mine = await settings.versioned(s.key);
      final merged = shape == null || mine == null ? null : mergeDocuments(shape, mine.value, mine.hlc, s.value, s.hlc);
      // (what is not merged is taken as a whole: what was saved here later than it stays)
      if (merged == null && mine != null && mine.hlc > s.hlc) return;
      final out = await outgoing();
      final value = await out.keepLocal(s.key, merged?.value ?? s.value, mine?.value);
      var hlc = s.hlc;
      if (merged != null) {
        // A version after both only when this takes something in. A side that keeps what it had takes on the later of the two: what
        // it keeps back from the other (entries of locked notes) would otherwise make each meeting count up, without an end.
        hlc = value == mine!.value ? math.max(mine.hlc, s.hlc) : merged.hlc;
        if (value == mine.value && hlc == mine.hlc) return;
      }
      if (await settings.setFromSyncOver(s.key, mine, value, merged == null ? s.at : Hlc.ms(hlc), hlc: hlc)) break;
    }
    if (s.key.startsWith(AutomationRules.prefix)) await AutomationRules(settings).publish();
    // (a brush that came from another device is drawn with from now on)
    if (s.key.startsWith(BrushLibrary.keyPrefix)) await BrushLibrary(settings).load();
  }

  /// Takes a note over: [bytes] is its note file (when [data]), [info] where it is and when it was last edited. If it was changed
  /// here since the last sync with [peer] too, the version here is kept as a copy.
  ///
  /// With [lazy], a note without content ([data] false) that is not here, or is only listed here, is kept as a stub with [title]: see [plan].
  ///
  /// A note that is open in an editor is left alone. [allow] is for the editor that asked for it itself: with it only the answer counts, given
  /// at the moment the note would be written (the person may have begun to write meanwhile). It is for this call and no other: a sync that
  /// goes on at the same time still leaves the note alone.
  Future<void> applyNote(String peer, SyncNote info, Uint8List? bytes, {required bool data, required bool meta, String? title, bool lazy = false, bool Function()? allow}) => _oneAtATime(info.id, () async {
        if (allow != null) {
          if (!allow()) return;
        } else if (_isBusy(info.id)) {
          deferredIds.add(info.id);
          return;
        }
        _st.applying.add(info.id);
        try {
          await _applyNote(peer, info, bytes, data: data, meta: meta, title: title, lazy: lazy);
          // taken: from now on this note counts as agreed with [peer] - also when the connection breaks before the end of the meeting,
          // so that the next one does not take what was just received for a change made here
          if (await noteInfo(info.id) case final now? when now.version == info.version) await _setMark(peer, now);
        } finally {
          _st.applying.remove(info.id);
          _db.tellWritten((changes) => changes.add(RepoKind.note, [info.id]));
        }
      });

  Future<void> _applyNote(String peer, SyncNote info, Uint8List? bytes, {required bool data, required bool meta, String? title, required bool lazy}) async {
    final existing = await _db.query('notes', columns: ['id', 'title', 'updated_at', 'hlc', 'folder_id', 'lock_mode'], where: 'id = ?', whereArgs: [info.id]);
    final lockedHere = existing.isNotEmpty && existing.single['lock_mode'] != 0;
    final hereVersion = existing.isEmpty ? null : _versionOf(existing.single);
    if (!carriesLocks) {
      if (lockedHere || info.locked) return;
    } else {
      // the note is open here: it is left alone (see [plan]); and a locked note takes only the place from a line without content
      if (lockedHere && notes.locks.unlocked.contains(info.id)) {
        deferredIds.add(info.id);
        return;
      }
      if (lockedHere && !(data && bytes != null)) {
        if (meta) await _applyPlace(info);
        return;
      }
      if (lockedHere && !info.locked && hereVersion != 0 && !info.knows(hereVersion!)) {
        // A plain version that does not grow from the lock (it was edited on a device that had not heard of the lock) never takes the lock
        // off: only a version made on a device that had the lock and took it off does (it knows the lock's version). The lock stays on
        // the note; the plain content is kept as a plain conflict copy, which is the person's to lock or delete.
        await _keepPlainCopyOf(info, bytes!, existing.single['folder_id'] as String?);
        if (meta) await _applyPlace(info);
        return;
      }
      if (info.locked) {
        if (data && bytes != null) {
          await _applySealed(peer, info, bytes, existing.isEmpty ? null : existing.single, meta: meta);
        } else if (existing.isNotEmpty && meta) {
          await _applyPlace(info);
        }
        return;
      }
    }
    final stub = existing.isNotEmpty && await isStub(info.id);
    if (lazy && !data && bytes == null && (existing.isEmpty || stub)) {
      await _applyStub(info, title, meta: meta, isNew: existing.isEmpty);
      return;
    }
    if (data && bytes != null) {
      // what the note grows from now: what the other's grew from - and, unless it is a conflict, what this one grew from too
      var ancestors = info.ancestors;
      // what is put in, and the version it has: the other's as it is, or - when the two were changed and could be merged - a version of its own
      var content = bytes;
      var version = info.version;
      var agreed = 0; // when this and [peer] last agreed (ms), 0: never
      NoteData? replaced; // the note as it was here, when it was changed here and pages of it were moved
      if (existing.isEmpty) {
        // (version 0, one that can never be agreed on: a note whose content did not come in - the app was closed in between - is asked for again by the next sync; its real version is written last)
        await _db.insert('notes', {'id': info.id, 'title': '', 'created_at': info.created, 'updated_at': 0});
      } else if (hereVersion == 0) {
        // left empty by a take-over that did not finish (see above): nothing of it is worth keeping, and nothing here was changed
      } else {
        final here = hereVersion!;
        final b = await mark(peer, info.id);
        if (b != null) agreed = Hlc.ms(b.version);
        // changed here since the two last agreed - unless the other's note grew from this one (it says it had it), or the two are the
        // same anyway (worked on together, and saved at different times)
        final changedHere = !stub && (b == null || (here != b.version && Hlc.compare(here, b.version) >= 0)) && !info.knows(here) && (lockedHere || (!await _same(info.id, bytes) && !await _unchangedSince(info.id, b?.version)));
        final line = await _lineageOf(info.id);
        if (changedHere && !lockedHere && !(await PageMoveStore(_db).of(info.id)).isEmpty) {
          if (await files.exportBytes(info.id, recordings: false) case final was?) replaced = decodeNoteFile(was).note;
        }
        if (changedHere && lockedHere) {
          await _keepLockedCopy(info.id, here, existing.single['folder_id'] as String?, line?.anc ?? const []);
        } else if (changedHere) {
          // changed on both devices: put together from what each changed since they agreed (the base), where there is one; what both changed
          // in different ways takes the other device's side, and what is here is kept as a copy then. Without a base the other's note
          // replaces this one, which is kept as a copy.
          final merge = info.legacy ? null : await _mergeWithBase(peer, info.id, bytes, [for (final v in line?.anc ?? const <int>[]) if (info.ancestors.contains(v)) v]);
          if (merge == null || merge.conflicts > 0) {
            await _keepCopy(info.id, here, existing.single['title'] as String, existing.single['folder_id'] as String?, line?.anc ?? const []);
          }
          if (merge != null && !merge.isTheirs) {
            // the result is a version of its own, later than both, that grew from both
            content = merge.bytes;
            version = Hlc.tickApart(Hlc.receive(here, info.version));
            ancestors = _bounded([info.version, here, ...info.ancestors, ...?line?.anc]);
          } else if (merge != null && merge.conflicts == 0) {
            // nothing changed here that is not in the other's note: it is taken as it is, and grew from this one
            ancestors = _bounded([...info.ancestors, here, ...?line?.anc]);
          }
        } else {
          ancestors = _bounded([...info.ancestors, here, ...?line?.anc]);
        }
      }
      // what was written here of what the AI made, and the other's note does not have: it stays (see [NoteFileService.restoreInto]), and the
      // note gets a version of its own that grew from the other's, so that the other device takes it in turn
      // (the same for handwriting shown as text, which a note that came through an older app no longer says anything about)
      if (existing.isNotEmpty && hereVersion != 0 && identical(content, bytes) && (await _aiAhead(info.id, content, since: agreed) || await _looksAhead(info.id, content))) {
        version = Hlc.tickApart(Hlc.receive(hereVersion!, info.version));
        ancestors = _bounded([info.version, hereVersion, ...ancestors]);
      }
      // What only the block here holds of items made from several notes would go with the lock, and nobody is here to ask: the block is
      // kept, as a locked note of its own (opening it brings them back).
      if (lockedHere && await notes.locks.study.onlyInBlock(info.id)) {
        await _keepLockedCopy(info.id, hereVersion!, existing.single['folder_id'] as String?, (await _lineageOf(info.id))?.anc ?? const []);
      }
      if (lockedHere) {
        // The lock was taken off on the other device. It is marked open first: if the app stops between the content coming in and the lock
        // going, the next start takes the content out again (and the note asks for this version again), as with any open locked note.
        final lock = await notes.locks.lockRow(info.id);
        if (lock != null) await notes.locks.putLock(info.id, lock.copyWith(open: true));
      }
      if (existing.isNotEmpty && !lockedHere) await _st.beforeContent?.call(info.id);
      await files.restoreInto(info.id, content);
      // (pages moved here may not be moved in what came: what is studied from them must not be moved then either)
      if (replaced != null) await keepMovesInStep(_db, info.id, info.version, replaced, decodeNoteFile(content).note);
      await afterContent?.call(info.id);
      if (lockedHere) {
        await notes.locks.removeLock(info.id);
        await onLockChanged?.call(info.id, locked: false);
      }
      await _rememberContent(info.id, version, content);
      // the version, the lineage and the clean-up come last and together: only a note whose content is all in counts as having this version
      await _db.transaction((txn) async {
        await _writeVersion(txn, info.id, version, info.created);
        await txn.insert('sync_lineage', {'id': info.id, 'cur': version, 'anc': jsonEncode(ancestors)}, conflictAlgorithm: ConflictAlgorithm.replace);
        await txn.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['note', info.id]);
        await txn.delete('sync_stubs', where: 'id = ?', whereArgs: [info.id]);
      });
      requested.remove(info.id);
    }
    if (meta || existing.isEmpty) await _applyPlace(info);
  }

  /// Puts the version [version] on the note [id] (and the time it shows, and when it was made if that was not known): the `hlc` is written
  /// with the time, so that the row's own clock does not move it on (see the `notes_hlc_tick` trigger). A version the note has already is
  /// not written again (writing the time would move it on).
  Future<void> _writeVersion(DatabaseExecutor txn, String id, int version, int created) async {
    final now = await txn.query('notes', columns: ['hlc'], where: 'id = ?', whereArgs: [id]);
    final same = now.isNotEmpty && now.single['hlc'] != null && wholeNumber(now.single['hlc']) == version;
    await txn.update('notes', {'created_at': created == 0 ? Hlc.ms(version) : created, if (!same) ...{'updated_at': Hlc.ms(version), 'hlc': version}}, where: 'id = ?', whereArgs: [id]);
  }

  /// [theirs] (a note file of the other device) put together with the note here, from what both grew from: the base of the last agreement
  /// with [peer], or without one (the two never met, or not about this note) the base kept of the latest of [common], the versions both
  /// say they grew from. Null when there is no base, or a merge is not possible (see [NoteMerge.merge]).
  Future<NoteMergeResult?> _mergeWithBase(String peer, String id, Uint8List theirs, List<int> common) async {
    try {
      final base = await baseOf(peer, id) ?? (common.isEmpty ? null : await _baseAt(id, common.reduce(math.max)));
      if (base == null) return null;
      final local = await files.exportBytes(id, recordings: false);
      if (local == null) return null;
      return NoteMerge.merge(base: base, local: local, theirs: theirs);
    } catch (e, st) {
      debugPrint('[sync] the note $id could not be merged: $e\n$st');
      return null;
    }
  }

  /// Whether the note here has something of the AI's that the note file [bytes] of another device lacks: the same text written later here, or
  /// something the person wrote here after the two last agreed ([since]; a text removed there after that is not brought back). A mark of
  /// where text came from counts whenever it is missing there: it has no time of its own, and none is ever removed.
  Future<bool> _aiAhead(String id, Uint8List bytes, {required int since}) async {
    final mine = await notes.ai.of(id);
    if (mine.isEmpty) return false;
    final theirs = {for (final r in decodeNoteFile(bytes).ai) (r.kind, r.key): r.createdAt.millisecondsSinceEpoch};
    return mine.any((r) {
      final at = r.createdAt.millisecondsSinceEpoch, other = theirs[(r.kind, r.key)];
      return other != null ? at > other : r.userMade && (at > since || r.kind == NoteAiRow.originKind && r.key.startsWith(foreignMarkPrefix));
    });
  }

  /// Whether the note here has handwriting shown as text that the note file [bytes] of another device does not speak of at all.
  Future<bool> _looksAhead(String id, Uint8List bytes) async {
    final rows = await _db.query('notes', columns: ['ink_looks'], where: 'id = ?', whereArgs: [id]);
    final mine = inkLooksFromJson(rows.firstOrNull?['ink_looks'] as String?);
    if (mine.isEmpty) return false;
    final theirs = decodeNoteFile(bytes).note.inkLooks;
    return mine.keys.any((k) => !theirs.containsKey(k));
  }

  /// Takes in the sealed lock of a note ([bytes], see [SealedLock]) as the note's state here: the note is locked, its content out of the
  /// database (`secure_delete`, the log folded in, the files of pictures and PDFs zeroed and deleted: [LockRepository.purgeContent]),
  /// and only the encrypted copy is kept. Nothing is ever unlocked by the sync: opening it needs the secret on this device.
  ///
  /// A note changed here since the two last agreed is not lost: a locked one is kept as a locked copy, a plain one as a plain copy (its
  /// content is not in the lock, so it cannot be put under it).
  Future<void> _applySealed(String peer, SyncNote info, Uint8List bytes, Map<String, Object?>? existing, {required bool meta}) async {
    final lock = SealedLock.decode(bytes);
    if (lock == null) return; // (not a lock this build can read: the note is asked for again)
    if (lock.aadNoteId != null &&
        (lock.aadOriginVersion == null || info.id != SyncLibrary.copyId(lock.aadNoteId!, lock.aadOriginVersion!))) {
      return; // (origin binding does not match this conflict copy's deterministic id)
    }
    final here = existing == null ? null : _versionOf(existing);
    final lockedHere = existing != null && existing['lock_mode'] != 0;
    var ancestors = info.ancestors;
    if (existing == null) {
      await _db.insert('notes', {'id': info.id, 'title': '', 'created_at': info.created, 'updated_at': 0});
    } else if (here != 0) {
      final b = await mark(peer, info.id);
      final line = await _lineageOf(info.id);
      var changedHere = (b == null || (here! != b.version && Hlc.compare(here, b.version) >= 0)) && !info.knows(here!);
      if (changedHere && lockedHere) {
        final mine = await notes.locks.lockRow(info.id);
        changedHere = !(mine?.data != null && sameBytes(mine!.data!, lock.data!));
      } else if (changedHere) {
        changedHere = !await _unchangedSince(info.id, b?.version);
      }
      if (changedHere && lockedHere) {
        await _keepLockedCopy(info.id, here, existing['folder_id'] as String?, line?.anc ?? const []);
      } else if (changedHere) {
        await _keepCopy(info.id, here, existing['title'] as String, existing['folder_id'] as String?, line?.anc ?? const []);
      } else {
        ancestors = _bounded([...info.ancestors, here, ...?line?.anc]);
      }
    }
    // Marked open until the content is gone: if the app stops in between, the next start takes it out (`purgeLeftOpen`), and the note,
    // still at its old version, is asked for again.
    // (what an earlier block of this device held says nothing about this one)
    await notes.locks.study.forget(info.id);
    await notes.locks.putLock(info.id, lock.copyWith(open: !lockedHere));
    if (!lockedHere) {
      // (there is no key here to write the note's block with: what was made from it is kept apart until it is opened)
      await notes.locks.hidden.putAwayStudy(info.id);
      await NoteLockService.wipePurged(notes, files, await notes.locks.purgeContent(info.id));
      await notes.locks.markClosed(info.id);
      await onLockChanged?.call(info.id, locked: true);
    }
    await _db.transaction((txn) async {
      await _writeVersion(txn, info.id, info.version, info.created);
      await txn.insert('sync_lineage', {'id': info.id, 'cur': info.version, 'anc': jsonEncode(ancestors)}, conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['note', info.id]);
      await txn.delete('sync_stubs', where: 'id = ?', whereArgs: [info.id]);
    });
    requested.remove(info.id);
    if (meta || existing == null) await _applyPlace(info);
  }

  /// Keeps the incoming plain note [info] ([bytes]) as a plain note of its own, once, under the id [copyId] gives (the same on every
  /// device, and the one the other device gives its own edit when it takes the lock), named as the other conflict copies are.
  Future<void> _keepPlainCopyOf(SyncNote info, Uint8List bytes, String? folderId) async {
    final copyId = SyncLibrary.copyId(info.id, info.version);
    if ((await _db.query('notes', columns: ['id'], where: 'id = ?', whereArgs: [copyId])).isNotEmpty) return;
    if ((await _db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['note', copyId])).isNotEmpty) return;
    final copy = await files.importBytes(bytes, folderId: folderId, id: copyId, deliberate: false);
    final title = ((await _db.query('notes', columns: ['title'], where: 'id = ?', whereArgs: [copy.noteId])).single['title'] as String?) ?? '';
    await _db.update('notes', {'title': '${title.isEmpty ? tr('Untitled') : title} (${tr('from before the sync')})'}, where: 'id = ?', whereArgs: [copy.noteId]);
    await notes.setTimes(copy.noteId,
        created: DateTime.fromMillisecondsSinceEpoch(info.created == 0 ? Hlc.ms(info.version) : info.created),
        edited: DateTime.fromMillisecondsSinceEpoch(Hlc.ms(info.version)),
        hlc: info.version);
    await _setLineage(copy.noteId, (cur: info.version, anc: info.ancestors));
  }

  /// Keeps the lock of the note [id] as it is here (its version [version]) as a locked note of its own, once - like [_keepCopy], with the
  /// same id on every device. It opens with the same secret (it is the same lock) and has no title in the lists until it is opened.
  Future<void> _keepLockedCopy(String id, int version, String? folderId, List<int> ancestors) async {
    final copyId = SyncLibrary.copyId(id, version);
    if ((await _db.query('notes', columns: ['id'], where: 'id = ?', whereArgs: [copyId])).isNotEmpty) return;
    if ((await _db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['note', copyId])).isNotEmpty) return;
    final lock = await notes.locks.lockRow(id);
    if (!SealedLock.sendable(lock)) return;
    final times = await notes.noteTimes(id);
    await _db.insert('notes', {
      'id': copyId,
      'title': '',
      'created_at': (times?.created ?? DateTime.fromMillisecondsSinceEpoch(Hlc.ms(version))).millisecondsSinceEpoch,
      'updated_at': Hlc.ms(version),
      'hlc': version,
      'folder_id': folderId,
    });
    await notes.locks.putLock(
      copyId,
      lock!.aadVersion >= 1
          ? lock.copyWith(open: false, aadNoteId: lock.aadNoteId ?? id, aadOriginVersion: lock.aadOriginVersion ?? version)
          : lock.copyWith(open: false),
    );
    await _setLineage(copyId, (cur: version, anc: ancestors));
  }

  Future<void> _applyPlace(SyncNote info) async {
    final folderOk = info.folderId != null && (await _db.query('folders', columns: ['id'], where: 'id = ?', whereArgs: [info.folderId])).isNotEmpty;
    await _db.update(
      'notes',
      {'folder_id': folderOk ? info.folderId : null, 'favorite': info.favorite ? 1 : 0, 'deleted_at': info.deletedAt},
      where: 'id = ?',
      whereArgs: [info.id],
    );
  }

  /// Keeps a note as it is told of in the manifest, without its content: a row with the title, the times and the place, marked in
  /// `sync_stubs`. Its content never leaves this device ([noteBytes]), and comes when it is asked for ([request]).
  Future<void> _applyStub(SyncNote info, String? title, {required bool meta, required bool isNew}) async {
    if (isNew) {
      await _db.insert('notes', {'id': info.id, 'title': title ?? '', 'created_at': info.created, 'updated_at': Hlc.ms(info.version), 'hlc': info.version});
      await _db.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['note', info.id]);
    } else if (title != null) {
      await _db.update('notes', {'title': title}, where: 'id = ?', whereArgs: [info.id]);
    }
    await _db.insert('sync_stubs', {'id': info.id}, conflictAlgorithm: ConflictAlgorithm.ignore);
    await notes.setTimes(info.id,
        created: DateTime.fromMillisecondsSinceEpoch(info.created == 0 ? Hlc.ms(info.version) : info.created),
        edited: DateTime.fromMillisecondsSinceEpoch(Hlc.ms(info.version)),
        hlc: info.version);
    await _setLineage(info.id, (cur: info.version, anc: info.ancestors));
    if (meta || isNew) await _applyPlace(info);
  }

  /// Whether the note [id] here is the same as the note file [bytes].
  Future<bool> _same(String id, Uint8List bytes) async {
    final here = await files.exportBytes(id, recordings: false);
    return here != null && sameNoteContent(here, bytes);
  }

  /// The id of the copy of the note [id] as it was at [version]: the same on every device, so that two devices that both keep it
  /// (three changed the note at once) keep one note between them, not two.
  static String copyId(String id, int version) =>
      'k${sha256.convert(utf8.encode('$id@$version')).bytes.take(12).map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';

  /// Keeps what is here of a note that is about to be replaced (its [version]) as a note of its own - once: a copy that is there, or
  /// was there and was deleted, is not made again.
  Future<void> _keepCopy(String id, int version, String title, String? folderId, List<int> ancestors) async {
    final copyId = SyncLibrary.copyId(id, version);
    if ((await _db.query('notes', columns: ['id'], where: 'id = ?', whereArgs: [copyId])).isNotEmpty) return;
    if ((await _db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['note', copyId])).isNotEmpty) return;
    final bytes = await files.exportBytes(id);
    if (bytes == null) return;
    final copy = await files.importBytes(bytes, folderId: folderId, id: copyId, deliberate: false);
    final name = title.isEmpty ? tr('Untitled') : title;
    await _db.update('notes', {'title': '$name (${tr('from before the sync')})'}, where: 'id = ?', whereArgs: [copy.noteId]);
    // its times are those of what it keeps: on every device that keeps it, it is the same note in the same version
    final times = await notes.noteTimes(id);
    await notes.setTimes(copy.noteId, created: times?.created ?? DateTime.fromMillisecondsSinceEpoch(Hlc.ms(version)), edited: DateTime.fromMillisecondsSinceEpoch(Hlc.ms(version)), hlc: version);
    await _setLineage(copy.noteId, (cur: version, anc: ancestors));
  }

  Future<void> deleteNote(String id, {int? at}) => _oneAtATime(id, () async {
        _st.applying.add(id);
        try {
          await notes.deleteNote(id, deletedAt: at);
          await Future<void>.delayed(Duration.zero,); // (the news of it reaches those who listen while it still counts as the sync's own)
        } finally {
          _st.applying.remove(id);
        }
      });

  // ---- changes made outside the app (a note file in the cloud folder that was dropped in, edited, renamed or deleted in a web page)

  /// Whether a note with this id was deleted here (so that a file that is left over in a folder does not bring it back).
  Future<bool> hasTombstone(String id) async => (await _db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['note', id])).isNotEmpty;

  /// Takes [bytes], a note file that was changed outside the app, in as the new content of the note [id]: as an edit made here (the note
  /// gets a new version, so that it is published like any edit). False when the note is open in an editor (the file is looked at again later).
  Future<bool> takeOutsideEdit(String id, Uint8List bytes) => _oneAtATime(id, () async {
        if (_isBusy(id)) return false;
        await files.restoreDeliberately(id, bytes);
        await _db.update('notes', {'updated_at': DateTime.now().millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [id]); // (the trigger moves the version on)
        _db.tellWritten((changes) => changes.add(RepoKind.note, [id]));
        return true;
      });

  /// Makes a note of [bytes], a note file found in the cloud folder. With [id] it keeps the id inside the file (null when a note, or a deleted
  /// note, has it already); without, it is a copy with an id of its own. [stem], the file's name, is the title when the file has none.
  Future<String?> importOutsideNote(Uint8List bytes, {String? id, String? folderId, String? stem}) async {
    if (id != null && (await hasTombstone(id) || (await _db.query('notes', columns: ['id'], where: 'id = ?', whereArgs: [id])).isNotEmpty)) return null;
    final r = await files.importBytes(bytes, folderId: folderId, id: id, deliberate: false);
    if (r.title.trim().isEmpty && stem != null && stem.isNotEmpty) await notes.renameNote(r.noteId, stem);
    return r.noteId;
  }

  Future<void> deleteFolder(String id, {int? at}) async {
    _st.applying.add(id);
    try {
      await notes.deleteFolder(id, deletedAt: at);
      await Future<void>.delayed(Duration.zero);
    } finally {
      _st.applying.remove(id);
    }
  }

  /// Hashes the text of the manifest, for telling a device that nothing changed (kept for the log).
  static int fingerprint(SyncManifest m) => jsonEncode(m.toJson()).hashCode;
}
