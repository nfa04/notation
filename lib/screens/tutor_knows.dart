import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/student_context.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';
import '../widgets/paper.dart';
import 'mastery_widgets.dart';

/// "What the tutor knows", inside the assistant's panel: the switch, and exactly what [StudentContext.forModel] is made of.
class TutorKnowsView extends StatefulWidget {
  final StudentContextSource source;

  /// The open note, listed first.
  final String? noteId;

  /// The notes this chat may read; null: all of them.
  final Set<String>? within;
  final VoidCallback onBack;

  /// Opens the recall of the Learning hub; null: there is no way there.
  final VoidCallback? onOpenHub;

  const TutorKnowsView({super.key, required this.source, this.noteId, this.within, required this.onBack, this.onOpenHub});

  @override
  State<TutorKnowsView> createState() => _TutorKnowsViewState();
}

class _TutorKnowsViewState extends State<TutorKnowsView> {
  StudentContext? _known;
  int _run = 0;

  @override
  void initState() {
    super.initState();
    widget.source.addListener(_read);
    widget.source.load();
    _read();
  }

  @override
  void didUpdateWidget(TutorKnowsView old) {
    super.didUpdateWidget(old);
    if (old.source != widget.source) {
      old.source.removeListener(_read);
      widget.source.addListener(_read);
    }
    if (old.source != widget.source || old.noteId != widget.noteId || !setEquals(old.within, widget.within)) _read();
  }

  @override
  void dispose() {
    widget.source.removeListener(_read);
    super.dispose();
  }

  Future<void> _read() async {
    final run = ++_run;
    // (what was shown goes at once: it may name a note that was just locked or left the sources)
    if (mounted && _known != null) setState(() => _known = null);
    final known = await widget.source.read(noteId: widget.noteId, within: widget.within);
    if (mounted && run == _run) setState(() => _known = known);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final quiet = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final rule = Divider(height: 1, thickness: 1, color: scheme.outlineVariant);
    final known = _known;
    final on = widget.source.enabled;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(Paper.gapS, 6, Paper.gapS, 5),
        child: Row(children: [
          IconButton(key: const ValueKey('tutor-knows-back'), tooltip: tr('Back'), icon: const Icon(Symbols.arrow_back, size: 20), color: scheme.onSurfaceVariant, onPressed: widget.onBack),
          Expanded(child: Text('What the tutor knows', style: theme.textTheme.titleMedium)),
        ]),
      ),
      rule,
      Expanded(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(Paper.gapL, 18, Paper.gapL, 18),
          children: [
            MergeSemantics(
              child: Row(children: [
                Expanded(child: Text('Let the tutor use this', style: theme.textTheme.bodyMedium)),
                Switch.adaptive(key: const ValueKey('tutor-knows-use'), value: on, onChanged: (v) => widget.source.setEnabled(v)),
              ]),
            ),
            const SizedBox(height: Paper.gapM),
            Text('This short list goes to your AI service with each question while the tutor is on. Switched off, the tutor still asks and marks, but starts from nothing.', style: quiet),
            if (on && known != null) ...[
              if (known.isEmpty) Padding(padding: const EdgeInsets.only(top: Paper.gapL), child: Text('Nothing yet: practise something and it shows up here.', key: const ValueKey('tutor-knows-nothing'), style: quiet)),
              if (known.weak.isNotEmpty) ...[
                _section(context, 'Weak or fading'),
                for (final (i, w) in known.weak.indexed)
                  _row(context, key: ValueKey('tutor-knows-weak-$i'), title: w.title, line: _weakLine(w), trailing: recallPercent(w.recall)),
              ],
              if (known.exam case final e?) ...[
                _section(context, 'Next exam'),
                _row(
                  context,
                  key: const ValueKey('tutor-knows-exam'),
                  title: e.name,
                  line: [
                    if (e.topics > 0) tr(e.topics == 1 ? '{w} of {n} topic is still weak' : '{w} of {n} topics are still weak', {'w': e.weakCount, 'n': e.topics}),
                    if (e.weakTopics.isNotEmpty) e.weakTopics.join(', '),
                  ].join('\n'),
                  trailing: _until(e.days),
                ),
              ],
              if (known.due > 0) ...[
                _section(context, 'Cards'),
                _row(context, key: const ValueKey('tutor-knows-due'), title: tr('Due today'), line: tr('From the notes this chat may read'), trailing: '${known.due}'),
              ],
            ],
            const SizedBox(height: Paper.gapM),
            Text('Only from notes this chat may read. Locked notes are never in it.', style: quiet),
          ],
        ),
      ),
      if (widget.onOpenHub != null) ...[
        rule,
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Paper.gapL, vertical: 10),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton(key: const ValueKey('tutor-knows-hub'), onPressed: widget.onOpenHub, child: Text('Open recall in the Learning hub', textAlign: TextAlign.center)),
            ),
          ),
        ),
      ],
    ]);
  }

  static String _until(int days) => days == 0 ? tr('today') : (days == 1 ? tr('tomorrow') : tr('in {n} days', {'n': days}));

  static String _weakLine(WeakPlace w) {
    final ago = switch (w.daysAgo) {
      null => null,
      0 => tr('last practised today'),
      final d => trCount(d, 'last practised {n} day ago', 'last practised {n} days ago'),
    };
    final line = [if (w.page != null) tr('Page {n}', {'n': w.page! + 1}), ?ago].join(', ');
    return line.isEmpty ? line : line[0].toUpperCase() + line.substring(1);
  }

  Widget _section(BuildContext context, String label) => Padding(padding: const EdgeInsets.only(top: Paper.gapL), child: Semantics(header: true, child: Text(label, style: PaperSection.style(context))));

  Widget _row(BuildContext context, {required Key key, required String title, required String line, required String trailing}) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return MergeSemantics(
      key: key,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(vertical: Paper.gapS),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: theme.colorScheme.outlineVariant))),
        child: Row(children: [
          Expanded(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.verbatim(title, style: theme.textTheme.bodyMedium),
              if (line.isNotEmpty) Text.verbatim(line, style: theme.textTheme.bodySmall?.copyWith(color: muted)),
            ]),
          ),
          const SizedBox(width: Paper.gapM),
          Text.verbatim(trailing, style: theme.textTheme.bodySmall?.copyWith(color: muted, fontFeatures: const [FontFeature.tabularFigures()])),
        ]),
      ),
    );
  }
}
