/// Which old slide is which new one, to look through before the slides of a note are replaced.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../pdf/slide_match.dart';
import '../style/paper_tokens.dart';

/// One slide of the file the note has.
class ReplaceRow {
  /// Its page in that file.
  final int slide;

  /// What was matched to it.
  final SlideMatch match;

  /// Whether something of the person's is on it.
  final bool mine;

  /// Some of its highlighted words are not on the slide matched to it.
  final bool lostHighlights;

  const ReplaceRow({required this.slide, required this.match, required this.mine, this.lostHighlights = false});

  /// The new slide it is, as proposed. A step of an animation goes nowhere until the person says so.
  int? get proposed => match.step ? null : match.to;
}

/// The small picture of a slide: of the file the note has ([fresh] false) or of the new one.
typedef SlideThumbnail = Widget Function(bool fresh, int slide);

/// Asks which new slide each old one is. Gives the new slide (or null: the old one is kept, or goes when nothing is on it) for each
/// of [rows] by its slide; null when cancelled.
Future<Map<int, int?>?> showReplaceSlidesDialog(
  BuildContext context, {
  required String oldName,
  required String newName,
  required List<ReplaceRow> rows,
  required int slides,
  Set<int> leftOut = const {},
  required SlideThumbnail thumbnail,
  List<String> warnings = const [],
}) =>
    showDialog<Map<int, int?>>(
      context: context,
      barrierDismissible: false,
      builder: (context) => ReplaceSlidesDialog(oldName: oldName, newName: newName, rows: rows, slides: slides, leftOut: leftOut, thumbnail: thumbnail, warnings: warnings),
    );

class ReplaceSlidesDialog extends StatefulWidget {
  final String oldName, newName;
  final List<ReplaceRow> rows;
  /// How many slides the new file has.
  final int slides;

  /// New slides that stay out of the note: the person had taken the old ones out.
  final Set<int> leftOut;
  final SlideThumbnail thumbnail;
  final List<String> warnings;

  const ReplaceSlidesDialog({super.key, required this.oldName, required this.newName, required this.rows, required this.slides, this.leftOut = const {}, required this.thumbnail, this.warnings = const []});

  @override
  State<ReplaceSlidesDialog> createState() => _ReplaceSlidesDialogState();
}

/// From this many slides on, only those with something of the person's on them are shown at first.
const int _manySlides = 12;

class _ReplaceSlidesDialogState extends State<ReplaceSlidesDialog> {
  late final Map<int, int?> _choice = {for (final r in widget.rows) r.slide: r.proposed};

  /// The slides the person chose for.
  final _chosen = <int>{};

  late bool _mineOnly = widget.rows.length > _manySlides && widget.rows.any((r) => r.mine);

  late final List<ReplaceRow> _order = [
    ...widget.rows.where(_proposedCheck),
    ...widget.rows.where((r) => !_proposedCheck(r)),
  ];

  // (a slide that is plainly gone is kept and says so; there is nothing to check about it)
  bool _proposedCheck(ReplaceRow r) => r.mine && (r.proposed == null ? r.match.sure == SlideSure.unsure : r.match.sure != SlideSure.same || r.lostHighlights);

  bool _check(ReplaceRow r) => !_chosen.contains(r.slide) && _proposedCheck(r);

  List<int> get _added {
    final taken = {..._choice.values};
    return [for (var j = 0; j < widget.slides; j++) if (!taken.contains(j) && !widget.leftOut.contains(j)) j];
  }

  String get _summary {
    final matched = widget.rows.where((r) => _choice[r.slide] != null && !_check(r)).length;
    final check = widget.rows.where(_check).length;
    // (each slide is counted once: one that is kept and also to be checked is in "to check")
    final kept = widget.rows.where((r) => _choice[r.slide] == null && r.mine && !_check(r)).length;
    final gone = widget.rows.where((r) => _choice[r.slide] == null && !r.mine).length;
    return [
      trCount(matched, '1 slide matches', '{n} slides match'),
      if (_added.isNotEmpty) tr('{n} new', {'n': _added.length}),
      if (check > 0) tr('{n} to check', {'n': check}),
      if (kept > 0) tr('{n} kept', {'n': kept}),
      if (gone > 0) trCount(gone, '1 old slide without your writing goes', '{n} old slides without your writing go'),
    ].join(' · ');
  }

