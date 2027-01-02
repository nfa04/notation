import 'dart:ui';

import 'package:flutter/material.dart' show Colors;
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/export/export_scene.dart';
import 'package:notes/models/brush.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/markdown/live_markdown.dart';
import 'package:notation_content/models/layers.dart';
import 'package:notation_content/models/page_background.dart';

void main() {
  group('the tape as a line of the page', () {
    test('a new tape is an opaque closed rectangle of its own brush that nothing reads as writing', () {
      final t = newStudyTape(const Rect.fromLTWH(10, 20, 100, 30));
      expect(t.isTape, isTrue);
      expect(t.isPeeled, isFalse);
      expect(t.tapeArea, const Rect.fromLTWH(10, 20, 100, 30));
      expect(t.isClosed, isTrue);
      expect(t.color.a, 1);
      expect(Brushes.writes(t.brush), isFalse, reason: 'handwriting reading, maths checking and search skip it');
      expect(Brushes.writes(penBrushId), isTrue);
    });

    test('a tap toggles one tape, the topmost under the finger; hide all and show all work on every tape', () {
      final a = newStudyTape(const Rect.fromLTWH(0, 0, 100, 40));
      final b = newStudyTape(const Rect.fromLTWH(50, 0, 100, 40));
      final ink = DrawingStroke(color: Colors.black, width: 2, points: const [Offset(0, 0), Offset(300, 0)]);
      final all = [a, ink, b];
      expect(studyTapeAt(all, const Offset(70, 10)), same(b));
      expect(studyTapeAt(all, const Offset(10, 10)), same(a));
      expect(studyTapeAt(all, const Offset(200, 10)), isNull);
      expect(toggleStudyTape(b), isTrue);
      expect(b.isPeeled, isTrue);
      expect(toggleStudyTape(b), isFalse);
      expect(b.isPeeled, isFalse);

      expect(setStudyTapes(all, peeled: true), [a, b]);
      expect(a.isPeeled && b.isPeeled, isTrue);
      expect(setStudyTapes(all, peeled: true), isEmpty, reason: 'nothing left to peel');
      expect(setStudyTapes(all, peeled: false), [a, b]);
      expect(a.isPeeled || b.isPeeled, isFalse);
      expect(ink.isTape, isFalse);
    });

    test('a change of the tape counts as a change of the line (it is saved and sent)', () {
      final t = newStudyTape(const Rect.fromLTWH(0, 0, 50, 20));
      final before = t.stamp;
      toggleStudyTape(t);
      expect(t.stamp, isNot(before));
    });

    test('the tape is saved with the note and comes back as it was, peeled or not', () {
      final a = newStudyTape(const Rect.fromLTWH(10, 20, 100, 30), author: 'me');
      final b = newStudyTape(const Rect.fromLTWH(10, 80, 60, 30))..brush = tapePeeledBrushId;
      final back = decodeStrokes(encodeStrokes({0: [a, b]}));
      final tapes = back[0]!;
      expect(tapes.map((s) => s.id), [a.id, b.id]);
      expect(tapes[0].isTape && !tapes[0].isPeeled, isTrue);
      expect(tapes[1].isPeeled, isTrue);
      expect(tapes[0].tapeArea.size, a.tapeArea.size);
    });

    test('the tape is synced like any line: a peel on one device arrives on the other', () {
      NoteData note(String id) => NoteData(id: id);
      TextBoxWidgetModel makeBox(String id) => TextBoxWidgetModel(id: id, position: Offset.zero);
      void take(Replica r, NoteData n, Iterable<CollabOp> ops) {
        for (final op in ops) {
          r.apply(n, op, makeBox: makeBox, saveImage: (id, b, e) => '', onNoteField: (f, d) => Replica.applyNoteField(n, f, d));
        }
      }

      final an = note('n'), bn = note('n');
      final ar = Replica('a'), br = Replica('b');
      final tape = newStudyTape(const Rect.fromLTWH(10, 20, 100, 30), author: 'me');
      an.strokes[0] = [tape];
      take(br, bn, ar.localChanges(an));
      final there = bn.strokes[0]!.single;
      expect(there.id, tape.id);
      expect(there.isTape && !there.isPeeled, isTrue);
      expect(there.fill, isNotNull);

      toggleStudyTape(tape);
      take(br, bn, ar.localChanges(an));
      expect(bn.strokes[0]!.single.isPeeled, isTrue, reason: 'the peel went across');
    });
  });

  group('exports leave the tape out by default', () {
    final ink = DrawingStroke(color: Colors.black, width: 2, points: const [Offset(0, 0), Offset(300, 0)]);
    final on = newStudyTape(const Rect.fromLTWH(0, 0, 100, 40));
    final peeled = newStudyTape(const Rect.fromLTWH(0, 50, 100, 40))..brush = tapePeeledBrushId;
    final strokes = {0: [ink, on, peeled]};

    test('without the tape: only the writing is left', () {
      expect(withoutStudyTape(strokes)[0], [ink]);
    });

    test('with "include study tape" the tape that is on goes in, a peeled one does not (it hides nothing)', () {
      expect(withoutStudyTape(strokes, hidden: true)[0], [ink, on]);
    });

    test('a note with no tape is passed on as it is', () {
      final plain = {0: [ink]};
      expect(identical(withoutStudyTape(plain), plain), isTrue);
    });

    test('an export scene holds no tape unless asked', () {
      ExportScene scene(StudyTapeInExport tape) => _scene(strokes, tape);
      expect(scene(StudyTapeInExport.none).strokes[0], [ink]);
      expect(scene(StudyTapeInExport.hidden).strokes[0], [ink, on]);
    });
  });

  test('a tape over a taped part is a cover in parts of the picture: the cards are made from these', () {
    final tapes = [newStudyTape(const Rect.fromLTWH(50, 20, 100, 40)), newStudyTape(const Rect.fromLTWH(0, 100, 200, 50))];
    final covers = tapeCovers(tapes, const Rect.fromLTWH(0, 0, 200, 200));
    expect(covers, [
      [0.25, 0.1, 0.5, 0.2],
      [0.0, 0.5, 1.0, 0.25],
    ]);
  });
}

ExportScene _scene(Map<int, List<DrawingStroke>> strokes, StudyTapeInExport tape) => ExportScene(
      noteId: 'n',
      title: 't',
      isBlank: true,
      infinite: false,
      background: PageBackground.blank,
      layers: LayerStack.plain,
      paperWidth: 800,
      basePageHeight: 1000,
      marginLeft: 0,
      marginRight: 0,
      marginTop: 0,
      marginBottom: 0,
      document: LiveMarkdownController(),
      nativePages: const {},
      strokes: strokes,
      studyTape: tape,
      textBoxes: const {},
      highlights: const {},
      images: const {},
      totalPages: 0,
      pdf: null,
      pdfTable: null,
      pdfPath: null,
      pdfName: null,
      sensitivity: 0.6,
      pageHeight: (_) => 1000,
      shownHeightOf: (_) => null,
      inGutterOf: (_) => false,
      citationsOf: (_) => null,
      pagePng: (_) async => throw UnimplementedError(),
      host: () => null,
      noHostMessage: 'none',
    );
