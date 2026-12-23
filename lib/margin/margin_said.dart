import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/language.dart' show tr;
import '../l10n/text.dart';
import '../transcript/said_around.dart';
import '../transcript/transcript.dart' show clockText;
import 'margin_marks.dart';

/// Something on a page that may have been written while a recording ran: a block of handwriting or a text box, with the ids of its
/// elements. [key] is the block's (so that its marks share a row).
typedef SaidBlock = ({String key, int page, Rect bounds, Set<String> ids});

/// The "Said" marks: beside what was written during a recording, what was said around it, with play from there. Nothing at all is worked
/// out for a note without a transcript ([blocks] is only asked then).
class SaidMarks extends MarginProvider {
  /// The recordings of the note that are written down, with their marks (empty: there is nothing to show).
  final List<MarkedRecording> Function() recordings;
  final List<SaidBlock> Function(Set<String> marked) blocks;

  /// Plays a recording from a moment (in ms).
  final void Function(String audioId, int ms) play;

  /// What was said around each block (by its key), as long as the recordings are the same ones: the margin asks again whenever something
  /// was written, and a long lecture has many lines.
  final _said = <String, List<SaidAround>>{};
  List<MarkedRecording>? _saidOf;

  SaidMarks({required this.recordings, required this.blocks, required this.play});

  @override
  String get kind => 'said';

  @override
  List<MarginMark> marks() {
    final heard = recordings();
    if (heard.isEmpty) return const [];
    if (!identical(heard, _saidOf) || _said.length > 2000) {
      _said.clear();
      _saidOf = heard;
    }
    final marked = {for (final r in heard) for (final m in r.marks) m.elementId};
    final out = <MarginMark>[];
    for (final b in blocks(marked)) {
      final said = _said['${b.page}:${b.key}'] ??= saidAround(b.ids, heard);
      if (said.isEmpty) continue;
      out.add(MarginMark(
        kind: kind,
        id: 'said:${b.page}:${b.key}',
        page: b.page,
        block: b.key,
        bounds: b.bounds,
        icon: Symbols.record_voice_over,
        label: tr('Said while this was written'),
        body: (context, close) => _SaidList(said: said, play: (audioId, ms) {
          close();
          play(audioId, ms);
        }),
      ));
    }
    return out;
  }
}

class _SaidList extends StatelessWidget {
  final List<SaidAround> said;
  final void Function(String audioId, int ms) play;

  const _SaidList({required this.said, required this.play});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 280),
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(padding: const EdgeInsets.fromLTRB(8, 4, 8, 4), child: Text('Said', style: theme.textTheme.titleSmall)),
          for (final (i, s) in said.indexed) ...[
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: ValueKey('margin-said-play-$i'),
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                icon: Icon(Symbols.play_arrow, size: 18, semanticLabel: tr('Play from here')),
                label: Text.verbatim(clockText(s.atMs / 1000)),
                // (a little before, so that the first words are not cut)
                onPressed: () => play(s.audioId, s.atMs < 2000 ? 0 : s.atMs - 2000),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Text.verbatim([for (final l in s.lines) l.text].join('\n'), style: theme.textTheme.bodySmall),
            ),
          ],
        ]),
      ),
    );
  }
}
