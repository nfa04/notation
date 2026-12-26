import 'dart:async';

import 'package:flutter/widgets.dart';

import 'margin_prefs.dart';

/// A kind of mark in the margin: what the person can turn off in the settings. Later phases add theirs here (and a [MarginProvider]).
class MarginKind {
  /// The id that is kept in [MarginPrefs.off] and named by [MarginMark.kind].
  final String id;

  /// What it is called in the settings and in the menu (English; looked up in the language in use when shown).
  final String label;

  /// One line that says what the marks are for.
  final String hint;

  const MarginKind(this.id, this.label, this.hint);
}

/// The kinds there are. The id is stable: it is kept in the settings.
const marginKinds = <MarginKind>[
  MarginKind('read', 'Reading', 'Handwriting the reader was unsure of, or could not read'),
  MarginKind('changed', 'Changed since', 'Handwriting that was shown as text and has changed since'),
  MarginKind('echo', 'Same in other notes', 'Other notes that say the same as what is on the page'),
  MarginKind('recall', 'Recall', 'How well what is on the page is remembered, with a way to practise it'),
  MarginKind('used', 'Used in', 'What was made from what is on the page: answers, summaries, cards and questions'),
  MarginKind('ai', 'AI', 'Text made with the assistant, with what it was made from'),
  MarginKind('said', 'Said', 'What was being said when this was written'),
  MarginKind('question', 'Question marks', 'A question mark written by hand beside something: tap it to ask about that'),
  MarginKind('cards', 'Cards to make', 'Definitions and formulas of a lecture note that look worth a card'),
  MarginKind('work', 'Check my work', 'Right and wrong beside each line you asked to have checked'),
];

/// How a mark looks: quiet (the ink), active (the accent: something the person can act on or has chosen) or a warning (orange: unsure
/// reading, weak recall).
enum MarkTone { quiet, active, warn }

/// A block of the written document that a mark stands beside. A mark anchored this way (see [MarginMark.docBlock]) needs no page and no
/// place of its own: the margin asks the layout of the document where the block is each time it draws, so the mark follows scrolling and
/// editing by itself, on the sheets and in the phone's text view alike, and is not shown while the block is not in the document.
///
/// How a provider uses it: return `MarginMark(docBlock: DocBlock('abc'), ...)` from [MarginProvider.marks] for the block that ends with the
/// anchor ` ^abc` (see `withAnchorAt`; the anchor stays with the block when the text around it changes), or `DocBlock.at(offset)` for a
/// block with no anchor, where `offset` is a place in the text as it is now: such a provider must be asked again after the text changed
/// (`MarginModel.refreshSoon`). Register the provider in `editor_margin.dart` and name its kind in [marginKinds].
class DocBlock {
  /// The id of the block's anchor (without the `^`).
  final String? anchor;

  /// A place in the text of the document.
  final int? offset;

  const DocBlock(String this.anchor) : offset = null;
  const DocBlock.at(int this.offset) : anchor = null;

  String get key => anchor != null ? 'doc:^$anchor' : 'doc:$offset';

  @override
  bool operator ==(Object other) => other is DocBlock && other.anchor == anchor && other.offset == offset;

  @override
  int get hashCode => Object.hash(anchor, offset); // (only ever used in memory)
}

/// One mark in the margin, at a row: a block of handwriting ([block] and [bounds]), a block of the written document ([docBlock]), or
/// the page as a whole (neither).
class MarginMark {
  /// The kind it belongs to ([MarginKind.id]).
  final String kind;

  /// Names it among all marks (the kind and what it is about): a popover stays open across a refresh by it.
  final String id;

  /// The page it is on (zero-based); of no account for a mark of a block of the written document, which is where the document is.
  final int page;

  /// The block of the written document it stands beside; null: it is not of the document's text.
  final DocBlock? docBlock;

  /// The block of handwriting it belongs to ([InkCluster.key]); null: the page.
  final String? block;

  /// Where the block lies on the page, in page units (null for a page mark).
  final Rect? bounds;

  /// What it shows: an icon, a short text (such as "Aa"), or a widget of its own ([custom]).
  final IconData? icon;
  final String? glyph;
  final Widget? custom;

  /// A number shown beside the icon when more than one thing is behind the mark.
  final int count;
  final MarkTone tone;

  /// A small orange dot at the top right corner ("unsure").
  final bool dot;

