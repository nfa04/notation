import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/lock_crypto.dart';
import 'app_secure_storage.dart';
import 'locked_study.dart';
import 'settings_repository.dart';

/// What keeps a conversation free of the text of locked notes (see [HiddenText.seal]).
class ChatSeal {
  /// Fires when a note was put away, opened or had its lock taken off.
  final Stream<void> changes;

  /// The messages of a conversation as they may be kept and shown now, one for each given: those that draw on a locked note are empty
  /// ones with `h`, and those of a note that is open again are back.
  final Future<List<Map<String, Object?>>> Function(List<Map<String, Object?>> messages) messages;

  /// The sources of a conversation without the titles of locked notes.
  final Future<List<Object?>> Function(List<Object?> scope) scope;

  const ChatSeal(this.changes, this.messages, this.scope);
}

/// What says something of a locked note outside of it and cannot go into its encrypted block: the questions and answers of other
/// conversations that drew on it (a conversation stays on its device, the block travels and is replaced by newer ones), and, where
/// there is no key of the note to write the block with (a lock that came from another device, a note locked by an earlier version), the
/// study content made from it. Both are kept in the settings (which do not sync under these keys), encrypted with a key of this device
/// that is in the keystore: they are not to be read in the database or a backup of it. They come back when every note they drew on is
/// open. Without a keystore nothing is moved, so that nothing is lost.
class HiddenText {
  /// The key of this device; null when there is no keystore to keep it in. (Tests put their own here.)
  static Future<Uint8List?> Function() deviceKey = _keystoreKey;

  static const chatPrefix = 'assistant_chat:', messagePrefix = 'hidden_chat:', studyPrefix = 'hidden_study:';
  static const _keyName = 'hidden_text_key';

  static Future<Uint8List?>? _made;

  static Future<Uint8List?> _keystoreKey() async {
    final key = await (_made ??= () async {
      try {
        final kept = await appSecureStorage.read(key: _keyName);
        if (kept != null) return base64.decode(kept);
        final fresh = randomBytes(32);
        await appSecureStorage.write(key: _keyName, value: base64.encode(fresh));
        return fresh;
      } catch (e) {
        debugPrint('the key for the hidden text could not be had: $e');
        return null;
      }
    }());
    if (key == null) _made = null; // (asked again next time)
    return key;
  }

  final Database _db;
  final LockedStudy _study;

  HiddenText(this._db, this._study);

  static final _feeds = Expando<StreamController<void>>();
  static final _sealing = Expando<Set<String>>();
  static final _queues = Expando<Future<void>>();

  StreamController<void> get _feed => _feeds[_db] ??= StreamController<void>.broadcast(sync: true);

  Stream<void> get changes => _feed.stream;

  void announce() => _feed.add(null);

  /// Note [id] is being put away: it counts as closed from here on, so that nothing of it is written back in between.
  void closing(String id) => (_sealing[_db] ??= {}).add(id);

  void done(String id) => _sealing[_db]?.remove(id);

  /// The notes that are locked and put away, or being put away right now.
  Future<Set<String>> closedNow() => _closed();

  Future<Set<String>> _closed() async => {...await LockedStudy.closedNotes(_db), ...?_sealing[_db]};

  /// One at a time; when nothing is going on, [work] starts at once.
  Future<T> _serial<T>(Future<T> Function() work) {
    final before = _queues[_db];
    final result = before == null ? work() : before.then((_) => work());
    late final Future<void> mine;
    mine = result.then((_) {}, onError: (_) {});
    _queues[_db] = mine;
    mine.whenComplete(() {
      if (identical(_queues[_db], mine)) _queues[_db] = null;
    });
    return result;
  }

  /// The settings whose key starts with [prefix], by key. (Only those are read: the values of others may be large.)
  Future<Map<String, String>> _under(String prefix) async => {
        for (final r in await _db.query('settings', columns: ['key', 'value'], where: 'key >= ? AND key < ?', whereArgs: [prefix, '$prefix\uffff'])) r['key'] as String: r['value'] as String,
      };

