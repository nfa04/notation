import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart' hide Text;

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/study_planner.dart';
import 'markdown_editor_page.dart';

/// Writes or changes the summary of the part [unitId] of the plan [planId], one point to a line.
Future<void> editStudySummary(BuildContext context, StudyPlanner planner, String planId, String unitId) async {
  final plan = planner.plans.where((p) => p.id == planId).firstOrNull;
  final unit = plan?.unit(unitId);
  if (plan == null || unit == null) return;
  final text = await editMarkdown(
    context,
    title: unit.title,
    initial: (plan.material[unitId]?.points ?? const <String>[]).join('\n'),
    help: tr(r'One point per line. Markdown, with formulas between $ signs.'),
    allowEmpty: plan.material[unitId] != null,
    asPoints: true,
  );
  if (text != null) await planner.setSummary(planId, unitId, pointsOf(text));
}

/// The summary of a part: its points, which can be changed.
class StudySummaryPage extends StatelessWidget {
  final StudyPlanner planner;
  final String planId, unitId;

  const StudySummaryPage({super.key, required this.planner, required this.planId, required this.unitId});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: planner,
        builder: (context, _) {
          final plan = planner.plans.where((p) => p.id == planId).firstOrNull;
          final points = plan?.material[unitId]?.points ?? const <String>[];
          return Scaffold(
            appBar: AppBar(
              title: Text.verbatim(plan?.unit(unitId)?.title ?? '', maxLines: 2),
              actions: [
                IconButton(key: const ValueKey('summary-edit'), tooltip: tr('Edit'), icon: const Icon(Symbols.edit), onPressed: () => editStudySummary(context, planner, planId, unitId)),
              ],
            ),
            body: ListView(
              key: const ValueKey('summary-list'),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                for (final p in points)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Padding(padding: const EdgeInsetsDirectional.only(top: 2, end: 8), child: Text.verbatim('•')),
                      Expanded(child: WrittenText(p, selectable: false)),
                    ]),
                  ),
              ],
            ),
          );
        },
      );
}
