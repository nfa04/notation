import '../data/note_file.dart';
import '../devicesync/sync_library.dart';

/// Where each note lives in the cloud folder when the folder is a readable tree (`Biology/Cell structure.notation`), worked out from nothing
/// but the library state: the folders, the notes and a title for each note. No input or output here, and no clock, no random numbers and no
/// dependence on the order the lists come in: every device that sees the same library must get exactly the same paths, because a device that
/// computes a different path would move the file the other one just wrote.
///
/// Left out on purpose: notes that are locked and notes in the trash ([SyncNote.deletedAt] set). A locked note must never show under its title,
/// and a deleted one has no file; the caller keeps those under the hidden bookkeeping folder (`.notation-sync/`) or deletes them. A note whose
/// folder is not in the list (or whose folder chain is broken) goes at the top level.
class ReadablePaths {
  /// Note id to its path from the top of the sync folder, with `/` between the parts and no leading slash: `Biology/Cell structure.notation`.
  final Map<String, String> notes;

  /// Folder id to its path (`Biology/Cells`), so that a whole directory can be moved when a folder is renamed or moved. Every folder is here,
  /// also an empty one.
  final Map<String, String> folders;

  const ReadablePaths(this.notes, this.folders);

  static const empty = ReadablePaths({}, {});

  /// The most UTF-16 units one name (a folder, or a file with its extension) is cut to. Some providers and desktop clients stop near 255
  /// bytes, and an emoji or a letter with accents takes several, so this leaves a good margin. A clash suffix such as ` (2)` may take it a few
  /// units over.
  static const maxSegment = 100;

  /// The most units a whole path may have (a note is shortened to fit, a folder name is shortened the deeper it lies).
  static const maxPath = 400;

  /// The name of the folder the sync keeps its own files in. Nothing from a library may land in it or shadow it, so every name that starts
  /// with a dot is escaped (see [cleanName]).
  static const bookkeepingDir = '.notation-sync';

  /// Works out the paths. [titles] gives the title of each note by id (the sync library reads it from its database, see
  /// `SyncLibrary.titleOf`); a note without one is `Untitled`.
  static ReadablePaths compute({required Iterable<SyncFolder> folders, required Iterable<SyncNote> notes, required Map<String, String> titles}) {
    final byId = <String, SyncFolder>{};
    for (final f in folders) {
      byId[f.id] = f;
    }
    final ids = byId.keys.toList()..sort();

    // A parent that is missing (or the folder itself) ends the chain: the folder becomes a top-level one.
    final parent = <String, String?>{};
    for (final id in ids) {
      final p = byId[id]!.parentId;
      parent[id] = (p == null || p == id || !byId.containsKey(p)) ? null : p;
    }
    // A cycle (A in B in A, which two devices can make by moving folders at the same time) is cut at its smallest id, so that every device cuts
    // it at the same place whichever folder it starts from. Each folder has one parent, so a folder is in at most one cycle.
    for (final start in ids) {
      final walk = <String>[];
      final seen = <String>{};
      String? at = start;
      while (at != null && !seen.contains(at)) {
        seen.add(at);
        walk.add(at);
        at = parent[at];
      }
      if (at != null) {
        final cycle = walk.sublist(walk.indexOf(at));
        final cut = cycle.reduce((a, b) => a.compareTo(b) <= 0 ? a : b);
        parent[cut] = null;
      }
    }

    final subfolders = <String?, List<String>>{};
    for (final id in ids) {
      (subfolders[parent[id]] ??= []).add(id);
    }
    final inFolder = <String?, List<SyncNote>>{};
    for (final n in notes) {
      if (n.locked || n.deletedAt != null) continue;
      final f = n.folderId;
      (inFolder[f != null && byId.containsKey(f) ? f : null] ??= []).add(n);
    }

    final notePaths = <String, String>{};
    final folderPaths = <String, String>{};
    final ext = '.$noteFileExtension';

    void group(String? at, String path, int depth) {
      // Folders and files share one namespace, so that a folder called `X.notation` cannot sit beside the file `X.notation`.
      final items = <({String id, bool folder, String stem})>[];
      for (final id in subfolders[at] ?? const <String>[]) {
        // The deeper a folder lies the shorter its name may be (a third of what is left of the path, after room for a file name), so that a
        // deep tree still fits in [maxPath].
        final cap = ((maxPath - maxSegment - (path.isEmpty ? 0 : path.length + 1)) ~/ 3).clamp(8, maxSegment);
        items.add((id: id, folder: true, stem: cleanName(byId[id]!.name, fallback: 'Folder', maxUnits: cap)));
      }
      final room = maxPath - (path.isEmpty ? 0 : path.length + 1) - ext.length - 6;
      final stemCap = room.clamp(8, maxSegment - ext.length);
      for (final n in inFolder[at] ?? const <SyncNote>[]) {
        items.add((id: n.id, folder: false, stem: cleanName(titles[n.id] ?? '', fallback: 'Untitled', maxUnits: stemCap, dropExtension: noteFileExtension)));
      }
      // The smaller id keeps the plain name, on every device; a folder before a note only if the ids are equal.
      items.sort((a, b) {
        final c = a.id.compareTo(b.id);
        return c != 0 ? c : (a.folder == b.folder ? 0 : (a.folder ? -1 : 1));
      });
      final used = <String>{};
      for (final it in items) {
        final suffix = it.folder ? '' : ext;
        var n = 1;
        String name;
        do {
          name = '${it.stem}${n == 1 ? '' : ' ($n)'}$suffix';
          n++;
        } while (!used.add(_fold(name)));
        final full = path.isEmpty ? name : '$path/$name';
        if (it.folder) {
          folderPaths[it.id] = full;
        } else {
          notePaths[it.id] = full;
        }
      }
      for (final it in items) {
        if (it.folder) group(it.id, folderPaths[it.id]!, depth + 1);
      }
    }

    group(null, '', 0);
    return ReadablePaths(notePaths, folderPaths);
  }