  (String, String) _words(ReplaceRow r) {
    final n = r.slide + 1, to = _choice[r.slide];
    if (to == null) {
      if (!r.mine) return (tr('Slide {n} is gone from the new file', {'n': n}), tr('Nothing of yours is on it, so it is taken out.'));
      if (r.match.step && !_chosen.contains(r.slide)) {
        return (tr('Slide {n} is a step of new slide {m}', {'n': n, 'm': r.match.to! + 1}), tr('It stays, marked “old slide”, unless you choose where your writing goes.'));
      }
      if (_chosen.contains(r.slide)) return (tr('Slide {n} stays as it is', {'n': n}), tr('It stays, marked “old slide”.'));
      return (tr('Slide {n} is gone from the new file', {'n': n}), tr('Something of yours is on it, so it stays, marked “old slide”.'));
    }
    final title = to == r.slide ? tr('Slide {n} stays slide {m}', {'n': n, 'm': to + 1}) : tr('Slide {n} is now slide {m}', {'n': n, 'm': to + 1});
    if (_chosen.contains(r.slide)) return (title, tr('You chose this slide.'));
    final detail = switch (r.match.sure) {
      SlideSure.same => r.mine ? tr('Same text. Your writing moves over.') : tr('Same text.'),
      SlideSure.changed => r.mine ? tr('The text changed a little. Please check where your writing lands.') : tr('The text changed a little.'),
      SlideSure.unsure => tr('Not sure this is the same slide. Please check.'),
    };
    return (title, r.lostHighlights ? '$detail ${tr('Check the highlights: some of the marked words were not found.')}' : detail);
  }

