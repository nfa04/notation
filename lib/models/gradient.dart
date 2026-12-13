import 'dart:math' as math;
import 'dart:ui';

import 'package:notation_content/models/gradient.dart';

export 'package:notation_content/models/gradient.dart';

/// The painting side of [FillGradient] (the data is in the content package, which has no `dart:ui` shaders).
extension FillGradientShader on FillGradient {
  /// The paint's shader for a shape that takes [bounds], from [start] to [end]; null where the shape has no size to run over.
  Shader? shader(Rect bounds, Color start) {
    if (bounds.width < 1e-6 && bounds.height < 1e-6) return null;
    final c = bounds.center;
    if (radial) {
      final r = math.max(1.0, math.sqrt(bounds.width * bounds.width + bounds.height * bounds.height) / 2);
      return Gradient.radial(c, r, [start, end]);
    }
    final (from, to) = line(bounds);
    return Gradient.linear(from, to, [start, end]);
  }
}
