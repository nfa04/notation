import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/editor/rich_text_controller.dart';
import 'package:notes/markdown/document_export.dart';
import 'package:notes/markdown/pdf_text_fonts.dart';
import 'package:notation_content/models/page_format.dart';
// ignore: implementation_imports
import 'package:pdf/src/pdf/font/ttf_parser.dart' show TtfParser;
import 'package:pdf/widgets.dart' as pw;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const text = 'Sizilien‑Expedition, Langzeit‐ und Edelmetall‑ und Naturalien‑Währungen, '
      '„Peloponnesischer Krieg“, «Peloponnesischer Krieg», “quote”, a–b—c, → ≤';

  test('the characters of a typographic text are all in the fonts the document PDF embeds', () async {
    final fonts = (await PdfTextFonts.load())!;
    for (final family in [fonts.sans, fonts.serif, fonts.mono]) {
      for (final face in [family.regular, family.bold, family.italic, family.boldItalic]) {
        final parsers = [face, ...fonts.fallback].map((f) => TtfParser((f as pw.TtfFont).data)).toList();
        for (final r in text.runes) {
          expect(parsers.any((p) => p.charToGlyphIndexMap.containsKey(r)), isTrue, reason: 'U+${r.toRadixString(16)} has no glyph');
        }
      }
    }
  });

  test('a document PDF is set in embedded fonts, not the standard ones that lack those characters', () async {
    final c = RichInlineTextController()..text = '# Titel\n\n$text\n';
    final bytes = await documentPdf(c, DocumentPages(format: PageFormat.a4, title: 'T', date: DateTime(2026, 12, 12)));
    final pdf = latin1.decode(bytes);
    expect(pdf, contains('LiberationSans'));
    expect(pdf, isNot(contains('/BaseFont /Helvetica')));
  });
}
