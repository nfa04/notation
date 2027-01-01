// How long the PDF editor's calls take in a browser, where PDFium runs on the page and holds it up meanwhile. Printed for the log,
// never asserted: it is what decides whether PDFium is worth moving into a worker.
@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/pdf/pdf_content_editor.dart';
import 'package:pdf/widgets.dart' as pw;

/// What web/pdfium_sync.js defines (index.html loads it; a test page does not).
const _loader = r'''
globalThis.pdfiumSyncLoad = async function (workerScript, wasmBytes) {
  const make = new Function('postMessage', 'onmessage', 'importScripts', 'pdfiumWasmUrl', workerScript + '\n;return { Pdfium, emEnv, wasi };');
  const worker = make(function () {}, null, function () {}, '');
  const result = await WebAssembly.instantiate(wasmBytes, { env: worker.emEnv, wasi_snapshot_preview1: worker.wasi });
  worker.Pdfium.initWith(result.instance.exports);
  result.instance.exports.FPDF_InitLibrary();
  return {
    exports: result.instance.exports,
    addFunction: worker.Pdfium.addFunction,
    removeFunction: worker.Pdfium.removeFunction,
  };
};
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('time of open, objects, an edit and save', () async {
    globalContext.callMethod<JSAny?>('eval'.toJS, _loader.toJS);
    for (final lines in [100, 1500]) {
      final doc = pw.Document();
      doc.addPage(pw.Page(
          build: (_) => pw.Stack(children: [
                for (var i = 0; i < lines; i++) pw.Positioned(left: (i % 5) * 95.0, top: (i ~/ 5) * 2.4, child: pw.Text('line $i', style: const pw.TextStyle(fontSize: 6))),
              ])));
      final bytes = await doc.save();
      // (each step is printed as it ends, so that one that never does is known)
      var clock = Stopwatch()..start();
      void took(String what) {
        // ignore: avoid_print
        print('PDFium on the page, $lines texts (${bytes.length ~/ 1024} kB): $what ${clock.elapsedMilliseconds} ms');
        clock = Stopwatch()..start();
      }

      Future<T> within<T>(Future<T> step) => step.timeout(const Duration(seconds: 40));
      try {
        await within(rootBundle.load('packages/pdfrx/assets/pdfium.wasm'));
        took('the module is read');
        final editor = await within(PdfContentEditor.open(bytes));
        took('open (the first one starts PDFium)');
        final texts = (await within(editor.objects(0))).where((o) => o.kind == PdfObjectKind.text).toList();
        took('objects');
        await within(editor.setText(0, texts.first, 'edited line'));
        took('edit');
        await within(editor.save());
        took('save');
        await within(editor.close());
      } catch (e) {
        // ignore: avoid_print
        print('PDFium on the page could not be timed: $e');
        return;
      }
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
