import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';
import 'package:path/path.dart' as p;

import '../export/bulk_export.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../util/user_message.dart';
import '../widgets/paper.dart';
import 'bulk_note_actions.dart';

/// Settings, Data: every note out of the app, as files that stay readable without it: PDF, Markdown, or Notation files that open again here,
/// in folders that mirror the app's own, into a folder or (on a computer) one ZIP file. Locked notes are left out and counted.
class ExportAllSettings extends StatefulWidget {
  final BulkExporter exporter;

  /// The folder the ZIP is saved in (a test brings its own); the default asks with the system's folder dialog.
  final Future<String?> Function()? pickZip;

  const ExportAllSettings({super.key, required this.exporter, this.pickZip});

  /// Whether a ZIP can be written: on a computer (a phone's save dialog wants the bytes, which for a library would be too much to hold).
  static bool get canZip => defaultTargetPlatform == TargetPlatform.linux || defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.windows;

  @override
  State<ExportAllSettings> createState() => _ExportAllSettingsState();
}

class _ExportAllSettingsState extends State<ExportAllSettings> {
  bool _busy = false;
  String? _message;
  bool _failed = false;

  Future<void> _toFolder() async {
    final kind = await pickExportKind(context, files: widget.exporter.files != null);
    if (kind == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final result = await exportNotesTo(context, widget.exporter, () => widget.exporter.itemsOfLibrary(), kind, combinedName: tr('All notes'));
      if (result != null && mounted) setState(() => _message = result.message);
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = tr('The export failed: {error}', {'error': userMessage(e)});
          _failed = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toZip() async {
    final kind = await pickExportKind(context, files: widget.exporter.files != null);
    if (kind == null || !mounted) return;
    final folder = widget.pickZip != null ? await widget.pickZip!() : await FilePicker.getDirectoryPath(dialogTitle: tr('Where should the ZIP file go?'));
    if (folder == null || !mounted) return;
    final now = DateTime.now();
    final zip = p.join(folder, 'notes-${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}.zip');
    final (format, combined) = exportKindOf(kind);
    setState(() {
      _busy = true;
      _message = tr('Writing the ZIP file...');
      _failed = false;
    });
    try {
      final items = await widget.exporter.itemsOfLibrary();
      final result = await widget.exporter.runIntoZip(items, format, zip, combined: combined, combinedName: tr('All notes'));
      if (mounted) setState(() => _message = '${result.message}. ${tr('Saved as {path}', {'path': zip})}');
    } catch (e) {
      try {
        File(zip).deleteSync();
      } catch (_) {}
      if (mounted) {
        setState(() {
          _message = tr('The export failed: {error}', {'error': userMessage(e)});
          _failed = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Export all notes', style: PaperSection.style(context)),
      const SizedBox(height: 8),
      Text(
        'Every note as a file you can keep and open without this app, in folders that mirror yours: PDF, Markdown, or Notation files that open again here. '
        'Locked notes are left out. (To keep everything, settings included, so that it can be restored, use the backup above.)',
        style: muted,
      ),
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.icon(key: const ValueKey('export-all-folder'), onPressed: _busy ? null : _toFolder, icon: const Icon(Symbols.folder_open, size: 18), label: const Text('Export to a folder...')),
        if (ExportAllSettings.canZip || widget.pickZip != null)
          OutlinedButton.icon(key: const ValueKey('export-all-zip'), onPressed: _busy ? null : _toZip, icon: const Icon(Symbols.folder_zip, size: 18), label: const Text('Export as a ZIP file...')),
      ]),
      if (_busy && widget.pickZip == null && _message == null) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
      if (_message != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text.verbatim(_message!, key: const ValueKey('export-all-message'), style: TextStyle(color: _failed ? scheme.error : null))),
    ]);
  }
}
