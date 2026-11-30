import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';

import '../util/error_log.dart';

import '../widgets/paper.dart';
import '../l10n/text.dart';
import '../widgets/notation_logo.dart';
import '../l10n/language.dart';
import '../app_version.dart';
import 'lookup_panel.dart' show openInBrowser;

/// Where the privacy policy is read (docs/privacy.md). Once the website serves it, point this at that page and use the same address
/// in the store listings.
final privacyPolicyUrl = Uri.parse('https://github.com/nfa04/notation/blob/main/docs/privacy.md');

/// Settings: what the app is built from, with the page of the licences of all of it.
class AboutSettings extends StatelessWidget {
  const AboutSettings({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('About', style: PaperSection.style(context)),
      const SizedBox(height: 6),
      if (appVersion.name.isNotEmpty) ...[
        Text.verbatim(tr('Version {v}', {'v': appVersion.build.isEmpty ? appVersion.name : '${appVersion.name} (${appVersion.build})'}), key: const ValueKey('about-version')),
        const SizedBox(height: 6),
      ],
      Text(
        'Notation is built with open-source software and fonts; their licences are listed on the page below. '
        'The models and dictionaries that are downloaded on request name their licence where you turn them on.',
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13),
      ),
      const SizedBox(height: 10),
      OutlinedButton.icon(
        key: const ValueKey('about-licences'),
        icon: const Icon(Symbols.description),
        label: Text('Open-source licences'),
        onPressed: () => showLicensePage(context: context, applicationName: 'Notation', applicationVersion: appVersion.name.isEmpty ? null : appVersion.name,
            applicationIcon: const Padding(
              padding: EdgeInsets.all(8),
              child: NotationLogo(size: 56),
            ), applicationLegalese: '© 2026 Noel Aeby'),
      ),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        key: const ValueKey('about-privacy'),
        icon: const Icon(Symbols.privacy_tip),
        label: Text('Privacy policy'),
        onPressed: () => openInBrowser(privacyPolicyUrl),
      ),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        key: const ValueKey('about-diagnostics'),
        icon: const Icon(Symbols.content_copy),
        label: Text('Copy diagnostics'),
        onPressed: () async {
          final messenger = ScaffoldMessenger.maybeOf(context);
          await Clipboard.setData(ClipboardData(text: await ErrorLog.instance.diagnostics()));
          messenger?.showSnackBar(SnackBar(content: Text('Copied')));
        },
      ),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        key: const ValueKey('about-clear-log'),
        icon: const Icon(Symbols.delete),
        label: Text('Clear the log'),
        onPressed: () async {
          final messenger = ScaffoldMessenger.maybeOf(context);
          await ErrorLog.instance.clear();
          messenger?.showSnackBar(SnackBar(content: Text('The log was cleared.')));
        },
      ),
    ]);
  }
}
