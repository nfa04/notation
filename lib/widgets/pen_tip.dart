import 'package:flutter/material.dart' hide Text;

import '../l10n/language.dart';
import '../l10n/text.dart';

/// Says, the first time a pen touches the screen on this device, what the pen can do besides writing (nothing tells it anywhere else).
void showPenTip(BuildContext context) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger.showSnackBar(SnackBar(
    key: const ValueKey('pen-tip'),
    duration: const Duration(seconds: 12),
    showCloseIcon: true,
    content: Text.verbatim(tr('Pen tips: scribble over a word to delete it, draw a loop round writing to select it, and hold the pen on an empty place to add a text box.')),
  ));
}
