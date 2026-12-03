import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../pdf/pdf_links.dart';
import 'pdf_links_controller.dart';

/// The links of one imported PDF page, over its text: a mouse over one shows its box (and the pointer becomes a hand), and a short tap
/// follows it. It takes no touch away from what is under it (a drag still selects text, a long press still selects a word): it only
/// watches. The editor puts it in the page only in the mode for selecting, never where the pen writes.
class PdfLinkLayer extends StatefulWidget {
  final PdfLinksController controller;
  final int pageIndex;
  final double width;
  final double height;

  /// Whether a tap may follow a link now (not while a pen is down: the hand resting beside it is no tap).
  final bool Function() canFollow;

  const PdfLinkLayer({super.key, required this.controller, required this.pageIndex, required this.width, required this.height, required this.canFollow});

  @override
  State<PdfLinkLayer> createState() => _PdfLinkLayerState();
}

class _PdfLinkLayerState extends State<PdfLinkLayer> {
  PdfLinkSpot? _hover;
  Offset _downAt = Offset.zero;
  DateTime _downTime = DateTime.fromMillisecondsSinceEpoch(0);
  double _travel = 0;
  bool _primary = false;

  /// A tap is quick and does not move (a longer press selects a word; a drag selects).
  static const _tapTime = Duration(milliseconds: 350);
  static const _tapSlop = 8.0;

  PdfLinkSpot? _at(PdfPageLinks links, Offset local) {
    final scale = links.pageWidth > 0 ? widget.width / links.pageWidth : 1.0;
    return links.at(local / scale);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PdfPageLinks?>(
      valueListenable: widget.controller.of(widget.pageIndex),
      builder: (context, links, _) {
        if (links == null) {
          widget.controller.of(widget.pageIndex); // (let go of while it was shown: read again)
          return const SizedBox.shrink();
        }
        if (links.isEmpty) return const SizedBox.shrink();
        final scale = links.pageWidth > 0 ? widget.width / links.pageWidth : 1.0;
        return Positioned.fill(
          child: MouseRegion(
            opaque: false,
            cursor: _hover != null ? SystemMouseCursors.click : MouseCursor.defer,
            onHover: (e) {
              final over = _at(links, e.localPosition);
              if (!identical(over, _hover)) setState(() => _hover = over);
            },
            onExit: (_) {
              if (_hover != null) setState(() => _hover = null);
            },
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (e) {
                _downAt = e.localPosition;
                _downTime = DateTime.now();
                _travel = 0;
                _primary = e.kind != PointerDeviceKind.mouse || e.buttons == kPrimaryMouseButton;
              },
              onPointerMove: (e) {
                final d = (e.localPosition - _downAt).distance;
                if (d > _travel) _travel = d;
              },
              onPointerUp: (e) {
                if (!_primary || _travel >= _tapSlop || DateTime.now().difference(_downTime) > _tapTime || !widget.canFollow()) return;
                final link = _at(links, e.localPosition);
                if (link != null) widget.controller.follow(widget.pageIndex, link);
              },
              child: IgnorePointer(
                child: _hover == null
                    ? const SizedBox.expand()
                    : CustomPaint(
                        key: const ValueKey('pdf-link-hover'),
                        painter: _LinkBoxPainter(_hover!, scale, Theme.of(context).colorScheme.primary),
                        size: Size.infinite,
                      ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _LinkBoxPainter extends CustomPainter {
  final PdfLinkSpot link;
  final double scale;
  final Color color;

  _LinkBoxPainter(this.link, this.scale, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = color.withValues(alpha: 0.12);
    final line = Paint()
      ..color = color.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final r in link.rects) {
      final box = RRect.fromRectAndRadius(Rect.fromLTRB(r.left * scale, r.top * scale, r.right * scale, r.bottom * scale).inflate(1), const Radius.circular(2));
      canvas.drawRRect(box, fill);
      canvas.drawRRect(box, line);
    }
  }

  @override
  bool shouldRepaint(_LinkBoxPainter old) => old.link != link || old.scale != scale || old.color != color;
}
