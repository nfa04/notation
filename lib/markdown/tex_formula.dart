import 'package:flutter/widgets.dart';
import 'package:flutter_math_fork/flutter_math.dart';

/// A formula that reads its LaTeX when it is built, so that each place it is on screen has its own.
///
/// A `Math` widget holds the formula it read, and that keeps what it last built, global keys and all: the same `Math` on screen twice
/// (a written document's text is laid out once out of sight to be measured, and its pieces are shown again on the sheets) gives the
/// same global key to two places, which Flutter does not allow (the app stopped at every change of tab). This widget can be on
/// screen any number of times.
class TexFormula extends StatelessWidget {
  final String tex;
  final TextStyle style;
  final bool display;

  /// What is shown when the LaTeX cannot be read.
  final Widget fallback;

  const TexFormula(this.tex, {super.key, required this.style, required this.display, required this.fallback});

  @override
  Widget build(BuildContext context) => Math.tex(
        tex,
        textStyle: style,
        mathStyle: display ? MathStyle.display : MathStyle.text,
        onErrorFallback: (_) => fallback,
      );
}
