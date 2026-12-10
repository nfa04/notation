/// What the person changes about the parts of a study plan. Pure: a change is an [UnitEdit] applied to a plan ([applyEdit]), which moves
/// the progress, the booked sessions and the summaries with it and keeps the change in the plan's log ([StudyPlanEntry.edits]). The log is
/// what lets a sync put the changes of one device onto the version of the plan that another one approved ([replayEdits]).
library;

import 'dart:math' as math;

import 'study_generate.dart';
import 'study_material.dart';
import 'study_planner.dart';
import 'study_schedule.dart';

/// How a part's id begins that was written by hand (it has no note).
const manualUnitPrefix = 'manual#';

/// At most this many changes are kept in a plan's log.
const _keptEdits = 300;

enum UnitEditKind { add, set, order, split, merge, done, remove }

/// One change to the parts of a plan.
class UnitEdit {
  /// Tells the change apart from every other (also from those of other devices).
  final String key;

  /// When it was made (milliseconds since the epoch): of two changes of the same thing the later one stays.
  final int at;
  final UnitEditKind kind;

  /// The part that is changed ('' for the order).
  final String unit;
  final Map<String, Object?> data;

  const UnitEdit(this.key, this.at, this.kind, this.unit, [this.data = const {}]);

  /// A part written by hand (or one that was added), put at the end.
  UnitEdit.add(String key, int at, StudyUnit u) : this(key, at, UnitEditKind.add, u.id, u.toJson());

  /// New title, minutes (at a medium pace), difficulty or whether it is studied; what is not given stays.
  UnitEdit.set(String key, int at, String unit, {String? title, int? minutes, Difficulty? difficulty, bool? included})
      : this(key, at, UnitEditKind.set, unit, {'title': ?title, 'min': ?minutes, 'diff': ?difficulty?.name, 'on': ?included});

  /// The parts in this order (those not named stay where they are, after the one before them).
  UnitEdit.order(String key, int at, List<String> ids) : this(key, at, UnitEditKind.order, '', {'ids': ids});

  /// [unit] in two: the first keeps its id, the second is [newId]. A part with pages is cut before [page], one without them at [share]
  /// (0..1) of its time.
  UnitEdit.split(String key, int at, String unit, String newId, {int? page, double? share})
      : this(key, at, UnitEditKind.split, unit, {'new': newId, 'page': ?page, 'share': ?share});

  /// [other] goes into [unit] (which keeps its id).
  UnitEdit.merge(String key, int at, String unit, String other) : this(key, at, UnitEditKind.merge, unit, {'other': other});

  /// Marked as done (all of it learnt and gone over), or as not begun again.
  UnitEdit.done(String key, int at, String unit, bool done) : this(key, at, UnitEditKind.done, unit, {'done': done});

  /// Takes a part away.
  UnitEdit.remove(String key, int at, String unit) : this(key, at, UnitEditKind.remove, unit);

  Map<String, Object?> toJson() => {'id': key, 'at': at, 'k': kind.name, if (unit.isNotEmpty) 'u': unit, if (data.isNotEmpty) 'd': data};

  static UnitEdit? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String || j['at'] is! num) return null;
    final kind = UnitEditKind.values.where((k) => k.name == j['k']).firstOrNull;
    if (kind == null) return null;
    return UnitEdit(j['id'] as String, (j['at'] as num).toInt(), kind, (j['u'] as String?) ?? '', {for (final e in ((j['d'] as Map?) ?? const {}).entries) '${e.key}': e.value});
  }

  /// The parts this change cuts or puts together.
  Set<String> get _shaped => switch (kind) {
        UnitEditKind.split => {unit},
        UnitEditKind.merge => {unit, '${data['other']}'},
        _ => const {},
      };
}

