import 'dart:convert';
import 'dart:typed_data';

import '../l10n/language.dart';
import '../markdown/document_export.dart' show documentHtml;
import 'package:notation_content/models/rich_text.dart' show TextSpanAttribute;
import 'image_export.dart' show fileNameOf;

const _esc = HtmlEscape(HtmlEscapeMode.element);
const _attrEsc = HtmlEscape(HtmlEscapeMode.attribute);

/// A note as one web page that stands alone: the CSS is in it, the pages of handwriting are pictures in it (data), it needs no script
/// and asks nothing from the web. It reads on a phone and follows the light or dark setting of whoever opens it.
///
/// [document] is the written document of the note (its Markdown, with the [attributes] of its words; empty: none) and [pages] are the
/// PNG pictures of the pages that have more than the document on them, in order.
String publishedPageHtml({
  required String title,
  String document = '',
  List<TextSpanAttribute> attributes = const [],
  List<Uint8List> pages = const [],
  String language = 'en',
}) {
  final name = title.trim().isEmpty ? tr('Untitled') : title.trim();
  var style = '';
  var body = '';
  if (document.trim().isNotEmpty) {
    final html = documentHtml(document, attributes, title: name);
    style = RegExp(r'<style>([\s\S]*?)</style>').firstMatch(html)?.group(1) ?? '';
    body = RegExp(r'<main>([\s\S]*)</main>').firstMatch(html)?.group(1) ?? '';
    body = _withoutOutsideAddresses(body);
  }
  final figures = StringBuffer();
  for (var i = 0; i < pages.length; i++) {
    figures.write('<figure><img alt="${_attrEsc.convert(tr('Page {n}', {'n': i + 1}))}" loading="lazy" src="data:image/png;base64,${base64Encode(pages[i])}"></figure>\n');
  }
  return '''<!doctype html>
<html lang="${_attrEsc.convert(language)}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline';">
<meta name="color-scheme" content="light dark">
<meta name="referrer" content="no-referrer">
<title>${_esc.convert(name)}</title>
<style>
$style
:root { color-scheme: light dark; }
html { background: #fbfaf7; }
body { font-family: system-ui, -apple-system, 'Segoe UI', Roboto, 'Liberation Sans', Arial, sans-serif; font-size: 1.05rem; line-height: 1.6; max-width: 46rem; margin: 0 auto; padding: 1.5rem 1rem 3rem; color: #222; background: #fbfaf7; overflow-wrap: anywhere; }
h1.note-title { font-size: 1.8rem; line-height: 1.25; margin: 0 0 1.2rem; font-weight: 600; }
main { min-width: 0; }
img { max-width: 100%; height: auto; }
pre, table { max-width: 100%; overflow-x: auto; display: block; }
figure.page, section.pages figure { margin: 1.2rem 0; }
section.pages img { display: block; width: 100%; background: #fff; border: 1px solid #d8d4cc; border-radius: 4px; }
footer { margin-top: 3rem; font-size: .8rem; color: #595959; }
@media (prefers-color-scheme: dark) {
  html, body { background: #17171a; color: #e6e4df; }
  blockquote { border-left-color: #555; color: #bbb; }
  pre { background: #24242a; }
  th { background: #2a2a30; }
  th, td { border-color: #555; }
  a { color: #8ab4f8; }
  section.pages img { border-color: #3a3a40; }
  footer { color: #999; }
}
</style>
</head>
<body>
<main>
<h1 class="note-title">${_esc.convert(name)}</h1>
$body</main>
${figures.isEmpty ? '' : '<section class="pages">\n$figures</section>\n'}<footer>${_esc.convert(tr('Published with Notation'))}</footer>
</body>
</html>
''';
}

final _safeDataImage = RegExp(r'^data:image/(png|jpeg|jpg|gif|webp);base64,', caseSensitive: false);

/// Pictures that point at an address (a document may link a picture on the web) are left out: the page asks nothing from anywhere.
/// What the picture was called stays as text.
String _withoutOutsideAddresses(String html) => html.replaceAllMapped(
      RegExp(r'<img\b[^>]*>', caseSensitive: false),
      (m) {
        final tag = m.group(0)!;
        final src = RegExp(r'''\bsrc\s*=\s*["']([^"']*)["']''', caseSensitive: false).firstMatch(tag)?.group(1) ?? '';
        if (_safeDataImage.hasMatch(src)) return tag;
        final alt = RegExp(r'''\balt\s*=\s*["']([^"']*)["']''', caseSensitive: false).firstMatch(tag)?.group(1) ?? '';
        return alt.isEmpty ? '' : '<em>$alt</em>';
      },
    );

/// The name of the file a note is published as.
String publishedFileName(String title, String noteId) {
  final short = noteId.length > 8 ? noteId.substring(0, 8) : noteId;
  return '${fileNameOf(title, 'Note')} $short.html';
}
