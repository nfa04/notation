import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../util/whole_number.dart';
import '../core/hlc.dart';
import 'sync_library.dart' show SyncManifest;

/// A manifest as it is sent to one peer: the manifest itself, the watermark it carries (a hybrid logical clock the peer repeats when it
/// acknowledges), and the digest of every line the full manifest held (what the peer is taken to have once it acknowledges).
class OutgoingManifest {
  final SyncManifest manifest;
  final int watermark;
  final Map<String, String> sigs;
  const OutgoingManifest(this.manifest, this.watermark, this.sigs);

  bool get incremental => manifest.incremental;
}

/// What the sync knows of the devices it meets (table `sync_peers`) and of what each was told and acknowledged (`sync_told`): which lines an
/// incremental manifest has to hold, and which tombstones and lineage entries are no longer needed. See docs/profile-sync.md.
class SyncPeers {
  final Database _db;
  SyncPeers(this._db);

  /// After this long a peer that did not come back is forgotten (its tombstones and lineage entries are pruned whether it saw them or
  /// not, and it is sent everything when it returns).
  static const forgetAfter = Duration(days: 180);

  /// A full manifest goes out at least this often, whatever was acknowledged (a database restored from a backup, a lost acknowledgement
  /// and the like are healed by it).
  static const fullEvery = Duration(days: 1);

  static String _digest(String text) => sha1.convert(utf8.encode(text)).toString().substring(0, 12);

  /// The key and digest of every line of [m] (folders, notes, locked notes, graphs, settings and tombstones; the decks of cards are always sent whole).
  static Map<String, String> sigsOf(SyncManifest m) => {
        for (final f in m.folders) 'f:${f.id}': _digest(jsonEncode(f.toJson())),
        // (what was agreed with other devices - the marks - is left out: it changes when a meeting ends and would send every line again; the
        // full manifest of the day carries it)
        for (final n in m.notes) 'n:${n.id}': _digest(jsonEncode(n.withMarksOf((_) => false).toJson())),
        for (final n in m.lockedNotes) 'l:${n.id}': _digest(jsonEncode(n.withMarksOf((_) => false).toJson())),
        for (final g in m.graphs) 'g:${g.uid}': _digest(jsonEncode(g.toJson())),
        for (final s in m.settings) 's:${s.key}': _digest(jsonEncode(s.toJson())),
        for (final t in m.tombs) 't:${t.kind}:${t.id}': _digest('${t.at}'),
      };

  Future<({int seen, int full, int acked, int got})?> _row(String peer) async {
    final rows = await _db.query('sync_peers', where: 'peer = ?', whereArgs: [peer]);
    if (rows.isEmpty) return null;
    final r = rows.single;
    return (seen: wholeNumber(r['seen_at']), full: wholeNumber(r['full_at']), acked: wholeNumber(r['acked_hlc']), got: wholeNumber(r['got_hlc']));
  }

  /// The watermark of the last manifest of [peer] that was taken in here (0: none); told to the peer at the next meeting.
  Future<int> gotFrom(String peer) async => (await _row(peer))?.got ?? 0;

  /// Notes that [peer] was met (or read) now.
  Future<void> touch(String peer, {int? now}) async {
    final t = now ?? DateTime.now().millisecondsSinceEpoch;
    await _db.rawInsert('INSERT INTO sync_peers (peer, seen_at) VALUES (?, ?) ON CONFLICT(peer) DO UPDATE SET seen_at = excluded.seen_at', [peer, t]);
  }

