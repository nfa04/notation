import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;

import '../history/note_history.dart';
import 'blob_exchange.dart';

// The histories of the notes, after the notes themselves were brought together, between two of one person's own devices (never with
// anyone else: a history holds what was erased). Each says in a word per note what it holds; for the notes where the two differ, both
// say which versions and branches they have, ask for the versions they lack, and then take over where the other's branches are.
//
// Both sides run the same steps at the same time. Every step ends with a message of its own, so neither waits for what will not come.

class HistorySync {
  /// The most one meeting brings over in one direction; the rest comes at the next.
  static const maxVersions = 300;
  static const maxBytes = 200 << 20;

  final NoteHistory history;
  final Future<void> Function(Map<String, Object?> message) send;

  /// The next message of the other device; throws when none comes.
  final Future<Map<String, Object?>> Function() next;

  /// The name of the other device, for branches of its own that are added here.
  final String peerName;

  /// Notes the sync of the notes just put together with this peer's without a conflict, and when the peer's was saved.
  final Map<String, int> merged;

  /// Notes that are left alone now (open in an editor, or not taken in yet).
  final Set<String> skip;

  HistorySync(this.history, {required this.send, required this.next, required this.peerName, this.skip = const {}, this.merged = const {}});

  Never _broken() => throw StateError('the other device did not follow the protocol of the histories');

  /// The messages up to the next `hend`; each goes to [take].
  Future<void> _until(Future<void> Function(Map<String, Object?> m) take) async {
    while (true) {
      final m = await next();
      if (m['t'] == 'hend') return;
      await take(m);
    }
  }

  Future<void> _end() => send({'t': 'hend'});

