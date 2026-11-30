import 'package:flutter/material.dart' hide Text;

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../screens/lookup_panel.dart' show openInBrowser;
import '../style/paper_tokens.dart';
import '../util/update_check.dart';
import 'paper.dart';

/// A small note on the dashboard, once for each new version (see [UpdateCheck]): it says a newer version is out, opens its release page,
/// and goes away for good for that version when dismissed. Nothing shows when the check is off, none exists, or the app is up to date.
class UpdateNotice extends StatelessWidget {
  final UpdateCheck? check;
  const UpdateNotice({super.key, this.check});

  @override
  Widget build(BuildContext context) {
    final check = this.check ?? UpdateCheck.instance;
    if (check == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: check,
      builder: (context, _) {
        final newer = check.noticeVisible ? check.newer : null;
        if (newer == null) return const SizedBox.shrink();
        return PaperPanel(
          key: const ValueKey('update-notice'),
          margin: const EdgeInsets.only(bottom: Paper.gapL),
          padding: const EdgeInsets.symmetric(horizontal: Paper.gapL, vertical: Paper.gapM),
          child: Wrap(
            spacing: Paper.gapM,
            runSpacing: Paper.gapS,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text.verbatim(tr('Version {v} is available', {'v': newer.version})),
              TextButton(key: const ValueKey('update-notice-open'), onPressed: () => openInBrowser(newer.url), child: Text('Open the release page')),
              TextButton(key: const ValueKey('update-notice-dismiss'), onPressed: check.dismissNotice, child: Text('Dismiss')),
            ],
          ),
        );
      },
    );
  }
}
