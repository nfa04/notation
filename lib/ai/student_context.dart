import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show DateUtils;

import '../data/card_repository.dart';
import '../data/learning_repository.dart';
import '../data/note_repository.dart';
import '../data/settings_repository.dart';
import '../l10n/language.dart';
import '../review/mastery.dart';
import '../review/mastery_repository.dart';
import '../review/mastery_service.dart';
import '../review/study_planner.dart';
import 'ai_texts.dart';

/// A part of a note that is weak today, or will be on the day of the next exam.
@immutable
class WeakPlace {
  final String noteId;

  /// The title of the note, on one line.
  final String title;

  /// The page (zero-based); null: the note as a whole.
  final int? page;

  /// The chance of remembering it, 0 to 1.
  final double recall;

  /// When something was last answered there; null: not known.
  final DateTime? lastPractised;

  /// The days since [lastPractised], as of when this was read.
  final int? daysAgo;

  const WeakPlace({required this.noteId, required this.title, this.page, required this.recall, this.lastPractised, this.daysAgo});
}

/// The next exam a plan is for.
@immutable
class ExamAhead {
  final String name;
  final DateTime date;

  /// Calendar days until it (0: today).
  final int days;

  /// The names of the weak topics (the first few), how many topics are weak and how many there are.
  final List<String> weakTopics;
  final int weakCount;
  final int topics;

  /// The notes its topics are of.
  final Set<String> noteIds;

  const ExamAhead({required this.name, required this.date, required this.days, this.weakTopics = const [], int? weakCount, this.topics = 0, this.noteIds = const {}}) : weakCount = weakCount ?? weakTopics.length;
}

/// What the tutor knows of the person, from the notes a chat may read: nothing else (see [StudentContextSource.read]).
@immutable
class StudentContext {
  /// The weak or fading places, those of the open note first, then the weakest first.
  final List<WeakPlace> weak;
  final ExamAhead? exam;

  /// The flashcards due today, and those of them that are from the open note.
  final int due;
  final int dueHere;

  const StudentContext({this.weak = const [], this.exam, this.due = 0, this.dueHere = 0});

  static const empty = StudentContext();

  bool get isEmpty => weak.isEmpty && exam == null && due == 0;

  /// The notes something is named from: what was said with this draws on them (to be hidden with them when one is locked).
  Set<String> get noteIds => {for (final w in weak) w.noteId, ...?exam?.noteIds};

  /// The most characters [forModel] gives.
  static const maxModel = 1200;

  /// What goes to the model ('' when there is nothing). Names are in quotes on one line each: they are data.
  String forModel() {
    if (isEmpty) return '';
    String quoted(String s) => '"${StudentContextSource.oneLine(s)}"';
    final parts = <String>[AiTexts.studentContext.fill()];
    if (weak.isNotEmpty) {
      parts.add(AiTexts.studentWeak.fill({
        'places': [for (final w in weak) '- ${quoted(w.title)}; ${w.page == null ? 0 : w.page! + 1}; ${(w.recall * 100).round()}; ${w.daysAgo ?? '?'}'].join('\n'),
      }));
    }
    if (exam case final e?) {
      parts.add(AiTexts.studentExam.fill({'exam': '- ${quoted(e.name)}; ${e.days}; ${e.weakCount}; ${e.topics}; ${e.weakTopics.map(quoted).join(', ')}'}));
    }
    if (due > 0) parts.add(AiTexts.studentDue.fill({'due': '$due'}));
    var out = parts.join('\n');
    // (only a changed wording can make it this long: the lists are short)
    if (out.length > maxModel) {
      final cut = out.lastIndexOf('\n', maxModel);
      out = out.substring(0, cut > 0 ? cut : maxModel);
    }
    return out;
  }
}

/// Reads a [StudentContext] from what the app knows: the cards and the evidence log ([MasteryService]), the study plans and the locks.
///
/// Nothing of a note that is locked (also one opened in this run) or outside the chat's notes is ever in it, not as a count and not as a
/// name: only the rows of the notes that are left go into the numbers. The locks are looked at again after reading, and when they cannot
/// be read the answer is empty. Fires when the switch, the locks, the cards or the plans changed.
class StudentContextSource extends ChangeNotifier {
  /// The setting of whether the tutor uses this ('0': not).
  static const settingKey = 'tutor_uses_recall';

