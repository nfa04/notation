import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../data/live_query.dart';
import '../data/note_repository.dart';
import '../data/repo_changes.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/course.dart';
import '../review/deadlines.dart';
import '../style/paper_tokens.dart';
import 'course_plan_actions.dart';
import 'deadline_sheet.dart';

/// On the dashboard: the next few deadlines of all courses, soonest first, with the days left. Nothing is shown when there are none.
class DueNextList extends StatefulWidget {
  final CourseRepository courses;
  final NoteRepository repository;

  /// Opens a course from the sheet of a deadline; null: not offered.
  final void Function(String folderId)? onOpenCourse;

  /// The study plans; null: none are offered.
  final CoursePlanning? planning;
  final DateTime Function()? clock;

  const DueNextList({super.key, required this.courses, required this.repository, this.onOpenCourse, this.planning, this.clock});

  @override
  State<DueNextList> createState() => _DueNextListState();
}

class _DueNextListState extends State<DueNextList> {
  Map<String, String> _names = const {};
  Timer? _tick;
  late DateTime _day = _today();

  DateTime _now() => (widget.clock ?? DateTime.now)();

  DateTime _today() {
    final now = _now();
    return DateTime(now.year, now.month, now.day);
  }

  /// Reads the folders again when they change (the names of the courses).
  late final LiveQuery<void> _live = LiveQuery<void>(query: _load, onResult: (_) {}, relevant: LiveQuery.ofKinds(const {RepoKind.folder}));

  @override
  void initState() {
    super.initState();
    widget.courses.addListener(_load);
    _live.start();
    // (the days left change at midnight, also on a page left open)
    _tick = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted && _today() != _day) setState(() => _day = _today());
    });
  }

  @override
  void dispose() {
    widget.courses.removeListener(_load);
    _live.dispose();
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final folders = await widget.repository.listFolders();
    if (mounted) setState(() => _names = {for (final f in folders) f.id: f.name});
  }

  @override
  Widget build(BuildContext context) {
    // (a course whose folder is gone shows nothing)
    final next = dueNext(deadlinesOf([for (final c in widget.courses.courses.values) if (_names.containsKey(c.folderId)) c]), _now());
    if (next.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: Paper.gapL),
      child: Column(key: const ValueKey('due-next'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Due next', style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant, letterSpacing: 1)),
        for (final d in next)
          ListTile(
            key: ValueKey('due-${d.course.folderId}-${d.part.id}'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Symbols.flag),
            title: Text.verbatim('${_names[d.course.folderId]} · ${d.part.name}', maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text.verbatim(daysUntil(d.due, _now()) < 0 ? '${dueWords(daysUntil(d.due, _now()))} · ${tr('no grade yet')}' : dueWords(daysUntil(d.due, _now()))),
            onTap: () => showDeadlineSheet(context, deadline: d, courseName: _names[d.course.folderId]!, onOpenCourse: widget.onOpenCourse, planning: widget.planning, clock: widget.clock),
          ),
      ]),
    );
  }
}
