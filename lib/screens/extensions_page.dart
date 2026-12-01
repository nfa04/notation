import 'package:flutter/material.dart' hide Text;

import '../ai/ai_service.dart';
import '../automations/automation_service.dart';
import '../extensions/extension_service.dart';
import '../l10n/text.dart';
import 'extension_settings.dart';

/// The place of the menu where extensions are: the installed ones (switch on, permissions, remove) and the buttons for the store and for
/// installing from a file. The same list Settings shows under Extensions, as a page of its own.
class ExtensionsPage extends StatelessWidget {
  final ExtensionService service;
  final AiService? ai;
  final AutomationService? automations;

  const ExtensionsPage({super.key, required this.service, this.ai, this.automations});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Extensions')),
      body: ListView(
        key: const ValueKey('extensions-page'),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [ExtensionSettings(service: service, ai: ai, automations: automations)],
      ),
    );
  }
}