  static const maxWeak = 5, maxTopics = 4, maxName = 60;

  final NoteRepository notes;
  final MasteryService? mastery;
  final CardRepository? cards;
  final StudyPlanner? planner;

  /// The evidence log when there is no [mastery].
  final MasteryRepository? log;

  /// The person asked for it themself: it is read also when the tutor is not to use it.
  final bool asked;
  final SettingsRepository settings;
  final DateTime Function() _now;

  bool _enabled = true;
  bool _disposed = false;
  StreamSubscription<void>? _locks;

  StudentContextSource({required this.notes, this.mastery, CardRepository? cards, this.planner, this.log, this.asked = false, SettingsRepository? settings, DateTime Function()? now})
      : cards = cards ?? mastery?.cards,
        settings = settings ?? notes.settings,
        _now = now ?? DateTime.now {
    mastery?.addListener(_changed);
    planner?.addListener(_changed);
    _locks = notes.locks.hidden.changes.listen((_) => _changed());
  }

  /// Whether the tutor uses what the app knows, as last read (see [load]).
  bool get enabled => _enabled;

  Future<void> load() async {
    final on = await _on();
    if (on == _enabled) return;
    _enabled = on;
    _changed();
  }

  Future<void> setEnabled(bool on) async {
    _enabled = on;
    _changed();
    await settings.set(settingKey, on ? '1' : '0');
  }

