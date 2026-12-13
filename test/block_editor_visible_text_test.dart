import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/block_editor/block_editor.dart';
import 'package:notes/markdown/live_markdown.dart';

void main() {
  testWidgets('visibleText gives the lines on screen, and others after scrolling', (tester) async {
    final controller = LiveMarkdownController()..value = TextEditingValue(text: [for (var i = 0; i < 400; i++) 'Line number $i'].join('\n\n'));
    final focus = FocusNode();
    final scroll = ScrollController();
    addTearDown(() {
      scroll.dispose();
      focus.dispose();
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CustomScrollView(controller: scroll, slivers: [
          SliverToBoxAdapter(child: BlockEditor(controller: controller, focusNode: focus, style: documentTextStyle(16), width: 700)),
        ]),
      ),
    ));
    await tester.pump(const Duration(seconds: 1));
    final state = tester.state<BlockEditorState>(find.byType(BlockEditor));
    final top = state.visibleText()!;
    expect(top, contains('Line number 0'));
    expect(top, isNot(contains('Line number 300')));
    expect(top.length, lessThan(controller.text.length ~/ 4));

    scroll.jumpTo(scroll.position.maxScrollExtent / 2);
    await tester.pump(const Duration(seconds: 1));
    final middle = state.visibleText()!;
    expect(middle, isNot(contains('Line number 0\n')));
    expect(middle, contains('Line number 2'));
    expect(middle.length, lessThan(controller.text.length ~/ 3));
  });
}
