import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/models/brush.dart';
import 'package:notes/screens/tool_controller.dart';

void main() {
  group('ToolController', () {
    test('a value that is set tells the listeners once, the same value tells nobody', () {
      final c = ToolController();
      var told = 0;
      c.addListener(() => told++);
      c.penColor = const Color(0xFFFF0000);
      c.penColor = const Color(0xFFFF0000);
      c.strokeWidth = 6;
      c.strokeWidth = 6;
      expect((c.penColor, c.strokeWidth, told), (const Color(0xFFFF0000), 6.0, 2));
    });

    test('the width in use is the highlighter\'s while it highlights', () {
      final c = ToolController();
      c.widthInUse = 4;
      expect((c.strokeWidth, c.highlighterWidth), (4.0, 18.0));
      c.toggleHighlighter();
      expect(c.highlighter, isTrue);
      c.widthInUse = 40;
      expect((c.strokeWidth, c.highlighterWidth, c.widthInUse), (4.0, 40.0, 40.0));
    });

    test('the tools exclude each other and a change is one announcement', () {
      final c = ToolController();
      var told = 0;
      c.addListener(() => told++);
      c.useBrush('roller');
      expect((c.brush, told), ('roller', 1));
      c.toggleEraser();
      expect((c.erasing, c.lassoing, c.highlighter, c.brush, c.drawing, told), (true, false, false, penBrushId, false, 2));
      c.toggleLasso();
      expect((c.erasing, c.lassoing, told), (false, true, 3));
      c.toggleHighlighter();
      expect((c.lassoing, c.highlighter, told), (false, true, 4));
      c.useColor(const Color(0xFF00FF00));
      expect((c.highlighter, c.penColor, told), (true, const Color(0xFF00FF00), 5));
      c.choose(erase: true);
      expect((c.erasing, c.highlighter, told), (true, false, 6));
      c.useColor(const Color(0xFF0000FF));
      expect((c.drawing, told), (true, 7));
    });

    test('a batch tells the listeners once, or not at all when nothing changed', () {
      final c = ToolController();
      var told = 0;
      c.addListener(() => told++);
      c.batch(() {
        c.penColor = const Color(0xFF123456);
        c.strokeWidth = 9;
        c.erasing = true;
      });
      expect(told, 1);
      c.batch(() => c.strokeWidth = 9);
      expect(told, 1);
    });

    test('choosing the plain pen puts the brush back', () {
      final c = ToolController()..useBrush('roller');
      c.choose();
      expect((c.brush, c.erasing, c.lassoing, c.highlighter), (penBrushId, false, false, false));
    });
  });
}
