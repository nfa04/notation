import 'dart:async';

import 'package:flutter/material.dart' hide Text;

import '../l10n/language.dart';
import '../l10n/text.dart';

/// Where the line "N handwritten parts not read yet - Read now" gets its numbers from: how many blocks of the note's handwriting have
/// not been read (0 when none, or when no reader is installed to read them) and a way to read them first. [changes] tells when the
/// count may have moved (the reader finished a piece).
class UnreadInk {
  final Future<int> Function() count;
  final Future<void> Function() readNow;
  final Listenable? changes;
  const UnreadInk({required this.count, required this.readNow, this.changes});
}

/// A quiet line that says what the AI has not been given of the note: handwriting that was not read yet. Nothing is shown when all
/// is read (or nothing can read it).
class UnreadInkLine extends StatefulWidget {
  final UnreadInk source;
  const UnreadInkLine({super.key, required this.source});

  @override
  State<UnreadInkLine> createState() => _UnreadInkLineState();
}

class _UnreadInkLineState extends State<UnreadInkLine> {
  int _n = 0;
  bool _asking = false, _again = false;

  @override
  void initState() {
    super.initState();
    widget.source.changes?.addListener(_look);
    _look();
  }

  @override
  void dispose() {
    widget.source.changes?.removeListener(_look);
    super.dispose();
  }

  Future<void> _look() async {
    if (_asking) {
      _again = true;
      return;
    }
    _asking = true;
    try {
      int n;
      try {
        n = await widget.source.count();
      } catch (_) {
        n = 0;
      }
      if (mounted && n != _n) setState(() => _n = n);
    } finally {
      _asking = false;
    }
    if (_again && mounted) {
      _again = false;
      unawaited(_look());
    }
  }

  Future<void> _readNow() async {
    await widget.source.readNow();
    if (mounted) unawaited(_look());
  }

  @override
  Widget build(BuildContext context) {
    if (_n <= 0) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall;
    final muted = small?.copyWith(color: scheme.onSurfaceVariant);
    return Padding(
      key: const ValueKey('unread-ink-line'),
      padding: const EdgeInsetsDirectional.fromSTEB(16, 2, 8, 2),
      child: Row(children: [
        Flexible(
          child: Text.verbatim(
            trCount(_n, '1 handwritten part not read yet', '{n} handwritten parts not read yet'),
            key: const ValueKey('unread-ink-count'),
            style: muted,
          ),
        ),
        Text.verbatim(' · ', style: muted),
        InkWell(
          key: const ValueKey('unread-ink-read-now'),
          onTap: _readNow,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text.verbatim(tr('Read now'), style: small?.copyWith(color: scheme.primary, decoration: TextDecoration.underline)),
          ),
        ),
      ]),
    );
  }
}
