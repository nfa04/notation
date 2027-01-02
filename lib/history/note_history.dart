import 'package:notation_content/util/apart.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'dart:ui';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/history/commit_graph.dart';
import 'package:notation_content/history/pdf_page_merge.dart';
import 'package:notation_content/history/three_way.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:notation_content/collab/note_delta.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'package:notation_content/data/file_digest.dart';
import '../core/hlc.dart';
import '../data/lock_repository.dart' show LockRepository;
import 'package:notation_content/data/note_file.dart';
import '../data/note_file_service.dart';
import '../data/note_repository.dart';
import 'package:notation_content/data/safe_zip.dart';
import '../l10n/language.dart';
import '../util/whole_number.dart';
import 'version_diff.dart' show matchLines;
import 'pdf_pages_change.dart';

export 'pdf_pages_change.dart' show PdfBytes, PdfPagesChange;

part 'history_exchange.dart';

/// Why a version was made.
enum VersionReason {
  /// Now and then while the note was being changed.
  edit,

  /// When the note was left after a change.
  left,

  /// Just before changes from someone else were taken in.
  merge,

  /// Just before an earlier version was restored.
  restore,

  /// Just before the note joined a live session (which takes in the other side's note).
  joined,

  /// The person saved it, with a name.
  manual,

  /// Just before the note was switched to another branch (or a branch was made from an earlier version).
  branch,

  /// Just before the assistant changed the note (the label says what it was about to do).
  assistantBefore,

  /// Just after the assistant changed the note: the note as the assistant made it (the label says what it did).
  assistant,

  /// Another line of versions was taken in: the note with it.
  merged,

  /// What one version changed was put into the note.
  picked,

  /// What one version changed was taken back out of the note.
  reverted,

  /// Changes that were set aside (a stash).
  stash,
}

/// The note could not be written after a change from history was put into it: the screen has the change, the database does not yet.
class NotSaved extends StateError {
  NotSaved() : super(tr('The note could not be saved. It is tried again; nothing was recorded in the history.'));
}

/// What a [PreparedMerge] does.
enum HistoryOperation { merge, cherryPick, revert }

/// The versions a merge, cherry-pick or revert needs, read once: [run] says what it comes to for the note as it is, as often as
/// somebody changes their mind about what to take.
class PreparedMerge {
  final NoteData base;
  final ParsedNoteFile theirs;

  /// The version that is taken in (merge: where the branch is), picked or reverted.
  final NoteVersion version;

  /// What is on the pages of the PDFs the three have, by the checksum of the file, and the bytes of those of theirs and of the note.
  /// Empty where all three have the same pages.
  final Map<String, List<PagePrint>> _prints;
  final Map<String, Uint8List> _theirPdfs, _ourPdfs;

  PreparedMerge(this.base, this.theirs, this.version,
      [this._prints = const {}, this._theirPdfs = const {}, this._ourPdfs = const {}]);

  /// The key under which the pages of the PDF are picked (in [run]'s `only`) and a conflict about them is settled (in `choices`).
  static const pagesKey = 'pdf-pages';

  MergeResult run(NoteData current, {Set<String>? only, Map<String, MergeSide> choices = const {}}) {
    final pages = _pages(current, only, choices);
    final pictures = NoteHistory.picturesByPath(theirs);
    final result = threeWay(base, current, theirs.note, only: only, choices: choices, readImage: (path) => pictures[path], pages: pages);
    // (what is taken from history is chosen now: it wins over what another device still has of how handwriting is shown)
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final op in result.ops) {
      if (op.kind == ElementKind.look) op.data['at'] = now;
    }
    return result;
  }

  /// Where the PDF pages of the three are in the result; null where there is nothing to do about them.
  PageMergeResult? _pages(NoteData current, Set<String>? only, Map<String, MergeSide> choices) {
    // (what was there before does not matter where both have the same pages and there was no PDF then)
    if (NoteHistory.samePdfPages(theirs.note, current) && (!hasPdf(base) || NoteHistory.samePdfPages(base, current))) return null;
    if (!hasPdf(base) || !hasPdf(theirs.note) || !hasPdf(current)) throw PdfPagesDiffer();
    PageState state(NoteData note) =>
        pageStateOf(note, _prints, NoteHistory.thingsByPage(note)) ?? (throw StateError(tr('The note changed while you were looking: please look again.')));
    return mergePages(state(base), state(current), state(theirs.note),
        take: choices[pagesKey] == MergeSide.theirs ? PageSource.theirs : PageSource.ours, apply: only == null || only.contains(pagesKey));
  }

  /// The PDFs [result] (of [run] for [current]) gives the note; null where it leaves them as they are.
  PdfPagesChange? pagesChange(NoteData current, MergeResult result) {
    final merged = result.pages;
    if (merged == null || !merged.changesOurs) return null;
    return PdfPagesChange([
      for (final (:from, :file) in merged.files)
        if ((from == PageSource.ours ? current : theirs.note) case final note)
          (
            name: pdfNames(note)[file],
            sha256: pdfSums(note)[file],
            pages: _prints[pdfSums(note)[file]]!.length,
            bytes: (from == PageSource.ours ? _ourPdfs : _theirPdfs)[pdfSums(note)[file]]!,
          ),
    ], merged.layout);
  }
}

/// An earlier state of a note.
class NoteVersion {
  final String id;
  final String noteId;
  final DateTime at;

  /// Saved by the person (kept until they delete it), as opposed to made by the app (thinned out over time).
  final bool manual;
  final String? label;
  final VersionReason reason;

  /// Whose changes came in right after it ([VersionReason.merge]).
  final String? who;

  /// The line of versions it belongs to ([NoteHistory.mainBranch] unless the note was on a branch).
  final String branch;

  /// The bytes it takes on disk on its own (the PDF and pictures it shares with other versions are not counted).
  final int size;

  /// The version it was made from (null: the first), and for a merge the version of the other line.
  final String? parent, mergeParent;

  /// Its name on every device (null until it was worked out, for a version from before there were such names).
  final String? commit;

  /// The name of the person who made it.
  final String? author;

  final String _file;
  final String _fingerprint;

  /// Whether every picture and PDF of the note was there when the version was made.
  bool get complete => !_fingerprint.contains('!');

  /// The fingerprint of the note's content, without the mark of what was missing.
  String get _content => _fingerprint.split('!').first;

  static String _missingMark(List<int> list) => '!${sha1.convert(list)}';

  const NoteVersion._(this.id, this.noteId, this.at, this.manual, this.label, this.reason, this.who, this.branch, this.size, this._file, this._fingerprint,
      {this.parent, this.mergeParent, this.commit, this.author});

  /// The versions it was made from.
  List<String> get parents => [?parent, ?mergeParent];

  static NoteVersion _fromRow(Map<String, Object?> r) => NoteVersion._(
        r['id'] as String,
        r['note_id'] as String,
        DateTime.fromMillisecondsSinceEpoch(r['created_at'] as int),
        r['manual'] == 1,
        r['label'] as String?,
        VersionReason.values.where((v) => v.name == r['reason']).firstOrNull ?? VersionReason.edit,
        r['who'] as String?,
        r['branch'] as String? ?? NoteHistory.mainBranch,
        r['size'] as int? ?? 0,
        r['file'] as String,
        r['fingerprint'] as String,
        parent: r['parent'] as String?,
        mergeParent: r['merge_parent'] as String?,
        commit: r['commit_hash'] as String?,
        author: r['author'] as String?,
      );
}

/// A line of versions of a note: the main one, or one that was branched off to try something without touching the rest.
class NoteBranch {
  final String name;

  /// The version it began from (null for the main branch).
  final String? base;
  final DateTime created;

  /// The note is on this branch now: the versions made from now on are added to it.
  final bool active;

  const NoteBranch(this.name, this.base, this.created, this.active);
}

/// What taking the changes of a branch into the note comes to.
class BranchMerge {
  /// The changes to apply to the note (see `NoteHistory.restoreChanges`), with the pictures' bytes.
  final List<CollabOp> changes;

  /// Things changed on both sides in different ways: the note keeps its own.
  final int conflicts;

  /// The version the branch is at: the next merge begins from there.
  final NoteVersion head;

  /// Everything the branch offers, for choosing from it.
  final MergeResult result;

  /// The PDFs the note is given, where the branch changed its pages.
  final PdfPagesChange? pages;

  const BranchMerge(this.changes, this.conflicts, this.head, this.result, [this.pages]);

  bool get isEmpty => changes.isEmpty && pages == null;
}

/// Where each thing of a note comes from: the version it first appeared in with the look it has now (a thing that changed
/// since is from the version where it last changed), for the drawings, text boxes, pictures and highlights by `kind:id`,
/// and for each line of the written document.
class NoteBlame {
  /// The versions the note went through, oldest first (the branch's, after the part of the branch it was made from).
  final List<NoteVersion> versions;

  /// The index in [versions] of the version each thing is from; -1: it is from before the oldest kept version; [versions].length: it
  /// is not in any version yet (made after the newest).
  final Map<String, int> origin;

  /// The same for each line of the written document, and the lines.
  final List<int> lineOrigin;
  final List<String> lines;

  const NoteBlame(this.versions, this.origin, this.lineOrigin, this.lines);

  /// How many things (not lines) are from each version.
  Map<int, int> get counts {
    final out = <int, int>{};
    for (final i in origin.values) {
      out[i] = (out[i] ?? 0) + 1;
    }
    return out;
  }
}

/// The PDF pages of a version are not those of the note: putting its drawings on them would put them on the wrong pages.
class PdfPagesDiffer extends StateError {
  PdfPagesDiffer() : super(tr('The PDF pages of that version are not the ones the note has now, so it cannot be put into the note.'));
}

