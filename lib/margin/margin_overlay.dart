import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/language.dart' show tr;
import 'margin_marks.dart';

/// The orange of "unsure" and "weak".
const marginWarn = Color(0xFFC45A00);

/// Where the pages are on the screen now (what the margin is placed by).
class MarginSnapshot {
  /// The size of the area the margin is drawn in.
  final Size area;

  /// Screen pixels per unit of a page.
  final double scale;

  /// The rectangle of a page in that area; null for a page that is not on screen.
  final Rect? Function(int page) pageRect;

  /// The pages that are on the screen.
  final Iterable<int> pages;

  /// Nothing is drawn to the right of this (the page scrollbar is there).
  final double rightLimit;

  /// Where a block of the written document is on the screen (null: it cannot be told), and the page the document is on.
  final Rect? Function(DocBlock block)? blockRect;
  final int docPage;

  const MarginSnapshot({required this.area, required this.scale, required this.pageRect, required this.pages, required this.rightLimit, this.blockRect, this.docPage = 0});
}

const double _markSize = 28;
const double _markGap = 6;
const double _railWidth = 22;
const double _popoverWidth = 310;

/// The size of what a finger taps (the rail of a phone).
const double _touch = 48;

/// The margin: one row of marks beside each block of handwriting (and page marks near the top of a page), in the empty space just
/// outside the right edge of the page. Where there is no room (a phone, a page zoomed in) it is a thin rail inside the edge of the page
/// whose rows open a sheet. A tap on a mark opens its popover. The lens draws the readings under the ink.
///
/// It listens to [view] (the scrolling and the zoom) and to [model], and builds only itself: the editor is not built for it.
class MarginOverlay extends StatefulWidget {
  final MarginModel model;

  /// Changes whenever the pages move on the screen.
  final Listenable view;
  final MarginSnapshot Function() snapshot;

  /// Called when the person taps the lens button.
  final VoidCallback onLens;

  const MarginOverlay({super.key, required this.model, required this.view, required this.snapshot, required this.onLens});

  @override
  State<MarginOverlay> createState() => _MarginOverlayState();
}

class _MarginOverlayState extends State<MarginOverlay> {
  final Object _group = Object();
  String? _open;

  void _close() {
    if (_open != null) setState(() => _open = null);
  }

  void _wanted() {
    final id = widget.model.wanted.value;
    if (id == null) return;
    widget.model.wanted.value = null;
    setState(() => _open = id);
  }

  @override
  void initState() {
    super.initState();
    widget.model.wanted.addListener(_wanted);
  }

  @override
  void didUpdateWidget(MarginOverlay old) {
    super.didUpdateWidget(old);
    if (old.model == widget.model) return;
    old.model.wanted.removeListener(_wanted);
    widget.model.wanted.addListener(_wanted);
  }

