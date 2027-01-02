import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart' hide Text;
import 'package:flutter_math_fork/flutter_math.dart' show Math;
import 'package:material_symbols_icons/symbols.dart';

import '../../ai/ai_image_util.dart';
import '../../ai/ai_prompt.dart' show AiImage;
import '../../ai/ai_service.dart';
import '../../ai/assistant_chat.dart';
import '../../ai/note_agent.dart' show WorkCheckApi;
import '../../ai/text_provider.dart' show AiCancel, OffDevice, ProviderState;
import '../../ai/work_check.dart';
import '../../algebra/checker.dart';
import '../../algebra/math_hint.dart';
import '../../algebra/mistake_card.dart';
import '../../ai/flashcards.dart' show Flashcard;
import '../../data/card_repository.dart';
import '../../data/note_repository.dart';
import '../../export/image_export.dart';
import '../../extensions/extension_host.dart' show ExtensionError;
import '../../features/feature.dart';
import '../../ink/ink_clusters.dart';
import '../../ink/ink_prefetcher.dart';
import '../../ink/ink_recognizer.dart';
import '../../ink/math_marks.dart';
import '../../ink/note_ink_reader.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../lock/note_lock_service.dart';
import '../../margin/margin_marks.dart';
import '../../margin/margin_overlay.dart' show marginWarn;
import '../../margin/margin_work.dart';
import 'package:notation_content/models/canvas_models.dart';
import '../../review/mastery_repository.dart' show MasteryEntry, MasteryRepository;
import '../../style/job_colors.dart' show doneColor;
import '../../widgets/chat_text.dart';
import '../../widgets/needs_model.dart';

/// Host contract exposing only what [EditorMathCoordinator] needs from `_FixedPageNoteEditorState`.
abstract interface class EditorMathHost {
  BuildContext get context;
  bool get mounted;
  Future<void> get ready;

  String get noteId;
  bool get infinite;
  double get paperWidth;
  double heightOf(int page);
  int get pageCount;
  CanvasInteractionMode get mode;
  (int, double) visiblePage();
  double pageTop(int page);
  double get rulerExtent;
  double get pageScale;
  ScrollController get pageScroll;

  bool isOn(Feature feature);
  LockMode get lockMode;

  NoteRepository get repository;
  CardRepository? get cards;
  AiService? get ai;
  MasteryRepository? get masteryLog;
  InkRecognizer? get mathReader;
  NoteInkReader get reader;
  InkPrefetcher? get ink;

  Map<int, List<DrawingStroke>> get strokesPerPage;
  List<DrawingStroke> get selection;
  int get selectedStrokePage;

  Future<void> startInk();
  void wantLiveMathCheck(bool want);
  void inkShows(VoidCallback fn);
  Future<Uint8List> picturePage(int page, ImagePreset preset, {required bool seeThrough, Rect? area, double? across});

  MarginModel get margin;
  void scrollTo(int page, double y);

  bool get assistantOpen;
  bool get roomForSidePanel;
  void toggleAssistant();
  AssistantChat? get assistant;

  /// Cross-part coupling to `EditorStudyTools.truthTableButton`.
  Widget truthTableButton(String latex);
}

/// Coordinates continuous maths checking, step-by-step maths hints, and "Check my work".
/// Owns its marker, marks list, hint levels, work clusters/cache, cancellation token, and timers.
class EditorMathCoordinator extends ChangeNotifier implements WorkCheckApi {
  final EditorMathHost host;

  EditorMathCoordinator(this.host);

  /// Whether continuous maths checking is active.
  bool checkOn = false;

  /// The lines of maths that were checked, and the current marks beside them.
  final MathMarker marker = MathMarker();
  List<MathMark> marks = const [];

  /// How far the hints of a wrong line of maths went, while the note is open.
  final Map<String, int> hintLevels = {};

  /// The marks of "Check my work", the lines of each page, cached readings, and active cancel token.
  late final WorkMarks workMarks = WorkMarks(
    lines: workLines,
    changed: _workChanged,
    onAskTutor: host.ai == null ? null : (question, page) => unawaited(askTutorAbout(question, page)),
  );
  final PageClusters workClusters = PageClusters();
  final Map<String, String> workRead = {};
  AiCancel? workCancel;

  Timer? _marksTimer;
  final Set<Timer> _sheetTimers = {};
  bool _disposed = false;

  /// Schedules a debounced refresh of the maths marks after writing changes.
  void scheduleRefreshMarks([Duration delay = const Duration(milliseconds: 250)]) {
    if (_disposed || !checkOn) return;
    _marksTimer?.cancel();
    _marksTimer = Timer(delay, () {
      _marksTimer = null;
      if (!_disposed && host.mounted && checkOn) refreshMarks();
    });
  }

  /// Cancels any pending marks refresh timer without disposing the coordinator.
  void cancelTimers() {
    _marksTimer?.cancel();
    _marksTimer = null;
    for (final t in _sheetTimers) {
      t.cancel();
    }
    _sheetTimers.clear();
  }

