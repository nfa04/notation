import 'package:flutter/material.dart' hide Text;

import '../ai/note_knowledge.dart';
import '../data/note_repository.dart';
import '../graph/echo_prefs.dart';
import '../l10n/language.dart' show tr;
import '../l10n/text.dart';

/// Settings: "Notes that say the same" - how close a note has to be, how many are named, how long the writing rests first, and
/// whether notes are found by shared words, by meaning, or both. Counts at the next look.
class EchoSettings extends StatefulWidget {
  final NoteRepository repository;

  /// When given, the settings tell how far the notes have been read for matches.
  final NoteKnowledge? knowledge;

  const EchoSettings({super.key, required this.repository, this.knowledge});

  @override
  State<EchoSettings> createState() => _EchoSettingsState();
}

class _EchoSettingsState extends State<EchoSettings> {
  EchoPrefs _prefs = EchoPrefs.standard;

  @override
  void initState() {
    super.initState();
    widget.repository.settings.get(EchoPrefs.settingKey).then((v) {
      if (mounted) setState(() => _prefs = EchoPrefs.parse(v));
    });
  }

  void _save(EchoPrefs p) {
    setState(() => _prefs = p);
    widget.repository.settings.set(EchoPrefs.settingKey, p.encode());
  }

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).textTheme.bodySmall!.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Notes that say the same'),
      const SizedBox(height: 4),
      Text('While you write, other notes about the same thing are named. Choose how readily.', style: muted),
      const SizedBox(height: 8),
      Text('How alike a note must be', style: Theme.of(context).textTheme.titleSmall),
      Slider.adaptive(
        key: const ValueKey('echo-similar'),
        value: _prefs.similarFrom,
        min: EchoPrefs.minSimilar,
        max: EchoPrefs.maxSimilar,
        divisions: 12,
        onChanged: (v) => _save(_prefs.copyWith(similarFrom: v)),
      ),
      Row(children: [
        Text('More notes, looser', style: muted),
        const Spacer(),
        Text('Fewer, closer', style: muted),
      ]),
      const SizedBox(height: 8),
      Text('Most notes named', style: Theme.of(context).textTheme.titleSmall),
      Slider.adaptive(
        key: const ValueKey('echo-max'),
        value: _prefs.max.toDouble(),
        min: 1,
        max: 5,
        divisions: 4,
        label: '${_prefs.max}',
        onChanged: (v) => _save(_prefs.copyWith(max: v.round())),
      ),
      Text('Wait after writing', style: Theme.of(context).textTheme.titleSmall),
      Slider.adaptive(
        key: const ValueKey('echo-delay'),
        value: _prefs.delayMs.toDouble(),
        min: 500,
        max: 5000,
        divisions: 9,
        label: '${(_prefs.delayMs / 1000).toStringAsFixed(1)} s',
        onChanged: (v) => _save(_prefs.copyWith(delayMs: v.round())),
      ),
      SwitchListTile.adaptive(
        key: const ValueKey('echo-words'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Notes with the same words'),
        subtitle: Text('Needs the graph view to have been made.', style: muted),
        value: _prefs.words,
        onChanged: (v) => _save(_prefs.copyWith(words: v)),
      ),
      SwitchListTile.adaptive(
        key: const ValueKey('echo-meaning'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Notes that say it in other words'),
        subtitle: Text('Needs the sentence model.', style: muted),
        value: _prefs.meaning,
        onChanged: (v) => _save(_prefs.copyWith(meaning: v)),
      ),
      SwitchListTile.adaptive(
        key: const ValueKey('echo-skip-linked'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Leave out notes already linked'),
        subtitle: Text('A note the text on the screen links to is not named again.', style: muted),
        value: _prefs.skipLinked,
        onChanged: (v) => _save(_prefs.copyWith(skipLinked: v)),
      ),
      if (widget.knowledge != null)
        ValueListenableBuilder<({int done, int total})>(
          valueListenable: widget.knowledge!.indexProgress,
          builder: (context, p, _) => p.total == 0 || p.done >= p.total ? const SizedBox.shrink() : Text(tr('Reading notes for matches: {done} of {total}', {'done': '${p.done}', 'total': '${p.total}'}), style: muted),
        ),
    ]);
  }
}
