import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart' hide Text;

import '../app/app_services.dart';
import '../data/card_repository.dart';
import '../data/settings_repository.dart';
import '../features/feature.dart';
import '../ink/pad_reading.dart';
import '../ink/pad_strokes.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';
import '../widgets/writing_pad.dart';
import 'quiz_editor.dart' show QuizText;

/// The readers a writing pad uses here: the same ones the editor reads notes with, and none that the person switched off.
PadReader padReaderOf(BuildContext context) {
  final app = AppScope.maybeOf(context);
  final ai = app?.aiSwitch?.enabled ?? true;
  bool on(Feature f) => app?.features?.on(f) ?? true;
  return PadReader(text: ai && on(Feature.handwriting) ? app?.handwriting : null, math: ai && on(Feature.checkMaths) ? app?.math : null);
}

/// The writing on [pads] as the picture that is kept with an answer; null: nothing was written.
Future<PadPicture?> pictureOfAnswers(BuildContext context, List<PadAnswer> pads) =>
    padPicture(stackedWriting([for (final p in pads) p.ink.strokes]), sensitivity: AppScope.maybeOf(context)?.stylus?.effectiveSensitivity ?? 0.6);

/// What [pads] say, the ones that say nothing left out.
String textOfAnswers(List<PadAnswer> pads) => [for (final p in pads) p.text.trim()].where((t) => t.isNotEmpty).join(', ');

/// Whether an answer is typed or written on a pad.
class TypeWriteSwitch extends StatelessWidget {
  final bool write;

  /// Null: it cannot be changed now.
  final ValueChanged<bool>? onChanged;

  const TypeWriteSwitch({super.key, required this.write, this.onChanged});

  @override
  Widget build(BuildContext context) {
    // (a finger needs a target of its size; with a mouse the switch stays as low as the line it stands on)
    final touch = Theme.of(context).materialTapTargetSize == MaterialTapTargetSize.padded;
    return Semantics(
        container: true,
        label: tr('Answer by'),
        child: SegmentedButton<bool>(
          key: const ValueKey('type-write'),
          showSelectedIcon: false,
          style: SegmentedButton.styleFrom(minimumSize: Size(48, touch ? 48 : 32), visualDensity: VisualDensity.standard),
          segments: const [
            ButtonSegment(value: false, label: Text('Type it', key: ValueKey('answer-type'))),
            ButtonSegment(value: true, label: Text('Write it', key: ValueKey('answer-write'))),
          ],
          selected: {write},
          onSelectionChanged: onChanged == null ? null : (v) => onChanged!(v.single),
        ),
      );
  }
}

/// A pad to write an answer on, with what was read of it underneath, where it can be corrected before it is marked.
class WrittenAnswer extends StatefulWidget {
  final PadAnswer answer;

  /// Whether the pad takes the pen, and whether what was read can be corrected.
  final bool writable, editable;

  /// A pad for a few words (a gap), lower than one for a whole answer.
  final bool small;
  final SettingsRepository? settings;
  final String? label;

  const WrittenAnswer({super.key, required this.answer, this.writable = true, this.editable = true, this.small = false, this.settings, this.label});

  /// How high the pad is: more on a phone, where it is written on with a finger.
  static double heightOf(BuildContext context, {bool small = false}) {
    final screen = MediaQuery.sizeOf(context);
    final phone = screen.shortestSide < 600;
    final wanted = small ? (phone ? 200.0 : 150.0) : (phone ? 320.0 : 240.0);
    return math.min(wanted, math.max(130, screen.height * 0.5));
  }

  @override
  State<WrittenAnswer> createState() => _WrittenAnswerState();
}

class _WrittenAnswerState extends State<WrittenAnswer> {
  final _field = TextEditingController();

  /// The writing whose reading is in the field, and whether the person asked to correct it.
  int _fieldOf = -1;
  bool _editing = false;

