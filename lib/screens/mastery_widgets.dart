import 'package:flutter/material.dart' hide Text;

import '../l10n/language.dart';
import '../review/mastery.dart';

/// Recall above this is shown green, between [weakRecall] and this amber, below [weakRecall] red.
const strongRecall = 0.85;

/// The colour of a recall (red, amber or green; grey for one nothing is known of), the same in the plans, the graph and the hub.
Color recallColor(double? recall, ColorScheme scheme, Brightness brightness) {
  final dark = brightness == Brightness.dark;
  if (recall == null) return scheme.outline;
  if (recall < weakRecall) return dark ? const Color(0xFFFF8A80) : const Color(0xFFC62828);
  if (recall < strongRecall) return dark ? const Color(0xFFFFC53D) : const Color(0xFFC47F00);
  return dark ? const Color(0xFF5BD68A) : const Color(0xFF1E8E4E);
}

/// A recall as a percentage ("72 %").
String recallPercent(double recall) => '${(recall * 100).round()} %';

/// The words for what is known of a place: "Recall 72 % · 3 due · 1 weak", or "Not tested yet" when nothing was ever tried there.
String masteryLine(Mastery m) {
  if (m.recall == null) return tr('Not tested yet');
  return tr('Recall {r} % · {n} due · {w} weak', {'r': (m.recall! * 100).round(), 'n': m.due, 'w': m.weak});
}

/// A thin bar as full as the recall, in the colour of [recallColor] (an empty track for a recall nothing is known of).
class RecallBar extends StatelessWidget {
  final double? recall;
  final double height;

  const RecallBar({super.key, required this.recall, this.height = 4});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = recall;
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: SizedBox(
        height: height,
        child: Stack(children: [
          Container(color: scheme.surfaceContainerHighest),
          if (r != null) FractionallySizedBox(widthFactor: r.clamp(0.0, 1.0), child: Container(color: recallColor(r, scheme, Theme.of(context).brightness))),
        ]),
      ),
    );
  }
}