  SettingsRepository get _settings => SettingsRepository(_db);

  // ---- conversations

  /// The conversation kept under [key], as it may be shown now.
  Future<String?> loadChat(String key) => _serial(() => _sweep(key));

  /// Keeps the conversation [json] under [key] (null: forgets it). What it says of locked notes is not written.
  Future<void> saveChat(String key, String? json) => _serial(() async {
        if (json == null) return _settings.remove(key);
        await _settings.set(key, await _sifted(key, json) ?? json);
      }).catchError((Object e) => debugPrint('the conversation could not be kept: $e'));

  ChatSeal seal(String key) => ChatSeal(
        changes,
        (messages) => _serial(() async => await _messages(key, messages, await _closed()) ?? messages),
        (scope) async => await _scope(scope, await _closed()) ?? scope,
      );

  /// Takes what draws on locked notes out of every conversation that is kept.
  Future<void> sweepChats() => _serial(() async {
        for (final key in (await _under(chatPrefix)).keys) {
          await _sweep(key);
        }
      });

  Future<String?> _sweep(String key) async {
    final text = await _settings.get(key);
    if (text == null) return null;
    final next = await _sifted(key, text);
    if (next == null) return text;
    await _settings.set(key, next);
    return next;
  }

  /// The kept conversation [json] as it may be kept now; null when nothing in it changes.
  Future<String?> _sifted(String key, String json) async {
    final Object? kept;
    try {
      kept = jsonDecode(json);
    } on FormatException {
      return null;
    }
    final list = kept is Map ? kept['m'] : kept;
    if (list is! List) return null;
    final closed = await _closed();
    final messages = await _messages(key, [for (final m in list.whereType<Map>()) m.cast<String, Object?>()], closed);
    final was = kept is Map && kept['s'] is List ? kept['s'] as List : null;
    final scope = was == null ? null : await _scope(was, closed);
    if (messages == null && scope == null) return null;
    return jsonEncode(kept is Map ? {...kept, 's': ?scope, 'm': ?messages} : messages);
  }

  /// The notes a kept message drew on: those it was said to draw on (`r`) and those its citations name (`c`).
  static Set<String> citedBy(Map<String, Object?> message) {
    final drew = message['r'], check = message['c'];
    final sources = check is Map ? check['s'] : null;
    return {
      if (drew is List) for (final r in drew) '$r',
      if (sources is List)
        for (final s in sources)
          if (s is Map)
            for (final mark in [s['k'], s['b']])
              if (mark is Map && mark['n'] is String) mark['n'] as String,
    };
  }

  /// A question with its answer at a time; null when nothing changes.
  Future<List<Map<String, Object?>>?> _messages(String chat, List<Map<String, Object?>> list, Set<String> closed) async {
    if (closed.isEmpty && !list.any((m) => m['h'] != null)) return null;
    final out = <Map<String, Object?>>[];
    var changed = false;
    for (var i = 0; i < list.length;) {
      final pair = list[i]['u'] == true && i + 1 < list.length && list[i + 1]['u'] != true;
      final group = list.sublist(i, i += pair ? 2 : 1);
      final next = group.first['h'] is String ? await _reveal(group, closed) : await _hide(chat, group, closed);
      changed = changed || next != null;
      out.addAll(next ?? group);
    }
    return changed ? out : null;
  }

  Future<List<Map<String, Object?>>?> _hide(String chat, List<Map<String, Object?>> group, Set<String> closed) async {
    final cited = {for (final m in group) ...citedBy(m)}..remove('');
    final locked = cited.intersection(closed);
    if (locked.isEmpty) return null;
    final key = await deviceKey();
    if (key == null) return null;
    final id = base64Url.encode(randomBytes(12));
    final sealed = await encrypt(key, utf8.encode(jsonEncode(group)));
    await _settings.set('$messagePrefix$id', jsonEncode({'c': [...cited], 'l': [...locked], 'n': base64.encode(sealed.nonce), 'd': base64.encode(sealed.data)}));
    return [for (final m in group) {'u': m['u'] == true, 't': '', 'h': id}];
  }

