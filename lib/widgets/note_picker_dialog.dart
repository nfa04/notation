import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart' hide Text;

import 'package:notation_content/data/note_data.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/platform_dialog.dart';

/// Asks which note, from a list that can be narrowed by typing. Returns the id.
class NotePickerDialog extends StatefulWidget {
  final List<NoteSummary> notes;
  final String title;

  /// With a set, several notes are chosen (those of it at the start) and the dialog gives back a set of ids; without, one tap picks one.
  final Set<String>? chosen;
  const NotePickerDialog({super.key, required this.notes, this.title = 'Open beside this note', this.chosen});

  @override
  State<NotePickerDialog> createState() => _NotePickerDialogState();
}

class _NotePickerDialogState extends State<NotePickerDialog> {
  String _query = '';
  late final Set<String> _chosen = {...?widget.chosen};

  void _toggle(String id) => setState(() => _chosen.contains(id) ? _chosen.remove(id) : _chosen.add(id));

  @override
  Widget build(BuildContext context) {
    final shown = [
      for (final n in widget.notes)
        if (_query.isEmpty || n.title.toLowerCase().contains(_query.toLowerCase())) n,
    ];
    return PlatformAlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        height: 420,
        child: Column(children: [
          TextField(
            key: const ValueKey('note-picker-search'),
            autofocus: true,
            decoration: InputDecoration(prefixIcon: const Icon(Symbols.search), hintText: tr('Find a note'), border: const OutlineInputBorder(), isDense: true),
            onChanged: (v) => setState(() => _query = v),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: shown.isEmpty
                ? const Center(child: Text('No notes.'))
                : ListView(children: [
                    for (final n in shown)
                      ListTile(
                        key: ValueKey('pick-note-${n.id}'),
                        dense: true,
                        leading: Icon(n.locked ? Symbols.lock_outline : (n.isPdf ? Symbols.picture_as_pdf : Symbols.note_alt)),
                        title: Text.verbatim(n.shownTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: widget.chosen == null ? null : Checkbox(value: _chosen.contains(n.id), onChanged: (_) => _toggle(n.id)),
                        selected: widget.chosen != null && _chosen.contains(n.id),
                        onTap: () => widget.chosen == null ? Navigator.pop(context, n.id) : _toggle(n.id),
                      ),
                  ]),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        if (widget.chosen != null) FilledButton(key: const ValueKey('note-picker-done'), onPressed: () => Navigator.pop(context, _chosen), child: const Text('Done')),
      ],
    );
  }
}
