import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// One colour of a palette file: its name (may be empty) and the colour as 0xAARRGGBB (always opaque).
class Swatch {
  final String name;
  final int argb;

  const Swatch(this.name, this.argb);

  @override
  bool operator ==(Object other) => other is Swatch && other.name == name && other.argb == argb;

  @override
  int get hashCode => Object.hash(name, argb);

  @override
  String toString() => 'Swatch($name, ${argb.toRadixString(16)})';
}

/// A named group of colours inside an .ase file (colours outside any group are in a group with the name '').
class SwatchGroup {
  final String name;
  final List<Swatch> swatches;

  const SwatchGroup(this.name, this.swatches);
}

/// A palette read from a file (or kept by the app): a name and its colours; [groups] says how an .ase file grouped them (empty for
/// other formats), the colours of all groups are in [swatches] in file order.
class SwatchPalette {
  final String name;
  final List<Swatch> swatches;
  final List<SwatchGroup> groups;

  const SwatchPalette(this.name, this.swatches, {this.groups = const []});

  List<int> get colours => [for (final s in swatches) s.argb];
}

/// Why a palette file was not taken: it is not that format, or it is cut short.
class SwatchFormatException implements Exception {
  final String message;

  const SwatchFormatException(this.message);

  @override
  String toString() => 'SwatchFormatException: $message';
}

const int _maxSwatches = 5000;

int _rgb(double r, double g, double b) {
  int c(double v) => (v.isNaN ? 0 : v.clamp(0.0, 1.0) * 255).round();
  return 0xFF000000 | (c(r) << 16) | (c(g) << 8) | c(b);
}

/// CMYK (each 0 to 1) to a colour by the plain formula R = (1 - C)(1 - K) and so on. It is not colour managed (a print profile would give
/// duller colours); it is what most free tools do and is right for black, white and the pure inks.
int cmykToArgb(double c, double m, double y, double k) => _rgb((1 - c) * (1 - k), (1 - m) * (1 - k), (1 - y) * (1 - k));

/// CIE Lab (L 0 to 100, a and b about -128 to 127, white point D50 as in Adobe files) to sRGB: Lab to XYZ (D50), then to linear sRGB with
/// the D50-adapted matrix (Bradford) and the sRGB curve; colours outside what sRGB can show are cut to its edge. Close to what a colour
/// managed program shows, not exact.
int labToArgb(double l, double a, double b) {
  const xn = 0.96422, yn = 1.0, zn = 0.82521;
  final fy = (l + 16) / 116, fx = fy + a / 500, fz = fy - b / 200;
  double inv(double t) => t * t * t > 216 / 24389 ? t * t * t : (116 * t - 16) / (24389 / 27);
  final x = xn * inv(fx), y = yn * (l > 8 ? math.pow(fy, 3).toDouble() : l / (24389 / 27)), z = zn * inv(fz);
  final r = 3.1338561 * x - 1.6168667 * y - 0.4906146 * z;
  final g = -0.9787684 * x + 1.9161415 * y + 0.0334540 * z;
  final bl = 0.0719453 * x - 0.2289914 * y + 1.4052427 * z;
  double enc(double v) {
    v = v.clamp(0.0, 1.0);
    return v <= 0.0031308 ? 12.92 * v : 1.055 * math.pow(v, 1 / 2.4).toDouble() - 0.055;
  }
  return _rgb(enc(r), enc(g), enc(bl));
}

/// Reads an Adobe Swatch Exchange file ("ASEF", big-endian): blocks of colour entries (RGB, CMYK, Gray or LAB, as floats) and group
/// starts and ends. [fallbackName] names the palette (an .ase file has no name of its own beyond its groups). Throws a
/// [SwatchFormatException] for a file that is not .ase, is cut short or has no colour in it; never anything else.
SwatchPalette parseAse(Uint8List bytes, {String fallbackName = 'Palette'}) {
  try {
    return _parseAse(bytes, fallbackName);
  } on SwatchFormatException {
    rethrow;
  } on RangeError {
    throw const SwatchFormatException('The file ends too early.');
  } on FormatException {
    throw const SwatchFormatException('The file has text that cannot be read.');
  }
}

