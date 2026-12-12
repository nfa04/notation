import '../util/user_message.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/text_provider.dart' show AiCancel;
import '../export/library_backup.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../widgets/paper.dart';
import '../style/paper_tokens.dart';

/// Settings, Data: the whole library in one file, and back. Backing up asks for a folder and (if wanted) a passphrase; restoring asks for
/// the file, shows what is in it, asks which way to restore (into an empty library, or merged into this one) and then asks once more
/// on the page itself before anything is changed.
class LibraryBackupSettings extends StatefulWidget {
  final LibraryBackup backup;

  /// Pick a folder / a backup file (tests give their own; the file picker is the default).
  final Future<String?> Function()? pickFolder;
  final Future<String?> Function()? pickBackup;

  /// Told when a restore has put things in (the app shows them from the next start; the screens that hold copies of rows do not know).
  final VoidCallback? onRestored;

  const LibraryBackupSettings({super.key, required this.backup, this.pickFolder, this.pickBackup, this.onRestored});

  @override
  State<LibraryBackupSettings> createState() => _LibraryBackupSettingsState();
}

enum _Step { idle, running, confirm }

class _LibraryBackupSettingsState extends State<LibraryBackupSettings> {
  final _passphrase = TextEditingController();
  final _restorePassphrase = TextEditingController();
  bool _seal = false;
  _Step _step = _Step.idle;
  AiCancel? _cancel;
  BackupProgress? _progress;
  String? _message;
  bool _failed = false;

  // restoring
  String? _file;
  Map<String, Object?>? _info;
  RestoreMode _mode = RestoreMode.merge;

  @override
  void dispose() {
    _passphrase.dispose();
    _restorePassphrase.dispose();
    super.dispose();
  }

  void _say(String text, {bool failed = false}) => setState(() {
        _message = text;
        _failed = failed;
      });

  String _why(Object e) => e is BackupException ? tr(e.message) : userMessage(e);

  Future<String?> _folder() => widget.pickFolder != null ? widget.pickFolder!() : FilePicker.getDirectoryPath(dialogTitle: tr('Where should the backup go?'));

  Future<String?> _backupFile() async {
    if (widget.pickBackup != null) return widget.pickBackup!();
    final picked = await FilePicker.pickFiles(dialogTitle: tr('Choose a backup'));
    return picked.isEmpty ? null : picked.first.path;
  }