/// The history of notes: earlier states, made by the app now and then (and before anything from someone else is taken
/// in), or saved by the person with a name. A version is the note file of the note ([noteFileEntries]) without its
/// PDF and pictures: those are kept once in a folder of their own by their checksum, so a hundred versions of a note
/// made from a big PDF hold the PDF once.
///
/// Versions the app makes are thinned out as they get older ([keep]); the ones the person saved are kept until they
/// delete them.
class NoteHistory extends ChangeNotifier {
  final NoteRepository _notes;
  final Future<Directory> Function() _support;
  final DateTime Function() _now;

  /// The least time between two versions made while a note is being changed.
  final Duration every;

  /// How long after a save the version is made (so that it is not made in the middle of a stroke of changes).
  final Duration settle;

  NoteHistory(this._database, this._notes,
      {Future<Directory> Function()? supportDirectory,
      DateTime Function()? now,
      Future<List<PagePrint>> Function(Uint8List bytes, String sum)? pagePrints,
      this.every = const Duration(minutes: 10),
      this.settle = const Duration(seconds: 10)})
      : _support = supportDirectory ?? getApplicationSupportDirectory,
        _pagePrints = pagePrints ?? pdfPagePrints,
        _now = now ?? DateTime.now;

  final Database _database;

  /// Reads what is on the pages of a PDF (see [pdfPagePrints]), and what it read, by the file's checksum.
  final Future<List<PagePrint>> Function(Uint8List bytes, String sum) _pagePrints;
  final Map<String, List<PagePrint>> _printed = {};

