import 'package:material_symbols_icons/symbols.dart';
import 'dart:async';

import 'package:flutter/material.dart' hide Text;

import '../data/live_query.dart';
import '../data/repo_changes.dart';
import '../data/note_data.dart';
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

  /// Loads again when a note is put in the trash, brought back or deleted elsewhere (an agent, a sync).
  late final LiveQuery<void> _live = LiveQuery<void>(query: _load, onResult: (_) {}, relevant: LiveQuery.ofKinds(const {RepoKind.note}));

  @override
  void initState() {
    super.initState();
    _load();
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

  static String _left(DateTime deleted) {
    final days = 30 - DateTime.now().difference(deleted).inDays;
    return days <= 0 ? tr('removed soon') : trCount(days, '{n} day left', '{n} days left');
  }

  @override
  Widget build(BuildContext context) {
    final notes = _notes;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Trash'),
        actions: [
          if (notes != null && notes.isNotEmpty)
            TextButton.icon(key: const ValueKey('trash-empty'), onPressed: _empty, icon: const Icon(Symbols.delete_forever), label: const Text('Empty the trash')),
        ],
      ),
      body: notes == null
          ? const Center(child: CircularProgressIndicator.adaptive())
          : notes.isEmpty
              ? const Appear(rise: 0, child: Center(child: Text('The trash is empty. Deleted notes stay here for 30 days.')))
              : Appear(rise: 0, child: ListView(children: [
                  for (final n in notes)
                    ListTile(
                      key: ValueKey('trashed-${n.id}'),
                      leading: Icon(n.lockMode != 0 ? Symbols.lock : (n.isPdf ? Symbols.picture_as_pdf : Symbols.description)),
                      title: Text.verbatim(n.shownTitle),
                      subtitle: Text.verbatim(_left(n.deletedAt)),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(
                          key: ValueKey('restore-${n.id}'),
                          tooltip: tr('Restore'),
                          icon: const Icon(Symbols.restore),
                          onPressed: () async {
                            await widget.repository.restoreNote(n.id);
                            await _load();
                            widget.onChanged?.call();
                          },
                        ),
                        IconButton(key: ValueKey('forever-${n.id}'), tooltip: tr('Delete for good'), icon: const Icon(Symbols.delete_forever), onPressed: () => _forever(n)),
                      ]),
                    ),
                ])),
    );
  }
}