/// Whether [a] and [b] can be put together: of the same note (or both written by hand), and for pages, next to each other.
bool canMergeUnits(StudyUnit a, StudyUnit b) =>
    a.id != b.id && a.noteId == b.noteId && a.hasPages == b.hasPages && (!a.hasPages || (a.fromPage! <= b.toPage! + 1 && b.fromPage! <= a.toPage! + 1));

/// Whether [u] can be cut in two (a part with pages needs two of them).
bool canSplitUnit(StudyUnit u) => u.hasPages ? u.pageCount >= 2 : u.minutes >= 2;

/// [entry] with [edit] made. A change that cannot be made (its part is not there) leaves the plan as it is, and is not logged.
StudyPlanEntry applyEdit(StudyPlanEntry entry, UnitEdit edit) {
  final changed = _apply(entry, edit);
  if (changed == null) return entry;
  final log = [...changed.edits, edit];
  return changed.copyWith(edits: log.length > _keptEdits ? log.sublist(log.length - _keptEdits) : log);
}

StudyPlanEntry? _apply(StudyPlanEntry e, UnitEdit edit) {
  final units = e.units;
  final at = units.indexWhere((u) => u.id == edit.unit);
  final u = at < 0 ? null : units[at];
  List<StudyUnit> replaced(StudyUnit by) => [for (final x in units) x.id == by.id ? by : x];
  switch (edit.kind) {
    case UnitEditKind.add:
      final added = StudyUnit.fromJson(edit.data);
      return added == null || u != null ? null : e.copyWith(units: [...units, added]);
    case UnitEditKind.set:
      if (u == null) return null;
      final title = (edit.data['title'] as String?)?.trim(), minutes = (edit.data['min'] as num?)?.toInt();
      final renamed = title != null && title.isNotEmpty && title != u.title;
      final timed = minutes != null && math.max(1, minutes) != u.minutes;
      return e.copyWith(
          units: replaced(u.copyWith(
        title: renamed ? title : null,
        minutes: timed ? math.max(1, minutes) : null,
        difficulty: edit.data['diff'] == null ? null : Difficulty.byName(edit.data['diff']),
        included: edit.data['on'] as bool?,
        edited: u.edited || renamed || timed,
        plain: u.plain && !renamed && !timed,
        // (the text of a section of the written document is found by its heading, which a new title does not change)
        sections: renamed && !u.hasPages && u.noteId.isNotEmpty && u.sections.isEmpty ? [u.title] : null,
      )));
    case UnitEditKind.order:
      final ids = [for (final id in (edit.data['ids'] as List?) ?? const []) '$id'];
      final by = {for (final x in units) x.id: x};
      final out = [for (final id in ids) ?by.remove(id)];
      for (final (i, x) in units.indexed) {
        if (!by.containsKey(x.id)) continue;
        final before = i == 0 ? -1 : out.indexWhere((o) => o.id == units[i - 1].id);
        out.insert(before + 1, x);
      }
      return e.copyWith(units: out);
    case UnitEditKind.split:
      return u == null ? null : _split(e, at, u, edit);
    case UnitEditKind.merge:
      final other = units.where((x) => x.id == '${edit.data['other']}').firstOrNull;
      return u == null || other == null || !canMergeUnits(u, other) ? null : _merge(e, u, other);
    case UnitEditKind.done:
      if (u == null) return null;
      final progress = {...e.progress};
      if (edit.data['done'] == true) {
        progress[u.id] = (learned: 1.0, reviewed: 1.0);
      } else {
        progress.remove(u.id);
      }
      return e.copyWith(progress: progress);
    case UnitEditKind.remove:
      if (u == null) return null;
      return e.copyWith(units: [for (final x in units) if (x.id != u.id) x], progress: {...e.progress}..remove(u.id), material: {...e.material}..remove(u.id));
  }
}