  /// The messages a placeholder stands for, when every note they drew on may be read; null: nothing changes. A note that was locked when
  /// they were put away has to be there still: deleting it does not show what it said (the placeholders then say so, `g`).
  Future<List<Map<String, Object?>>?> _reveal(List<Map<String, Object?>> group, Set<String> closed) async {
    final name = '$messagePrefix${group.first['h']}';
    final envelope = _decode(await _settings.get(name));
    if (envelope == null) return null;
    final cited = {for (final c in envelope['c'] as List) '$c'}, locked = {for (final c in envelope['l'] as List) '$c'};
    for (final id in locked) {
      if ((await _db.query('notes', columns: ['id'], where: 'id = ?', whereArgs: [id])).isEmpty) {
        // (deleted for good: the placeholders are marked, so that they promise nothing)
        return group.first['g'] == true ? null : [for (final m in group) {...m, 'g': true}];
      }
    }
    final shut = cited.intersection(closed);
    if (shut.isNotEmpty) {
      if (!locked.containsAll(shut)) await _settings.set(name, jsonEncode({...envelope, 'l': [...locked.union(shut)]}));
      return null;
    }
    final clear = await _open(envelope);
    return clear is List ? [for (final m in clear) (m as Map).cast<String, Object?>()] : null;
  }

  static Map<String, Object?>? _decode(String? text) {
    if (text == null) return null;
    try {
      final j = jsonDecode(text);
      return j is Map ? j.cast<String, Object?>() : null;
    } on FormatException {
      return null;
    }
  }

  Future<Object?> _open(Map<String, Object?> envelope) async {
    final key = await deviceKey();
    if (key == null) return null;
    final clear = await decrypt(key, base64.decode(envelope['n'] as String), base64.decode(envelope['d'] as String));
    return clear == null ? null : jsonDecode(utf8.decode(clear));
  }

  Future<List<Object?>?> _scope(List<Object?> scope, Set<String> closed) async {
    var changed = false;
    final out = <Object?>[];
    for (var item in scope) {
      if (item is Map && item['k'] == 'note' && item['i'] is String) {
        if (closed.contains(item['i'])) {
          if (item['t'] != null) {
            item = {...item}..remove('t');
            changed = true;
          }
        } else if (item['t'] == null) {
          final rows = await _db.query('notes', columns: ['title'], where: 'id = ?', whereArgs: [item['i']]);
          final title = rows.firstOrNull?['title'] as String? ?? '';
          if (title.isNotEmpty) {
            item = {...item, 't': title};
            changed = true;
          }
        }
      }
      out.add(item);
    }
    return changed ? out : null;
  }

  // ---- study content

  /// Takes what was made from note [noteId] out of the database and keeps it here, where its encrypted block cannot be written.
  Future<void> putAwayStudy(String noteId) => _serial(() async {
        final study = await _study.collect(noteId);
        if (study.isEmpty) return;
        final key = await deviceKey();
        if (key == null) return;
        final name = '$studyPrefix$noteId';
        final envelope = _decode(await _settings.get(name));
        final old = envelope == null ? null : await _open(envelope);
        if (envelope != null && old == null) return; // (what is kept cannot be read: it is not written over)
        await _keepStudy(name, key, old is Map ? _merged(old.cast<String, Object?>(), study) : study);
        await _study.takeOut(noteId, study);
      });

  Future<void> _keepStudy(String name, Uint8List key, Map<String, Object?> study) async {
    final sealed = await encrypt(key, utf8.encode(jsonEncode(study)));
    await _settings.set(name, jsonEncode({'n': base64.encode(sealed.nonce), 'd': base64.encode(sealed.data)}));
  }

