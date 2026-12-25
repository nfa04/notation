part of 'note_history.dart';

// How the history of a note goes from one place to another. Commits are named the same everywhere (see [commitHash]), so one side says
// which it has, the other sends what is missing, oldest first, and then where its branches and tags are. Whatever comes in is checked
// against its own names before it is kept: it is data from elsewhere.

/// History that came from elsewhere is not what it says it is, or is more than is taken.
class HistoryRejected implements Exception {
  final String why;
  HistoryRejected(this.why);
  @override
  String toString() => 'HistoryRejected: $why';
}

/// What one side holds of a note's history, in names that mean the same on every device.
class HistoryState {
  /// The commits held, oldest first.
  final List<String> commits;

  /// The branches (the deleted ones too, as markers) and the tags, stashes and deleted commits, as rows.
  final List<Map<String, Object?>> branches, refs;

  /// The versions the person kept, with the name given (names can change after a version was sent).
  final List<Map<String, Object?>> kept;

  /// The branch the note is on.
  final String active;

  HistoryState({this.commits = const [], this.branches = const [], this.refs = const [], this.kept = const [], this.active = NoteHistory.mainBranch});

  Map<String, Object?> toJson() => {'commits': commits, 'branches': branches, 'refs': refs, 'kept': kept, 'active': active};

  static HistoryState fromJson(Map<Object?, Object?> json) {
    List<Object?> list(String key, int most) {
      final v = json[key];
      if (v is! List || v.length > most) throw HistoryRejected('$key is not a list that is taken');
      return v;
    }

    Map<String, Object?> row(Object? v) => v is Map ? v.cast<String, Object?>() : throw HistoryRejected('not a row');
    return HistoryState(
      active: HistoryExchange._text(json['active'], 200) ?? NoteHistory.mainBranch,
      commits: [for (final c in list('commits', HistoryExchange.maxCommits)) HistoryExchange._hash(c)],
      branches: [for (final r in list('branches', 1000)) row(r)],
      refs: [for (final r in list('refs', HistoryExchange.maxCommits)) row(r)],
      kept: [for (final r in list('kept', HistoryExchange.maxCommits)) row(r)],
    );
  }
}

/// One version on its way: what it is, the version file as it is stored, and the files it names that the other side lacks.
class PackedCommit {
  final Map<String, Object?> meta;
  final Uint8List zip;
  final Map<String, Uint8List> blobs;

  PackedCommit(this.meta, this.zip, this.blobs);
}

extension HistoryExchange on NoteHistory {
  static const maxCommits = 5000;
  static const maxZip = 64 << 20;
  static const _maxBlob = 512 << 20;

  static final _sha = RegExp(r'^[0-9a-f]{64}$');

  static String _hash(Object? v) => v is String && _sha.hasMatch(v) ? v : throw HistoryRejected('not a checksum');

  static String? _text(Object? v, int most) {
    if (v == null) return null;
    if (v is! String || v.length > most) throw HistoryRejected('a name that is not taken');
    return v;
  }

  static int _number(Object? v) => v is int && v >= 0 ? v : throw HistoryRejected('not a number');

  /// Whether the history of [noteId] may be sent anywhere. Never for a locked note (with a passcode or encrypted), not even while it is
  /// open: its versions are plain copies of it.
  Future<bool> mayLeaveDevice(String noteId) async {
    final rows = await _db.query('notes', columns: ['lock_mode'], where: 'id = ?', whereArgs: [noteId]);
    return rows.isNotEmpty && rows.single['lock_mode'] == 0;
  }

  /// Whether what is held of [noteId] is something, and little enough that a note file with it still opens.
  Future<bool> fitsInFile(String noteId) async {
    final sum = (await _db.rawQuery('SELECT COUNT(*) AS n, TOTAL(size) AS bytes FROM note_versions WHERE note_id = ?', [noteId])).single;
    final versions = wholeNumber(sum['n']);
    if (versions == 0 || versions > 2500) return false;
    var bytes = (sum['bytes'] as num).toInt();
    final blobs = await blobsOf(noteId);
    final folder = (await _dir('blobs')).path;
    for (final blob in blobs) {
      final file = File(p.join(folder, blob));
      if (await file.exists()) bytes += await file.length();
    }
    // (a file is opened within limits, of which the note itself needs some)
    return versions * 2 + blobs.length <= 8000 && bytes <= 700 << 20;
  }

  /// Whether [noteId] is here and locked (with a passcode or encrypted).
  Future<bool> isLocked(String noteId) async {
    final rows = await _db.query('notes', columns: ['lock_mode'], where: 'id = ?', whereArgs: [noteId]);
    return rows.isNotEmpty && rows.single['lock_mode'] != 0;
  }