StudyPlanEntry? _split(StudyPlanEntry e, int at, StudyUnit u, UnitEdit edit) {
  final newId = '${edit.data['new']}';
  if (e.unit(newId) != null) return null;
  final int? page = u.hasPages ? (edit.data['page'] as num?)?.toInt() : null;
  if (u.hasPages && (page == null || page <= u.fromPage! || page > u.toPage!)) return null;
  final share = u.hasPages ? (page! - u.fromPage!) / u.pageCount : (edit.data['share'] as num?)?.toDouble() ?? 0.5;
  if (!(share > 0 && share < 1)) return null;
  final m = math.max(1, (u.minutes * share).round());
  final sections = u.sections.isNotEmpty || u.hasPages || u.noteId.isEmpty ? u.sections : [u.title];
  StudyUnit part(String id, int n, int? from, int? to, int minutes) => StudyUnit(
        id: id,
        noteId: u.noteId,
        title: u.plain && from != null ? pagesTitle(from, to!) : '${u.title} ($n)',
        fromPage: from,
        toPage: to,
        minutes: minutes,
        difficulty: u.difficulty,
        included: u.included,
        plain: u.plain,
        edited: true,
        sections: sections,
      );
  final first = part(u.id, 1, u.fromPage, page == null ? null : page - 1, m);
  final second = part(newId, 2, page, u.toPage, math.max(1, u.minutes - m));
  final progress = {...e.progress};
  final p = progress.remove(u.id);
  if (p != null) {
    // (what was done of it is its beginning)
    double head(double v) => (v / share).clamp(0.0, 1.0);
    double tail(double v) => ((v - share) / (1 - share)).clamp(0.0, 1.0);
    progress[u.id] = (learned: head(p.learned), reviewed: head(p.reviewed));
    if (tail(p.learned) > 1e-6 || tail(p.reviewed) > 1e-6) progress[newId] = (learned: tail(p.learned), reviewed: tail(p.reviewed));
  }
  return e.copyWith(
    units: [...e.units.take(at), first, second, ...e.units.skip(at + 1)],
    progress: progress,
    sessions: _remapSessions(e.sessions, (i) {
      if (i.unitId != u.id || (i.kind != WorkKind.learn && i.kind != WorkKind.review)) return [i];
      final head = math.max(0.0, math.min(i.to, share) - i.from), tail = math.max(0.0, i.to - math.max(i.from, share));
      if (tail <= 1e-6) return [SessionItem(i.kind, unitId: u.id, from: i.from / share, to: math.min(1.0, i.to / share), minutes: i.minutes)];
      final rest = SessionItem(i.kind, unitId: newId, from: math.max(0.0, (i.from - share) / (1 - share)), to: math.min(1.0, (i.to - share) / (1 - share)), minutes: i.minutes);
      if (head <= 1e-6) return [rest];
      final a = (i.minutes * head / (head + tail)).round();
      return [
        SessionItem(i.kind, unitId: u.id, from: i.from / share, to: 1, minutes: a),
        SessionItem(i.kind, unitId: newId, from: 0, to: rest.to, minutes: i.minutes - a),
      ];
    }),
  );
}