  /// The manifest to send to [peer] out of the [full] one. It holds only the lines [peer] has not acknowledged when [canIncremental] (the
  /// peer says it reads such a manifest), [theyGot] (what it says it took in last) is what it acknowledged, the last full manifest went out less than a day
  /// ago, and it was seen within [forgetAfter]. Otherwise it is the full manifest (that carries a watermark all the same, when the peer
  /// can acknowledge). The decks of cards are always whole, and nothing is ever left out of a full one.
  Future<OutgoingManifest> outgoingFor(SyncManifest full, String peer, {required bool canIncremental, int? theyGot, int? now}) async {
    final t = now ?? DateTime.now().millisecondsSinceEpoch;
    final row = await _row(peer);
    final sigs = sigsOf(full);
    final mark = Hlc.tick(row?.acked, now: t);
    if (!canIncremental) return OutgoingManifest(full, 0, sigs);
    var told = const <String, String>{};
    final eligible = row != null &&
        row.acked != 0 &&
        theyGot == row.acked &&
        t - row.full < fullEvery.inMilliseconds &&
        t - row.seen < forgetAfter.inMilliseconds;
    if (eligible) {
      told = {for (final r in await _db.query('sync_told', where: 'peer = ?', whereArgs: [peer])) r['key'] as String: r['sig'] as String};
    }
    if (!eligible || told.isEmpty) {
      return OutgoingManifest(_marked(full, mark, incremental: false), mark, sigs);
    }
    bool changed(String key) => told[key] != sigs[key];
    final slim = SyncManifest(
      [for (final f in full.folders) if (changed('f:${f.id}')) f],
      [for (final n in full.notes) if (changed('n:${n.id}')) n],
      [for (final s in full.settings) if (changed('s:${s.key}')) s],
      [for (final x in full.tombs) if (changed('t:${x.kind}:${x.id}')) x],
      lockedNotes: [for (final n in full.lockedNotes) if (changed('l:${n.id}')) n],
      graphs: [for (final g in full.graphs) if (changed('g:${g.uid}')) g],
      cards: full.cards,
      cardPictures: full.cardPictures,
      mastery: full.mastery,
      moves: full.moves,
      learn: full.learn,
      audio: full.audio,
      transcripts: full.transcripts,
      incremental: true,
      watermark: mark,
    );
    return OutgoingManifest(slim, mark, sigs);
  }

  static SyncManifest _marked(SyncManifest m, int watermark, {required bool incremental}) => SyncManifest(m.folders, m.notes, m.settings, m.tombs,
      lockedNotes: m.lockedNotes, graphs: m.graphs, cards: m.cards, cardPictures: m.cardPictures, mastery: m.mastery, moves: m.moves, learn: m.learn, audio: m.audio, transcripts: m.transcripts, incremental: incremental, watermark: watermark);

  /// [peer] says it took in [sent] (all of it, but the lines whose keys are in [skip]: those were not taken now, for a note open in an
  /// editor, say, and are sent again). What it was told is remembered; a full manifest also counts as the last full one.
  Future<void> acknowledge(String peer, OutgoingManifest sent, Set<String> skip, {int? now}) async {
    final t = now ?? DateTime.now().millisecondsSinceEpoch;
    final old = {for (final r in await _db.query('sync_told', where: 'peer = ?', whereArgs: [peer])) r['key'] as String: r['sig'] as String};
    // the lines of a full manifest that were not in this one were told before (an incremental one) and are as they were
    final told = <String, String>{
      for (final e in sent.sigs.entries)
        if (!skip.contains(e.key)) e.key: e.value else if (old[e.key] != null) e.key: old[e.key]!,
    };
    await _db.transaction((txn) async {
      await txn.delete('sync_told', where: 'peer = ?', whereArgs: [peer]);
      final batch = txn.batch();
      for (final e in told.entries) {
        batch.insert('sync_told', {'peer': peer, 'key': e.key, 'sig': e.value});
      }
      await batch.commit(noResult: true);
      await txn.rawInsert(
          'INSERT INTO sync_peers (peer, seen_at, full_at, acked_hlc) VALUES (?, ?, ?, ?) '
          'ON CONFLICT(peer) DO UPDATE SET seen_at = excluded.seen_at, acked_hlc = excluded.acked_hlc, full_at = ${sent.incremental ? 'sync_peers.full_at' : 'excluded.full_at'}',
          [peer, t, sent.incremental ? 0 : t, sent.watermark]);
    });
  }

