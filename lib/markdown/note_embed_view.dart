import 'dart:io' show File;

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../data/live_query.dart';
import '../data/repo_changes.dart';
import '../editor/rich_text_controller.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import 'markdown_view.dart';
import 'note_embeds.dart';

/// The notes that are shown around an embed (the written note first), so that a note is never shown inside itself.
class _EmbedChain extends InheritedWidget {
  final List<String> chain;
  const _EmbedChain({required this.chain, required super.child});

  @override
  bool updateShouldNotify(_EmbedChain old) => old.chain.length != chain.length || !old.chain.every(chain.contains);
}

/// A live, read-only view of what `![[...]]` points at. It reads again when the library changes, taps open the source, and a note that
/// is missing, shown inside itself or nested too deep is a quiet line instead.
class NoteEmbedView extends StatefulWidget {
  final EmbedRef embed;
  final double fontSize;
  final Color textColor;
  const NoteEmbedView({super.key, required this.embed, required this.fontSize, required this.textColor});

  @override
  State<NoteEmbedView> createState() => _NoteEmbedViewState();
}

class _NoteEmbedViewState extends State<NoteEmbedView> {
  LiveQuery<EmbedNote?>? _live;
  EmbedResolver? _resolver;
  EmbedNote? _note;
  bool _loaded = false;
  final Map<String, RichInlineTextController> _controllers = {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final resolver = embedResolverOf(context);
    if (identical(resolver, _resolver) && _live != null) return;
    _resolver = resolver;
    _restart();
  }

  @override
  void didUpdateWidget(NoteEmbedView old) {
    super.didUpdateWidget(old);
    if (old.embed.target != widget.embed.target) _restart();
  }

  void _restart() {
    _live?.dispose();
    _live = null;
    final resolver = _resolver;
    final known = resolver?.known(widget.embed.target);
    _note = known?.$2;
    _loaded = known?.$1 ?? false;
    if (resolver == null || resolver.lookup == null) {
      _note = null;
      _loaded = true;
      return;
    }
    final target = widget.embed.target;
    _live = LiveQuery<EmbedNote?>(
      hub: resolver.hub,
      query: () => resolver.find(target),
      relevant: (RepoChange c) => c.kind == RepoKind.note && (c.ids.isEmpty || _note == null || c.ids.contains(_note!.id)),
      onResult: (found) {
        if (!mounted) return;
        if (_loaded && _same(_note, found)) return;
        setState(() {
          _note = found;
          _loaded = true;
        });
      },
    )..start();
  }

  static bool _same(EmbedNote? a, EmbedNote? b) => a == null ? b == null : b != null && a.id == b.id && a.title == b.title && a.text == b.text && a.updatedAt == b.updatedAt;

  @override
  void dispose() {
    _live?.dispose();
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _open() {
    final note = _note;
    if (note == null) return;
    final e = widget.embed;
    _resolver?.open?.call(note.id, e.block != null ? '^${e.block}' : e.heading);
  }

  @override
  Widget build(BuildContext context) {
    final fontSize = widget.fontSize, color = widget.textColor;
    final outer = context.dependOnInheritedWidgetOfExactType<_EmbedChain>()?.chain ?? [if (_resolver?.activeNote != null) _resolver!.activeNote!.id];
    final small = TextStyle(fontSize: fontSize * 0.85, color: color.withValues(alpha: 0.55));
    Widget quiet(String key, Widget child) => Padding(
          key: ValueKey(key),
          padding: EdgeInsets.symmetric(vertical: fontSize * 0.3),
          child: child,
        );
    final note = _note;
    if (!_loaded) return SizedBox(key: const ValueKey('embed-waiting'), width: double.infinity, height: fontSize * 2);
    if (note == null) {
      return quiet('embed-missing', Row(children: [
        Icon(Symbols.link_off, size: fontSize, color: color.withValues(alpha: 0.5)),
        SizedBox(width: fontSize * 0.4),
        Flexible(child: Text('Note not found', style: small)),
        Flexible(child: Text.verbatim('  ${widget.embed.target}', style: small, overflow: TextOverflow.ellipsis)),
      ]));
    }
    switch (embedVerdict(outer, note.id)) {
      case EmbedVerdict.loop:
        return quiet('embed-loop', _titleLine(note, small, fontSize, color, tr('Shown inside itself')));
      case EmbedVerdict.deep:
        return quiet('embed-deep', _titleLine(note, small, fontSize, color, tr('Too many levels')));
      case EmbedVerdict.ok:
        break;
    }
    final shown = note.isDocument ? embedText(note, widget.embed) : null;
    if (note.isDocument && shown == null) {
      return quiet('embed-missing-part', Row(children: [
        Icon(Symbols.link_off, size: fontSize, color: color.withValues(alpha: 0.5)),
        SizedBox(width: fontSize * 0.4),
        Flexible(child: Text('Part of the note not found', style: small)),
        Flexible(child: Text.verbatim('  ${note.title}', style: small, overflow: TextOverflow.ellipsis)),
      ]));
    }
    if (!note.isDocument) return quiet('embed-card', _card(note, small, fontSize, color));
    final chain = [...outer, note.id];
    return _EmbedChain(
      chain: chain,
      child: GestureDetector(
        key: ValueKey('embed-${note.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: _open,
        child: Container(
          margin: EdgeInsets.symmetric(vertical: fontSize * 0.3),
          padding: EdgeInsetsDirectional.only(start: fontSize * 0.7),
          decoration: BoxDecoration(border: BorderDirectional(start: BorderSide(color: color.withValues(alpha: 0.3), width: 2))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            for (final s in splitEmbeds(shown!))
              if (s.embed != null)
                NoteEmbedView(embed: s.embed!, fontSize: fontSize, textColor: color)
              else if (s.text.trim().isNotEmpty)
                MarkdownView(
                  controller: _controllers.putIfAbsent(s.text, () => RichInlineTextController()..text = s.text),
                  fontSize: fontSize,
                  textColor: color,
                  onLink: (target) {
                    if (target.startsWith('note:')) _resolver?.open?.call(target.substring(5).split('#').first, null);
                  },
                ),
          ]),
        ),
      ),
    );
  }

  Widget _titleLine(EmbedNote note, TextStyle small, double fontSize, Color color, String why) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _open,
        child: Row(children: [
          Icon(Symbols.article, size: fontSize, color: color.withValues(alpha: 0.5)),
          SizedBox(width: fontSize * 0.4),
          Flexible(child: Text.verbatim(note.title, style: small.copyWith(decoration: TextDecoration.underline), overflow: TextOverflow.ellipsis)),
          Text.verbatim('  $why', style: small),
        ]),
      );

