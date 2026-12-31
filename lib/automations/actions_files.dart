import '../util/user_message.dart';
import 'dart:async';

import 'dart:io';

import '../cloudsync/cloud_folder.dart';
import '../export/library_backup.dart';
import '../export/markdown_mirror.dart';
import '../l10n/language.dart';
import '../export/note_export_service.dart' show NoteExportService;
import 'actions_export.dart';
import 'automation.dart';
import 'automation_hub.dart';

/// The actions that write a file of a note or of the whole library: the note as a file (here or on a cloud account), and the backup of
/// the library (once a day at most, kept as many as the rule says, sealed with a passphrase if it says so).
class FileActions {
  final AutomationHub _hub;
  FileActions(this._hub);

  /// "Save the note as a file": in the background, or on the spot when a chain runs.
  Future<String> saveNoteFile(Automation a, String? noteId, String title, AutomationEvent? event) async {
    final dir = a.params['dir'];
    if (dir == null || dir.trim().isEmpty) return tr('No folder chosen for the file');
    if (noteId == null) return tr('No note to save');
    if (_hub.noteFiles == null) return tr('Note files are not available here');
    // the editor has written the note by now (closing saves it first); packing a big note
    // takes a moment: in the background, like reading handwriting
    if (_hub.log.inline) return _saveNoteFile(a, noteId, dir.trim());
    _hub.log.deferred();
    _hub.work.files = _hub.work.files.then((_) => _saveFileInBackground(a, noteId, title, dir.trim(), event)).then((_) {}, onError: (Object _) {});
    return tr('Saving the note as a file in the background...');
  }

  /// "Back up the library": in the background, or on the spot when a chain runs.
  Future<String> backupLibrary(Automation a) async {
    if (_hub.noteFiles == null) return tr('Note files are not available here');
    if ((a.params['dir'] ?? '').trim().isEmpty) return tr('No folder chosen for the backups');
    if (_hub.log.inline) return _backUpLibrary(a);
    _hub.log.deferred();
    _hub.work.files = _hub.work.files.then((_) => _backUpInBackground(a)).then((_) {}, onError: (Object _) {});
    return tr('Backing up the library in the background...');
  }

  final _mirrorWaiting = <String>{};

  /// "Keep a Markdown copy": the whole copy is brought up to date, one note at a time in the background. A run that is waiting for its
  /// turn already is not queued twice. [verify]: every note is written out again and compared (the tick does that).
  Future<String> mirrorMarkdown(Automation a, {bool verify = false}) async {
    final exporter = _hub.exporter;
    if (exporter == null) return tr('Exporting is not available here');
    if ((a.params['dir'] ?? '').trim().isEmpty) return tr('No folder chosen for the Markdown copy');
    if (_hub.log.inline) return _mirror(a, exporter, verify);
    if (!_mirrorWaiting.add(a.id)) return tr('The Markdown copy is waiting for its turn');
    _hub.log.deferred();
    _hub.work.files = _hub.work.files.then((_) async {
      _mirrorWaiting.remove(a.id);
      String result;
      try {
        result = await _mirror(a, exporter, verify);
      } catch (e) {
        result = tr('Could not update the Markdown copy: {error}', {'error': userMessage(e)});
      }
      _hub.log.record(a, result, title: tr('Library'));
      await _hub.markRan(a.id, result);
    }).then((_) {}, onError: (Object _) {});
    return tr('Updating the Markdown copy in the background...');
  }

  Future<String> _mirror(Automation a, NoteExportService exporter, bool verify) async {
    final folder = (a.params['folder'] ?? '').trim();
    final r = await MarkdownMirror(_hub.notes, exporter).run(Directory(a.params['dir']!.trim()), folderId: folder.isEmpty ? null : folder, verify: verify);
    final text = tr('Markdown copy: {written} written, {removed} removed, {unchanged} unchanged', {'written': r.written, 'removed': r.removed, 'unchanged': r.unchanged});
    return r.failed.isEmpty ? text : '$text; ${tr('could not write: {what}', {'what': r.failed.join(', ')})}';
  }

  /// Writes the note file into [dir] (of this device, or of the cloud account the rule names); says what came of it.
  Future<String> _saveNoteFile(Automation a, String noteId, String dir) async {
    final files = _hub.noteFiles!;
    final cloud = a.params['cloud'];
    if (cloud == null || cloud.isEmpty) {
      final path = await files.exportInto(noteId, dir);
      return path == null ? tr('The note is gone') : tr('Saved as {path}', {'path': path});
    }
    final (provider, why) = _hub.exportActions.cloudAccount(cloud);
    if (provider == null) return why!;
    final root = ExportActions.cloudRoot(dir);
    final name = await files.exportIntoCloud(noteId, provider.folderFor(root));
    if (name == null) return tr('The note is gone');
    return tr('Uploaded to {account}: {path}', {'account': provider.label, 'path': root.isEmpty ? name : '$root/$name'});
  }

  /// Makes a backup of the whole library into the folder of the rule, once a day at most (the rule runs when the app starts).
  Future<String> _backUpLibrary(Automation a) async {
    final now = _hub.now();
    final day = '${now.year}-${now.month}-${now.day}';
    final key = '${a.id}|backup|$day';
    if (_hub.fired.contains(key)) return tr('Today\'s backup is there already');
    String? passphrase;
    if (a.params['encrypt'] == 'yes') {
      passphrase = await _hub.backupSecret(a.id).read();
      if (passphrase == null || passphrase.isEmpty) return tr('The passphrase of the backup is not kept on this device: open the rule and enter it again');
    }
    final keep = (int.tryParse(a.params['keep'] ?? '') ?? 5).clamp(1, 1000);
    final summary = await LibraryBackup(_hub.notes, _hub.noteFiles!, now: _hub.now).writeInto(a.params['dir']!.trim(), keep: keep, passphrase: passphrase);
    _hub.fired.add(key);
    await _hub.saveFired();
    final said = tr('Backed up {n} notes as {path}', {'n': summary.notes, 'path': summary.path});
    if (!summary.incomplete) return said;
    return '$said. ${tr('Not everything could be put in ({n}): {problem}', {'n': summary.warnings.length, 'problem': summary.warnings.first})}';
  }

  Future<void> _backUpInBackground(Automation a) async {
    String result;
    try {
      result = await _backUpLibrary(a);
    } catch (e) {
      result = tr('Could not back up the library: {error}', {'error': userMessage(e)});
    }
    _hub.log.record(a, result, title: tr('Library'));
    _hub.changed();
  }

  Future<void> _saveFileInBackground(Automation a, String noteId, String title, String dir, AutomationEvent? event) async {
    String result;
    try {
      result = await _saveNoteFile(a, noteId, dir);
    } catch (e) {
      result = tr('Could not save the file: {error}', {'error': userMessage(e)});
    }
    if (event != null && onlyWhenChanged(event)) await _hub.remember(a.id, noteId, event);
    _hub.log.record(a, result, noteId: noteId, title: title);
    await _hub.markRan(a.id, result);
  }
}