  @override
  void dispose() {
    _disposed = true;
    cancelTimers();
    workCancel?.cancel();
    workCancel = null;
    hintLevels.clear();
    workRead.clear();
    super.dispose();
  }

  void _notifyChanged() {
    if (!_disposed) notifyListeners();
  }

  Timer _trackTimer(Timer timer) {
    _sheetTimers.add(timer);
    return timer;
  }

  void _cancelTracked(Timer? timer) {
    if (timer == null) return;
    timer.cancel();
    _sheetTimers.remove(timer);
  }

  // ---------------------------------------------------------------------------
  // Continuous maths check (editor_math_check.dart)
  // ---------------------------------------------------------------------------

  /// Starts or stops checking to match the tool being on and the readers being there.
  void syncMathCheck() {
    final want = host.isOn(Feature.checkMaths) && host.mathReader != null;
    if (want == checkOn) {
      if (want) unawaited(host.startInk());
      return;
    }
    checkOn = want;
    host.wantLiveMathCheck(want); // (a guest: the host reads by lines for it)
    unawaited(host.startInk().then((_) {
      if (_disposed || !host.mounted) return;
      host.inkShows(() => marks = want ? currentMarks() : const []);
      _notifyChanged();
    }));
  }

  List<MathMark> currentMarks() {
    final ink = host.ink;
    final read = ink?.readings() ?? const [];
    final found = marker.mark(
      [for (final r in read) (page: r.block.page, key: r.block.key, rect: r.block.bounds, latex: r.latex)],
      others: {for (final r in read) r.block.key: ink!.othersOf(r.block.key)},
    );
    // a line that is marked as a mistake is read once more, another way, in the background: the writing may have been misread (by the
    // device that reads: a guest of a live session gets the other readings from the host)
    if (host.reader.readsNow) {
      for (final m in found) {
        if (m.check.isProblem) unawaited(ink?.lookAgain(m.key) ?? Future<void>.value());
      }
    }
    return found;
  }

  /// The marks as the writing is now (it may have changed since the lines were read: a line that changed has no
  /// formula until it is read again, and its mark goes).
  void refreshMarks() {
    if (_disposed) return;
    final found = currentMarks();
    final same = found.length == marks.length &&
        !found.asMap().entries.any((e) =>
            e.value.key != marks[e.key].key ||
            !identical(e.value.check, marks[e.key].check) ||
            e.value.doubtful != marks[e.key].doubtful ||
            e.value.latex != marks[e.key].latex ||
            e.value.rect != marks[e.key].rect);
    if (same) return;
    if (host.mounted) {
      host.inkShows(() => marks = found);
      _notifyChanged();
    }
  }

  /// The marks of one page, beside the lines they are about.
  List<Widget> markWidgets(int pageIndex) => [
        if (checkOn)
          for (final m in marks)
            if (m.page == pageIndex && (m.check.verdict == null || !workCovers(m.key))) _markBadge(m),
      ];

  (IconData, Color) _verdictIcon(BuildContext context, LineCheck c, bool doubtful) {
    final scheme = Theme.of(context).colorScheme;
    return switch (c.verdict) {
      _ when doubtful => (Symbols.help_outline, marginWarn),
      Verdict.right => (Symbols.check_circle, doneColor(context)),
      Verdict.rounded => (Symbols.check_circle_outline, doneColor(context)),
      Verdict.wrong => (Symbols.cancel, scheme.error),
      Verdict.lost || Verdict.widened => (Symbols.warning_amber_rounded, marginWarn),
      null => (Symbols.calculate, scheme.onSurfaceVariant),
    };
  }

