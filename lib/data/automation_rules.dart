import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../core/hlc.dart';
import 'settings_repository.dart';

typedef _Row = ({String value, int hlc});

/// The automation rules as the settings keep them: one setting for each rule (`automation:<id>`, the rule as JSON; empty: deleted), so
/// that rules made or changed on two devices at once are all kept.
///
/// The versions of the app up to 0.3 know only one setting with the whole list ([listKey]), replaced as a whole. It is still written, as
/// a copy of the rules, for them; what comes from them is read into the rules ([take]), never put in its place. So that a change made
/// there can be told from a copy that is merely old, every rule of the list carries two entries in its `params`, which an old version
/// keeps in a rule it did not edit: `_was`, what the rule looked like, and `_mirror`, the rules the list had. From these:
///  - a rule that looks as `_was` says was not touched there: the rule here stays;
///  - a rule that is new, or was changed there later than here, is taken over;
///  - a rule that `_mirror` names and the list lacks was deleted there, and is deleted here unless it was changed here since;
///  - in a list without these entries (from before this version had written one) nothing can be told apart: a differing rule that is the
///    later one wins and what it replaces is kept as a switched-off copy. Nothing is deleted on the word of such a list.
///
/// Where it cannot be told, a rule is kept: a deletion that is lost shows the rule again, a lost rule shows nothing.
class AutomationRules {
  static const listKey = 'automations';
  static const prefix = 'automation:';

  /// The actions the versions that know only the list can read. They drop a rule with any other from the list they write, so such a
  /// missing rule says nothing. (What 0.2.2 knows; never add to it.)
  static const _knownToOld = {
    'exportPdf', 'addTask', 'moveToFolder', 'saveNoteFile', 'sortIntoFolder', 'convertHandwriting', 'prepareInk', 'indexInk', 'appendToNote', 'addTag', 'starNote', 'translateToBox',
    'summarizeToBox', 'outlineToBox', 'createNoteFromTemplate', 'meetingNote', 'setReminder', 'exportImages', 'addCitation', 'askAboutNote', 'titleNote', 'makeFlashcards', 'reviewCardsTask',
    'backupLibrary', 'mirrorMarkdown', 'extensionAction',
  };

  final SettingsRepository settings;

  AutomationRules(this.settings);

  /// One change at a time on a library: the service, the sync and a restore work on the same rows. (Nothing is kept once the last one is
  /// done: a future that outlives the zone it was made in is never heard from.)
  static final _busy = Expando<Future<void>>();

  Future<T> _inTurn<T>(Future<T> Function() run) {
    final before = _busy[settings];
    final done = before == null ? run() : before.then((_) => run());
    final tail = done.then<void>((_) {}, onError: (_) {});
    _busy[settings] = tail;
    tail.whenComplete(() {
      if (identical(_busy[settings], tail)) _busy[settings] = null;
    });
    return done;
  }

  /// The rules there are, by id, each as the JSON it is kept as. In the order they were made (their ids are times).
  Future<Map<String, String>> all() async {
    final rows = await settings.withPrefix(prefix);
    return {for (final key in rows.keys.toList()..sort()) if (rows[key]!.isNotEmpty) key.substring(prefix.length): rows[key]!};
  }

  Future<void> put(String id, Map<String, Object?> rule) => _inTurn(() => settings.set('$prefix$id', canonical(rule)));

  Future<void> delete(String id) => _inTurn(() => settings.set('$prefix$id', ''));

  /// Brings the list up to the rules, for the devices that read only that. Nothing is written before there is a rule of its own.
  Future<void> publish() => _inTurn(() async => _write(_listFor(await _rows())));

  /// Reads the list that is stored into the rules (rules of a version that kept only the list, or written by one since), then
  /// [publish]es. Doing it again changes nothing.
  Future<void> takeStored() => _inTurn(() async {
        final rows = await _rows();
        final stored = rows[listKey];
        if (stored != null) await _take(rows, stored.value, stored.hlc);
      });

  /// A list another device sent, with the version it has there.
  Future<void> take(String list, int at, {int? hlc}) => _inTurn(() async => _take(await _rows(), list, hlc ?? Hlc.fromMs(at), incoming: true));

  /// Whether [take] of this list would change anything here.
  Future<bool> brings(String list, int hlc) async {
    final rows = await _rows();
    final changes = _changes(rows, list, hlc);
    return changes.isNotEmpty || _listFor({...rows, ...changes}, incoming: (value: list, hlc: hlc)) != null;
  }

  /// The rules of the list a backup of an older version holds: those that are not here come (back), for good. A list this version wrote
  /// is left to the rules that are in the backup themselves.
  Future<void> restore(String list) => _inTurn(() async {
        final entries = _parse(list);
        if (entries.values.every((e) => e.mirror.isEmpty)) {
          final rows = await _rows();
          for (final MapEntry(:key, value: e) in entries.entries) {
            if ((rows['$prefix$key']?.value ?? '').isEmpty) await settings.set('$prefix$key', e.rule);
          }
        }
        await _write(_listFor(await _rows()));
      });

  // ---- inside

  Future<Map<String, _Row>> _rows() async => {
        for (final e in {listKey: ?await settings.versioned(listKey), ...await settings.under(prefix)}.entries) e.key: (value: e.value.value, hlc: e.value.hlc),
      };

