/// The slides of a study session one at a time: a large one with its neighbours a swipe, a key or an arrow away, a strip of
/// thumbnails below and a grid of all of them ([SlideGrid]).
library;

import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';
import 'note_pages.dart';

/// One slide of a deck: a page of a note, or something else (the text of a part of a written document, why a note cannot be shown).
class Slide {
  /// Tells it apart from the others, and is the same when the deck is made again: the place is kept by it.
  final String id;

  /// The page [page] of [pages]; without them it is [other].
  final NotePages? pages;
  final int page;

  /// What is shown instead of a page. It scrolls when it is longer than there is room.
  final WidgetBuilder? other;

  const Slide.page(this.id, NotePages this.pages, this.page) : other = null;
  const Slide.other(this.id, WidgetBuilder this.other)
      : pages = null,
        page = 0;
}

/// The deck [slides], one slide large. Forward from the last one calls [onPastEnd].
class SlidePager extends StatefulWidget {
  final List<Slide> slides;

  /// The id of the slide to start with (the first when there is none such).
  final String? initial;
  final ValueChanged<String>? onPlace;
  final VoidCallback? onPastEnd;

  /// What stands above the slide in view.
  final Widget Function(BuildContext context, int index)? header;

  const SlidePager({super.key, required this.slides, this.initial, this.onPlace, this.onPastEnd, this.header});

  @override
  State<SlidePager> createState() => _SlidePagerState();
}

class _SlidePagerState extends State<SlidePager> {
  /// Below this height there is no strip: the slide needs the room.
  static const _stripFrom = 360.0;

  /// How far a swipe has to pull beyond the last slide to go on.
  static const _pull = 48.0;

  final _focus = FocusNode(debugLabel: 'slides');

  /// The slide in view, and the one that is being gone to (quick presses count on from it).
  late int _page = _indexOf(widget.initial);
  late int _target = _page;
  late final _pages = PageController(initialPage: _page);
  bool _moving = false, _zoomed = false, _grid = false;
  int _fingers = 0;
  double _pulled = 0;

  /// The scrolling of the slides that are not pages.
  final _scrolls = <String, ScrollController>{};

  int _indexOf(String? id) {
    final i = widget.slides.indexWhere((s) => s.id == id);
    return i < 0 ? 0 : i;
  }

