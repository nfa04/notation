import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/markdown/live_markdown.dart';
import 'package:notes/markdown/tex_formula.dart';

/// A written document's pieces are laid out once out of sight (to be measured) and shown again on the sheets: the same spans, with
/// the same formula widgets in them, are on screen twice. Each formula must build its own (a shared one gave two places one global key).
void main() {
  testWidgets('the same pieces with formulas can be shown twice', (t) async {
    final c = LiveMarkdownController()..text = 'Inline \$x^2 + 1\$ and\n\n\$\$\\frac{a}{b}\$\$\n';
    final pieces = LivePieces(atOnce: true);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListenableBuilder(
          listenable: pieces,
          builder: (context, _) => Column(children: [
            Offstage(child: SizedBox(width: 500, child: LiveMarkdownView(controller: c, fontSize: 16, inTurn: pieces))),
            if (pieces.shown.isNotEmpty) SizedBox(width: 500, child: LiveMarkdownView(controller: c, fontSize: 16, pieces: pieces.shown)),
          ]),
        ),
      ),
    ));
    await t.pump();
    await t.pump();
    expect(pieces.shown, isNotEmpty);
    expect(t.takeException(), isNull);
  });

  testWidgets('a formula in a line that is wider than the line is made smaller, and a short one keeps its size', (t) async {
    Future<(Rect, Rect)> shown(String tex) async {
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 300,
              child: Text.rich(key: const ValueKey('line'), TextSpan(children: [const TextSpan(text: 'So '), WidgetSpan(alignment: PlaceholderAlignment.middle, child: TexFormula(tex, style: const TextStyle(fontSize: 16), display: false, fallback: const Text('?')))])),
            ),
          ),
        ),
      ));
      expect(t.takeException(), isNull);
      return (t.getRect(find.byType(TexFormula)), t.getRect(find.byKey(const ValueKey('line'))));
    }

    final (wide, line) = await shown(r'(2x) \cdot \sin(x) + (x^2) \cdot \cos(x) = 2x\sin(x) + x^2\cos(x) + 2x\sin(x) + x^2\cos(x)');
    expect(wide.right, lessThanOrEqualTo(line.left + 300.5));
    final (short, _) = await shown('x^2');
    expect(short.height, greaterThan(10));
    expect(short.width, lessThan(40));
  });
}
