import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import '../editor/rich_text_controller.dart';
import '../extensions/extension_host.dart';
import '../markdown/markdown_formatting.dart' show decideChanges;
import '../models/canvas_models.dart';
import '../models/image_item.dart';
import '../models/page_background.dart';
import '../models/page_format.dart';

/// The writes of the extension API that are the same on the note an editor has open and on one that is not ([StoredNoteApi]): they work
/// on the collections of the note. Writing them to the database, or the step that takes them back, is the caller's.

/// The least width a picture is given, as when it is pulled smaller by hand.
const double leastImageWidth = 40;

/// The text box with [id] among [boxes] that [shown] lets through.
TextBoxWidgetModel boxById(Map<int, List<TextBoxWidgetModel>> boxes, String id, {bool Function(TextBoxWidgetModel box)? shown}) {
  for (final list in boxes.values) {
    for (final b in list) {
      if (b.id == id && (shown?.call(b) ?? true)) return b;
    }
  }
  throw ExtensionError('There is no text box with the id "$id". textBoxes.list has the ids.');
}

/// Moves [box] (to the page with index [to]) and sets its width; what is not given stays.
void placeBox(Map<int, List<TextBoxWidgetModel>> boxes, TextBoxWidgetModel box, {int? to, double? x, double? y, double? width}) {
  if (width != null) box.size = Size(width, box.size.height);
  box.position = Offset(math.max(0, x ?? box.position.dx), math.max(0, y ?? box.position.dy));
  if (to != null) {
    removeBox(boxes, box);
    boxes.putIfAbsent(to, () => []).add(box);
  }
}

void removeBox(Map<int, List<TextBoxWidgetModel>> boxes, TextBoxWidgetModel box) {
  for (final list in boxes.values) {
    list.remove(box);
  }
}

({int page, ImageItem image}) imageById(Map<int, List<ImageItem>> images, String id) {
  for (final entry in images.entries) {
    for (final m in entry.value) {
      if (m.id == id) return (page: entry.key, image: m);
    }
  }
  throw ExtensionError('There is no picture with the id "$id". images.list has the ids.');
}

/// Moves a picture (to the page with index [to]) and sets its width, its height following; what is not given stays.
void placeImage(Map<int, List<ImageItem>> images, ({int page, ImageItem image}) found, {int? to, double? x, double? y, double? width}) {
  final m = found.image;
  if (width != null) {
    final w = math.max(leastImageWidth, width);
    m.size = Size(w, w / m.aspect);
  }
  m.position = Offset(math.max(0, x ?? m.position.dx), math.max(0, y ?? m.position.dy));
  if (to != null && to != found.page) {
    images[found.page]?.remove(m);
    images.putIfAbsent(to, () => []).add(m);
  }
}

/// Keeps or takes back the tracked changes in [texts]; how many there were.
int settleChanges(Iterable<RichInlineTextController> texts, {required bool accept}) {
  var settled = 0;
  for (final text in texts) {
    final edits = decideChanges(text.text, accept: accept);
    if (edits.isEmpty) continue;
    text.replaceRanges(edits);
    settled += edits.length;
  }
  if (settled == 0) throw ExtensionError('The note has no tracked changes ({++put in++} or {--taken out--}).');
  return settled;
}

/// What `setupPage` asks for: null (or no entry in [margins]) is left as it is.
class PageSetup {
  final PageFormat? format;
  final bool? landscape;
  final PageBackground? background;

  /// By side (left, right, top, bottom), in the units of the page.
  final Map<String, double> margins;

  PageSetup._(this.format, this.landscape, this.background, this.margins);

  factory PageSetup.parse(Map<String, Object?> options) {
    PageFormat? format;
    bool? landscape;
    PageBackground? background;
    final paper = options['paper'];
    if (paper != null) {
      format = PageFormat.papers.where((f) => f.name == '$paper'.toLowerCase().trim()).firstOrNull ??
          (throw ExtensionError('"paper" has to be one of: ${PageFormat.papers.map((f) => f.name).join(', ')}.'));
    }
    final orientation = options['orientation'];
    if (orientation != null) {
      if (orientation != 'portrait' && orientation != 'landscape') throw ExtensionError('"orientation" has to be portrait or landscape.');
      landscape = orientation == 'landscape';
    }
    final back = options['background'];
    if (back != null) {
      background = PageBackground.values.where((b) => b.name == '$back'.toLowerCase().trim()).firstOrNull ??
          (throw ExtensionError('"background" has to be one of: ${PageBackground.values.map((b) => b.name).join(', ')}.'));
    }
    final margins = options['margins'];
    final units = <String, double>{};
    if (margins != null) {
      if (margins is! Map) throw ExtensionError('"margins" has to be {left, right, top, bottom} in millimetres.');
      for (final entry in margins.entries) {
        final side = entry.key, mm = entry.value;
        if (!const ['left', 'right', 'top', 'bottom'].contains(side) || mm is! num || !mm.isFinite || mm < 0 || mm > 80) {
          throw ExtensionError('"margins" has to be {left, right, top, bottom}, each a number of millimetres from 0 to 80.');
        }
        units[side as String] = mm * PageFormat.a4Units / 210;
      }
    }
    if (format == null && landscape == null && background == null && units.isEmpty) throw ExtensionError('Say at least one of "paper", "orientation", "background" and "margins".');
    return PageSetup._(format, landscape, background, units);
  }

  /// What was set, for the answer.
  String get said => [
        if (format != null) 'paper ${format!.label}',
        if (landscape != null) landscape! ? 'landscape' : 'portrait',
        if (background != null) '${background!.label} paper',
        if (margins.isNotEmpty) 'margins',
      ].join(', ');
}
