import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/widgets.dart' as pw;

/// The fonts document text is written in when it is exported to PDF. The PDF standard fonts (Helvetica, Times, Courier) only know
/// Western letters: a non-breaking hyphen, „ “ quotation marks or an arrow came out as an empty box. These are embedded
/// TrueType fonts (Liberation: the same widths as Helvetica/Times/Courier, DejaVu Sans behind them for everything else).
class PdfTextFonts {
  PdfTextFonts._(this.sans, this.serif, this.mono, this.fallback);

  final PdfFontFamily sans, serif, mono;
  final List<pw.Font> fallback;

  static PdfTextFonts? _current;
  static Future<PdfTextFonts>? _loading;

  /// The fonts once [load] has finished; null before (the writer then uses the PDF standard fonts).
  static PdfTextFonts? get current => _current;

  /// Reads the fonts once. Where the app's assets cannot be read (a bare test), [current] stays null and the standard fonts are used.
  static Future<PdfTextFonts?> load() async {
    // (once read, they are handed out as they are: awaiting the cached future again would run in the zone that first asked)
    final ready = _current;
    if (ready != null) return ready;
    try {
      return await (_loading ??= _read().then((f) => _current = f));
    } catch (_) {
      _loading = null;
      return null;
    }
  }

  static Future<pw.Font> _font(String file) async => pw.Font.ttf(await rootBundle.load('assets/fonts/$file.ttf'));

  static Future<PdfFontFamily> _family(String name) async => PdfFontFamily(
      await _font('$name-Regular'), await _font('$name-Bold'), await _font('$name-Italic'), await _font('$name-BoldItalic'));

  static Future<PdfTextFonts> _read() async => PdfTextFonts._(
        await _family('LiberationSans'),
        await _family('LiberationSerif'),
        await _family('LiberationMono'),
        [
          await _font('DejaVuSans'),
          await _font('DejaVuSans-Bold'),
          await _font('DejaVuSans-Oblique'),
          await _font('DejaVuSans-BoldOblique'),
        ],
      );
}

class PdfFontFamily {
  const PdfFontFamily(this.regular, this.bold, this.italic, this.boldItalic);
  final pw.Font regular, bold, italic, boldItalic;

  pw.TextStyle style(List<pw.Font> fallback) =>
      pw.TextStyle(font: regular, fontBold: bold, fontItalic: italic, fontBoldItalic: boldItalic, fontFallback: fallback);
}

/// The text style for [family] ("Serif", "Mono", otherwise sans) with the embedded fonts; the PDF standard font's when they are not loaded.
pw.TextStyle pdfTextStyle(String? family) {
  final f = PdfTextFonts.current;
  if (f == null) {
    return switch (family) {
      'Serif' => pw.TextStyle(font: pw.Font.times(), fontBold: pw.Font.timesBold(), fontItalic: pw.Font.timesItalic(), fontBoldItalic: pw.Font.timesBoldItalic()),
      'Mono' => pw.TextStyle(font: pw.Font.courier(), fontBold: pw.Font.courierBold(), fontItalic: pw.Font.courierOblique(), fontBoldItalic: pw.Font.courierBoldOblique()),
      _ => pw.TextStyle(font: pw.Font.helvetica(), fontBold: pw.Font.helveticaBold(), fontItalic: pw.Font.helveticaOblique(), fontBoldItalic: pw.Font.helveticaBoldOblique()),
    };
  }
  return (switch (family) { 'Serif' => f.serif, 'Mono' => f.mono, _ => f.sans }).style(f.fallback);
}
