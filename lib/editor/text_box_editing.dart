import 'package:flutter/material.dart';

import '../markdown/live_markdown.dart' show LiveMarkdownController;
import 'package:notation_content/models/canvas_models.dart';

/// What the editor makes for a text box ([TextBoxWidgetModel] itself keeps plain data): kept with the box in
/// [TextBoxWidgetModel.editorSide] and let go of by [TextBoxWidgetModel.dispose].
class _TextBoxEditorState implements TextBoxEditorSide {
  LiveMarkdownController? slice;
  UndoHistoryController? undoHistory;
  FocusNode? focusNode;

  /// The controller the box's [TextBoxWidgetModel.binding] is, if the editor made it.
  LiveMarkdownController? controller;

  @override
  void dispose() {
    controller?.dispose();
    controller = null;
    slice?.dispose();
    slice = null;
    undoHistory?.dispose();
    undoHistory = null;
    focusNode?.dispose();
    focusNode = null;
  }
}

/// The editing side of a text box: the controller that edits its text, the slice a frame of a chain shows, the undo history and the
/// focus node of its text field. All of them are made the first time they are asked for (by the editor, which shows the box), and
/// from then on the box's text and formatting are the controller's. A note read for the sync, the history, an export or a preview
/// makes none of this at all.
extension TextBoxEditing on TextBoxWidgetModel {
  _TextBoxEditorState get _editing => (editorSide ??= _TextBoxEditorState()) as _TextBoxEditorState;

  /// What a frame of a chain shows and is edited through: the part of the chain's text that falls into this frame (set by
  /// the chain layout; a change made here goes into the chain's text, see `TextBoxController`).
  LiveMarkdownController get slice => _editing.slice ??= LiveMarkdownController()..revealing = true;

  bool get hasSlice => (editorSide as _TextBoxEditorState?)?.slice != null;

  /// What the box's text field has to undo (the field's own history of what was typed into it).
  UndoHistoryController get undoHistory => _editing.undoHistory ??= UndoHistoryController();

  bool get hasUndoHistory => (editorSide as _TextBoxEditorState?)?.undoHistory != null;

  /// What edits the box's text; made the first time it is asked for, with the text and formatting there are.
  ///
  /// It is a [LiveMarkdownController]: the Markdown is drawn as it is typed (the marks show around the caret, the text stays Markdown).
  LiveMarkdownController get controller {
    final state = _editing;
    final made = state.controller;
    if (made != null) return made;
    final c = LiveMarkdownController()
      ..revealing = true
      ..text = text
      ..attributes.addAll(attributes);
    state.controller = c;
    binding = c;
    return c;
  }

  /// Whether [controller] has been made (the box is, or was, shown in an editor).
  bool get hasController => (editorSide as _TextBoxEditorState?)?.controller != null;

  FocusNode get focusNode => _editing.focusNode ??= FocusNode();
}

/// The topmost of [boxes] that has text: what a page with its text in text boxes begins with.
TextBoxWidgetModel? topTextBox(Iterable<TextBoxWidgetModel> boxes) {
  TextBoxWidgetModel? top;
  for (final b in boxes) {
    if (b.controller.text.trim().isNotEmpty && (top == null || b.position.dy < top.position.dy)) top = b;
  }
  return top;
}