  Future<void> _take(Map<String, _Row> rows, String list, int hlc, {bool incoming = false}) async {
    final changes = _changes(rows, list, hlc);
    await _write(changes);
    await _write(_listFor({...rows, ...changes}, incoming: incoming ? (value: list, hlc: hlc) : null));
  }

  Future<void> _write(Map<String, _Row>? rows) async {
    for (final MapEntry(:key, :value) in (rows ?? const <String, _Row>{}).entries) {
      await settings.setFromSync(key, value.value, Hlc.ms(value.hlc), hlc: value.hlc);
    }
  }

  /// What [list], of version [hlc], changes in the rules.
  Map<String, _Row> _changes(Map<String, _Row> rows, String list, int hlc) {
    final entries = _parse(list);
    final seen = <String, String>{for (final e in entries.values) ...e.mirror};
    final out = <String, _Row>{};
    for (final MapEntry(key: id, value: e) in entries.entries) {
      final row = rows['$prefix$id'];
      if (row != null) {
        if (row.value == e.rule || e.was == _hash(e.rule) || hlc <= row.hlc) continue;
        if (seen.isEmpty && row.value.isNotEmpty) {
          final copy = '$prefix$id~${_hash(row.value)}';
          if (!rows.containsKey(copy)) out[copy] = (value: canonical({...jsonDecode(row.value) as Map, 'id': '$id~${_hash(row.value)}', 'enabled': false}), hlc: hlc);
        }
      }
      // (a rule first heard of as an untouched copy is as old as can be: what a device of this version says of it, also that it is
      // deleted, counts before the list does)
      out['$prefix$id'] = (value: e.rule, hlc: row == null && e.was == _hash(e.rule) ? 1 : hlc);
    }
    for (final MapEntry(key: id, value: was) in seen.entries) {
      final row = rows['$prefix$id'];
      if (entries.containsKey(id) || row == null || row.value.isEmpty || hlc <= row.hlc) continue;
      if (_hash(row.value) == was && _knownToOld.contains((jsonDecode(row.value) as Map)['action'])) out['$prefix$id'] = (value: '', hlc: hlc);
    }
    return out;
  }

  /// The list to store when the stored one (or [incoming], which the sender still holds) is not the rules; null when nothing is to be done.
  Map<String, _Row>? _listFor(Map<String, _Row> rows, {_Row? incoming}) {
    final keys = [for (final k in rows.keys) if (k.startsWith(prefix)) k]..sort();
    if (keys.isEmpty) return null;
    final live = {
      for (final k in keys)
        if (rows[k]!.value.isNotEmpty) k.substring(prefix.length): rows[k]!.value,
    };
    final mirror = jsonEncode({for (final e in live.entries) e.key: _hash(e.value)});
    final text = jsonEncode([
      for (final e in live.entries)
        () {
          final rule = (jsonDecode(e.value) as Map).cast<String, Object?>();
          return {...rule, 'params': {...rule['params'] as Map, '_was': _hash(e.value), '_mirror': mirror}};
        }(),
    ]);
    final stored = rows[listKey];
    final stale = incoming != null && incoming.value != text && (stored == null || incoming.hlc >= stored.hlc);
    if (stored?.value == text && !stale) return null;
    // (later than what it replaces, here and where it came from; not later than the rules need, so that a list from a device that has
    // not been heard from yet still counts as the later one)
    var version = 0;
    for (final v in [for (final k in keys) rows[k]!.hlc, if (stored != null) stored.hlc + 1, if (incoming != null) incoming.hlc + 1]) {
      if (v > version) version = v;
    }
    return {listKey: (value: text, hlc: version)};
  }

  /// The rules of a list, by id, with what the two entries of each say. A list that cannot be read has none.
  static Map<String, ({String rule, String? was, Map<String, String> mirror})> _parse(String list) {
    final out = <String, ({String rule, String? was, Map<String, String> mirror})>{};
    try {
      for (final j in jsonDecode(list) as List) {
        if (j is! Map || j['id'] is! String || j['event'] is! String || j['action'] is! String) continue;
        final params = j['params'] is Map ? j['params'] as Map : const {};
        var mirror = <String, String>{};
        try {
          if (params['_mirror'] case final String text) mirror = (jsonDecode(text) as Map).cast<String, String>();
        } catch (_) {}
        final was = params['_was'];
        out[j['id'] as String] = (rule: canonical(j.cast<String, Object?>()), was: was is String ? was : null, mirror: mirror);
      }
    } catch (_) {
      return {};
    }
    return out;
  }

  /// A rule as it is kept: the same text for the same rule on every device (sorted keys, nothing of a run, nothing of the list).
  static String canonical(Map<Object?, Object?> rule) {
    Object? sorted(Object? v) => switch (v) {
          Map() => {for (final k in [for (final k in v.keys) '$k']..sort()) if (k != '_was' && k != '_mirror') k: sorted(v[k])},
          List() => [for (final x in v) sorted(x)],
          _ => v,
        };
    final then = rule['then'];
    return jsonEncode(sorted({
      for (final e in rule.entries)
        if (e.key != 'lastRun' && e.key != 'lastResult' && e.key != 'then') e.key: e.value,
      if (then is List && then.isNotEmpty) 'then': then,
      'folderId': rule['folderId'],
      'contains': rule['contains'],
      'params': rule['params'] ?? const <String, Object?>{},
      'enabled': rule['enabled'] != false,
    }));
  }

  static String _hash(String rule) => sha256.convert(utf8.encode(rule)).toString().substring(0, 12);
}