  /// Returns how many versions were taken in.
  Future<int> run() async {
    await history.flush();
    // 1. a word for each note
    final mine = await history.historyDigests();
    final list = [for (final e in mine.entries) if (!skip.contains(e.key)) [e.key, e.value]];
    for (var i = 0; i < list.length; i += 500) {
      await send({'t': 'hlist', 'l': list.sublist(i, i + 500 > list.length ? list.length : i + 500)});
    }
    await _end();
    final differing = <String>[];
    await _until((m) async {
      if (m['t'] != 'hlist' || m['l'] is! List) _broken();
      for (final x in m['l'] as List) {
        if (x is! List || x.length != 2) _broken();
        final id = x[0], digest = x[1];
        if (id is String && mine.containsKey(id) && !skip.contains(id) && mine[id] != digest) differing.add(id);
      }
    });
    differing.sort();

    // 2. what each holds of the notes that differ
    for (final id in differing) {
      final state = await history.stateToSend(id);
      if (state != null) await send({'t': 'hstate', 'note': id, 's': state.toJson(), 'have': await history.blobsOf(id)});
    }
    await _end();
    final theirs = <String, ({HistoryState state, Set<String> have})>{};
    await _until((m) async {
      final id = m['note'];
      if (m['t'] != 'hstate' || id is! String || m['s'] is! Map) _broken();
      if (!differing.contains(id)) return;
      try {
        theirs[id] = (state: HistoryState.fromJson(m['s'] as Map), have: {for (final h in (m['have'] as List? ?? const [])) if (h is String) h});
      } on HistoryRejected catch (e) {
        debugPrint('[history] the history of a note was not taken: $e');
      }
    });

    // 3. which versions each asks for
    final asked = <String, List<String>>{};
    final cut = <String>{}; // notes of which not everything is asked for this time
    var room = maxVersions;
    // (the notes that just arrived come first: what is left for another time should not be them)
    for (final e in theirs.entries.toList()..sort((a, b) => (merged.containsKey(b.key) ? 1 : 0) - (merged.containsKey(a.key) ? 1 : 0))) {
      final wanted = await history.wantedCommits(e.key, e.value.state);
      if (wanted.length > room) cut.add(e.key);
      asked[e.key] = wanted.take(room).toList();
      room -= asked[e.key]!.length;
      if (asked[e.key]!.isNotEmpty) await send({'t': 'hwant', 'note': e.key, 'c': asked[e.key]});
    }
    await _end();
    final wanted = <String, List<String>>{};
    await _until((m) async {
      final id = m['note'];
      if (m['t'] != 'hwant' || id is! String || m['c'] is! List) _broken();
      if (differing.contains(id)) wanted[id] = [for (final c in (m['c'] as List).take(maxVersions)) if (c is String) c];
    });

    // 4. the versions, oldest first, each followed by its files in pieces
    var bytes = 0;
    final sent = <String>{};
    for (final e in wanted.entries) {
      for (final commit in e.value) {
        if (bytes >= maxBytes) break;
        final packed = await history.packCommit(e.key, commit, skip: {...?theirs[e.key]?.have, ...sent});
        if (packed == null) {
          await send({'t': 'hgone', 'note': e.key, 'c': commit}); // (a file of it is lost here: it is not waited for)
          continue;
        }
        final files = {'zip': packed.zip, ...packed.blobs};
        await send({'t': 'hcommit', 'note': e.key, 'm': packed.meta, 'f': {for (final f in files.entries) f.key: f.value.length}});
        for (final f in files.entries) {
          bytes += f.value.length;
          for (final piece in blobPieces(f.value)) {
            await send({'t': 'hpiece', 'h': f.key, 'd': piece});
          }
        }
        sent.addAll(packed.blobs.keys);
      }
    }
    await _end();

    var taken = 0;
    final arrived = <String, Set<String>>{};
    ({String note, Map<String, Object?> meta, Map<String, int> sizes, Map<String, BytesBuilder> files})? coming;
    Future<void> complete() async {
      final c = coming;
      if (c == null || c.sizes.entries.any((s) => c.files[s.key]!.length != s.value)) return;
      coming = null;
      try {
        await history.takeCommit(c.note, PackedCommit(c.meta, c.files.remove('zip')!.takeBytes(), {for (final f in c.files.entries) f.key: f.value.takeBytes()}));
        (arrived[c.note] ??= {}).add(c.meta['commit'] as String);
        taken++;
      } on HistoryRejected catch (e) {
        debugPrint('[history] a version was not taken: $e');
      }
    }

    var received = 0;
    await _until((m) async {
      if (m['t'] == 'hcommit') {
        final id = m['note'], meta = m['m'], sizes = m['f'];
        if (id is! String || meta is! Map || sizes is! Map || !asked.containsKey(id) || !asked[id]!.contains(meta['commit']) || sizes['zip'] is! int) _broken();
        final lengths = <String, int>{};
        for (final s in sizes.entries) {
          final n = s.value;
          if (s.key is! String || n is! int || n < 0) _broken();
          lengths[s.key as String] = n;
          received += n;
        }
        // (the other side stops at [maxBytes], after at most one version more)
        if (lengths.length > 1000 || received > maxBytes + 2 * BlobExchange.maxBlobLength) _broken();
        coming = (note: id, meta: meta.cast<String, Object?>(), sizes: lengths, files: {for (final k in lengths.keys) k: BytesBuilder(copy: false)});
        await complete(); // (nothing but empty files)
      } else if (m['t'] == 'hgone') {
        final id = m['note'], commit = m['c'];
        if (id is! String || commit is! String || !(asked[id]?.contains(commit) ?? false)) _broken();
        (arrived[id] ??= {}).add(commit);
      } else if (m['t'] == 'hpiece') {
        final c = coming, name = m['h'], data = m['d'];
        if (c == null || name is! String || data is! String || c.files[name] == null) _broken();
        c.files[name]!.add(base64.decode(data));
        if (c.files[name]!.length > c.sizes[name]!) _broken();
        await complete();
      } else {
        _broken();
      }
    });

    // 5. where the branches are, for the notes of which everything asked for came
    for (final e in theirs.entries) {
      if (cut.contains(e.key) || !(arrived[e.key] ?? const <String>{}).containsAll(asked[e.key] ?? const [])) continue;
      try {
        await history.takeRefs(e.key, e.value.state, from: peerName, mergedAt: merged[e.key]);
      } catch (err) {
        debugPrint('[history] the branches of a note were not taken over: $err');
      }
    }
    if (taken > 0) await history.trim();

    // (neither side closes the line while the other still has something on the way)
    await send({'t': 'hbye'});
    if ((await next())['t'] != 'hbye') _broken();
    return taken;
  }
}