  /// A manifest of [peer] with the watermark [watermark] was taken in; remembered, and told to [peer] at the next meeting.
  Future<void> took(String peer, int watermark, {int? now}) async {
    await _db.rawInsert(
        'INSERT INTO sync_peers (peer, seen_at, got_hlc) VALUES (?, ?, ?) ON CONFLICT(peer) DO UPDATE SET seen_at = excluded.seen_at, got_hlc = excluded.got_hlc',
        [peer, now ?? DateTime.now().millisecondsSinceEpoch, watermark]);
  }

  /// Forgets [peer] (it was removed from the profile, or was silent for too long): it is sent everything if it comes back.
  Future<void> forget(String peer) async {
    await _db.delete('sync_told', where: 'peer = ?', whereArgs: [peer]);
    await _db.delete('sync_peers', where: 'peer = ?', whereArgs: [peer]);
  }

  /// The peers that were silent for longer than [forgetAfter] (to be forgotten, with their marks).
  Future<List<String>> silent({int? now}) async {
    final cutoff = (now ?? DateTime.now().millisecondsSinceEpoch) - forgetAfter.inMilliseconds;
    return [for (final r in await _db.query('sync_peers', columns: ['peer'], where: 'seen_at < ?', whereArgs: [cutoff])) r['peer'] as String];
  }

  /// Deletes the tombstones every known peer has acknowledged (or all that are older than [forgetAfter]), the tombstone digests of what is
  /// gone, and the ancestors of notes every known peer has the version of (or that were not changed for [forgetAfter]); the lineage of
  /// notes that are gone altogether. [others] are the other devices of the profile: one that has no row here (never met) counts as a peer
  /// that acknowledged nothing. With no peer known at all nothing but age counts.
  Future<({int tombstones, int lineage})> prune({Iterable<String> others = const [], int? now}) async {
    final t = now ?? DateTime.now().millisecondsSinceEpoch;
    final cutoff = t - forgetAfter.inMilliseconds;
    final known = {for (final r in await _db.query('sync_peers', columns: ['peer'])) r['peer'] as String};
    final allMet = others.every(known.contains);
    var tombs = await _db.delete('sync_tombstones', where: 'deleted_at < ?', whereArgs: [cutoff]);
    var lineage = 0;
    if (known.isNotEmpty && allMet) {
      tombs += await _db.delete('sync_tombstones',
          where: "NOT EXISTS (SELECT 1 FROM sync_peers p WHERE NOT EXISTS (SELECT 1 FROM sync_told t WHERE t.peer = p.peer AND t.key = 't:' || sync_tombstones.kind || ':' || sync_tombstones.id))");
    }
    await _db.delete('sync_told',
        where: "key LIKE 't:%' AND NOT EXISTS (SELECT 1 FROM sync_tombstones s WHERE 't:' || s.kind || ':' || s.id = sync_told.key)");
    lineage += await _db.delete('sync_lineage', where: 'id NOT IN (SELECT id FROM notes)');
    // (a version below 2^42 is a time in ms, as before the clock; otherwise it holds the time times 2048)
    final old = 'CASE WHEN cur < 4398046511104 THEN cur ELSE cur / 2048 END < ?';
    lineage += await _db.update('sync_lineage', {'anc': '[]'}, where: "anc != '[]' AND $old", whereArgs: [cutoff]);
    if (known.isNotEmpty && allMet) {
      lineage += await _db.update('sync_lineage', {'anc': '[]'},
          where: "anc != '[]' AND NOT EXISTS (SELECT 1 FROM sync_peers p WHERE NOT EXISTS "
              "(SELECT 1 FROM sync_marks m WHERE m.peer = p.peer AND m.kind = 'note' AND m.id = sync_lineage.id AND m.version = sync_lineage.cur))");
    }
    return (tombstones: tombs, lineage: lineage);
  }
}
