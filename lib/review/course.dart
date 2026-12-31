import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../data/settings_repository.dart';
import 'grades.dart';

/// A course: a folder of notes that is marked as one, with what a student keeps about it besides the notes - the term, the credits, who
/// teaches it and where, how it is graded and its graded parts, the exam plans for it, and how its lectures are named in an imported
/// timetable.
///
/// A course is the folder: the notes stay where they are. It is kept in the settings as `course:<folder id>` (synced to the other
/// devices like the study plans); a course that is no longer one stays there as `removed`, so that the others hear of it too.
class Course {
  final String folderId;
  final String term;
  final double credits;
  final String teacher, room;
  final GradeScale scale;

  /// The grade the student aims at (on [scale]); null: passing.
  final double? target;
  final List<Assessment> parts;

  /// The ids of the study plans (exams) of the course.
  final List<String> plans;

  /// How the course's events are named in the calendar (`Linear Algebra*`: `*` stands for anything); empty: none are matched.
  final String eventPattern;

  final bool removed;

  /// The ids of the parts that were handed in (see [CourseRepository.markHandedIn]): kept beside the course, not in it.
  final Set<String> handedIn;

  const Course({
    required this.folderId,
    this.term = '',
    this.credits = 0,
    this.teacher = '',
    this.room = '',
    this.scale = GradeScale.percent,
    this.target,
    this.parts = const [],
    this.plans = const [],
    this.eventPattern = '',
    this.removed = false,
    this.handedIn = const {},
  });

  CourseGrades get grades => CourseGrades(scale, parts);

  /// The grade aimed at, or the pass mark.
  double get goal => target ?? scale.pass;

  /// Whether an event called [title] is one of this course's (its pattern, letters in any case, `*` for anything).
  bool isEvent(String title) {
    final p = eventPattern.trim();
    if (p.isEmpty) return false;
    final re = RegExp('^${p.split('*').map(RegExp.escape).join('.*')}\$', caseSensitive: false);
    return re.hasMatch(title.trim());
  }

  /// The parts not graded yet that are still to come (or have no day), the soonest first.
  List<Assessment> upcoming(DateTime now) {
    final day = DateTime(now.year, now.month, now.day);
    return [
      for (final p in parts)
        if (p.gradeOn(scale) == null && !handedIn.contains(p.id) && (p.due == null || !p.due!.isBefore(day))) p,
    ]..sort((a, b) => (a.due ?? DateTime(9999)).compareTo(b.due ?? DateTime(9999)));
  }

  Map<String, Object?> toJson() => removed
      ? {'folder': folderId, 'removed': true}
      : {
          'folder': folderId,
          if (term.isNotEmpty) 'term': term,
          if (credits > 0) 'credits': credits,
          if (teacher.isNotEmpty) 'teacher': teacher,
          if (room.isNotEmpty) 'room': room,
          'scale': scale.name,
          'target': ?target,
          'parts': [for (final p in parts) p.toJson()],
          if (plans.isNotEmpty) 'plans': plans,
          if (eventPattern.isNotEmpty) 'events': eventPattern,
        };

  static Course? fromJson(Object? j) {
    if (j is! Map || j['folder'] is! String) return null;
    String text(Object? v) => v is String ? v : '';
    return Course(
      folderId: j['folder'] as String,
      term: text(j['term']),
      credits: j['credits'] is num ? (j['credits'] as num).toDouble() : 0,
      teacher: text(j['teacher']),
      room: text(j['room']),
      scale: GradeScale.byName(j['scale'] as String?),
      target: j['target'] is num ? (j['target'] as num).toDouble() : null,
      parts: [for (final p in (j['parts'] as List?) ?? const []) ?Assessment.fromJson(p)],
      plans: [for (final p in (j['plans'] as List?) ?? const []) if (p is String) p],
      eventPattern: text(j['events']),
      removed: j['removed'] == true,
    );
  }

  Course copyWith({
    String? term,
    double? credits,
    String? teacher,
    String? room,
    GradeScale? scale,
    double? Function()? target,
    List<Assessment>? parts,
    List<String>? plans,
    String? eventPattern,
    Set<String>? handedIn,
  }) =>
      Course(
        folderId: folderId,
        term: term ?? this.term,
        credits: credits ?? this.credits,
        teacher: teacher ?? this.teacher,
        room: room ?? this.room,
        scale: scale ?? this.scale,
        target: target == null ? this.target : target(),
        parts: parts ?? this.parts,
        plans: plans ?? this.plans,
        eventPattern: eventPattern ?? this.eventPattern,
        handedIn: handedIn ?? this.handedIn,
      );
}

/// Which graded part a study plan of a course is for, and the day that part was last known to be due (what a plan was made for, or
/// what the person kept it at): when the part's day is another one since, the plan is offered to move.
class PlanLink {
  final String part;
  final DateTime day;

  const PlanLink(this.part, this.day);
}