  @override
  void initState() {
    super.initState();
    // (autofocus does nothing when something else has the focus of the screen already)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) _focus.requestFocus();
    });
  }

  @override
  void didUpdateWidget(SlidePager old) {
    super.didUpdateWidget(old);
    final was = _page < old.slides.length ? old.slides[_page].id : null;
    if (_page < widget.slides.length && widget.slides[_page].id == was) return;
    // the deck was made anew: stay at the same slide
    final at = widget.slides.indexWhere((s) => s.id == was);
    _page = _target = at >= 0 ? at : _page.clamp(0, widget.slides.length - 1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _pages.hasClients) _pages.jumpToPage(_page);
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    _pages.dispose();
    for (final c in _scrolls.values) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _animates => !MediaQuery.disableAnimationsOf(context);

  void _jump(int to) {
    setState(() => _grid = false);
    _moving = false;
    _target = to;
    _pages.jumpToPage(to);
    _focus.requestFocus();
  }

  /// One slide on or back. Beyond the last one only when [past] allows it (a key that is held down does not).
  void _step(int by, {bool past = true}) {
    final to = _target + by;
    if (to >= widget.slides.length) {
      if (past) widget.onPastEnd?.call();
      return;
    }
    if (to < 0) return;
    _target = to;
    if (!_animates) {
      _pages.jumpToPage(to);
      return;
    }
    _moving = true;
    _pages.animateToPage(to, duration: const Duration(milliseconds: 180), curve: Curves.easeOut).whenComplete(() {
      if (_target == to) _moving = false;
    });
  }

  /// Scrolls what is in view a screen further ([by] 1) or back (-1); false when it is at its end.
  bool _scrolled(int by) {
    final c = _scrolls[widget.slides[_target].id];
    if (c == null || !c.hasClients) return false;
    final p = c.position;
    if ((by > 0 ? p.extentAfter : p.extentBefore) < 1) return false;
    final to = (p.pixels + by * p.viewportDimension * 0.8).clamp(p.minScrollExtent, p.maxScrollExtent);
    if (_animates) {
      c.animateTo(to, duration: const Duration(milliseconds: 180), curve: Curves.easeOut);
    } else {
      c.jumpTo(to);
    }
    return true;
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) return KeyEventResult.ignored;
    if (_grid) {
      if (k != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
      setState(() => _grid = false);
      return KeyEventResult.handled;
    }
    final first = event is KeyDownEvent;
    // (space on a button that has the focus presses it)
    final space = k == LogicalKeyboardKey.space && node.hasPrimaryFocus;
    if (k == LogicalKeyboardKey.arrowRight) {
      _step(1, past: first);
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      _step(-1);
    } else if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.pageDown || space) {
      if (!_scrolled(1)) _step(1, past: first);
    } else if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.pageUp) {
      if (!_scrolled(-1)) _step(-1);
    } else if (k == LogicalKeyboardKey.home) {
      _jump(0);
    } else if (k == LogicalKeyboardKey.end) {
      _jump(widget.slides.length - 1);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _changed(int i) {
    setState(() {
      _page = i;
      _zoomed = false;
    });
    if (!_moving) _target = i;
    widget.onPlace?.call(widget.slides[i].id);
  }

  bool _scrolling(ScrollNotification n) {
    if (n.depth != 0) return false;
    if (n is ScrollStartNotification) {
      _pulled = 0;
      if (n.dragDetails != null) _moving = false;
    } else if (n is ScrollUpdateNotification) {
      if (n.dragDetails != null) _pulled = 0; // (pulled, then thought better of it)
    } else if (n is OverscrollNotification) {
      if (n.dragDetails != null) _pulled += n.overscroll;
    } else if (n is ScrollEndNotification) {
      if (!_moving) _target = _page;
      final on = _pulled > _pull && _page == widget.slides.length - 1;
      _pulled = 0;
      // (not while the scrolling is being told of: going on takes this away)
      if (on) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onPastEnd?.call();
        });
        WidgetsBinding.instance.ensureVisualUpdate(); // (nothing else may be drawing a frame)
      }
    }
    return false;
  }

  void _finger(int by) {
    final was = _fingers >= 2;
    _fingers = (_fingers + by).clamp(0, 10);
    if (was != (_fingers >= 2)) setState(() {});
  }

  Widget _slide(BuildContext context, int i) {
    final slide = widget.slides[i];
    final other = slide.other;
    if (other != null) {
      return SingleChildScrollView(
        controller: _scrolls[slide.id] ??= ScrollController(),
        padding: const EdgeInsets.symmetric(horizontal: Paper.gapL, vertical: Paper.gapS),
        child: other(context),
      );
    }
    return _Zoomable(
      key: ValueKey('slide-zoom-${slide.id}'),
      active: i == _page,
      onZoomed: (z) {
        if (z != _zoomed) setState(() => _zoomed = z);
      },
      // (zoomed in, the picture is drawn bigger)
      builder: (zoomed) => Padding(
        padding: const EdgeInsets.all(Paper.gapS),
        child: LayoutBuilder(builder: (context, box) {
          final pixels = box.biggest * (MediaQuery.devicePixelRatioOf(context) * (zoomed ? 2.5 : 1));
          return Center(child: FittedBox(fit: BoxFit.contain, child: slide.pages!.page(slide.page, pixels: pixels)));
        }),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.slides.length;
    // (two fingers zoom and do not turn the page, and a zoomed slide is moved about)
    final still = _zoomed || _fingers >= 2;
    return PopScope(
      canPop: !_grid,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _grid) setState(() => _grid = false);
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _key,
        child: LayoutBuilder(
          builder: (context, box) {
            // where it is low (a phone on its side) the slide gets the height: one row for all there is around it
            final low = box.maxHeight < 320 && box.maxWidth >= 480;
            final counter = Padding(
              padding: const EdgeInsets.symmetric(horizontal: Paper.gapS),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text.verbatim('${_page + 1} / $count', key: const ValueKey('slide-counter'), style: Theme.of(context).textTheme.labelLarge?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
              ),
            );
            final controls = <Widget>[
              IconButton(key: const ValueKey('slide-prev'), tooltip: tr('Previous slide'), icon: const Icon(Symbols.chevron_left), onPressed: _page == 0 ? null : () => _step(-1)),
              low ? counter : Flexible(child: counter),
              IconButton(key: const ValueKey('slide-grid'), tooltip: tr('All slides'), icon: const Icon(Symbols.grid_view), onPressed: () => setState(() => _grid = true)),
              IconButton(key: const ValueKey('slide-next'), tooltip: tr('Next slide'), icon: const Icon(Symbols.chevron_right), onPressed: () => _step(1)),
            ];
            return Stack(children: [
            Column(children: [
              if (low)
                Row(children: [Expanded(child: widget.header?.call(context, _page) ?? const SizedBox.shrink()), ...controls])
              else if (widget.header != null)
                widget.header!(context, _page),
              Expanded(
                child: Listener(
                  onPointerDown: (_) {
                    _focus.requestFocus();
                    _finger(1);
                  },
                  onPointerUp: (_) => _finger(-1),
                  onPointerCancel: (_) => _finger(-1),
                  child: NotificationListener<ScrollNotification>(
                    onNotification: _scrolling,
                    child: PageView.builder(
                      key: const ValueKey('slide-pages'),
                      controller: _pages,
                      // the slides beside the one in view are drawn already when they are swiped to
                      allowImplicitScrolling: true,
                      physics: still ? const NeverScrollableScrollPhysics() : const PageScrollPhysics(parent: AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics())),
                      itemCount: count,
                      onPageChanged: _changed,
                      itemBuilder: _slide,
                    ),
                  ),
                ),
              ),
              if (box.maxHeight >= _stripFrom && count > 1) _SlideStrip(slides: widget.slides, current: _page, onTap: _jump),
              if (!low) Row(mainAxisAlignment: MainAxisAlignment.center, children: controls),
            ]),
            // (over the slide and not a page of its own: the deck stays as it is underneath)
            if (_grid)
              Positioned.fill(
                child: Material(
                  color: Theme.of(context).colorScheme.surface,
                  child: Column(children: [
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: IconButton(key: const ValueKey('slide-grid-close'), tooltip: tr('Close'), icon: const Icon(Symbols.close), onPressed: () => setState(() => _grid = false)),
                    ),
                    Expanded(child: SlideGrid(slides: widget.slides, current: _page, onTap: _jump)),
                  ]),
                ),
              ),
            ]);
          },
        ),
      ),
    );
  }
}

