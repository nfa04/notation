import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/language.dart';
import '../l10n/text.dart';

/// The sessions of a plan by week, one line each (the proposal and the plan's own page): only the week that is on is open, a tap on a
/// line shows all of it and what can be done with it.

/// Which weeks and sessions were opened or closed by hand. Kept by the page, so that it stays while the plan is made again and while the
/// list is scrolled.
class WeekState {
  final weeks = <DateTime, bool>{};
  final sessions = <String>{};
}

/// One row in the list: a session, or (with no [minutes], so that it is not counted) a session taken away or an event of a calendar.
class WeekEntry {
  final String id;
  final DateTime start;
  final int? minutes;

  /// It is new, changed or taken away: a folded week says so.
  final bool changed;
  final Widget Function(bool open, VoidCallback toggle) build;

  const WeekEntry({required this.id, required this.start, this.minutes, this.changed = false, required this.build});
}

/// The Monday of the week of [d].
DateTime weekOf(DateTime d) => DateTime(d.year, d.month, d.day - (d.weekday - 1));

/// What the key of a week's header ends on: its Monday.
String weekKey(DateTime monday) => '${monday.year}-${monday.month.toString().padLeft(2, '0')}-${monday.day.toString().padLeft(2, '0')}';

class WeekSessions extends StatefulWidget {
  final List<WeekEntry> entries;
  final DateTime now;
  final WeekState state;

  const WeekSessions({super.key, required this.entries, required this.now, required this.state});

  @override
  State<WeekSessions> createState() => _WeekSessionsState();
}

class _WeekSessionsState extends State<WeekSessions> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l = MaterialLocalizations.of(context);
    final byWeek = <DateTime, List<WeekEntry>>{};
    for (final e in [...widget.entries]..sort((a, b) => a.start.compareTo(b.start))) {
      byWeek.putIfAbsent(weekOf(e.start), () => []).add(e);
    }
    if (byWeek.isEmpty) return const SizedBox();
    // (this week, else the first one to come, else the last one there was)
    final current = weekOf(widget.now);
    final on = byWeek.keys.where((w) => !w.isBefore(current)).firstOrNull ?? byWeek.keys.last;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final MapEntry(key: week, value: rows) in byWeek.entries) ...[
        _header(context, theme, scheme, l, week, rows, widget.state.weeks[week] ?? week == on),
        if (widget.state.weeks[week] ?? week == on)
          for (final r in rows)
            KeyedSubtree(
              key: ValueKey('week-row-${r.id}'),
              child: r.build(widget.state.sessions.contains(r.id), () => setState(() => widget.state.sessions.contains(r.id) ? widget.state.sessions.remove(r.id) : widget.state.sessions.add(r.id))),
            ),
      ],
    ]);
  }

  Widget _header(BuildContext context, ThemeData theme, ColorScheme scheme, MaterialLocalizations l, DateTime week, List<WeekEntry> rows, bool open) {
    final counted = [for (final r in rows) if (r.minutes != null) r];
    final minutes = counted.fold<int>(0, (n, r) => n + r.minutes!);
    final time = minutes < 90 ? trCount(minutes, '{n} minute', '{n} minutes') : tr('{n} hours', {'n': (minutes / 60).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')});
    return Semantics(
      button: true,
      expanded: open,
      child: InkWell(
        key: ValueKey('study-week-${weekKey(week)}'),
        onTap: () => setState(() => widget.state.weeks[week] = !open),
        child: Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 6),
          child: Row(children: [
            Expanded(
              child: Wrap(spacing: 10, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text.verbatim(tr('Week of {day}', {'day': l.formatMediumDate(week)}), style: theme.textTheme.titleSmall?.copyWith(color: scheme.primary)),
                if (counted.isNotEmpty) Text.verbatim('${trCount(counted.length, '{n} session', '{n} sessions')} · $time', style: theme.textTheme.bodySmall),
                if (!open && rows.any((r) => r.changed)) SessionBadge(tr('Changes'), key: ValueKey('study-week-changed-${weekKey(week)}')),
              ]),
            ),
            Icon(open ? Symbols.expand_less : Symbols.expand_more, size: 20),
          ]),
        ),
      ),
    );
  }
}

/// "New", "Changed": a small mark beside a session.
class SessionBadge extends StatelessWidget {
  final String text;
  const SessionBadge(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(color: theme.colorScheme.tertiary, borderRadius: BorderRadius.circular(4)),
      child: Text.verbatim(text, style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onTertiary)),
    );
  }
}

/// A session in one line: its day, time, length and main piece of work ("+2": two more); open, all of the work and the [actions].
class SessionLine extends StatelessWidget {
  final DateTime start;
  final int minutes;
  final List<String> items;

  /// The one of [items] the closed line shows (null: the first).
  final String? lead;
  final bool open;
  final VoidCallback onTap;

  /// How it stands (the plan's own page), before the day.
  final Widget? leading;
  final List<Widget> marks;
  final List<Widget> actions;

  /// The colour of the text on the ground the line is on (null: the usual one).
  final Color? color;

  const SessionLine({super.key, required this.start, required this.minutes, required this.items, this.lead, required this.open, required this.onTap, this.leading, this.marks = const [], this.actions = const [], this.color});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = MaterialLocalizations.of(context);
    final time = l.formatTimeOfDay(TimeOfDay.fromDateTime(start), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
    final body = theme.textTheme.bodyMedium?.copyWith(color: color);
    final head = Wrap(spacing: 8, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
      Text.verbatim('${l.formatMediumDate(start)} · $time · ${trCount(minutes, '{n} min', '{n} min')}', style: theme.textTheme.labelLarge?.copyWith(color: color, fontWeight: FontWeight.w500)),
      ...marks,
    ]);
    final first = items.isEmpty
        ? null
        : Row(children: [
            Flexible(child: Text.verbatim(lead ?? items.first, maxLines: 1, overflow: TextOverflow.ellipsis, style: body)),
            if (items.length > 1) Padding(padding: const EdgeInsetsDirectional.only(start: 6), child: Text.verbatim('+${items.length - 1}', style: body)),
          ]);
    return InkWell(
      onTap: onTap,
      child: Semantics(
        expanded: open,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 8, 10),
          child: LayoutBuilder(builder: (context, constraints) {
            // (on a phone, and with large text, the work goes on a line of its own)
            final wide = constraints.maxWidth >= MediaQuery.textScalerOf(context).scale(560);
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                if (leading != null) Padding(padding: const EdgeInsetsDirectional.only(end: 10), child: leading),
                if (wide && !open && first != null) ...[
                  head,
                  const SizedBox(width: 12),
                  Expanded(child: first),
                ] else
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [head, if (!open) ?first])),
                Icon(open ? Symbols.expand_less : Symbols.expand_more, size: 20, color: color),
              ]),
              if (open) ...[
                const SizedBox(height: 4),
                for (final i in items) Text.verbatim('• $i', style: body),
                if (actions.isNotEmpty) Align(alignment: AlignmentDirectional.centerEnd, child: Wrap(spacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: actions)),
              ],
            ]);
          }),
        ),
      ),
    );
  }
}
