/// Saying an answer instead of typing it: recorded, written down on the device, and put into the field where it is read and corrected
/// before anything marks it. The sound is only held in memory, and is gone with the dialog unless the person keeps it.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../app/app_services.dart' show AppScope;
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../speech/mic_recorder.dart';
import '../speech/speech_to_text.dart';
import 'speech_recorder.dart';

/// The model that writes speech down, here; null where there is none to have (a browser).
SpeechToText? speechOf(BuildContext context) => AppScope.maybeOf(context)?.speech;

/// Puts [said] behind what [field] holds already.
void addSpoken(TextEditingController field, String said) {
  final before = field.text.trimRight();
  final text = before.isEmpty ? said.trim() : '$before ${said.trim()}';
  field.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
}

/// The button that records an answer into [field]; nothing where speech cannot be written down.
class SpeakButton extends StatelessWidget {
  final TextEditingController field;
  final bool enabled;

  /// For tests: the model and the microphone.
  final SpeechToText? speech;
  final MicRecorder Function()? mic;

  /// Where the sound goes when the person chooses to keep it; null: it is not offered, and is gone once it was written down.
  final Future<void> Function(Uint8List audio, Duration length)? keep;

  const SpeakButton({super.key, required this.field, this.enabled = true, this.speech, this.mic, this.keep});

  @override
  Widget build(BuildContext context) {
    final speech = this.speech ?? speechOf(context);
    if (speech == null) return const SizedBox.shrink();
    return TextButton.icon(
      key: const ValueKey('speak-answer'),
      style: TextButton.styleFrom(minimumSize: const Size(44, 40)),
      onPressed: !enabled
          ? null
          : () async {
              final recording = await showSpeechRecording(context, speech: speech, mic: mic?.call(), title: tr('Answer aloud'), offerKeep: keep != null, keepByDefault: false);
              if (recording == null) return;
              if (recording.audio case final audio?) await keep?.call(audio, recording.length);
              if (recording.text.trim().isNotEmpty && context.mounted) addSpoken(field, recording.text);
            },
      icon: const Icon(Symbols.mic, size: 18),
      label: const Text('Answer aloud'),
    );
  }
}
