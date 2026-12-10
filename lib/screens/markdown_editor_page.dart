import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart' hide Text;

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/platform_dialog.dart';
import 'study_card.dart';

/// A full page to write Markdown (with `$formulas$`) and see it as it will look. The answer is the text, or null when it was left
/// without saving. With [asPoints] each line is a point.
Future<String?> editMarkdown(BuildContext context, {required String title, String initial = '', String? help, bool allowEmpty = false, bool asPoints = false}) =>
    Navigator.of(context).push(MaterialPageRoute<String>(
      fullscreenDialog: true,
      builder: (_) => _MarkdownEditorPage(title: title, initial: initial, help: help, allowEmpty: allowEmpty, asPoints: asPoints),
    ));

/// The lines of [text] as points: one each, without the mark of a list in front.
List<String> pointsOf(String text) => [
      for (final l in text.split('\n'))
        if (l.replaceFirst(RegExp(r'^\s*([-*•]\s+|\d+[.)]\s+)'), '').trim() case final p when p.isNotEmpty) p,
    ];

/// Asks before a text the person wrote or changed is thrown away; true: go on.
Future<bool> confirmReplaceOwn(BuildContext context, {required String title, required String action}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text.verbatim(title),
        content: Text('You wrote or changed this text yourself.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancel')),
          FilledButton(key: const ValueKey('own-text-confirm'), onPressed: () => Navigator.pop(context, true), child: Text.verbatim(action)),
        ],
      ),
    ) ??
    false;

class _MarkdownEditorPage extends StatefulWidget {
  final String title, initial;
  final String? help;
  final bool allowEmpty, asPoints;
  const _MarkdownEditorPage({required this.title, required this.initial, this.help, required this.allowEmpty, required this.asPoints});

  @override
  State<_MarkdownEditorPage> createState() => _MarkdownEditorPageState();
}

class _MarkdownEditorPageState extends State<_MarkdownEditorPage> {
  late final _text = TextEditingController(text: widget.initial)..addListener(() => setState(() {}));

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _leave() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text('Discard your changes?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancel')),
          FilledButton(key: const ValueKey('markdown-discard'), onPressed: () => Navigator.pop(context, true), child: Text('Discard')),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final field = TextField(
      key: const ValueKey('markdown-field'),
      controller: _text,
      expands: true,
      maxLines: null,
      minLines: null,
      autofocus: true,
      textAlignVertical: TextAlignVertical.top,
      keyboardType: TextInputType.multiline,
      decoration: InputDecoration(border: InputBorder.none, contentPadding: const EdgeInsets.all(16), hintText: widget.help ?? tr(r'Markdown, with formulas between $ signs.'), hintMaxLines: 12),
    );
    final preview = SingleChildScrollView(
      key: const ValueKey('markdown-preview'),
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Preview', style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.outline)),
        const SizedBox(height: 4),
        if (widget.asPoints)
          for (final p in pointsOf(_text.text))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(padding: const EdgeInsetsDirectional.only(end: 8), child: Text.verbatim('•')),
                Expanded(child: WrittenText(p, selectable: false)),
              ]),
            )
        else
          WrittenText(_text.text, selectable: false),
      ]),
    );
    return PopScope(
      canPop: _text.text == widget.initial,
      onPopInvokedWithResult: (done, result) {
        if (!done) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(key: const ValueKey('markdown-close'), tooltip: tr('Close'), icon: const Icon(Symbols.close), onPressed: () => Navigator.maybePop(context)),
          title: Text.verbatim(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: FilledButton(
                key: const ValueKey('markdown-save'),
                onPressed: widget.allowEmpty || _text.text.trim().isNotEmpty ? () => Navigator.pop(context, _text.text.trim()) : null,
                child: Text('Save'),
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: LayoutBuilder(builder: (context, box) {
            final wide = box.maxWidth >= 700;
            return Flex(direction: wide ? Axis.horizontal : Axis.vertical, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Expanded(child: field),
              wide ? const VerticalDivider(width: 1) : const Divider(height: 1),
              Expanded(child: preview),
            ]);
          }),
        ),
      ),
    );
  }
}

/// A text as it was written: plain text as it is, Markdown (with formulas) drawn as in a note.
class WrittenText extends StatelessWidget {
  final String text;
  final bool selectable;
  const WrittenText(this.text, {super.key, this.selectable = true});

  @override
  Widget build(BuildContext context) {
    if (!looksLikeMarkdown(text)) return selectable ? SelectableText(text) : Text.verbatim(text);
    final face = Align(alignment: AlignmentDirectional.topStart, child: CardFaceText(text, color: Theme.of(context).colorScheme.onSurface, fontSize: 16));
    return selectable ? SelectionArea(child: face) : face;
  }
}
