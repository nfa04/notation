import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../editor/text_box_editing.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/rich_text.dart';
import '../editor/text_chain.dart';

/// What the editor keeps about its text boxes besides the boxes themselves (those are the note's): which one is being edited, the
/// key of each box's drawing, a pull on a box's corner, the moment a box was made or grown, and the mouse clicks that count to the
/// third (which makes a box). The editor owns it.
///
/// A box that is pulled bigger calls [resized]: the boxes listen to it (see the box's body in the editor), so a pull builds the boxes
/// and not the whole editor. Typing in a box needs no controller to stay off the editor: the text is the box's own controller.
class TextBoxController extends ChangeNotifier {
  /// [boxesOf] gives the note's text boxes by page (what the chains are looked for in), [contextOf] the place their text is measured
  /// at (null: it cannot be now), [onCaretMoved] is told when the text a person is typing in flows on into another frame (the caret
  /// is at [offset] of that frame's part). [measure] replaces the measuring of text (tests).
  TextBoxController({this.boxesOf, this.contextOf, this.onCaretMoved, this.measure});

  final Map<int, List<TextBoxWidgetModel>> Function()? boxesOf;
  final BuildContext? Function()? contextOf;
  final void Function(TextBoxWidgetModel frame, int offset)? onCaretMoved;
  final double Function(TextBoxWidgetModel frame, String text, List<TextSpanAttribute> attributes)? measure;

  /// The box that is being edited (selected, with its tools above it); null when none is.
  TextBoxWidgetModel? active;

  /// The shape of each text box as it is drawn, to export it as big as it is here.
  final Map<String, GlobalKey> keys = {};

  /// Where a pull on the corner handle of a box started: its height then.
  double? resizeFrom;

  /// What was said about the clipboard last (not said again within half a minute).
  String? lastClipboardProblem;

  int _clicks = 0;
  DateTime _lastClickTime = DateTime.fromMillisecondsSinceEpoch(0);
  Offset _lastClickAt = Offset.zero;

  /// How many boxes were pulled and the like; the boxes show what they were at the version they last built.
  int version = 0;

  /// A box was resized (the pull is going on): the boxes are built again.
  void resized() {
    version++;
    notifyListeners();
  }

  Timer? _made;

  /// A box was made, or grown from the side of another: the tap or click that made it ends a moment later, and must not let go of the new box again.
  ///
  /// (A timer, not the time of day: the end of a tap is told by a timer too, and a device that stands still for a second holds up both,
  /// so that the tap still ends first. By the time of day the moment was over, and the new box, still empty, went away.)
  void boxMade() {
    _made?.cancel();
    _made = Timer(const Duration(milliseconds: 600), () {});
  }

  /// Whether a box was made a moment ago.
  bool get justMade => _made?.isActive ?? false;

  @override
  void dispose() {
    _made?.cancel();
    super.dispose();
  }

  /// Counts a click of the mouse at [at] ([now]): true on the third quick one in about the same place.
  bool click(Offset at, DateTime now) {
    final near = (at - _lastClickAt).distance < 8;
    _clicks = near && now.difference(_lastClickTime) < const Duration(milliseconds: 500) ? _clicks + 1 : 1;
    _lastClickTime = now;
    _lastClickAt = at;
    if (_clicks < 3) return false;
    _clicks = 0;
    return true;
  }

  // ---- chains: one text in several frames (see text_chain.dart)

  /// The layout of each chain (by its id) as it was last worked out.
  final Map<String, ChainLayout> layouts = {};
  bool _reflowing = false;
  bool _splicing = false;
  final Expando<VoidCallback> _bound = Expando('slice listeners');