  /// Changes when anything about any history does: cheap to ask, so that a sync with nothing to do reads no histories.
  Future<String> historySignature() async {
    final parts = [
      for (final query in const [
        "SELECT COUNT(*), TOTAL(hlc), TOTAL(manual), GROUP_CONCAT(COALESCE(label, '')) FROM note_versions",
        "SELECT GROUP_CONCAT(note_id || name || COALESCE(head, '') || COALESCE(active, 0) || COALESCE(deleted, 0) || COALESCE(activated, 0)) FROM note_branches",
        'SELECT COUNT(*), TOTAL(hlc), TOTAL(deleted) FROM note_refs',
        'SELECT GROUP_CONCAT(id) FROM notes WHERE lock_mode <> 0',
      ])
        (await _db.rawQuery(query)).single.values.join(','),
    ];
    return sha256.convert(utf8.encode(parts.join(';'))).toString();
  }

  /// For every note whose history may leave this device, a checksum of what is held of it ('' for none): two devices with the same
  /// one have nothing to say to each other about that note.
  Future<Map<String, String>> historyDigests() async {
    final notes = await _db.query('notes', columns: ['id'], where: 'lock_mode = 0');
    final kept = {for (final r in await _db.rawQuery('SELECT DISTINCT note_id FROM note_versions')) r['note_id']};
    return {for (final n in notes) n['id'] as String: kept.contains(n['id']) ? await historyDigest(n['id'] as String) : ''};
  }

  /// The checksum of one note (see [historyDigests]); '' when nothing of it is held or it does not leave this device.
  Future<String> historyDigest(String noteId) async {
    final state = await historyState(noteId);
    if (state == null || state.commits.isEmpty) return '';
    // (what is the same on two devices that agree: not the order things came in, nor the clocks of the branches)
    List<String> sorted(Iterable<List<Object?>> rows) => [for (final r in rows) jsonEncode(r)]..sort();
    return sha256.convert(utf8.encode(jsonEncode([
      [...state.commits]..sort(),
      sorted([for (final b in state.branches) [b['name'], b['head'], b['deleted'] ?? 0]]),
      sorted([for (final r in state.refs) [r['kind'], r['name'], r['kind'] == 'gone' ? null : r['target'], r['deleted'] ?? 0]]),
      sorted([for (final k in state.kept) [k['commit'], k['label']]]),
      state.active,
    ]))).toString();
  }

  /// The pictures and PDFs each version of [noteId] shows, by the version's name.
  Future<Map<String, List<String>>> blobsByCommit(String noteId) async => {
        for (final r in await _db.query('note_versions', columns: ['commit_hash', 'blobs'], where: 'note_id = ? AND commit_hash IS NOT NULL', whereArgs: [noteId]))
          r['commit_hash'] as String: [for (final sum in (r['blobs'] as String? ?? '').split(',')) if (sum.isNotEmpty) sum],
      };

  /// The checksums of the pictures and PDFs held for the versions of [noteId], so that they are not sent again.
  Future<List<String>> blobsOf(String noteId) async => {
        for (final r in await _db.query('note_versions', columns: ['blobs'], where: 'note_id = ?', whereArgs: [noteId]))
          for (final sum in (r['blobs'] as String? ?? '').split(','))
            if (sum.isNotEmpty) sum,
      }.toList();

  /// [versions] (rows with `commit_hash` and `parents`) with every one after those it was made from, else in the order given: the
  /// clocks of two devices need not agree.
  static List<String> _parentsFirst(List<Map<String, Object?>> versions) {
    final parents = {for (final r in versions) r['commit_hash'] as String: [for (final p in (r['parents'] as String? ?? '').split(',')) if (p.isNotEmpty) p]};
    final out = <String>[];
    final done = <String>{};
    for (final first in parents.keys) {
      final todo = [first];
      while (todo.isNotEmpty) {
        final c = todo.last;
        final open = done.contains(c) ? const <String>[] : [for (final p in parents[c]!) if (parents.containsKey(p) && !done.contains(p)) p];
        if (open.isNotEmpty) {
          todo.addAll(open);
          continue;
        }
        todo.removeLast();
        if (done.add(c)) out.add(c);
      }
    }
    return out;
  }

