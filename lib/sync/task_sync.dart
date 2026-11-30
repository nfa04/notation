import '../data/task_repository.dart';
import '../l10n/language.dart';

/// A to-do as the server has it.
class RemoteTodo {
  final String uid;
  final String href;
  final String? etag;
  final String title;
  final DateTime? dueDate;
  final bool done;

  /// The to-do's notes (VTODO DESCRIPTION) on the server; this app does not edit them itself.
  final String? notes;

  /// The server library's own object, handed back for updates and deletes.
  final Object? handle;

  const RemoteTodo({
    required this.uid,
    required this.href,
    required this.etag,
    required this.title,
    required this.dueDate,
    required this.done,
    this.notes,
    this.handle,
  });
}

/// The fields this app edits.
class TodoFields {
  final String title;
  final DateTime? dueDate;
  final bool done;

  /// New notes for the to-do; null leaves the server's notes as they are.
  final String? notes;

  const TodoFields(this.title, this.dueDate, this.done, {this.notes});
}

/// What the sync needs from a CalDAV calendar. The real one wraps the caldav
/// package ([CalDavRemoteTodos]); tests use a fake.
abstract class RemoteTodos {
  Future<List<RemoteTodo>> list();
  Future<RemoteTodo> create(String uid, TodoFields fields);
  Future<RemoteTodo> update(RemoteTodo existing, TodoFields fields);
  Future<void> delete(RemoteTodo existing);
}

/// What a sync of tasks with the server did.
class SyncReport {
  int uploaded = 0;
  int downloaded = 0;
  int removed = 0;

  /// Titles of tasks where one field was changed both here and on the server at the same time: the server's
  /// value was kept for it and ours was written into the notes (fields changed on one side only are merged).
  final List<String> conflicts = [];
  final List<String> errors = [];

  bool get hasProblems => errors.isNotEmpty;

  @override
  String toString() => tr('{up} uploaded, {down} downloaded, {removed} removed', {'up': uploaded, 'down': downloaded, 'removed': removed}) +
      (conflicts.isEmpty ? '' : tr(', {n} conflicts', {'n': conflicts.length})) +
      (errors.isEmpty ? '' : tr(', {n} errors', {'n': errors.length}));
}

TodoFields _fields(Task t) => TodoFields(t.title, t.dueDate, t.done);

String _copy(RemoteTodo r) => TaskRepository.syncedCopyOf(r.title, r.dueDate, r.done);

bool _same(RemoteTodo r, Task t) => r.title == t.title && r.dueDate == t.dueDate && r.done == t.done;

