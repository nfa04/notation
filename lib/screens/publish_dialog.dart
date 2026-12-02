import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_symbols_icons/symbols.dart';

import '../export/file_dialogs.dart';
import '../export/note_publisher.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/platform_dialog.dart';

/// "Publish...": the note as one web page, saved to a folder or put in the person's own Nextcloud with a link. Nothing goes anywhere
/// else. [pickFile] saves the page (a test gives another); the default asks where.
Future<void> showPublishDialog(
  BuildContext context,
  NotePublisher publisher,
  String noteId,
  String title, {
  Future<String?> Function(PublishedPage page)? pickFile,
}) =>
    showDialog<void>(context: context, builder: (_) => PublishDialog(publisher: publisher, noteId: noteId, title: title, pickFile: pickFile));

class PublishDialog extends StatefulWidget {
  final NotePublisher publisher;
  final String noteId, title;
  final Future<String?> Function(PublishedPage page)? pickFile;

  const PublishDialog({super.key, required this.publisher, required this.noteId, required this.title, this.pickFile});

  @override
  State<PublishDialog> createState() => _PublishDialogState();
}

class _PublishDialogState extends State<PublishDialog> {
  PublishedNote? _published;
  bool _busy = false, _copied = false;
  String? _said;
  bool _problem = false;

  @override
  void initState() {
    super.initState();
    widget.publisher.published(widget.noteId).then((p) {
      if (mounted) setState(() => _published = p);
    });
  }

  Future<void> _run(Future<String?> Function() job) async {
    setState(() {
      _busy = true;
      _said = null;
      _problem = false;
      _copied = false;
    });
    try {
      final said = await job();
      if (mounted) setState(() => _said = said);
    } catch (e) {
      if (mounted) {
        setState(() {
          _said = '$e'.replaceFirst('Bad state: ', '').replaceFirst('Exception: ', '');
          _problem = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toFolder() => _run(() async {
        final page = await widget.publisher.page(widget.noteId);
        final path = await (widget.pickFile ?? _ask)(page);
        return path == null ? null : tr('Saved the page: {path}', {'path': path});
      });

  Future<String?> _ask(PublishedPage page) =>
      saveWithDialog(dialogTitle: tr('Save the page'), fileName: page.fileName, bytes: page.bytes, extension: 'html');

  Future<void> _toCloud() => _run(() async {
        final out = await widget.publisher.publishToCloud(widget.noteId);
        _published = out.note;
        if (out.note.url != null) return tr('Published. Copy the link and send it to anyone.');
        final why = out.linkProblem;
        return tr('Uploaded to {path} in your account. No link was made{why}', {'path': out.note.path, 'why': why == null ? '.' : ': $why'});
      });

  Future<void> _unpublish() => _run(() async {
        await widget.publisher.unpublish(widget.noteId);
        _published = null;
        return tr('Not published any more: the link and the file are gone.');
      });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final p = _published;
    final canUpload = widget.publisher.canUpload;
    return PlatformAlertDialog(
      title: const Text('Publish a note'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('The note becomes one web page with its handwriting as pictures. It needs nothing else to open.', style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              key: const ValueKey('publish-folder'),
              onPressed: _busy ? null : _toFolder,
              icon: const Icon(Symbols.save),
              label: const Text('Save the page to a folder...'),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              key: const ValueKey('publish-cloud'),
              onPressed: _busy || !canUpload ? null : _toCloud,
              icon: const Icon(Symbols.cloud_upload),
              label: Text(p == null ? 'Upload to my Nextcloud' : 'Update the published page'),
            ),
            if (!canUpload)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('Connect a Nextcloud in the settings under Sync and sharing to publish with a link.', style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ),
            if (p != null) ...[
              const SizedBox(height: 12),
              if (p.url != null)
                Row(children: [
                  Expanded(child: SelectableText(p.url!, key: const ValueKey('publish-link'), style: text.bodyMedium)),
                  IconButton(
                    key: const ValueKey('publish-copy'),
                    tooltip: tr('Copy'),
                    icon: Icon(_copied ? Symbols.check : Symbols.content_copy),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: p.url!));
                      if (mounted) setState(() => _copied = true);
                    },
                  ),
                ])
              else
                Text.verbatim(tr('Uploaded to {path}', {'path': p.path}), key: const ValueKey('publish-where'), style: text.bodyMedium),
              TextButton.icon(
                key: const ValueKey('publish-unpublish'),
                onPressed: _busy ? null : _unpublish,
                icon: const Icon(Symbols.link_off),
                label: const Text('Unpublish'),
              ),
            ],
            const SizedBox(height: 8),
            Text('Anyone with the link can read this page.', key: const ValueKey('publish-privacy'), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            if (_busy) const Padding(padding: EdgeInsets.only(top: 10), child: LinearProgressIndicator()),
            if (_said != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text.verbatim(_said!, key: const ValueKey('publish-said'), style: text.bodySmall?.copyWith(color: _problem ? scheme.error : scheme.primary)),
              ),
          ]),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}
