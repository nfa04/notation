import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_symbols_icons/symbols.dart';

import 'package:notation_content/data/note_data.dart';
import '../../data/note_repository.dart';
import '../../features/feature.dart';
import '../../ink/ink_clusters.dart';
import '../../ink/ink_grouping.dart' show strokeBounds;
import '../../ink/ink_looks.dart';
import '../../ink/ink_prefetcher.dart';
import '../../ink/ink_recognizer.dart';
import '../../ink/ink_spelling.dart';
import '../../ink/math_marks.dart';
import '../../ink/note_ink_reader.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../markdown/markdown_table.dart' show tableText;
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/models/ink_link.dart';
import '../../models/ink_table.dart';
import '../../models/undo_stack.dart';
import '../../review/vocabulary.dart' show VocabularyEntry, vocabularyFromRows;
import '../../spelling/spell_service.dart';
import '../../style/paper_tokens.dart';
import '../../style/platform_dialog.dart';
import '../../widgets/note_picker_dialog.dart';
import '../../widgets/shown_ink_text.dart';
import '../ink_reader_controller.dart';
import '../onnx_places.dart';
import 'editor_chrome_widgets.dart';

/// Host contract between `_FixedPageNoteEditorState` and [EditorInkFeatures].
abstract interface class EditorInkFeaturesHost {
  bool get mounted;
  BuildContext get context;
  void updateState(VoidCallback fn);

  String get noteId;
  NoteRepository get repository;
  InkRecognizer? get handwriting;
  InkRecognizer? get mathRecognizer;
  SpellService? get spell;
  void Function(String noteId)? get onOpenNote;
  void Function(String noteId, int? page)? get onOpenNoteAt;

  NoteInkReader get reader;
  InkReaderController get inkView;

  Map<String, InkLook> get inkLooks;
  Map<int, List<DrawingStroke>> get strokesPerPage;
  Map<int, List<TextBoxWidgetModel>> get textBoxesPerPage;
  Set<DrawingStroke> get eraseKept;

  List<DrawingStroke> get selection;
  set selection(List<DrawingStroke> value);
  int get selectedStrokePage;
  set selectedStrokePage(int value);
  set activeSelectedBox(TextBoxWidgetModel? value);
  set selectedImage(ImageItem? value);

  DrawingStroke? get currentActiveStroke;
  DrawingStroke? get penEditing;
  CanvasInteractionMode get mode;
  bool get presenting;
  bool get isLiveHost;
  double get pageScale;
  double get paperWidth;
  int get pageCount;
  int get layersFingerprint;

  bool isLayerVisible(String layerId);
  bool isLayerEditable(DrawingStroke stroke);
  bool featureOn(Feature feature);
  bool featureInSettings(Feature feature);

  ValueListenable<int> inkRevisionOf(int page);
  void inkChanged(int page);
  void marginRefreshSoon();
  void scheduleSave();
  void pushUndo(UndoStep step);
  void clearSelection();
  void showAdded(String message);
  void jumpToPage(int page);
  Future<void> openPage(Uri uri);
  Future<void> convertSelection(InkRecognizer reader);
  List<MathMark> currentMarks();
  void setMathMarks(List<MathMark> marks);
  void addTextBoxAt(
    int pageIndex,
    Offset localPosition, {
    String initialText = '',
    String? id,
    double width = 260,
    double textSize = 16,
    bool runOnPages = false,
  });
  Future<void> keepVocabulary(List<VocabularyEntry> entries, {int? page});
}

/// Consolidates handwriting ink looks ("Show as text"), background prefetch UI, ink spell checking,
/// drawn-table conversion, and ink links.
class EditorInkFeatures {
  EditorInkFeatures(this.host);

  final EditorInkFeaturesHost host;

  final _LookCache _lookCache = _LookCache();
  Timer? _lookPeekTimer;
  String? _lookPeek;

  // What the selection toolbar was last asked about (the lasso does not change while the bar is built again and again).
  int _tableProbeKey = 0;
  bool _tableProbeValue = false;

  /// A tap on linked ink that started with a finger that does not write (it scrolls): where and when, so that its lifting can open the link.
  ({int pointer, Offset at, DateTime time, int page})? inkLinkTap;

  /// The look whose ink is temporarily peeked, if any.
  String? get lookPeek => _lookPeek;
  set lookPeek(String? value) {
    if (value == null) {
      _lookPeekTimer?.cancel();
      _lookPeekTimer = null;
    }
    _lookPeek = value;
  }

  /// Clears cached page look calculations (for example when note data reloads).
  void clearLookCache() => _lookCache.clear();

  /// Cancels active timers and clears cached state.
  void dispose() {
    _lookPeekTimer?.cancel();
    _lookPeekTimer = null;
    _lookCache.clear();
  }

  // ---------------------------------------------------------------------------
  // Ink looks ("Show as text")
  // ---------------------------------------------------------------------------

