import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';

import '../l10n/text.dart';
import '../screens/lookup_panel.dart' show openInBrowser;
import '../style/paper_tokens.dart';
import '../util/error_log.dart';
import 'paper.dart';

/// A quiet note above the page after a run that ended unexpectedly (see [ErrorLog.pendingReport]): the person may look at the report,
/// change it and send it, or dismiss the note. The app sends nothing itself.
class CrashBanner extends StatefulWidget {
  final ErrorLog log;
  const CrashBanner({super.key, required this.log});

  @override
  State<CrashBanner> createState() => _CrashBannerState();
}

class _CrashBannerState extends State<CrashBanner> {
  @override
  Widget build(BuildContext context) {
    final report = widget.log.pendingReport;
    if (report == null) return const SizedBox.shrink();
    return SafeArea(child: Material(color: Theme.of(context).colorScheme.surface, child: Padding(
      padding: const EdgeInsets.all(Paper.gapM),
      child: PaperPanel(
        key: const ValueKey('crash-banner'),
        padding: const EdgeInsets.symmetric(horizontal: Paper.gapL, vertical: Paper.gapM),
        child: Wrap(
          spacing: Paper.gapM,
          runSpacing: Paper.gapS,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('Notation closed unexpectedly last time.'),
            TextButton(key: const ValueKey('crash-send'), onPressed: () => showCrashReport(context, report), child: Text('Send report')),
            TextButton(
              key: const ValueKey('crash-dismiss'),
              onPressed: () {
                widget.log.dismiss();
                setState(() {});
              },
              child: Text('Dismiss'),
            ),
          ],
        ),
      ),
    )));
  }
}

/// The report in a field that can be edited (anything can be taken out), and the two ways to pass it on.
Future<void> showCrashReport(BuildContext context, String report) => showDialog<void>(context: context, builder: (context) => _ReportDialog(report));

class _ReportDialog extends StatefulWidget {
  final String report;
  const _ReportDialog(this.report);

  @override
  State<_ReportDialog> createState() => _ReportDialogState();
}

class _ReportDialogState extends State<_ReportDialog> {
  late final controller = TextEditingController(text: widget.report);

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
      title: Text('Send report'),
      content: SizedBox(
        width: 560,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('This is what would be sent. Nothing leaves your device until you choose; take out anything you do not want to share.'),
          const SizedBox(height: Paper.gapM),
          Flexible(
            child: TextField(
              key: const ValueKey('crash-report-text'),
              controller: controller,
              maxLines: 12,
              minLines: 6,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              decoration: const InputDecoration(border: OutlineInputBorder()),
            ),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancel')),
        TextButton(
          key: const ValueKey('crash-copy'),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: controller.text));
            if (context.mounted) Navigator.pop(context);
          },
          child: Text('Copy'),
        ),
        FilledButton(
          key: const ValueKey('crash-issue'),
          onPressed: () async {
            await openInBrowser(ErrorLog.issueUrl('Closed unexpectedly', controller.text));
            if (context.mounted) Navigator.pop(context);
          },
          child: Text('Open a GitHub issue'),
        ),
      ],
    );
}
