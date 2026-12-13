import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../../data/note_repository.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../review/course.dart';
import '../../review/grades.dart';
import '../../style/platform_dialog.dart';
import '../course_header.dart';
import '../folder_picker.dart';
import 'common.dart';

/// Makes a folder (picked, or made new) a course and shows its details; a folder that is a course already shows its details. The
/// course is kept when the details are saved.
Future<void> newCourse(BuildContext context, NoteRepository repository, CourseRepository courses) async {
  final folders = await repository.listFolders();
  if (!context.mounted) return;
  final picked = await pickFolder(context, folders: folders, title: tr('Which folder is the course?'), offerTopLevel: false, offerNew: true);
  var id = picked?.$1;
  if (id == null || !context.mounted) return;
  if (id == newFolderChoice) {
    final name = await showDialog<String>(context: context, builder: (_) => const _FolderNameDialog());
    if (name == null || name.trim().isEmpty) return;
    id = await repository.createFolder(name.trim());
  }
  if (!context.mounted) return;
  await showCourseDialog(context, courses, courses.of(id) ?? Course(folderId: id));
}

class _FolderNameDialog extends StatefulWidget {
  const _FolderNameDialog();

  @override
  State<_FolderNameDialog> createState() => _FolderNameDialogState();
}

class _FolderNameDialogState extends State<_FolderNameDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: Text(tr('New folder')),
        content: TextField(key: const ValueKey('course-folder-name'), controller: _name, autofocus: true, decoration: InputDecoration(labelText: tr('Folder name')), onSubmitted: (v) => Navigator.pop(context, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(key: const ValueKey('course-folder-create'), onPressed: () => Navigator.pop(context, _name.text), child: Text(tr('Create'))),
        ],
      );
}

/// The courses by term (the latest first as they are named), each with its grade and what it needs, and the average by credits of
/// a term (for the courses graded on one scale). A course whose folder is not here is only removed by hand: the folder may not have
/// synced yet.
class ManageCoursesScreen extends StatefulWidget {
  final NoteRepository repository;
  final CourseRepository courses;

  const ManageCoursesScreen({super.key, required this.repository, required this.courses});

  @override
  State<ManageCoursesScreen> createState() => _ManageCoursesScreenState();
}

class _ManageCoursesScreenState extends State<ManageCoursesScreen> {
  Map<String, String>? _folders;

  @override
  void initState() {
    super.initState();
    widget.courses.addListener(_changed);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.courses.removeListener(_changed);
    super.dispose();
  }

  void _changed() => unawaited(_load());

  Future<void> _load() async {
    final names = {for (final f in await widget.repository.listFolders()) f.id: f.name};
    if (mounted) setState(() => _folders = names);
  }

  Future<void> _remove(Course c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text(tr('Remove this course?')),
        content: Text(tr('Its term, grades and graded parts are removed on all your devices.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
          FilledButton(key: const ValueKey('course-remove-confirm'), onPressed: () => Navigator.pop(context, true), child: Text(tr('Remove'))),
        ],
      ),
    );
    if (ok == true) await widget.courses.remove(c.folderId);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(tr('Courses'))),
        body: _folders == null ? const Center(child: CircularProgressIndicator.adaptive()) : HubList(children: _rows(context, _folders!)),
      );

  List<Widget> _rows(BuildContext context, Map<String, String> folders) {
    final scheme = Theme.of(context).colorScheme;
    final byTerm = <String, List<Course>>{};
    for (final c in widget.courses.courses.values) {
      (byTerm[c.term] ??= []).add(c);
    }
    final terms = byTerm.keys.toList()..sort((a, b) => b.compareTo(a));
    return [
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: HubNewButton(name: 'courses', ways: [
          (
            key: 'hub-manage-new',
            icon: Symbols.add,
            label: tr('New course...'),
            onPressed: () async {
              await newCourse(context, widget.repository, widget.courses);
              await _load();
            },
          ),
        ]),
      ),
      for (final term in terms) ...[
        Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 4),
          child: Text.verbatim(term.isEmpty ? tr('No term') : term, style: Theme.of(context).textTheme.titleSmall),
        ),
        for (final c in byTerm[term]!..sort((a, b) => (folders[a.folderId] ?? '').compareTo(folders[b.folderId] ?? '')))
          ListTile(
            key: ValueKey('hub-course-${c.folderId}'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            leading: const Icon(Symbols.school),
            title: Text.verbatim(folders[c.folderId] ?? tr('A deleted folder')),
            subtitle: Text.verbatim(c.parts.isEmpty ? tr('No graded parts yet') : neededText(c), style: TextStyle(color: scheme.onSurfaceVariant)),
            trailing: folders.containsKey(c.folderId)
                ? Text.verbatim(c.grades.average == null ? '-' : gradeText(c.scale, c.grades.average!), style: Theme.of(context).textTheme.titleMedium)
                : TextButton(key: ValueKey('hub-course-remove-${c.folderId}'), onPressed: () => _remove(c), child: Text(tr('Remove'))),
            onTap: () => showCourseDialog(context, widget.courses, c),
          ),
        for (final scale in {for (final c in byTerm[term]!) c.scale})
          if (creditAverage(scale, [for (final c in byTerm[term]!) if (c.scale == scale) (credits: c.credits, grade: c.grades.average)]) case final avg?)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 4, bottom: 8),
              child: Text.verbatim(tr('Average by credits: {g}', {'g': gradeText(scale, avg)}), key: ValueKey('hub-term-average-$term-${scale.name}'), style: TextStyle(color: scheme.primary)),
            ),
      ],
    ];
  }
}