StudyPlanEntry _merge(StudyPlanEntry e, StudyUnit a, StudyUnit b) {
  // (in the order of the material: by pages, else as listed)
  final aFirst = a.hasPages ? a.fromPage! <= b.fromPage! : e.units.indexWhere((x) => x.id == a.id) < e.units.indexWhere((x) => x.id == b.id);
  final (one, two) = aFirst ? (a, b) : (b, a);
  final share = one.learnMinutes / (one.learnMinutes + two.learnMinutes);
  final from = a.hasPages ? math.min(a.fromPage!, b.fromPage!) : null, to = a.hasPages ? math.max(a.toPage!, b.toPage!) : null;
  String base(String t) => t.replaceFirst(RegExp(r' \(\d+\)$'), '');
  final plain = one.plain && two.plain && from != null;
  final merged = StudyUnit(
    id: a.id,
    noteId: a.noteId,
    title: plain ? pagesTitle(from, to!) : (base(one.title) == base(two.title) ? base(one.title) : '${one.title}, ${two.title}'),
    fromPage: from,
    toPage: to,
    minutes: math.max(1, ((a.minutes * a.difficulty.factor + b.minutes * b.difficulty.factor) / a.difficulty.factor).round()),
    difficulty: a.difficulty,
    included: a.included || b.included,
    plain: plain,
    edited: true,
    sections: a.hasPages || a.noteId.isEmpty ? const [] : {for (final u in [one, two]) ...(u.sections.isEmpty ? [u.title] : u.sections)}.toList(),
  );
  final progress = {...e.progress};
  final p = progress.remove(one.id), q = progress.remove(two.id);
  if (p != null || q != null) {
    progress[a.id] = (
      learned: ((p?.learned ?? 0) * share + (q?.learned ?? 0) * (1 - share)).clamp(0.0, 1.0),
      reviewed: ((p?.reviewed ?? 0) * share + (q?.reviewed ?? 0) * (1 - share)).clamp(0.0, 1.0),
    );
  }
  final material = {...e.material};
  final x = material.remove(one.id), y = material.remove(two.id);
  if (x != null || y != null) material[a.id] = UnitMaterial(points: [...?x?.points, ...?y?.points], cards: (x?.cards ?? 0) + (y?.cards ?? 0));
  return e.copyWith(
    units: [for (final u in e.units) if (u.id != b.id) u.id == a.id ? merged : u],
    progress: progress,
    material: material,
    sessions: _remapSessions(e.sessions, (i) {
      if (i.unitId != one.id && i.unitId != two.id) return [i];
      // (a quiz or the mistakes are not a share of the part's time)
      if (i.kind != WorkKind.learn && i.kind != WorkKind.review) return [SessionItem(i.kind, unitId: a.id, from: i.from, to: i.to, minutes: i.minutes)];
      double map(double v) => i.unitId == one.id ? v * share : share + v * (1 - share);
      return [SessionItem(i.kind, unitId: a.id, from: map(i.from), to: map(i.to), minutes: i.minutes)];
    }),
  );
}

/// [sessions] with each item replaced by what [map] makes of it; what was said to be done follows.
List<BookedSession> _remapSessions(List<BookedSession> sessions, List<SessionItem> Function(SessionItem) map) => [
      for (final s in sessions)
        () {
          final items = <SessionItem>[];
          final done = <int>{};
          for (final (n, i) in s.session.items.indexed) {
            final to = map(i);
            if (s.report?.done.contains(n) ?? false) done.addAll([for (var k = 0; k < to.length; k++) items.length + k]);
            items.addAll(to);
          }
          final report = s.report;
          return s.copyWith(
            session: PlannedSession(s.session.start, s.session.minutes, items),
            report: report == null ? null : SessionReport(spent: report.spent, done: done, feeling: report.feeling),
          );
        }(),
    ];

/// The places [ticked] among the items [before] as places among [after], where an item may have been cut in two (their minutes add up to
/// its minutes).
Set<int> tickedAfter(List<SessionItem> before, List<SessionItem> after, Set<int> ticked) {
  if (before.length == after.length) return ticked;
  final out = <int>{};
  var j = 0;
  for (final (n, i) in before.indexed) {
    var minutes = 0;
    do {
      if (j >= after.length) return out;
      minutes += after[j].minutes;
      if (ticked.contains(n)) out.add(j);
      j++;
    } while (minutes < i.minutes && after.length - j > before.length - n - 1);
  }
  return out;
}