  Future<void> _change(ReplaceRow r) async {
    final picked = await showDialog<({int? slide})>(
      context: context,
      builder: (context) => _SlidePicker(row: r, chosen: _choice[r.slide], slides: widget.slides, thumbnail: widget.thumbnail),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _choice[r.slide] = picked.slide;
      _chosen.add(r.slide);
    });
  }

  Widget _box(BuildContext context, double width, Widget? child) => Container(
        width: width,
        height: width * 0.75,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(Paper.radius),
        ),
        child: child,
      );

  Widget _row(BuildContext context, {required Key key, required Widget? before, required Widget? after, required String title, required String detail, Widget? action, required bool narrow, String? mark}) {
    final theme = Theme.of(context);
    final thumb = narrow ? 64.0 : 112.0;
    final pictures = Row(mainAxisSize: MainAxisSize.min, children: [
      _box(context, thumb, before),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Paper.gapM),
        child: Icon(Symbols.arrow_forward, size: 18, color: theme.colorScheme.outline),
      ),
      _box(context, thumb, after),
    ]);
    final words = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      if (mark != null) Text.verbatim(mark, style: theme.textTheme.labelLarge),
      Text.verbatim(title, style: theme.textTheme.titleSmall),
      Text.verbatim(detail, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
    ]);
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(vertical: Paper.gapM),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: theme.colorScheme.outlineVariant))),
      child: narrow
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [pictures, const SizedBox(height: Paper.gapM), words, ?action])
          : Row(children: [pictures, const SizedBox(width: Paper.gapL), Expanded(child: words), ?action]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = MediaQuery.sizeOf(context);
    final narrow = size.width < 600;
    final rows = _mineOnly ? [for (final r in _order) if (r.mine) r] : _order;
    final added = _mineOnly ? const <int>[] : _added;
    return Dialog(
      insetPadding: EdgeInsets.all(narrow ? Paper.gapM : Paper.gapXL),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 960, maxHeight: math.max(240, size.height - 2 * Paper.gapXL)),
        child: Padding(
          padding: EdgeInsets.all(narrow ? Paper.marginPhone : Paper.margin),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Flexible(
              child: CustomScrollView(shrinkWrap: true, slivers: [
                SliverList.list(children: [
                  Text.verbatim(tr('Replace {old} with {new}', {'old': widget.oldName, 'new': widget.newName}), style: theme.textTheme.titleLarge),
                  const SizedBox(height: Paper.gapS),
                  Text('Your writing, highlights, cards and recording marks move with their slide.', style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                  for (final w in widget.warnings) ...[const SizedBox(height: Paper.gapM), Text.verbatim(w, style: theme.textTheme.bodyMedium)],
                  const SizedBox(height: Paper.gapM),
                  Text.verbatim(_summary, key: const ValueKey('replace-summary'), style: theme.textTheme.titleSmall),
                  if (widget.rows.any((r) => r.mine))
                    CheckboxListTile(
                      key: const ValueKey('replace-mine-only'),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text('Only slides with my writing'),
                      value: _mineOnly,
                      onChanged: (v) => setState(() => _mineOnly = v!),
                    ),
                  Divider(height: 1, color: theme.colorScheme.outlineVariant),
                ]),
                SliverList.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, i) {
                    final r = rows[i], to = _choice[r.slide];
                    final (title, detail) = _words(r);
                    return _row(
                      context,
                      key: ValueKey('replace-row-${r.slide}'),
                      before: widget.thumbnail(false, r.slide),
                      after: to == null ? null : widget.thumbnail(true, to),
                      title: title,
                      detail: detail,
                      mark: _check(r) ? tr('To check') : null,
                      narrow: narrow,
                      action: TextButton(
                        key: ValueKey('replace-change-${r.slide}'),
                        onPressed: () => _change(r),
                        child: Text(_check(r) ? 'Look' : 'Change'),
                      ),
                    );
                  },
                ),
                SliverList.builder(
                  itemCount: added.length,
                  itemBuilder: (context, i) => _row(
                    context,
                    key: ValueKey('replace-new-${added[i]}'),
                    before: null,
                    after: widget.thumbnail(true, added[i]),
                    title: tr('Slide {n} is new', {'n': added[i] + 1}),
                    detail: tr('Nothing of yours is on it.'),
                    narrow: narrow,
                  ),
                ),
              ]),
            ),
            const SizedBox(height: Paper.gapL),
            Wrap(alignment: WrapAlignment.end, spacing: Paper.gapM, runSpacing: Paper.gapM, children: [
              OutlinedButton(key: const ValueKey('replace-cancel'), onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
              FilledButton(key: const ValueKey('replace-go'), onPressed: () => Navigator.of(context).pop(_choice), child: const Text('Replace the slides')),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// The old slide, and the new slides to choose it from, the chosen one marked.
class _SlidePicker extends StatelessWidget {
  final ReplaceRow row;
  final int? chosen;
  final int slides;
  final SlideThumbnail thumbnail;

  const _SlidePicker({required this.row, required this.chosen, required this.slides, required this.thumbnail});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = MediaQuery.sizeOf(context);
    final width = math.min(520.0, size.width - 2 * Paper.gapL);

    Widget entry(Key key, int? slide, Widget? picture, String label) => InkWell(
          key: key,
          onTap: () => Navigator.of(context).pop((slide: slide)),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Paper.gapS),
            child: Row(children: [
              if (picture != null) ...[SizedBox(width: 96, height: 72, child: picture), const SizedBox(width: Paper.gapM)],
              Expanded(child: Text.verbatim(label, style: theme.textTheme.bodyLarge)),
              if (slide == chosen) Icon(Symbols.check, size: 18, semanticLabel: tr('Chosen')),
            ]),
          ),
        );

    return Dialog(
      insetPadding: const EdgeInsets.all(Paper.gapL),
      child: SizedBox(
        width: width,
        height: math.max(240, size.height - 2 * Paper.gapXL),
        child: ListView.builder(
          padding: const EdgeInsets.all(Paper.gapL),
          itemCount: slides + 2,
          itemBuilder: (context, i) {
            if (i == 0) {
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.verbatim(tr('Old slide {n}', {'n': row.slide + 1}), style: theme.textTheme.titleMedium),
                const SizedBox(height: Paper.gapM),
                SizedBox(height: width * 0.6, child: Center(child: thumbnail(false, row.slide))),
                const SizedBox(height: Paper.gapM),
              ]);
            }
            if (i == 1) return entry(const ValueKey('replace-keep'), null, null, row.mine ? tr('Keep the old slide') : tr('Take the old slide out'));
            return entry(ValueKey('replace-pick-${i - 2}'), i - 2, thumbnail(true, i - 2), tr('New slide {n}', {'n': i - 1}));
          },
        ),
      ),
    );
  }
}