/// A slide that two fingers (or the wheel) zoom; it is back at its size when another is in view.
class _Zoomable extends StatefulWidget {
  final bool active;
  final ValueChanged<bool> onZoomed;
  final Widget Function(bool zoomed) builder;

  const _Zoomable({super.key, required this.active, required this.onZoomed, required this.builder});

  @override
  State<_Zoomable> createState() => _ZoomableState();
}

class _ZoomableState extends State<_Zoomable> {
  final _transform = TransformationController();
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_moved);
  }

  void _moved() {
    final zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed == _zoomed) return;
    setState(() => _zoomed = zoomed);
    widget.onZoomed(zoomed);
  }

  @override
  void didUpdateWidget(_Zoomable old) {
    super.didUpdateWidget(old);
    if (!widget.active && old.active) {
      // (the pager knows already: the page changed)
      _transform.removeListener(_moved);
      _transform.value = Matrix4.identity();
      _zoomed = false;
      _transform.addListener(_moved);
    }
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => InteractiveViewer(transformationController: _transform, maxScale: 5, panEnabled: _zoomed, child: widget.builder(_zoomed));
}

/// The thumbnails in a row, the one in view marked and scrolled to.
class _SlideStrip extends StatefulWidget {
  final List<Slide> slides;
  final int current;
  final ValueChanged<int> onTap;

