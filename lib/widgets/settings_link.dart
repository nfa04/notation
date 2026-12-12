import 'package:flutter/material.dart' hide Text;

import '../l10n/language.dart';
import '../l10n/text.dart';

/// How a link in a hint reaches the Settings: the window (see `main_shell.dart`) sets [open] while it is on screen; it turns the
/// Settings to the tab named by its label ("AI and models", "Sync and sharing", ...). Without a window (a test, a dialog of its own)
/// the link does nothing.
class SettingsLinks {
  static void Function(String tab)? open;
}

/// A small text button that opens the Settings at [tab], for the hints that say "see Settings".
class SettingsLink extends StatelessWidget {
  /// The label of the settings tab, e.g. `AI and models`.
  final String tab;

  /// What the button says; defaults to "Open the settings".
  final String? label;

  const SettingsLink({super.key, required this.tab, this.label});

  @override
  Widget build(BuildContext context) => TextButton(
        key: ValueKey('settings-link-$tab'),
        style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4), minimumSize: const Size(0, 32), tapTargetSize: MaterialTapTargetSize.shrinkWrap),
        onPressed: () {
          // (a hint in a dialog or a pushed page leaves it first, so that the Settings are what is on screen)
          Navigator.of(context).popUntil((r) => r.isFirst);
          SettingsLinks.open?.call(tab);
        },
        child: Text.verbatim(label ?? tr('Open the settings')),
      );
}
