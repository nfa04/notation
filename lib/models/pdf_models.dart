import 'dart:typed_data';
import 'dart:ui' as ui;

export 'package:notation_content/models/pdf_models.dart';

/// The picture of a PDF page as the editor shows it, and the size of the page.
class PdfPageData {
  /// The rendered page. Whoever keeps the data owns this handle and lets go of it with [release]; whoever shows it keeps a handle of
  /// its own (`image.clone()`), which stays good after that.
  final ui.Image image;

  /// The size of the page in PDF points (what [image] shows all of).
  final double pageWidth;
  final double pageHeight;

  PdfPageData({
    required this.image,
    required this.pageWidth,
    required this.pageHeight,
  });

  bool _released = false;

  /// Whether [image] can still be used: it cannot once the data was let go of (the lines and sizes can).
  bool get alive => !_released;

  /// What [image] takes in memory (the pixels are 4 bytes each, whatever is on the page).
  int get bytes => image.width * image.height * 4;

  /// Lets go of [image]. More than once is fine.
  void release() {
    if (_released) return;
    _released = true;
    image.dispose();
  }

  /// The page as PNG, for what needs a file format (an export). Encoding a page takes a while (200 ms to over a second), which is why
  /// the editor shows the picture itself and not a PNG of it.
  Future<Uint8List> png() async {
    if (_released) throw StateError('the page was let go of');
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return bytes!.buffer.asUint8List();
  }
}