  const _SlideStrip({required this.slides, required this.current, required this.onTap});

  @override
  State<_SlideStrip> createState() => _SlideStripState();
}

class _SlideStripState extends State<_SlideStrip> {
  static const _extent = 84.0, _height = 64.0;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _follow(jump: true);
  }

  @override
  void didUpdateWidget(_SlideStrip old) {
    super.didUpdateWidget(old);
    if (old.current != widget.current) _follow();
  }

  /// Brings the thumbnail of the slide in view to the middle.
  void _follow({bool jump = false}) => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final p = _scroll.position;
        final to = (widget.current * _extent - (p.viewportDimension - _extent) / 2).clamp(p.minScrollExtent, p.maxScrollExtent);
        if (jump || MediaQuery.disableAnimationsOf(context)) {
          _scroll.jumpTo(to);
        } else {
          _scroll.animateTo(to, duration: const Duration(milliseconds: 180), curve: Curves.easeOut);
        }
      });

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        height: _height,
        child: ListView.builder(
          key: const ValueKey('slide-strip'),
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          itemExtent: _extent,
          itemCount: widget.slides.length,
          itemBuilder: (context, i) => _Thumb(key: ValueKey('slide-thumb-$i'), slide: widget.slides[i], number: i + 1, selected: i == widget.current, onTap: () => widget.onTap(i)),
        ),
      );
}

/// All slides of a deck in a grid, the one at [current] marked; a tap on one calls [onTap].
class SlideGrid extends StatefulWidget {
  final List<Slide> slides;
  final int? current;
  final ValueChanged<int> onTap;

  /// What scrolls above the thumbnails.
  final Widget? header;

  const SlideGrid({super.key, required this.slides, required this.onTap, this.current, this.header});

  @override
  State<SlideGrid> createState() => _SlideGridState();
}

class _SlideGridState extends State<SlideGrid> {
  static const _cell = 180.0, _ratio = 4 / 3;
  ScrollController? _scroll;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) {
          final columns = (box.maxWidth / _cell).ceil().clamp(2, 8);
          final row = (box.maxWidth - 2 * Paper.gapS) / columns / _ratio;
          // (opens at the row of the slide in view)
          _scroll ??= ScrollController(initialScrollOffset: ((widget.current ?? 0) ~/ columns) * row);
          return CustomScrollView(
            key: const ValueKey('slide-grid-view'),
            controller: _scroll,
            slivers: [
              if (widget.header != null) SliverToBoxAdapter(child: widget.header),
              SliverPadding(
                padding: const EdgeInsets.all(Paper.gapS),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: columns, childAspectRatio: _ratio),
                  itemCount: widget.slides.length,
                  itemBuilder: (context, i) => _Thumb(key: ValueKey('slide-cell-$i'), slide: widget.slides[i], number: i + 1, selected: i == widget.current, onTap: () => widget.onTap(i)),
                ),
              ),
            ],
          );
        },
      );
}

class _Thumb extends StatelessWidget {
  final Slide slide;
  final int number;
  final bool selected;
  final VoidCallback onTap;

  const _Thumb({super.key, required this.slide, required this.number, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(Paper.gapS),
      child: Semantics(
        button: true,
        selected: selected,
        label: tr('Slide {n}', {'n': number}),
        child: InkWell(
          onTap: onTap,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(border: Border.all(color: selected ? scheme.primary : scheme.outlineVariant, width: selected ? 2 : 1)),
            child: Stack(fit: StackFit.expand, children: [
              if (slide.pages case final pages?)
                RepaintBoundary(child: ExcludeSemantics(child: IgnorePointer(child: FittedBox(fit: BoxFit.contain, child: pages.thumb(slide.page)))))
              else
                Icon(Symbols.notes, color: scheme.onSurfaceVariant),
              PositionedDirectional(
                start: 0,
                bottom: 0,
                child: ColoredBox(
                  color: scheme.surface.withValues(alpha: 0.85),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Paper.gapS),
                    child: Text.verbatim('$number', style: Theme.of(context).textTheme.labelSmall, textScaler: TextScaler.noScaling),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