  /// Works out the chain [id] again: where its text is cut, and the part each frame shows (the frames' own controllers are given it).
  /// Does nothing while the chain is being changed by one of its own frames. Called whenever the text of the chain, the size of a
  /// frame or the frames themselves change.
  void reflow(String id) {
    if (_reflowing || _splicing) return;
    final boxes = boxesOf?.call();
    if (boxes == null) return;
    final frames = chainFrames(boxes, id);
    if (frames.isEmpty) {
      layouts.remove(id);
      return;
    }
    // (frames that lost their first, or a middle one, in a change that came in: counted from 0 again, in the order they have)
    for (var i = 0; i < frames.length; i++) {
      if (frames[i].chainOrder != i) frames[i].chainOrder = i;
    }
    final head = frames.first;
    final text = head.controller.text;
    final attributes = List<TextSpanAttribute>.of(head.controller.attributes);
    final attrPrint = Object.hashAll(attributes.map((a) => a.fingerprint));
    final geometry = <double>[for (final f in frames) ...[f.size.width, f.size.height, f.fontSize], attrPrint.toDouble()];
    final old = layouts[id];
    if (old != null && old.text == text && listEquals(old.geometry, geometry) && old.slices.length == frames.length) return;
    final slices = layoutChain(frames, text, attributes, context: contextOf?.call(), measure: measure);
    // where the caret is, as a place in the text (the frame that is being typed in)
    TextBoxWidgetModel? typing;
    int? caret;
    for (final f in frames) {
      if (f.hasSlice && f.focusNode.hasFocus && f.slice.selection.isValid && old != null) {
        final was = old.of(f);
        if (was != null) {
          typing = f;
          caret = was.start + f.slice.selection.extentOffset.clamp(0, was.length);
        }
      }
    }
    final layout = ChainLayout(text, geometry, slices);
    layouts[id] = layout;
    _reflowing = true;
    ({TextBoxWidgetModel frame, int offset})? moved;
    try {
      for (var i = 0; i < frames.length; i++) {
        final f = frames[i];
        final r = slices[i];
        final part = text.substring(r.start, r.end);
        final within = attributesWithin(attributes, r.start, r.end);
        final c = f.slice;
        var selection = c.selection;
        if (identical(f, typing) && caret != null) {
          final at = layout.frameAt(caret);
          if (at == i) {
            selection = TextSelection.collapsed(offset: (caret - r.start).clamp(0, r.length));
          } else {
            moved = (frame: frames[at], offset: (caret - slices[at].start).clamp(0, slices[at].length));
          }
        }
        if (c.text == part && _same(c.attributes, within)) continue;
        c.value = TextEditingValue(
          text: part,
          selection: selection.isValid ? TextSelection(baseOffset: selection.baseOffset.clamp(0, part.length), extentOffset: selection.extentOffset.clamp(0, part.length)) : selection,
        );
        c.attributes
          ..clear()
          ..addAll(within);
        c.attributesChanged();
      }
    } finally {
      _reflowing = false;
    }
    resized();
    if (moved != null) onCaretMoved?.call(moved.frame, moved.offset);
  }

  static bool _same(List<TextSpanAttribute> a, List<TextSpanAttribute> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].fingerprint != b[i].fingerprint) return false;
    }
    return true;
  }

  /// Works out every chain there is.
  void reflowAll() {
    final boxes = boxesOf?.call();
    if (boxes == null) return;
    final ids = chainsOf(boxes).keys.toList();
    layouts.removeWhere((id, _) => !ids.contains(id));
    for (final id in ids) {
      reflow(id);
    }
  }

  /// Lets what is typed in the frame [frame] (through its own controller, which has only its part of the text) change the text of
  /// the chain. Done once for each frame, as soon as it is edited.
  void followSlice(TextBoxWidgetModel frame) {
    final c = frame.slice;
    if (_bound[c] != null) return;
    void listener() => _spliceFrom(frame);
    _bound[c] = listener;
    c.addListener(listener);
  }

  void _spliceFrom(TextBoxWidgetModel frame) {
    if (_reflowing || _splicing || frame.chainId == null) return;
    final boxes = boxesOf?.call();
    if (boxes == null) return;
    final id = frame.chainId!;
    final frames = chainFrames(boxes, id);
    if (frames.isEmpty || !frames.contains(frame)) return;
    final head = frames.first;
    final layout = layouts[id];
    final old = head.controller.text;
    if (layout == null || layout.text != old) return;
    final r = layout.of(frame);
    if (r == null) return;
    final part = frame.slice.text;
    final textChanged = old.substring(r.start, r.end) != part;
    final within = attributesWithin(head.controller.attributes, r.start, r.end);
    final attributesChanged = !_same(within, frame.slice.attributes);
    if (!textChanged && !attributesChanged) return;
    _splicing = true;
    try {
      final all = head.controller;
      if (textChanged) all.value = TextEditingValue(text: old.replaceRange(r.start, r.end, part), selection: const TextSelection.collapsed(offset: 0));
      // (the formatting inside the part is the part's now)
      final end = r.start + part.length;
      final kept = <TextSpanAttribute>[];
      for (final a in all.attributes) {
        if (a.end <= r.start || a.start >= end) {
          kept.add(a);
        } else {
          if (a.start < r.start) kept.add(TextSpanAttribute(start: a.start, end: r.start, type: a.type, value: a.value));
          if (a.end > end) kept.add(TextSpanAttribute(start: end, end: a.end, type: a.type, value: a.value));
        }
      }
      for (final a in frame.slice.attributes) {
        kept.add(TextSpanAttribute(start: a.start + r.start, end: a.end + r.start, type: a.type, value: a.value));
      }
      all.attributes
        ..clear()
        ..addAll(kept);
      all.attributesChanged();
    } finally {
      _splicing = false;
    }
    reflow(id);
  }
}
