import 'package:flutter/gestures.dart' show PointerDeviceKind, kPrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/block_editor/block_editor.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/ink/ink_recognizer.dart';
import 'package:notes/margin/margin_marks.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/style/stylus_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'question_mark_test.dart' show question, writtenWord;
import 'support/fake_model.dart';
import 'support/question_shapes.dart';

class _Reader extends InkRecognizer {
  @override
  Future<String> recognize(List<DrawingStroke> strokes) async => 'lambda equals 2 or 3';
  @override
  HandwritingStatus get status => HandwritingStatus.installed;
  @override
  double get progress => 0;
  @override
  String? get error => null;
  @override
  int get sizeMb => 1;
  @override
  Future<void> load() async {}
  @override
  Future<void> install() async {}
  @override
  Future<void> remove() async {}
}

/// A mark of a block of the written document, as a later provider would make one.
class _DocumentMark implements MarginProvider {
  @override
  String get kind => 'echo';
  @override
  bool get hasLens => false;
  @override
  List<LensItem> lens() => const [];
  @override
  List<MarginMark> marks() => [MarginMark(kind: kind, id: 'doc', docBlock: const DocBlock('here'), glyph: 'D', label: 'Document mark', body: (c, close) => const Text('document body'))];
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late String id;

  Future<void> open(WidgetTester tester, {bool on = true, bool ai = true, bool reader = true, List<DrawingStroke> strokes = const [], String? text}) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      await repo.settings.set('index_handwriting', '0');
      await repo.settings.set('pdf_handwriting_text', '0');
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      if (strokes.isNotEmpty) note.strokes[0] = [...strokes];
      if (text != null) note.documentText = text;
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(
      home: FixedPageNoteEditor(
        key: ValueKey(id),
        noteId: id,
        repository: repo,
        stylus: StylusSettings.inMemory(questionMark: on),
        handwriting: reader ? _Reader() : null,
        ai: ai ? AiService(providers: [FakeModel()]) : null,
      ),
    ));
    await settleEditor(tester);
    await tester.pump(const Duration(milliseconds: 200)); // (the margin is made a moment after the note is there)
    await tester.pump();
  }

  final mark = find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('margin-mark-question:'));

  testWidgets('a "?" written with the pen beside a block makes a mark, and the eraser takes it away', (tester) async {
    await open(tester, strokes: writtenWord(const Offset(150, 300)));
    await tester.ensureVisible(find.text('Draw'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle();
    expect(mark, findsNothing);

    final page = find.byKey(const ValueKey('page-0'));
    final scale = tester.getSize(page).width / 800;
    Offset at(Offset p) => tester.getTopLeft(page) + p * scale;
    var pointer = 10;
    Future<void> write(List<Offset> points, PointerDeviceKind kind) async {
      final p = pointer++;
      await tester.sendEventToBinding(PointerDownEvent(pointer: p, position: at(points.first), kind: kind, buttons: kPrimaryButton));
      for (final point in points.skip(1)) {
        await tester.sendEventToBinding(PointerMoveEvent(pointer: p, position: at(point), kind: kind, buttons: kPrimaryButton));
      }
      await tester.sendEventToBinding(PointerUpEvent(pointer: p, position: at(points.last), kind: kind));
      await tester.pump();
    }

    const from = Offset(500, 285);
    await write(place(curve(hooks['usual']!), at: from), PointerDeviceKind.stylus);
    await write(place(dotPath, at: from), PointerDeviceKind.stylus);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(mark, findsOneWidget);
    // beside the page, level with the "?"
    expect(tester.getTopLeft(mark).dx, greaterThan(tester.getTopRight(page).dx));
    expect(tester.getCenter(mark).dy, closeTo(at(const Offset(0, 305)).dy, 12));

    // the eraser end of the pen, down and up across the two strokes
    await write([for (var i = 0; i <= 12; i++) Offset(512, 270 + i * 6.0), for (var i = 12; i >= 0; i--) Offset(506, 270 + i * 6.0)], PointerDeviceKind.invertedStylus);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(mark, findsNothing);
    await closeEditor(tester);
  });

  testWidgets('with the setting off there is no mark', (tester) async {
    await open(tester, on: false, strokes: [...writtenWord(const Offset(150, 300)), ...question(const Offset(500, 285))]);
    expect(mark, findsNothing);
    await closeEditor(tester);
  });

  testWidgets('the "?" at the end of a sentence makes no mark', (tester) async {
    await open(tester, strokes: [...writtenWord(const Offset(150, 300)), ...question(const Offset(255, 293))]);
    expect(mark, findsNothing);
    await closeEditor(tester);
  });

  testWidgets('a tap on the mark opens the assistant with the writing beside it quoted', (tester) async {
    await open(tester, strokes: [...writtenWord(const Offset(150, 300)), ...question(const Offset(500, 285))]);
    expect(mark, findsOneWidget);
    await tester.tap(mark);
    for (var i = 0; i < 20 && find.byKey(const ValueKey('assistant-quote')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
    }
    expect(find.byKey(const ValueKey('assistant-quote')), findsOneWidget);
    expect(find.text('lambda equals 2 or 3'), findsOneWidget);
    await closeEditor(tester);
  });

  testWidgets('without an assistant the mark is there, and a tap says what is missing', (tester) async {
    await open(tester, ai: false, reader: false, strokes: question(const Offset(500, 285)));
    expect(mark, findsOneWidget);
    await tester.tap(mark);
    await tester.pumpAndSettle();
    expect(find.text('To ask about it, set up the AI in the settings.'), findsOneWidget);
    await closeEditor(tester);
  });

  testWidgets('a mark of a block of the written document stands at the block and follows scrolling and an edit above it', (tester) async {
    final lines = [for (var i = 0; i < 60; i++) i == 8 ? 'The marked paragraph ^here' : 'Paragraph $i'];
    await open(tester, text: lines.join('\n'));
    await tester.ensureVisible(find.text('Document'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Document'));
    await tester.pumpAndSettle();
    (tester.state(find.byType(FixedPageNoteEditor)) as dynamic).debugAddMarginProvider(_DocumentMark());
    await tester.pump();

    final doc = find.byKey(const ValueKey('margin-mark-doc'));
    final line = find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().startsWith('The marked paragraph'));
    void atTheLine() {
      expect(doc, findsOneWidget);
      final at = tester.getRect(line);
      expect(tester.getCenter(doc).dy, inInclusiveRange(at.top - 1, at.bottom + 1));
    }

    atTheLine();
    final before = tester.getCenter(doc).dy;

    final pages = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
    pages.jumpTo(pages.offset + 120);
    await tester.pumpAndSettle();
    expect(tester.getCenter(doc).dy, lessThan(before - 50));
    atTheLine();

    final scrolled = tester.getCenter(doc).dy;
    final controller = tester.widget<BlockEditor>(find.byType(BlockEditor)).controller;
    controller.value = TextEditingValue(text: 'Added above\nAnd this\n${controller.text}', selection: const TextSelection.collapsed(offset: 0));
    await tester.pumpAndSettle(); // (the lines are laid out, then the margin hears of it and draws itself again)
    expect(tester.getCenter(doc).dy, greaterThan(scrolled + 20));
    atTheLine();
    await closeEditor(tester);
  });
}
