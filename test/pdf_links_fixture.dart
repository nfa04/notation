import 'dart:io';

import 'package:pdf/widgets.dart' as pw;

/// A PDF of two pages: on the first a link to a web address (https://example.org/a) above a link to page two; page two has the
/// target of that link and nothing else.
Future<File> linkedPdf(Directory dir, [String name = 'l.pdf']) async {
  final doc = pw.Document();
  doc.addPage(pw.Page(
      build: (_) => pw.Column(children: [
            pw.UrlLink(destination: 'https://example.org/a', child: pw.Text('visit the site', style: const pw.TextStyle(fontSize: 24))),
            pw.SizedBox(height: 40),
            pw.Link(destination: 'target', child: pw.Text('go to page two', style: const pw.TextStyle(fontSize: 24))),
          ])));
  doc.addPage(pw.Page(build: (_) => pw.Anchor(name: 'target', child: pw.Text('page two'))));
  return File('${dir.path}/$name')..writeAsBytesSync(await doc.save());
}
