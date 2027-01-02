import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../data/settings_repository.dart';
import '../devicesync/sync_library.dart' show SyncSettingValue;
import '../review/course.dart';
import '../review/deck_share.dart';
import '../review/grades.dart';
import '../review/timetable.dart';

/// What a shared folder carries besides its notes when the folder is a course: the course itself as the others should see it, its weekly
/// timetable, and the flashcard decks published with it (see [DeckShare]). It all travels as a few settings in the share's manifest, so
/// the share's people and roles apply to it as they do to the notes, and nothing outside this list can come in through a share.
///
/// Private stays private: the course is told without the grades, the target grade and the exam plans of its owner; a deck is told as
/// cards only, never with anyone's schedule or answers.
class SharedExtras {
  /// The course as told to others: `courseshare:<folder>`.
  static const courseKey = 'courseshare:';

  final Database db;
  final SettingsRepository settings;

  /// The folder the share is about.
  final String root;

  /// Whether this device gives the share (it tells the course and the decks); a person who received it only follows.
  final bool gives;

  /// How the person who gives it is called (said in the decks, so that receivers know whose they are).
  final String ownerName;

  /// Who gave a received share (the name the service knows).
  final String fromName;

  SharedExtras({required this.db, required this.settings, required this.root, required this.gives, this.ownerName = '', this.fromName = ''});

  /// [course] without what only its owner should have: grades and points, the target, the exam plans.
  static Map<String, Object?> sanitized(Course course) {
    final json = course.toJson();
    json['parts'] = [
      for (final p in course.parts) Assessment(id: p.id, name: p.name, kind: p.kind, weight: p.weight, due: p.due, counts: p.counts).toJson(),
    ];
    json
      ..remove('target')
      ..remove('plans');
    return json;
  }

  /// What the person already has of the course, with what the owner told put over what is about the course itself (term, teacher, room,
  /// credits, how its lectures are named, its graded parts - without any grade). Their own grades, target, plans and scale stay.
  static Course mergeShared(Course? mine, Course told) {
    if (mine == null || mine.removed) return told;
    final byId = {for (final p in mine.parts) p.id: p};
    final told2 = {for (final p in told.parts) p.id: p};
    final parts = [
      for (final p in told.parts)
        if (byId[p.id] case final own?)
          Assessment(id: p.id, name: p.name, kind: p.kind, weight: p.weight, due: p.due, counts: p.counts, grade: own.grade, points: own.points, maxPoints: own.maxPoints)
        else
          p,
      for (final p in mine.parts)
        if (!told2.containsKey(p.id)) p,
    ];
    return mine.copyWith(term: told.term, credits: told.credits, teacher: told.teacher, room: told.room, eventPattern: told.eventPattern, parts: parts);
  }

  String get _courseSetting => '${CourseRepository.keyPrefix}$root';
  String get _timetableSetting => '${TimetableRepository.keyPrefix}$root';

  /// What this device puts in the manifest of the share: settings only of the course of the folder.
  Future<List<SyncSettingValue>> outgoing() async {
    final out = <SyncSettingValue>[];
    final all = {
      _courseSetting: ?await settings.versioned(_courseSetting),
      _timetableSetting: ?await settings.versioned(_timetableSetting),
      ...await settings.under(DeckBundle.keyPrefix),
    };
    SyncSettingValue of(String key, String from, String value) {
      final v = all[from]!;
      return SyncSettingValue(key, value, v.changedAt, hlc: v.hlc);
    }

    final timetable = all[_timetableSetting];
    if (timetable != null && Timetable.fromJson(_json(timetable.value))?.removed == false) out.add(of(_timetableSetting, _timetableSetting, _withoutReminder(timetable.value)));
    if (!gives) return out;
    final course = all[_courseSetting];
    if (course != null) {
      final c = Course.fromJson(_json(course.value));
      if (c != null && !c.removed && c.folderId == root) out.add(of('$courseKey$root', _courseSetting, jsonEncode(sanitized(c))));
    }
    final share = DeckShare(db, settings);
    for (final b in await share.refreshPublished(root, owner: ownerName)) {
      final v = await settings.versioned(b.key);
      if (v != null) out.add(SyncSettingValue(b.key, v.value, v.changedAt, hlc: v.hlc));
    }
    return out;
  }

  /// A timetable line without a reminder: the reminder is the person's own (see [TimetableRepository.alarmPrefix]), an older line may
  /// still hold one.
  static String _withoutReminder(String value) {
    final j = _json(value);
    if (j is! Map || !(j.containsKey('remind') || j.containsKey(SettingsRepository.clocks))) return value;
    // (nor when each part of it was edited: that is for the person's own devices)
    return jsonEncode(Map<String, Object?>.of(j.cast<String, Object?>())
      ..remove('remind')
      ..remove(SettingsRepository.clocks));
  }

  static Object? _json(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  /// Whether a setting that came from a participant is one this share carries. What it says is checked again when it is taken
  /// ([take]).
  bool accepts(String key) {
    if (key == _timetableSetting) return true;
    if (gives) return false; // (the person who gives it is the source of the course and the decks)
    return key == '$courseKey$root' || key.startsWith(DeckBundle.keyPrefix);
  }

  /// Takes a setting of the share in. False when it is not what it says it is (it is left out).
  Future<bool> take(SyncSettingValue s) async {
    if (!accepts(s.key)) return false;
    if (s.key == _timetableSetting) {
      final t = Timetable.fromJson(_json(s.value));
      if (t == null || t.folderId != root || s.value.length > 100000) return false;
      await settings.setFromSync(s.key, _withoutReminder(s.value), s.at, hlc: s.hlc);
      return true;
    }
    if (s.key == '$courseKey$root') {
      final told = Course.fromJson(_json(s.value));
      if (told == null || told.folderId != root || told.removed || s.value.length > 100000) return false;
      await settings.setFromSync(s.key, s.value, s.at, hlc: s.hlc);
      final mine = Course.fromJson(_json(await settings.get(_courseSetting) ?? ''));
      // (a folder that is no course for the person yet becomes one; one that is keeps its grades)
      final merged = mergeShared(mine, told);
      final text = jsonEncode(merged.toJson());
      if (mine == null || jsonEncode(mine.toJson()) != text) {
        await settings.set(_courseSetting, text);
        settings.announceChanged(_courseSetting);
      }
      return true;
    }
    final b = DeckBundle.decode(s.value);
    if (b == null || b.folder != root || s.key != b.key) return false;
    // (a deck of this person's own is never replaced by what comes in)
    if ((await settings.get('${DeckShare.publishPrefix}${b.id}'))?.isNotEmpty ?? false) return false;
    await settings.setFromSync(s.key, s.value, s.at, hlc: s.hlc);
    await DeckShare(db, settings).import(b, owner: fromName, course: root);
    return true;
  }
}
