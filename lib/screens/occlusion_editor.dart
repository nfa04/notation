import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/flashcards.dart';
import '../data/card_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import 'card_picture.dart';

/// Asks for a picture and opens the [OcclusionEditor] on it: the covers become cards of the source [CardRepository.pictureSource].
/// The answer is how many cards were made or changed (null: nothing was saved).
Future<int?> newOcclusionFromPicture(BuildContext context, CardRepository cards) async {
  final picked = await FilePicker.pickFile(type: FileType.image);
  if (picked == null) return null;
  final bytes = await picked.readAsBytes();
  if (!context.mounted) return null;
  return openOcclusionEditor(context, cards, png: bytes);
}

/// Opens the editor on [png] (any picture the platform decodes; it is kept as it is) for the cards of [source]; [existing] is a card of
/// that picture (its covers and note are taken over, so the cards are updated, not made twice).
Future<int?> openOcclusionEditor(BuildContext context, CardRepository cards, {Uint8List? png, String source = CardRepository.pictureSource, RegionCard? existing}) async {
  final bytes = png ?? (existing == null ? null : await cards.picture(existing.picture));
  if (bytes == null) return null;
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final width = frame.image.width, height = frame.image.height;
  frame.image.dispose();
  codec.dispose();
  final id = existing?.picture ?? await cards.putPicture(bytes, width: width, height: height);
  final made = await cards.occlusionCards(source, id);
  final first = made.isEmpty ? null : RegionCard.of(made.values.first.card);
  final masks = <List<double>>[];
  final labels = <String>[];
  if (first != null) {
    masks.addAll(first.masks);
    for (var i = 0; i < masks.length; i++) {
      labels.add(made[i]?.card.back ?? '');
    }
  }
  if (!context.mounted) return null;
  return Navigator.push<int>(
    context,
    MaterialPageRoute(
      builder: (_) => OcclusionEditor(
        cards: cards,
        source: source,
        png: bytes,
        base: RegionCard(picture: id, width: width, height: height, note: existing?.note ?? first?.note, page: existing?.page ?? first?.page, area: existing?.area ?? first?.area),
        masks: masks,
        labels: labels,
        hideAll: first?.hideAll ?? true,
      ),
    ),
  );
}

/// Draws boxes over a picture; each box is a card that asks for what it covers. Two ways to ask: only the box asked is covered, or
/// all boxes are covered and the one asked is marked. Saving makes the cards, or updates the ones made before (a box that keeps its
/// number keeps its card and its history; a box that was taken away takes its card with it).
class OcclusionEditor extends StatefulWidget {
  final CardRepository cards;
  final String source;
  final Uint8List png;

  /// The picture (see `CardRepository.putPicture`), its size, and where it is from.
  final RegionCard base;

  /// The boxes there are (left, top, width, height as parts of the picture; an empty one is a place left by a box taken away), what is
  /// under each, and the way to ask.
  final List<List<double>> masks;
  final List<String> labels;
  final bool hideAll;

  const OcclusionEditor({super.key, required this.cards, required this.source, required this.png, required this.base, this.masks = const [], this.labels = const [], this.hideAll = true});

  @override
  State<OcclusionEditor> createState() => _OcclusionEditorState();
}

enum _Drag { none, draw, move, resize }

class _OcclusionEditorState extends State<OcclusionEditor> {
  late final List<List<double>> _masks = [for (final m in widget.masks) [...m]];
  late final List<TextEditingController> _labels = [for (var i = 0; i < widget.masks.length; i++) TextEditingController(text: i < widget.labels.length ? widget.labels[i] : '')];
  late bool _hideAll = widget.hideAll;
  var _selected = -1;
  var _drag = _Drag.none;
  Offset? _from, _to;
  Offset _grab = Offset.zero;
  var _saving = false;

  @override
  void dispose() {
    for (final c in _labels) {
      c.dispose();
    }
    super.dispose();
  }

  bool _active(int i) => !RegionCard.isEmptyMask(_masks[i]);
  int get _count => [for (var i = 0; i < _masks.length; i++) if (_active(i)) i].length;
  Rect _rect(int i) => Rect.fromLTWH(_masks[i][0], _masks[i][1], _masks[i][2], _masks[i][3]);

  void _set(int i, Rect r) {
    final l = r.left.clamp(0.0, 1.0), t = r.top.clamp(0.0, 1.0);
    _masks[i] = [l, t, r.width.clamp(0.0, 1.0 - l), r.height.clamp(0.0, 1.0 - t)];
  }

