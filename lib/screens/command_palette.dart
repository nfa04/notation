import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';

/// What an entry of the palette is, and so what it does when it is chosen.
enum PaletteKind {
  note('Note', Symbols.description),
  command('Command', Symbols.terminal),
  setting('Setting', Symbols.tune);

  final String label;
  final IconData icon;
  const PaletteKind(this.label, this.icon);
}

/// One line of the palette: a note to open, a command to run or a page of the settings to go to.
class PaletteEntry {
  final String id;
  final PaletteKind kind;

  /// What the line says (already in the language in use).
  final String title;

  /// A smaller line below (where a command comes from, a note's folder); may be empty.
  final String subtitle;

  /// The keys that do it, as they are written (empty: none).
  final String keys;
  final IconData? icon;

  /// Does it (the palette has closed by then).
  final FutureOr<void> Function() run;

  const PaletteEntry({required this.id, required this.kind, required this.title, required this.run, this.subtitle = '', this.keys = '', this.icon});
}

/// How well [query] matches [text] (higher is better; null: it does not). The letters of a word of the query must follow one another in the
/// text, but need not touch; the word as it is, a run of touching letters, a match at the start of a word and one at the start of the
/// text all count for more. Every word of the query must match.
double? fuzzyScore(String query, String text) {
  final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return 0;
  final lower = text.toLowerCase();
  var total = 0.0;
  for (final w in words) {
    final s = _wordScore(w, lower);
    if (s == null) return null;
    total += s;
  }
  // (a shorter text that matches is closer to what was typed)
  return total - lower.length * 0.01;
}

double? _wordScore(String word, String text) {
  final whole = text.indexOf(word);
  if (whole >= 0) {
    // the word is there as it is: far better than scattered letters
    final startsWord = whole == 0 || !_isLetter(text.codeUnitAt(whole - 1));
    return 100 + word.length * 2 + (whole == 0 ? 30 : (startsWord ? 20 : 0));
  }
  var score = 0.0;
  var at = 0;
  var previous = -2;
  for (var i = 0; i < word.length; i++) {
    final found = text.indexOf(word[i], at);
    if (found < 0) return null;
    score += 1;
    if (found == previous + 1) score += 4;
    if (found == 0 || !_isLetter(text.codeUnitAt(found - 1))) score += 3;
    score -= (found - at).clamp(0, 20) * 0.1;
    previous = found;
    at = found + 1;
  }
  return score;
}

bool _isLetter(int unit) => (unit >= 0x30 && unit <= 0x39) || (unit >= 0x61 && unit <= 0x7a) || unit > 0x7f;

/// The entries that match [query], the best first (equally good ones stay in the order they came in). An empty query keeps them all in
/// order. [kinds] limits what is offered (null: everything).
List<PaletteEntry> rankEntries(List<PaletteEntry> entries, String query, {Set<PaletteKind>? kinds}) {
  final scored = <({PaletteEntry entry, double score, int order})>[];
  for (var i = 0; i < entries.length; i++) {
    final e = entries[i];
    if (kinds != null && !kinds.contains(e.kind)) continue;
    // (the title counts; the line below it only lets an entry in, at the end)
    final s = fuzzyScore(query, e.title) ?? (fuzzyScore(query, '${e.title} ${e.subtitle}') == null ? null : 0.0);
    if (s == null) continue;
    scored.add((entry: e, score: s, order: i));
  }
  if (query.trim().isNotEmpty) scored.sort((a, b) => b.score != a.score ? b.score.compareTo(a.score) : a.order.compareTo(b.order));
  return [for (final s in scored) s.entry];
}

/// Opens the palette over the window; [notesOnly] starts it as the quick switcher (only notes, until the person asks for everything).
/// Returns when it has closed and what was chosen has run.
Future<void> showCommandPalette(BuildContext context, {required List<PaletteEntry> entries, bool notesOnly = false}) async {
  final chosen = await showDialog<PaletteEntry>(
    context: context,
    barrierColor: Colors.transparent,
    builder: (context) => CommandPalette(entries: entries, notesOnly: notesOnly),
  );
  if (chosen != null) await chosen.run();
}

class CommandPalette extends StatefulWidget {
  final List<PaletteEntry> entries;
  final bool notesOnly;

  const CommandPalette({super.key, required this.entries, this.notesOnly = false});