SwatchPalette _parseAse(Uint8List bytes, String fallbackName) {
  if (bytes.length < 12 || bytes[0] != 0x41 || bytes[1] != 0x53 || bytes[2] != 0x45 || bytes[3] != 0x46) {
    throw const SwatchFormatException('This is not an Adobe Swatch Exchange file.');
  }
  final d = ByteData.sublistView(bytes);
  final blocks = d.getUint32(8);
  var at = 12;
  final groups = <SwatchGroup>[];
  var groupName = '';
  var current = <Swatch>[];
  var open = false;
  void close() {
    if (current.isNotEmpty || open) groups.add(SwatchGroup(groupName, current));
    current = <Swatch>[];
  }

  var total = 0;
  for (var i = 0; i < blocks; i++) {
    if (at + 6 > bytes.length) throw const SwatchFormatException('The file ends too early.');
    final type = d.getUint16(at);
    final len = d.getUint32(at + 2);
    final body = at + 6;
    if (len > bytes.length - body) throw const SwatchFormatException('The file ends too early.');
    final end = body + len;
    switch (type) {
      case 0xC001: // group start
        close();
        groupName = _aseName(d, body, end).$1;
        open = true;
      case 0xC002: // group end
        close();
        groupName = '';
        open = false;
      case 0x0001: // colour
        final (name, p) = _aseName(d, body, end);
        if (p + 4 > end) throw const SwatchFormatException('A colour is cut short.');
        final model = String.fromCharCodes(bytes.sublist(p, p + 4));
        double f(int n) {
          final o = p + 4 + n * 4;
          if (o + 4 > end) throw const SwatchFormatException('A colour is cut short.');
          return d.getFloat32(o);
        }
        final int argb;
        switch (model) {
          case 'RGB ':
            argb = _rgb(f(0), f(1), f(2));
          case 'CMYK':
            argb = cmykToArgb(f(0), f(1), f(2), f(3));
          case 'Gray':
            argb = _rgb(f(0), f(0), f(0));
          case 'LAB ':
            argb = labToArgb(f(0) * 100, f(1), f(2));
          default:
            throw SwatchFormatException('The colour model "$model" is not known.');
        }
        if (++total > _maxSwatches) throw const SwatchFormatException('The file has too many colours.');
        current.add(Swatch(name, argb));
      default:
        break; // a block of a kind this reader does not know is skipped by its length
    }
    at = end;
  }
  close();
  final swatches = [for (final g in groups) ...g.swatches];
  if (swatches.isEmpty) throw const SwatchFormatException('The file has no colours.');
  final named = groups.where((g) => g.name.isNotEmpty);
  final name = named.length == 1 ? named.single.name : fallbackName;
  return SwatchPalette(name, swatches, groups: groups);
}

// A name: a count of UTF-16 units (with the end mark) and the units, big-endian. Returns the text and where the next field starts.
(String, int) _aseName(ByteData d, int at, int end) {
  if (at + 2 > end) throw const SwatchFormatException('A name is cut short.');
  final n = d.getUint16(at);
  final from = at + 2, to = from + n * 2;
  if (to > end) throw const SwatchFormatException('A name is cut short.');
  final units = [for (var i = from; i < to; i += 2) d.getUint16(i)];
  if (units.isNotEmpty && units.last == 0) units.removeLast();
  return (String.fromCharCodes(units), to);
}

/// Reads a GIMP or Inkscape palette (.gpl): the line "GIMP Palette", optional "Name:" and "Columns:" lines, "#" comments, and a row
/// "R G B name" (0 to 255, the name may be missing or have spaces) for each colour. A row that is not that is skipped; throws a
/// [SwatchFormatException] when the header is missing or no colour is left.
SwatchPalette parseGpl(String text, {String fallbackName = 'Palette'}) {
  final lines = const LineSplitter().convert(text.replaceAll('\r', '\n').replaceFirst('\uFEFF', ''));
  var i = 0;
  while (i < lines.length && lines[i].trim().isEmpty) {
    i++;
  }
  if (i >= lines.length || lines[i].trim() != 'GIMP Palette') throw const SwatchFormatException('This is not a GIMP palette file.');
  var name = fallbackName;
  final out = <Swatch>[];
  for (i++; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('Name:')) {
      final n = line.substring(5).trim();
      if (n.isNotEmpty) name = n;
      continue;
    }
    if (line.startsWith('Columns:')) continue;
    final m = RegExp(r'^(\d{1,3})\s+(\d{1,3})\s+(\d{1,3})(?:\s+(.*))?$').firstMatch(line);
    if (m == null) continue;
    final r = int.parse(m[1]!), g = int.parse(m[2]!), b = int.parse(m[3]!);
    if (r > 255 || g > 255 || b > 255) continue;
    if (out.length >= _maxSwatches) throw const SwatchFormatException('The file has too many colours.');
    out.add(Swatch((m[4] ?? '').trim(), 0xFF000000 | (r << 16) | (g << 8) | b));
  }
  if (out.isEmpty) throw const SwatchFormatException('The file has no colours.');
  return SwatchPalette(name, out);
}

/// Reads [bytes] as .ase or .gpl by their content (the file name is only used for a name); null when it is neither or is damaged.
SwatchPalette? tryParseSwatches(Uint8List bytes, {String fileName = ''}) {
  final base = fileName.replaceAll(RegExp(r'\.[A-Za-z0-9]+$'), '').trim();
  final fallback = base.isEmpty ? 'Palette' : base;
  try {
    if (bytes.length >= 4 && bytes[0] == 0x41 && bytes[1] == 0x53 && bytes[2] == 0x45 && bytes[3] == 0x46) return parseAse(bytes, fallbackName: fallback);
    return parseGpl(utf8.decode(bytes, allowMalformed: true), fallbackName: fallback);
  } on SwatchFormatException {
    return null;
  }
}

/// A palette as the text of a .gpl file (GIMP, Inkscape, Krita and others read it).
String writeGpl(SwatchPalette palette) {
  final b = StringBuffer('GIMP Palette\nName: ${palette.name.replaceAll(RegExp(r'[\r\n]'), ' ')}\nColumns: 8\n#\n');
  for (final s in palette.swatches) {
    String c(int shift) => ((s.argb >> shift) & 0xFF).toString().padLeft(3);
    final name = s.name.replaceAll(RegExp(r'[\r\n]'), ' ').trim();
    b.writeln('${c(16)} ${c(8)} ${c(0)} ${name.isEmpty ? 'Untitled' : name}');
  }
  return b.toString();
}