  /// A note of fixed pages: its title and the picture of its first page, when there is one.
  Widget _card(EmbedNote note, TextStyle small, double fontSize, Color color) => GestureDetector(
        key: ValueKey('embed-${note.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: _open,
        child: Container(
          padding: EdgeInsets.all(fontSize * 0.5),
          decoration: BoxDecoration(border: Border.all(color: color.withValues(alpha: 0.25))),
          child: Row(children: [
            _Thumbnail(note: note, size: fontSize * 3.2, resolver: _resolver),
            SizedBox(width: fontSize * 0.7),
            Flexible(child: Text.verbatim(note.title.trim().isEmpty ? tr('Untitled') : note.title, style: TextStyle(fontSize: fontSize, color: color), overflow: TextOverflow.ellipsis)),
          ]),
        ),
      );
}

class _Thumbnail extends StatelessWidget {
  final EmbedNote note;
  final double size;
  final EmbedResolver? resolver;
  const _Thumbnail({required this.note, required this.size, required this.resolver});

  @override
  Widget build(BuildContext context) {
    final ask = resolver?.preview;
    final icon = Icon(Symbols.draw, size: size * 0.6, color: Theme.of(context).colorScheme.outline);
    if (ask == null) return SizedBox(width: size, height: size, child: Center(child: icon));
    return FutureBuilder<File?>(
      future: ask(note.id, note.updatedAt),
      builder: (context, snapshot) {
        final file = snapshot.data;
        return SizedBox(
          width: size,
          height: size,
          child: file == null ? Center(child: icon) : Image.file(file, fit: BoxFit.cover, alignment: Alignment.topCenter, errorBuilder: (c, e, s) => Center(child: icon)),
        );
      },
    );
  }
}

/// Puts an [EmbedResolver] above a part of the tree: the app's own does (its `AppScope`), and tests give their own.
class EmbedScope extends InheritedWidget {
  final EmbedResolver Function() _make;

  /// What the resolver comes from: another one is another resolver.
  final Object _source;

  EmbedScope({super.key, required EmbedResolver resolver, required super.child})
      : _make = (() => resolver),
        _source = resolver;

  /// For a resolver that is only made when a document asks for it: [make] of [source].
  const EmbedScope.lazy({super.key, required Object source, required EmbedResolver Function() make, required super.child})
      : _make = make,
        _source = source;

  EmbedResolver get resolver => _make();

  @override
  bool updateShouldNotify(EmbedScope old) => !identical(old._source, _source);
}

/// The resolver for the embeds and links of the written document at [context]: that of the nearest [EmbedScope]. Null: none (a note is
/// then never found).
EmbedResolver? embedResolverOf(BuildContext context, {bool listen = true}) {
  final scope = listen ? context.dependOnInheritedWidgetOfExactType<EmbedScope>() : context.getInheritedWidgetOfExactType<EmbedScope>();
  return scope?.resolver;
}