/// The courses, kept in the settings (see [Course]).
///
/// That a study plan is a course's is in [Course.plans]. Which part it is for is kept beside the course, as `planpart:<plan id>`: a
/// version of the app that does not know this drops what it does not know inside a course when it saves it, but leaves this alone.
class CourseRepository extends ChangeNotifier {
  static const keyPrefix = 'course:';
  static const linkPrefix = 'planpart:';

  /// That a part was handed in is kept beside the course too, as `handin:<folder id>:<part id>`, for the same reason.
  static const handInPrefix = 'handin:';

  final SettingsRepository settings;
  StreamSubscription<String>? _sync;

  CourseRepository(this.settings) {
    _sync = settings.changedBySync.listen((key) {
      if (key.startsWith(keyPrefix) || key.startsWith(linkPrefix) || key.startsWith(handInPrefix)) unawaited(load());
    });
  }

  Map<String, Course> _courses = const {};

  /// The courses (not the removed ones), by folder.
  Map<String, Course> get courses => _courses;

  Course? of(String? folderId) => folderId == null ? null : _courses[folderId];

  Map<String, PlanLink> _links = const {};

  Map<String, Set<String>> _handedIn = const {};

  /// Keeps that the part [partId] of the course of [folderId] was handed in ([handedIn] false: that it was not after all).
  Future<void> markHandedIn(String folderId, String partId, {bool handedIn = true}) async {
    await settings.set('$handInPrefix$folderId:$partId', jsonEncode({if (handedIn) 'at': DateTime.now().toIso8601String()}));
    final parts = {...?_handedIn[folderId]};
    handedIn ? parts.add(partId) : parts.remove(partId);
    _handedIn = {..._handedIn, folderId: parts};
    if (_courses[folderId] case final c?) _courses = {..._courses, folderId: c.copyWith(handedIn: parts)};
    notifyListeners();
  }

  /// The graded part each linked plan is for, by plan id. A plan that was deleted may still be here: ask only of plans there are.
  Map<String, PlanLink> get links => _links;

  /// Links the plan [planId] to the course of [folderId] and to its graded part [partId], due on [day].
  Future<void> linkPlan(String folderId, String partId, String planId, DateTime day) async {
    final course = of(folderId);
    if (course == null) return;
    await _keepLink(planId, PlanLink(partId, day));
    if (course.plans.contains(planId)) {
      notifyListeners();
    } else {
      await save(course.copyWith(plans: [...course.plans, planId]));
    }
  }

  /// The plan [planId] has been seen with its part due on [day]: the person is not asked about that day again.
  Future<void> seenDay(String planId, DateTime day) async {
    final link = _links[planId];
    if (link == null) return;
    await _keepLink(planId, PlanLink(link.part, day));
    notifyListeners();
  }

  Future<void> _keepLink(String planId, PlanLink link) async {
    final day = DateTime(link.day.year, link.day.month, link.day.day);
    await settings.set('$linkPrefix$planId', jsonEncode({'part': link.part, 'day': day.toIso8601String()}));
    _links = {..._links, planId: PlanLink(link.part, day)};
  }

  Future<void> load() async {
    final all = {...await settings.under(keyPrefix), ...await settings.under(linkPrefix), ...await settings.under(handInPrefix)};
    final handed = <String, Set<String>>{};
    final out = <String, Course>{};
    final links = <String, PlanLink>{};
    for (final e in all.entries) {
      try {
        final j = jsonDecode(e.value.value);
        if (e.key.startsWith(handInPrefix)) {
          final rest = e.key.substring(handInPrefix.length), at = rest.lastIndexOf(':');
          if (at > 0 && j is Map && j['at'] is String) (handed[rest.substring(0, at)] ??= {}).add(rest.substring(at + 1));
          continue;
        }
        if (e.key.startsWith(linkPrefix)) {
          final day = j is Map && j['day'] is String ? DateTime.tryParse(j['day'] as String) : null;
          if (day != null && j['part'] is String) links[e.key.substring(linkPrefix.length)] = PlanLink(j['part'] as String, day);
          continue;
        }
        final c = Course.fromJson(j);
        if (c != null && !c.removed) out[c.folderId] = c;
      } on FormatException {
        // (a broken line is left out)
      }
    }
    _courses = {for (final e in out.entries) e.key: e.value.copyWith(handedIn: handed[e.key] ?? const {})};
    _handedIn = handed;
    _links = links;
    notifyListeners();
  }

  Future<void> save(Course c) async {
    await settings.set('$keyPrefix${c.folderId}', jsonEncode(c.toJson()));
    _courses = {..._courses, c.folderId: c.copyWith(handedIn: _handedIn[c.folderId] ?? const {})};
    notifyListeners();
  }

  /// The folder is no longer a course (its notes stay).
  Future<void> remove(String folderId) async {
    await settings.set('$keyPrefix$folderId', jsonEncode(Course(folderId: folderId, removed: true).toJson()));
    _courses = {..._courses}..remove(folderId);
    notifyListeners();
  }

  @override
  void dispose() {
    _sync?.cancel();
    super.dispose();
  }
}
