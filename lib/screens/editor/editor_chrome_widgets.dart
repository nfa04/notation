import 'dart:typed_data';

import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart' show Clipboard, MissingPluginException;
import 'package:material_symbols_icons/symbols.dart';
import 'package:pasteboard/pasteboard.dart';

import '../../l10n/language.dart';
import '../../models/shapes.dart';
import '../../util/user_message.dart';

/// What the clipboard holds that a note can take: a picture, files (pictures
/// copied in a file manager) or text.
typedef ClipboardContent = ({Uint8List? image, List<String> files, String? text});

/// Material Symbols icons for shape tools that have a direct glyph.
const Map<ShapeTool, IconData> shapeToolIcons = {
  ShapeTool.freehand: Symbols.draw,
  ShapeTool.line: Symbols.horizontal_rule,
  ShapeTool.arrow: Symbols.arrow_right_alt,
  ShapeTool.connector: Symbols.account_tree,
  ShapeTool.rectangle: Symbols.crop_square,
  ShapeTool.ellipse: Symbols.circle,
  ShapeTool.triangle: Symbols.change_history,
  ShapeTool.diamond: Symbols.diamond,
  ShapeTool.bezier: Symbols.polyline,
};

/// The icon of a shape: a Material one where there is one, else the outline of the shape itself.
Widget shapeIcon(ShapeTool tool, {Color? color}) {
  final icon = shapeToolIcons[tool];
  if (icon != null) return Icon(icon, size: 20, color: color);
  return ShapeIcon(tool: tool, color: color);
}

/// Renders a shape icon using the theme's `onSurfaceVariant` when [color] is omitted.
class ShapeIcon extends StatelessWidget {
  final ShapeTool tool;
  final Color? color;

  const ShapeIcon({super.key, required this.tool, this.color});

  @override
  Widget build(BuildContext context) {
    final icon = shapeToolIcons[tool];
    if (icon != null) return Icon(icon, size: 20, color: color);
    final effectiveColor = color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return SizedBox(
      width: 20,
      height: 20,
      child: CustomPaint(painter: ShapeOutlinePainter(tool, effectiveColor)),
    );
  }
}

/// Draws the stroked outline of a [ShapeTool] within its widget bounds.
class ShapeOutlinePainter extends CustomPainter {
  final ShapeTool tool;
  final Color color;

  const ShapeOutlinePainter(this.tool, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final points = shapePoints(tool, const Offset(2.5, 3), Offset(size.width - 2.5, size.height - 3), step: 2);
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final p in points.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.7
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant ShapeOutlinePainter old) => old.tool != tool || old.color != color;
}

/// Reads the system clipboard. [onProblem] is told when the clipboard cannot be
/// read at all (rather than just holding nothing we can use).
Future<ClipboardContent> readSystemClipboard({void Function(String problem)? onProblem}) async {
  Uint8List? image;
  var files = <String>[];
  String? text;
  void failed(String what, Object e) {
    debugPrint('reading $what from the clipboard failed: $e');
    onProblem?.call(e is MissingPluginException
        ? tr('The clipboard plugin is not part of this running copy of the app yet: stop it and start it again (a full rebuild).')
        : tr('The clipboard could not be read: {error}', {'error': userMessage(e)}));
  }

  try {
    image = await Pasteboard.image;
  } catch (e) {
    failed('a picture', e);
  }
  if (image == null) {
    try {
      files = await Pasteboard.files();
    } catch (e) {
      failed('files', e);
    }
  }
  try {
    text = await Pasteboard.text ?? (await Clipboard.getData(Clipboard.kTextPlain))?.text;
  } catch (e) {
    debugPrint('reading text from the clipboard failed: $e');
  }
  return (image: image, files: files, text: text);
}

/// Something being moved with the pointer: a text box, a picture or the selected drawings.
class ElementDrag {
  final int pointer;
  final Object element;

  /// Where the pointer took hold, from the top left of the thing, in page units.
  final Offset grab;

  ElementDrag(this.pointer, this.element, this.grab);
}

/// An app bar in a theme of its own (null: as it is), which stays an app bar for the Scaffold: it asks for the height of what it holds.
class FingerBar extends StatelessWidget implements PreferredSizeWidget {
  final ThemeData? theme;
  final PreferredSizeWidget child;

  const FingerBar({super.key, required this.theme, required this.child});

  @override
  Size get preferredSize => child.preferredSize;

  @override
  Widget build(BuildContext context) => theme == null ? child : Theme(data: theme!, child: child);
}

/// Runs [onDispose] when removed from the widget tree (for disposing dialog-scoped notifiers).
class DisposeOnUnmount extends StatefulWidget {
  final VoidCallback onDispose;
  final Widget child;

  const DisposeOnUnmount({super.key, required this.onDispose, required this.child});

  @override
  State<DisposeOnUnmount> createState() => _DisposeOnUnmountState();
}

class _DisposeOnUnmountState extends State<DisposeOnUnmount> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
