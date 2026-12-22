import 'package:flutter/material.dart' hide Text;

import '../data/note_repository.dart';
import '../l10n/language.dart' show tr;
import '../l10n/text.dart';
import '../margin/margin_marks.dart';
import '../margin/margin_prefs.dart';

/// Settings: "The margin" - whether the marks beside the pages are shown, each kind of mark on its own, and the quiet preset (only the
/// marks that need a look). Kept per device; open notes take it up at once.
class MarginSettings extends StatefulWidget {
  final NoteRepository repository;

  const MarginSettings({super.key, required this.repository});

  @override
  State<MarginSettings> createState() => _MarginSettingsState();
}

class _MarginSettingsState extends State<MarginSettings> {
  MarginPrefs _prefs = MarginPrefs.standard;

  @override
  void initState() {
    super.initState();
    widget.repository.settings.get(MarginPrefs.settingKey).then((v) {
      if (mounted) setState(() => _prefs = MarginPrefs.parse(v));
    });
  }

  void _save(MarginPrefs p) {
    setState(() => _prefs = p);
    widget.repository.settings.set(MarginPrefs.settingKey, p.encode()).then((_) => widget.repository.settings.announceChanged(MarginPrefs.settingKey));
  }

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).textTheme.bodySmall!.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('The margin'),
      const SizedBox(height: 4),
      Text('Marks beside the pages: what the reader was unsure of, other notes that say the same, how well you remember. Choose which are shown.', style: muted),
      SwitchListTile.adaptive(
        key: const ValueKey('margin-setting-show'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Show the margin beside the pages'),
        value: !_prefs.hidden,
        onChanged: (v) => _save(_prefs.copyWith(hidden: !v)),
      ),
      SwitchListTile.adaptive(
        key: const ValueKey('margin-setting-quiet'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Quiet margin'),
        subtitle: const Text('Only marks that need a look'),
        value: _prefs.quiet,
        onChanged: _prefs.hidden ? null : (v) => _save(_prefs.copyWith(quiet: v)),
      ),
      for (final k in marginKinds)
        SwitchListTile.adaptive(
          key: ValueKey('margin-setting-${k.id}'),
          contentPadding: EdgeInsets.zero,
          title: Text.verbatim(tr(k.label)),
          subtitle: Text.verbatim(tr(k.hint)),
          value: !_prefs.off.contains(k.id),
          onChanged: _prefs.hidden ? null : (v) => _save(_prefs.withKind(k.id, v)),
        ),
      SwitchListTile.adaptive(
        key: const ValueKey('margin-setting-band'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Recall band on the page edge'),
        subtitle: const Text('A line at the left of each page for the weakest thing on it: short dashes when weak, long dashes when fair, unbroken when strong'),
        value: _prefs.band,
        onChanged: _prefs.hidden || _prefs.off.contains('recall') ? null : (v) => _save(_prefs.copyWith(band: v)),
      ),
    ]);
  }
}
