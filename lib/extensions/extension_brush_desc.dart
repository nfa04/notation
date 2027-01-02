import '../models/brush.dart';
import 'package:notation_content/models/brush_desc.dart';

/// The look of the brush an extension offers, as a designed ink brush (the numbers an extension brush has are among those of an ink
/// brush, so it draws the same): kept with the notes drawn with it, to look the same where the extension is not.
BrushDesc descOfExtensionBrush(String title, BrushParams p) {
  final angle = p.nibAngle;
  return BrushDesc(BrushKind.ink, title, {
    'width': p.width,
    'pressure': p.pressure,
    'smoothing': p.smoothing,
    'taper': p.taper,
    'opacity': p.opacity,
    'jitter': p.jitter,
    if (angle != null) 'nibAngle': ((angle % 180) + 180) % 180, // (a nib looks the same turned half a round)
    'nibFlatness': p.nibFlatness,
  });
}