  int _hit(Offset p) {
    for (var i = _masks.length - 1; i >= 0; i--) {
      if (_active(i) && _rect(i).contains(p)) return i;
    }
    return -1;
  }

  void _delete(int i) => setState(() {
        _masks[i] = [0, 0, 0, 0];
        _labels[i].clear();
        if (_selected == i) _selected = -1;
      });

  Future<void> _save() async {
    setState(() => _saving = true);
    final masks = [for (final m in _masks) [...m]];
    // (places left by boxes taken away at the end are of no use)
    while (masks.isNotEmpty && RegionCard.isEmptyMask(masks.last)) {
      masks.removeLast();
    }
    final nav = Navigator.of(context);
    final r = await widget.cards.saveOcclusion(
      widget.source,
      widget.base.withCovers(masks, hideAll: _hideAll),
      labels: [for (final c in _labels.take(masks.length)) c.text],
    );
    nav.pop(r.added + r.updated + r.removed);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final quiet = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final hadCards = widget.masks.any((m) => !RegionCard.isEmptyMask(m));
    final canSave = !_saving && (_count > 0 || hadCards);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Cover parts of a picture'),
        actions: [
          IconButton(
            key: const ValueKey('occlusion-delete'),
            tooltip: tr('Delete the box'),
            icon: const Icon(Symbols.delete),
            onPressed: _selected < 0 ? null : () => _delete(_selected),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 8),
            child: FilledButton(
              key: const ValueKey('occlusion-save'),
              onPressed: canSave ? _save : null,
              child: Text.verbatim(_count == 0 ? tr('Save') : (_count == 1 ? tr('Make the card') : tr('Make {n} cards', {'n': _count}))),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SegmentedButton<bool>(
                key: const ValueKey('occlusion-mode'),
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: false, label: Text('Hide one', key: const ValueKey('occlusion-hide-one'), textAlign: TextAlign.center)),
                  ButtonSegment(value: true, label: Text('Hide all, reveal one', key: const ValueKey('occlusion-hide-all'), textAlign: TextAlign.center)),
                ],
                selected: {_hideAll},
                onSelectionChanged: (s) => setState(() => _hideAll = s.single),
              ),
              const SizedBox(height: 4),
              Text(
                _hideAll ? 'All boxes are covered and the one asked is marked.' : 'Only the box asked is covered; the others are shown.',
                style: quiet,
              ),
            ]),
          ),
          Expanded(
            flex: 3,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: AspectRatio(
                  aspectRatio: widget.base.width / widget.base.height,
                  child: LayoutBuilder(builder: (context, box) => _canvas(context, Size(box.maxWidth, box.maxHeight))),
                ),
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: _count == 0
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Align(alignment: AlignmentDirectional.topStart, child: Text('Drag over a part of the picture to cover it. Drag a box to move it, its corner to resize it.', style: quiet)),
                  )
                : ListView(
                    key: const ValueKey('occlusion-labels'),
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: [
                      Text('What is under each box? (optional: it is the answer on the back)', style: quiet),
                      for (var i = 0; i < _masks.length; i++)
                        if (_active(i))
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: TextField(
                              key: ValueKey('occlusion-label-$i'),
                              controller: _labels[i],
                              onTap: () => setState(() => _selected = i),
                              decoration: InputDecoration(labelText: tr('Cover {n}', {'n': i + 1}), isDense: true, border: const OutlineInputBorder()),
                            ),
                          ),
                    ],
                  ),
          ),
        ]),
      ),
    );
  }

  Widget _canvas(BuildContext context, Size size) {
    final scheme = Theme.of(context).colorScheme;
    final label = Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onPrimary, fontWeight: FontWeight.bold);
    Offset part(Offset p) => Offset((p.dx / size.width).clamp(0.0, 1.0), (p.dy / size.height).clamp(0.0, 1.0));
    final sel = _selected;
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Stack(fit: StackFit.expand, children: [
        ColoredBox(color: scheme.surface, child: Image.memory(widget.png, key: const ValueKey('occlusion-picture'), fit: BoxFit.fill, gaplessPlayback: true)),
        GestureDetector(
          key: const ValueKey('occlusion-area'),
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => setState(() => _selected = _hit(part(d.localPosition))),
          onPanStart: (d) {
            final p = part(d.localPosition);
            final i = _hit(p);
            setState(() {
              if (i >= 0) {
                _drag = _Drag.move;
                _selected = i;
                _grab = p - _rect(i).topLeft;
              } else {
                _drag = _Drag.draw;
                _selected = -1;
                _from = _to = p;
              }
            });
          },
          onPanUpdate: (d) {
            final p = part(d.localPosition);
            setState(() {
              switch (_drag) {
                case _Drag.draw:
                  _to = p;
                case _Drag.move:
                  final r = _rect(_selected);
                  final at = p - _grab;
                  _set(_selected, Rect.fromLTWH(at.dx.clamp(0.0, 1 - r.width), at.dy.clamp(0.0, 1 - r.height), r.width, r.height));
                case _Drag.resize:
                case _Drag.none:
                  break;
              }
            });
          },
          onPanEnd: (_) {
            final a = _from, b = _to;
            setState(() {
              if (_drag == _Drag.draw && a != null && b != null) {
                final r = Rect.fromPoints(a, b);
                // (too small to be meant: a slip of the pen)
                if (r.width * size.width >= 8 && r.height * size.height >= 8) {
                  _masks.add([r.left, r.top, r.width, r.height]);
                  _labels.add(TextEditingController());
                  _selected = _masks.length - 1;
                }
              }
              _drag = _Drag.none;
              _from = _to = null;
            });
          },
          child: CustomPaint(
            painter: _BoxesPainter(
              masks: [for (final m in _masks) [...m]],
              draft: _from == null || _to == null ? null : Rect.fromPoints(_from!, _to!),
              selected: sel,
              hideAll: _hideAll,
              fill: askedCoverColor,
              other: otherCoverColor,
              outline: scheme.primary,
              label: label,
            ),
          ),
        ),
        if (sel >= 0 && sel < _masks.length && _active(sel))
          Positioned(
            left: (_rect(sel).right * size.width - 14).clamp(0.0, size.width - 28),
            top: (_rect(sel).bottom * size.height - 14).clamp(0.0, size.height - 28),
            width: 28,
            height: 28,
            child: GestureDetector(
              key: const ValueKey('occlusion-resize'),
              behavior: HitTestBehavior.opaque,
              onPanUpdate: (d) => setState(() {
                final r = _rect(sel);
                final w = (r.width + d.delta.dx / size.width).clamp(0.02, 1.0 - r.left);
                final h = (r.height + d.delta.dy / size.height).clamp(0.02, 1.0 - r.top);
                _masks[sel] = [r.left, r.top, w, h];
              }),
              child: Align(
                alignment: Alignment.center,
                child: DecoratedBox(decoration: BoxDecoration(color: scheme.primary, border: Border.all(color: scheme.onPrimary), borderRadius: BorderRadius.circular(3)), child: const SizedBox(width: 12, height: 12)),
              ),
            ),
          ),
      ]),
    );
  }
}