  @override
  State<CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends State<CommandPalette> {
  static const _rowHeight = 56.0;
  static const _listHeight = 336.0;
  static const _emptyLimit = 100;

  final _text = TextEditingController();
  final _scroll = ScrollController();
  late bool _notesOnly = widget.notesOnly;
  var _selected = 0;
  late List<PaletteEntry> _results = _rank();
  String _last = '';

  List<PaletteEntry> _rank() {
    final all = rankEntries(widget.entries, _text.text, kinds: _notesOnly ? {PaletteKind.note} : null);
    return _text.text.trim().isEmpty && all.length > _emptyLimit ? all.sublist(0, _emptyLimit) : all;
  }

  void _refresh() => setState(() {
        _results = _rank();
        _selected = 0;
        if (_scroll.hasClients) _scroll.jumpTo(0);
      });

  @override
  void initState() {
    super.initState();
    _text.addListener(() {
      if (_text.text == _last) return; // (a caret that moved is no new query)
      _last = _text.text;
      _refresh();
    });
  }

  @override
  void dispose() {
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _move(int by) {
    if (_results.isEmpty) return;
    setState(() => _selected = (_selected + by).clamp(0, _results.length - 1));
    if (!_scroll.hasClients) return;
    final top = _selected * _rowHeight, bottom = top + _rowHeight;
    if (top < _scroll.offset) {
      _scroll.jumpTo(top);
    } else if (bottom > _scroll.offset + _listHeight) {
      _scroll.jumpTo(bottom - _listHeight);
    }
  }

  void _choose(int at) {
    if (at < 0 || at >= _results.length) return;
    Navigator.pop(context, _results[at]);
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _move(1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _move(-1);
    } else if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyDownEvent) _choose(_selected);
    } else if (key == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) Navigator.pop(context);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  String _liveAnnouncement() {
    if (_results.isEmpty) return tr('Nothing matches');
    final e = _results[_selected.clamp(0, _results.length - 1)];
    return '${e.title}, ${tr(e.kind.label)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(Paper.radius), side: BorderSide(color: scheme.outlineVariant));
    return Align(
      alignment: const Alignment(0, -0.6),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Paper.marginPhone),
          child: Semantics(
            scopesRoute: true,
            namesRoute: true,
            explicitChildNodes: true,
            label: tr('Command palette'),
            child: Material(
              key: const ValueKey('command-palette'),
              color: scheme.surface,
              shape: shape,
              clipBehavior: Clip.antiAlias,
              child: Focus(
                onKeyEvent: _key,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Semantics(
                    key: const ValueKey('palette-live-region'),
                    liveRegion: true,
                    label: _liveAnnouncement(),
                    child: const SizedBox.shrink(),
                  ),
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(Paper.gapL, Paper.gapM, Paper.gapM, Paper.gapM),
                    child: Row(children: [
                      Icon(_notesOnly ? Symbols.description : Symbols.search, color: scheme.onSurfaceVariant),
                      const SizedBox(width: Paper.gapM),
                      Expanded(
                        child: TextField(
                          key: const ValueKey('palette-field'),
                          controller: _text,
                          autofocus: true,
                          style: theme.textTheme.titleMedium,
                          decoration: InputDecoration(
                            border: InputBorder.none,
                            hintText: tr(_notesOnly ? 'Go to a note' : 'Search notes, commands and settings'),
                          ),
                        ),
                      ),
                      if (_notesOnly)
                        TextButton(
                          key: const ValueKey('palette-all'),
                          onPressed: () {
                            _notesOnly = false;
                            _refresh();
                          },
                          child: const Text('Everything'),
                        ),
                    ]),
                  ),
                  Divider(height: 1, color: scheme.outlineVariant),
                  SizedBox(
                    height: _results.isEmpty ? _rowHeight : (_results.length * _rowHeight).clamp(0, _listHeight),
                    child: _results.isEmpty
                        ? Center(child: Text('Nothing matches', style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)))
                        : ListView.builder(
                            controller: _scroll,
                            itemExtent: _rowHeight,
                            itemCount: _results.length,
                            itemBuilder: _row,
                          ),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, int i) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final e = _results[i];
    final selected = i == _selected;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        key: ValueKey('palette-row-${e.id}'),
        onTap: () => _choose(i),
        child: Container(
          color: selected ? scheme.primary.withValues(alpha: 0.10) : null,
          padding: const EdgeInsets.symmetric(horizontal: Paper.gapL),
          child: Row(children: [
            Icon(e.icon ?? e.kind.icon, size: 20, color: selected ? scheme.primary : scheme.onSurfaceVariant),
            const SizedBox(width: Paper.gapL - Paper.gapS),
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.verbatim(e.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyLarge),
                if (e.subtitle.isNotEmpty) Text.verbatim(e.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ]),
            ),
            const SizedBox(width: Paper.gapM),
            if (e.keys.isNotEmpty) ...[
              Text.verbatim(e.keys, style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
              const SizedBox(width: Paper.gapM),
            ],
            Text(e.kind.label, style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
          ]),
        ),
      ),
    );
  }
}
