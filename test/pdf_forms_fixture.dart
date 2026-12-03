import 'dart:io';

import 'package:pdf/widgets.dart' as pw;

/// A PDF of two pages. Page one has a text field "name" (a value in it already if [name] is given), a checkbox "agree" and a drop-down
/// "country" (France, Germany, Italy); page two has a second text field "city" and the words "page two".
Future<File> formPdf(Directory dir, {String fileName = 'f.pdf', String? name, String? city}) async {
  final doc = pw.Document();
  pw.Widget label(String t) => pw.Padding(padding: const pw.EdgeInsets.only(top: 14, bottom: 2), child: pw.Text(t, style: const pw.TextStyle(fontSize: 12)));
  doc.addPage(pw.Page(
      build: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            label('Name'),
            pw.TextField(name: 'name', width: 200, height: 24, value: name, textStyle: const pw.TextStyle(fontSize: 14)),
            label('I agree'),
            pw.Checkbox(name: 'agree', value: false, width: 20, height: 20),
            label('Country'),
            pw.ChoiceField(name: 'country', width: 200, height: 24, items: const ['France', 'Germany', 'Italy'], textStyle: const pw.TextStyle(fontSize: 14)),
          ])));
  doc.addPage(pw.Page(
      build: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Text('page two'),
            label('City'),
            pw.TextField(name: 'city', width: 200, height: 24, value: city, textStyle: const pw.TextStyle(fontSize: 14)),
          ])));
  return File('${dir.path}/$fileName')..writeAsBytesSync(await doc.save());
}