  /// The comparison key of a name: names that differ only in case are one name on most providers (Windows, macOS, OneDrive, Dropbox, Drive
  /// treat them so), so they must be told apart by a suffix, not left to overwrite each other. (No Unicode normalisation: the repo has no
  /// helper for it and a dependency was not wanted; two spellings of one accented letter stay two names.)
  static String _fold(String name) => name.toLowerCase();

  /// One name made safe for every provider and desktop client: characters that are illegal somewhere (`/ \ : * ? " < > |`, and `#` and `%`, which
  /// OneDrive and SharePoint for work or school refuse unless an administrator allows them) become `_`; control
  /// characters and invisible direction marks are dropped; runs of whitespace become one space; the ends are trimmed and trailing dots and
  /// spaces removed (Windows loses them); a name that starts with a dot or a tilde gets `_` before it (so nothing hides, nothing can be the
  /// bookkeeping folder `.notation-sync` and nothing looks like an Office temporary file `~$...`); a Windows device name (`CON`, `NUL`, `COM0` to
  /// `COM9`, `LPT0` to `LPT9`, ... with or without an extension) and `desktop.ini` get `_` before them; `_vti_` anywhere (reserved by SharePoint) becomes `_vti-`;
  /// the result is cut to [maxUnits] UTF-16 units without splitting a surrogate pair; an empty result is [fallback]. With [dropExtension], a
  /// trailing `.ext` is taken off first, so a note titled `Plan.notation` does not become `Plan.notation.notation` and clashes with `Plan`
  /// instead.
  static String cleanName(String raw, {required String fallback, int maxUnits = maxSegment, String? dropExtension}) {
    // Tabs and line breaks count as whitespace (one space), the other control characters and the invisible marks are dropped.
    var s = raw.replaceAll(RegExp(r'[\\/:*?"<>|#%]'), '_').replaceAll(RegExp(r'[\t\n\r\f\v]+'), ' ').replaceAll(RegExp(r'[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]'), '');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (dropExtension != null && s.toLowerCase().endsWith('.${dropExtension.toLowerCase()}')) s = s.substring(0, s.length - dropExtension.length - 1);
    s = _trimEnd(s);
    if (s.isEmpty) s = fallback;
    if (s.startsWith('.') || s.startsWith('~')) s = '_$s';
    s = s.replaceAll(RegExp('_vti_', caseSensitive: false), '_vti-');
    if (s.length > maxUnits) {
      var cut = maxUnits;
      // Never cut between the two halves of a surrogate pair (an emoji): a lone half is not valid text.
      if (_isHigh(s.codeUnitAt(cut - 1))) cut--;
      s = _trimEnd(s.substring(0, cut));
      if (s.isEmpty) s = fallback;
    }
    final stem = _trimEnd(s.split('.').first).toUpperCase();
    if (_windowsDevices.contains(stem) || s.toLowerCase() == 'desktop.ini') s = '_$s';
    return s;
  }

  static bool _isHigh(int unit) => unit >= 0xD800 && unit <= 0xDBFF;

  static String _trimEnd(String s) {
    var end = s.length;
    while (end > 0 && (s[end - 1] == '.' || s[end - 1] == ' ')) {
      end--;
    }
    return s.substring(0, end);
  }

  static final _windowsDevices = <String>{'CON', 'PRN', 'AUX', 'NUL', for (var i = 0; i <= 9; i++) ...['COM$i', 'LPT$i']};

