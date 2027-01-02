import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;

import '../ai/citations.dart';
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import 'package:notation_content/models/canvas_models.dart' show DrawingStroke;
import '../models/free_transform.dart' show boundsOfPoints;
import '../painters/canvas_painters.dart' show paintStrokes;
import 'package:notation_content/search/search_query.dart' show InkText;
import '../style/platform_dialog.dart';

/// "What the AI read": the writing a citation rests on beside what was read of it, so that a misreading is seen (and put right). The answer
/// is the reading, when the person asked to edit it; null otherwise. [strokes] are the strokes of the page when the note is open (else they
/// are read from the database). [canEdit]: the reading can be corrected from here.
Future<InkText?> showWhatAiRead(BuildContext context, {required NoteRepository repository, required String noteId, int? page, required String quote, Iterable<DrawingStroke>? Function(int page)? strokes, bool canEdit = true}) async {
  final row = citedInk(await repository.text.inkTexts(noteId), page, quote);
  if (!context.mounted) return null;
  if (row == null) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(tr('That handwriting is not there any more.'))));
    return null;
  }
  var on = strokes?.call(row.page);
  on ??= (await repository.loadNote(noteId))?.strokes[row.page];
  if (!context.mounted) return null;
  final area = row.bounds.inflate(4);
  final ink = [for (final s in on ?? const <DrawingStroke>[]) if (s.points.isNotEmpty && area.contains(boundsOfPoints(s.points).center)) s];
  final edit = await showDialog<bool>(
    context: context,
    builder: (context) {
      final scheme = Theme.of(context).colorScheme;
      final crop = Container(
        key: const ValueKey('ai-read-ink'),
        width: 220,
        height: 140,
        decoration: BoxDecoration(color: const Color(0xFFFFFFFF), borderRadius: BorderRadius.circular(8), border: Border.all(color: scheme.outlineVariant)),
        clipBehavior: Clip.antiAlias,
        child: CustomPaint(painter: _InkCrop(ink, area)),
      );
      final reading = SizedBox(width: 220, child: SelectableText(row.text, key: const ValueKey('ai-read-text'), style: Theme.of(context).textTheme.bodyMedium));
      return PlatformAlertDialog(
        key: const ValueKey('ai-read'),
        title: Text(tr('What the AI read')),
        content: SingleChildScrollView(child: Wrap(spacing: 16, runSpacing: 8, children: [crop, reading])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Close'))),
          if (canEdit) FilledButton(key: const ValueKey('ai-read-edit'), onPressed: () => Navigator.pop(context, true), child: Text(tr('Edit'))),
        ],
      );
    },
  );
  return edit == true ? row : null;
}

/// The strokes of [area] of a page, as large as the box allows.
class _InkCrop extends CustomPainter {
  final List<DrawingStroke> strokes;
  final Rect area;
  const _InkCrop(this.strokes, this.area);

  @override
  void paint(Canvas canvas, Size size) {
    if (area.width <= 0 || area.height <= 0) return;
    final k = math.min(4.0, math.min(size.width / area.width, size.height / area.height));
    canvas.translate((size.width - area.width * k) / 2 - area.left * k, (size.height - area.height * k) / 2 - area.top * k);
    canvas.scale(k);
    paintStrokes(canvas, strokes, 0.5);
  }

  @override
  bool shouldRepaint(_InkCrop old) => old.strokes != strokes || old.area != area;
}
