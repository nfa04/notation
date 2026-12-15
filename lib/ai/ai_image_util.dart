import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'ai_prompt.dart';

String _sniffMime(Uint8List bytes) {
  if (bytes.length >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47) return 'image/png';
  if (bytes.length >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) return 'image/jpeg';
  if (bytes.length >= 4 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) return 'image/gif';
  if (bytes.length >= 12 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50) {
    return 'image/webp';
  }
  return 'image/png';
}

/// Prepares [bytes] for a vision model: keeps small PNG/JPEG images lossless, and scales down larger ones or composites transparent
/// diagrams onto white as JPEG so they stay lightweight and readable.
AiImage prepareAiImage(
  Uint8List bytes, {
  String label = '',
  int maxSide = 1280,
  int jpegQuality = 85,
  int maxPngBytes = 200 * 1024,
}) {
  final mime = _sniffMime(bytes);
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return AiImage(bytes, mimeType: mime, label: label);
  if (decoded.width <= maxSide && decoded.height <= maxSide && bytes.length <= maxPngBytes && (mime == 'image/png' || mime == 'image/jpeg')) {
    return AiImage(bytes, mimeType: mime, label: label);
  }
  var image = decoded;
  if (image.width > maxSide || image.height > maxSide) {
    image = image.width >= image.height
        ? img.copyResize(image, width: maxSide, interpolation: img.Interpolation.linear)
        : img.copyResize(image, height: maxSide, interpolation: img.Interpolation.linear);
  }
  if (image.hasAlpha) {
    final white = img.Image(width: image.width, height: image.height);
    img.fill(white, color: img.ColorRgb8(255, 255, 255));
    img.compositeImage(white, image);
    image = white;
  }
  return AiImage(Uint8List.fromList(img.encodeJpg(image, quality: jpegQuality)), mimeType: 'image/jpeg', label: label);
}

final _docImagePattern = RegExp(r'!\[[^\]]*\]\((image:[^)\s]+)\)');

/// Extracts deduplicated `image:...` targets referenced in [markdown].
List<String> documentImageTargets(String markdown) {
  final seen = <String>{};
  final out = <String>[];
  for (final m in _docImagePattern.allMatches(markdown)) {
    final target = m.group(1)!;
    if (seen.add(target)) out.add(target);
  }
  return out;
}
