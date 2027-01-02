import 'dart:math' as math;

import 'package:material_symbols_icons/symbols.dart';

import 'brush.dart';
import 'package:notation_content/models/brush_desc.dart';

/// The brushes made from designed brush descriptions (see [BrushDesc]): the part of them that needs the brush classes and their icons,
/// which a program that only reads and writes notes does not have.
extension BrushDescBuild on BrushDesc {
  double _p(String key) => valueOf(key);

  /// The brush this describes, ready for [Brushes].
  ///
  /// [asId] gives it another id: an extension's brush that came with a note is built from its copy and has the extension's id.
  Brush build({String? asId}) {
    final id = asId ?? this.id;
    switch (kind) {
      case BrushKind.ink:
        return ParamBrush(id, name, _inkParams(), icon: Symbols.brush);
      case BrushKind.roller:
        return RollerBrush(
          id: id,
          label: name,
          params: RollerParams(
            width: _p('width'),
            coat: _p('coat'),
            streaks: _p('streaks'),
            ridge: _p('ridge'),
            dryness: _p('dryness'),
            streakLength: _p('streakLength'),
            laneWidth: _p('laneWidth'),
            ridgeWidth: _p('ridgeWidth'),
            multiply: _p('blend') >= 0.5,
          ),
        );
      case BrushKind.soft:
        return _soft(id);
      case BrushKind.charcoal:
        return CharcoalBrush(
          id,
          name,
          Symbols.gradient,
          ParamBrush(id, name, BrushParams(width: _p('width'), pressure: _p('pressure'), smoothing: 0.2, jitter: _p('jitter'), opacity: math.max(_p('body'), 0.01), taper: _p('taper'))),
          dryness: _p('dryness'),
          dust: _p('dust'),
          grainSize: _p('grainSize'),
          runLength: _p('runLength'),
          dustSpread: _p('dustSpread'),
          dustSize: _p('dustSize'),
        );
      case BrushKind.stamp:
        return StampBrush(
          id,
          name,
          widthScale: _p('width'),
          params: StampParams(
            spacing: _p('spacing'),
            scatter: _p('scatter'),
            sizeJitter: _p('sizeJitter'),
            pressure: _p('pressure'),
            shape: StampShape.values[_p('shape').round().clamp(0, StampShape.values.length - 1)],
            squash: _p('squash'),
            angle: _p('angle'),
            angleJitter: _p('angleJitter'),
            follow: _p('follow') >= 0.5,
            opacity: _p('opacity'),
            lightness: _p('lightness'),
            hue: _p('hue'),
            multiply: _p('blend') >= 0.5,
            flow: _flow(),
            effects: _lineEffects(),
          ),
        );
      case BrushKind.mix:
        return MixBrush(id, name, parts[0].build(), parts[1].build(), sizeB: _p('sizeB'), underneath: _p('underneath') >= 0.5);
    }
  }

  ColourFlow _flow() => ColourFlow(
        gradientHue: _p('gradientHue'),
        gradientLight: _p('gradientLight'),
        rainbow: _p('rainbow'),
        fade: _p('fade'),
        pressureShade: kind == BrushKind.ink ? _p('pressureShade') : 0,
        speedShade: kind == BrushKind.ink ? _p('speedShade') : 0,
      );

  LineEffects _lineEffects() => LineEffects(
        dash: kind == BrushKind.ink ? _p('dash') : 0,
        dashGap: kind == BrushKind.ink ? _p('dashGap') : 1.5,
        shadow: _p('shadow'),
        shadowDistance: _p('shadowDistance'),
        shadowBlur: _p('shadowBlur'),
        glow: _p('glow'),
        glowHue: _p('glowHue'),
        outline: _p('outline'),
        outlineTone: _p('outlineTone'),
      );

  /// The points of the curve whose numbers are `<prefix>At0` … `<prefix>At100`, or null if the brush has none.
  List<double>? _curve(String prefix) {
    if (BrushDesc.curveSteps.every((k) => params['${prefix}At$k'] == null)) return null;
    return [for (final k in BrushDesc.curveSteps) params['${prefix}At$k'] ?? 1.0];
  }