  /// What it says to a screen reader, and its line in the sheet of a phone.
  final String label;

  /// Whether it needs a look: the quiet preset shows only these.
  final bool attention;

  /// What the popover (and the sheet of a phone) shows for it; [close] closes it. Not asked for when [onTap] is there.
  final Widget Function(BuildContext context, VoidCallback close)? body;

  /// What a tap on it does at once, in place of a popover.
  final VoidCallback? onTap;

  const MarginMark({
    required this.kind,
    required this.id,
    this.page = 0,
    this.docBlock,
    this.block,
    this.bounds,
    this.icon,
    this.glyph,
    this.custom,
    this.count = 0,
    this.tone = MarkTone.quiet,
    this.dot = false,
    required this.label,
    this.attention = false,
    this.body,
    this.onTap,
  }) : assert(body != null || onTap != null);

  /// What is drawn of it, for telling whether the margin changed.
  String get look => '$id|$page|${docBlock?.key}|${bounds?.left.toStringAsFixed(1)},${bounds?.top.toStringAsFixed(1)},${bounds?.bottom.toStringAsFixed(1)}|$count|${tone.index}|$dot|$label|$glyph|$icon|${custom.runtimeType}';
}

/// The reading of a block drawn under its ink by the lens.
class LensItem {
  final int page;
  final Rect bounds;
  final String text;

  /// The words of [text] the reader was unsure of.
  final Set<String> unsure;

  const LensItem({required this.page, required this.bounds, required this.text, this.unsure = const {}});
}

/// The band at the edge of a page that says how well the weakest thing on it is remembered: [level] 0 weak, 1 fair, 2 strong.
class PageBand {
  final int page, level;

  /// What it says to a screen reader.
  final String label;

  const PageBand({required this.page, required this.level, required this.label});
}

/// A provider that also has bands at the edges of pages (see [MarginPrefs.band]).
abstract class BandProvider {
  List<PageBand> bands();
}

/// Something that puts marks in the margin. Registered with [MarginRegistry]; asked again whenever the margin is refreshed (not on each
/// scroll or stroke), so it has to be cheap.
abstract class MarginProvider {
  /// The [MarginKind.id] of its marks.
  String get kind;

  /// The marks it has for the note now (all pages; the margin draws those of the pages on screen).
  List<MarginMark> marks();

  /// The readings the lens draws (only the reading of handwriting has any).
  List<LensItem> lens() => const [];

  /// Whether there is anything for the lens to draw (the margin offers the lens button only then).
  bool get hasLens => false;
}

/// The providers of the margin of one editor.
class MarginRegistry {
  final List<MarginProvider> _providers = [];

  void register(MarginProvider p) => _providers.add(p);

  List<MarginProvider> get providers => List.unmodifiable(_providers);

  /// The marks of every kind that is on, without those the quiet preset leaves out.
  List<MarginMark> collect(MarginPrefs prefs) => [
        for (final p in _providers)
          if (prefs.shows(p.kind))
            for (final m in p.marks())
              if (!prefs.quiet || m.attention) m,
      ];

  /// The bands at the page edges, when the person turned them on; the quiet preset keeps the weak ones.
  List<PageBand> bands(MarginPrefs prefs) => [
        if (prefs.band)
          for (final p in _providers)
            if (prefs.shows(p.kind))
              if (p case final BandProvider with_)
                for (final b in with_.bands())
                  if (!prefs.quiet || b.level == 0) b,
      ];

  /// Whether the lens has anything to draw (of the kinds that are on).
  bool canLens(MarginPrefs prefs) => _providers.any((p) => prefs.shows(p.kind) && p.hasLens);

  List<LensItem> lens(MarginPrefs prefs) => [
        for (final p in _providers)
          if (prefs.shows(p.kind)) ...p.lens(),
      ];
}

/// What the margin shows now. It is made again (a moment after the last thing that changed it: readings, echoes, recall, the settings),
/// not when the page scrolls or a stroke is drawn: where the marks are drawn follows the scrolling by itself, see `MarginOverlay`.
class MarginModel extends ChangeNotifier {
  final MarginRegistry registry;
  MarginPrefs _prefs;
  List<MarginMark> _marks = const [];
  List<LensItem> _lens = const [];
  List<PageBand> _bands = const [];
  bool _canLens = false;
  String _look = '';
  Timer? _timer;
  bool _disposed = false;

