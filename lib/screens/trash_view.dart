import 'package:material_symbols_icons/symbols.dart';
import 'dart:async';

import 'package:flutter/material.dart' hide Text;

import '../data/live_query.dart';
import '../data/repo_changes.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/motion.dart';
import '../style/platform_dialog.dart';

/// The notes that were thrown away: they can be brought back, or deleted for good. What stays for [NoteRepository.purgeTrash]'s time is removed on its own.
class TrashView extends StatefulWidget {
  final NoteRepository repository;

  /// Told when notes were brought back or deleted for good (a list that shows the notes, or counts them, looks again).
  final VoidCallback? onChanged;

  const TrashView({super.key, required this.repository, this.onChanged});

  @override
  State<TrashView> createState() => _TrashViewState();
}

class _TrashViewState extends State<TrashView> {
  List<TrashedNote>? _notes;

  /// How many days a note stays (0: never emptied by itself), and what is typed in the search box.
  int _keepDays = 30;
  String _query = '';

  /// Loads again when a note is put in the trash, brought back or deleted elsewhere (an agent, a sync).
  late final LiveQuery<void> _live = LiveQuery<void>(query: _load, onResult: (_) {}, relevant: LiveQuery.ofKinds(const {RepoKind.note}));

  @override
  void initState() {
    super.initState();
    _load();
    widget.repository.trashKeepDays().then((d) {
      if (mounted) setState(() => _keepDays = d);
    });
    _live.start(runNow: false);
  }

  @override
  void dispose() {
    _live.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final notes = await widget.repository.listTrash();
    if (mounted) setState(() => _notes = notes);
  }

  Future<bool> _ask(String title, String body, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => PlatformAlertDialog(
          title: Text.verbatim(title),
          content: Text.verbatim(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(key: const ValueKey('trash-confirm'), onPressed: () => Navigator.pop(context, true), child: Text.verbatim(action)),
          ],
        ),
      ) ==
      true;

  Future<void> _forever(TrashedNote n) async {
    if (!await _ask(tr('Delete for good?'), tr('"{title}" and all its annotations will be deleted. This cannot be undone.', {'title': n.shownTitle}), tr('Delete'))) return;
    await widget.repository.deleteNote(n.id);
    await _load();
    widget.onChanged?.call();
  }

  Future<void> _empty() async {
    if (!await _ask(tr('Empty the trash?'), tr('All notes in the trash will be deleted for good. This cannot be undone.'), tr('Empty'))) return;
    await widget.repository.purgeTrash(keep: null);
    await _load();
    widget.onChanged?.call();
  }

  Future<void> _restoreAll() async {
    final all = _notes ?? const <TrashedNote>[];
    if (all.isEmpty) return;
    if (!await _ask(tr('Restore all?'), trCount(all.length, 'The note in the trash goes back to your notes.', 'All {n} notes in the trash go back to your notes.'), tr('Restore all'))) return;
    for (final n in all) {
      await widget.repository.restoreNote(n.id);
    }
    await _load();
    widget.onChanged?.call();
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text.verbatim(trCount(all.length, '1 note restored', '{n} notes restored'))));
    }
  }

  /// When the note was deleted and how long it stays (the trash that is never emptied by itself says so).
  String _status(TrashedNote n) {
    final date = MaterialLocalizations.of(context).formatMediumDate(n.deletedAt);
    final deleted = tr('Deleted {date}', {'date': date});
    if (_keepDays == 0) return deleted;
    final days = _keepDays - DateTime.now().difference(n.deletedAt).inDays;
    return '$deleted  -  ${days <= 0 ? tr('removed soon') : trCount(days, '{n} day left', '{n} days left')}';
  }

  @override
  Widget build(BuildContext context) {
    final notes = _notes;
    final q = _query.trim().toLowerCase();
    final shown = notes == null ? const <TrashedNote>[] : [for (final n in notes) if (q.isEmpty || n.shownTitle.toLowerCase().contains(q)) n];
    final buttonStyle = TextButton.styleFrom(minimumSize: const Size(44, 44));
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Scaffold(
      appBar: AppBar(title: const Text('Trash')),
      body: notes == null
          ? const Center(child: CircularProgressIndicator.adaptive())
          : notes.isEmpty
              ? Appear(
                  rise: 0,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text.verbatim(
                        _keepDays == 0
                            ? tr('The trash is empty. Deleted notes stay here until you empty the trash.')
                            : tr('The trash is empty. Deleted notes stay here for {n} days.', {'n': '$_keepDays'}),
                        textAlign: TextAlign.center,
                        style: muted,
                      ),
                    ),
                  ),
                )
              : Appear(
                  rise: 0,
                  child: Column(children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: TextField(
                        key: const ValueKey('trash-search'),
                        decoration: InputDecoration(prefixIcon: const Icon(Symbols.search), hintText: tr('Search the trash'), isDense: true),
                        onChanged: (v) => setState(() => _query = v),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: Wrap(children: [
                          TextButton.icon(key: const ValueKey('trash-restore-all'), style: buttonStyle, onPressed: _restoreAll, icon: const Icon(Symbols.restore), label: const Text('Restore all')),
                          TextButton.icon(key: const ValueKey('trash-empty'), style: buttonStyle, onPressed: _empty, icon: const Icon(Symbols.delete_forever), label: const Text('Empty the trash')),
                        ]),
                      ),
                    ),
                    Expanded(
                      child: shown.isEmpty
                          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text.verbatim(tr('No note in the trash matches "{q}".', {'q': _query.trim()}), textAlign: TextAlign.center, style: muted)))
                          : ListView.builder(
                              itemCount: shown.length,
                              itemBuilder: (context, i) {
                                final n = shown[i];
                                return ListTile(
                                  key: ValueKey('trashed-${n.id}'),
                                  leading: Icon(n.lockMode != 0 ? Symbols.lock : (n.isPdf ? Symbols.picture_as_pdf : Symbols.description)),
                                  title: Text.verbatim(n.shownTitle),
                                  subtitle: Text.verbatim(_status(n)),
                                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                                    IconButton(
                                      key: ValueKey('restore-${n.id}'),
                                      tooltip: tr('Restore'),
                                      icon: const Icon(Symbols.restore),
                                      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                                      onPressed: () async {
                                        await widget.repository.restoreNote(n.id);
                                        await _load();
                                        widget.onChanged?.call();
                                      },
                                    ),
                                    IconButton(
                                      key: ValueKey('forever-${n.id}'),
                                      tooltip: tr('Delete for good'),
                                      icon: const Icon(Symbols.delete_forever),
                                      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                                      onPressed: () => _forever(n),
                                    ),
                                  ]),
                                );
                              },
                            ),
                    ),
                  ]),
                ),
    );
  }
}
