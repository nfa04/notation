// Copies of the types of `dart:ui` the note content uses, for programs that do not have Flutter. Each does what the one of the
// Flutter engine does (the same formulas, the same equality), only what the content uses is here. The Flutter app does not use this
// file: `ui_types.dart` hands it the real types.
import 'dart:math' as math;

double _lerpDouble(double a, double b, double t) => a * (1.0 - t) + b * t;

double _clamp01(double x) => x < 0.0 ? 0.0 : (x > 1.0 ? 1.0 : x);

/// What [Offset] and [Size] have in common: two numbers.
abstract class OffsetBase {
  const OffsetBase(this._dx, this._dy);

  final double _dx;
  final double _dy;

  bool get isInfinite => _dx >= double.infinity || _dy >= double.infinity;

  bool get isFinite => _dx.isFinite && _dy.isFinite;

  bool operator <(OffsetBase other) => _dx < other._dx && _dy < other._dy;

  bool operator <=(OffsetBase other) => _dx <= other._dx && _dy <= other._dy;

  bool operator >(OffsetBase other) => _dx > other._dx && _dy > other._dy;

  bool operator >=(OffsetBase other) => _dx >= other._dx && _dy >= other._dy;

  @override
  bool operator ==(Object other) => other is OffsetBase && other._dx == _dx && other._dy == _dy;

  @override
  int get hashCode => Object.hash(_dx, _dy);

  @override
  String toString() => 'OffsetBase(${_dx.toStringAsFixed(1)}, ${_dy.toStringAsFixed(1)})';
}

/// A point or a move in two dimensions.
class Offset extends OffsetBase {
  const Offset(super.dx, super.dy);

  factory Offset.fromDirection(double direction, [double distance = 1.0]) => Offset(distance * math.cos(direction), distance * math.sin(direction));

  double get dx => _dx;
  double get dy => _dy;

  double get distance => math.sqrt(dx * dx + dy * dy);

  double get distanceSquared => dx * dx + dy * dy;

  double get direction => math.atan2(dy, dx);

  static const Offset zero = Offset(0.0, 0.0);

  static const Offset infinite = Offset(double.infinity, double.infinity);

  Offset scale(double scaleX, double scaleY) => Offset(dx * scaleX, dy * scaleY);

  Offset translate(double translateX, double translateY) => Offset(dx + translateX, dy + translateY);

  Offset operator -() => Offset(-dx, -dy);

  Offset operator -(Offset other) => Offset(dx - other.dx, dy - other.dy);

  Offset operator +(Offset other) => Offset(dx + other.dx, dy + other.dy);

  Offset operator *(double operand) => Offset(dx * operand, dy * operand);

  Offset operator /(double operand) => Offset(dx / operand, dy / operand);

  Offset operator ~/(double operand) => Offset((dx ~/ operand).toDouble(), (dy ~/ operand).toDouble());

  Offset operator %(double operand) => Offset(dx % operand, dy % operand);

  Rect operator &(Size other) => Rect.fromLTWH(dx, dy, other.width, other.height);

  static Offset? lerp(Offset? a, Offset? b, double t) {
    if (b == null) {
      if (a == null) return null;
      return a * (1.0 - t);
    }
    if (a == null) return b * t;
    return Offset(_lerpDouble(a.dx, b.dx, t), _lerpDouble(a.dy, b.dy, t));
  }

  @override
  bool operator ==(Object other) => other is Offset && other.dx == dx && other.dy == dy;

  @override
  int get hashCode => Object.hash(dx, dy);

  @override
  String toString() => 'Offset(${dx.toStringAsFixed(1)}, ${dy.toStringAsFixed(1)})';
}

/// A width and a height.
class Size extends OffsetBase {
  const Size(super.width, super.height);

  Size.copy(Size source) : super(source.width, source.height);

  const Size.square(double dimension) : super(dimension, dimension);

  const Size.fromWidth(double width) : super(width, double.infinity);

  const Size.fromHeight(double height) : super(double.infinity, height);

  const Size.fromRadius(double radius) : super(radius * 2.0, radius * 2.0);

  double get width => _dx;
  double get height => _dy;