  static Map<String, Object?> _merged(Map<String, Object?> old, Map<String, Object?> now) {
    Map<String, Object?> of(Object? m) => m is Map ? m.cast<String, Object?>() : {};
    List<Object?> byId(Object? a, Object? b) => {for (final r in [if (a is List) ...a, if (b is List) ...b]) (r as Map)['id']: r}.values.toList();
    final out = <String, Object?>{};
    final cards = byId(old['cards'], now['cards']);
    if (cards.isNotEmpty) out['cards'] = cards;
    final learn = {for (final grp in {...of(old['learn']).keys, ...of(now['learn']).keys}) grp: byId(of(old['learn'])[grp], of(now['learn'])[grp])};
    if (learn.isNotEmpty) out['learn'] = learn;
    final quotes = {...of(old['quotes']), ...of(now['quotes'])};
    if (quotes.isNotEmpty) out['quotes'] = quotes;
    final pictures = {...of(old['pictures']), ...of(now['pictures'])};
    if (pictures.isNotEmpty) out['pictures'] = pictures;
    for (final part in const ['exams', 'plans']) {
      final both = {for (final id in {...of(old[part]).keys, ...of(now[part]).keys}) id: {...of(of(old[part])[id]), ...of(of(now[part])[id])}};
      if (both.isNotEmpty) out[part] = both;
    }
    return out;
  }

  /// Puts back what [putAwayStudy] kept of the notes that are not closed. What cannot come back yet (it also drew on a note that is
  /// still closed) stays kept.
  Future<void> restoreStudy() => _serial(() async {
        final rows = await _under(studyPrefix);
        if (rows.isEmpty) return;
        final closed = await _closed();
        for (final MapEntry(key: name, :value) in rows.entries) {
          final noteId = name.substring(studyPrefix.length);
          if (closed.contains(noteId) || (await _db.query('notes', columns: ['id'], where: 'id = ?', whereArgs: [noteId])).isEmpty) continue;
          final envelope = _decode(value), key = await deviceKey();
          final study = envelope == null ? null : await _open(envelope);
          if (key == null || study is! Map) continue;
          final kept = study.cast<String, Object?>();
          await _study.restore(noteId, kept);
          final left = <String, Object?>{};
          for (final MapEntry(key: grp, value: items) in ((kept['learn'] as Map?) ?? const {}).entries) {
            final missing = [
              for (final r in items as List)
                if ((r as Map)['removed'] == 0 && (await _db.query('learning_items', columns: ['id'], where: 'id = ?', whereArgs: [r['id']])).isEmpty) r,
            ];
            if (missing.isNotEmpty) left[grp as String] = missing;
          }
          if (left.isEmpty) {
            await _settings.remove(name);
          } else {
            await _keepStudy(name, key, {'learn': left});
          }
        }
      });

  // ---- at the start

  /// Puts away what an earlier version, or a run that stopped, left in the open of the notes that are closed, and forgets the hidden
  /// messages no conversation has a place for any more (it was cleared, or dropped them as old).
  Future<void> startup() async {
    final closed = await LockedStudy.closedNotes(_db);
    if (closed.isNotEmpty) {
      await _db.rawQuery('PRAGMA secure_delete = ON');
      try {
        for (final id in closed) {
          await putAwayStudy(id);
          await _db.update('mastery_log', {'ref': null}, where: "note_id = ? AND kind = 'quiz' AND ref IS NOT NULL", whereArgs: [id]);
        }
        await sweepChats();
      } finally {
        await _db.rawQuery('PRAGMA secure_delete = OFF');
      }
      try {
        await _db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      } catch (_) {
        // (not every platform has a log)
      }
    }
    await restoreStudy();
    await _serial(() async {
      final envelopes = (await _under(messagePrefix)).keys.toList();
      if (envelopes.isEmpty) return;
      final chats = (await _under(chatPrefix)).values.join();
      for (final name in envelopes) {
        if (!chats.contains('"${name.substring(messagePrefix.length)}"')) await _settings.remove(name);
      }
    });
  }
}