  @override
  void dispose() {
    widget.model.wanted.removeListener(_wanted);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.model, widget.view]),
      builder: (context, _) {
        final model = widget.model;
        if (model.prefs.hidden) return const SizedBox.shrink();
        final snap = widget.snapshot();
        final marks = model.marks, lens = model.lens, bands = model.bands;
        if (marks.isEmpty && lens.isEmpty && bands.isEmpty && !model.canLens) return const SizedBox.shrink();
        // the first page that is on the screen decides where the column is
        Rect? first;
        for (final page in snap.pages) {
          final r = snap.pageRect(page);
          if (r != null && (first == null || r.top < first.top)) {
            first = r;
          }
        }
        final children = <Widget>[..._bands(context, snap, bands)];
        if (model.prefs.lens) children.addAll(_lens(context, snap, lens));
        if (first != null) {
          final room = snap.rightLimit - (first.right + 10);
          final column = room >= _markSize;
          final rows = layoutMarginRows(marks,
              pageRect: snap.pageRect, scale: snap.scale, top: 0, bottom: snap.area.height, minPageY: column ? 52 : (model.canLens ? 80 : _touch / 2), gap: column ? 32 : _touch, blockRect: snap.blockRect, docPage: snap.docPage);
          if (column) {
            children.addAll(_column(context, snap, first, room, rows));
          } else {
            children.addAll(_rail(context, snap, first, rows));
          }
        }
        // (the margin is a place of its own for the Tab key: after the work surface, before the toolbar again)
        return FocusTraversalGroup(child: ClipRect(child: Stack(key: const ValueKey('margin'), clipBehavior: Clip.hardEdge, children: children)));
      },
    );
  }

  // ---- the bands at the left edge of the pages (outside it where there is room)

  List<Widget> _bands(BuildContext context, MarginSnapshot snap, List<PageBand> bands) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final out = <Widget>[];
    for (final b in bands) {
      final r = snap.pageRect(b.page);
      if (r == null) continue;
      out.add(Positioned(
        left: r.left >= 8 ? r.left - 8 : r.left,
        top: r.top,
        width: 6,
        height: r.height,
        child: IgnorePointer(
          child: Semantics(
            key: ValueKey('margin-band-${b.page}'),
            container: true,
            label: b.label,
            child: CustomPaint(painter: RecallBandPainter(b.level, b.level == 0 ? marginWarn : muted.withValues(alpha: b.level == 1 ? 0.6 : 0.4))),
          ),
        ),
      ));
    }
    return out;
  }

  // ---- the lens

  List<Widget> _lens(BuildContext context, MarginSnapshot snap, List<LensItem> items) {
    final theme = Theme.of(context);
    final base = theme.textTheme.bodySmall!.copyWith(fontSize: 13, color: theme.colorScheme.onSurfaceVariant, height: 1.2);
    final out = <Widget>[];
    for (final l in items) {
      final r = snap.pageRect(l.page);
      if (r == null || l.text.trim().isEmpty) continue;
      final left = r.left + l.bounds.left * snap.scale;
      final top = r.top + l.bounds.bottom * snap.scale + 2;
      if (top < -40 || top > snap.area.height) continue;
      final width = math.max(math.min(r.right - left, l.bounds.width * snap.scale + 80), 80.0);
      out.add(Positioned(
        left: left,
        top: top,
        width: width,
        child: IgnorePointer(
          child: Text.rich(
            _lensSpans(l, base, theme.colorScheme.onSurface),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            softWrap: true,
          ),
        ),
      ));
    }
    return out;
  }

  static final _word = RegExp(r"[\p{L}\p{N}][\p{L}\p{N}'’-]*", unicode: true);

  TextSpan _lensSpans(LensItem l, TextStyle base, Color strong) {
    if (l.unsure.isEmpty) return TextSpan(text: l.text, style: base);
    final spans = <InlineSpan>[];
    var at = 0;
    for (final m in _word.allMatches(l.text)) {
      if (!l.unsure.contains(m.group(0))) continue;
      if (m.start > at) spans.add(TextSpan(text: l.text.substring(at, m.start)));
      spans.add(TextSpan(text: m.group(0), style: TextStyle(color: strong, decoration: TextDecoration.underline, decorationStyle: TextDecorationStyle.dotted, decorationColor: marginWarn, decorationThickness: 2)));
      at = m.end;
    }
    if (at < l.text.length) spans.add(TextSpan(text: l.text.substring(at)));
    return TextSpan(style: base, children: spans);
  }

  // ---- the column beside the page

  List<Widget> _column(BuildContext context, MarginSnapshot snap, Rect first, double room, List<MarginRow> rows) {
    final scheme = Theme.of(context).colorScheme;
    final x = first.right + 10;
    final out = <Widget>[];
    // the lens button at the top of the column
    final lensOn = widget.model.prefs.lens;
    final wide = room >= 68;
    // ignore: curly_braces_in_flow_control_structures
    if (widget.model.canLens) out.add(Positioned(
      left: x,
      top: 8,
      child: Semantics(
        button: true,
        label: tr(lensOn ? 'Reading lens: on' : 'Reading lens: off'),
        child: _Box(
          key: const ValueKey('margin-lens'),
          width: wide ? 68 : _markSize,
          border: lensOn ? scheme.primary : scheme.outlineVariant,
          onTap: widget.onLens,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Symbols.visibility, size: 14, weight: 300, color: lensOn ? scheme.primary : scheme.onSurface),
            if (wide) ...[
              const SizedBox(width: 4),
              Text(tr('Lens'), style: Theme.of(context).textTheme.labelSmall!.copyWith(color: lensOn ? scheme.primary : scheme.onSurface)),
            ],
          ]),
        ),
      ),
    ));
    MarginMark? openMark;
    Offset? openAt;
    for (final row in rows) {
      final page = snap.pageRect(row.page)!;
      final rx = page.right + 10;
      final shown = _fitting(row.marks, room);
      var left = rx;
      for (final m in shown) {
        final top = row.y - _markSize / 2;
        if (m.id == _open) {
          openMark = m;
          openAt = Offset(left, top);
        }
        out.add(Positioned(left: left, top: top, child: TapRegion(groupId: _group, child: _markBox(context, m))));
        left += _widthOf(m) + _markGap;
      }
      if (shown.length < row.marks.length) {
        final rest = row.marks.length - shown.length;
        out.add(Positioned(
          left: left,
          top: row.y - _markSize / 2,
          child: Semantics(
            button: true,
            label: tr('More marks'),
            child: _Box(key: ValueKey('margin-more-${row.page}-${row.block}'), width: _markSize, border: scheme.outlineVariant, onTap: () => unawaited(_sheet(context, row)), child: Text('+$rest', style: Theme.of(context).textTheme.labelSmall)),
          ),
        ));
      }
    }
    if (openMark != null && openAt != null) out.addAll(_popover(context, snap, openMark, openAt));
    return out;
  }

  static double _widthOf(MarginMark m) => _markSize + (m.count > 1 && m.icon != null ? 12 : 0);

  /// Those of [marks] that fit in [room]: all of them, or as many as leave a place for "+n".
  static List<MarginMark> _fitting(List<MarginMark> marks, double room) {
    double width(Iterable<MarginMark> some) => some.fold(-_markGap, (sum, m) => sum + _widthOf(m) + _markGap);
    if (width(marks) <= room || marks.length == 1) return marks;
    var n = marks.length - 1;
    while (n > 0 && width(marks.take(n)) + _markGap + _markSize > room) {
      n--;
    }
    return marks.take(n).toList();
  }

  Widget _markBox(BuildContext context, MarginMark m) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (m.tone) { MarkTone.quiet => scheme.onSurface, MarkTone.active => scheme.primary, MarkTone.warn => marginWarn };
    final border = switch (m.tone) { MarkTone.quiet => scheme.outlineVariant, MarkTone.active => scheme.primary, MarkTone.warn => marginWarn };
    final label = Theme.of(context).textTheme.labelSmall!.copyWith(color: color);
    return Semantics(
      button: true,
      label: m.label,
      child: Tooltip(
        message: m.label,
        child: _Box(
          key: ValueKey('margin-mark-${m.id}'),
          width: _widthOf(m),
          border: border,
          dot: m.dot,
          onTap: m.onTap ??
              (() => setState(() => _open = _open == m.id ? null : m.id)),
          child: m.custom ??
              Row(mainAxisSize: MainAxisSize.min, children: [
                if (m.icon != null) Icon(m.icon, size: 14, weight: 300, color: color),
                if (m.glyph != null) Text(m.glyph!, style: label),
                if (m.count > 1) Padding(padding: const EdgeInsets.only(left: 2), child: Text('${m.count}', style: label)),
              ]),
        ),
      ),
    );
  }

  List<Widget> _popover(BuildContext context, MarginSnapshot snap, MarginMark m, Offset mark) {
    final scheme = Theme.of(context).colorScheme;
    final width = math.min(_popoverWidth, snap.area.width - 16).toDouble();
    final centre = mark.dx + _markSize / 2;
    final left = (centre + 7 - width).clamp(8.0, math.max(8.0, snap.area.width - width - 8)).toDouble();
    final above = mark.dy > snap.area.height * 0.6;
    final card = TapRegion(
      groupId: _group,
      onTapOutside: (_) => _close(),
      child: Material(
        key: ValueKey('margin-popover-${m.id}'),
        color: scheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: scheme.outlineVariant)),
        // (a page cited by many cards has a long list: it scrolls in the room there is)
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: math.max(120, above ? mark.dy - 40 : snap.area.height - mark.dy - _markSize - 40)),
          child: SingleChildScrollView(
            key: const ValueKey('margin-popover-scroll'),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: m.body!(context, _close),
          ),
        ),
      ),
    );
    return [
      Positioned(left: centre, top: above ? mark.dy - 32 : mark.dy + _markSize, width: 1, height: 32, child: ColoredBox(color: scheme.primary)),
      if (above)
        Positioned(left: left, bottom: snap.area.height - (mark.dy - 32), width: width, child: card)
      else
        Positioned(left: left, top: mark.dy + _markSize + 32, width: width, child: card),
    ];
  }

  // ---- the rail inside the page (a phone, or no room beside the page)

  List<Widget> _rail(BuildContext context, MarginSnapshot snap, Rect first, List<MarginRow> rows) {
    final scheme = Theme.of(context).colorScheme;
    final out = <Widget>[];
    // the lens button at the top of the rail, inside the edge of the page like the rail
    if (widget.model.canLens) {
      final lensOn = widget.model.prefs.lens;
      out.add(Positioned(
        left: math.min(first.right, snap.rightLimit) - _touch - 4,
        top: 8,
        width: _touch,
        height: _touch,
        child: Semantics(
          button: true,
          label: tr(lensOn ? 'Reading lens: on' : 'Reading lens: off'),
          child: InkWell(
            key: const ValueKey('margin-lens'),
            customBorder: const CircleBorder(),
            onTap: widget.onLens,
            child: Center(
              child: DecoratedBox(
                decoration: BoxDecoration(color: scheme.surface, shape: BoxShape.circle, border: Border.all(color: lensOn ? scheme.primary : scheme.outlineVariant)),
                child: SizedBox(width: _markSize, height: _markSize, child: Icon(Symbols.visibility, size: 16, weight: 300, color: lensOn ? scheme.primary : scheme.onSurface)),
              ),
            ),
          ),
        ),
      ));
    }
    final byPage = <int, List<MarginRow>>{};
    for (final r in rows) {
      byPage.putIfAbsent(r.page, () => []).add(r);
    }
    for (final e in byPage.entries) {
      final page = snap.pageRect(e.key)!;
      final x = math.min(page.right - _railWidth - 4, snap.rightLimit - _railWidth - 4);
      final top = e.value.first.y - 14, bottom = e.value.last.y + 14;
      out.add(Positioned(
        left: x,
        top: top,
        width: _railWidth,
        height: bottom - top,
        child: DecoratedBox(
          key: ValueKey('margin-rail-${e.key}'),
          decoration: BoxDecoration(color: scheme.surfaceContainer, borderRadius: BorderRadius.circular(_railWidth / 2), border: Border.all(color: scheme.outlineVariant)),
        ),
      ));
      for (final row in e.value) {
        final worst = row.marks.fold<MarkTone>(MarkTone.quiet, (t, m) => m.tone.index > t.index ? m.tone : t);
        final color = switch (worst) { MarkTone.quiet => scheme.onSurface, MarkTone.active => scheme.primary, MarkTone.warn => marginWarn };
        final one = row.marks.length == 1 ? row.marks.first : null;
        out.add(Positioned(
          left: x - (_touch - _railWidth) / 2,
          top: row.y - _touch / 2,
          width: _touch,
          height: _touch,
          child: Semantics(
            button: true,
            label: row.marks.map((m) => m.label).join(', '),
            child: InkWell(
              key: ValueKey('margin-rail-row-${row.page}-${row.block}'),
              customBorder: const CircleBorder(),
              onTap: one?.onTap ?? (() => unawaited(_sheet(context, row))),
              child: Center(
                child: row.marks.length > 1
                    ? Text('${row.marks.length}', style: Theme.of(context).textTheme.labelSmall!.copyWith(color: color))
                    : one!.custom != null
                        ? one.custom!
                        : one.icon != null && worst == MarkTone.quiet
                        ? Icon(one.icon, size: 12, weight: 300, color: color)
                        : DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle, color: color), child: const SizedBox(width: 10, height: 10)),
              ),
            ),
          ),
        ));
      }
    }
    return out;
  }

  /// The sheet of a row (a phone): its marks, 44 dp each; a tap on one shows what its popover would.
  Future<void> _sheet(BuildContext context, MarginRow row) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => _MarginSheet(marks: row.marks),
    );
  }
}


