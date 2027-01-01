import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/dates.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../navigation/navigation_requests.dart';
import '../reminders/reminder_service.dart';
import '../review/focus.dart';
import '../style/platform_dialog.dart';

String focusClock(Duration d) {
  final s = d.inSeconds + (d.inMilliseconds % 1000 > 0 ? 1 : 0);
  return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
}

String _phaseName(FocusPhase p) => switch (p) {
      FocusPhase.focus => tr('Focus'),
      FocusPhase.shortBreak => tr('Break'),
      FocusPhase.longBreak => tr('Long break'),
      FocusPhase.idle => '',
    };

/// Tells the person that a phase of the focus timer ended: a sound, a notification where the system lets the app show one, and a banner
/// in the window (which is also what is shown where there are no notifications).
void announceFocusPhase(FocusPhaseEnd end, ReminderService? reminders, NavigationRequests navigation) {
  final (title, body) = switch (end.ended) {
    FocusPhase.focus => end.next == FocusPhase.longBreak ? (tr('Focus stretch done'), tr('Take a long break.')) : (tr('Focus stretch done'), tr('Take a short break.')),
    _ => (tr('Break over'), tr('Ready for the next focus stretch?')),
  };
  SystemSound.play(SystemSoundType.alert);
  reminders?.notifyNow(title, body);
  final context = navigation.context();
  if (context != null) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(SnackBar(key: const ValueKey('focus-banner'), content: Text.verbatim('$title. $body')));
  }
}

/// The running timer as a small chip (nothing when it is not running); a tap opens what can be done with it.
class FocusChip extends StatelessWidget {
  final FocusService focus;
  const FocusChip({super.key, required this.focus});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: focus,
        builder: (context, _) {
          final t = focus.timer;
          if (!t.running) return const SizedBox.shrink();
          final scheme = Theme.of(context).colorScheme;
          return Padding(
            padding: const EdgeInsetsDirectional.only(start: 8),
            child: ActionChip(
              key: const ValueKey('focus-chip'),
              visualDensity: VisualDensity.compact,
              avatar: Icon(t.paused ? Symbols.pause : (t.phase == FocusPhase.focus ? Symbols.timer : Symbols.coffee), size: 16, color: scheme.primary),
              label: Text.verbatim('${_phaseName(t.phase)} ${focusClock(t.remaining)}'),
              tooltip: tr('The focus timer: pause or stop'),
              onPressed: () => showFocusControls(context, focus),
            ),
          );
        },
      );
}

/// The button that starts the timer for [place] (or opens its controls while it runs).
class FocusStartButton extends StatelessWidget {
  final FocusService focus;
  final FocusPlace place;

  /// The place at the moment of the tap (when it changes while the button is there, like the page of a note); wins over [place].
  final FocusPlace Function()? placeNow;
  const FocusStartButton({super.key, required this.focus, this.place = const FocusPlace(), this.placeNow});

  @override
  Widget build(BuildContext context) => IconButton(
        key: const ValueKey('focus-start'),
        tooltip: tr('Focus timer: work in stretches with breaks'),
        visualDensity: VisualDensity.compact,
        icon: const Icon(Symbols.timer, size: 20),
        onPressed: () => focus.timer.running ? showFocusControls(context, focus) : focus.start(placeNow?.call() ?? place),
      );
}

/// Pause or resume, stop, skip a break, and the lengths.
Future<void> showFocusControls(BuildContext context, FocusService focus) {
  return showDialog<void>(
    context: context,
    builder: (context) => ListenableBuilder(
      listenable: focus,
      builder: (context, _) {
        final t = focus.timer;
        return PlatformAlertDialog(
          title: Text.verbatim(t.running ? '${_phaseName(t.phase)} ${focusClock(t.remaining)}' : tr('Focus timer')),
          content: Text.verbatim(t.running ? trCount(t.completedInRound, '{n} stretch done in this round', '{n} stretches done in this round') : tr('Not running.')),
          actions: [
            TextButton(key: const ValueKey('focus-settings'), onPressed: () => showFocusSettings(context, focus), child: const Text('Lengths')),
            if (t.running && (t.phase == FocusPhase.shortBreak || t.phase == FocusPhase.longBreak))
              TextButton(key: const ValueKey('focus-skip'), onPressed: () => t.skipBreak(), child: const Text('Skip the break')),
            if (t.running)
              TextButton(key: const ValueKey('focus-pause'), onPressed: () => t.paused ? t.resume() : t.pause(), child: Text(t.paused ? 'Resume' : 'Pause')),
            if (t.running)
              TextButton(
                key: const ValueKey('focus-stop'),
                onPressed: () {
                  t.stop();
                  Navigator.pop(context);
                },
                child: const Text('Stop'),
              ),
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
          ],
        );
      },
    ),
  );
}