  /// What reads and writes go to: inside [_atomically], its transaction.
  DatabaseExecutor get _db => (Zone.current[#historyTransaction] as DatabaseExecutor?) ?? _database;

  /// [job] as one transaction, or as part of the one it is already in.
  Future<T> _transaction<T>(Future<T> Function(DatabaseExecutor txn) job) {
    final held = Zone.current[#historyTransaction] as DatabaseExecutor?;
    return held != null ? job(held) : _database.transaction(job);
  }

  /// Runs [job] so that all it writes is written, or none of it. Version files it takes out are deleted only afterwards. The job may
  /// only use the history's own tables: anything else would wait for the transaction, and the transaction for it.
  Future<void> _atomically(Future<void> Function() job) async {
    final files = <String>[];
    await _database.transaction((txn) => runZoned(job, zoneValues: {#historyTransaction: txn, #historyFiles: files}));
    for (final f in files) {
      await _deleteFile(f);
    }
  }

  /// The name of the line of versions every note begins with.
  static const mainBranch = 'main';

  StreamSubscription<String>? _saves;

  /// The jobs that change the version files (a snapshot, a prune, a clean-up) run one after the other: the end of the last one queued.
  Future<void> _turn = Future<void>.value();

  /// The checksums of pictures and PDFs a snapshot has written (or is about to rely on) whose version row is not in the database yet: the
  /// sweeps that remove blobs nothing names must leave these alone (the number is how many snapshots hold the checksum).
  final Map<String, int> _inFlight = {};

  /// Versions an operation that is under way is about to rely on: not thinned out meanwhile.
  final Set<String> _held = {};

  /// The bytes the files of the shared folder take (each file once); null until they were counted (a clean-up or a sweep counts them, a snapshot adds to it).
  int? _blobBytes;

  /// Saved versions alone take more than the limit: nothing the app made is left to remove.
  bool _manualOverBudget = false;

  /// The key of the setting: the room all versions of all notes may take, in megabytes (absent: [defaultBudgetMb], 'none': no limit).
  static const budgetSetting = 'history_budget_mb';
  static const defaultBudgetMb = 2048;

  /// The choices the person has, in megabytes (null: no limit).
  static const budgetChoices = <int?>[500, 1024, 2048, 5120, null];

  /// The most the versions may take together, in bytes (null: no limit).
  Future<int?> budgetBytes() async {
    final raw = await _notes.settings.get(budgetSetting);
    if (raw == 'none') return null;
    return ((double.tryParse(raw ?? '') ?? defaultBudgetMb) * (1 << 20)).round();
  }

  /// Sets the limit in megabytes (null: none) and, if the versions are over it now, removes what the app made until they are not.
  Future<void> setBudget(int? megabytes) async {
    await _notes.settings.set(budgetSetting, megabytes == null ? 'none' : '$megabytes');
    await _oneAtATime(_enforceBudget);
    notifyListeners();
  }

  /// What the versions take now (the files of the versions and the shared pictures and PDFs), the limit, and whether the versions the
  /// person saved alone are over it.
  Future<({int total, int? budget, bool manualOverBudget})> usage() async {
    final total = await _totalBytes();
    return (total: total, budget: await budgetBytes(), manualOverBudget: _manualOverBudget);
  }

  Future<int> _zipBytes() async {
    final rows = await _db.rawQuery('SELECT COALESCE(SUM(size), 0) AS n FROM note_versions');
    return (rows.single['n'] as num).toInt();
  }

  Future<int> _totalBytes() async => await _zipBytes() + (_blobBytes ??= await _countBlobs());

  Future<int> _countBlobs() async {
    var n = 0;
    final blobs = await _dir('blobs');
    await for (final f in blobs.list()) {
      if (f is File) n += await f.length();
    }
    return n;
  }

  void _changed() => notifyListeners();

  final _edits = StreamController<String>.broadcast();

  /// The notes whose history the person changed (a branch, a tag, a name, a removal): for the sync, which saves of notes do not tell.
  Stream<String> get edits => _edits.stream;

  void _edited(String noteId) {
    if (!_edits.isClosed) _edits.add(noteId);
    notifyListeners();
  }

  /// Notes whose content just came from elsewhere, with what it was: no version is made of that by itself, as what brings the
  /// history along knows better which branch it belongs to. Once the person changes the note, it is versioned as ever.
  final Map<String, String> _arrived = {};

  /// Says that the note [noteId] is now what came from elsewhere.
  Future<void> markArrived(String noteId) async {
    final note = await _notes.loadNote(noteId);
    if (note != null) _arrived[noteId] = fingerprint(note);
  }

  /// A version made without anyone asking for it, at its moment.
  Future<void> _snapshotByItself(String noteId) async {
    final arrived = _arrived[noteId];
    if (arrived != null) {
      final note = await _notes.loadNote(noteId);
      if (note == null || fingerprint(note) == arrived) return;
      _arrived.remove(noteId);
    }
    await snapshot(noteId);
  }

  /// Makes now the versions that are waiting for their moment.
  Future<void> flush() async {
    for (final noteId in [..._pending.keys]) {
      _pending.remove(noteId)?.cancel();
      try {
        await _snapshotByItself(noteId);
      } catch (e) {
        debugPrint('[history] could not make a version: $e');
      }
    }
  }

  /// Thins out what takes more room than is allowed.
  Future<void> trim() => _oneAtATime(_enforceBudget);

  Future<T> _oneAtATime<T>(Future<T> Function() job) {
    final run = _turn.then((_) => job());
    _turn = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }
  final Map<String, Timer> _pending = {};

  /// Completes when no version is waiting to be made and none is being made (saves seen so far have all been dealt with).
  Future<void> idle() async {
    while (_starting.isNotEmpty || _pending.isNotEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    var turn = _turn;
    await turn;
    while (!identical(turn, _turn)) {
      turn = _turn;
      await turn;
    }
    if (_pending.isNotEmpty || _starting.isNotEmpty) return idle();
  }

  /// Starts making versions as notes are saved, and clears away files of versions that are gone.
  void start() {
    _saves ??= _notes.saved.listen(_saved);
    unawaited(cleanUp());
  }

  @override
  void dispose() {
    _saves?.cancel();
    unawaited(_edits.close());
    for (final t in _pending.values) {
      t.cancel();
    }
    super.dispose();
  }

  /// Forgets every version of [noteId] and the version that was about to be made: an encrypted note that is put away leaves no
  /// plain copies of itself behind.
  Future<void> forgetNote(String noteId, {bool wipe = false}) async {
    _pending.remove(noteId)?.cancel();
    // (in turn: a version that is being made now would otherwise come to be after its note's were forgotten)
    await _oneAtATime(() async {
      final versions = await _transaction((txn) async {
        final rows = await txn.query('note_versions', where: 'note_id = ?', whereArgs: [noteId]);
        await txn.delete('note_versions', where: 'note_id = ?', whereArgs: [noteId]);
        await txn.delete('note_branches', where: 'note_id = ?', whereArgs: [noteId]);
        await txn.delete('note_refs', where: 'note_id = ?', whereArgs: [noteId]);
        return [for (final r in rows) NoteVersion._fromRow(r)];
      });
      for (final v in versions) {
        _digested.remove(v.id);
        if (wipe) {
          await LockRepository.wipeFile(v._file);
        } else {
          await _deleteFile(v._file);
        }
      }
      await _collect(wipe: wipe);
    });
    notifyListeners();
  }

  /// The notes whose timer is being set: a save that comes while the last version is looked up must not set a second one.
  final Set<String> _starting = {};

  void _saved(String noteId) {
    if (_pending.containsKey(noteId) || !_starting.add(noteId)) return; // one is coming: it takes the note as it is then
    () async {
      try {
        final last = await _latest(noteId, automaticOnly: true);
        final due = last == null ? _now() : last.at.add(every);
        final wait = due.difference(_now());
        _pending[noteId] = Timer(wait > settle ? wait : settle, () {
          _pending.remove(noteId);
          unawaited(_snapshotByItself(noteId).catchError((Object e) {
            debugPrint('[history] could not make a version: $e');
          }));
        });
      } finally {
        _starting.remove(noteId);
      }
    }();
  }

  Future<Directory> _dir(String name) async => Directory(p.join((await _support()).path, 'versions', name)).create(recursive: true);

  /// The newest version of the branch the note is on (or of [branch]).
  Future<NoteVersion?> _latest(String noteId, {bool automaticOnly = false, String? branch}) async {
    final rows = await _db.query('note_versions',
        where: '${automaticOnly ? 'note_id = ? AND manual = 0 AND branch = ?' : 'note_id = ? AND branch = ?'} AND reason <> ?',
        whereArgs: [noteId, branch ?? await activeBranch(noteId), VersionReason.stash.name],
        orderBy: 'created_at DESC',
        limit: 1);
    return rows.isEmpty ? null : NoteVersion._fromRow(rows.single);
  }

  /// The versions of [noteId], newest first: of every branch, or only of [branch].
  Future<List<NoteVersion>> list(String noteId, {String? branch}) async {
    final rows = await _db.query('note_versions',
        where: branch == null ? 'note_id = ?' : 'note_id = ? AND branch = ?', whereArgs: [noteId, ?branch], orderBy: 'created_at DESC');
    return [for (final r in rows) NoteVersion._fromRow(r)];
  }

  Future<NoteVersion?> _byId(String id) async {
    final rows = await _db.query('note_versions', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : NoteVersion._fromRow(rows.single);
  }

  // ---- branches

  /// The branches of [noteId]: the main one first, then the others by when they were made.
  Future<List<NoteBranch>> branches(String noteId) async {
    final rows = await _db.query('note_branches', where: 'note_id = ? AND name <> ? AND deleted = 0', whereArgs: [noteId, mainBranch], orderBy: 'created_at');
    final others = [for (final r in rows) NoteBranch(r['name'] as String, r['base'] as String?, DateTime.fromMillisecondsSinceEpoch(r['created_at'] as int), r['active'] == 1)];
    return [NoteBranch(mainBranch, null, DateTime.fromMillisecondsSinceEpoch(0), !others.any((b) => b.active)), ...others];
  }

  /// The name of the branch the note is on.
  Future<String> activeBranch(String noteId) async {
    final rows = await _db.query('note_branches', columns: ['name'], where: 'note_id = ? AND active = 1', whereArgs: [noteId], limit: 1);
    return rows.isEmpty ? mainBranch : rows.single['name'] as String;
  }

  /// [at]: when the person chose it (null: now), so that another device can tell which choice is the later one.
  Future<void> _activate(String noteId, String name, {int? at}) async {
    final last = (await _db.rawQuery('SELECT MAX(activated) AS n FROM note_branches WHERE note_id = ?', [noteId])).single['n'];
    final when = at ?? Hlc.tick(last == null ? null : wholeNumber(last));
    final head = name == mainBranch ? await this.head(noteId, name) : null;
    await _transaction((txn) async {
      await txn.update('note_branches', {'active': 0}, where: 'note_id = ?', whereArgs: [noteId]);
      final changed = await txn.update('note_branches', {'active': name == mainBranch ? 0 : 1, 'activated': when}, where: 'note_id = ? AND name = ?', whereArgs: [noteId, name]);
      if (changed == 0 && name == mainBranch) {
        await txn.insert('note_branches', {'note_id': noteId, 'name': name, 'created_at': 0, 'active': 0, 'activated': when, 'head': head?.id});
      }
    });
  }

  /// The version [branch] is at; a branch with no version of its own yet is at the version it began from.
  Future<NoteVersion?> head(String noteId, String branch) async {
    final rows = await _db.query('note_branches', columns: ['head', 'base'], where: 'note_id = ? AND name = ?', whereArgs: [noteId, branch], limit: 1);
    final at = rows.isEmpty ? null : rows.single['head'] as String?;
    final there = at == null ? null : await _byId(at);
    if (there != null) return there;
    final own = await _latest(noteId, branch: branch);
    if (own != null || branch == mainBranch) return own;
    final base = rows.isEmpty ? null : rows.single['base'] as String?;
    return base == null ? null : _byId(base);
  }

  /// Puts [branch] at the version [id] (the main line gets its row the first time).
  Future<void> _setHead(String noteId, String branch, String id) async {
    final hlc = Hlc.tick(await _clockOf('note_branches', 'note_id = ? AND name = ?', [noteId, branch]));
    final changed = await _db.update('note_branches', {'head': id, 'hlc': hlc}, where: 'note_id = ? AND name = ?', whereArgs: [noteId, branch]);
    if (changed == 0) {
      await _db.insert('note_branches', {'note_id': noteId, 'name': branch, 'created_at': 0, 'active': 0, 'head': id, 'hlc': hlc});
    }
  }

  /// What every version of [noteId] was made from, and when each was made.
  Future<({Parents parents, Map<String, int> times})> graph(String noteId) async {
    final all = await list(noteId);
    return (parents: {for (final v in all) v.id: v.parents}, times: {for (final v in all) v.id: v.at.millisecondsSinceEpoch});
  }

  /// Makes a branch called [name] and puts the note on it: from the note as it is now (kept as a version of the branch it is on first),
  /// or from the earlier [version] (the note is kept as it is first; the caller then makes the note what [version] was). The versions
  /// made from now on belong to the new branch. Throws if the name is taken or empty.
  Future<NoteBranch> createBranch(String noteId, String name, {NoteVersion? from}) async {
    final clean = name.trim();
    if (clean.isEmpty || clean.toLowerCase() == mainBranch) throw StateError(tr('"{name}" cannot be the name of a branch.', {'name': clean}));
    if ((await branches(noteId)).any((b) => b.name.toLowerCase() == clean.toLowerCase())) throw StateError(tr('There is a branch called "{name}" already.', {'name': clean}));
    final created = _now();
    final base = await _oneAtATime(() async {
      // (the version branched from must not be thinned out by the keeping of the note as it is, just before)
      if (from != null) _held.add(from.id);
      try {
        final here = await _snapshot(noteId, reason: VersionReason.branch, asked: true);
        final base = from == null ? here : await _byId(from.id);
        if (here == null || base == null) throw StateError(tr('This note cannot have branches (it is encrypted, or gone)'));
        _requireWhole(here);
        if (from != null) await _checkPdfPages(noteId, base);
        // (the name of a branch that was deleted is free again: the marker that it was gives way)
        final hlc = Hlc.tick(await _clockOf('note_branches', 'note_id = ? AND name = ?', [noteId, clean]));
        await _db.insert('note_branches', {'note_id': noteId, 'name': clean, 'base': base.id, 'head': base.id, 'created_at': created.millisecondsSinceEpoch, 'active': 0, 'hlc': hlc},
            conflictAlgorithm: ConflictAlgorithm.replace);
        await _activate(noteId, clean);
        return base;
      } finally {
        if (from != null) _held.remove(from.id);
      }
    });
    _edited(noteId);
    return NoteBranch(clean, base.id, created, true);
  }

  /// Puts the note on [name]: the note as it is now is kept as a version of the branch it was on. Returns the version the branch is at,
  /// which the caller makes the note (null: nothing to change).
  Future<NoteVersion?> switchTo(String noteId, String name) async {
    if (!(await branches(noteId)).any((b) => b.name == name)) throw StateError(tr('There is no branch called "{name}".', {'name': name}));
    if (await activeBranch(noteId) == name) return null;
    await _oneAtATime(() async {
      // (without the note as it is kept first, switching would lose it)
      final here = await _snapshot(noteId, reason: VersionReason.branch, asked: true);
      if (here == null) throw StateError(tr('This note cannot have branches (it is encrypted, or gone)'));
      _requireWhole(here);
      final there = await head(noteId, name);
      if (there != null) await _checkPdfPages(noteId, there);
      await _activate(noteId, name);
    });
    _edited(noteId);
    return head(noteId, name);
  }

  /// The note as it is, kept before something replaces what is in it. Throws, so that nothing is replaced, where that cannot be done
  /// in full.
  Future<NoteVersion> safetySnapshot(String noteId, {required VersionReason reason, String? who}) async {
    final kept = await snapshot(noteId, reason: reason, asked: true, who: who);
    _requireWhole(kept);
    return kept!;
  }

  void _requireWhole(NoteVersion? kept) {
    if (kept == null) throw NotSaved();
    if (!kept.complete) throw StateError(tr('A picture or PDF of this note is missing on this device. Wait for it, or remove it from the note, first.'));
  }

  /// Puts the note back on [name] without keeping a version: for when what [switchTo] or [createBranch] began could not be carried
  /// out, and the note is still what it was.
  Future<void> returnTo(String noteId, String name) async {
    await _oneAtATime(() => _activate(noteId, name));
    notifyListeners();
  }

  /// Removes [name] and its versions. Not the main branch, not the one the note is on, not one that another branch began from.
  Future<void> deleteBranch(String noteId, String name) async {
    if (name == mainBranch) throw StateError(tr('The main branch cannot be deleted.'));
    if (await activeBranch(noteId) == name) throw StateError(tr('The note is on this branch: switch to another one first.'));
    await _oneAtATime(() async {
      final versions = await list(noteId, branch: name);
      final ids = {for (final v in versions) v.id};
      final dependent = await _db.query('note_branches', where: 'note_id = ? AND name <> ? AND deleted = 0', whereArgs: [noteId, name]);
      if (dependent.any((r) => ids.contains(r['base']))) throw StateError(tr('Another branch began from a version of this one.'));
      // what a tag or a stash names, or another branch is at (and all that was made from), stays
      final g = await graph(noteId);
      final kept = await _namedVersions(noteId);
      for (final other in {NoteHistory.mainBranch, for (final r in dependent) r['name'] as String}) {
        final at = await head(noteId, other);
        if (at != null) kept.add(at.id);
      }
      final reached = {for (final id in kept) ...ancestorsOf(g.parents, id)};
      // (the marker of the branch says which version it was at, so that another device can tell whether this one had seen all of it)
      final at = await head(noteId, name);
      await _markDeleted('note_branches', 'note_id = ? AND name = ?', [noteId, name]);
      await _db.update('note_branches', {'head': at?.commit, 'base': null}, where: 'note_id = ? AND name = ?', whereArgs: [noteId, name]);
      await _remove([for (final v in versions) if (!reached.contains(v.id)) v]);
      await _collect();
    });
    _edited(noteId);
  }

  Future<int?> _clockOf(String table, String where, List<Object?> args) async {
    final rows = await _db.query(table, columns: ['hlc'], where: where, whereArgs: args, limit: 1);
    final at = rows.isEmpty ? null : rows.single['hlc'];
    return at == null ? null : wholeNumber(at);
  }

  /// Deletes branches, tags or stashes by leaving a marker that they are gone: a row that was simply taken out would be sent back by a
  /// device that still has it.
  Future<void> _markDeleted(String table, String where, List<Object?> args) async {
    final key = table == 'note_refs' ? ['note_id', 'kind', 'name'] : ['note_id', 'name'];
    for (final r in await _db.query(table, where: '$where AND deleted = 0', whereArgs: args)) {
      await _db.update(table, {'deleted': 1, 'hlc': Hlc.tick(r['hlc'] == null ? null : wholeNumber(r['hlc']))},
          where: [for (final k in key) '$k = ?'].join(' AND '), whereArgs: [for (final k in key) r[k]]);
    }
  }

  Future<Set<String>> _namedVersions(String noteId) async => {
        for (final r in await _db.query('note_refs', columns: ['target'], where: 'note_id = ? AND deleted = 0', whereArgs: [noteId])) r['target'] as String,
      };

  /// The versions of [noteId] that are not thinned out: where each branch is and began, what a tag or a stash names, and what the
  /// branches last had in common (which merging them compares with).
  Future<Set<String>> _needed(String noteId) async {
    final out = {...await _namedVersions(noteId), ..._held};
    final rows = await _db.query('note_branches', columns: ['name', 'base'], where: 'note_id = ? AND deleted = 0', whereArgs: [noteId]);
    final names = {mainBranch, for (final r in rows) r['name'] as String};
    final heads = <String>[];
    for (final name in names) {
      final at = await head(noteId, name);
      if (at != null) heads.add(at.id);
    }
    out.addAll(heads);
    out.addAll([for (final r in rows) if (r['base'] != null) r['base'] as String]);
    final g = await graph(noteId);
    for (var i = 0; i < heads.length; i++) {
      for (var j = i + 1; j < heads.length; j++) {
        final common = mergeBase(g.parents, g.times, heads[i], heads[j]);
        if (common != null) out.add(common);
      }
    }
    return out;
  }

  /// Takes [gone] out of the graph: what was made from one of them is then made from what that one was made from, and a branch that
  /// was at one of them moves there too. Their files are deleted; the shared ones are left to [_collect].
  /// Takes [gone] out of the graph, joining what was made from each to what it was made from. A marker is left so that another device
  /// does not send it back; [thinned]: it was only thinned out here, which the others need not do too.
  Future<void> _remove(List<NoteVersion> gone, {bool thinned = false}) async {
    if (gone.isEmpty) return;
    await _transaction((txn) async {
      for (final v in gone) {
        final rows = await txn.query('note_versions', columns: ['parent', 'merge_parent', 'hlc'], where: 'id = ?', whereArgs: [v.id]);
        if (rows.isEmpty) continue;
        if (v.commit != null) {
          // the marker says what it was made from, and (for one deleted) what the person here knew of it
          final from = <String>[];
          for (final id in [rows.single['parent'], rows.single['merge_parent']].whereType<String>()) {
            final parent = await txn.query('note_versions', columns: ['commit_hash'], where: 'id = ?', whereArgs: [id]);
            if (parent.isNotEmpty && parent.single['commit_hash'] != null) from.add(parent.single['commit_hash'] as String);
          }
          await txn.insert(
              'note_refs',
              {'note_id': v.noteId, 'kind': thinned ? 'pruned' : 'gone', 'name': v.commit, 'target': jsonEncode({'hlc': rows.single['hlc'], 'from': from}), 'created_at': _now().millisecondsSinceEpoch, 'hlc': Hlc.tick(null)},
              conflictAlgorithm: ConflictAlgorithm.replace);
        }
        final first = rows.single['parent'] as String?, second = rows.single['merge_parent'] as String?;
        final up = first ?? second;
        if (second != null && second != up) {
          await txn.update('note_versions', {'merge_parent': second}, where: 'parent = ? AND merge_parent IS NULL', whereArgs: [v.id]);
        }
        await txn.update('note_versions', {'parent': up}, where: 'parent = ?', whereArgs: [v.id]);
        await txn.update('note_versions', {'merge_parent': up}, where: 'merge_parent = ?', whereArgs: [v.id]);
        await txn.rawUpdate('UPDATE note_versions SET merge_parent = NULL WHERE note_id = ? AND merge_parent = parent', [v.noteId]);
        await txn.update('note_branches', {'head': up}, where: 'note_id = ? AND head = ? AND deleted = 0', whereArgs: [v.noteId, v.id]);
        await txn.update('note_branches', {'base': up}, where: 'note_id = ? AND base = ?', whereArgs: [v.noteId, v.id]);
        await txn.delete('note_versions', where: 'id = ?', whereArgs: [v.id]);
      }
    });
    for (final v in gone) {
      final later = Zone.current[#historyFiles] as List<String>?;
      if (later != null) {
        later.add(v._file);
      } else {
        await _deleteFile(v._file);
      }
      _digested.remove(v.id);
    }
  }

  /// What taking the changes of the branch [source] into the note [current] (on the branch it is on) comes to: what the branch changed
  /// since the two last had the same, put into the note ([threeWay]). What both changed differently stays as the note has it unless
  /// [choices] says otherwise.
  Future<BranchMerge> mergeChanges(String noteId, String source, NoteData current, {Set<String>? only, Map<String, MergeSide> choices = const {}}) async {
    final prepared = await prepareMerge(noteId, source);
    final result = prepared.run(current, only: only, choices: choices);
    final pagesInDoubt = result.pages?.conflict == true && !choices.containsKey(PreparedMerge.pagesKey);
    return BranchMerge(result.ops, result.conflicts.length + (pagesInDoubt ? 1 : 0), prepared.version, result, prepared.pagesChange(current, result));
  }

  /// Reads what merging the branch [source] into the branch the note is on needs.
  Future<PreparedMerge> prepareMerge(String noteId, String source) async {
    final active = await activeBranch(noteId);
    if (source == active) throw StateError(tr('A branch cannot be merged into itself.'));
    final theirs = await head(noteId, source);
    final ours = await head(noteId, active);
    final g = await graph(noteId);
    final baseId = theirs == null || ours == null ? null : mergeBase(g.parents, g.times, ours.id, theirs.id);
    final base = baseId == null ? null : await _byId(baseId);
    if (theirs == null || base == null) throw StateError(tr('The two branches have no version in common to compare with.'));
    return _prepared(await read(base), theirs, theirs);
  }

  /// Reads what putting just what [version] changed (from the version it was made from) into the note needs.
  /// With [from], an older version on the way to [version], it is all that changed from before [from] up to [version].
  Future<PreparedMerge> prepareCherryPick(NoteVersion version, {NoteVersion? from}) async {
    final first = from ?? version;
    final before = first.parent == null ? null : await _byId(first.parent!);
    return _prepared(before == null ? ParsedNoteFile(NoteData(id: version.noteId)) : await read(before), version, version);
  }

  /// Puts the branch the note is on on top of [onto]: the note becomes what [onto] holds, and what was done on this branch since the
  /// two parted is put into it again, one saved or tagged version at a time (and the newest), each kept as a version of its own.
  /// Where any of that changes what [onto] changed too, nothing at all is done (a merge can ask which to take).
  ///
  /// Where the branch was is kept under a tag. [current] is the note on screen, saved; [applyVersion] makes the note what a version
  /// holds, [applyChanges] puts changes into it. Returns how many versions were made.
  Future<int> rebase(String noteId, String onto,
      {required Future<NoteData> Function() current,
      required Future<void> Function(NoteVersion version) applyVersion,
      required Future<void> Function(List<CollabOp> changes) applyChanges,
      required String tag,
      void Function() Function(Map<int, int> oursPages)? keepPages}) async {
    final branch = await activeBranch(noteId);
    if (branch == onto) throw StateError(tr('The note is on that branch already.'));
    await current();
    await safetySnapshot(noteId, reason: VersionReason.restore);
    final old = await head(noteId, branch), target = await head(noteId, onto);
    if (old == null || target == null) throw StateError(tr('There is nothing on that branch yet.'));
    final parents = (await graph(noteId)).parents;
    bool before(String a, {required String of}) => a == of || isAncestor(parents, a, of: of);
    if (before(target.id, of: old.id)) throw StateError(tr('The branch is on top of that one already.'));

    // what this branch added, oldest first
    final added = <NoteVersion>[];
    NoteVersion? at = old;
    while (at != null && !before(at.id, of: target.id)) {
      if (at.mergeParent != null) throw StateError(tr('This branch has taken in another one since they parted: merge instead.'));
      added.add(at);
      at = at.parent == null ? null : await _byId(at.parent!);
    }
    if (at == null) throw StateError(tr('What the two branches began from is not kept any more: merge instead.'));
    final tagged = (await tags(noteId)).keys.toSet();
    final steps = [for (final v in added.reversed) if (v.id == old.id || v.manual || tagged.contains(v.id)) v];

    // worked out in memory first: all of it goes, or nothing is touched
    final onTarget = (await read(target)).note;
    final prepared = <PreparedMerge>[];
    var from = at;
    for (final step in steps) {
      final before = await read(from);
      final replay = await _prepared(before, step, step);
      // (the changes are put on top as they are, which pages that moved do not allow)
      if (!samePdfPages(replay.theirs.note, onTarget) || !samePdfPages(before.note, onTarget)) {
        throw StateError(tr('The PDF pages were changed on one of the two branches: merge instead.'));
      }
      final result = replay.run(onTarget);
      if (result.conflicts.isNotEmpty) throw StateError(tr('Both branches changed the same things: merge instead, which asks which to keep.'));
      final raw = Replica('rebase');
      for (final op in result.ops) {
        raw.apply(onTarget, op,
            makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
            saveImage: (id, bytes, ext) => 'rebase:$id.$ext',
            onNoteField: (f, d) => Replica.applyNoteField(onTarget, f, d));
      }
      prepared.add(replay);
      from = step;
    }

    await addTag(old, '$tag ${old.commit?.substring(0, 6) ?? ''}'.trim());
    var made = 0;
    try {
      await _oneAtATime(() => _setHead(noteId, branch, target.id));
      await applyVersion(target);
      for (var i = 0; i < steps.length; i++) {
        final result = prepared[i].run(await current());
        if (result.conflicts.isNotEmpty) throw StateError(tr('The note changed while this was done: nothing was moved.'));
        if (result.ops.isEmpty) continue;
        final keep = keepPages?.call(result.oursPages);
        await applyChanges(result.ops);
        keep?.call();
        await snapshot(noteId, reason: VersionReason.picked, asked: true, manual: steps[i].manual, label: steps[i].label);
        made++;
      }
    } on NotSaved {
      rethrow;
    } catch (_) {
      await _oneAtATime(() => _setHead(noteId, branch, old.id));
      await applyVersion(old);
      rethrow;
    }
    await _oneAtATime(() async {
      final now = await head(noteId, branch);
      // (said for the other devices: their branch at the old place moves along, instead of becoming a branch beside this one)
      if (now != null && old.commit != null) await _putMoved(noteId, old.commit!, now.id);
      await _db.update('note_branches', {'base': target.id}, where: 'note_id = ? AND name = ?', whereArgs: [noteId, branch]);
    });
    _edited(noteId);
    return made;
  }

  Future<void> _putMoved(String noteId, String from, String to) async {
    final hlc = Hlc.tick(await _clockOf('note_refs', "note_id = ? AND kind = 'moved' AND name = ?", [noteId, from]));
    await _db.insert('note_refs', {'note_id': noteId, 'kind': 'moved', 'name': from, 'target': to, 'created_at': _now().millisecondsSinceEpoch, 'hlc': hlc},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Reads what taking back what [version] changed, keeping what was done since, needs.
  Future<PreparedMerge> prepareRevert(NoteVersion version) async {
    final before = version.parent == null ? null : await _byId(version.parent!);
    if (before == null) throw StateError(tr('This is the oldest version that is kept: there is nothing before it to go back to.'));
    return _prepared(await read(version), before, version);
  }

  Future<PreparedMerge> _prepared(ParsedNoteFile base, NoteVersion theirs, NoteVersion version) async {
    final file = await read(theirs);
    await _putDocumentImages(file);
    final now = await _notes.loadNote(version.noteId);
    if (now == null || (samePdfPages(file.note, now) && (!hasPdf(base.note) || samePdfPages(base.note, now))) || !hasPdf(base.note) || !hasPdf(file.note) || !hasPdf(now)) {
      return PreparedMerge(base.note, file, version);
    }
    // the pages are not the same: what is on each is needed to find the pages of one in the other
    Map<String, Uint8List> pdfsOf(ParsedNoteFile of) => {
          for (final (i, sum) in pdfSums(of.note).indexed)
            sum: ?(i == 0 ? of.pdf : (i - 1 < of.morePdfs.length ? of.morePdfs[i - 1] : null)),
        };
    final ours = <String, Uint8List>{};
    final paths = [if (now.pdfs == null) now.pdfPath else for (final f in now.pdfs!.files) f.path];
    for (final (i, sum) in pdfSums(now).indexed) {
      final bytes = paths[i] == null ? null : await _read(paths[i]!);
      if (bytes == null) throw StateError(tr('The PDF of the note cannot be read.'));
      ours[sum] = bytes;
    }
    final theirPdfs = pdfsOf(file);
    for (final MapEntry(:key, :value) in {...pdfsOf(base), ...theirPdfs, ...ours}.entries) {
      _printed[key] ??= await _pagePrints(value, key);
    }
    return PreparedMerge(base.note, file, version, _printed, theirPdfs, ours);
  }

  /// The things on each page of [note], by `kind:id`, with what they are apart from the number of the page.
  static Map<int, Map<String, String>> thingsByPage(NoteData note) {
    final out = <int, Map<String, String>>{};
    for (final e in Replica.elementsOf(note).entries) {
      if (e.value.data['p'] case final int page) (out[page] ??= {})[e.key] = NoteDelta.digestOf({...e.value.data}..remove('p'));
    }
    return out;
  }

  /// Whether this device shows the tools that are behind the advanced switch.
  Future<bool> showsAdvanced() async => await _notes.settings.get('settings_advanced') == 'true';

  /// Notes that [merged], the version the branch [source] was at, was taken into the note: the note as it is now is kept as a version
  /// made from both lines, so that the next merge begins from there.
  Future<void> completeMerge(String noteId, String source, NoteVersion merged) async {
    final ours = await head(noteId, await activeBranch(noteId));
    final g = await graph(noteId);
    if (ours != null && isAncestor(g.parents, merged.id, of: ours.id)) return; // (the note had it all already)
    await _oneAtATime(() => _snapshot(noteId, reason: VersionReason.merged, asked: true, who: source, mergeOf: merged));
  }

  // ---- tags and stashes

  /// The tags of the versions of [noteId], by version.
  Future<Map<String, List<String>>> tags(String noteId) async {
    final out = <String, List<String>>{};
    for (final r in await _db.query('note_refs', where: "note_id = ? AND kind = 'tag' AND deleted = 0", whereArgs: [noteId], orderBy: 'name')) {
      (out[r['target'] as String] ??= []).add(r['name'] as String);
    }
    return out;
  }

  /// Names [version] [name]. A tag stays where it is put; the version it names is not thinned out.
  Future<void> addTag(NoteVersion version, String name) async {
    await _addRef(version.noteId, 'tag', name, version.id);
    _edited(version.noteId);
  }

  Future<void> removeTag(String noteId, String name) async {
    await _markDeleted('note_refs', "note_id = ? AND kind = 'tag' AND name = ?", [noteId, name]);
    _edited(noteId);
  }

  /// [name] as it is stored, if it can be given to a new [kind] of [noteId].
  Future<String> _freeName(String noteId, String kind, String name) async {
    final clean = name.trim();
    if (clean.isEmpty) throw StateError(tr('A name is needed.'));
    final there = await _db.query('note_refs', columns: ['name'], where: 'note_id = ? AND kind = ? AND name = ? AND deleted = 0', whereArgs: [noteId, kind, clean]);
    if (there.isNotEmpty) throw StateError(tr('"{name}" is taken already.', {'name': clean}));
    return clean;
  }

  Future<void> _addRef(String noteId, String kind, String name, String target) async {
    final clean = await _freeName(noteId, kind, name);
    final hlc = Hlc.tick(await _clockOf('note_refs', 'note_id = ? AND kind = ? AND name = ?', [noteId, kind, clean]));
    await _db.insert('note_refs', {'note_id': noteId, 'kind': kind, 'name': clean, 'target': target, 'created_at': _now().millisecondsSinceEpoch, 'hlc': hlc},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// What was set aside, newest first.
  Future<List<({String name, NoteVersion version})>> stashes(String noteId) async {
    final out = <({String name, NoteVersion version})>[];
    for (final r in await _db.query('note_refs', where: "note_id = ? AND kind = 'stash' AND deleted = 0", whereArgs: [noteId], orderBy: 'created_at DESC')) {
      final v = await _byId(r['target'] as String);
      if (v != null) out.add((name: r['name'] as String, version: v));
    }
    return out;
  }

  /// The newest version of the branch the note is on that the person saved.
  Future<NoteVersion?> lastSaved(String noteId) async => (await chain(noteId, await activeBranch(noteId))).reversed.where((v) => v.manual).firstOrNull;

  /// Sets aside, as [name], what was changed since the last saved version. Returns that version, which the caller makes the note.
  Future<NoteVersion?> stash(String noteId, String name) async {
    final base = await lastSaved(noteId);
    if (base == null) throw StateError(tr('Save a version first: what you set aside is what changed since then.'));
    await _checkPdfPages(noteId, base);
    await _freeName(noteId, 'stash', name);
    final kept = await _oneAtATime(() async {
      final kept = await _snapshot(noteId, reason: VersionReason.stash, asked: true, aside: base);
      if (kept != null) await _addRef(noteId, 'stash', name, kept.id);
      return kept;
    });
    if (kept == null) return null;
    notifyListeners();
    return base;
  }

  Future<void> dropStash(String noteId, String name) async {
    final rows = await _db.query('note_refs', columns: ['target'], where: "note_id = ? AND kind = 'stash' AND name = ? AND deleted = 0", whereArgs: [noteId, name]);
    await _markDeleted('note_refs', "note_id = ? AND kind = 'stash' AND name = ?", [noteId, name]);
    final version = rows.isEmpty ? null : await _byId(rows.single['target'] as String);
    if (version != null) {
      await delete(version);
    } else {
      _edited(noteId);
    }
  }

  /// Folds [versions] into what comes after them: they are taken out of the graph, but for those that are saved, tagged or needed.
  Future<void> squash(String noteId, List<NoteVersion> versions) async {
    await _oneAtATime(() async {
      final needed = await _needed(noteId);
      // (looked up again: what was saved or removed since the list was made counts)
      final now = [for (final v in versions) await _byId(v.id)];
      await _remove([for (final v in now) if (v != null && !v.manual && !needed.contains(v.id)) v]);
      await _collect();
    });
    _edited(noteId);
  }

  /// What a note is, as one short text: two notes with the same content have the same one.
  static String fingerprint(NoteData note) {
    final digests = NoteDelta.digests(note);
    final keys = digests.keys.toList()..sort();
    return sha1.convert(utf8.encode(jsonEncode([for (final k in keys) '$k=${digests[k]}', note.pdfSha256 ?? '', if (note.pdfs != null) ...[for (final f in note.pdfs!.files) f.sha256, for (final r in note.pdfs!.layout) '$r']]))).toString();
  }

  /// Whether versions of [noteId] are made only when the person does something in the history: a note locked with a passcode, which
  /// is in the database in plain while open, keeps no copies that nobody asked for.
  Future<bool> onlyWhenAsked(String noteId) async => await _notes.locks.lockModeOf(noteId) == 1;

  /// Keeps the note as it is now as a version. A version the app makes is not made when the note is the same as in
  /// the newest version (that one is returned); one the person saves ([manual]) always is. Null if there is no such note.
  /// [asked]: it is part of something the person does in the history, which a [manual] one always is (see [onlyWhenAsked]).
  Future<NoteVersion?> snapshot(String noteId, {VersionReason reason = VersionReason.edit, bool manual = false, bool asked = false, String? label, String? who}) =>
      _oneAtATime(() => _snapshot(noteId, reason: reason, manual: manual, asked: asked, label: label, who: who));

  Future<NoteVersion?> _snapshot(String noteId,
      {VersionReason reason = VersionReason.edit, bool manual = false, bool asked = false, String? label, String? who, NoteVersion? mergeOf, NoteVersion? aside}) async {
    // an encrypted note has no copies of itself lying about (they would be the plain text the encryption is there to keep)
    final mode = await _notes.locks.lockModeOf(noteId);
    if (mode == 2 || (mode == 1 && !manual && !asked)) return null;
    final note = await _notes.loadNote(noteId);
    if (note == null) return null;
    // files the note names that are not here (not yet synced, or lost). The version says so: it must not pass for the note without
    // them, and once they are there a new version is made
    final missing = <String>[];
    final support = (await _support()).path;
    for (final m in note.images.values.expand((l) => l)) {
      if (!await File(m.path).exists()) missing.add(m.id);
    }
    for (final target in NoteFileService.documentImageTargets(note.documentText)) {
      if (!await File(p.join(support, 'images', p.basename(target.substring(6)))).exists()) missing.add(target);
    }
    if (note.pdfName != null && note.pdfPath != null) {
      final folder = (await _dir('blobs')).path;
      final files = [(note.pdfPath, note.pdfSha256), for (final f in note.pdfs?.files.skip(1) ?? const <NotePdf>[]) (f.path, f.sha256)];
      for (var n = 0; n < files.length; n++) {
        final (path, sha) = files[n];
        final held = sha != null && sha.isNotEmpty && await File(p.join(folder, sha)).exists();
        if (!held && (path == null || !await File(path).exists())) missing.add('pdf$n');
      }
    }
    final missingList = missing.isEmpty ? null : Uint8List.fromList(utf8.encode(jsonEncode(missing..sort())));
    final print = missingList == null ? fingerprint(note) : '${fingerprint(note)}${NoteVersion._missingMark(missingList)}';
    final branch = await activeBranch(noteId);
    // (what is set aside is made from the version it was set aside from, and no branch moves to it)
    final from = aside ?? await head(noteId, branch);
    // (a merge is a version even when the note did not change: it is what says the other line was taken in)
    if (!manual && aside == null && mergeOf == null && from != null && from.branch == branch && from._fingerprint == print) return from;

    final held = <String>[]; // (the checksums this snapshot keeps safe until its row is in)
    void hold(String sum) {
      held.add(sum);
      _inFlight[sum] = (_inFlight[sum] ?? 0) + 1;
    }

    try {
      // the pictures, and the PDF, go to the shared folder (once); the version names them by their checksum
      final blobs = await _dir('blobs');
      final images = <String, Uint8List>{};
      final extensions = <String, String>{};
      for (final list in note.images.values) {
        for (final m in list) {
          final bytes = await _read(m.path);
          if (bytes == null) {
            if (await File(m.path).exists()) throw StateError(tr('A picture of the note cannot be read, so no version was made.'));
            continue; // (it is gone from the note already)
          }
          images[m.id] = bytes;
          final dot = m.path.lastIndexOf('.');
          extensions[m.id] = dot < 0 ? 'png' : m.path.substring(dot + 1).toLowerCase();
        }
      }
      final documentImages = <String, Uint8List>{};
      for (final target in NoteFileService.documentImageTargets(note.documentText)) {
        final path = p.join(support, 'images', p.basename(target.substring(6)));
        final bytes = await _read(path);
        if (bytes != null) {
          documentImages[target] = bytes;
        } else if (await File(path).exists()) {
          throw StateError(tr('A picture of the note cannot be read, so no version was made.'));
        }
      }
      final hasPdf = note.pdfName != null && note.pdfPath != null;
      final times = await _notes.noteTimes(noteId);
      final entries = noteFileEntries(NoteFileParts(note,
          documentImages: documentImages,
          createdAt: times?.created, updatedAt: times?.edited, pdf: hasPdf ? Uint8List(0) : null,
          morePdfs: [for (final _ in note.pdfs?.files.skip(1) ?? const <NotePdf>[]) Uint8List(0)], images: images, imageExtensions: extensions));
      final kept = <NoteFileEntry>[];
      final refs = <String, String>{}; // name in the file -> checksum
      for (final e in entries) {
        final (name, bytes, _) = e;
        if (name == 'source.pdf' || name.startsWith('pdfs/')) {
          // (the first file, or file number n of a note with several: its blob is kept once under its checksum)
          final n = name == 'source.pdf' ? 0 : int.tryParse(name.substring(5, name.length - 4)) ?? -1;
          final file = n == 0 ? (path: note.pdfPath, sha: note.pdfSha256) : (n > 0 && note.pdfs != null && n < note.pdfs!.files.length ? (path: note.pdfs!.files[n].path, sha: note.pdfs!.files[n].sha256) : (path: null, sha: null));
          if (file.sha != null && file.sha!.isNotEmpty) hold(file.sha!);
          final known = file.sha != null && file.sha!.isNotEmpty && File(p.join(blobs.path, file.sha!)).existsSync();
          final pdf = known ? null : await _read(file.path);
          if (!known && pdf == null && file.path != null && await File(file.path!).exists()) throw StateError(tr('The PDF of the note cannot be read, so no version was made.'));
          final sum = (file.sha?.isNotEmpty ?? false) ? file.sha : (pdf == null ? null : await sha256Of(pdf));
          if (sum == null || (!known && pdf == null)) continue; // (not here: listed in the missing ones)
          if (sum != file.sha) hold(sum);
          await _putBlob(blobs, sum, pdf);
          refs[name] = sum;
        } else if (name.startsWith('media/')) {
          final sum = await sha256Of(bytes); // (a photograph is megabytes of Dart hashing: not on this isolate when it is big)
          hold(sum);
          await _putBlob(blobs, sum, bytes);
          refs[name] = sum;
        } else {
          kept.add(e);
        }
      }
      kept.add(('blobs.json', Uint8List.fromList(utf8.encode(jsonEncode(refs))), true));
      if (missingList != null) kept.add(('missing.json', missingList, true));
      final zipped = await _zipApart(kept);

      final id = '${_now().microsecondsSinceEpoch.toRadixString(36)}${Random.secure().nextInt(1 << 30).toRadixString(36)}';
      final dir = await _dir(noteId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_'));
      final file = p.join(dir.path, '$id.zip');
      // (written under another name and renamed, so that a crash leaves no half a zip under the name of a version)
      final part = File('$file.part');
      await part.writeAsBytes(zipped, flush: true);
      await part.rename(file);
      final tree = await sha256Of(zipped);
      final at = _now().millisecondsSinceEpoch;
      final author = (await _notes.settings.get('collab_name')) ?? '';
      final why = (manual ? VersionReason.manual : reason).name;
      // (without the names of what it was made from it has none either yet: see [_fillCommits])
      final made = [?from, ?mergeOf];
      final hashes = [for (final v in made) if (v.commit != null) v.commit!];
      final named = hashes.length == made.length;
      final row = {
        'id': id,
        'note_id': noteId,
        'created_at': at,
        'manual': manual ? 1 : 0,
        'label': label,
        'reason': why,
        'parent': from?.id,
        'merge_parent': mergeOf?.id,
        'parents': named ? hashes.join(',') : null,
        'commit_hash': named ? commitHash(parents: hashes, tree: tree, author: author, time: at, reason: why) : null,
        'tree': tree,
        'author': author,
        'who': who,
        'branch': branch,
        'fingerprint': print,
        'file': file,
        'blobs': refs.values.toSet().join(','),
        'size': zipped.length,
      };
      await _db.insert('note_versions', row);
      if (aside == null) await _setHead(noteId, branch, id);
      for (final sum in held) {
        _release(sum);
      }
      held.clear();
      if (!manual) await _prune(noteId);
      await _enforceBudget();
      notifyListeners();
      return NoteVersion._fromRow(row);
    } finally {
      for (final sum in held) {
        _release(sum);
      }
    }
  }

  /// (a static method: a closure made inside [_snapshot] would carry the history itself to the other isolate)
  static Future<Uint8List> _zipApart(List<NoteFileEntry> kept) => runApart(() => zipNoteFile(kept));

  void _release(String sum) {
    final n = (_inFlight[sum] ?? 1) - 1;
    if (n <= 0) {
      _inFlight.remove(sum);
    } else {
      _inFlight[sum] = n;
    }
  }

  static Future<Uint8List?> _read(String? path) async {
    if (path == null) return null;
    try {
      return await File(path).readAsBytes();
    } on FileSystemException {
      return null;
    }
  }

  Future<void> _putBlob(Directory blobs, String sum, Uint8List? bytes) async {
    final f = File(p.join(blobs.path, sum));
    if (bytes == null || f.existsSync()) return;
    final part = File('${f.path}.part');
    await part.writeAsBytes(bytes, flush: true);
    await part.rename(f.path);
    final counted = _blobBytes;
    if (counted != null) _blobBytes = counted + bytes.length;
  }

  /// The note as it was in [version], with its pictures and PDF (nothing is saved). A file it names that is gone is an error: read
  /// without it, the version would say the picture was never there, and restoring or merging would take it out of the note. Only for
  /// showing what there is may it be [lenient].
  Future<ParsedNoteFile> read(NoteVersion version, {bool withPdf = true, bool lenient = false}) async {
    final archive = decodeZipLimited(await File(version._file).readAsBytes());
    final refs = archive.find('blobs.json');
    final names = refs == null ? const <String, Object?>{} : (jsonDecode(utf8.decode(refs.content)) as Map).cast<String, Object?>();
    final blobs = await _dir('blobs');
    if (!lenient && archive.find('missing.json') != null) {
      throw StateError(tr('A file of this version is missing, so it cannot be used. Nothing was changed.'));
    }
    final entries = <NoteFileEntry>[
      for (final f in archive.files)
        if (f.isFile && f.name != 'blobs.json' && f.name != 'missing.json') (f.name, f.content, false),
    ];
    for (final e in names.entries) {
      if (!withPdf && (e.key == 'source.pdf' || e.key.startsWith('pdfs/'))) continue;
      final bytes = await _read(p.join(blobs.path, e.value as String));
      if (bytes != null) {
        entries.add((e.key, bytes, false));
      } else if (!lenient) {
        throw StateError(tr('A file of this version is missing, so it cannot be used. Nothing was changed.'));
      }
    }
    return decodeNoteFileEntries(entries);
  }

  // ---- blame

  static const _maxDigested = 20;

  /// What a version is, as far as blame goes (kept for the session as a bounded LRU cache, since reading a version takes a while).
  final Map<String, ({Map<String, String> digests, String text})> _digested = {};

  Future<({Map<String, String> digests, String text})> _digestOf(NoteVersion v) async {
    final known = _digested.remove(v.id);
    if (known != null) {
      _digested[v.id] = known;
      return known;
    }
    final note = (await read(v, withPdf: false, lenient: true)).note;
    final entry = (digests: NoteDelta.digests(note), text: note.documentText);
    _digested.remove(v.id);
    while (_digested.length >= _maxDigested) {
      _digested.remove(_digested.keys.first);
    }
    return _digested[v.id] = entry;
  }

  /// The versions that lead to the end of [branch] (or to the version [to]), oldest first.
  Future<List<NoteVersion>> chain(String noteId, String branch, {NoteVersion? to}) async {
    final end = to ?? await head(noteId, branch);
    if (end == null) return const [];
    final all = {for (final v in await list(noteId)) v.id: v};
    final line = firstParentLine({for (final v in all.values) v.id: v.parents}, end.id);
    return [for (final id in line) ?all[id]];
  }

  /// Where each thing of [target] (the note as it is on screen, or as it was in a version) comes from, walking back through the
  /// versions of [branch]: the first version from which the thing looked as it does in [target] ever after. [upTo]: only the
  /// versions up to this one count (the target is that version). [progress] is told how far it is.
  Future<NoteBlame> blame(String noteId, NoteData target, {String? branch, NoteVersion? upTo, void Function(int done, int of)? progress}) async {
    final versions = await chain(noteId, branch ?? await activeBranch(noteId), to: upTo);
    final digests = <Map<String, String>>[];
    final texts = <String>[];
    for (final (i, v) in versions.indexed) {
      final d = await _digestOf(v);
      digests.add(d.digests);
      texts.add(d.text);
      progress?.call(i + 1, versions.length);
      await Future<void>.delayed(Duration.zero); // (the screen gets a turn)
    }
    final now = NoteDelta.digests(target);
    final origin = <String, int>{};
    for (final e in now.entries) {
      if (e.key.startsWith('note:')) continue;
      var i = versions.length; // (not in any version)
      while (i > 0 && digests[i - 1][e.key] == e.value) {
        i--;
      }
      // it was the same in the oldest kept version too: it is from before that
      origin[e.key] = i == 0 && versions.isNotEmpty ? -1 : i;
    }
    final (lines, lineOrigin) = blameLines(texts, target.documentText);
    return NoteBlame(versions, origin, lineOrigin, lines);
  }

  /// For each line of [current], the index of the text in [texts] (oldest first) it first appeared in with the lines around it
  /// unchanged (-1: already in the first; [texts].length: in none).
  static (List<String>, List<int>) blameLines(List<String> texts, String current) {
    List<String> split(String t) => t.isEmpty ? <String>[] : t.split('\n');
    var lines = texts.isEmpty ? <String>[] : split(texts.first);
    var from = List<int>.filled(lines.length, -1);
    void step(List<String> next, int index) {
      final matched = matchLines(lines, next);
      from = [for (var j = 0; j < next.length; j++) matched[j] >= 0 ? from[matched[j]] : index];
      lines = next;
    }

    for (var i = 1; i < texts.length; i++) {
      if (texts[i] != texts[i - 1]) step(split(texts[i]), i);
    }
    final last = split(current);
    if (texts.isEmpty) return (last, List<int>.filled(last.length, 0));
    if (current != texts.last) step(last, texts.length);
    return (lines, from);
  }

  /// What would make [current] what it was in [version]: the changes to apply to the note to restore it. Pictures
  /// carry their bytes. What it does to how handwriting is shown is a choice made now (see [_looksChosenNow]).
  Future<List<CollabOp>> restoreChanges(NoteVersion version, NoteData current) async {
    final old = await read(version);
    if (!samePdfPages(old.note, current)) throw PdfPagesDiffer();
    return _changesTo(old, current);
  }

  /// [restoreChanges] where the pages of the PDF may be others: with the changes, the PDFs the note is then given (null: those it has).
  /// Throws where only one of the two has a PDF.
  Future<({List<CollabOp> changes, PdfPagesChange? pages})> restorePlan(NoteVersion version, NoteData current) async {
    final old = await read(version);
    PdfPagesChange? pages;
    if (!samePdfPages(old.note, current)) {
      if (!hasPdf(old.note) || !hasPdf(current)) throw PdfPagesDiffer();
      final sums = pdfSums(old.note), names = pdfNames(old.note);
      final bytes = [old.pdf, ...old.morePdfs];
      final count = [if (old.note.pdfs == null) old.note.pdfPageCount else for (final f in old.note.pdfs!.files) f.pages];
      if (bytes.length < sums.length || count.length < sums.length || bytes.take(sums.length).contains(null) || count.contains(null)) {
        throw StateError(tr('A file of this version is missing, so it cannot be used. Nothing was changed.'));
      }
      pages = PdfPagesChange(
        [for (var i = 0; i < sums.length; i++) (name: names[i], sha256: sums[i], pages: count[i]!, bytes: bytes[i]!)],
        old.note.pdfs?.layout ?? [for (var i = 0; i < count.first!; i++) PdfPageRef(0, i)],
      );
    }
    return (changes: await _changesTo(old, current), pages: pages);
  }

  Future<List<CollabOp>> _changesTo(ParsedNoteFile old, NoteData current) async {
    await _putDocumentImages(old);
    final pictures = picturesByPath(old);
    return _looksChosenNow(NoteDelta.changesSince(old.note, NoteDelta.digests(current), readImage: (path) => pictures[path]), current);
  }

  /// [changes] with those to the looks (handwriting shown as text) made choices of now, so that they win over what another device still
  /// has (of two choices the later one wins): a look the version did not have is switched off, not removed, and one that was other then
  /// is set as it was.
  List<CollabOp> _looksChosenNow(List<CollabOp> changes, NoteData current) {
    final at = _now().millisecondsSinceEpoch;
    final out = <CollabOp>[];
    for (final op in changes) {
      if (op.kind != ElementKind.look) {
        out.add(op);
        continue;
      }
      final here = current.inkLooks[op.id];
      final then = op.deleted ? here?.copyWith(shown: false) : InkLook.fromJson(op.data);
      // (nothing to choose when it is so already)
      if (then == null || (here != null && jsonEncode(here.copyWith(at: 0).toJson()) == jsonEncode(then.copyWith(at: 0).toJson()))) continue;
      out.add(CollabOp(ElementKind.look, op.id, op.version, generation: op.generation, data: then.copyWith(at: at).toJson()));
    }
    return out;
  }

  /// Whether two states of a note have the same PDF files with the same pages in the same order.
  static bool samePdfPages(NoteData a, NoteData b) {
    String shape(NoteData n) => n.pdfName == null
        ? ''
        : jsonEncode([n.pdfSha256 ?? '', n.pdfPageCount, if (n.pdfs != null) ...[for (final f in n.pdfs!.files) f.sha256, for (final r in n.pdfs!.layout) '$r']]);
    return shape(a) == shape(b);
  }

  /// Throws where the note cannot be made what [version] was, whatever the pages: only one of the two has a PDF.
  Future<void> _checkPdfPages(String noteId, NoteVersion version) async {
    final now = await _notes.loadNote(noteId);
    if (now != null && hasPdf((await read(version)).note) != hasPdf(now)) throw PdfPagesDiffer();
  }

  /// Puts back the pictures of the written document of a version under the names its text calls them by. A picture that is there
  /// under a name is left as it is.
  Future<void> _putDocumentImages(ParsedNoteFile file) async {
    if (file.documentImages.isEmpty) return;
    final dir = await Directory(p.join((await _support()).path, 'images')).create(recursive: true);
    for (final e in file.documentImages.entries) {
      if (!e.key.startsWith('image:')) continue;
      final target = File(p.join(dir.path, p.basename(e.key.substring(6))));
      if (!await target.exists()) await target.writeAsBytes(e.value, flush: true);
    }
  }

  /// The bytes of the pictures of a note read from a version, by the path its pictures have there.
  static Map<String, Uint8List> picturesByPath(ParsedNoteFile file) => {
        for (final list in file.note.images.values)
          for (final m in list)
            if (file.images[m.id] case final picture?) m.path: picture.bytes,
      };

  /// Makes [version] one the person keeps, with [label] as its name.
  Future<void> keep(NoteVersion version, String label) async {
    final hlc = Hlc.tick(await _clockOf('note_versions', 'id = ?', [version.id]));
    await _db.update('note_versions', {'manual': 1, 'label': label, 'hlc': hlc}, where: 'id = ?', whereArgs: [version.id]);
    _edited(version.noteId);
  }

  /// Gives a version the person kept another name.
  Future<void> rename(NoteVersion version, String label) => keep(version, label);

  Future<void> delete(NoteVersion version) async {
    await _oneAtATime(() async {
      await _markDeleted('note_refs', 'note_id = ? AND target = ?', [version.noteId, version.id]);
      await _remove([version]);
      await _collect();
    });
    _edited(version.noteId);
  }

  /// The most versions the app keeps of a note.
  static const maxAutomatic = 300;

  /// Whether a version the app made at [at] is kept at [now]: all of the last day, one an hour for a week, one a day
  /// for a month. Called newest first; [slots] are the hours and days that have theirs already.
  static bool isKept(DateTime at, DateTime now, Set<String> slots) {
    final age = now.difference(at);
    if (age < const Duration(days: 1)) return true;
    final String slot;
    if (age < const Duration(days: 7)) {
      slot = 'h${at.year}-${at.month}-${at.day}-${at.hour}';
    } else if (age < const Duration(days: 30)) {
      slot = 'd${at.year}-${at.month}-${at.day}';
    } else {
      return false;
    }
    return slots.add(slot); // the first (newest) of its slot
  }

  /// Drops the versions the app made of [noteId] that it does not keep any more (see [maxAutomatic]).
  Future<void> prune(String noteId) => _oneAtATime(() => _prune(noteId));

  Future<void> _prune(String noteId) async {
    final rows = await _db.query('note_versions', where: 'note_id = ? AND manual = 0', whereArgs: [noteId], orderBy: 'created_at DESC');
    final now = _now();
    // what merging, switching and the tags need stays
    final protected = await _needed(noteId);
    final slotsOf = <String, Set<String>>{};
    final keptOf = <String, int>{};
    final gone = <NoteVersion>[];
    for (final r in rows) {
      final v = NoteVersion._fromRow(r);
      final slots = slotsOf.putIfAbsent(v.branch, () => <String>{});
      final first = !keptOf.containsKey(v.branch); // (the newest of a branch is where it is)
      final kept = keptOf[v.branch] ?? 0;
      if (first || protected.contains(v.id) || (kept < maxAutomatic && isKept(v.at, now, slots))) {
        keptOf[v.branch] = kept + 1;
      } else {
        gone.add(v);
      }
    }
    if (gone.isEmpty) return;
    await _remove(gone, thinned: true);
    await _collect();
  }

  static Future<void> _deleteFile(String path) async {
    try {
      await File(path).delete();
    } on FileSystemException {
      // gone already
    }
  }

  /// Removes the files of the shared folder that no version names any more.
  Future<void> _collect({bool wipe = false}) async {
    final rows = await _db.rawQuery('SELECT blobs FROM note_versions');
    final used = {for (final r in rows) ...((r['blobs'] as String? ?? '').split(',').where((s) => s.isNotEmpty))};
    final blobs = await _dir('blobs');
    var left = 0;
    await for (final f in blobs.list()) {
      if (f is! File) continue;
      if (!used.contains(p.basename(f.path)) && !_inFlight.containsKey(p.basename(f.path))) {
        if (wipe) {
          await LockRepository.wipeFile(f.path);
        } else {
          await _deleteFile(f.path);
        }
      } else {
        try {
          left += await f.length();
        } on FileSystemException {
          // gone meanwhile
        }
      }
    }
    _blobBytes = left;
  }

  /// When the versions take more than the limit: removes the versions the app made, the oldest of all notes first, until they do not
  /// (and the pictures and PDFs only they used). Never the newest version the app made of a note's branch, never one a branch began
  /// from; the ones the person saved stay however much they take. Runs in the turn.
  Future<void> _enforceBudget() async {
    try {
      final budget = await budgetBytes();
      if (budget == null) {
        _manualOverBudget = false;
        return;
      }
      var total = await _totalBytes();
      _manualOverBudget = false;
      if (total <= budget) return;
      final rows = await _db.query('note_versions', where: 'manual = 0', orderBy: 'created_at ASC');
      final protected = <String>{
        for (final note in {for (final r in rows) r['note_id'] as String}) ...await _needed(note),
      };
      final newest = <String>{}; // (the newest automatic version of each branch of each note: the last row seen of it)
      final seen = <String>{};
      for (final r in rows.reversed) {
        if (seen.add('${r['note_id']}\u0000${r['branch'] ?? mainBranch}')) newest.add(r['id'] as String);
      }
      final candidates = [for (final r in rows) if (!newest.contains(r['id']) && !protected.contains(r['id'])) NoteVersion._fromRow(r)];
      var next = 0;
      while (total > budget && next < candidates.length) {
        // the versions' own files first, as far as they bring it under; then the pictures and PDFs nothing names any more are swept
        var estimate = total;
        final batch = <NoteVersion>[];
        while (estimate > budget && next < candidates.length) {
          final v = candidates[next++];
          batch.add(v);
          estimate -= v.size;
        }
        await _remove(batch, thinned: true);
        await _collect();
        total = await _totalBytes();
      }
      // (what is left is the newest versions, the ones a branch needs, and the ones the person saved: the last are what the person can do something about)
      _manualOverBudget = total > budget && (await _db.query('note_versions', columns: ['id'], where: 'manual = 1', limit: 1)).isNotEmpty;
    } catch (e) {
      debugPrint('[history] could not keep to the limit: $e');
    }
  }

  /// Removes the files of versions that are gone (their note was deleted for good, which takes its rows with it).
  Future<void> cleanUp() => _oneAtATime(_cleanUp);

  Future<void> _cleanUp() async {
    try {
      final rows = await _db.rawQuery('SELECT file FROM note_versions');
      final files = {for (final r in rows) p.normalize(r['file'] as String)};
      final root = Directory(p.join((await _support()).path, 'versions'));
      if (!root.existsSync()) return;
      await for (final d in root.list()) {
        if (d is! Directory || p.basename(d.path) == 'blobs') continue;
        await for (final f in d.list()) {
          if (f is File && !files.contains(p.normalize(f.path))) await _deleteFile(f.path);
        }
      }
      // (what a crash left half-written: no snapshot is running, as this holds the turn)
      await for (final d in root.list()) {
        if (d is! Directory) continue;
        await for (final f in d.list()) {
          if (f is File && f.path.endsWith('.part')) await _deleteFile(f.path);
        }
      }
      await _collect();
      await _enforceBudget();
      await _fillCommits();
    } catch (e) {
      debugPrint('[history] could not clean up: $e');
    }
  }

  /// Gives the versions that have no commit hash yet (made before there were any) theirs, those they were made from first.
  Future<void> _fillCommits() async {
    final rows = await _db.query('note_versions',
        columns: ['id', 'note_id', 'file', 'parent', 'merge_parent', 'author', 'created_at', 'reason'], where: 'commit_hash IS NULL', orderBy: 'created_at, rowid');
    final lost = {for (final r in rows) if (!await File(r['file'] as String).exists()) r['id'] as String};
    var left = [for (final r in rows) if (!lost.contains(r['id'])) r];
    while (left.isNotEmpty) {
      final later = <Map<String, Object?>>[];
      for (final r in left) {
        final hashes = <String>[];
        var waiting = false;
        for (final id in [r['parent'], r['merge_parent']].whereType<String>().where((id) => !lost.contains(id))) {
          final parent = await _db.query('note_versions', columns: ['commit_hash'], where: 'id = ?', whereArgs: [id]);
          if (parent.isEmpty) continue;
          final hash = parent.single['commit_hash'] as String?;
          if (hash == null) {
            waiting = true;
          } else {
            hashes.add(hash);
          }
        }
        final bytes = waiting ? null : await _read(r['file'] as String);
        if (bytes == null) {
          later.add(r);
          continue;
        }
        final tree = await sha256Of(bytes);
        final commit = commitHash(
            parents: hashes, tree: tree, author: r['author'] as String? ?? '', time: r['created_at'] as int, reason: r['reason'] as String? ?? VersionReason.edit.name);
        await _db.update('note_versions', {'parents': hashes.join(','), 'tree': tree, 'commit_hash': commit}, where: 'id = ?', whereArgs: [r['id']]);
      }
      if (later.length == left.length) break; // (a file that is gone, or what was made from it)
      left = later;
    }
    // versions without a name are ones made here before there were names: where the branches of their notes have no head written
    // down, the newest version passes for it, which must not become one that arrives from elsewhere later
    for (final noteId in {for (final r in rows) r['note_id'] as String}) {
      final branches = await _db.query('note_branches', columns: ['name', 'head'], where: 'note_id = ? AND deleted = 0', whereArgs: [noteId]);
      final written = {for (final b in branches) if (b['head'] != null) b['name'] as String};
      for (final name in {mainBranch, for (final b in branches) b['name'] as String}.difference(written)) {
        final here = await head(noteId, name);
        if (here != null) await _setHead(noteId, name, here.id);
      }
    }
  }

  /// Puts the pictures of a version that is restored into the app's storage (each under a new name): the saver to
  /// apply [restoreChanges] with.
  Future<ImageSaver> pictureSaver() async {
    final dir = await Directory(p.join((await _support()).path, 'images')).create(recursive: true);
    return (id, bytes, extension) {
      final path = p.join(dir.path, 'restored_${_now().microsecondsSinceEpoch}_${id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}.$extension');
      File(path).writeAsBytesSync(bytes, flush: true);
      return path;
    };
  }
}