/// The band of a page: told apart by its width and its dashes as well as by its colour (weak: wide, short dashes; fair: long dashes;
/// strong: a thin unbroken line).
class RecallBandPainter extends CustomPainter {
  final int level;
  final Color color;

  const RecallBandPainter(this.level, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final width = switch (level) { 0 => 5.0, 1 => 3.0, _ => 2.0 };
    final (on, off) = switch (level) { 0 => (5.0, 4.0), 1 => (16.0, 6.0), _ => (size.height, 0.0) };
    final paint = Paint()..color = color;
    final x = (size.width - width) / 2;
    for (var y = 0.0; y < size.height; y += on + off) {
      canvas.drawRect(Rect.fromLTWH(x, y, width, math.min(on, size.height - y)), paint);
    }
  }

  @override
  bool shouldRepaint(RecallBandPainter old) => old.level != level || old.color != color;
}

/// A square mark: a hairline box with the content in the middle, and optionally the small orange dot.
class _Box extends StatelessWidget {
  final double width;
  final Color border;
  final bool dot;
  final VoidCallback onTap;
  final Widget child;

  const _Box({super.key, required this.width, required this.border, required this.onTap, required this.child, this.dot = false});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: width,
      height: _markSize,
      child: Stack(clipBehavior: Clip.none, children: [
        Positioned.fill(
          child: Material(
            color: scheme.surface,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6), side: BorderSide(color: border)),
            child: InkWell(customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)), onTap: onTap, child: Center(child: child)),
          ),
        ),
        if (dot)
          Positioned(
            right: -3,
            top: -3,
            child: IgnorePointer(
              child: DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle, color: marginWarn, border: Border.all(color: scheme.surface, width: 1.5)), child: const SizedBox(width: 8, height: 8)),
            ),
          ),
      ]),
    );
  }
}

