import 'package:flutter/material.dart' hide Text;

import '../l10n/text.dart';

/// A small "Recommended" mark beside a choice: the one that suits this device.
class RecommendedBadge extends StatelessWidget {
  const RecommendedBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('recommended'),
      margin: const EdgeInsetsDirectional.only(start: 6),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(4)),
      child: Text('Recommended', style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onPrimaryContainer)),
    );
  }
}

/// [label] with the [RecommendedBadge] after it when [recommended].
Widget withRecommended(Widget label, bool recommended) =>
    recommended ? Row(mainAxisSize: MainAxisSize.min, children: [Flexible(child: label), const RecommendedBadge()]) : label;