/// The lengths of a stretch, a break and a long break, and how many stretches come before the long one.
Future<void> showFocusSettings(BuildContext context, FocusService focus) async {
  var c = focus.config;
  final saved = await showDialog<FocusConfig>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, set) {
        Widget row(String key, String label, int value, void Function(int) change, int step) => Row(children: [
              Expanded(child: Text.verbatim(label)),
              IconButton(key: ValueKey('$key-less'), tooltip: tr('Decrease'), icon: const Icon(Symbols.remove), onPressed: () => set(() => change(value - step))),
              SizedBox(width: 32, child: Text.verbatim('$value', textAlign: TextAlign.center)),
              IconButton(key: ValueKey('$key-more'), tooltip: tr('Increase'), icon: const Icon(Symbols.add), onPressed: () => set(() => change(value + step))),
            ]);
        return PlatformAlertDialog(
          title: const Text('Focus timer'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            row('focus-len', tr('Focus (minutes)'), c.focusMinutes, (v) => c = c.copyWith(focusMinutes: v), 5),
            row('break-len', tr('Break (minutes)'), c.breakMinutes, (v) => c = c.copyWith(breakMinutes: v), 1),
            row('long-len', tr('Long break (minutes)'), c.longBreakMinutes, (v) => c = c.copyWith(longBreakMinutes: v), 5),
            row('every-len', tr('Long break after (stretches)'), c.longEvery, (v) => c = c.copyWith(longEvery: v), 1),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(key: const ValueKey('focus-save'), onPressed: () => Navigator.pop(context, c), child: const Text('Save')),
          ],
        );
      },
    ),
  );
  if (saved != null) await focus.setConfig(saved);
}

/// A bar for each of the last days (the minutes of focus), the oldest first.
class FocusWeekStrip extends StatelessWidget {
  final List<int> minutes;
  final DateTime last;
  const FocusWeekStrip({super.key, required this.minutes, required this.last});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final top = math.max(1, minutes.fold<int>(0, math.max));
    return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
      for (final (i, m) in minutes.indexed)
        Expanded(
          child: Tooltip(
            message: trCount(m, '{n} minute', '{n} minutes'),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(key: ValueKey('focus-bar-$i'), height: 4 + 32.0 * m / top, margin: const EdgeInsets.symmetric(horizontal: 6), decoration: BoxDecoration(color: m == 0 ? scheme.outlineVariant : scheme.primary, borderRadius: BorderRadius.circular(3))),
              const SizedBox(height: 2),
              Text.verbatim(weekdayName(DateTime(last.year, last.month, last.day - (minutes.length - 1 - i)).weekday), style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
            ]),
          ),
        ),
    ]);
  }
}

/// The Today tab's focus card: how many minutes today, the week, and the button to start (or the timer while it runs).
class FocusTodayCard extends StatelessWidget {
  final FocusService focus;
  final FocusPlace place;
  final DateTime Function()? clock;
  const FocusTodayCard({super.key, required this.focus, this.place = const FocusPlace(), this.clock});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([focus, focus.log]),
        builder: (context, _) {
          final now = (clock ?? DateTime.now)();
          final t = focus.timer;
          return Card(
            key: const ValueKey('focus-card'),
            margin: const EdgeInsets.only(bottom: 16),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Symbols.timer),
                  const SizedBox(width: 12),
                  Expanded(child: Text.verbatim(tr('Focus today: {n} min', {'n': focus.log.minutesOn(now)}), key: const ValueKey('focus-today'))),
                  if (t.running)
                    FilledButton.tonal(key: const ValueKey('focus-open'), onPressed: () => showFocusControls(context, focus), child: Text.verbatim('${_phaseName(t.phase)} ${focusClock(t.remaining)}'))
                  else
                    FilledButton.tonal(key: const ValueKey('focus-begin'), onPressed: () => focus.start(place), child: Text.verbatim(tr('Start {n} min', {'n': focus.config.focusMinutes}))),
                  IconButton(key: const ValueKey('focus-lengths'), tooltip: tr('Lengths of the focus timer'), icon: const Icon(Symbols.tune), onPressed: () => showFocusSettings(context, focus)),
                ]),
                const SizedBox(height: 8),
                FocusWeekStrip(minutes: focus.log.week(now), last: now),
              ]),
            ),
          );
        },
      );
}