/// The bottom sheet of a row: the marks as 44 dp lines; a tap opens that mark's content in the same sheet.
class _MarginSheet extends StatefulWidget {
  final List<MarginMark> marks;
  const _MarginSheet({required this.marks});

  @override
  State<_MarginSheet> createState() => _MarginSheetState();
}

class _MarginSheetState extends State<_MarginSheet> {
  MarginMark? _shown;

  @override
  void initState() {
    super.initState();
    if (widget.marks.length == 1 && widget.marks.first.onTap == null) _shown = widget.marks.first;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final shown = _shown;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        child: SingleChildScrollView(
          key: const ValueKey('margin-sheet'),
          padding: const EdgeInsets.only(bottom: 8),
          child: shown != null
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    if (widget.marks.length > 1)
                      TextButton.icon(onPressed: () => setState(() => _shown = null), icon: const Icon(Symbols.arrow_back, size: 18), label: Text(tr('Back'))),
                    shown.body!(context, () => Navigator.maybePop(context)),
                  ]),
                )
              : Column(mainAxisSize: MainAxisSize.min, children: [
                  for (final m in widget.marks)
                    InkWell(
                      key: ValueKey('margin-sheet-${m.id}'),
                      onTap: m.onTap == null
                          ? () => setState(() => _shown = m)
                          : () {
                              Navigator.pop(context);
                              m.onTap!();
                            },
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                          child: Row(children: [
                            SizedBox(
                              width: 28,
                              child: m.icon != null
                                  ? Icon(m.icon, size: 20, weight: 300, color: m.tone == MarkTone.warn ? marginWarn : scheme.onSurface)
                                  : Center(child: m.custom ?? Text(m.glyph ?? '', style: theme.textTheme.labelMedium)),
                            ),
                            const SizedBox(width: 16),
                            Expanded(child: Text(m.label, style: theme.textTheme.bodyLarge)),
                            Icon(Symbols.chevron_right, size: 20, weight: 300, color: scheme.onSurfaceVariant),
                          ]),
                        ),
                      ),
                    ),
                ]),
        ),
      ),
    );
  }
}