  BrushParams _inkParams() => BrushParams(
        width: _p('width'),
        pressure: _p('pressure'),
        smoothing: _p('smoothing'),
        taper: _p('taper'),
        opacity: _p('opacity'),
        jitter: _p('jitter'),
        nibAngle: params['nibAngle'],
        nibFlatness: _p('nibFlatness'),
        pressureCurve: _p('pressureCurve'),
        speedThin: _p('speedThin'),
        startTaper: params['startTaper'],
        endTaper: params['endTaper'],
        waver: _p('waver'),
        lightness: _p('lightness'),
        hue: _p('hue'),
        multiply: _p('blend') >= 0.5,
        pressurePoints: _curve('pressure'),
        speedPoints: _curve('speed'),
        stabilise: _p('stabilise'),
        flow: _flow(),
        effects: _lineEffects(),
      );

  /// A soft brush: the same line drawn in layers, each narrower, whose opacities add up to a bell curve ([softness] 0 is flat with
  /// a hard edge, 1 is a sharp peak that fades to nothing); on the screen the layers are blurred as well, in proportion.
  SoftBrush _soft(String id) {
    final strength = _p('strength'), softness = _p('softness');
    // (the width of the bell: 6 is flat over the whole line, 0.3 a sharp peak; at 0.6 the edge has about a tenth of the middle, as a spray has)
    final sigma = 0.3 + 5.7 * math.pow(1 - softness, 3);
    double profile(double r) => math.exp(-(r * r) / (sigma * sigma));
    final peak = 0.85 * strength;
    const count = 16;
    final rings = <({double width, double opacity})>[];
    var before = 0.0;
    for (var i = 0; i < count; i++) {
      final w = 1 - i * 0.95 / (count - 1);
      // (what is on the page at this width once this layer is on is the target; the layer adds what is missing)
      final reach = peak * profile(w);
      // (a layer that adds less than half a percent to what is on the page already is not worth a layer: a flat brush is a few)
      if (i == 0 || reach - before > 0.006) {
        rings.add((width: w, opacity: math.max(1 - (1 - reach) / (1 - before), 0.002)));
        before = reach;
      }
    }
    final blurs = softness <= 0.05
        ? const <({double width, double opacity, double blur})>[]
        : [
            (width: (1.1 - softness).clamp(0.2, 0.95), opacity: 0.55 * strength, blur: 0.28 * softness * _p('blur')),
            (width: (0.5 - softness * 0.4667).clamp(0.08, 0.5), opacity: 0.5 * strength, blur: 0.1667 * softness * _p('blur')),
          ];
    return SoftBrush(id, name, Symbols.blur_on,
        widthScale: _p('width'), rings: rings, wobble: _p('wobble'), speckle: _p('speckle'), blurs: blurs, speckleSize: _p('speckleSize'), speckleSpread: _p('speckleSpread'));
  }
}

/// The ids of the extensions whose brushes [brushIds] name and this device has not (the extension is not installed, or is switched
/// off): lines of such a brush are drawn as the pen draws them. A brush of an extension is named `ext:<extension id>/<brush id>`.
List<String> extensionsMissingFor(Iterable<String> brushIds) {
  final out = <String>{};
  for (final id in brushIds.toSet()) {
    if (!id.startsWith('ext:') || Brushes.byId(id) != null) continue;
    final slash = id.indexOf('/');
    out.add(id.substring(4, slash < 0 ? id.length : slash));
  }
  return out.toList()..sort();
}

/// Makes brushes of the designed brushes there are ([CustomBrushes]) and puts them in [Brushes]; set as the [CustomBrushes.sink] when
/// the brush list is first used.
class BuiltBrushes implements DesignedBrushSink {
  const BuiltBrushes();

  static final Map<String, BrushDesc> _from = {};
  static final Map<String, Brush> _built = {};

  @override
  void synced(Map<String, BrushDesc> descs, Set<String> hidden) {
    for (final e in descs.entries) {
      if (_from[e.key] != e.value || _built[e.key] == null) _built[e.key] = e.value.build();
    }
    _built.removeWhere((id, _) => !descs.containsKey(id));
    _from
      ..clear()
      ..addAll(descs);
    Brushes.sync(customBrushPrefix, _built.values);
    Brushes.setUnlisted(hidden);
  }

  @override
  void learned(BrushDesc desc) {
    final brush = desc.build();
    _from[desc.id] = desc;
    _built[desc.id] = brush;
    Brushes.setUnlisted({...Brushes.unlisted, desc.id});
    Brushes.register(brush);
  }
}
