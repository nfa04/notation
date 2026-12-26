import 'package:flutter/material.dart';

import '../editor/rich_text_controller.dart';
import '../markdown/chat_markdown.dart';
import '../markdown/markdown_view.dart';

/// An answer of the assistant as the app draws a note: Markdown (bold, lists, headings, tables) and formulas, which models write as
/// `$x$`, `$$x$$`, `\(x\)` or `\[x\]`. The text can be selected and copied.
class ChatText extends StatefulWidget {
  final String text;
  final Color color;
  final double fontSize;

  /// Called with the target of a link in the text (`cite:2`).
  final ValueChanged<String>? onLink;
  /// What the menu of selected words offers; null: the usual one.
  final List<ContextMenuButtonItem> Function(String selected, VoidCallback hide)? menu;
  const ChatText(this.text, {super.key, required this.color, this.fontSize = 14, this.onLink, this.menu});

  @override
  State<ChatText> createState() => _ChatTextState();
}

class _ChatTextState extends State<ChatText> {
  final _controller = RichInlineTextController();

  @override
  void initState() {
    super.initState();
    _controller.text = chatMarkdown(widget.text);
  }

  @override
  void didUpdateWidget(ChatText old) {
    super.didUpdateWidget(old);
    // (an answer grows while it is written)
    if (old.text != widget.text) _controller.text = chatMarkdown(widget.text);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String _selected = '';

  @override
  Widget build(BuildContext context) => SelectionArea(
        onSelectionChanged: (content) => _selected = content?.plainText ?? '',
        contextMenuBuilder: (context, region) => widget.menu == null || _selected.trim().isEmpty
            ? AdaptiveTextSelectionToolbar.selectableRegion(selectableRegionState: region)
            : AdaptiveTextSelectionToolbar.buttonItems(anchors: region.contextMenuAnchors, buttonItems: widget.menu!(_selected, region.hideToolbar)),
        child: MarkdownView(controller: _controller, fontSize: widget.fontSize, textColor: widget.color, onLink: widget.onLink),
      );
}