  /// The looks of [page] as they stand now. A note with none costs nothing; otherwise it is worked out again only after the strokes, the
  /// looks, the layers or the selection changed. Nothing of it runs while the pen writes.
  PageLooks looksOf(int page) {
    final inkLooks = host.inkLooks;
    if (inkLooks.isEmpty) return PageLooks.none;
    final strokes = host.strokesPerPage[page];
    if (strokes == null || strokes.isEmpty) return PageLooks.none;
    final drawing = host.currentActiveStroke ?? host.penEditing;
    final selected = host.selectedStrokePage == page ? host.selection : const <DrawingStroke>[];
    var h = Object.hash(host.layersFingerprint, _lookPeek, Object.hashAll([for (final s in selected) identityHashCode(s)]));
    for (final s in strokes) {
      if (!identical(s, drawing)) h = Object.hash(h, identityHashCode(s), s.stamp);
    }
    h = Object.hash(h, Object.hashAll([for (final l in inkLooks.values) identityHashCode(l)]));
    final kept = _lookCache[page];
    if (kept != null && kept.$1 == h) return kept.$2;
    final open = <String>{for (final s in selected) s.id};
    final peek = _lookPeek;
    if (peek != null) open.addAll(inkLooks[peek]?.ids ?? const []);
    final found = pageLooks(inkLooks, strokes, visible: (s) => host.isLayerVisible(s.layer), skip: drawing, open: open);
    _lookCache[page] = (h, found);
    final was = _lookCache.changedOn[page] ?? const <String>{};
    final now = {for (final p in found.changed) p.look.id};
    if (was.length != now.length || !was.containsAll(now)) {
      _lookCache.changedOn[page] = now;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (host.mounted) host.marginRefreshSoon();
      });
    }
    return found;
  }

  /// Strokes currently hidden because their handwriting is shown as text.
  Set<DrawingStroke>? inkHidden(int page) => host.inkLooks.isEmpty ? null : looksOf(page).hidden;

  /// The text of the shown looks of [page], each where its ink is.
  List<Widget> shownTexts(int page) => [
        for (final p in looksOf(page).shown)
          Positioned.fromRect(
            key: ValueKey('ink-look-${p.look.id}'),
            rect: p.bounds.inflate(2),
            child: ShownInkText(
              text: p.look.text,
              color: p.color,
              onOpen: () => peekLook(p.look.id),
              onShowInk: () => showInk(p.look),
              onEdit: () => unawaited(editShownText(p.look, p.strokes)),
            ),
          ),
      ];

  /// [shownTexts] as a layer of the page, built again with its lines.
  Widget shownTextLayer(int page) => Positioned.fill(
        child: ValueListenableBuilder<int>(
          valueListenable: host.inkRevisionOf(page),
          builder: (context, _, _) => host.inkLooks.isEmpty ? const SizedBox.shrink() : Stack(clipBehavior: Clip.none, children: shownTexts(page)),
        ),
      );

  /// Where a tap opens shown text on a page that otherwise takes no touches (the page of the written document, while it is typed on):
  /// only the box of the text itself, so that a tap beside it is the document's.
  Widget shownTextTaps(int page) => Positioned.fill(
        child: ValueListenableBuilder<int>(
          valueListenable: host.inkRevisionOf(page),
          builder: (context, _, _) => Stack(children: [
            for (final p in looksOf(page).shown)
              Positioned.fromRect(
                rect: p.bounds.inflate(2),
                child: Semantics(
                  container: true,
                  button: true,
                  label: tr('Handwriting shown as text: {text}', {'text': p.look.text}),
                  onTap: () => peekLook(p.look.id),
                  child: GestureDetector(key: ValueKey('ink-look-tap-${p.look.id}'), behavior: HitTestBehavior.opaque, excludeFromSemantics: true, onTap: () => peekLook(p.look.id)),
                ),
              ),
          ]),
        ),
      );

  /// What can be done with the block whose ink is shown for a moment, above it.
  Widget? lookPeekBar(int page) {
    final id = _lookPeek;
    final look = id == null ? null : host.inkLooks[id];
    if (look == null) return null;
    final ids = look.ids.toSet();
    final strokes = [for (final s in host.strokesPerPage[page] ?? const <DrawingStroke>[]) if (ids.contains(s.id)) s];
    if (strokes.isEmpty) return null;
    final bounds = strokes.map(strokeBounds).reduce((a, b) => a.expandToInclude(b));
    final scheme = Theme.of(host.context).colorScheme;
    Widget button(Key key, String label, VoidCallback on) => TextButton(key: key, style: TextButton.styleFrom(minimumSize: const Size(44, 44)), onPressed: on, child: Text(tr(label)));
    final scale = host.pageScale; // (the bar is as big on the screen however far the page is zoomed out)
    return Positioned(
      left: math.max(0, math.min(bounds.left, host.paperWidth - 220 / scale)),
      top: bounds.top >= 56 / scale ? bounds.top - 52 / scale : bounds.bottom + 8,
      child: Transform.scale(
        scale: 1 / scale,
        alignment: Alignment.topLeft,
        child: Material(
          key: const ValueKey('ink-look-bar'),
          color: scheme.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Paper.radiusPage), side: BorderSide(color: scheme.outlineVariant)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            button(const ValueKey('ink-look-show-ink'), 'Show ink', () => showInk(look)),
            button(const ValueKey('ink-look-edit'), 'Edit text', () => unawaited(editShownText(look, strokes))),
          ]),
        ),
      ),
    );
  }

  /// The look whose text is tapped at [at] shows its ink for a moment; false when there is none there.
  bool peekAt(int page, Offset at) {
    if (host.inkLooks.isEmpty) return false;
    final hit = looksOf(page).at(at, least: 44 / host.pageScale); // (44 dp on the screen)
    if (hit == null) return false;
    peekLook(hit.look.id);
    return true;
  }

  /// Whether the tap at [at] that began the line [tapped] was on writing shown as text: then the line is taken off the page (it is
  /// no dot) and the ink is shown.
  bool tapOnShownText(int page, DrawingStroke tapped, Offset at) {
    if (host.inkLooks.isEmpty) return false;
    final strokes = host.strokesPerPage[page];
    if (strokes == null || !strokes.remove(tapped)) return false;
    if (peekAt(page, at)) return true;
    strokes.add(tapped); // (it was the last: it is where it was)
    return false;
  }

  void peekLook(String id) {
    _lookPeekTimer?.cancel();
    _lookPeekTimer = Timer(const Duration(seconds: 5), endPeek);
    if (_lookPeek == id) return;
    host.updateState(() => _lookPeek = id);
  }

  void endPeek() {
    _lookPeekTimer?.cancel();
    _lookPeekTimer = null;
    if (!host.mounted || _lookPeek == null) return;
    host.updateState(() => _lookPeek = null);
  }

  /// Sets the looks [after] (by id), as one step that can be taken back. A look is never removed, only switched off, and every choice (a
  /// taking back too) has the time it was made: of two devices the later one wins.
  void setLooks(Map<String, InkLook> after) {
    if (after.isEmpty) return;
    final inkLooks = host.inkLooks;
    final before = {for (final id in after.keys) id: inkLooks[id]};
    void apply(Map<String, InkLook?> looks) {
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final e in looks.entries) {
        final look = e.value;
        if (look == null) {
          final current = inkLooks[e.key];
          if (current != null) inkLooks[e.key] = current.copyWith(shown: false, at: now);
        } else {
          inkLooks[e.key] = look.copyWith(at: now);
        }
      }
    }

    host.updateState(() {
      inkLooks.addAll(after);
      host.pushUndo(UndoStep(() => apply(before), () => apply(after)));
    });
    host.marginRefreshSoon();
    host.scheduleSave();
  }

  /// "Show ink": the block is ink again, for good.
  void showInk(InkLook look) {
    endPeek();
    final now = host.inkLooks[look.id];
    if (now != null) setLooks({now.id: now.copyWith(shown: false, at: DateTime.now().millisecondsSinceEpoch)});
  }

  /// What [strokes] say: as read before, or read now; empty when there is no reader or it made nothing of them.
  Future<String> textOfInk(List<DrawingStroke> strokes) async {
    final ready = ink?.lookupText(strokes)?.trim();
    if (ready != null && ready.isNotEmpty) return ready;
    final latex = ink?.lookupMath(strokes)?.trim();
    if (latex != null && latex.isNotEmpty) return '\$$latex\$';
    final reader = host.handwriting;
    if (reader == null || reader.status != HandwritingStatus.installed) return '';
    try {
      final background = host.reader.prefetcher;
      final text = (background == null ? await reader.recognize(strokes) : await background.exclusive(() => reader.recognize(strokes))).trim();
      if (host.mounted) ink?.remember(strokes, text);
      return text;
    } catch (e) {
      debugPrint('reading the writing to show failed: $e');
      return '';
    }
  }

  /// "Show as text" for [chosen] strokes of [page]: one look for each whole block of writing among them, or one for them all when they are
  /// not whole blocks. [read] is a reading the person was just shown (the convert dialog), used for them all; [typed] when they changed
  /// it there, which is a correction of the reading.
  Future<void> showAsText(int page, List<DrawingStroke> chosen, {String? read, bool typed = false}) async {
    final context = host.context;
    final inkStrokes = [for (final s in chosen) if (isInkStroke(s) && host.isLayerEditable(s)) s];
    if (page < 0 || inkStrokes.isEmpty) {
      host.showAdded(tr('There is no handwriting here to show as text.'));
      return;
    }
    final reader = host.handwriting;
    final ids = {for (final s in inkStrokes) s.id};
    final blocks = [
      for (final c in clusterStrokes(page, host.strokesPerPage[page] ?? const <DrawingStroke>[]))
        if (c.ids.every(ids.contains)) c.strokes,
    ];
    final whole = blocks.fold<int>(0, (n, b) => n + b.length) == inkStrokes.length;
    final parts = read == null && whole && blocks.isNotEmpty ? blocks : [inkStrokes];
    // (nothing read yet and no model: the conversion asks to download it, and offers this afterwards)
    if (read == null && reader != null && reader.status != HandwritingStatus.installed && parts.every((p) => ink?.lookupText(p) == null && ink?.lookupMath(p) == null)) {
      host.updateState(() {
        host.selection = inkStrokes;
        host.selectedStrokePage = page;
      });
      await host.convertSelection(reader);
      return;
    }
    if (read == null && parts.any((p) => ink?.lookupText(p) == null && ink?.lookupMath(p) == null)) host.showAdded(tr('Reading the {what}...', {'what': tr('handwriting')}));
    final texts = <String>[];
    for (final part in parts) {
      texts.add(read ?? await textOfInk(part));
      if (!host.mounted || !context.mounted) return;
    }
    // (what was chosen may have changed while it was read)
    final now = host.strokesPerPage[page] ?? const <DrawingStroke>[];
    final here = Set<DrawingStroke>.identity()..addAll(now);
    final made = <String, InkLook>{};
    final at = DateTime.now().millisecondsSinceEpoch;
    for (var i = 0; i < parts.length; i++) {
      if (texts[i].trim().isEmpty || !parts[i].every(here.contains)) continue;
      var look = makeInkLook(parts[i], texts[i], now, at: at);
      if (typed) {
        final key = ink?.correctableKey(parts[i]);
        if (key != null && key == look.print && (ink?.correctText(key, texts[i]) ?? false)) {
          refreshInkSpelling();
          host.reader.sendCorrection(key);
        } else {
          look = look.copyWith(edited: true);
        }
      }
      final trial = Map.of(host.inkLooks)..addAll(made);
      putInkLook(trial, look);
      for (final e in trial.entries) {
        if (!identical(e.value, host.inkLooks[e.key])) made[e.key] = e.value;
      }
    }
    if (made.isEmpty) {
      host.showAdded(tr('Nothing could be read from this.'));
      return;
    }
    host.clearSelection();
    _lookPeek = null;
    setLooks(made);
    host.showAdded(tr('Shown as text. Tap it to see the ink.'));
  }

  /// The person edits the shown text: a correction of what was read (the same as in the margin), not a text box.
  Future<void> editShownText(InkLook look, List<DrawingStroke> strokes) async {
    endPeek();
    final field = TextEditingController(text: look.text);
    final text = await showDialog<String>(
      context: host.context,
      builder: (context) => PlatformAlertDialog(
        title: Text(tr('Edit text')),
        content: SizedBox(width: 420, child: TextField(key: const ValueKey('ink-look-field'), enableIMEPersonalizedLearning: !host.repository.locks.unlocked.contains(host.noteId), controller: field, autofocus: true, minLines: 1, maxLines: 8)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(key: const ValueKey('ink-look-save'), onPressed: () => Navigator.pop(context, field.text), child: Text(tr('Save'))),
        ],
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => field.dispose());
    if (text == null || !host.mounted || text.trim() == look.text) return;
    final said = text.trim();
    if (said.isEmpty) return showInk(look);
    final now = host.inkLooks[look.id];
    if (now == null) return;
    // (a look over exactly one block has the block's key as its print: the correction is of that block's reading)
    final key = ink?.correctableKey(strokes);
    final corrected = key != null && key == InkCluster.keyOf(strokes) && (ink?.correctText(key, said) ?? false);
    if (corrected) {
      refreshInkSpelling();
      host.reader.sendCorrection(key);
    }
    final after = now.copyWith(text: said, edited: !corrected, at: DateTime.now().millisecondsSinceEpoch);
    // (not a block of writing: the words are kept with the look, and the search and the exports take them from there)
    if (!corrected) return setLooks({now.id: after});
    // (a correction of the reading is not a step to take back, here as in the margin: the text would say it again at once)
    host.updateState(() => host.inkLooks[now.id] = after);
    host.scheduleSave();
  }

  /// A reading the person corrected elsewhere (the margin, another device) is what the shown text says too. A machine reading again is
  /// not: what is shown changes only by the person.
  void followCorrections() {
    final prefetcher = ink;
    if (prefetcher == null || host.inkLooks.isEmpty) return;
    var changed = false;
    for (final page in host.strokesPerPage.keys.toList()) {
      for (final p in looksOf(page).shown) {
        final key = prefetcher.correctableKey(p.strokes);
        if (key == null || key != InkCluster.keyOf(p.strokes) || !prefetcher.isCorrectedText(key)) continue;
        final said = prefetcher.textOfBlock(key)?.text.trim() ?? '';
        if (said.isEmpty || said == p.look.text) continue;
        host.inkLooks[p.look.id] = p.look.copyWith(text: said, edited: false);
        host.inkChanged(page);
        changed = true;
      }
    }
    if (changed) host.scheduleSave();
  }

  /// The looks whose writing changed, for the margin.
  Iterable<(int, PlacedLook)> changedLooks() sync* {
    if (host.inkLooks.isEmpty) return;
    for (final page in host.strokesPerPage.keys.toList()) {
      for (final p in looksOf(page).changed) {
        yield (page, p);
      }
    }
  }

  /// The eraser is on [stroke], which is not drawn: its ink is shown and nothing of it is taken by this pass of the eraser, so that
  /// nothing is erased that was not seen. Also true for the other strokes of that block, until the eraser is lifted.
  bool eraserKeeps(int page, DrawingStroke stroke) {
    if (host.inkLooks.isEmpty) return false;
    if (host.eraseKept.contains(stroke)) return true;
    final look = looksOf(page).of(stroke);
    if (look == null) return false;
    host.eraseKept.addAll(look.strokes);
    peekLook(look.look.id);
    return true;
  }

  // ---------------------------------------------------------------------------
  // Background ink prefetch
  // ---------------------------------------------------------------------------

  /// The background reader, once something asked for it.
  InkPrefetcher? get ink => host.reader.prefetcher;

  /// Whether worked maths is being checked line by line.
  bool get checkOn => host.reader.checkOn;
  set checkOn(bool on) => host.reader.checkOn = on;

  Future<String?> startInk() => host.reader.start();

  /// A good moment to read in the background: the person is not drawing and the app is on screen. The host of a live session reads
  /// also while its window is hidden or the app is in the background: the guests take what it reads and read nothing themselves.
  bool inkQuiet() {
    if (!host.mounted || host.currentActiveStroke != null) return false;
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != AppLifecycleState.paused && life != AppLifecycleState.hidden) return true;
    return host.isLiveHost;
  }

  /// [icon] of a conversion button, with a dot when what is selected has been read already (the result is there at once).
  Widget readyDot(IconData icon, {required bool math}) => ListenableBuilder(
        listenable: host.inkView,
        builder: (context, _) {
          final ready = ink?.isReady(host.selection, math: math) ?? false;
          return Badge(
            key: ValueKey('ink-ready-${math ? 'math' : 'text'}-$ready'),
            isLabelVisible: ready,
            smallSize: 8,
            backgroundColor: Theme.of(context).colorScheme.primary,
            child: Icon(icon),
          );
        },
      );

  /// Readings arrived: the marks, the underlines and the buttons are brought up to date once, at the next frame, however many
  /// arrived before it.
  void inkProgressed() {
    final inkView = host.inkView;
    if (inkView.refreshDue) return;
    inkView.refreshDue = true;
    WidgetsBinding.instance.scheduleFrameCallback((_) {
      inkView.refreshDue = false;
      if (!host.mounted) return;
      if (checkOn) {
        host.setMathMarks(host.currentMarks());
      } else if (host.reader.checksForOthers) {
        host.currentMarks(); // (the lines that look wrong are read again here, for the guests that check)
      }
      refreshInkSpelling();
      followCorrections(); // (text shown over the ink says what the person corrected)
      inkShows(() {}); // (the buttons over a selection show whether it is ready)
    });
  }

  /// Makes [change] to what is shown of the readings (marks, underlines) and shows it: the page tiles and the buttons over a selection
  /// listen and are built, the editor is not (the pages of a written document and a presentation do not listen, so they take a build).
  void inkShows(VoidCallback change) {
    change();
    if (!host.mounted) return;
    if (host.mode == CanvasInteractionMode.document || host.presenting) {
      host.updateState(() {});
    } else {
      host.inkView.changed();
    }
  }

  /// Says that the writing is being read and how many blocks are left; disappears when there are none. A tap on the cross hides it
  /// until the note is opened again.
  Widget inkProgressChip() => ValueListenableBuilder<int>(
        valueListenable: host.reader.pending,
        builder: (context, waiting, _) {
          // (a guest of a live session reads nothing: the host does, and its chip says so)
          if (waiting <= 0 || !host.reader.readsNow) return const SizedBox.shrink();
          final theme = Theme.of(context);
          final scheme = theme.colorScheme;
          return Material(
            key: const ValueKey('ink-progress'),
            color: scheme.secondaryContainer,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide(color: scheme.outlineVariant)),
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 12),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: scheme.onSecondaryContainer)),
                const SizedBox(width: 8),
                Text(
                  trCount(waiting, 'Reading the handwriting: 1 left', 'Reading the handwriting: {n} left'),
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSecondaryContainer),
                ),
                // (where it runs now: the graphics card, the processor or both)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 6),
                  child: OnnxPlaces(
                    since: DateTime.now(),
                    compact: true,
                    style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSecondaryContainer.withValues(alpha: 0.75)),
                  ),
                ),
                IconButton(
                  key: const ValueKey('ink-progress-hide'),
                  tooltip: tr('Hide'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  icon: Icon(Symbols.close, color: scheme.onSecondaryContainer),
                  onPressed: () => host.updateState(() => host.inkView.chipHidden = true),
                ),
              ]),
            ),
          );
        },
      );

  // ---------------------------------------------------------------------------
  // Ink spell checking
  // ---------------------------------------------------------------------------

  /// Whether the handwriting is checked: spell checking is on, there is a dictionary and the handwriting reader is.
  bool get spellInkOn => host.featureOn(Feature.spelling) && host.spell != null && host.spell!.active && host.handwriting != null && host.featureInSettings(Feature.handwriting);

  /// Works out the underlines again from what has been read (after readings arrive, the ink changes or the dictionaries do).
  void refreshInkSpelling() {
    if (!host.mounted) return;
    final spell = host.spell;
    final inkView = host.inkView;
    final next = <InkMisspelling>[];
    if (spellInkOn) {
      final seen = <String>{};
      for (final r in ink?.readings() ?? const <({InkCluster block, String? text, String? latex})>[]) {
        final text = r.text;
        if (text == null) continue;
        final unsure = ink?.unsureOf(r.block.key) ?? const <String>{};
        final key = '${r.block.page}\u0000${r.block.key}\u0000${r.block.bounds}\u0000$text\u0000${unsure.join(' ')}';
        seen.add(key);
        next.addAll(inkView.spellByBlock[key] ??= checkedInk([(block: r.block, text: text)], spell!.checker, unsure: unsure));
      }
      inkView.spellByBlock.removeWhere((k, _) => !seen.contains(k));
    } else {
      inkView.spellByBlock.clear();
    }
    final current = inkView.spelling;
    final same = next.length == current.length &&
        !next.asMap().entries.any((e) =>
            e.value.key != current[e.key].key ||
            e.value.word != current[e.key].word ||
            e.value.correct != current[e.key].correct ||
            e.value.unsure != current[e.key].unsure ||
            e.value.rect != current[e.key].rect);
    if (!same) inkShows(() => inkView.spelling = next);
  }

  /// Soon after the writing changed (a changed block has no reading until it is read again, and its underlines go).
  void refreshInkSpellingSoon() {
    final inkView = host.inkView;
    if (!spellInkOn && inkView.spelling.isEmpty) return;
    inkView.spellTimer?.cancel();
    inkView.spellTimer = Timer(const Duration(milliseconds: 300), refreshInkSpelling);
  }

  /// The underlines of one page.
  List<Widget> spellWidgets(int pageIndex) {
    final scheme = Theme.of(host.context).colorScheme;
    return [
      for (final m in host.inkView.spelling)
        if (m.page == pageIndex && (!m.correct || m.unsure || (host.spell?.showChecked ?? false)))
          Positioned.fromRect(
            rect: m.rect.inflate(2),
            child: IgnorePointer(
              ignoring: host.mode == CanvasInteractionMode.draw, // (the pen draws there; tap it in another mode)
              child: Builder(
                builder: (box) => GestureDetector(
                  key: ValueKey(m.correct ? 'ink-word-${m.word}' : 'ink-spell-${m.word}'),
                  behavior: HitTestBehavior.translucent,
                  onTapUp: (d) {
                    if (host.mode == CanvasInteractionMode.selectText) selectWordStrokes(m);
                    // the menu opens just under the word (as it is on the screen, zoom included), not over it
                    var at = d.globalPosition;
                    final render = box.findRenderObject();
                    if (render is RenderBox && render.hasSize) at = Offset(at.dx, render.localToGlobal(Offset(0, render.size.height)).dy + 4);
                    if (m.unsure && m.correct) {
                      // (the reader was not sure of a word that is spelled right: one tap goes straight to the correction, with the word marked;
                      // an unsure word that is also misspelled keeps its menu, which starts with the correction)
                      unawaited(correctReading(m.key, focusWord: m.word));
                    } else if (m.correct) {
                      unawaited(wordMenu(m, at));
                    } else {
                      unawaited(spellMenu(m, at));
                    }
                  },
                  // (tertiary: the reader was not sure of the word; error: not in the dictionary; primary dotted: spelled right)
                  child: CustomPaint(
                    painter: m.unsure
                        ? _SquigglePainter(scheme.tertiary)
                        : m.correct
                            ? _CheckedPainter(scheme.primary)
                            : _SquigglePainter(scheme.error),
                  ),
                ),
              ),
            ),
          ),
    ];
  }

  /// Selects every stroke of a tapped word (those of its block that lie within the word's box), so the word can be moved as one.
  void selectWordStrokes(InkMisspelling m) {
    if (m.strokes.isNotEmpty) {
      final own = [for (final s in m.strokes) if (host.isLayerEditable(s)) s];
      if (own.isEmpty) return;
      host.updateState(() {
        host.clearSelection();
        host.activeSelectedBox = null;
        host.selectedImage = null;
        host.selection = own;
        host.selectedStrokePage = m.page;
      });
      return;
    }
    InkCluster? block;
    for (final r in ink?.readings() ?? const <({InkCluster block, String? text, String? latex})>[]) {
      if (r.block.page == m.page && r.block.key == m.key) {
        block = r.block;
        break;
      }
    }
    if (block == null) return;
    final box = m.rect.inflate(2);
    final strokes = [
      for (final s in block.strokes)
        if (s.points.isNotEmpty && host.isLayerEditable(s) && box.contains(strokeBounds(s).center)) s,
    ];
    if (strokes.isEmpty) return;
    host.updateState(() {
      host.clearSelection();
      host.activeSelectedBox = null;
      host.selectedImage = null;
      host.selection = strokes;
      host.selectedStrokePage = m.page;
    });
  }

  /// A word that is spelled right, tapped to see what it was read as: copy it, or see that it is not there at all.
  Future<void> wordMenu(InkMisspelling m, Offset at) async {
    if (!host.mounted) return;
    final overlay = Overlay.of(host.context).context.findRenderObject()! as RenderBox;
    final choice = await showMenu<int>(
      context: host.context,
      position: RelativeRect.fromRect(Rect.fromLTWH(at.dx, at.dy, 1, 1), Offset.zero & overlay.size),
      items: [
        PopupMenuItem<int>(enabled: false, height: 32, child: Text(tr('Read as: {word}', {'word': m.word}), style: const TextStyle(fontStyle: FontStyle.italic))),
        if (m.unsure) PopupMenuItem<int>(enabled: false, height: 32, child: Text(tr('The reader was not sure of this word'))),
        PopupMenuItem<int>(value: 1, child: Text(tr('Copy'))),
        PopupMenuItem<int>(key: const ValueKey('ink-correct-reading'), value: 2, child: Text(tr('Correct what it says...'))),
      ],
    );
    if (choice == 1) await Clipboard.setData(ClipboardData(text: m.word));
    if (choice == 2) await correctReading(m.key);
  }

  /// Asks what the writing of the block holding [key] really says (a field with what was read in it) and keeps that as its text until its
  /// strokes change: the search, the spell check and the text under the ink in an exported PDF go by it from then on, and it is kept with
  /// the strokes as a pair to train the reader on the person's handwriting. Cancel changes nothing; it can be corrected again.
  Future<void> correctReading(String key, {String? focusWord}) async {
    final prefetcher = ink;
    final now = prefetcher?.textOfBlock(key);
    if (prefetcher == null || now == null || !host.mounted) return;
    final said = await showDialog<String>(
      context: host.context,
      builder: (context) => _CorrectReadingDialog(initialText: now.text, focusWord: focusWord, learns: !host.repository.locks.unlocked.contains(host.noteId)),
    );
    if (said == null || !host.mounted) return;
    if (said.trim() == now.text.trim() && prefetcher.isCorrectedText(key)) return; // (nothing new to keep)
    if (prefetcher.correctText(key, said)) {
      refreshInkSpelling();
      host.reader.sendCorrection(key);
    }
  }

  Future<void> spellMenu(InkMisspelling m, Offset at) async {
    final spell = host.spell;
    final context = host.context;
    if (spell == null || !host.mounted || !context.mounted) return;
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final messenger = ScaffoldMessenger.of(context);
    final suggestions = spell.checker.suggestions(m.word, max: 5);
    final choice = await showMenu<int>(
      context: context,
      position: RelativeRect.fromRect(Rect.fromLTWH(at.dx, at.dy, 1, 1), Offset.zero & overlay.size),
      items: [
        PopupMenuItem<int>(enabled: false, height: 32, child: Text(tr('Not in the dictionary: {word}', {'word': m.word}), style: const TextStyle(fontStyle: FontStyle.italic))),
        if (m.unsure) PopupMenuItem<int>(enabled: false, height: 32, child: Text(tr('The reader was not sure of this word'))),
        if (m.unsure) PopupMenuItem<int>(key: const ValueKey('ink-correct-reading-first'), value: -3, child: Text(tr('Correct what it says...'), style: const TextStyle(fontWeight: FontWeight.w600))),
        for (var i = 0; i < suggestions.length; i++) PopupMenuItem<int>(key: ValueKey('ink-spell-suggestion-$i'), value: i, child: Text(suggestions[i], style: const TextStyle(fontWeight: FontWeight.w600))),
        PopupMenuItem<int>(value: -1, child: Text(tr('Add to dictionary'))),
        PopupMenuItem<int>(value: -2, child: Text(tr('Ignore'))),
        if (!m.unsure) PopupMenuItem<int>(key: const ValueKey('ink-correct-reading'), value: -3, child: Text(tr('Correct what it says...'))),
      ],
    );
    if (choice == null || !host.mounted) return;
    if (choice == -1) {
      await spell.addWord(m.word);
    } else if (choice == -2) {
      spell.ignore(m.word);
    } else if (choice == -3) {
      await correctReading(m.key, focusWord: m.unsure ? m.word : null);
    } else {
      // (the ink cannot be changed into a word: the right spelling goes to the clipboard to write it by)
      await Clipboard.setData(ClipboardData(text: suggestions[choice]));
      if (host.mounted && context.mounted) messenger.showSnackBar(SnackBar(content: Text(tr('Copied: {word}', {'word': suggestions[choice]}))));
    }
  }

  // ---------------------------------------------------------------------------
  // Drawn ink tables
  // ---------------------------------------------------------------------------

  /// Whether the selection holds a grid of lines (the button "Make a table" is there then). Worked out once for a selection.
  bool get mayMakeTableFromInk {
    if (!host.featureOn(Feature.tables) || (host.handwriting == null && host.mathRecognizer == null) || host.selection.length < 3 || host.mode == CanvasInteractionMode.document) return false;
    final key = Object.hashAll([for (final s in host.selection) s.stamp]);
    if (key != _tableProbeKey) {
      _tableProbeKey = key;
      _tableProbeValue = readInkTable(host.selection).table != null;
    }
    return _tableProbeValue;
  }

  Future<void> tableFromInk({bool vocabulary = false}) async {
    final context = host.context;
    final strokes = List.of(host.selection);
    final page = host.selectedStrokePage;
    final messenger = ScaffoldMessenger.of(context);
    final found = readInkTable(strokes);
    final table = found.table;
    if (table == null) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr(found.problem ?? noGridProblem))));
      return;
    }
    final reader = [host.handwriting, host.mathRecognizer].whereType<InkRecognizer>().where((r) => r.status == HandwritingStatus.installed).firstOrNull;
    if (reader == null) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Reading the writing needs the handwriting model: select some writing and convert it once to download it.'))));
      return;
    }
    final replace = vocabulary ? false : await _askInkTable(table);
    if (replace == null || !host.mounted || !context.mounted) return;

    // the cells are read one after the other (with what is being read in the background: one job at a time)
    final total = table.cells.expand((r) => r).where((c) => c.isNotEmpty).length;
    final done = ValueNotifier<int>(0);
    var cancelled = false;
    var busyClosed = false;
    final navigator = Navigator.of(context);
    void closeBusy() {
      if (busyClosed) return;
      busyClosed = true;
      if (navigator.mounted) navigator.pop();
    }

    var doneDisposed = false;
    var dialogBuilt = false;
    void disposeDone() {
      if (doneDisposed) return;
      doneDisposed = true;
      done.dispose();
    }

    unawaited(showGeneralDialog<void>(
      context: context,
      barrierDismissible: false,
      pageBuilder: (context, _, _) {
        dialogBuilt = true;
        return DisposeOnUnmount(
          onDispose: disposeDone,
          child: PopScope(
            canPop: false,
            child: Center(
              child: PlatformAlertDialog(
                content: ValueListenableBuilder<int>(
                  valueListenable: done,
                  builder: (context, n, _) => Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        const SizedBox(width: 24, height: 24, child: CircularProgressIndicator.adaptive(strokeWidth: 2)),
                        const SizedBox(width: 16),
                        Text.verbatim(tr('Reading the table... {done} of {total} cells', {'done': n, 'total': total})),
                      ]),
                      const SizedBox(height: 8),
                      LinearProgressIndicator(value: total == 0 ? null : n / total),
                    ],
                  ),
                ),
                actions: [TextButton(key: const ValueKey('ink-table-cancel'), onPressed: () => cancelled = true, child: Text(tr('Cancel')))],
              ),
            ),
          ),
        );
      },
    ));

    final rows = <List<String>>[];
    final unread = <String>[];

    try {
      for (var r = 0; r < table.rows; r++) {
        final row = <String>[];
        for (var c = 0; c < table.columns; c++) {
          final cell = table.cells[r][c];
          var text = '';
          if (cell.isNotEmpty && !cancelled) {
            try {
              text = ink?.lookupText(cell) ??
                  await (ink?.exclusive(() => reader.recognize(cell)) ?? reader.recognize(cell));
              if (text.trim().isNotEmpty) ink?.remember(cell, text);
            } catch (_) {
              text = '';
            }
            if (text.trim().isEmpty) unread.add(tr('row {row}, column {column}', {'row': r + 1, 'column': c + 1}));
            if (!doneDisposed) done.value++;
          }
          row.add(_cellText(text));
        }
        rows.add(row);
      }
    } finally {
      closeBusy();
      if (!dialogBuilt) disposeDone();
    }
    if (cancelled || !host.mounted) return;
    if (vocabulary) {
      await host.keepVocabulary(vocabularyFromRows(rows), page: page);
      return;
    }
    _putInkTable(table, rows, page, replace: replace);
    final notes = [
      for (final (text, params) in table.notes) tr(text, params),
      if (unread.isNotEmpty) tr('{n} cells could not be read and are left empty: {cells}', {'n': unread.length, 'cells': unread.join('; ')}),
    ];
    if (notes.isNotEmpty) messenger.showSnackBar(SnackBar(content: Text.verbatim(notes.join('\n'))));
  }

  /// One cell's text on one line (a table cell holds no line breaks); a formula the reader gave as LaTeX is set between dollars.
  String _cellText(String read) {
    final one = read.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (one.isEmpty) return '';
    final maths = !one.startsWith(r'$') && (one.contains(r'\') || RegExp(r'[\^_]\{').hasMatch(one));
    return maths ? '\$$one\$' : one;
  }

  /// Asks whether the drawing stays or goes: true to replace it, false to keep it and put the table beside it; null when cancelled.
  Future<bool?> _askInkTable(InkTable table) {
    var replace = false;
    return showDialog<bool>(
      context: host.context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => PlatformAlertDialog(
          title: Text(tr('Make a table')),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.verbatim(tr('Found a table of {rows} rows and {columns} columns. The writing in each cell is read and the table is put on the page.', {'rows': table.rows, 'columns': table.columns})),
              for (final (text, params) in table.notes) Padding(padding: const EdgeInsets.only(top: 8), child: Text.verbatim(tr(text, params))),
              const SizedBox(height: 8),
              SwitchListTile(
                key: const ValueKey('ink-table-replace'),
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Replace my drawing with the table')),
                subtitle: Text(tr('Off: the drawing stays and the table is put beside it.')),
                value: replace,
                onChanged: (v) => setLocal(() => replace = v),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
            FilledButton(key: const ValueKey('ink-table-make'), onPressed: () => Navigator.pop(context, replace), child: Text(tr('Make the table'))),
          ],
        ),
      ),
    );
  }

  /// Puts the table of [rows] on page [page] as a text box: in the place of the drawing when [replace] (its lines and writing go), else
  /// beside it, to its right where there is room and else below it. One step to take back.
  void _putInkTable(InkTable table, List<List<String>> rows, int page, {required bool replace}) {
    final text = tableText(rows);
    final widest = [for (var c = 0; c < table.columns; c++) rows.map((r) => r[c].length).fold(0, math.max) * 8.5 + 26];
    final width = widest.fold(0.0, (a, b) => a + b).clamp(160.0, math.max(160.0, host.paperWidth - 40)).toDouble();
    final b = table.bounds;
    Offset at;
    if (replace) {
      at = b.topLeft;
    } else if (b.right + 24 + width <= host.paperWidth) {
      at = Offset(b.right + 24, b.top);
    } else {
      at = Offset(b.left, b.bottom + 24);
    }
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    host.addTextBoxAt(page, at, initialText: text, id: id, width: width);
    final made = (host.textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[]).where((x) => x.id == id).firstOrNull;
    if (made == null) return;
    final gone = <(int, DrawingStroke)>[];
    host.updateState(() {
      if (replace) {
        final list = host.strokesPerPage[page] ?? <DrawingStroke>[];
        final away = {...table.ruling, ...table.writing};
        for (var i = 0; i < list.length; i++) {
          if (away.contains(list[i])) gone.add((i, list[i]));
        }
        list.removeWhere(away.contains);
      }
      host.clearSelection();
      host.pushUndo(UndoStep(
        () {
          host.textBoxesPerPage[page]?.remove(made);
          host.activeSelectedBox = null;
          for (final (i, st) in gone) {
            final l = host.strokesPerPage.putIfAbsent(page, () => []);
            l.insert(math.min(i, l.length), st);
          }
          host.clearSelection();
        },
        () {
          final away = {for (final (_, st) in gone) st};
          host.strokesPerPage[page]?.removeWhere(away.contains);
          host.textBoxesPerPage.putIfAbsent(page, () => []).add(made);
        },
      ));
    });
    host.scheduleSave();
  }

  // ---------------------------------------------------------------------------
  // Ink links
  // ---------------------------------------------------------------------------

  /// The strokes of page [page] that can be seen (a link on a hidden layer is not there to tap).
  List<DrawingStroke> linkableStrokes(int page) => [
        for (final s in host.strokesPerPage[page] ?? const <DrawingStroke>[])
          if (s.inkLink != null && host.isLayerVisible(s.layer)) s,
      ];

  /// The link of the ink at [at] on [page], or null.
  InkLink? inkLinkAtPoint(int page, Offset at) {
    final list = linkableStrokes(page);
    return list.isEmpty ? null : inkLinkAt(list, at);
  }

  /// The thin line that marks linked ink.
  Widget inkLinkOverlay(int pageIndex) {
    final rects = inkLinkRects(linkableStrokes(pageIndex));
    if (rects.isEmpty) return const SizedBox.shrink();
    return Positioned.fill(
      child: IgnorePointer(
        child: CustomPaint(
          key: ValueKey('ink-links-$pageIndex'),
          painter: _InkLinkPainter([for (final (r, _) in rects) r], Theme.of(host.context).colorScheme.primary),
        ),
      ),
    );
  }

  /// Opens what a tap on linked ink points at. A web address asks first.
  Future<void> openInkLink(InkLink link) async {
    final messenger = ScaffoldMessenger.of(host.context);
    switch (link.kind) {
      case InkLinkKind.note:
        final id = link.noteId!;
        if (!await host.repository.noteExists(id)) {
          if (host.mounted) messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('That note no longer exists'))));
          return;
        }
        final onOpenAt = host.onOpenNoteAt;
        if (onOpenAt != null) {
          onOpenAt(id, link.page);
        } else {
          host.onOpenNote?.call(id);
        }
      case InkLinkKind.page:
        final page = link.page!;
        if (page < 0 || page >= host.pageCount) {
          messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('That page no longer exists'))));
          return;
        }
        host.jumpToPage(page);
      case InkLinkKind.web:
        final uri = link.webAddress;
        if (uri == null) return;
        final ok = await showDialog<bool>(
          context: host.context,
          builder: (context) => PlatformAlertDialog(
            title: Text(tr('Open this web address?')),
            content: Text.verbatim(uri.toString()),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
              FilledButton(key: const ValueKey('ink-link-open-web'), onPressed: () => Navigator.pop(context, true), child: Text(tr('Open'))),
            ],
          ),
        );
        if (ok == true && host.mounted) await host.openPage(uri);
    }
  }

  /// Asks where the selected ink should lead and sets that on it (or takes the link off), as one step to take back.
  Future<void> linkSelection() async {
    final context = host.context;
    final strokes = List.of(host.selection);
    if (strokes.isEmpty) return;
    final current = strokes.map((s) => s.inkLink).firstWhere((l) => l != null, orElse: () => null);
    final notes = [for (final n in await host.repository.listNotes()) if (n.id != host.noteId && !n.locked) n];
    if (!host.mounted || !context.mounted) return;
    final answer = await showDialog<({InkLink? link, bool remove})>(
      context: context,
      builder: (context) => InkLinkDialog(notes: notes, current: current, pages: host.pageCount, titleOf: (id) => notes.where((n) => n.id == id).firstOrNull?.shownTitle),
    );
    if (answer == null || !host.mounted) return;
    final before = [for (final s in strokes) s.inkLink];
    final InkLink? after = answer.remove ? null : answer.link;
    if (after == null && !answer.remove) return;
    void apply(List<InkLink?> links) {
      for (var i = 0; i < strokes.length; i++) {
        strokes[i].inkLink = links[i];
      }
    }

    host.updateState(() {
      apply(List.filled(strokes.length, after));
      host.pushUndo(UndoStep(() => apply(before), () => apply(List.filled(strokes.length, after))));
    });
    host.scheduleSave();
  }
}

