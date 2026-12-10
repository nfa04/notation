import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../../data/card_repository.dart';
import '../../data/note_repository.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../review/study_planner.dart';
import '../review_view.dart';
import '../study_session_screen.dart';

/// On the dashboard: one row for what there is to learn today (the cards due and the next study session), with a button for the
/// session (or the review when there is none) and the hub behind a tap on the row. Nothing is shown when nothing is due.
class LearnTodayRow extends StatefulWidget {
  final StudyPlanner? planner;
  final CardRepository? cards;
  final NoteRepository? repository;
  final OpenNoteAt? onOpenNoteAt;

  /// Opens the learning hub; null: the row has no tap of its own.
  final VoidCallback? onOpenHub;
  final DateTime Function()? clock;

  const LearnTodayRow({super.key, this.planner, this.cards, this.repository, this.onOpenNoteAt, this.onOpenHub, this.clock});

  @override
  State<LearnTodayRow> createState() => _LearnTodayRowState();
}

class _LearnTodayRowState extends State<LearnTodayRow> {
  var _due = 0;
  StreamSubscription<void>? _sub;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _sub = widget.cards?.changes.listen((_) => _load());
    widget.planner?.addListener(_changed);
    // (the minutes of a running session, and a session that comes into today or goes by)
    if (widget.planner != null) _tick = Timer.periodic(const Duration(seconds: 30), (_) => _changed());
    _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _tick?.cancel();
    widget.planner?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    final due = await widget.cards?.dueCount(now: (widget.clock ?? DateTime.now)()) ?? 0;
    if (mounted && due != _due) setState(() => _due = due);
  }

  @override
  Widget build(BuildContext context) {
    final found = widget.planner?.current();
    if (_due == 0 && found == null) return const SizedBox.shrink();
    final parts = <String>[if (_due > 0) trCount(_due, '{n} card to review', '{n} cards to review')];
    Widget? button;
    if (found != null) {
      final (:plan, :session) = found;
      final running = widget.planner!.running;
      final mine = running != null && running.planId == plan.id && running.key == session.key;
      final now = (widget.clock ?? DateTime.now)();
      final at = MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(session.session.start), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
      parts.add(mine
          ? tr('{what}: studying for {n} min', {'what': session.title, 'n': running.elapsed(now).inMinutes})
          : tr('{what} at {time}', {'what': session.title, 'time': at}));
      button = FilledButton.tonal(
        key: const ValueKey('study-session-open'),
        onPressed: () => openStudySession(context, widget.planner!, plan.id, session.key, cards: widget.cards, onOpenNoteAt: widget.onOpenNoteAt, clock: widget.clock),
        child: Text(mine ? 'Go on' : 'Open'),
      );
    } else {
      button = FilledButton.tonal(
        key: const ValueKey('learn-today-review'),
        onPressed: () async {
          await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: widget.cards!, repository: widget.repository, clock: widget.clock)));
          _load();
        },
        child: const Text('Review'),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card(
        key: const ValueKey('learn-today'),
        margin: EdgeInsets.zero,
        child: ListTile(
          leading: const Icon(Symbols.school),
          title: const Text('Learn today'),
          subtitle: Text.verbatim(parts.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: button,
          onTap: widget.onOpenHub,
        ),
      ),
    );
  }
}