  Widget _markBadge(MathMark m) {
    final c = m.check;
    final theme = Theme.of(host.context);
    final (icon, color) = _verdictIcon(host.context, c, m.doubtful);
    final answer = c.verdict == null && c.answer != null;
    return Positioned(
      left: math.min(m.rect.right + 6, host.paperWidth - (answer ? 90 : 30)),
      top: m.rect.center.dy - 14,
      child: IgnorePointer(
        ignoring: host.mode == CanvasInteractionMode.draw, // (the pen draws there; tap it in another mode)
        child: GestureDetector(
          key: ValueKey('math-mark-${m.doubtful ? 'unsure' : c.verdict?.name ?? 'answer'}'),
          behavior: HitTestBehavior.opaque,
          onTap: () => unawaited(explainMark(m)),
          child: answer
              ? Chip(
                  visualDensity: VisualDensity.compact,
                  label: Math.tex(
                    '= ${c.answer}',
                    textStyle: theme.textTheme.bodyMedium,
                    onErrorFallback: (_) => Text.verbatim('= ${c.answer}'),
                  ),
                )
              : Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  child: Icon(icon, color: color, size: 22),
                ),
        ),
      ),
    );
  }

  String _headline(LineCheck c) => switch (c.verdict) {
        Verdict.right => tr('This looks right'),
        Verdict.rounded => tr('Right, up to rounding'),
        Verdict.wrong => switch (c.reason) {
            Reason.arithmetic => tr('The sum does not work out'),
            Reason.identity => tr('The two sides are not equal'),
            Reason.derivative => tr('That is not the derivative'),
            Reason.integral => tr('That is not the integral'),
            Reason.limit => tr('That is not the limit'),
            Reason.notSolution => tr('That does not solve the line above'),
            Reason.order => tr('This is not true'),
            Reason.matrix => tr('These matrices are not equal'),
            Reason.shape => tr('The sizes of these matrices do not fit'),
            Reason.singular => tr('This matrix has no inverse'),
            Reason.congruence => tr('These are not congruent'),
            Reason.notEquivalent => tr('These are not equivalent'),
            Reason.units => tr('The units do not fit'),
            Reason.chemistry => tr('The equation is not balanced'),
            _ => tr('This does not follow from the line above'),
          },
        Verdict.lost => tr('A solution of the line above is lost'),
        Verdict.widened => tr('This lets in a solution the line above did not have'),
        null => tr('Result'),
      };

  String _expectedLabel(LineCheck c) => switch (c.reason) {
        Reason.chemistry => tr('Balanced:'),
        Reason.lostSolution => tr('The solution that is missing:'),
        Reason.extraSolution => tr('The solution that is new:'),
        Reason.notImplied => tr('This does not hold for:'),
        Reason.step || Reason.notSolution || Reason.setDiffers => tr('The line above has:'),
        _ => tr('It should be:'),
      };

  String _counterLabel(LineCheck c) => switch (c.reason) {
        Reason.shape => tr('The sizes are:'),
        Reason.singular => tr('Its determinant:'),
        Reason.setDiffers => tr('They differ at:'),
        Reason.units => tr('The units are:'),
        _ => c.verdict == Verdict.wrong && c.reason != Reason.arithmetic ? tr('For example:') : tr('It works out to:'),
      };

  /// [tex] drawn as a formula. What the model reads may be an environment (`\begin{array}...`, line breaks) that the
  /// formula widget cannot lay out (it throws in the layout, where nothing can catch it): that is shown as it is.
  ///
  /// [generated]: it was written by the checker (a `pmatrix` of numbers), not read from the writing, so the environment is safe.
  Widget formula(String tex, {bool generated = false}) => Builder(
        builder: (context) {
          final theme = Theme.of(context);
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: !generated && RegExp(r'\\begin|\\end|\\\\|&').hasMatch(tex)
                  ? Text.verbatim(tex, style: theme.textTheme.bodyMedium?.copyWith(fontFamily: 'monospace'))
                  : Math.tex(tex, textStyle: theme.textTheme.titleMedium, onErrorFallback: (_) => Text.verbatim(tex)),
            ),
          );
        },
      );

  /// What is known about one line, as it is told in the sheet: what was read (unless [showRead] is false: the sheet shows
  /// it in a field to correct), what is wrong and what it should be.
  List<Widget> _markBody(BuildContext context, String latex, LineCheck c, {bool showRead = true, bool doubtful = false, bool withIcon = false}) {
    final theme = Theme.of(context);
    final title = Text(
      c.isNothing ? tr('Nothing to check in this line') : (doubtful ? tr('I am not sure I read this right') : _headline(c)),
      style: theme.textTheme.titleMedium,
    );
    final header = !withIcon
        ? title
        : Row(children: [
            Icon(_verdictIcon(context, c, doubtful).$1, color: _verdictIcon(context, c, doubtful).$2, size: 24),
            const SizedBox(width: 8),
            Expanded(child: title),
          ]);
    return [
      header,
      if (doubtful) ...[
        const SizedBox(height: 4),
        Text(
          tr('As I read it, this is a mistake, but the writing can be read another way (below). Pick what you wrote:'),
          style: theme.textTheme.bodySmall,
        ),
      ],
      if (showRead) ...[
        const SizedBox(height: 8),
        Text(tr('I read:'), style: theme.textTheme.labelMedium),
        formula(latex),
      ],
      if (c.note != null) ...[
        const SizedBox(height: 8),
        for (final line in c.note!.split('\n')) Text(line, style: theme.textTheme.bodyMedium),
      ],
      if (c.counter != null) ...[
        const SizedBox(height: 8),
        Text(_counterLabel(c), style: theme.textTheme.labelMedium),
        formula(c.counter!, generated: true),
      ],
      if (c.expected != null) ...[
        const SizedBox(height: 8),
        Text(_expectedLabel(c), style: theme.textTheme.labelMedium),
        formula(c.expected!, generated: true),
      ],
      if (c.answer != null) ...[
        const SizedBox(height: 8),
        formula('= ${c.answer}', generated: true),
      ],
      if (c.isNothing)
        if (answerFor(latex) case final answer?) ...[
          const SizedBox(height: 8),
          formula('= $answer'),
        ],
    ];
  }

  /// Under a line in the sheet: the other readings of it to pick from (when there are some), or the button that has the formula reader look
  /// at it again, with a thinner and a thicker pen. [pick] puts a reading in the field of the line.
  List<Widget> _otherReadings(
    BuildContext context,
    int i,
    List<TextEditingController> edits,
    List<String?> latex,
    List<String>? keys,
    Set<int> asking,
    List<String> others,
    ValueChanged<String> pick,
    StateSetter setSheet,
  ) {
    final ink = host.ink;
    if (keys == null || ink == null || latex[i] == null || host.mathReader == null) return const [];
    final theme = Theme.of(context);
    final key = keys[i];
    if (others.isNotEmpty) {
      return [
        const SizedBox(height: 8),
        Text(tr('Or did you write:'), style: theme.textTheme.labelMedium),
        Wrap(spacing: 8, runSpacing: 4, children: [
          for (var k = 0; k < others.length; k++)
            ActionChip(
              key: ValueKey('math-check-other-$i-$k'),
              label: Math.tex(others[k], textStyle: theme.textTheme.bodyLarge, onErrorFallback: (_) => Text.verbatim(others[k])),
              onPressed: () => pick(others[k]),
            ),
        ]),
      ];
    }
    if (ink.lookedAgain(key) && !asking.contains(i)) {
      return [const SizedBox(height: 8), Text(tr('Looked again: it reads the same'), style: theme.textTheme.bodySmall)];
    }
    if (asking.contains(i)) {
      return [const SizedBox(height: 8), Text(tr('Looking again...'), style: theme.textTheme.bodySmall)];
    }
    return [
      const SizedBox(height: 8),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          key: ValueKey('math-check-look-again-$i'),
          icon: const Icon(Symbols.visibility),
          label: Text(tr('Read it again')),
          onPressed: () async {
            asking.add(i);
            setSheet(() {});
            await ink.lookAgain(key);
            asking.remove(i);
            if (host.mounted) setSheet(() {});
          },
        ),
      ),
    ];
  }

  Widget _checkNote(BuildContext context) => Text(
        tr('Checked by working it out in numbers on this device. If the writing was read wrongly, correct it above: the check is done again.'),
        style: Theme.of(context).textTheme.bodySmall,
      );

  /// A field with what was read, to correct when the model read the writing wrongly.
  Widget _correctionField(BuildContext context, TextEditingController controller, ValueChanged<String> onChanged, {Key? key}) => TextField(
        enableIMEPersonalizedLearning: !host.repository.locks.unlocked.contains(host.noteId),
        key: key,
        controller: controller,
        onChanged: onChanged,
        minLines: 1,
        maxLines: 3,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontFamily: 'monospace'),
        decoration: InputDecoration(
          labelText: tr('I read (correct it if it is wrong):'),
          isDense: true,
          border: const OutlineInputBorder(),
        ),
      );

  /// The flashcard for the mistake of a line, when there is one to keep: the line is wrong, the card repository is there and the
  /// flashcards are on.
  Flashcard? _cardFor(int page, String latex, LineCheck? check) {
    if (host.cards == null || !host.isOn(Feature.flashcards) || check == null) return null;
    return mistakeCard(
      latex,
      check,
      headline: _headline(check),
      expectedLabel: _expectedLabel(check),
      counterLabel: _counterLabel(check),
      page: page,
    );
  }

  /// The button that keeps the mistake of line [i] as a flashcard (nothing when there is none to keep); it closes the sheet it is in.
  List<Widget> _keepCardButton(BuildContext sheet, int i, int page, String latex, LineCheck check) {
    final card = _cardFor(page, latex, check);
    if (card == null) return const [];
    return [
      const SizedBox(height: 8),
      OutlinedButton.icon(
        key: ValueKey('math-check-keep-card-$i'),
        icon: const Icon(Symbols.style),
        label: Text(tr('Keep this mistake as a flashcard')),
        onPressed: () async {
          final messenger = ScaffoldMessenger.of(host.context);
          final added = await host.cards!.addAll(host.noteId, [card]);
          if (!host.mounted) return;
          messenger.showSnackBar(SnackBar(
            content: Text(added > 0 ? tr('Kept it as a flashcard, to ask again later') : tr('This mistake is a flashcard already')),
          ));
          if (sheet.mounted) Navigator.pop(sheet);
        },
      ),
    ];
  }

  /// Scrolls the pages so that the line of [m] is in the top half of the screen, above the card that tells about it.
  void _showLineAbove(MathMark m) {
    if (host.infinite || !host.pageScroll.hasClients) return;
    final height = MediaQuery.of(host.context).size.height;
    final y = host.pageTop(m.page) + host.rulerExtent + m.rect.center.dy * host.pageScale;
    final top = host.pageScroll.offset;
    if (y > top + height * 0.4 || y < top + 60) {
      unawaited(host.pageScroll.animateTo(
        (y - height * 0.2).clamp(0.0, host.pageScroll.position.maxScrollExtent),
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      ));
    }
  }

  /// What a mark says, in a small card under the line (the line stays in sight above it): the verdict, what was read, what is wrong
  /// and what it should be, for that line only. When the reading is doubtful the card first asks what was written, and tells the verdict
  /// after that. "Whole solution" opens the sheet with every line of the worked solution.
  Future<void> explainMark(MathMark m) async {
    final latex = [for (final l in m.solution) l.latex];
    final keys = [for (final l in m.solution) l.key];
    final i = m.index;
    final edit = TextEditingController(text: latex[i] ?? '');
    final asking = <int>{};
    var checks = checkLines(latex);
    var confirmed = false; // (the person said the reading is what was written)
    var fixing = false; // (the field with the reading is open)
    Timer? later;
    void change(String v, StateSetter setCard) {
      latex[i] = v.trim().isEmpty ? null : v.trim();
      checks = checkLines(latex);
      if (latex[i] != null) {
        _cancelTracked(later);
        later = _trackTimer(Timer(const Duration(milliseconds: 350), () {
          _sheetTimers.remove(later);
          host.ink?.correct(keys[i], latex[i]!);
          refreshMarks();
        }));
      }
      setCard(() {});
    }

    List<String> others() => [
          for (final o in host.ink?.othersOf(keys[i]) ?? const <String>[])
            if (!sameReading(o, latex[i] ?? '')) o,
        ];
    _showLineAbove(m);
    var whole = false;
    var sheetBuilt = false;
    final scrimBarrier = Theme.of(host.context).colorScheme.scrim.withValues(alpha: 0.12);
    try {
      await showModalBottomSheet<void>(
        context: host.context,
        showDragHandle: true,
        isScrollControlled: true,
        barrierColor: scrimBarrier,
        builder: (sheet) {
          sheetBuilt = true;
          return _DisposeOnUnmount(
            onDispose: () {
              _cancelTracked(later);
              edit.dispose();
            },
            child: StatefulBuilder(
              builder: (sheet, setCard) {
                final c = checks[i];
                final other = others();
                final doubtful = c.isProblem && !confirmed && latex[i] != null && readsOtherwise(latex, i, other);
                final theme = Theme.of(sheet);
                return SafeArea(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: MediaQuery.of(sheet).size.height * 0.45),
                    child: SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(20, 0, 20, 12 + MediaQuery.of(sheet).viewInsets.bottom),
                      child: Column(
                        key: const ValueKey('math-check-card'),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (latex[i] == null) Text(tr('A line could not be read'), style: theme.textTheme.bodyMedium),
                          if (doubtful) ...[
                            Row(children: [
                              const Icon(Symbols.help_outline, color: marginWarn, size: 24),
                              const SizedBox(width: 8),
                              Expanded(child: Text(tr('Did you write one of these?'), style: theme.textTheme.titleMedium)),
                            ]),
                            const SizedBox(height: 4),
                            Text(
                              tr('As I read it, this is a mistake, but the writing can be read another way (below). Pick what you wrote:'),
                              style: theme.textTheme.bodySmall,
                            ),
                            const SizedBox(height: 8),
                            Wrap(spacing: 8, runSpacing: 4, children: [
                              ChoiceChip(
                                key: ValueKey('math-check-keep-reading-$i'),
                                selected: true,
                                label: Math.tex(latex[i]!, textStyle: theme.textTheme.bodyLarge, onErrorFallback: (_) => Text.verbatim(latex[i]!)),
                                onSelected: (_) => setCard(() => confirmed = true),
                              ),
                              for (var k = 0; k < other.length; k++)
                                ActionChip(
                                  key: ValueKey('math-check-other-$i-$k'),
                                  label: Math.tex(other[k], textStyle: theme.textTheme.bodyLarge, onErrorFallback: (_) => Text.verbatim(other[k])),
                                  onPressed: () {
                                    edit.text = other[k];
                                    change(other[k], setCard);
                                  },
                                ),
                            ]),
                          ] else ...[
                            ..._markBody(sheet, edit.text, c, withIcon: true),
                            ...mathHelp(i, m.page, latex, c, keys[i]),
                            if (i > 0 && latex[i - 1] != null && c.isProblem && c.expected == null) ...[
                              const SizedBox(height: 8),
                              Opacity(
                                opacity: 0.6,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(tr('The line above:'), style: theme.textTheme.labelMedium),
                                    formula(latex[i - 1]!),
                                  ],
                                ),
                              ),
                            ],
                          ],
                          const SizedBox(height: 8),
                          Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                            OutlinedButton.icon(
                              key: ValueKey('math-check-fix-$i'),
                              icon: const Icon(Symbols.edit, size: 18),
                              label: Text(tr('Fix reading')),
                              onPressed: () => setCard(() => fixing = !fixing),
                            ),
                            if (latex.length > 1)
                              TextButton(
                                key: const ValueKey('math-check-whole'),
                                onPressed: () {
                                  whole = true;
                                  Navigator.pop(sheet);
                                },
                                child: Text(tr('Whole solution')),
                              ),
                          ]),
                          if (fixing) ...[
                            const SizedBox(height: 8),
                            _correctionField(sheet, edit, (v) => change(v, setCard), key: ValueKey('math-check-edit-$i')),
                            formula(edit.text),
                            if (!doubtful)
                              ..._otherReadings(sheet, i, [edit], latex, keys, asking, other, (v) {
                                edit.text = v;
                                change(v, setCard);
                              }, setCard),
                          ],
                          host.truthTableButton(edit.text),
                          ..._keepCardButton(sheet, i, m.page, edit.text, c),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          );
        },
      );
    } finally {
      _cancelTracked(later);
      if (!sheetBuilt) edit.dispose();
    }
    if (whole && host.mounted) {
      await checkSheet(latex: latex, keys: keys, page: m.page, focus: i);
    }
  }

  /// The sheet that tells how lines of maths were checked (as one worked solution): for each line what was read (in a field
  /// to correct, and the line is checked again), what is wrong and what it should be. [keys] (one for each line) say which
  /// writing a correction belongs to, when the lines are on the pages and corrections stay while the note is open; [focus]
  /// is the line to show and mark out.
  Future<void> checkSheet({required List<String?> latex, List<String>? keys, required int page, int focus = -1}) async {
    final edits = [for (final l in latex) TextEditingController(text: l ?? '')];
    final spots = [for (var i = 0; i < latex.length; i++) GlobalKey()];
    Timer? later;
    final asking = <int>{}; // (the lines that are being read again)
    var checks = checkLines(latex);
    // what was typed (or picked) for line [i]: the lines are checked again, and the correction is kept for the writing
    void edit(int i, String v, StateSetter setSheet) {
      latex[i] = v.trim().isEmpty ? null : v.trim();
      checks = checkLines(latex);
      if (keys != null && latex[i] != null) {
        _cancelTracked(later);
        later = _trackTimer(Timer(const Duration(milliseconds: 350), () {
          _sheetTimers.remove(later);
          host.ink?.correct(keys[i], latex[i]!);
          refreshMarks();
        }));
      }
      setSheet(() {});
    }

    // the other readings of line [i] that were made (the formula reader looked at it with a thinner and a thicker pen) and differ from what is there
    List<String> otherReadings(int i) => keys == null
        ? const []
        : [
            for (final o in host.ink?.othersOf(keys[i]) ?? const <String>[])
              if (!sameReading(o, latex[i] ?? '')) o,
          ];

    await showModalBottomSheet<void>(
      context: host.context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) {
          if (focus >= 0 && focus < spots.length) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              final c = spots[focus].currentContext;
              if (c != null && c.mounted) Scrollable.ensureVisible(c, duration: Duration.zero);
            });
          }
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
                child: Column(
                  key: const ValueKey('math-check-sheet'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < latex.length; i++) ...[
                      Container(
                        key: spots[i],
                        padding: i == focus ? const EdgeInsets.all(8) : EdgeInsets.zero,
                        decoration: i == focus
                            ? BoxDecoration(
                                color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.35),
                                borderRadius: BorderRadius.circular(8),
                              )
                            : null,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (latex[i] == null) Text(tr('A line could not be read'), style: Theme.of(context).textTheme.bodyMedium),
                            ..._markBody(context, edits[i].text, checks[i], showRead: false, doubtful: checks[i].isProblem && readsOtherwise(latex, i, otherReadings(i))),
                            if (!(checks[i].isProblem && readsOtherwise(latex, i, otherReadings(i)))) ...mathHelp(i, page, latex, checks[i], keys?[i] ?? 'p$page:$i'),
                            const SizedBox(height: 12),
                            _correctionField(context, edits[i], (v) => edit(i, v, setSheet), key: ValueKey('math-check-edit-$i')),
                            formula(edits[i].text),
                            ..._otherReadings(context, i, edits, latex, keys, asking, otherReadings(i), (v) {
                              edits[i].text = v;
                              edit(i, v, setSheet);
                            }, setSheet),
                            host.truthTableButton(edits[i].text),
                            ..._keepCardButton(context, i, page, edits[i].text, checks[i]),
                          ],
                        ),
                      ),
                      if (i < latex.length - 1) const Divider(height: 28),
                    ],
                    const SizedBox(height: 12),
                    _checkNote(context),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    _cancelTracked(later);
    // The sheet is still sliding out (a swipe down returns early) and its fields read these, so they go once it is gone.
    Future<void>.delayed(const Duration(milliseconds: 600), () {
      for (final e in edits) {
        e.dispose();
      }
    });
  }

  /// Checks the maths in the selection now (the button over a selection), whether or not the tool that does it
  /// all the time is on: each line is read, and the lines are checked as one worked solution. What was read can be
  /// corrected in the sheet, and the lines are checked again.
  Future<void> checkSelectedMaths() async {
    final reader = host.mathReader;
    final strokes = List.of(host.selection);
    if (reader == null || strokes.isEmpty) return;
    final page = host.selectedStrokePage;
    final messenger = ScaffoldMessenger.of(host.context);
    if (reader.status != HandwritingStatus.installed) {
      showNeedsModel(host.context, reader, tr('The formula model is needed to check maths.'));
      return;
    }
    final rows = [...clusterStrokes(page, strokes, rows: true)]..sort((a, b) => a.bounds.top.compareTo(b.bounds.top));
    if (rows.isEmpty) return;
    messenger.showSnackBar(SnackBar(content: Text(tr('Checking...')), duration: const Duration(seconds: 30)));
    final latex = <String?>[];
    for (final row in rows) {
      try {
        Future<String> read() => reader.recognize(row.strokes);
        latex.add((await (host.ink?.exclusive(read) ?? read())).trim());
      } catch (_) {
        latex.add(null);
      }
      if (!host.mounted) return;
      await Future<void>.delayed(const Duration(milliseconds: 40)); // (the screen gets a turn)
    }
    messenger.hideCurrentSnackBar();
    if (!host.mounted) return;
    await checkSheet(latex: latex, page: page);
  }

  // ---------------------------------------------------------------------------
  // Maths hints (editor_math_hint.dart)
  // ---------------------------------------------------------------------------

  /// The help for line [i] of [latex], or nothing when the line is not wrong. [key] names the line for as long as the note is open: the
  /// hint level reached is kept for it.
  List<Widget> mathHelp(int i, int page, List<String?> latex, LineCheck c, String key) {
    final line = latex[i];
    if (line == null || c.verdict != Verdict.wrong) return const [];
    final ai = host.ai;
    return [
      const SizedBox(height: 8),
      _MathHelpPanel(
        key: ValueKey('math-help-$i'),
        help: MathHelp(above: i > 0 ? latex[i - 1] : null, line: line, check: c, number: i + 1),
        level: hintLevels[key] ?? 0,
        formula: formula,
        ai: ai != null && ai.canSummarize ? ai : null,
        onLevel: (level) {
          hintLevels[key] = level;
          // the corrected line was asked for: the mistake is kept as a low mark for this place (levels 1 and 2 do not count)
          if (level >= 3) unawaited(_hintMastery(key, page));
        },
      ),
    ];
  }

  /// Records a low mastery mark for a line where the student revealed the corrected line (level 3).
  Future<void> recordHintMastery(String key, int page) => _hintMastery(key, page);

  Future<void> _hintMastery(String key, int page) async {
    final log = host.masteryLog;
    if (log == null || !_HintKept.instance.once('${host.noteId}/$key')) return;
    await log.add(MasteryEntry.now(host.noteId, 0.1, page: page, kind: MasteryEntry.quiz, ref: 'maths hint'));
  }

  // ---------------------------------------------------------------------------
  // Check my work (editor_work_check.dart)
  // ---------------------------------------------------------------------------

  /// The lines of writing of [page] as they are now, by the key of their strokes: the same lines the maths check reads.
  Map<String, Rect> workLines(int page) => {
        for (final c in workClusters.of(page, host.strokesPerPage[page] ?? const <DrawingStroke>[], rows: true)) c.key: c.bounds,
      };

  /// Checks the work on [page] (from 0), marks the lines in the margin and gives back what was found. A check that is still going is
  /// stopped.
  Future<WorkResult> checkMyWork(int page, {AiCancel? cancel}) async {
    await host.ready;
    cancel ??= AiCancel();
    // (two checks of one turn have the same, which is not to be stopped by the second)
    if (!identical(workCancel, cancel)) workCancel?.cancel();
    workCancel = cancel;
    final check = WorkCheck(
      rows: workRows,
      again: workAgain,
      ai: host.ai,
      picture: workPicture,
      maySend: workMaySend,
    );
    final result = await check.run(page: page, cancel: cancel);
    if (!host.mounted || cancel.cancelled) return result;
    workMarks.show(page, result);
    return result;
  }

  /// The margin and the badges of the maths check are brought up to date (only one of the two marks a line).
  void _workChanged() {
    if (_disposed || !host.mounted) return;
    host.margin.refresh();
    host.inkShows(() {});
    _notifyChanged();
  }

  /// Whether the margin marks the line [key] of the maths check now.
  bool workCovers(String key) => host.margin.marks.any((m) => m.kind == 'work' && m.block == key);

  Future<List<WorkRow>> workRows(int page, Rect? area, AiCancel? cancel) async {
    if (page < 0 || page >= host.pageCount) return const [];
    await host.reader.restore(); // (what was read at an earlier time is not read again)
    if (!host.mounted) return const [];
    final rows = [
      for (final c in workClusters.of(page, host.strokesPerPage[page] ?? const <DrawingStroke>[], rows: true))
        if (area == null || area.contains(c.bounds.center)) c,
    ];
    final reader = host.mathReader;
    final canRead = reader != null && reader.status == HandwritingStatus.installed;
    final out = <WorkRow>[];
    for (final row in rows.take(WorkCheck.maxLines + 1)) {
      if (cancel?.cancelled ?? false) break;
      final text = host.ink?.lookupText(row.strokes);
      var latex = host.ink?.lookupMath(row.strokes) ?? workRead[row.key];
      // (a line that was read as words is not given to the checker)
      final words = WorkCheck.readAsWords(row, text);
      if (latex == null && canRead && !words) {
        try {
          Future<String> read() => reader.recognize(row.strokes);
          latex = workRead[row.key] = (await (host.ink?.exclusive(read) ?? read())).trim();
        } catch (e) {
          debugPrint('a line could not be read to check it: $e');
        }
        if (!host.mounted) return const [];
        await Future<void>.delayed(const Duration(milliseconds: 40)); // (the screen gets a turn)
      }
      out.add(WorkRow(key: row.key, bounds: row.bounds, latex: words ? null : latex, text: text));
    }
    return out;
  }

  /// The other readings of a line, for a mistake that may be a misreading.
  Future<List<String>> workAgain(WorkRow row) async {
    final reader = host.mathReader;
    final known = host.ink?.othersOf(row.key) ?? const <String>[];
    if (known.isNotEmpty || reader == null || reader.status != HandwritingStatus.installed) return known;
    final page = pageOfWorkRow(row.key);
    final cluster = workClusters
        .of(page, host.strokesPerPage[page] ?? const <DrawingStroke>[], rows: true)
        .where((c) => c.key == row.key)
        .firstOrNull;
    if (cluster == null) return const [];
    try {
      Future<List<String>> read() => reader.recognizeAgain(cluster.strokes);
      return await (host.ink?.exclusive(read) ?? read());
    } catch (e) {
      debugPrint('a line could not be read again: $e');
      return const [];
    }
  }

  int pageOfWorkRow(String key) => host.strokesPerPage.keys.where((p) => workLines(p).containsKey(key)).firstOrNull ?? 0;

  Future<AiImage?> workPicture(int page, Rect area) async {
    if (!host.mounted || host.infinite) return null;
    final shown = area.intersect(Rect.fromLTWH(0, 0, host.paperWidth, host.heightOf(page)));
    if (shown.isEmpty) return null;
    final png = await host.picturePage(page, ImagePreset.web, seeThrough: false, area: shown, across: (shown.width * 2).clamp(64.0, 1024.0));
    return prepareAiImage(png, label: tr('Page {n}', {'n': page + 1}));
  }

  /// The writing of a locked note does not go to a service somewhere else.
  Future<bool> workMaySend() async {
    final provider = host.ai?.provider;
    if (provider is! OffDevice || !(provider as OffDevice).sendsOffDevice) return true;
    return host.lockMode == LockMode.none && await host.repository.locks.lockModeOf(host.noteId) == 0;
  }

  /// "Ask the tutor" about a line: the tutor is switched on for this note and asked with what the check found. The question holds what
  /// was written, so it changes nothing.
  Future<void> askTutorAbout(String question, int page) async {
    if (!host.assistantOpen || !host.roomForSidePanel) host.toggleAssistant();
    final chat = host.assistant;
    if (chat == null || chat.busy) return;
    chat.tutor = true;
    await chat.ask(question, answerOnly: true, about: {host.noteId});
  }

  /// A row of the list of a check was tapped: to the line, and its mark is opened (a list kept from before has no marks).
  void showWorkLine(WorkLine line) {
    if (line.page >= host.pageCount) return;
    host.scrollTo(line.page, line.bounds.top);
    host.margin.wanted.value = 'work:${line.page}:${line.block}';
  }

  /// What the conversation's "Check my work" runs: the check, and whether the model may then be asked about what it found.
  Future<({WorkResult result, bool mayAsk})> checkForChat(int page, AiCancel cancel) async {
    final result = await checkMyWork(page, cancel: cancel);
    return (result: result, mayAsk: host.ai?.provider?.state == ProviderState.ready && await workMaySend());
  }

  /// Checks the work on [page] (1-indexed, or the visible page when null) for the extension/agent [WorkCheckApi].
  @override
  Future<String> checkWork(int? page) async {
    if (!host.mounted) throw ExtensionError('The note was closed.');
    if (host.infinite) throw ExtensionError('This note is an infinite canvas: its work cannot be checked page by page.');
    final i = (page ?? host.visiblePage().$1 + 1) - 1;
    if (i < 0 || i >= host.pageCount) throw ExtensionError('There is no page ${i + 1}: the note has ${host.pageCount} pages.');
    final result = await checkMyWork(i, cancel: host.assistant?.turnCancel);
    host.assistant?.showWork(result);
    return result.asText();
  }
}

/// The lines whose mastery entry was written already in this run (a line is counted once, however often its sheet is opened).
class _HintKept {
  static final instance = _HintKept();
  final _done = <String>{};
  bool once(String key) => _done.add(key);
}

class _DisposeOnUnmount extends StatefulWidget {
  final VoidCallback onDispose;
  final Widget child;

  const _DisposeOnUnmount({required this.onDispose, required this.child});

  @override
  State<_DisposeOnUnmount> createState() => _DisposeOnUnmountState();
}

class _DisposeOnUnmountState extends State<_DisposeOnUnmount> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _MathHelpPanel extends StatefulWidget {
  final MathHelp help;
  final int level;
  final Widget Function(String tex, {bool generated}) formula;
  final AiService? ai;
  final ValueChanged<int> onLevel;

  const _MathHelpPanel({
    super.key,
    required this.help,
    required this.level,
    required this.formula,
    required this.ai,
    required this.onLevel,
  });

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
          for (final s in widget.help.explanation())
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: _step(s)),
            ),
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