/// [win] with the changes of [lose] that it does not have (made on another device before the two heard of each other). Where both changed
/// the same thing the later change stays; a part that was cut or put together on [win]'s side is not cut again.
StudyPlanEntry replayEdits(StudyPlanEntry win, StudyPlanEntry lose) {
  final have = {for (final x in win.edits) x.key};
  final theirs = {for (final x in lose.edits) x.key};
  final missing = [for (final x in lose.edits) if (!have.contains(x.key)) x]..sort((a, b) => a.at.compareTo(b.at));
  if (missing.isEmpty) return win;
  final own = [for (final x in win.edits) if (!theirs.contains(x.key)) x];
  var out = win;
  for (final m in missing) {
    final later = own.where((o) => o.kind == m.kind && o.unit == m.unit && o.at >= m.at);
    var edit = m;
    switch (m.kind) {
      case UnitEditKind.set:
        final taken = {for (final o in later) ...o.data.keys};
        if (taken.isNotEmpty) {
          final left = {...m.data}..removeWhere((k, _) => taken.contains(k));
          edit = UnitEdit(m.key, m.at, m.kind, m.unit, left);
        }
      case UnitEditKind.order || UnitEditKind.done:
        if (later.isNotEmpty) continue;
      case UnitEditKind.split || UnitEditKind.merge:
        if (own.any((o) => o._shaped.intersection(m._shaped).isNotEmpty)) continue;
      case UnitEditKind.add || UnitEditKind.remove:
        break;
    }
    out = applyEdit(out, edit);
  }
  return out;
}

/// [all] with the parts of the note [noteId] read again ([fresh]): the parts that were changed by hand stay as they are, the others are
/// replaced by what the note has now (one that is still there keeps its id, difficulty and whether it is studied). Pages that a changed
/// part covers are not given a second part.
List<StudyUnit> rereadUnits(List<StudyUnit> all, String noteId, List<StudyUnit> fresh, String Function() newId) {
  final old = [for (final u in all) if (u.noteId == noteId) u];
  final kept = [for (final u in old) if (u.edited) u];
  final pages = {for (final u in kept) if (u.hasPages) for (var p = u.fromPage!; p <= u.toPage!; p++) p};
  final sections = {for (final u in kept) if (!u.hasPages) ...(u.sections.isEmpty ? [u.title] : u.sections)};
  final wanted = <StudyUnit>[];
  for (final f in fresh) {
    if (!f.hasPages) {
      if (!sections.contains(f.title)) wanted.add(f);
      continue;
    }
    var from = f.fromPage!;
    for (var p = f.fromPage!; p <= f.toPage! + 1; p++) {
      if (p <= f.toPage! && !pages.contains(p)) continue;
      if (p > from) {
        final whole = from == f.fromPage && p - 1 == f.toPage;
        wanted.add(whole
            ? f
            : StudyUnit(
                id: from == f.fromPage ? f.id : newId(),
                noteId: noteId,
                title: f.plain ? pagesTitle(from, p - 1) : f.title,
                fromPage: from,
                toPage: p - 1,
                minutes: math.max(1, (f.minutes * (p - from) / f.pageCount).round()),
                plain: f.plain,
              ));
      }
      from = p + 1;
    }
  }
  bool same(StudyUnit a, StudyUnit b) => a.hasPages == b.hasPages && (a.hasPages ? a.fromPage == b.fromPage && a.toPage == b.toPage : a.title == b.title);
  final taken = {for (final u in all) u.id};
  final replaced = <String, StudyUnit>{};
  final added = <StudyUnit>[];
  for (final f in wanted) {
    final was = old.where((u) => !u.edited && !replaced.containsKey(u.id) && same(u, f)).firstOrNull;
    final id = was?.id ?? (taken.contains(f.id) ? newId() : f.id);
    taken.add(id);
    final unit = StudyUnit(
        id: id, noteId: noteId, title: f.title, fromPage: f.fromPage, toPage: f.toPage, minutes: f.minutes, difficulty: was?.difficulty ?? f.difficulty, included: was?.included ?? f.included, plain: f.plain);
    was == null ? added.add(unit) : replaced[id] = unit;
  }
  final out = [for (final u in all) if (u.noteId != noteId || u.edited) u else ?replaced[u.id]];
  final at = out.lastIndexWhere((u) => u.noteId == noteId);
  out.insertAll(at < 0 ? out.length : at + 1, added);
  return out;
}
