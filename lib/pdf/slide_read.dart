/// Reads of the pages of a PDF what [matchSlides] needs.
library;

import 'dart:typed_data';

import 'package:pdfrx/pdfrx.dart';

import 'slide_match.dart';

/// Pages with fewer words than this get a picture too (headers and footers are still counted here).
const int _fewWords = 20;

/// The text of each page of [doc], and a small picture of those with little of it. [stop] ends it early (the list is then shorter).
/// The pictures are made by the PDF engine, off this isolate, a page at a time.
Future<List<SlidePage>> readSlidePages(PdfDocument doc, {bool Function()? stop}) async {
  final out = <SlidePage>[];
  for (var i = 0; i < doc.pages.length; i++) {
    if (stop?.call() ?? false) break;
    final page = await doc.pages[i].ensureLoaded();
    final text = (await page.loadText())?.fullText ?? '';
    Uint8List? print;
    if (text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length < _fewWords) print = await _print(page);
    out.add(SlidePage(text, print));
  }
  return out;
}

/// The picture is made [_over] times as big as the hash needs and averaged down, so that thin lines are not missed.
const int _over = 8;

Future<Uint8List?> _print(PdfPage page) async {
  const width = slidePrintWidth * _over, height = slidePrintHeight * _over;
  final image = await page.render(width: width, height: height, fullWidth: width.toDouble(), fullHeight: height.toDouble(), backgroundColor: 0xFFFFFFFF);
  if (image == null) return null;
  try {
    final small = Uint8List(slidePrintWidth * slidePrintHeight * 4);
    for (var y = 0; y < slidePrintHeight; y++) {
      for (var x = 0; x < slidePrintWidth; x++) {
        for (var c = 0; c < 4; c++) {
          var sum = 0;
          for (var dy = 0; dy < _over; dy++) {
            for (var dx = 0; dx < _over; dx++) {
              sum += image.pixels[((y * _over + dy) * image.width + x * _over + dx) * 4 + c];
            }
          }
          small[(y * slidePrintWidth + x) * 4 + c] = sum ~/ (_over * _over);
        }
      }
    }
    return slidePrint(small);
  } finally {
    image.dispose();
  }
}
