import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/markdown/live_markdown.dart';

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
}