  Future<void> _backUp() async {
    if (_seal && _passphrase.text.isEmpty) {
      _say(tr('Type the passphrase to seal the backup with, or switch the seal off'), failed: true);
      return;
    }
    final dir = await _folder();
    if (dir == null || !mounted) return;
    final cancel = AiCancel();
    setState(() {
      _step = _Step.running;
      _cancel = cancel;
      _progress = null;
      _message = null;
    });
    try {
      final r = await widget.backup.writeInto(dir, keep: 0, passphrase: _seal ? _passphrase.text : null, cancel: cancel, onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      });
      _say(tr('Backed up {n} notes as {path} ({mb} MB)', {'n': r.notes, 'path': r.path, 'mb': (r.bytes / (1024 * 1024)).toStringAsFixed(1)}) +
          (r.warnings.isEmpty ? '' : '\n${r.warnings.map(tr).join('\n')}'));
    } catch (e) {
      _say(e is BackupException && e.problem == BackupProblem.cancelled ? tr('Stopped. Nothing was written.') : tr('The backup failed: {error}', {'error': _why(e)}), failed: !(e is BackupException && e.problem == BackupProblem.cancelled));
    } finally {
      if (mounted) setState(() => _step = _Step.idle);
    }
  }

  Future<void> _choose() async {
    final path = await _backupFile();
    if (path == null || !mounted) return;
    setState(() {
      _file = path;
      _info = null;
      _message = null;
      _step = _Step.idle;
    });
    await _look();
  }

  /// Reads what the chosen file says about itself (asks for the passphrase when it is sealed).
  Future<void> _look() async {
    final file = _file;
    if (file == null) return;
    try {
      final info = await widget.backup.inspect(file, passphrase: _restorePassphrase.text);
      if (mounted) setState(() => _info = info);
    } on BackupException catch (e) {
      if (!mounted) return;
      setState(() => _info = null);
      _say(e.problem == BackupProblem.needsPassphrase ? tr('This backup is sealed: type its passphrase, then press "Look inside".') : _why(e), failed: e.problem != BackupProblem.needsPassphrase);
    }
  }

  Future<void> _restore() async {
    final cancel = AiCancel();
    setState(() {
      _step = _Step.running;
      _cancel = cancel;
      _progress = null;
      _message = null;
    });
    try {
      final r = await widget.backup.restore(_file!, passphrase: _restorePassphrase.text, mode: _mode, cancel: cancel, onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      });
      widget.onRestored?.call();
      _say(tr('Restored {n} notes ({locked} locked), {copies} kept as copies, {rows} other entries. Restart the app to see everything.',
              {'n': r.notes, 'locked': r.lockedNotes, 'copies': r.conflictCopies, 'rows': r.rows}) +
          (r.warnings.isEmpty ? '' : '\n${r.warnings.join('\n')}'));
      setState(() {
        _file = null;
        _info = null;
        _restorePassphrase.clear();
      });
    } catch (e) {
      _say(e is BackupException && e.problem == BackupProblem.cancelled ? tr('Stopped. What was put in before stays.') : tr('The restore failed: {error}', {'error': _why(e)}),
          failed: !(e is BackupException && e.problem == BackupProblem.cancelled));
    } finally {
      if (mounted) setState(() => _step = _Step.idle);
    }
  }

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13);
    final scheme = Theme.of(context).colorScheme;
    final busy = _step == _Step.running;
    final counts = (_info?['counts'] as Map?)?.cast<String, Object?>();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Backing up the whole library', style: PaperSection.style(context)),
      const SizedBox(height: 8),
      Text(
        'One file with every note (also the ones in the trash), your folders, tags, tasks, calendars, flashcards, reminders, saved graphs, '
        'templates, automations and settings. Locked notes stay locked: they are in it sealed, as they are on this device. Passwords, keys '
        'and the pairing of your devices are not in it. To keep it safe somewhere else, seal it with a passphrase (there is no way to open '
        'it without the passphrase).',
        style: muted,
      ),
      const SizedBox(height: 12),
      Row(children: [
        Switch.adaptive(key: const ValueKey('backup-seal'), value: _seal, onChanged: busy ? null : (v) => setState(() => _seal = v)),
        const SizedBox(width: 8),
        const Expanded(child: Text('Seal it with a passphrase')),
      ]),
      if (_seal)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: TextField(
            key: const ValueKey('backup-passphrase'),
            controller: _passphrase,
            obscureText: true,
            enableSuggestions: false,
            autocorrect: false,
            enabled: !busy,
            decoration: InputDecoration(labelText: tr('Passphrase')),
          ),
        ),
      const SizedBox(height: 12),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: FilledButton.icon(
          key: const ValueKey('backup-now'),
          onPressed: busy ? null : _backUp,
          icon: const Icon(Symbols.backup, size: 18),
          label: const Text('Back up now'),
        ),
      ),
      const SizedBox(height: 20),
      Text('Restoring from a backup', style: PaperSection.style(context)),
      const SizedBox(height: 8),
      Text('Choose a backup file. Nothing is changed until you have looked at what is in it and said yes.', style: muted),
      const SizedBox(height: 12),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: OutlinedButton.icon(
          key: const ValueKey('restore-choose'),
          onPressed: busy ? null : _choose,
          icon: const Icon(Symbols.restore_page, size: 18),
          label: const Text('Restore from a backup...'),
        ),
      ),
      if (_file != null) ...[
        const SizedBox(height: 12),
        Text.verbatim(_file!, style: muted),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: TextField(
              key: const ValueKey('restore-passphrase'),
              controller: _restorePassphrase,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              enabled: !busy,
              decoration: InputDecoration(labelText: tr('Passphrase (if it is sealed)')),
              onSubmitted: (_) => _look(),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(key: const ValueKey('restore-look'), onPressed: busy ? null : _look, child: const Text('Look inside')),
        ]),
      ],
      if (_info != null && counts != null) ...[
        const SizedBox(height: 12),
        PaperPanel(
          tinted: true,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.verbatim(tr('Made {when}', {'when': _when(_info!['createdAt'])})),
            const SizedBox(height: 4),
            Text.verbatim(tr('{n} notes, {locked} of them locked', {'n': counts['notes'] ?? 0, 'locked': counts['lockedNotes'] ?? 0}), style: muted),
          ]),
        ),
        const SizedBox(height: 12),
        SegmentedButton<RestoreMode>(
          key: const ValueKey('restore-mode'),
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: RestoreMode.merge, label: Text.verbatim(tr('Merge into this library'))),
            ButtonSegment(value: RestoreMode.empty, label: Text.verbatim(tr('Into an empty library'))),
          ],
          selected: {_mode},
          onSelectionChanged: busy ? null : (s) => setState(() => _mode = s.single),
        ),
        const SizedBox(height: 8),
        Text(
          _mode == RestoreMode.merge
              ? 'A note that is here already keeps its newer version; the older one is kept as a copy next to it. Other entries are added, and the newer one wins. Nothing here is deleted.'
              : 'Only works when this library has no notes (a new installation). Nothing is changed otherwise.',
          style: muted,
        ),
        const SizedBox(height: 12),
        if (_step == _Step.confirm)
          PaperPanel(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.verbatim(
                  _mode == RestoreMode.merge
                      ? tr('Merge {n} notes from this backup into your library? Newer versions win, the others are kept as copies.', {'n': counts['notes'] ?? 0})
                      : tr('Put {n} notes from this backup into this empty library?', {'n': counts['notes'] ?? 0}),
                  style: TextStyle(color: scheme.error)),
              const SizedBox(height: 12),
              Wrap(spacing: 8, children: [
                FilledButton(key: const ValueKey('restore-confirm'), onPressed: _restore, child: const Text('Yes, restore')),
                TextButton(key: const ValueKey('restore-back'), onPressed: () => setState(() => _step = _Step.idle), child: const Text('Not now')),
              ]),
            ]),
          )
        else
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton(key: const ValueKey('restore-start'), onPressed: busy ? null : () => setState(() => _step = _Step.confirm), child: const Text('Restore...')),
          ),
      ],
      if (busy) ...[
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: LinearProgressIndicator(key: const ValueKey('backup-progress'), value: _progress == null || _progress!.total == 0 ? null : _progress!.done / _progress!.total)),
          const SizedBox(width: 12),
          TextButton(key: const ValueKey('backup-cancel'), onPressed: () => _cancel?.cancel(), child: const Text('Stop')),
        ]),
        if (_progress != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text.verbatim(_progress!.what, style: muted, maxLines: 1, overflow: TextOverflow.ellipsis)),
      ],
      if (_message != null) ...[
        const SizedBox(height: 12),
        Text.verbatim(_message!, key: const ValueKey('backup-message'), style: TextStyle(color: _failed ? scheme.error : scheme.onSurface)),
      ],
      const SizedBox(height: Paper.gapS),
    ]);
  }

  static String _when(Object? iso) {
    final t = DateTime.tryParse('$iso')?.toLocal();
    if (t == null) return '';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }
}
