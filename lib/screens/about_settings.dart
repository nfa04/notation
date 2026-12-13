import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart' hide Text;
import 'advanced_section.dart';
import 'package:flutter/services.dart';
import 'dart:io' show File;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../util/error_log.dart';

import '../widgets/paper.dart';
import '../l10n/text.dart';
import '../widgets/notation_logo.dart';
import '../l10n/language.dart';
import '../app_version.dart';
import '../util/update_check.dart';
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
      const _UpdateCheckSetting(),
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
      const CrashLogSetting(),
      AdvancedSection(children: [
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
      ]),
    ]);
  }
}

/// "Check for new versions" and what it found. Nothing at all in a store build or in the browser (see [updateCheckExists]).
class _UpdateCheckSetting extends StatelessWidget {
  const _UpdateCheckSetting();

  @override
  Widget build(BuildContext context) {
    final check = UpdateCheck.instance;
    if (check == null || !check.exists) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: check,
      builder: (context, _) {
        final newer = check.newer;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SwitchListTile.adaptive(
            key: const ValueKey('about-update-check'),
            contentPadding: EdgeInsets.zero,
            title: Text('Check for new versions'),
            subtitle: Text('Once a day, the app asks GitHub which version is the newest. Nothing else is sent. Off unless you turn it on.'),
            value: check.on,
            onChanged: check.setOn,
          ),
          if (newer != null)
            Row(children: [
              Flexible(child: Text.verbatim(tr('Version {v} is available', {'v': newer.version}), key: const ValueKey('about-update-available'))),
              TextButton(key: const ValueKey('about-update-open'), onPressed: () => openInBrowser(newer.url), child: Text('Open the release page')),
            ]),
          const SizedBox(height: 6),
        ]);
      },
    );
  }
}

/// "Keep a crash log on this device": on unless switched off (an error_log.disabled file turns it off). What it holds can be looked at, shared by the person themselves, and cleared;
/// nothing is ever sent by the app (see [ErrorLog]).
class CrashLogSetting extends StatefulWidget {
  /// The log shown (the app's own by default).
  final ErrorLog? log;

  const CrashLogSetting({super.key, this.log});

  @override
  State<CrashLogSetting> createState() => _CrashLogSettingState();
}

class _CrashLogSettingState extends State<CrashLogSetting> {
  ErrorLog get _log => widget.log ?? ErrorLog.instance;

  Future<void> _set(bool on) async {
    await _log.setEnabled(on);
    if (mounted) setState(() {});
  }

  Future<void> _share(String report) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final file = File(p.join((await getTemporaryDirectory()).path, 'notation-crash-report.txt'));
      await file.writeAsString(report, flush: true);
      await SharePlus.instance.share(ShareParams(files: [XFile(file.path, mimeType: 'text/plain')], subject: tr('Notation crash report')));
    } catch (_) {
      // (no way to share a file here: the text goes to the clipboard, to be pasted where it is wanted)
      await Clipboard.setData(ClipboardData(text: report));
      messenger?.showSnackBar(SnackBar(content: Text('Copied')));
    }
  }

  Future<void> _show() async {
    final report = await _log.diagnostics();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Crash log'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(child: SelectableText(report, key: const ValueKey('crash-log-text'), style: Theme.of(context).textTheme.bodySmall?.copyWith(fontFamily: 'monospace'))),
        ),
        actions: [
          TextButton(
            key: const ValueKey('crash-log-clear'),
            onPressed: () async {
              await _log.clear();
              if (context.mounted) Navigator.pop(context);
            },
            child: Text('Clear'),
          ),
          TextButton(key: const ValueKey('crash-log-share'), onPressed: () => _share(report), child: Text('Share report')),
          TextButton(onPressed: () => Navigator.pop(context), child: Text('Close')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SwitchListTile.adaptive(
        key: const ValueKey('about-crash-log'),
        contentPadding: EdgeInsets.zero,
        title: Text('Keep a crash log on this device'),
        subtitle: Text('When something goes wrong, a short note (time, version, the error and where it happened, never what your notes say) is kept in a small file here. Nothing is sent anywhere. You can turn it off here.'),
        value: _log.enabled,
        onChanged: _set,
      ),
      if (_log.enabled)
        OutlinedButton.icon(
          key: const ValueKey('about-crash-log-show'),
          icon: const Icon(Symbols.bug_report),
          label: Text('Crash log'),
          onPressed: _show,
        ),
    ]);
  }
}
