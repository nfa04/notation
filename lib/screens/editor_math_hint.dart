part of 'fixed_page_note_editor.dart';

/// Help with a line of maths that was found wrong (the maths mark's sheet): why it is wrong, hints one step at a time, and, when an
/// assistant is set up, a Socratic hint from it. The explanation and the hints are worked out on the device from what the checker found;
/// nothing of the student's work leaves it unless the person presses the assistant's button.
extension _EditorMathHint on _FixedPageNoteEditorState {
  /// The help for line [i] of [latex], or nothing when the line is not wrong. [key] names the line for as long as the note is open: the
  /// hint level reached is kept for it.
  List<Widget> _mathHelp(int i, int page, List<String?> latex, LineCheck c, String key) {
    final line = latex[i];
    if (line == null || c.verdict != Verdict.wrong) return const [];
    final ai = widget.ai;
    return [
      const SizedBox(height: 8),
      _MathHelpPanel(
        key: ValueKey('math-help-$i'),
        help: MathHelp(above: i > 0 ? latex[i - 1] : null, line: line, check: c, number: i + 1),
        level: _hintLevels[key] ?? 0,
        formula: _formula,
        ai: ai != null && ai.canSummarize ? ai : null,
        onLevel: (level) {
          _hintLevels[key] = level;
          // the corrected line was asked for: the mistake is kept as a low mark for this place (levels 1 and 2 do not count)
          if (level >= 3) unawaited(_hintMastery(key, page));
        },
      ),
    ];
  }

  Future<void> _hintMastery(String key, int page) async {
    final log = widget.masteryLog;
    if (log == null || !_HintKept.instance.once('${widget.noteId}/$key')) return;
    await log.add(MasteryEntry.now(widget.noteId, 0.1, page: page, kind: MasteryEntry.quiz, ref: 'maths hint'));
  }
}

/// The lines whose mastery entry was written already in this run (a line is counted once, however often its sheet is opened).
class _HintKept {
  static final instance = _HintKept();
  final _done = <String>{};
  bool once(String key) => _done.add(key);
}

class _MathHelpPanel extends StatefulWidget {
  final MathHelp help;
  final int level;
  final Widget Function(String tex, {bool generated}) formula;
  final AiService? ai;
  final ValueChanged<int> onLevel;

  const _MathHelpPanel({super.key, required this.help, required this.level, required this.formula, required this.ai, required this.onLevel});

  @override
  State<_MathHelpPanel> createState() => _MathHelpPanelState();
}

class _MathHelpPanelState extends State<_MathHelpPanel> {
  late int _level = widget.level;
  bool _why = false;
  bool _asking = false;
  String? _answer;
  String? _failed;

  List<Widget> _step(HintStep s) => [
        Text(s.text, style: Theme.of(context).textTheme.bodyMedium),
        for (final f in s.formulas) ...[
          if (f.label.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(f.label, style: Theme.of(context).textTheme.labelMedium)),
          widget.formula(f.tex, generated: f.label.isEmpty),
        ],
      ];

  Future<void> _askAssistant() async {
    final ai = widget.ai;
    if (ai == null) return;
    setState(() {
      _asking = true;
      _failed = null;
    });
    try {
      final text = await ai.generate(widget.help.aiPrompt(language: AppLanguage.instance.code), maxTokens: 1000);
      if (mounted) setState(() => _answer = text.trim());
    } catch (_) {
      if (mounted) setState(() => _failed = tr('The assistant could not answer'));
    } finally {
      if (mounted) setState(() => _asking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      key: const ValueKey('math-help'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(spacing: 8, runSpacing: 4, children: [
          OutlinedButton.icon(
            key: const ValueKey('math-help-why'),
            icon: const Icon(Symbols.help, size: 18),
            label: Text(tr('Why is this wrong?')),
            onPressed: () => setState(() => _why = !_why),
          ),
          if (_level < 3)
            OutlinedButton.icon(
              key: const ValueKey('math-help-hint'),
              icon: const Icon(Symbols.lightbulb, size: 18),
              label: Text(_level == 0 ? tr('Give me a hint') : tr('Another hint')),
              onPressed: () {
                setState(() => _level++);
                widget.onLevel(_level);
              },
            ),
          if (widget.ai != null)
            OutlinedButton.icon(
              key: const ValueKey('math-help-ai'),
              icon: const Icon(Symbols.auto_awesome, size: 18),
              label: Text(tr('Explain with the assistant')),
              onPressed: _asking ? null : _askAssistant,
            ),
        ]),
        if (_why) ...[
          const SizedBox(height: 8),
          for (final s in widget.help.explanation()) Padding(padding: const EdgeInsets.only(bottom: 4), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: _step(s))),
        ],
        for (var n = 1; n <= _level; n++) ...[
          const SizedBox(height: 8),
          Text(tr('Hint {n} of 3', {'n': n}), key: ValueKey('math-help-level-$n'), style: theme.textTheme.labelMedium),
          ..._step(widget.help.hint(n)),
        ],
        if (_asking) ...[const SizedBox(height: 8), Text(tr('Thinking...'), style: theme.textTheme.bodySmall)],
        if (_failed != null) ...[const SizedBox(height: 8), Text(_failed!, style: theme.textTheme.bodySmall)],
        if (_answer != null) ...[
          const SizedBox(height: 8),
          Text(tr('The assistant says:'), style: theme.textTheme.labelMedium),
          ChatText(_answer!, key: const ValueKey('math-help-ai-answer'), color: theme.colorScheme.onSurface),
        ],
      ],
    );
  }
}