/// Two-way sync of the local tasks with one server calendar.
///
/// Per task: new here -> uploaded; changed here only -> uploaded; changed on
/// the server only -> downloaded; changed in both -> merged field by field
/// against the copy kept from the last sync (a field changed on one side takes
/// that side's value; one changed on both sides takes the server's value, the
/// local value goes into the notes and the task is reported), and the merge is
/// pushed with the etag it was made against, so a third change in between makes
/// the push fail and the next sync merges again. A task without a synced copy
/// (first sync after the upgrade) lets the server win, as before.
///
/// Deleted on one side and changed on the other: a task deleted here is deleted
/// on the server whatever happened to it there; a task edited here but deleted
/// on the server is uploaded again, so that no work is lost; a task deleted on
/// the server and not edited here is deleted here.
///
/// One failing task does not stop the others; it is reported in
/// [SyncReport.errors] and retried next time.
Future<SyncReport> syncTasks(TaskRepository local, RemoteTodos remote) async {
  final report = SyncReport();
  final remoteByUid = {for (final r in await remote.list()) r.uid: r};
  final handled = <String>{};

  Future<void> take(RemoteTodo r) => local.applyRemote(
        id: r.uid,
        title: r.title,
        dueDate: r.dueDate,
        done: r.done,
        href: r.href,
        etag: r.etag,
      );

  Future<void> upload(SyncTask t) async {
    final created = await remote.create(t.id, _fields(t));
    await local.markSynced(t.id, href: created.href, etag: created.etag, copy: _copy(created));
    report.uploaded++;
  }

  for (final t in await local.listForSync()) {
    final r = remoteByUid[t.id];
    if (r != null) handled.add(t.id);
    try {
      if (t.deleted) {
        if (r != null) {
          await remote.delete(r);
          report.removed++;
        }
        await local.purge(t.id);
      } else if (t.remoteHref == null) {
        if (r != null) {
          await take(r); // the same uid is already there: it is the same task
          report.downloaded++;
        } else {
          await upload(t);
        }
      } else if (r == null) {
        if (t.dirty) {
          await upload(t);
        } else {
          await local.purge(t.id); // deleted on the server
          report.removed++;
        }
      } else {
        // without an etag from the server, compare the content instead
        final changedRemotely = r.etag != null ? r.etag != t.remoteEtag : !_same(r, t);
        final base = TaskRepository.readSyncedCopy(t.syncedCopy);
        if (changedRemotely && t.dirty && base != null && !_same(r, t)) {
          // changed on both sides: merge against the last synced copy
          final merged = _merge(base, t, r);
          if (merged.lines.isNotEmpty) report.conflicts.add(t.title);
          final fields = TodoFields(merged.title, merged.dueDate, merged.done, notes: merged.lines.isEmpty ? null : _withLines(r.notes, merged.lines));
          // pushed with the etag of the version just read: if the server changed again meanwhile this throws and nothing is overwritten (merged again next time)
          final updated = await remote.update(r, fields);
          await local.applyRemote(id: t.id, title: updated.title, dueDate: updated.dueDate, done: updated.done, href: updated.href, etag: updated.etag);
          report.uploaded++;
        } else if (changedRemotely) {
          if (t.dirty && !_same(r, t)) report.conflicts.add(t.title); // no synced copy to merge against: the server wins
          await take(r);
          report.downloaded++;
        } else if (t.dirty) {
          final updated = await remote.update(r, _fields(t));
          await local.markSynced(t.id, href: updated.href, etag: updated.etag, copy: _copy(updated));
          report.uploaded++;
        } else if (t.syncedCopy == null) {
          await local.saveSyncedCopy(t.id, _copy(r)); // first sync after the upgrade: nothing changed, the server's state is the copy
        }
      }
    } catch (e) {
      report.errors.add('${t.title}: $e');
    }
  }

  for (final r in remoteByUid.values) {
    if (handled.contains(r.uid)) continue;
    try {
      await take(r);
      report.downloaded++;
    } catch (e) {
      report.errors.add('${r.title}: $e');
    }
  }
  return report;
}

/// The result of merging one task: the values to keep and, per field changed on both sides, the line for the notes.
({String title, DateTime? dueDate, bool done, List<String> lines}) _merge(({String title, DateTime? dueDate, bool done}) base, SyncTask t, RemoteTodo r) {
  final lines = <String>[];
  T pick<T>(String label, T b, T mine, T theirs, String Function(T) show) {
    final mineChanged = mine != b;
    final theirsChanged = theirs != b;
    if (theirsChanged) {
      if (mineChanged && mine != theirs) lines.add(tr('Changed here at the same time: {field}: {value}', {'field': label, 'value': show(mine)}));
      return theirs;
    }
    return mineChanged ? mine : b;
  }

  String day(DateTime? d) => d == null ? tr('none') : '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  final title = pick(tr('title'), base.title, t.title, r.title, (v) => v);
  final due = pick<DateTime?>(tr('due date'), base.dueDate, t.dueDate, r.dueDate, day);
  final done = pick(tr('done'), base.done, t.done, r.done, (v) => v ? tr('yes') : tr('no'));
  return (title: title, dueDate: due, done: done, lines: lines);
}

/// [notes] with the [lines] added, one per line.
String _withLines(String? notes, List<String> lines) => [if (notes != null && notes.isNotEmpty) notes, ...lines].join('\n');
