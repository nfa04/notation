import 'package:flutter/material.dart' hide Text;

import '../ink/ink_recognizer.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../util/user_message.dart';

/// "Download (N MB)": the label of the button that installs a model in place.
String downloadLabel(DownloadableModel model) => tr('Download ({size} MB)', {'size': model.sizeMb});

/// Starts the download of [model] and says how it went in a snackbar: what a button of "needs a model" does.
Future<void> downloadModelNow(ScaffoldMessengerState messenger, DownloadableModel model) async {
  if (model.status == HandwritingStatus.installed) return;
  messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Downloading the model...')), duration: const Duration(seconds: 4)));
  try {
    await model.install();
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text.verbatim(model.status == HandwritingStatus.installed ? tr('The model is ready. Try again.') : tr('Could not download the model: {error}', {'error': model.error ?? tr('Something went wrong.')})),
    ));
  } catch (e) {
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Could not download the model: {error}', {'error': userMessage(e)}))));
  }
}

/// A feature needs [model] and it is not on the device: tells so in a snackbar with a Download button that installs it in place
/// (instead of "see Settings"). [what] is the sentence that says what is missing and why.
void showNeedsModel(BuildContext context, DownloadableModel model, String what) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(SnackBar(
    content: Text.verbatim(what),
    duration: const Duration(seconds: 10),
    action: SnackBarAction(label: downloadLabel(model), onPressed: () => downloadModelNow(messenger, model)),
  ));
}

/// The same as a card in a page or a dialog: the sentence, a Download (size) button, and the progress while it downloads; nothing once
/// the model is installed.
class NeedsModelCard extends StatelessWidget {
  final DownloadableModel model;

  /// What is missing and why, e.g. "The formula model is needed to check maths."
  final String message;

  const NeedsModelCard({super.key, required this.model, required this.message});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: model,
      builder: (context, _) {
        if (model.status == HandwritingStatus.installed) return const SizedBox.shrink();
        final downloading = model.status == HandwritingStatus.downloading;
        return Container(
          key: const ValueKey('needs-model'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.verbatim(message),
            const SizedBox(height: 8),
            if (downloading)
              Row(children: [
                Expanded(child: LinearProgressIndicator(value: model.progress > 0 ? model.progress : null)),
                const SizedBox(width: 12),
                Text.verbatim('${(model.progress * 100).round()} %'),
              ])
            else ...[
              if (model.error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text.verbatim(model.error!, style: TextStyle(color: scheme.error))),
              FilledButton(key: const ValueKey('needs-model-download'), onPressed: () => model.install().catchError((Object _) {}), child: Text.verbatim(downloadLabel(model))),
            ],
          ]),
        );
      },
    );
  }
}