  double get aspectRatio {
    if (height != 0.0) return width / height;
    if (width > 0.0) return double.infinity;
    if (width < 0.0) return double.negativeInfinity;
    return 0.0;
  }

  static const Size zero = Size(0.0, 0.0);

  static const Size infinite = Size(double.infinity, double.infinity);

  bool get isEmpty => width <= 0.0 || height <= 0.0;

  OffsetBase operator -(OffsetBase other) {
    if (other is Size) return Offset(width - other.width, height - other.height);
    if (other is Offset) return Size(width - other.dx, height - other.dy);
    throw ArgumentError(other);
  }

  Size operator +(Offset other) => Size(width + other.dx, height + other.dy);

  Size operator *(double operand) => Size(width * operand, height * operand);

  Size operator /(double operand) => Size(width / operand, height / operand);

  Size operator ~/(double operand) => Size((width ~/ operand).toDouble(), (height ~/ operand).toDouble());

  Size operator %(double operand) => Size(width % operand, height % operand);

  double get shortestSide => math.min(width.abs(), height.abs());

  double get longestSide => math.max(width.abs(), height.abs());

  Offset topLeft(Offset origin) => origin;
  Offset topCenter(Offset origin) => Offset(origin.dx + width / 2.0, origin.dy);
  Offset topRight(Offset origin) => Offset(origin.dx + width, origin.dy);
  Offset centerLeft(Offset origin) => Offset(origin.dx, origin.dy + height / 2.0);
  Offset center(Offset origin) => Offset(origin.dx + width / 2.0, origin.dy + height / 2.0);
  Offset centerRight(Offset origin) => Offset(origin.dx + width, origin.dy + height / 2.0);
  Offset bottomLeft(Offset origin) => Offset(origin.dx, origin.dy + height);
  Offset bottomCenter(Offset origin) => Offset(origin.dx + width / 2.0, origin.dy + height);
  Offset bottomRight(Offset origin) => Offset(origin.dx + width, origin.dy + height);

  bool contains(Offset offset) => offset.dx >= 0.0 && offset.dx < width && offset.dy >= 0.0 && offset.dy < height;

  Size get flipped => Size(height, width);

  static Size? lerp(Size? a, Size? b, double t) {
    if (b == null) {
      if (a == null) return null;
      return a * (1.0 - t);
    }
    if (a == null) return b * t;
    return Size(_lerpDouble(a.width, b.width, t), _lerpDouble(a.height, b.height, t));
  }

  @override
  bool operator ==(Object other) => other is Size && other._dx == _dx && other._dy == _dy;

  @override
  int get hashCode => Object.hash(_dx, _dy);

  @override
  String toString() => 'Size(${width.toStringAsFixed(1)}, ${height.toStringAsFixed(1)})';
}

/// An immutable rectangle, by its four edges.
class Rect {
  const Rect.fromLTRB(this.left, this.top, this.right, this.bottom);

  const Rect.fromLTWH(double left, double top, double width, double height) : this.fromLTRB(left, top, left + width, top + height);

  Rect.fromCircle({required Offset center, required double radius}) : this.fromCenter(center: center, width: radius * 2, height: radius * 2);

  Rect.fromCenter({required Offset center, required double width, required double height})
      : this.fromLTRB(center.dx - width / 2, center.dy - height / 2, center.dx + width / 2, center.dy + height / 2);

  Rect.fromPoints(Offset a, Offset b) : this.fromLTRB(math.min(a.dx, b.dx), math.min(a.dy, b.dy), math.max(a.dx, b.dx), math.max(a.dy, b.dy));

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => right - left;
  double get height => bottom - top;

  Size get size => Size(width, height);

  bool get hasNaN => left.isNaN || top.isNaN || right.isNaN || bottom.isNaN;

  static const Rect zero = Rect.fromLTRB(0.0, 0.0, 0.0, 0.0);

  static const double _giantScalar = 1.0E+9;

  static const Rect largest = Rect.fromLTRB(-_giantScalar, -_giantScalar, _giantScalar, _giantScalar);

  bool get isInfinite => left >= double.infinity || top >= double.infinity || right >= double.infinity || bottom >= double.infinity;

  bool get isFinite => left.isFinite && top.isFinite && right.isFinite && bottom.isFinite;