  /// What is held of [noteId]; null when its history does not leave this device.
  Future<HistoryState?> historyState(String noteId) async {
    if (!await mayLeaveDevice(noteId)) return null;
    await _oneAtATime(_fillCommits);
    final versions = await _db.query('note_versions',
        columns: ['id', 'commit_hash', 'parents', 'manual', 'label', 'hlc'], where: 'note_id = ? AND commit_hash IS NOT NULL', whereArgs: [noteId], orderBy: 'created_at, rowid');
    final names = {for (final r in versions) r['id'] as String: r['commit_hash'] as String};
    final branches = await _db.query('note_branches', where: 'note_id = ?', whereArgs: [noteId]);
    final refs = await _db.query('note_refs', where: "note_id = ? AND kind <> 'pruned'", whereArgs: [noteId]);
    final main = branches.any((b) => b['name'] == NoteHistory.mainBranch) ? null : await head(noteId, NoteHistory.mainBranch);
    return HistoryState(
      active: await activeBranch(noteId),
      commits: HistoryExchange._parentsFirst(versions),
      branches: [
        for (final b in branches)
          {
            'name': b['name'],
            'base': names[b['base']],
            // (a deleted one says by name where it was: the version itself may be gone)
            'head': b['deleted'] == 1 ? b['head'] : names[b['head']],
            'created_at': b['created_at'],
            'hlc': b['hlc'],
            'activated': b['activated'],
            'deleted': b['deleted'],
          },
        if (main != null) {'name': NoteHistory.mainBranch, 'head': names[main.id], 'created_at': 0, 'deleted': 0},
      ],
      refs: [
        for (final r in refs)
          if (r['kind'] == 'gone' || r['deleted'] == 1 || names[r['target']] != null)
            {'kind': r['kind'], 'name': r['name'], 'target': r['kind'] == 'gone' ? r['target'] : names[r['target']], 'created_at': r['created_at'], 'hlc': r['hlc'], 'deleted': r['deleted']},
      ],
      kept: [
        for (final r in versions)
          if (r['manual'] == 1) {'commit': r['commit_hash'], 'label': r['label'], 'hlc': r['hlc']},
      ],
    );
  }

  /// The commits of [theirs] that are wanted here, oldest first: not held, not deleted here, not thinned out here.
  Future<List<String>> wantedCommits(String noteId, HistoryState theirs) async {
    if (!await mayLeaveDevice(noteId)) return const [];
    await _oneAtATime(_fillCommits);
    final held = {for (final r in await _db.query('note_versions', columns: ['commit_hash'], where: 'note_id = ?', whereArgs: [noteId])) r['commit_hash']};
    final gone = {for (final r in await _db.query('note_refs', columns: ['name'], where: "note_id = ? AND kind IN ('gone', 'pruned')", whereArgs: [noteId])) r['name']};
    return [for (final c in theirs.commits) if (!held.contains(c) && !gone.contains(c)) c];
  }

  /// The version [commit] of [noteId] to send, without the files the other side has ([skip]); null when it is not to be had.
  Future<PackedCommit?> packCommit(String noteId, String commit, {Set<String> skip = const {}}) async {
    if (!await mayLeaveDevice(noteId)) return null;
    final rows = await _db.query('note_versions', where: 'note_id = ? AND commit_hash = ?', whereArgs: [noteId, commit], limit: 1);
    if (rows.isEmpty) return null;
    final r = rows.single;
    final zip = await NoteHistory._read(r['file'] as String);
    if (zip == null) return null;
    final blobs = <String, Uint8List>{};
    final folder = await _dir('blobs');
    for (final sum in (r['blobs'] as String? ?? '').split(',')) {
      if (sum.isEmpty || skip.contains(sum)) continue;
      final bytes = await NoteHistory._read(p.join(folder.path, sum));
      if (bytes == null) return null; // (not whole: better not at all)
      blobs[sum] = bytes;
    }
    // where it hangs here: the versions it was made from, or where those were thinned out, the nearest kept
    final links = <String>[];
    final above = [r['parent'], r['merge_parent']].whereType<String>().toList();
    for (var i = 0; i < above.length && i < 1000 && links.length < 2; i++) {
      final found = await _db.query('note_versions', columns: ['commit_hash', 'file', 'parent', 'merge_parent'], where: 'id = ?', whereArgs: [above[i]]);
      if (found.isEmpty) continue;
      final parent = found.single;
      if (parent['commit_hash'] != null && await File(parent['file'] as String).exists()) {
        links.add(parent['commit_hash'] as String);
      } else {
        above.addAll([parent['parent'], parent['merge_parent']].whereType<String>());
      }
    }
    return PackedCommit({
      'commit': commit,
      'parents': [for (final p in (r['parents'] as String? ?? '').split(',')) if (p.isNotEmpty) p],
      'links': links,
      'tree': r['tree'],
      'author': r['author'],
      'time': r['created_at'],
      'reason': r['reason'],
      'manual': r['manual'],
      'label': r['label'],
      'who': r['who'],
      'branch': r['branch'],
      'fingerprint': r['fingerprint'],
      'hlc': r['hlc'],
    }, zip, blobs);
  }