/// The looks of the pages as last worked out (by what they were worked out from), and which of them had changed writing.
class _LookCache {
  final Map<int, (int, PageLooks)> _pages = {};
  final Map<int, Set<String>> changedOn = {};

  (int, PageLooks)? operator [](int page) => _pages[page];
  void operator []=(int page, (int, PageLooks) found) => _pages[page] = found;
  void clear() {
    _pages.clear();
    changedOn.clear();
  }
}

/// A wavy line along the foot of a word: error color for a misspelled one, tertiary for one the reader was not sure of.
class _SquigglePainter extends CustomPainter {
  final Color color;
  const _SquigglePainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()..moveTo(0, size.height - 2);
    var up = true;
    for (var x = 0.0; x < size.width; x += 3) {
      path.lineTo(math.min(x + 3, size.width), size.height - (up ? 4 : 1));
      up = !up;
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color.withValues(alpha: 0.8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );
  }

  @override
  bool shouldRepaint(_SquigglePainter old) => old.color != color;
}

/// A dotted line along the foot of a word that is spelled right (shown when the person asks to see what was read).
class _CheckedPainter extends CustomPainter {
  final Color color;
  const _CheckedPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color.withValues(alpha: 0.8)
      ..strokeWidth = 1.6;
    for (var x = 0.0; x < size.width; x += 4) {
      canvas.drawLine(Offset(x, size.height - 2), Offset(math.min(x + 2, size.width), size.height - 2), paint);
    }
  }

  @override
  bool shouldRepaint(_CheckedPainter old) => old.color != color;
}

