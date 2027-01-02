import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/editor/text_box_editing.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/rich_text.dart';
import 'package:notes/screens/text_box_controller.dart';
import 'package:notes/editor/text_chain.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 20 pixels a line of the source (what the tests' measuring says), nothing for no text.
double lines(TextBoxWidgetModel frame, String text, List<Object?> attributes) => text.isEmpty ? 0 : 20.0 * (text.split('\n').length);

TextBoxWidgetModel frame(String id, {String? chain, int order = 0, String text = '', double height = 76, int page = 0}) =>
    TextBoxWidgetModel(id: id, position: Offset(20, 20.0 + page), size: Size(300, height), initialText: text, chainId: chain, chainOrder: order);

/// Three frames of 3 lines each (a box has 16 pixels of padding) over three pages.
Map<int, List<TextBoxWidgetModel>> threeFrames(String text) => {
      0: [frame('a', chain: 'c', text: text)],
      1: [frame('b', chain: 'c', order: 1, page: 1)],
      2: [frame('c', chain: 'c', order: 2, page: 2)],
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(AppDatabase.initFfi);

  group('where the text is cut', () {
    double h(String text) => (text.isEmpty ? 0 : text.split('\n').length) * 20.0;
    List<ChainSlice> cut(String text, List<double> room) => splitChainText(text, room, (_, a, b) => h(text.substring(a, b)));

    test('at the end of the last line that fits; the last frame takes the rest', () {
      const text = 'one\ntwo\nthree\nfour\nfive\nsix\nseven';
      final slices = cut(text, [60, 60, double.infinity]);
      expect([for (final s in slices) text.substring(s.start, s.end)], ['one\ntwo\nthree', 'four\nfive\nsix', 'seven']);
    });

    test('text that fits goes into the first frame; the frames after it are empty', () {
      final slices = cut('one\ntwo', [60, 60, double.infinity]);
      expect(slices.map((s) => s.length), [7, 0, 0]);
    });

    test('a fenced block of code and the rows of a table are not torn apart while another place fits', () {
      const code = 'intro\n```\na\nb\n```\nafter';
      // (60 holds 3 lines: cutting inside the fence would be at 3 lines; the cut goes before it, after the intro)
      final slices = cut(code, [60, double.infinity]);
      expect(code.substring(slices[0].start, slices[0].end), 'intro');
      expect(code.substring(slices[1].start, slices[1].end), '```\na\nb\n```\nafter');
      const table = 'text\n| a | b |\n| - | - |\n| 1 | 2 |\nafter';
      final t = cut(table, [60, double.infinity]);
      expect(table.substring(t[0].start, t[0].end), 'text');
    });

    test('a block taller than a frame is cut inside after all, and a line taller than a frame at a space', () {
      const code = '```\na\nb\nc\nd\n```';
      final slices = cut(code, [60, double.infinity]);
      expect(slices[0].end, greaterThan(0));
      expect(slices[1].start, slices[0].end + 1);
      // one long line: the height of a line of text is made to depend on its length
      const long = 'aaa bbb ccc ddd';
      final byLength = splitChainText(long, [20, double.infinity], (_, a, b) => 20.0 * (((b - a) / 8).ceil().clamp(1, 99)));
      expect(long.substring(byLength[0].start, byLength[0].end), 'aaa bbb');
      expect(long.substring(byLength[1].start, byLength[1].end), 'ccc ddd');
    });

    test('there is always progress, even when nothing fits', () {
      final slices = cut('a b\nc', [1, 1, double.infinity]);
      expect(slices.last.end, 'a b\nc'.length);
      expect(slices.first.end, greaterThanOrEqualTo(0));
    });
  });

  group('the frames of a chain', () {
    late Map<int, List<TextBoxWidgetModel>> boxes;
    late TextBoxController controller;

    TextBoxController make() => TextBoxController(boxesOf: () => boxes, measure: (f, t, a) => lines(f, t, a));

    List<String> shown() => [for (final f in chainFrames(boxes, 'c')) f.slice.text];

    test('reflow: the text flows on when it grows and back when it shrinks', () {
      boxes = threeFrames('1\n2\n3\n4\n5');
      controller = make();
      controller.reflow('c');
      expect(shown(), ['1\n2\n3', '4\n5', '']);
      // grows
      boxes[0]![0].controller.text = '1\n2\n3\n4\n5\n6\n7\n8';
      controller.reflow('c');
      expect(shown(), ['1\n2\n3', '4\n5\n6', '7\n8']);
      // shrinks
      boxes[0]![0].controller.text = '1\n2';
      controller.reflow('c');
      expect(shown(), ['1\n2', '', '']);
      // a frame made taller takes more
      boxes[0]![0].controller.text = '1\n2\n3\n4\n5\n6';
      boxes[0]![0].size = const Size(300, 112); // (96 holds 4 lines)
      controller.reflow('c');
      expect(shown(), ['1\n2\n3\n4', '5\n6', '']);
    });

    test('editing a later frame changes the one text, and the parts are cut again', () {
      boxes = threeFrames('1\n2\n3\n4\n5\n6\n7\n8');
      controller = make();
      controller.reflow('c');
      final middle = boxes[1]![0];
      controller.followSlice(middle);
      middle.slice.text = '4\n5\nfive and a half\n6'; // (the part has 4 lines now: 3 stay, the 4th goes on)
      expect(boxes[0]![0].controller.text, '1\n2\n3\n4\n5\nfive and a half\n6\n7\n8');
      expect(shown(), ['1\n2\n3', '4\n5\nfive and a half', '6\n7\n8']);
      // nothing is stored in the later frames
      expect(boxes[1]![0].text, '');
      expect(boxes[2]![0].text, '');
    });

    test('formatting of the text is kept in the part it falls in', () {
      boxes = threeFrames('1\n2\n3\n4\n5');
      boxes[0]![0].controller.attributes.add(TextSpanAttribute(start: 6, end: 7, type: AttributeType.bold)); // the "4"
      controller = make();
      controller.reflow('c');
      expect(boxes[1]![0].slice.attributes.map((a) => (a.start, a.end)), [(0, 1)]);
      expect(boxes[0]![0].slice.attributes, isEmpty);
    });
  });

  group('kept and sent', () {
    test('a chain is saved and loaded with the order of its frames, the later frames without text', () async {
      final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      final id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.textBoxes[0] = [frame('a', chain: 'c', text: 'the whole text')];
      note.textBoxes[1] = [frame('b', chain: 'c', order: 1, page: 1)];
      note.textBoxes[2] = [frame('plain', text: 'alone')];
      await repo.saveNote(note);
      final back = (await repo.loadNote(id))!;
      expect(back.textBoxes[0]!.single.chainId, 'c');
      expect(back.textBoxes[0]!.single.chainOrder, 0);
      expect(back.textBoxes[0]!.single.text, 'the whole text');
      expect(back.textBoxes[1]!.single.chainId, 'c');
      expect(back.textBoxes[1]!.single.chainOrder, 1);
      expect(back.textBoxes[1]!.single.text, '');
      expect(back.textBoxes[2]!.single.chainId, isNull);
    });

    test('a chain survives a note file (.notation)', () {
      final n = NoteData(id: 'n');
      n.textBoxes[0] = [frame('a', chain: 'c', text: 'whole')];
      n.textBoxes[1] = [frame('b', chain: 'c', order: 1, page: 1)];
      final back = decodeNoteFile(encodeNoteFile(NoteFileParts(n, createdAt: DateTime(2026, 1, 2), updatedAt: DateTime(2026, 3, 4)))).note;
      expect([back.textBoxes[0]!.single.chainId, back.textBoxes[0]!.single.chainOrder], ['c', 0]);
      expect([back.textBoxes[1]!.single.chainId, back.textBoxes[1]!.single.chainOrder], ['c', 1]);
      expect(back.textBoxes[0]!.single.text, 'whole');
    });

    test('a chain goes to another device, and edits to it from both ends merge as one text', () {
      final a = NoteData(id: 'n'), b = NoteData(id: 'n');
      final ra = Replica('a'), rb = Replica('b');
      TextBoxWidgetModel make(String id) => TextBoxWidgetModel(id: id, position: Offset.zero);
      void send(Replica from, NoteData note, Replica to, NoteData into) {
        from.capture(note);
        for (final op in from.localChanges(note)) {
          to.apply(into, op, makeBox: make, saveImage: (id, bytes, ext) => '', onNoteField: (f, d) => Replica.applyNoteField(into, f, d));
        }
      }

      a.textBoxes[0] = [frame('x', chain: 'c', text: 'start middle end')];
      a.textBoxes[1] = [frame('y', chain: 'c', order: 1, page: 1)];
      send(ra, a, rb, b);
      expect(b.textBoxes[0]!.single.chainId, 'c');
      expect(b.textBoxes[1]!.single.chainId, 'c');
      expect(b.textBoxes[1]!.single.chainOrder, 1);
      expect(b.textBoxes[0]!.single.controller.text, 'start middle end');
      // both edit the one text at once
      a.textBoxes[0]!.single.controller.text = 'A start middle end';
      ra.capture(a);
      b.textBoxes[0]!.single.controller.text = 'start middle end B';
      rb.capture(b);
      final fromA = ra.localChanges(a), fromB = rb.localChanges(b);
      for (final op in fromB) {
        ra.apply(a, op, makeBox: make, saveImage: (id, bytes, ext) => '', onNoteField: (f, d) => Replica.applyNoteField(a, f, d));
      }
      for (final op in fromA) {
        rb.apply(b, op, makeBox: make, saveImage: (id, bytes, ext) => '', onNoteField: (f, d) => Replica.applyNoteField(b, f, d));
      }
      expect(a.textBoxes[0]!.single.controller.text, 'A start middle end B');
      expect(b.textBoxes[0]!.single.controller.text, 'A start middle end B');
      // the later frame still has no text of its own, nothing is doubled
      expect(a.textBoxes[1]!.single.text, '');
      expect(b.textBoxes[1]!.single.text, '');
    });
  });

  group('export', () {
    test('every frame is a box of its own with its part of the text, once, in order', () {
      final boxes = threeFrames('1\n2\n3\n4\n5\n6\n7');
      final controller = TextBoxController(boxesOf: () => boxes, measure: lines)..reflow('c');
      final out = boxesForExport(boxes, layouts: controller.layouts);
      expect([for (final p in [0, 1, 2]) out[p]!.single.text], ['1\n2\n3', '4\n5\n6', '7']);
      expect(out[0]!.single.chainId, isNull); // (plain boxes for the drawing)
      // the text, written out in order, is the text
      expect([for (final p in [0, 1, 2]) out[p]!.single.text].join('\n'), '1\n2\n3\n4\n5\n6\n7');
      // without a chain nothing is copied
      final plain = {0: [frame('p', text: 'x')]};
      expect(identical(boxesForExport(plain), plain), isTrue);
    });
  });
}