  /// Keeps a version of [noteId] that came from elsewhere, after checking that it is what it is named. A file it names that was not
  /// sent has to be here already.
  Future<void> takeCommit(String noteId, PackedCommit packed) async {
    if (!await mayLeaveDevice(noteId)) throw HistoryRejected('this note takes no history');
    final m = packed.meta;
    final commit = _hash(m['commit']);
    List<String> hashes(Object? v) => v is List && v.length <= 2 ? [for (final h in v) _hash(h)] : throw HistoryRejected('not parents');
    final parents = hashes(m['parents']), links = hashes(m['links']);
    final tree = _hash(m['tree']);
    final author = _text(m['author'], 500);
    final time = _number(m['time']);
    final reason = _text(m['reason'], 40) ?? '';
    if (!VersionReason.values.any((v) => v.name == reason)) throw HistoryRejected('an unknown reason');
    if (packed.zip.length > maxZip) throw HistoryRejected('a version that is too big');
    if (await sha256Of(packed.zip) != tree) throw HistoryRejected('the content does not match its checksum');
    if (commitHash(parents: parents, tree: tree, author: author ?? '', time: time, reason: reason) != commit) throw HistoryRejected('a name that does not match');

    final archive = decodeZipLimited(packed.zip, maxTotalBytes: 256 << 20);
    final named = archive.find('blobs.json');
    final refs = named == null ? const <String, Object?>{} : (jsonDecode(utf8.decode(named.content)) as Map).cast<String, Object?>();
    final sums = {for (final v in refs.values) _hash(v)};
    final missing = archive.find('missing.json');
    final folder = await _dir('blobs');

    await _oneAtATime(() async {
      if ((await _db.query('note_versions', columns: ['id'], where: 'note_id = ? AND commit_hash = ?', whereArgs: [noteId, commit])).isNotEmpty) return;
      final count = wholeNumber((await _db.rawQuery('SELECT COUNT(*) AS n FROM note_versions WHERE note_id = ?', [noteId])).single['n']);
      if (count >= maxCommits) throw HistoryRejected('too many versions');
      for (final sum in sums) {
        final file = File(p.join(folder.path, sum));
        if (await file.exists()) continue;
        final bytes = packed.blobs[sum];
        if (bytes == null || bytes.length > _maxBlob) throw HistoryRejected('a file of the version is missing');
        if (await sha256Of(bytes) != sum) throw HistoryRejected('a file does not match its checksum');
        await _putBlob(folder, sum, bytes);
      }
      var local = [for (final hash in parents) ?await _heldFor(noteId, hash)];
      // (none of what it was made from is here or ever was: it hangs where it hung on the sender)
      if (local.length < parents.length) local = {...local, for (final hash in links) ?await _heldFor(noteId, hash)}.take(parents.length.clamp(1, 2)).toList();
      final id = '${_now().microsecondsSinceEpoch.toRadixString(36)}${Random.secure().nextInt(1 << 30).toRadixString(36)}';
      final dir = await _dir(noteId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_'));
      final file = p.join(dir.path, '$id.zip');
      final part = File('$file.part');
      await part.writeAsBytes(packed.zip, flush: true);
      await part.rename(file);
      await _db.insert('note_versions', {
        'id': id,
        'note_id': noteId,
        'created_at': time,
        'manual': m['manual'] == 1 ? 1 : 0,
        'label': _text(m['label'], 500),
        'reason': reason,
        'branch': _text(m['branch'], 200) ?? NoteHistory.mainBranch,
        'who': _text(m['who'], 500),
        // (whether files were missing is read from the content, which the name covers; what is said about it is not)
        'fingerprint': '${(_text(m['fingerprint'], 100) ?? '').split('!').first}${missing == null ? '' : NoteVersion._missingMark(missing.content)}',
        'file': file,
        'blobs': sums.join(','),
        'size': packed.zip.length,
        'parent': local.firstOrNull,
        'merge_parent': local.length > 1 ? local[1] : null,
        'parents': parents.join(','),
        'commit_hash': commit,
        'tree': tree,
        'author': author,
        'hlc': m['hlc'] is int ? m['hlc'] : null,
      });
    });
  }

  /// Whether the note as it is has all that was done on the way to [line] ([here] or [other]) since those two parted: putting it
  /// in would change nothing and nothing would be in conflict.
  Future<bool> _has(String noteId, NoteVersion here, NoteVersion other, NoteVersion line) async {
    if (!line.complete) return false;
    try {
      final g = await graph(noteId);
      final shared = mergeBase(g.parents, g.times, here.id, other.id);
      final base = shared == null ? NoteData(id: noteId) : (await read((await _byId(shared))!)).note;
      final theirs = await read(line);
      final current = await _notes.loadNote(noteId);
      if (current == null || !NoteHistory.samePdfPages(theirs.note, current)) return false;
      final pictures = NoteHistory.picturesByPath(theirs);
      final result = threeWay(base, current, theirs.note, readImage: (path) => pictures[path]);
      return result.ops.isEmpty && result.conflicts.isEmpty;
    } catch (e) {
      debugPrint('[history] could not tell whether a line is in the note: $e');
      return false;
    }
  }

  /// Keeps [version], which the line [active] no longer leads to, on a branch of its own.
  Future<void> _putAside(String noteId, String active, NoteVersion version, String from) async {
    for (var n = 1; n <= 100; n++) {
      final name = n == 1 ? '$active (before $from)' : '$active (before $from) $n';
      final there = await _db.query('note_branches', columns: ['head', 'deleted'], where: 'note_id = ? AND name = ?', whereArgs: [noteId, name]);
      if (there.isNotEmpty && there.single['deleted'] != 1 && there.single['head'] != version.id) continue;
      final hlc = Hlc.tick(await _clockOf('note_branches', 'note_id = ? AND name = ?', [noteId, name]));
      await _db.insert('note_branches', {'note_id': noteId, 'name': name, 'head': version.id, 'created_at': _now().millisecondsSinceEpoch, 'active': 0, 'hlc': hlc, 'deleted': 0},
          conflictAlgorithm: ConflictAlgorithm.replace);
      return;
    }
  }

  /// Takes away the branches a sync put beside the one the note is on whose work that one has since taken in (the history of a
  /// note can arrive before the note that holds both does). Nothing goes with them: every version of theirs is on the line.
  Future<void> _dropTakenIn(String noteId) async {
    final active = await activeBranch(noteId);
    final top = await head(noteId, active);
    if (top == null) return;
    final parents = (await graph(noteId)).parents;
    // (a branch a person made began from a version; these did not)
    final beside = await _db.query('note_branches', where: "note_id = ? AND deleted = 0 AND base IS NULL AND COALESCE(active, 0) = 0 AND name <> ?", whereArgs: [noteId, NoteHistory.mainBranch]);
    for (final b in beside) {
      final name = b['name'] as String, at = b['head'] as String?;
      if (!name.startsWith('$active (') || at == null || !isAncestor(parents, at, of: top.id)) continue;
      final commit = (await _byId(at))?.commit;
      if (commit == null) continue;
      final hlc = Hlc.tick(await _clockOf('note_branches', 'note_id = ? AND name = ?', [noteId, name]));
      await _db.update('note_branches', {'deleted': 1, 'head': commit, 'base': null, 'hlc': hlc}, where: 'note_id = ? AND name = ?', whereArgs: [noteId, name]);
    }
  }

  /// Whether [there] is where a rebase put a branch that was at [here] (or had gone no further): [moved] says from which commit to
  /// which.
  Future<bool> _movedOn(String noteId, NoteVersion here, NoteVersion there, List<({String from, String? to})> moved) async {
    if (moved.isEmpty) return false;
    final parents = (await graph(noteId)).parents;
    final ids = {for (final r in await _db.query('note_versions', columns: ['id', 'commit_hash'], where: 'note_id = ? AND commit_hash IS NOT NULL', whereArgs: [noteId])) r['commit_hash']: r['id'] as String};
    bool before(String a, String b) => a == b || isAncestor(parents, a, of: b);
    for (final m in moved) {
      final from = ids[m.from], to = ids[m.to];
      if (from != null && to != null && before(here.id, from) && before(to, there.id)) return true;
    }
    return false;
  }

  /// The version that says [x] and [y] came to the same. Every device that has both makes the very same one (its name is made of
  /// nothing but the two), so devices that each join them agree without another exchange.
  Future<String> _join(String noteId, String branch, NoteVersion x, NoteVersion y) async {
    final two = [x, y]..sort((a, b) => a.commit!.compareTo(b.commit!));
    final whole = two.firstWhere((v) => v.complete, orElse: () => two.first);
    final source = (await _db.query('note_versions', where: 'id = ?', whereArgs: [whole.id])).single;
    final parents = [for (final v in two) v.commit!];
    final time = max(x.at.millisecondsSinceEpoch, y.at.millisecondsSinceEpoch);
    final commit = commitHash(parents: parents, tree: source['tree'] as String, author: '', time: time, reason: VersionReason.merged.name);
    final made = await _db.query('note_versions', columns: ['id'], where: 'note_id = ? AND commit_hash = ?', whereArgs: [noteId, commit]);
    if (made.isNotEmpty) return made.single['id'] as String;
    final id = '${_now().microsecondsSinceEpoch.toRadixString(36)}${Random.secure().nextInt(1 << 30).toRadixString(36)}';
    final file = p.join(p.dirname(whole._file), '$id.zip');
    await File(whole._file).copy(file);
    await _db.insert('note_versions', {
      'id': id,
      'note_id': noteId,
      'created_at': time,
      'manual': 0,
      'reason': VersionReason.merged.name,
      'branch': branch,
      'fingerprint': source['fingerprint'],
      'file': file,
      'blobs': source['blobs'],
      'size': source['size'],
      'parent': two[0].id,
      'merge_parent': two[1].id,
      'parents': parents.join(','),
      'commit_hash': commit,
      'tree': source['tree'],
      'author': '',
    });
    return id;
  }

  /// The version here that [commit] is, or the nearest it was made from if it was taken out here.
  Future<String?> _heldFor(String noteId, String commit) async {
    final seen = <String>{};
    final todo = [commit];
    while (todo.isNotEmpty && seen.length < 1000) {
      final hash = todo.removeAt(0);
      if (!seen.add(hash)) continue;
      final found = await _db.query('note_versions', columns: ['id'], where: 'note_id = ? AND commit_hash = ?', whereArgs: [noteId, hash]);
      if (found.isNotEmpty) return found.single['id'] as String;
      final marker = await _db.query('note_refs', columns: ['target'], where: "note_id = ? AND kind IN ('gone', 'pruned') AND name = ?", whereArgs: [noteId, hash]);
      for (final m in marker) {
        todo.addAll(_marker(m['target']).from);
      }
    }
    return null;
  }

  /// What the marker of a commit that was taken out says: what was known of it then, and what it was made from.
  static ({int? hlc, List<String> from}) _marker(Object? target) {
    try {
      final m = jsonDecode(target as String) as Map;
      return (hlc: m['hlc'] is int ? m['hlc'] as int : null, from: [for (final h in (m['from'] as List? ?? const [])) if (h is String) h]);
    } catch (_) {
      return (hlc: null, from: const <String>[]);
    }
  }

  /// Takes over where the branches, tags and stashes of another of one's own devices are, after its commits. All of it is checked
  /// before any of it is done. The newer change of a tag or name wins. Nothing with work the other side had not seen is deleted. A
  /// branch moves forward when the other side is further on; where both went on, theirs is added beside as "name ([from])" and this
  /// one stays. The branch the note is on moves only with the content of the note: whoever brings the content calls this again.
  Future<void> takeRefs(String noteId, HistoryState theirs, {required String from}) async {
    if (!await mayLeaveDevice(noteId)) return;
    final refs = [
      for (final r in theirs.refs)
        if (r['kind'] == 'gone')
          (kind: 'gone', name: _hash(r['name']), target: _text(r['target'], 2000), at: 0, hlc: null as int?, deleted: false)
        else if (r['kind'] == 'tag' || r['kind'] == 'stash' || r['kind'] == 'moved')
          (
            kind: r['kind'] as String,
            name: _text(r['name'], 200) ?? (throw HistoryRejected('a ref without a name')),
            target: r['target'] == null ? null : _hash(r['target']),
            at: _number(r['created_at']),
            hlc: r['hlc'] == null ? null : _number(r['hlc']),
            deleted: r['deleted'] == 1,
          ),
    ];
    final branches = [
      for (final r in theirs.branches)
        (
          name: _text(r['name'], 200) ?? (throw HistoryRejected('a branch without a name')),
          head: r['head'] == null ? null : _hash(r['head']),
          base: r['base'] == null ? null : _hash(r['base']),
          at: _number(r['created_at']),
          hlc: r['hlc'] == null ? null : _number(r['hlc']),
          activated: r['activated'] == null ? 0 : _number(r['activated']),
          deleted: r['deleted'] == 1,
        ),
    ];
    final kept = [for (final r in theirs.kept) (commit: _hash(r['commit']), label: _text(r['label'], 500), hlc: r['hlc'] == null ? null : _number(r['hlc']))];
    final theirActive = _text(theirs.active, 200) ?? NoteHistory.mainBranch;
    await _oneAtATime(() async {
      await _fillCommits();
      // what needs more than the history's tables is done first; the rest is written as one
      final note = await _notes.loadNote(noteId);
      if (note == null) return;
      final content = NoteHistory.fingerprint(note);
      var active = await activeBranch(noteId);
      Future<NoteVersion?> named(String? commit) async {
        if (commit == null) return null;
        final found = await _db.query('note_versions', where: 'note_id = ? AND commit_hash = ?', whereArgs: [noteId, commit]);
        return found.isEmpty ? null : NoteVersion._fromRow(found.single);
      }

      // the note travelled to another branch there, and its content has arrived: this one follows
      ({String name, int at})? follow;
      final theirRow = branches.where((b) => b.name == theirActive && !b.deleted).firstOrNull;
      if (theirRow != null && theirActive != active) {
        final mine = (await _db.rawQuery('SELECT MAX(activated) AS n FROM note_branches WHERE note_id = ?', [noteId])).single['n'];
        if ((mine == null || theirRow.activated > wholeNumber(mine)) && (await named(theirRow.head))?._content == content) follow = (name: theirActive, at: theirRow.activated);
      }
      // changed here since the last version: kept first, so that where the two stand is known
      if (follow == null) {
        final pinned = await _db.query('note_branches', where: 'note_id = ? AND name = ? AND head IS NOT NULL', whereArgs: [noteId, active]);
        final here = pinned.isEmpty ? null : await head(noteId, active);
        if (here != null) {
          final other = await named(branches.where((b) => b.name == active && !b.deleted).firstOrNull?.head);
          final parents = (await graph(noteId)).parents;
          final apart = other != null && !isAncestor(parents, other.id, of: here.id) && !isAncestor(parents, here.id, of: other.id);
          var settled = false;
          // the two went on apart and the note has since taken theirs in: put together with what was here, or in its place
          if (apart && !(other._content == content && here._content == content) && (other._content == content || await _has(noteId, here, other, other))) {
            if (here._content != content && !await _has(noteId, here, other, here)) {
              // (what was here is not all in the note any more: it keeps a branch of its own, and the line goes on from theirs)
              await _putAside(noteId, active, here, from);
              await _setHead(noteId, active, other.id);
              if (other._content != content) await _snapshot(noteId, reason: VersionReason.merged);
              settled = true;
            } else if (other._content != content) {
              // (both are in it: the version says so, and the next merge begins from here)
              await _snapshot(noteId, reason: VersionReason.merged, mergeOf: other);
              settled = true;
            }
          }
          if (!settled && here._content != content) {
            final moved = [for (final r in refs) if (r.kind == 'moved' && !r.deleted) (from: r.name, to: r.target)];
            final forward = other != null && other._content == content && (isAncestor(parents, here.id, of: other.id) || await _movedOn(noteId, here, other, moved));
            if (!forward) {
              // came from elsewhere without all of what was here (both sides changed the same thing, and theirs won): that is
              // no edit of what was here, which keeps a branch of its own. Which device is read first must not decide it
              if (other != null && _arrived[noteId] == content && !await _has(noteId, here, other, here)) {
                final base = mergeBase(parents, (await graph(noteId)).times, here.id, other.id);
                if (base != null && base != here.id) {
                  await _putAside(noteId, active, here, from);
                  await _setHead(noteId, active, base);
                }
              }
              await _snapshot(noteId);
            }
          }
        }
      }
      await _atomically(() async {
        await _takeRefs(noteId, refs, branches, kept, from, content, follow);
        await _dropTakenIn(noteId);
      });
      _arrived.remove(noteId); // (the history now says what arrived)
      await _collect();
    });
    _changed();
  }

  Future<void> _takeRefs(
      String noteId,
      List<({String kind, String name, String? target, int at, int? hlc, bool deleted})> refs,
      List<({String name, String? head, String? base, int at, int? hlc, int activated, bool deleted})> branches,
      List<({String commit, String? label, int? hlc})> kept,
      String from,
      String content,
      ({String name, int at})? follow) async {
    Future<Map<String, String>> ids() async => {
          for (final r in await _db.query('note_versions', columns: ['id', 'commit_hash'], where: 'note_id = ? AND commit_hash IS NOT NULL', whereArgs: [noteId]))
            r['commit_hash'] as String: r['id'] as String,
        };
    var held = await ids();
    bool newer(int? theirsAt, Object? mine) => theirsAt != null && (mine == null || theirsAt > wholeNumber(mine));
    Future<Map<String, Object?>?> row(String name) async {
      final rows = await _db.query('note_branches', where: 'note_id = ? AND name = ?', whereArgs: [noteId, name]);
      return rows.isEmpty ? null : rows.single;
    }

    Future<void> put(String name, String? head, String? base, int at, int? hlc, {bool gone = false}) async {
      final there = await row(name);
      final active = there?['active'] == 1;
      await _db.insert('note_branches',
          {'note_id': noteId, 'name': name, 'base': base, 'head': head, 'created_at': at, 'active': active && !gone ? 1 : 0, 'activated': there?['activated'], 'hlc': hlc, 'deleted': gone ? 1 : 0},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }

    /// Whether some branch here has the version [id] in it already.
    Future<bool> have(String id) async {
      final g = await graph(noteId);
      for (final b in await _db.query('note_branches', columns: ['name', 'head'], where: 'note_id = ? AND deleted = 0', whereArgs: [noteId])) {
        final at = b['head'] as String?;
        if (at != null && isAncestor(g.parents, id, of: at)) return true;
      }
      return false;
    }

    for (final k in kept) {
      final id = held[k.commit];
      if (id == null) continue;
      final row = (await _db.query('note_versions', columns: ['hlc', 'label'], where: 'id = ?', whereArgs: [id])).single;
      final mine = row['hlc'];
      // (named on two devices in the same millisecond: both take the same one of the two names)
      final tied = k.hlc != null && mine != null && k.hlc == wholeNumber(mine) && (k.label ?? '').compareTo(row['label'] as String? ?? '') > 0;
      if (tied || newer(k.hlc, mine)) await _db.update('note_versions', {'manual': 1, 'label': k.label, 'hlc': k.hlc}, where: 'id = ?', whereArgs: [id]);
    }

    // deleted branches first. One with work the other side never saw stays, and so does what that work was made from
    final stays = <String>{};
    for (final b in branches.where((b) => b.deleted && b.name != NoteHistory.mainBranch)) {
      final mine = await row(b.name);
      if (mine == null) {
        await put(b.name, b.head, null, b.at, b.hlc, gone: true);
        continue;
      }
      if (mine['deleted'] == 1) continue;
      final here = await head(noteId, b.name);
      final known = b.head == null ? null : held[b.head];
      final seen = here == null || (known != null && isAncestor((await graph(noteId)).parents, here.id, of: known));
      if (seen && mine['active'] != 1 && newer(b.hlc, mine['hlc'])) {
        await put(b.name, b.head, null, b.at, b.hlc, gone: true);
      } else if (here != null) {
        stays.addAll(ancestorsOf((await graph(noteId)).parents, here.id));
      }
    }

    // then deleted versions, unless something here still stands on one, or it was saved here without the other side knowing
    final needed = await _needed(noteId);
    final deleted = <NoteVersion>[];
    for (final r in refs.where((r) => r.kind == 'gone')) {
      final id = held[r.name];
      if (id == null || needed.contains(id) || stays.contains(id)) continue;
      final v = (await _db.query('note_versions', where: 'id = ?', whereArgs: [id])).single;
      final known = _marker(r.target).hlc;
      if (v['manual'] == 1 && v['hlc'] != null && (known == null || wholeNumber(v['hlc']) > known)) continue;
      deleted.add(NoteVersion._fromRow(v));
    }
    await _remove(deleted);
    held = await ids();

    for (final r in refs.where((r) => r.kind != 'gone')) {
      final mine = await _db.query('note_refs', where: 'note_id = ? AND kind = ? AND name = ?', whereArgs: [noteId, r.kind, r.name]);
      if (mine.isNotEmpty && !newer(r.hlc, mine.single['hlc'])) continue;
      final target = held[r.target] ?? (mine.isEmpty ? null : mine.single['target'] as String);
      if (target == null) continue;
      await _db.insert('note_refs', {'note_id': noteId, 'kind': r.kind, 'name': r.name, 'target': target, 'created_at': r.at, 'hlc': r.hlc, 'deleted': r.deleted ? 1 : 0},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }

    if (follow != null) {
      final theirs = branches.firstWhere((b) => b.name == follow.name && !b.deleted);
      final mine = await row(follow.name);
      if (follow.name != NoteHistory.mainBranch && (mine == null || mine['deleted'] == 1)) await put(follow.name, held[theirs.head], held[theirs.base], theirs.at, theirs.hlc);
      await _activate(noteId, follow.name, at: follow.at);
    }
    final active = await activeBranch(noteId);
    for (final b in branches.where((b) => !b.deleted)) {
      final at = held[b.head];
      if (at == null) continue;
      final other = (await _byId(at))!;
      final base = held[b.base];
      final mine = await row(b.name);
      if (mine != null && mine['deleted'] == 1) {
        // (deleted here, and worked on there since: it comes back)
        if (other.commit != mine['head'] && !await have(at)) await put(b.name, at, base, b.at, b.hlc);
        continue;
      }
      final isMain = b.name == NoteHistory.mainBranch;
      // (a branch that began from nothing was added by a meeting like this one: not sent back to whoever has its line already)
      if (mine == null && !isMain && b.name != active) {
        if (b.base != null || !await have(at)) await put(b.name, at, base, b.at, b.hlc);
        continue;
      }
      var here = mine?['head'] == null ? null : await _byId(mine!['head'] as String);
      if (b.name != active) {
        here ??= await head(noteId, b.name);
      } else if (here == null) {
        // (the note here has no place in its own history yet: it takes theirs only if it is that)
        if (other._content == content) await _setHead(noteId, b.name, at);
        continue;
      }
      if (here == null) {
        await _setHead(noteId, b.name, at);
        continue;
      }
      if (here.id == at) continue;
      final g = await graph(noteId);
      if (isAncestor(g.parents, at, of: here.id)) continue;
      final moved = [
        for (final r in await _db.query('note_refs', columns: ['name', 'target'], where: "note_id = ? AND kind = 'moved' AND deleted = 0", whereArgs: [noteId]))
          (from: r['name'] as String, to: (await _byId(r['target'] as String))?.commit),
      ];
      // (rebased there: what is here was taken along, and where it was is kept under a tag)
      final forward = isAncestor(g.parents, here.id, of: at) || await _movedOn(noteId, here, other, moved);
      final follows = b.name != active || other._content == content;
      if (forward) {
        if (follows) await _setHead(noteId, b.name, at);
        continue;
      }
      if (other._content.isNotEmpty && other._content == here._content && (b.name != active || here._content == content)) {
        // both came to the same content, each along its own way: the two are joined, so that neither way is lost
        await _setHead(noteId, b.name, await _join(noteId, b.name, here, other));
        continue;
      }
      if (await have(at)) continue;
      // beside it, under a name of its own: one that is free, or that this line has moved on from
      for (var n = 1; n <= 100; n++) {
        final name = n == 1 ? '${b.name} ($from)' : '${b.name} ($from) $n';
        final there = await row(name);
        final old = there == null || there['deleted'] == 1 ? null : there['head'] as String?;
        if (there == null || there['deleted'] == 1 || (there['active'] != 1 && old != null && isAncestor(g.parents, old, of: at))) {
          await put(name, at, null, there == null ? _now().millisecondsSinceEpoch : there['created_at'] as int, b.hlc);
          break;
        }
      }
    }
  }
}