  @override
  void didUpdateWidget(WrittenAnswer old) {
    super.didUpdateWidget(old);
    if (old.answer != widget.answer) {
      _fieldOf = -1;
      _editing = false;
    }
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final answer = widget.answer;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      WritingPad(ink: answer.ink, height: WrittenAnswer.heightOf(context, small: widget.small), enabled: widget.writable, stylus: AppScope.maybeOf(context)?.stylus, settings: widget.settings, label: widget.label),
      ListenableBuilder(listenable: answer, builder: (context, _) => Padding(padding: const EdgeInsets.only(top: Paper.gapM), child: _reading(context, answer))),
    ]);
  }

  Widget _reading(BuildContext context, PadAnswer answer) {
    final theme = Theme.of(context);
    final quiet = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    if (!answer.reader.canRead) {
      return Text('Without the handwriting model your writing is not read: compare it with the answer and mark yourself.', key: const ValueKey('pad-no-model'), style: quiet);
    }
    if (answer.ink.isEmpty) return const SizedBox.shrink();
    if (answer.busy) {
      _editing = false;
      return Text('Reading your writing...', key: const ValueKey('pad-reading'), style: quiet);
    }
    final revision = answer.ink.revision;
    if (_fieldOf != revision) _editing = false;
    if (!widget.editable && answer.text.isEmpty) return const SizedBox.shrink();
    final field = widget.editable && (answer.failed || _editing || answer.text.isEmpty);
    if (field) {
      if (_fieldOf != revision) {
        _fieldOf = revision;
        _field.text = answer.text;
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (answer.failed) ...[
          Text('Your writing could not be read. Type what it says, or mark yourself.', key: const ValueKey('pad-failed'), style: quiet),
          const SizedBox(height: Paper.gapM),
        ],
        TextField(
          key: const ValueKey('pad-field'),
          controller: _field,
          autofocus: _editing,
          minLines: 1,
          maxLines: 6,
          decoration: InputDecoration(labelText: tr('Read as'), border: const OutlineInputBorder(), isDense: true),
          onChanged: answer.correct,
        ),
      ]);
    }
    final label = Padding(padding: const EdgeInsets.only(top: Paper.gapS), child: Text('Read as', style: quiet));
    final read = Align(alignment: AlignmentDirectional.centerStart, child: KeyedSubtree(key: const ValueKey('pad-read'), child: QuizText(answer.text)));
    final edit = !widget.editable
        ? null
        : TextButton(
            key: const ValueKey('pad-edit'),
            style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
            onPressed: () => setState(() {
              _editing = true;
              _fieldOf = revision;
              _field.text = answer.text;
            }),
            child: const Text('Edit'),
          );
    // (on a narrow screen, or with large text, there is no room for all three in a line: what was read goes under the other two)
    if (MediaQuery.sizeOf(context).width / MediaQuery.textScalerOf(context).scale(1) < 360) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: label), ?edit]),
        read,
      ]);
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [label, const SizedBox(width: Paper.gapM), Expanded(child: read), ?edit]);
  }
}

/// A picture of writing that was kept with an answer, on the white it was drawn on.
class InkPictureView extends StatelessWidget {
  final Uint8List png;

  const InkPictureView(this.png, {super.key});

  @override
  Widget build(BuildContext context) => Semantics(
        label: tr('What you wrote'),
        image: true,
        child: Container(
          constraints: const BoxConstraints(maxHeight: 200),
          decoration: BoxDecoration(border: Border.all(color: Theme.of(context).colorScheme.outlineVariant), borderRadius: BorderRadius.circular(Paper.radius)),
          clipBehavior: Clip.antiAlias,
          child: Image.memory(png, key: const ValueKey('ink-picture'), fit: BoxFit.contain, gaplessPlayback: true),
        ),
      );
}

/// The picture [id] that was kept with an answer, under "What you wrote"; nothing while it is not here (not yet come from another device).
class KeptInkPicture extends StatefulWidget {
  final CardRepository cards;
  final String id;

  const KeptInkPicture({super.key, required this.cards, required this.id});

  @override
  State<KeptInkPicture> createState() => _KeptInkPictureState();
}

class _KeptInkPictureState extends State<KeptInkPicture> {
  late Future<Uint8List?> _png = widget.cards.picture(widget.id);

  @override
  void didUpdateWidget(KeptInkPicture old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id) _png = widget.cards.picture(widget.id);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
        future: _png,
        builder: (context, shot) {
          final png = shot.data;
          if (png == null) return const SizedBox.shrink();
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('What you wrote', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
            const SizedBox(height: Paper.gapS),
            InkPictureView(png),
          ]);
        },
      );
}
