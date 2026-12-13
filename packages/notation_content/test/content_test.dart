// These run on the plain Dart VM (`dart test`): the note content has to work without Flutter, for a server.
import 'dart:typed_data';

import 'package:notation_content/collab/replica.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/page_background.dart';
import 'package:notation_content/models/pdf_models.dart';
import 'package:notation_content/models/rich_text.dart';
import 'package:notation_content/ui_types.dart';
import 'package:test/test.dart';

DrawingStroke line(double y, {Color color = const Color(0xFF000000), int points = 5}) =>
    DrawingStroke(color: color, width: 2.5, points: [for (var i = 0; i < points; i++) Offset(10.0 + i * 5, y + i)]);

NoteData sample() {
  final box = TextBoxWidgetModel(id: 'b1', position: const Offset(40, 80), size: const Size(300, 120), initialText: 'Hello **world**', fontSize: 18);
  box.attributes.add(TextSpanAttribute(start: 0, end: 5, type: AttributeType.bold));
  final n = NoteData(id: 'n1', title: 'Lecture: Analysis', background: PageBackground.grid, documentText: '# Title\n\nSome text');
  n.strokes = {
    0: [line(10), line(50, color: const Color(0xFFFF0000))],
    2: [line(99, points: 40)],
  };
  n.textBoxes[1] = [box];
  n.highlights[0] = [PdfHighlight(rect: const Rect.fromLTRB(1, 2, 30, 40), color: const Color(0x66FFEB3B), commentBox: 'b1')];
  return n;
}

void main() {
  test('the types of dart:ui are the copies of this package', () {
    // (on the plain VM the conditional export hands out the pure ones: they have the `Color.from` of the new colour model)
    expect(const Color(0x80FF0000).a, closeTo(128 / 255, 1e-12));
    expect(const Offset(3, 4).distance, 5);
    expect(const Rect.fromLTRB(0, 0, 10, 20).center, const Offset(5, 10));
  });

  test('a note is written to a file and read back', () {
    final bytes = encodeNoteFile(NoteFileParts(sample(), createdAt: DateTime.utc(2026, 1, 2), updatedAt: DateTime.utc(2026, 3, 4)));
    expect(bytes.length, greaterThan(100));
    final back = decodeNoteFile(bytes);
    final n = back.note;
    expect(n.title, 'Lecture: Analysis');
    expect(n.background, PageBackground.grid);
    expect(n.documentText, '# Title\n\nSome text');
    expect(n.strokes[0]!.length, 2);
    expect(n.strokes[0]![1].color, const Color(0xFFFF0000));
    expect(n.strokes[2]!.single.points.length, 40);
    expect(n.textBoxes[1]!.single.text, 'Hello **world**');
    expect(n.textBoxes[1]!.single.attributes.single.type, AttributeType.bold);
    expect(n.highlights[0]!.single.rect, const Rect.fromLTRB(1, 2, 30, 40));
    expect(n.highlights[0]!.single.color, const Color(0x66FFEB3B));
    expect(back.createdAt!.toUtc(), DateTime.utc(2026, 1, 2));
  });

  test('a file that is not a note is refused with the note file error', () {
    expect(() => decodeNoteFile(Uint8List.fromList([1, 2, 3, 4])), throwsA(isA<NoteFileException>()));
  });

  test('what one replica did to a note arrives in another and the two agree', () {
    final a = NoteData(id: 'n'), b = NoteData(id: 'n');
    final ra = Replica('a'), rb = Replica('b');
    a.strokes[0] = [line(10), line(20)];
    final ops = ra.localChanges(a);
    expect(ops, isNotEmpty);
    for (final op in ops) {
      final ok = rb.apply(
        b,
        op,
        makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
        saveImage: (id, bytes, ext) => '$id.$ext',
        onNoteField: (field, data) => Replica.applyNoteField(b, field, data),
      );
      expect(ok, isTrue);
    }
    expect(b.strokes[0]!.map((s) => s.id), a.strokes[0]!.map((s) => s.id));
    expect(b.strokes[0]!.first.points, a.strokes[0]!.first.points);
    // nothing new happened: nothing to send
    expect(ra.localChanges(a), isEmpty);
    // a stroke removed on one side goes from the other
    final gone = a.strokes[0]!.removeAt(0);
    for (final op in ra.localChanges(a)) {
      rb.apply(b,
          op,
          makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
          saveImage: (id, bytes, ext) => '$id.$ext',
          onNoteField: (field, data) => Replica.applyNoteField(b, field, data));
    }
    expect(b.strokes[0]!.map((s) => s.id), isNot(contains(gone.id)));
    expect(b.strokes[0]!.length, 1);
  });
}
