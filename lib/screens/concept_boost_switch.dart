import 'package:flutter/material.dart' hide Text;

import '../ai/note_knowledge.dart';
import '../data/settings_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';

/// Whether the assistant follows the relations between the concepts of the notes (see [conceptBoostSetting]).
class ConceptBoostSwitch extends StatefulWidget {
  final SettingsRepository settings;

  const ConceptBoostSwitch({super.key, required this.settings});

  @override
  State<ConceptBoostSwitch> createState() => _ConceptBoostSwitchState();
}

class _ConceptBoostSwitchState extends State<ConceptBoostSwitch> {
  bool _on = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final on = await widget.settings.get(conceptBoostSetting) != '0';
    if (mounted) setState(() => _on = on);
  }

  @override
  Widget build(BuildContext context) => SwitchListTile.adaptive(
        key: const ValueKey('assistant-follow-concepts'),
        contentPadding: EdgeInsets.zero,
        title: Text(tr('Let the assistant follow connections between concepts')),
        subtitle: Text(tr('When you ask how things are connected, it also looks in the notes that your graph of concepts links to them. Without such a graph this changes nothing.')),
        value: _on,
        onChanged: (on) {
          setState(() => _on = on);
          widget.settings.set(conceptBoostSetting, on ? '1' : '0');
        },
      );
}
