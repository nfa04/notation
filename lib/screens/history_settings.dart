import 'package:flutter/material.dart' hide Text;

import '../history/note_history.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../widgets/paper.dart';
import 'model_disk_use.dart' show byteSizeText;

/// How much room the versions of all notes may take together, and what they take now.
class HistorySettings extends StatefulWidget {
  final NoteHistory history;
  const HistorySettings({super.key, required this.history});

  @override
  State<HistorySettings> createState() => _HistorySettingsState();
}

class _HistorySettingsState extends State<HistorySettings> {
  ({int total, int? budget, bool manualOverBudget})? _usage;

  @override
  void initState() {
    super.initState();
    widget.history.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    widget.history.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final usage = await widget.history.usage();
    if (mounted) setState(() => _usage = usage);
  }

  static String _choice(int? mb) => mb == null ? tr('No limit') : (mb < 1024 ? tr('{n} MB', {'n': mb}) : tr('{n} GB', {'n': mb ~/ 1024}));

  @override
  Widget build(BuildContext context) {
    final usage = _usage;
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13);
    final selected = usage == null ? NoteHistory.defaultBudgetMb : (usage.budget == null ? null : usage.budget! ~/ (1 << 20));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Room for earlier versions', style: PaperSection.style(context)),
      const SizedBox(height: 8),
      Text(
        'The most the earlier versions of all notes may take together. Over it, the oldest versions the app made are removed first (the newest of each note stays). The versions you saved are never removed.',
        style: muted,
      ),
      const SizedBox(height: 10),
      DropdownMenu<int?>(
        key: ValueKey('history-budget-$selected'),
        initialSelection: selected,
        onSelected: (mb) async {
          await widget.history.setBudget(mb);
          await _load();
        },
        dropdownMenuEntries: [for (final mb in NoteHistory.budgetChoices) DropdownMenuEntry(value: mb, label: _choice(mb))],
      ),
      const SizedBox(height: 8),
      if (usage != null) Text.verbatim(tr('Earlier versions take {size} now.', {'size': byteSizeText(usage.total)}), style: muted),
      if (usage != null && usage.manualOverBudget && usage.budget != null)
        Text.verbatim(tr('Saved versions take {size}, more than the limit of {limit}. Delete some you no longer need.', {'size': byteSizeText(usage.total), 'limit': byteSizeText(usage.budget!)}), style: muted),
    ]);
  }
}