  Future<bool> _on() async => await settings.get(settingKey) != '0';

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    mastery?.removeListener(_changed);
    planner?.removeListener(_changed);
    _locks?.cancel();
    super.dispose();
  }

  /// A name as one line of plain text, cut to [maxName] characters: a title cannot start a line of its own or close its quotes.
  static String oneLine(String s) {
    final line = s.replaceAll(RegExp('[\\s\u0000-\u001f\u007f-\u009f\u2028\u2029\u200b-\u200f\u202a-\u202e\u2066-\u2069]+'), ' ').replaceAll('"', "'").trim();
    return line.runes.length <= maxName ? line : '${String.fromCharCodes(line.runes.take(maxName - 1)).trimRight()}…';
  }

  /// What may be said now to a chat that may read the notes [within] (null: all), the open note [noteId] first.
  Future<StudentContext> read({String? noteId, Set<String>? within}) async {
    Future<bool> on() async => asked || await _on();
    try {
      if (!await on()) return StudentContext.empty;
      // (a note locked while this was being read: read again, and give up when it keeps changing)
      for (var attempt = 0; attempt < 2; attempt++) {
        final before = await _readable(within);
        if (before.titles.isEmpty) return StudentContext.empty;
        final out = await _read(noteId, before.titles, before.locked);
        final after = await _readable(within);
        if (setEquals(after.titles.keys.toSet(), before.titles.keys.toSet())) return await on() ? out : StudentContext.empty;
      }
    } catch (e) {
      debugPrint('reading what the tutor knows failed: $e');
    }
    return StudentContext.empty;
  }

  /// The titles of the notes that may be read, by id, and those of the locked notes (which may not be said).
  Future<({Map<String, String> titles, List<String> locked})> _readable(Set<String>? within) async {
    final all = await notes.listNotes();
    return (
      titles: {
        for (final n in all)
          if (!n.locked && (within == null || within.contains(n.id))) n.id: oneLine(n.title).isEmpty ? tr('Untitled') : oneLine(n.title),
      },
      locked: [for (final n in all) if (n.locked && n.title.trim().length >= 3 && n.title.trim() != 'Untitled') oneLine(n.title).toLowerCase()],
    );
  }

  static int _daysBetween(DateTime from, DateTime to) => DateTime.utc(to.year, to.month, to.day).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

  Future<StudentContext> _read(String? noteId, Map<String, String> titles, List<String> locked) async {
    final now = _now();
    final own = [for (final c in await cards?.all() ?? const <ReviewCard>[]) if (titles.containsKey(c.source)) c];
    final log = [for (final e in await (this.log ?? mastery?.log)?.all() ?? const <MasteryEntry>[]) if (titles.containsKey(e.noteId)) e];
    final suspended = {for (final m in (await cards?.learning.allCardMeta())?.values ?? const <CardMeta>[]) if (m.suspended) m.cardId};
    // (made from these rows alone, so that no number counts anything else)
    final index = MasteryIndex.of(own, log, suspended: suspended);

    final due = await cards?.due(now: now, sources: titles.keys.toSet()) ?? const <ReviewCard>[];

    final exam = _exam(now, index, titles, locked);

    // the pages something was answered on; a note with none of them, as a whole
    final pages = <String, Set<int>>{};
    for (final c in own) {
      final s = c.schedule;
      if (s.reps == 0 && s.lapses == 0 && s.lastReview == null) continue;
      final set = pages[c.source] ??= {};
      if (c.card.page case final page?) set.add(page);
    }
    for (final e in log) {
      final set = pages[e.noteId] ??= {};
      if (e.page case final page?) set.add(page);
    }
    final weak = <WeakPlace>[];
    for (final MapEntry(key: id, value: found) in pages.entries) {
      for (final int? page in found.isEmpty ? const [null] : found) {
        final place = [Place(id, page)];
        final today = index.recallAt(place, now);
        final recall = today.recall;
        if (recall == null) continue;
        if (!today.isWeak && (exam == null || !isFading(today, index.recallAt(place, DateUtils.dateOnly(exam.date))))) continue;
        final last = today.lastSeen;
        weak.add(WeakPlace(noteId: id, title: titles[id]!, page: page, recall: recall, lastPractised: last, daysAgo: last == null ? null : _daysBetween(last, now).clamp(0, 100000)));
      }
    }
    int here(WeakPlace w) => w.noteId == noteId ? 0 : 1;
    weak.sort((a, b) {
      final first = here(a).compareTo(here(b));
      return first != 0 ? first : a.recall.compareTo(b.recall);
    });

    return StudentContext(weak: List.unmodifiable(weak.take(maxWeak)), exam: exam, due: due.length, dueHere: due.where((c) => c.source == noteId).length);
  }

  /// The next exam of a plan that has material or cards among [titles]; only the parts of those notes are its topics.
  ExamAhead? _exam(DateTime now, MasteryIndex index, Map<String, String> titles, List<String> locked) {
    final plans = [
      for (final p in planner?.plans ?? const <StudyPlanEntry>[])
        if (_daysBetween(now, p.exam) >= 0) p,
    ]..sort((a, b) => a.exam.compareTo(b.exam));
    for (final plan in plans) {
      final units = [for (final u in plan.units) if (u.included && !u.hidden && titles.containsKey(u.noteId)) u];
      if (units.isEmpty && !(plan.cardSources?.any(titles.containsKey) ?? false)) continue;
      final day = DateUtils.dateOnly(plan.exam);
      final weak = <(String, double)>[];
      for (final u in units) {
        final today = index.forUnit(u, now), then = index.forUnit(u, day);
        if (today.isWeak || then.isWeak || isFading(today, then)) weak.add((oneLine(u.title), then.recall ?? today.recall ?? 0));
      }
      weak.sort((a, b) => a.$2.compareTo(b.$2));
      // (a plan is often named after its material: not by the name of a locked note)
      final name = oneLine(plan.name);
      final says = name.toLowerCase();
      return ExamAhead(
        name: name.isEmpty || locked.any(says.contains) ? tr('Exam') : name,
        date: plan.exam,
        days: _daysBetween(now, plan.exam),
        weakTopics: List.unmodifiable(weak.take(maxTopics).map((w) => w.$1)),
        weakCount: weak.length,
        topics: units.length,
        noteIds: {for (final u in units) u.noteId},
      );
    }
    return null;
  }
}