  /// The moves that turn what is in the cloud folder ([before]) into the new tree ([after]), in an order that can be carried out one after
  /// another: only notes in both are moved (a note that is new has to be written and one that is gone deleted, which is not a move).
  ///
  /// A folder that was renamed or moved, whose every note moved with it by the same change of prefix, is one directory move instead of one
  /// move per file. Otherwise each note is moved on its own. The order: a move whose target is still the source of another move (a swap of two
  /// titles, a title taken over by the note that had it) waits for that one; a move into a directory that another move creates waits for
  /// the directory. A cycle (a swap) is broken by sending one of its files to the temporary name `<path>.moving-<short id>` first and on from
  /// there at the end. A change of case only is also sent through a temporary name, because many providers treat the two names as one. The caller
  /// must create the missing parent folders of a target when it moves.
  static List<PathMove> planMoves(ReadablePaths before, ReadablePaths after) {
    final moves = <PathMove>[];
    final covered = <String>{};

    // Directory moves, the topmost first so that a moved folder also covers the folders inside it.
    final dirs = [for (final id in before.folders.keys) if (after.folders.containsKey(id) && after.folders[id] != before.folders[id]) id]
      ..sort((a, b) {
        final c = '/'.allMatches(before.folders[a]!).length.compareTo('/'.allMatches(before.folders[b]!).length);
        return c != 0 ? c : a.compareTo(b);
      });
    final takenDirs = <String>[];
    for (final id in dirs) {
      final from = before.folders[id]!, to = after.folders[id]!;
      if (takenDirs.any((d) => from.startsWith('$d/'))) continue;
      final under = [for (final e in before.notes.entries) if (e.value.startsWith('$from/')) e.key];
      if (under.isEmpty) continue;
      final same = under.every((n) => after.notes[n] == '$to${before.notes[n]!.substring(from.length)}');
      if (!same) continue;
      takenDirs.add(from);
      covered.addAll(under);
      moves.add(PathMove(from, to, id: id, isDirectory: true));
    }

    final files = [for (final id in before.notes.keys) if (!covered.contains(id) && after.notes.containsKey(id) && after.notes[id] != before.notes[id]) id]..sort();
    for (final id in files) {
      moves.add(PathMove(before.notes[id]!, after.notes[id]!, id: id));
    }

    // A change of case only: out of the way first (to a name nothing else uses), then on to the real target in the pool below.
    final out = <PathMove>[];
    final pending = <PathMove>[];
    for (final m in moves) {
      if (_fold(m.from) == _fold(m.to)) {
        final tmp = _temp(m);
        out.add(PathMove(m.from, tmp, id: m.id, isDirectory: m.isDirectory));
        pending.add(PathMove(tmp, m.to, id: m.id, isDirectory: m.isDirectory));
      } else {
        pending.add(m);
      }
    }
    pending.sort((a, b) => a.from.compareTo(b.from));

    // m waits for o when o has to be out of the way, or the directory has to exist, before m can land.
    bool waits(PathMove m, PathMove o) {
      final t = _fold(m.to), of = _fold(o.from);
      if (t == of || t.startsWith('$of/') || of.startsWith('$t/')) return true;
      return o.isDirectory && t.startsWith('${_fold(o.to)}/');
    }

    while (pending.isNotEmpty) {
      final i = pending.indexWhere((m) => !pending.any((o) => !identical(o, m) && waits(m, o)));
      if (i >= 0) {
        out.add(pending.removeAt(i));
        continue;
      }
      // Everything waits for something: follow the waiting from the first move until a move repeats; that one is in a cycle.
      var at = pending.first;
      final seen = <PathMove>[];
      while (!seen.any((s) => identical(s, at))) {
        seen.add(at);
        final current = at;
        at = pending.firstWhere((o) => !identical(o, current) && waits(current, o));
      }
      final tmp = _temp(at);
      final broken = at;
      out.add(PathMove(broken.from, tmp, id: broken.id, isDirectory: broken.isDirectory));
      pending[pending.indexWhere((m) => identical(m, broken))] = PathMove(tmp, broken.to, id: broken.id, isDirectory: broken.isDirectory);
    }
    return out;
  }

  static String _temp(PathMove m) {
    final id = m.id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    return '${m.from}.moving-${id.length > 6 ? id.substring(0, 6) : id}';
  }
}

/// One move in the cloud folder: [from] to [to], both paths from the top of the sync folder. [id] is the note or folder it is about.
class PathMove {
  final String from;
  final String to;
  final String id;
  final bool isDirectory;

  const PathMove(this.from, this.to, {required this.id, this.isDirectory = false});

  @override
  bool operator ==(Object other) => other is PathMove && other.from == from && other.to == to && other.id == id && other.isDirectory == isDirectory;

  @override
  int get hashCode => Object.hash(from, to, id, isDirectory);

  @override
  String toString() => '${isDirectory ? 'dir ' : ''}$from -> $to';
}