class _CorrectReadingDialog extends StatefulWidget {
  final String initialText;
  final String? focusWord;

  const _CorrectReadingDialog({required this.initialText, this.focusWord, required this.learns});

  /// Whether the keyboard may learn from what is typed (not for a locked note).
  final bool learns;

  @override
  State<_CorrectReadingDialog> createState() => _CorrectReadingDialogState();
}

class _CorrectReadingDialogState extends State<_CorrectReadingDialog> {
  late final TextEditingController _field;

  @override
  void initState() {
    super.initState();
    _field = TextEditingController(text: widget.initialText);
    // (the unsure word is selected, so typing replaces it and nothing else has to be found)
    final focusWord = widget.focusWord;
    if (focusWord != null) {
      final at = widget.initialText.indexOf(focusWord);
      if (at >= 0) _field.selection = TextSelection(baseOffset: at, extentOffset: at + focusWord.length);
    }
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: Text(tr('What does it say?')),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('Type what you wrote. Search and spell check use it from now on, and the reader learns from it.'), style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 12),
              TextField(key: const ValueKey('ink-correct-field'), enableIMEPersonalizedLearning: widget.learns, controller: _field, autofocus: true, minLines: 1, maxLines: 6, onSubmitted: (v) => Navigator.pop(context, v)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(key: const ValueKey('ink-correct-save'), onPressed: () => Navigator.pop(context, _field.text), child: Text(tr('Save'))),
        ],
      );
}

