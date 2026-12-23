import 'package:flutter/material.dart' hide Text;
import 'package:flutter/semantics.dart';
import 'package:flutter_math_fork/flutter_math.dart';

import '../ink/ink_looks.dart';
import '../l10n/language.dart' show tr;
import '../l10n/text.dart';

/// Handwriting shown as text: its reading typeset in the box the ink takes, in the colour of the ink; formulas (LaTeX between dollar
/// signs) are typeset as formulas. Taps on the page are the page's (see the editor): this is what a screen reader and a keyboard find.
class ShownInkText extends StatefulWidget {
  final String text;
  final Color color;

  /// Shows the ink for a moment, with what else can be done.
  final VoidCallback onOpen;

  /// Back to ink, for good.
  final VoidCallback onShowInk;
  final VoidCallback onEdit;

  const ShownInkText({super.key, required this.text, required this.color, required this.onOpen, required this.onShowInk, required this.onEdit});

  @override
  State<ShownInkText> createState() => _ShownInkTextState();
}

class _ShownInkTextState extends State<ShownInkText> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: tr('Handwriting shown as text: {text}', {'text': widget.text}),
      button: true,
      onTap: widget.onOpen,
      customSemanticsActions: {CustomSemanticsAction(label: tr('Show ink')): widget.onShowInk, CustomSemanticsAction(label: tr('Edit text')): widget.onEdit},
      excludeSemantics: true,
      child: FocusableActionDetector(
        onShowFocusHighlight: (on) => setState(() => _focused = on),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
            widget.onOpen();
            return null;
          }),
        },
        child: DecoratedBox(
          decoration: BoxDecoration(border: _focused ? Border.all(color: Theme.of(context).colorScheme.primary) : null),
          child: RepaintBoundary(child: FittedBox(fit: BoxFit.contain, alignment: AlignmentDirectional.centerStart, child: typesetReading(widget.text, widget.color))),
        ),
      ),
    );
  }
}

/// The text of [p] in its box, as big as the box.
Widget shownLookBox(PlacedLook p) => SizedBox(
      width: p.bounds.width + 4,
      height: p.bounds.height + 4,
      child: FittedBox(fit: BoxFit.contain, alignment: Alignment.centerLeft, child: typesetReading(p.look.text, p.color)),
    );

/// [shownLookBox] where it lies on its page, for a page that is drawn with widgets.
Widget placedLookText(PlacedLook p) => Positioned(left: p.bounds.left - 2, top: p.bounds.top - 2, child: shownLookBox(p));

/// What was typeset before, so that a page built again does not set its formulas again (the same widget is not built twice over).
final Map<(String, int), Widget> _set = {};

/// The size the text is set at before it is fitted into its box.
const _size = 40.0;

final _math = RegExp(r'\$\$([^$]+)\$\$|\$([^$]+)\$');

/// [text] set in [color], line by line.
Widget typesetReading(String text, Color color) {
  final key = (text, color.toARGB32());
  final kept = _set[key];
  if (kept != null) return kept;
  if (_set.length >= 200) _set.remove(_set.keys.first);
  final style = TextStyle(fontSize: _size, height: 1.25, color: color);
  Widget formula(String tex, {bool alone = false}) => Math.tex(tex, textStyle: style, mathStyle: alone ? MathStyle.display : MathStyle.text, onErrorFallback: (_) => Text.verbatim(tex, style: style));
  Widget line(String l) {
    final whole = _math.firstMatch(l);
    if (whole != null && whole.start == 0 && whole.end == l.length) return formula(whole[1] ?? whole[2]!, alone: true);
    final spans = <InlineSpan>[];
    var at = 0;
    for (final m in _math.allMatches(l)) {
      if (m.start > at) spans.add(TextSpan(text: l.substring(at, m.start)));
      spans.add(WidgetSpan(alignment: PlaceholderAlignment.middle, child: formula(m[1] ?? m[2]!)));
      at = m.end;
    }
    if (at < l.length) spans.add(TextSpan(text: l.substring(at)));
    return Text.rich(TextSpan(style: style, children: spans), softWrap: false);
  }

  final lines = text.trim().split('\n');
  return _set[key] = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [for (final l in lines) line(l.trim())]);
}