  MarginModel(this.registry, {MarginPrefs prefs = MarginPrefs.standard}) : _prefs = prefs;

  /// The id of a mark that is to be opened (a line of a list was tapped): the margin opens its popover and sets this back to null.
  final wanted = ValueNotifier<String?>(null);

  MarginPrefs get prefs => _prefs;
  List<MarginMark> get marks => _marks;
  List<LensItem> get lens => _lens;
  List<PageBand> get bands => _bands;

  /// Whether the lens has anything to draw: its button is shown only then.
  bool get canLens => _canLens;

  set prefs(MarginPrefs p) {
    if (p == _prefs) return;
    _prefs = p;
    refresh();
  }

  /// Asks the providers again, soon (calls that come meanwhile are one).
  void refreshSoon([Duration after = const Duration(milliseconds: 150)]) {
    if (_disposed || _timer?.isActive == true) return;
    _timer = Timer(after, refresh);
  }

  /// Asks the providers now; listeners are told only when something that is drawn changed.
  void refresh() {
    if (_disposed) return;
    _timer?.cancel();
    if (_prefs.hidden) {
      if (_marks.isEmpty && _lens.isEmpty && _bands.isEmpty) return;
      _marks = const [];
      _lens = const [];
      _bands = const [];
      _canLens = false;
      _look = '';
      notifyListeners();
      return;
    }
    final marks = registry.collect(_prefs);
    final lens = _prefs.lens ? registry.lens(_prefs) : const <LensItem>[];
    final canLens = registry.canLens(_prefs);
    final bands = registry.bands(_prefs);
    final look = '$canLens${bands.map((b) => '${b.page}:${b.label}').join()}\u0002${marks.map((m) => m.look).join('\n')}\u0001${lens.map((l) => '${l.page}${l.bounds}${l.text}${l.unsure.join(' ')}').join('\n')}';
    _marks = marks;
    _lens = lens;
    _bands = bands;
    _canLens = canLens;
    if (look == _look) return;
    _look = look;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}

/// One row of marks in the margin, as it is drawn: at [y] (screen, the middle of the row), the marks of one block or of the page.
class MarginRow {
  final int page;
  final String? block;
  final double y;
  final List<MarginMark> marks;
  const MarginRow(this.page, this.block, this.y, this.marks);
}

/// Where the rows of [marks] are: each at the middle of its block (a page mark near the top of its page, never higher than [minPageY]
/// so that it does not lie under the lens button), rows that would overlap pushed down to [gap] apart, and those out of
/// [top] .. [bottom] left out. [pages] gives the rectangle of a page on the screen (null: not on screen). A mark of a block of the written
/// document is at the first line of the block, which [blockRect] gives (on the screen; null: not in the document), on page [docPage].
List<MarginRow> layoutMarginRows(Iterable<MarginMark> marks, {required Rect? Function(int page) pageRect, required double scale, required double top, required double bottom, double minPageY = 0, double gap = 32, Rect? Function(DocBlock block)? blockRect, int docPage = 0}) {
  final groups = <(int, String?), List<MarginMark>>{};
  for (final m in marks) {
    final doc = m.docBlock;
    final page = doc == null ? m.page : docPage;
    if (pageRect(page) == null) continue;
    groups.putIfAbsent((page, doc?.key ?? m.block), () => []).add(m);
  }
  final rows = <MarginRow>[];
  for (final e in groups.entries) {
    final (page, block) = e.key;
    final r = pageRect(page)!;
    final doc = e.value.first.docBlock;
    double y;
    if (doc != null) {
      final at = blockRect?.call(doc);
      if (at == null) continue;
      y = at.top + (at.height / 2 < 14 * scale ? at.height / 2 : 14 * scale);
    } else if (block == null || e.value.first.bounds == null) {
      y = r.top + 22;
      if (y < minPageY) y = minPageY <= r.bottom - 22 ? minPageY : r.bottom - 22;
    } else {
      y = r.top + e.value.first.bounds!.center.dy * scale;
    }
    if (y < top - 14 || y > bottom + 14) continue;
    rows.add(MarginRow(page, block, y, e.value));
  }
  rows.sort((a, b) => a.y.compareTo(b.y));
  final out = <MarginRow>[];
  for (final r in rows) {
    final y = out.isEmpty || r.y >= out.last.y + gap ? r.y : out.last.y + gap;
    out.add(MarginRow(r.page, r.block, y, r.marks));
  }
  return out;
}