  bool get isEmpty => left >= right || top >= bottom;

  Rect shift(Offset offset) => Rect.fromLTRB(left + offset.dx, top + offset.dy, right + offset.dx, bottom + offset.dy);

  Rect translate(double translateX, double translateY) => Rect.fromLTRB(left + translateX, top + translateY, right + translateX, bottom + translateY);

  Rect inflate(double delta) => Rect.fromLTRB(left - delta, top - delta, right + delta, bottom + delta);

  Rect deflate(double delta) => inflate(-delta);

  Rect intersect(Rect other) => Rect.fromLTRB(math.max(left, other.left), math.max(top, other.top), math.min(right, other.right), math.min(bottom, other.bottom));

  Rect expandToInclude(Rect other) => Rect.fromLTRB(math.min(left, other.left), math.min(top, other.top), math.max(right, other.right), math.max(bottom, other.bottom));

  bool overlaps(Rect other) {
    if (right <= other.left || other.right <= left) return false;
    if (bottom <= other.top || other.bottom <= top) return false;
    return true;
  }

  double get shortestSide => math.min(width.abs(), height.abs());

  double get longestSide => math.max(width.abs(), height.abs());

  Offset get topLeft => Offset(left, top);
  Offset get topCenter => Offset(left + width / 2.0, top);
  Offset get topRight => Offset(right, top);
  Offset get centerLeft => Offset(left, top + height / 2.0);
  Offset get center => Offset(left + width / 2.0, top + height / 2.0);
  Offset get centerRight => Offset(right, top + height / 2.0);
  Offset get bottomLeft => Offset(left, bottom);
  Offset get bottomCenter => Offset(left + width / 2.0, bottom);
  Offset get bottomRight => Offset(right, bottom);

  bool contains(Offset offset) => offset.dx >= left && offset.dx < right && offset.dy >= top && offset.dy < bottom;

  static Rect? lerp(Rect? a, Rect? b, double t) {
    if (b == null) {
      if (a == null) return null;
      final k = 1.0 - t;
      return Rect.fromLTRB(a.left * k, a.top * k, a.right * k, a.bottom * k);
    }
    if (a == null) return Rect.fromLTRB(b.left * t, b.top * t, b.right * t, b.bottom * t);
    return Rect.fromLTRB(_lerpDouble(a.left, b.left, t), _lerpDouble(a.top, b.top, t), _lerpDouble(a.right, b.right, t), _lerpDouble(a.bottom, b.bottom, t));
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (runtimeType != other.runtimeType) return false;
    return other is Rect && other.left == left && other.top == top && other.right == right && other.bottom == bottom;
  }

  @override
  int get hashCode => Object.hash(left, top, right, bottom);

  @override
  String toString() => 'Rect.fromLTRB(${left.toStringAsFixed(1)}, ${top.toStringAsFixed(1)}, ${right.toStringAsFixed(1)}, ${bottom.toStringAsFixed(1)})';
}

/// A colour (sRGB), kept as four fractions like the engine's: each of alpha, red, green and blue is a number from 0 to 1.
class Color {
  /// From 0xAARRGGBB.
  const Color(int value) : this._fromARGBC(value >> 24, value >> 16, value >> 8, value);

  const Color.from({required double alpha, required double red, required double green, required double blue})
      : a = alpha,
        r = red,
        g = green,
        b = blue;

  const Color.fromARGB(int a, int r, int g, int b) : this._fromARGBC(a, r, g, b);

  const Color._fromARGBC(int alpha, int red, int green, int blue) : this.fromRGBO(red, green, blue, (alpha & 0xff) / 255);

  const Color.fromRGBO(int r, int g, int b, double opacity)
      : a = opacity,
        r = (r & 0xff) / 255,
        g = (g & 0xff) / 255,
        b = (b & 0xff) / 255;

  final double a;
  final double r;
  final double g;
  final double b;

  static int _floatToInt8(double x) => (x * 255.0).round().clamp(0, 255);

  int toARGB32() => _floatToInt8(a) << 24 | _floatToInt8(r) << 16 | _floatToInt8(g) << 8 | _floatToInt8(b) << 0;

  int get value => toARGB32();

