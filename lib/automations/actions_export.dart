import '../util/user_message.dart';
import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../cloudsync/cloud_folder.dart' show BrowsableFolder;
import '../cloudsync/cloud_sync_service.dart' show CloudProvider;
import '../export/image_export.dart' show ImagePreset;
import '../l10n/language.dart';
import '../models/editor_handles.dart';
import 'automation.dart';
import 'automation_hub.dart';

/// The actions that write a note out as a PDF or as pictures, on this device or onto a cloud account (and the cloud accounts a rule can
/// name).
class ExportActions {
  final AutomationHub _hub;
  ExportActions(this._hub);

  /// The cloud services a PDF can be put on: the id (what a rule keeps) and the name.
  List<({String id, String label})> get cloudChoices => [for (final c in _hub.cloudAccounts?.call() ?? const <CloudProvider>[]) (id: c.id, label: c.label)];

  /// The names of the folders in [path] (a folder of the account, '' the top) of the cloud service [id], for choosing one; throws
  /// words for the person when the account cannot be reached.
  Future<List<String>> browseCloud(String id, String path) async {
    final (provider, why) = cloudAccount(id);
    if (provider == null) throw Exception(why);
    final folder = provider.folderFor('');
    if (folder is! BrowsableFolder) throw Exception(tr('{account} cannot show its folders here: type the name of the folder', {'account': provider.label}));
    return (folder as BrowsableFolder).subfolders(cloudRoot(path));
  }

  /// The cloud service [id] when it has an account on this device, else (null, what to tell the person).
  (CloudProvider?, String?) cloudAccount(String id) {
    final provider = _hub.cloudAccounts?.call().where((c) => c.id == id).firstOrNull;
    if (provider == null) return (null, tr('That cloud account is not known here'));
    if (!provider.available()) return (null, tr('{account} is not connected on this device', {'account': provider.label}));
    return (provider, null);
  }

  static String cloudRoot(String dir) => dir.split('/').where((e) => e.trim().isNotEmpty).join('/');

  /// "Export as PDF": to a folder of this device or of the cloud account the rule names.
  Future<String> exportPdf(Automation a, NoteEditorHandle? editor, String? noteId, String title, AutomationEvent? event) async {
    final dir = a.params['dir'];
    if (dir == null || dir.trim().isEmpty) return tr('No folder chosen for the PDF');
    if (editor == null && (_hub.exporter == null || noteId == null)) return tr('This note cannot be exported from here');
    final cloud = a.params['cloud'];
    if (cloud != null && cloud.isNotEmpty) return _exportPdfToCloud(a, editor, cloud, dir.trim(), noteId, title, event);
    await editor?.ready;
    await Directory(dir).create(recursive: true);
    final path = p.join(dir, '${safeFileName(title)}.pdf');
    return _writePdf(a, editor, path, noteId, title, event, (written) async {
      final error = await written;
      return error == null ? tr('Exported to {path}', {'path': path}) : tr('Could not export: {error}', {'error': error});
    });
  }

  /// "Export as pictures" into a folder.
  Future<String> exportImages(Automation a, NoteEditorHandle? editor, String? noteId) async {
    final dir = (a.params['dir'] ?? '').trim();
    if (dir.isEmpty) return tr('No folder chosen for the pictures');
    final preset = ImagePreset.values.where((p) => p.name == a.params['preset']).firstOrNull ?? ImagePreset.screen;
    await Directory(dir).create(recursive: true);
    // (a note that is open is drawn by its editor, which has what is not saved yet; any other from what is stored)
    if (editor is ImageExporter) return (editor as ImageExporter).exportImagesInto(dir, preset);
    final exporter = _hub.exporter;
    if (exporter == null || noteId == null) return tr('This note cannot be exported from here');
    return exporter.writeImagesInto(noteId, dir, preset);
  }

  /// Writes the note as a PDF into [dir] (a folder, `/` between the names) of the cloud account [providerId] - the account is the one
  /// connected on this device, so a rule that is synced works on every device that has the account, wherever its own folders are.
  Future<String> _exportPdfToCloud(Automation a, NoteEditorHandle? editor, String providerId, String dir, String? noteId, String title, AutomationEvent? event) async {
    final (provider, why) = cloudAccount(providerId);
    if (provider == null) return why!;
    await editor?.ready;
    final temp = await Directory.systemTemp.createTemp('notation_pdf');
    final name = '${safeFileName(title)}.pdf';
    final file = p.join(temp.path, name);
    Future<String> upload(Future<String?> written) async {
      try {
        final error = await written;
        if (error != null) return tr('Could not export: {error}', {'error': error});
        final root = cloudRoot(dir);
        await provider.folderFor(root).write(name, await File(file).readAsBytes());
        return tr('Uploaded to {account}: {path}', {'account': provider.label, 'path': root.isEmpty ? name : '$root/$name'});
      } catch (e) {
        return tr('Could not upload: {error}', {'error': userMessage(e)});
      } finally {
        await temp.delete(recursive: true).then((_) {}, onError: (Object _) {});
      }
    }

    return _writePdf(a, editor, file, noteId, title, event, upload);
  }

  /// Writes the PDF of [editor] to [file] and says what [finish] makes of it. An editor that can ([PdfExportStarter]) is needed only
  /// until its pages are laid out: reading the handwriting under the ink and writing the file go on in the background, so that a
  /// note being left (its "closed" rules run first) is not held up by them. A chain waits for all of it (the next step needs the file).
  Future<String> _writePdf(Automation a, NoteEditorHandle? editor, String file, String? noteId, String title, AutomationEvent? event,
      Future<String> Function(Future<String?> written) finish) async {
    // (a note that is not open is exported from what is stored; one that is open, through its editor, which has what is not saved yet)
    final exporter = _hub.exporter;
    final inline = _hub.log.inline;
    final Future<String?> written;
    if (editor == null) {
      if (exporter == null || noteId == null) return finish(Future<String?>.value(tr('This note cannot be exported from here')));
      if (inline) return finish(exporter.writePdf(noteId, file));
      written = exporter.writePdf(noteId, file);
    } else {
      if (editor is! PdfExportStarter || inline) return finish(editor.exportPdfTo(file));
      try {
        written = await (editor as PdfExportStarter).startPdfExport(file);
      } catch (e) {
        return finish(Future<String?>.value(userMessage(e)));
      }
    }
    _hub.log.deferred();
    _hub.work.pdfs = _hub.work.pdfs.then((_) async {
      final result = await finish(written).catchError((Object e) => tr('Could not export: {error}', {'error': userMessage(e)}));
      if (noteId != null && event != null && onlyWhenChanged(event)) await _hub.remember(a.id, noteId, event);
      _hub.log.record(a, result, noteId: noteId, title: title);
      await _hub.markRan(a.id, result);
    }).catchError((Object _) {});
    return tr('Writing the PDF in the background...');
  }
}