class _InkLinkPainter extends CustomPainter {
  final List<Rect> rects;
  final Color color;

  _InkLinkPainter(this.rects, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = color.withValues(alpha: 0.75)
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    for (final r in rects) {
      final y = r.bottom + 4;
      canvas.drawLine(Offset(r.left, y), Offset(r.right, y), line);
      canvas.drawCircle(Offset(r.right, y), 2.5, Paint()..color = color.withValues(alpha: 0.75));
    }
  }

  @override
  bool shouldRepaint(_InkLinkPainter old) => old.color != color || old.rects.length != rects.length || !_sameRects(old.rects, rects);

  static bool _sameRects(List<Rect> a, List<Rect> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// The dialog that asks where a link leads: a note (and a page of it), a web address, or a page of this note.
class InkLinkDialog extends StatefulWidget {
  final List<NoteSummary> notes;
  final InkLink? current;
  final int pages;
  final String? Function(String id) titleOf;

  const InkLinkDialog({super.key, required this.notes, required this.current, required this.pages, required this.titleOf});

  @override
  State<InkLinkDialog> createState() => _InkLinkDialogState();
}

class _InkLinkDialogState extends State<InkLinkDialog> {
  late InkLinkKind _kind = widget.current?.kind ?? InkLinkKind.note;
  late String? _noteId = widget.current?.noteId;
  late final _page = TextEditingController(text: widget.current?.page == null ? '' : '${widget.current!.page! + 1}');
  late final _url = TextEditingController(text: widget.current?.url ?? 'https://');

  @override
  void dispose() {
    _page.dispose();
    _url.dispose();
    super.dispose();
  }

  int? get _pageNumber {
    final n = int.tryParse(_page.text.trim());
    return n == null || n < 1 ? null : n - 1;
  }

  InkLink? get _link => switch (_kind) {
        InkLinkKind.note => _noteId == null ? null : InkLink.note(_noteId!, page: _pageNumber),
        InkLinkKind.web => InkLink.web(_url.text.trim()).webAddress == null ? null : InkLink.web(_url.text.trim()),
        InkLinkKind.page => _pageNumber == null || _pageNumber! >= widget.pages ? null : InkLink.page(_pageNumber!),
      };

  Future<void> _pickNote() async {
    final id = await showDialog<String>(context: context, builder: (context) => NotePickerDialog(notes: widget.notes, title: tr('Link to which note?')));
    if (id != null) setState(() => _noteId = id);
  }

  @override
  Widget build(BuildContext context) {
    final link = _link;
    return PlatformAlertDialog(
      title: Text(tr('Link this writing')),
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 8, children: [
            for (final (k, name) in [(InkLinkKind.note, 'Another note'), (InkLinkKind.web, 'Web address'), (InkLinkKind.page, 'Page in this note')])
              ChoiceChip(key: ValueKey('ink-link-kind-${k.code}'), label: Text(tr(name)), selected: _kind == k, onSelected: (_) => setState(() => _kind = k)),
          ]),
          const SizedBox(height: 12),
          if (_kind == InkLinkKind.note) ...[
            OutlinedButton.icon(
              key: const ValueKey('ink-link-pick-note'),
              icon: const Icon(Symbols.description, size: 18),
              label: Text.verbatim(_noteId == null ? tr('Choose a note') : (widget.titleOf(_noteId!) ?? tr('Untitled')), maxLines: 1, overflow: TextOverflow.ellipsis),
              onPressed: _pickNote,
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('ink-link-page'),
              controller: _page,
              keyboardType: TextInputType.number,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: tr('Page (optional)'), border: const OutlineInputBorder(), isDense: true),
            ),
          ],
          if (_kind == InkLinkKind.web)
            TextField(
              key: const ValueKey('ink-link-url'),
              controller: _url,
              keyboardType: TextInputType.url,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: tr('Web address'), border: const OutlineInputBorder(), isDense: true),
            ),
          if (_kind == InkLinkKind.page)
            TextField(
              key: const ValueKey('ink-link-page'),
              controller: _page,
              keyboardType: TextInputType.number,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: tr('Page (1 to {n})', {'n': widget.pages}), border: const OutlineInputBorder(), isDense: true),
            ),
        ]),
      ),
      actions: [
        if (widget.current != null)
          TextButton(key: const ValueKey('ink-link-remove'), onPressed: () => Navigator.pop(context, (link: null, remove: true)), child: Text(tr('Remove the link'))),
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
        FilledButton(key: const ValueKey('ink-link-save'), onPressed: link == null ? null : () => Navigator.pop(context, (link: link, remove: false)), child: Text(tr('Make a link'))),
      ],
    );
  }
}
