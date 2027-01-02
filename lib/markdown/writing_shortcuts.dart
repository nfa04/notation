import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../editor/rich_text_controller.dart';
import 'package:notation_content/models/rich_text.dart';
import 'markdown_formatting.dart';

/// The keys that format text, the same in the written document and in a text box on a page: bold, italic, underline, headings, lists,
/// clearing the formatting, and Tab and Shift-Tab (a list item goes deeper or out; elsewhere Tab writes a tab). One map, so that a
/// key does not do one thing in one and another in the other.
///
/// [edit] applies a change to the text (the written document has its own way of doing that); without it the change is put into
/// [controller] as it is. Control and Command are the same key here, as in most programs.
///
/// When [includeShiftTab] is false, the caller handles `Shift+Tab` itself (for example via `Focus.onKeyEvent` calling [tabIn]) so
/// that focus traversal can run when the caret is not inside a list item.
Map<ShortcutActivator, VoidCallback> writingShortcuts(
  RichInlineTextController controller, {
  void Function(TextEditingValue Function(TextEditingValue change))? edit,
  bool includeShiftTab = true,
}) {
  final out = <ShortcutActivator, VoidCallback>{};
  void change(TextEditingValue Function(TextEditingValue) f) => edit != null ? edit(f) : controller.value = f(controller.value);
  void both(LogicalKeyboardKey key, VoidCallback run, {bool shift = false, bool alt = false}) {
    out[SingleActivator(key, control: true, shift: shift, alt: alt)] = run;
    out[SingleActivator(key, meta: true, shift: shift, alt: alt)] = run;
  }

  both(LogicalKeyboardKey.keyB, () => change((v) => toggleInline(v, '**')));
  both(LogicalKeyboardKey.keyI, () => change((v) => toggleInline(v, '*')));
  both(LogicalKeyboardKey.keyU, () => controller.toggleAttribute(AttributeType.underline));
  both(LogicalKeyboardKey.digit7, () => change((v) => toggleLineStyle(v, LineStyle.numbered)), shift: true);
  both(LogicalKeyboardKey.digit8, () => change((v) => toggleLineStyle(v, LineStyle.bullet)), shift: true);
  both(LogicalKeyboardKey.digit9, () => change((v) => toggleLineStyle(v, LineStyle.task)), shift: true);
  both(LogicalKeyboardKey.backslash, () {
    change(clearInlineMarkdown);
    controller.clearAttributes();
  });
  for (final (key, style) in const [
    (LogicalKeyboardKey.digit0, null),
    (LogicalKeyboardKey.digit1, LineStyle.heading1),
    (LogicalKeyboardKey.digit2, LineStyle.heading2),
    (LogicalKeyboardKey.digit3, LineStyle.heading3),
    (LogicalKeyboardKey.digit4, LineStyle.heading4),
    (LogicalKeyboardKey.digit5, LineStyle.heading5),
    (LogicalKeyboardKey.digit6, LineStyle.heading6),
  ]) {
    both(key, () => change((v) => setLineStyle(v, style)), alt: true);
  }
  out[const SingleActivator(LogicalKeyboardKey.tab)] = () => tabIn(controller, back: false, edit: edit);
  if (includeShiftTab) {
    out[const SingleActivator(LogicalKeyboardKey.tab, shift: true)] = () => tabIn(controller, back: true, edit: edit);
  }
  return out;
}

/// A list item goes one step deeper or out; elsewhere Tab writes a tab (Shift-Tab does nothing and returns `false` so callers can
/// let focus traversal handle the key).
bool tabIn(RichInlineTextController c, {required bool back, void Function(TextEditingValue Function(TextEditingValue))? edit}) {
  final nested = nestListItems(c.value, deeper: !back);
  if (nested != null) {
    edit != null ? edit((_) => nested) : c.value = nested;
    return true;
  } else if (!back) {
    final s = c.selection.isValid ? c.selection : TextSelection.collapsed(offset: c.text.length);
    c.value = TextEditingValue(text: c.text.replaceRange(s.start, s.end, '\t'), selection: TextSelection.collapsed(offset: s.start + 1));
    return true;
  }
  return false;
}
