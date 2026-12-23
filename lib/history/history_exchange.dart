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

  HistoryState({this.commits = const [], this.branches = const [], this.refs = const []});

  Map<String, Object?> toJson() => {'commits': commits, 'branches': branches, 'refs': refs};

  static HistoryState fromJson(Map<Object?, Object?> json) {
    List<Object?> list(String key, int most) {
      final v = json[key];
      if (v is! List || v.length > most) throw HistoryRejected('$key is not a list that is taken');
      return v;
    }

    Map<String, Object?> row(Object? v) => v is Map ? v.cast<String, Object?>() : throw HistoryRejected('not a row');
    return HistoryState(
      commits: [for (final c in list('commits', HistoryExchange.maxCommits)) HistoryExchange._hash(c)],
      branches: [for (final r in list('branches', 1000)) row(r)],
      refs: [for (final r in list('refs', HistoryExchange.maxCommits)) row(r)],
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

  /// What is held of [noteId]; null when its history does not leave this device.
  Future<HistoryState?> historyState(String noteId) async {
    if (!await mayLeaveDevice(noteId)) return null;
    await _oneAtATime(_fillCommits);
    final versions = await _db.query('note_versions', columns: ['id', 'commit_hash'], where: 'note_id = ? AND commit_hash IS NOT NULL', whereArgs: [noteId], orderBy: 'created_at, rowid');
    final names = {for (final r in versions) r['id'] as String: r['commit_hash'] as String};
    final branches = await _db.query('note_branches', where: 'note_id = ?', whereArgs: [noteId]);
    final refs = await _db.query('note_refs', where: "note_id = ? AND kind <> 'pruned'", whereArgs: [noteId]);
    final main = branches.any((b) => b['name'] == NoteHistory.mainBranch) ? null : await head(noteId, NoteHistory.mainBranch);
    return HistoryState(
      commits: [for (final r in versions) r['commit_hash'] as String],
      branches: [
        for (final b in branches)
          {
            'name': b['name'],
            'base': names[b['base']],
            'head': names[b['head']],
            'created_at': b['created_at'],
            'hlc': b['hlc'],
            'deleted': b['deleted'],
          },
        if (main != null) {'name': NoteHistory.mainBranch, 'head': names[main.id], 'created_at': 0, 'deleted': 0},
      ],
      refs: [
        for (final r in refs)
          if (r['kind'] == 'gone' || r['deleted'] == 1 || names[r['target']] != null)
            {'kind': r['kind'], 'name': r['name'], 'target': names[r['target']], 'created_at': r['created_at'], 'hlc': r['hlc'], 'deleted': r['deleted']},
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
    for (final id in [r['parent'], r['merge_parent']].whereType<String>()) {
      final parent = await _db.query('note_versions', columns: ['commit_hash'], where: 'id = ?', whereArgs: [id]);
      if (parent.isNotEmpty && parent.single['commit_hash'] != null) links.add(parent.single['commit_hash'] as String);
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
      final local = <String>[];
      for (final hash in links.isEmpty ? parents : links) {
        final found = await _db.query('note_versions', columns: ['id'], where: 'note_id = ? AND commit_hash = ?', whereArgs: [noteId, hash]);
        if (found.isNotEmpty) local.add(found.single['id'] as String);
      }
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
        'fingerprint': _text(m['fingerprint'], 100) ?? '',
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

  /// Takes over where the branches, tags and stashes of another of one's own devices are, after its commits. The newer change of a tag
  /// wins. A branch moves forward when the other side is further on; where both went on, theirs is added beside as "name ([from])"
  /// and this one stays.
  Future<void> takeRefs(String noteId, HistoryState theirs, {required String from}) async {
    if (!await mayLeaveDevice(noteId)) return;
    Future<Map<String, String>> ids() async => {
          for (final r in await _db.query('note_versions', columns: ['id', 'commit_hash'], where: 'note_id = ? AND commit_hash IS NOT NULL', whereArgs: [noteId]))
            r['commit_hash'] as String: r['id'] as String,
        };
    var held = await ids();
    bool newer(Object? theirsAt, Object? mine) => theirsAt is int && (mine == null || theirsAt > wholeNumber(mine));

    // deletions first: what they deleted goes here too, unless something here still stands on it
    final deleted = <NoteVersion>[];
    final needed = await _needed(noteId);
    for (final r in theirs.refs) {
      if (r['kind'] != 'gone') continue;
      final id = held[_hash(r['name'])];
      final version = id == null || needed.contains(id) ? null : await _byId(id);
      if (version != null) deleted.add(version);
    }
    await _remove(deleted);
    held = await ids();

    for (final r in theirs.refs) {
      final kind = r['kind'];
      if (kind != 'tag' && kind != 'stash') continue;
      final name = _text(r['name'], 200);
      if (name == null || name.isEmpty) continue;
      final mine = await _db.query('note_refs', where: 'note_id = ? AND kind = ? AND name = ?', whereArgs: [noteId, kind, name]);
      if (mine.isNotEmpty && !newer(r['hlc'], mine.single['hlc'])) continue;
      final gone = r['deleted'] == 1;
      final target = held[r['target']] ?? (mine.isEmpty ? null : mine.single['target'] as String);
      if (target == null) continue;
      await _db.insert('note_refs', {'note_id': noteId, 'kind': kind, 'name': name, 'target': target, 'created_at': _number(r['created_at']), 'hlc': r['hlc'], 'deleted': gone ? 1 : 0},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }

    for (final r in theirs.branches) {
      final name = _text(r['name'], 200);
      if (name == null || name.isEmpty) continue;
      final rows = await _db.query('note_branches', where: 'note_id = ? AND name = ?', whereArgs: [noteId, name]);
      final mine = rows.isEmpty ? null : rows.single;
      final at = held[r['head']], base = held[r['base']];
      Future<void> put(String as, {required bool gone}) => _db.insert(
          'note_branches',
          {'note_id': noteId, 'name': as, 'base': base, 'head': at, 'created_at': _number(r['created_at']), 'active': 0, 'hlc': r['hlc'] is int ? r['hlc'] : null, 'deleted': gone ? 1 : 0},
          conflictAlgorithm: ConflictAlgorithm.replace);
      if (r['deleted'] == 1) {
        if (name != NoteHistory.mainBranch && (mine == null || (mine['active'] != 1 && newer(r['hlc'], mine['hlc'])))) await put(name, gone: true);
        continue;
      }
      if (at == null) continue;
      if (mine == null && name != NoteHistory.mainBranch) {
        await put(name, gone: false);
        continue;
      }
      if (mine != null && mine['deleted'] == 1) {
        if (newer(r['hlc'], mine['hlc'])) await put(name, gone: false);
        continue;
      }
      final here = await head(noteId, name);
      if (here == null) {
        await _setHead(noteId, name, at);
        continue;
      }
      if (here.id == at) continue;
      final g = await graph(noteId);
      if (isAncestor(g.parents, here.id, of: at)) {
        await _setHead(noteId, name, at);
      } else if (!isAncestor(g.parents, at, of: here.id)) {
        final other = (await _byId(at))!;
        if (other._fingerprint.isNotEmpty && other._fingerprint == here._fingerprint) {
          // (both kept the same content on their own: every device settles on the same one of the two)
          if (other.commit!.compareTo(here.commit ?? '') < 0) await _setHead(noteId, name, at);
        } else {
          // (not when some branch here has it already, or what goes back and forth would add branches without end)
          var there = false;
          for (final b in await _db.query('note_branches', columns: ['name'], where: 'note_id = ? AND deleted = 0', whereArgs: [noteId])) {
            final other = await head(noteId, b['name'] as String);
            if (other != null && isAncestor(g.parents, at, of: other.id)) there = true;
          }
          if (!there) await put('$name ($from)', gone: false);
        }
      }
    }
    _changed();
  }
}