class _BoxesPainter extends CustomPainter {
  final List<List<double>> masks;
  final Rect? draft;
  final int selected;
  final bool hideAll;
  final Color fill, other, outline;
  final TextStyle? label;

  _BoxesPainter({required this.masks, required this.draft, required this.selected, required this.hideAll, required this.fill, required this.other, required this.outline, required this.label});

  Rect _px(Rect r, Size s) => Rect.fromLTWH(r.left * s.width, r.top * s.height, r.width * s.width, r.height * s.height);

  @override
  void paint(Canvas canvas, Size size) {
    for (final (i, m) in masks.indexed) {
      if (RegionCard.isEmptyMask(m)) continue;
      final rect = _px(Rect.fromLTWH(m[0], m[1], m[2], m[3]), size);
      final rounded = RRect.fromRectAndRadius(rect, const Radius.circular(3));
      canvas.drawRRect(rounded, Paint()..color = (i == selected ? fill : other).withValues(alpha: 0.85));
      if (i == selected) {
        canvas.drawRRect(rounded, Paint()
          ..color = outline
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
      }
      final p = TextPainter(text: TextSpan(text: '${i + 1}', style: label), textDirection: TextDirection.ltr)..layout();
      p.paint(canvas, rect.center - Offset(p.width / 2, p.height / 2));
      p.dispose();
    }
    final d = draft;
    if (d != null) {
      canvas.drawRect(_px(d, size), Paint()
        ..color = outline
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2);
    }
  }

  @override
  bool shouldRepaint(_BoxesPainter old) => true;
}