  int get alpha => (0xff000000 & value) >> 24;

  double get opacity => alpha / 0xFF;

  int get red => (0x00ff0000 & value) >> 16;

  int get green => (0x0000ff00 & value) >> 8;

  int get blue => (0x000000ff & value) >> 0;

  Color withValues({double? alpha, double? red, double? green, double? blue}) {
    if (alpha == null && red == null && green == null && blue == null) return this;
    return Color.from(alpha: alpha ?? a, red: red ?? r, green: green ?? g, blue: blue ?? b);
  }

  Color withAlpha(int a) => Color.fromARGB(a, red, green, blue);

  Color withOpacity(double opacity) => withAlpha((255.0 * opacity).round());

  Color withRed(int r) => Color.fromARGB(alpha, r, green, blue);

  Color withGreen(int g) => Color.fromARGB(alpha, red, g, blue);

  Color withBlue(int b) => Color.fromARGB(alpha, red, green, b);

  static double _linearizeColorComponent(double component) {
    if (component <= 0.03928) return component / 12.92;
    return math.pow((component + 0.055) / 1.055, 2.4) as double;
  }

  /// A brightness from 0 (darkest) to 1 (lightest): the relative luminance (WCAG).
  double computeLuminance() {
    final double rr = _linearizeColorComponent(r);
    final double gg = _linearizeColorComponent(g);
    final double bb = _linearizeColorComponent(b);
    return 0.2126 * rr + 0.7152 * gg + 0.0722 * bb;
  }

  static Color? lerp(Color? x, Color? y, double t) {
    if (y == null) {
      if (x == null) return null;
      return _scaleAlpha(x, 1.0 - t);
    }
    if (x == null) return _scaleAlpha(y, t);
    return Color.from(
      alpha: _clamp01(_lerpDouble(x.a, y.a, t)),
      red: _clamp01(_lerpDouble(x.r, y.r, t)),
      green: _clamp01(_lerpDouble(x.g, y.g, t)),
      blue: _clamp01(_lerpDouble(x.b, y.b, t)),
    );
  }

  static Color _scaleAlpha(Color x, double factor) => x.withValues(alpha: _clamp01(x.a * factor));

  /// [foreground] painted over [background].
  static Color alphaBlend(Color foreground, Color background) {
    final double alpha = foreground.a;
    if (alpha == 0) return background;
    final double invAlpha = 1 - alpha;
    double backAlpha = background.a;
    if (backAlpha == 1) {
      return Color.from(
        alpha: 1,
        red: alpha * foreground.r + invAlpha * background.r,
        green: alpha * foreground.g + invAlpha * background.g,
        blue: alpha * foreground.b + invAlpha * background.b,
      );
    }
    backAlpha = backAlpha * invAlpha;
    final double outAlpha = alpha + backAlpha;
    return Color.from(
      alpha: outAlpha,
      red: (foreground.r * alpha + background.r * backAlpha) / outAlpha,
      green: (foreground.g * alpha + background.g * backAlpha) / outAlpha,
      blue: (foreground.b * alpha + background.b * backAlpha) / outAlpha,
    );
  }

  static int getAlphaFromOpacity(double opacity) => (_clamp01(opacity) * 255).round();

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other.runtimeType != runtimeType) return false;
    return other is Color && other.a == a && other.r == r && other.g == g && other.b == b;
  }

  @override
  int get hashCode => Object.hash(a, r, g, b);

  @override
  String toString() => 'Color(alpha: ${a.toStringAsFixed(4)}, red: ${r.toStringAsFixed(4)}, green: ${g.toStringAsFixed(4)}, blue: ${b.toStringAsFixed(4)})';
}

/// How a layer is mixed with what is under it (the same values, in the same order, as the engine's).
enum BlendMode {
  clear,
  src,
  dst,
  srcOver,
  dstOver,
  srcIn,
  dstIn,
  srcOut,
  dstOut,
  srcATop,
  dstATop,
  xor,
  plus,
  modulate,
  screen,
  overlay,
  darken,
  lighten,
  colorDodge,
  colorBurn,
  hardLight,
  softLight,
  difference,
  exclusion,
  multiply,
  hue,
  saturation,
  color,
  luminosity,
}
