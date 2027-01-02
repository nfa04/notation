import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/connector.dart';
import 'package:notes/screens/dashboard_view.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/folder_view.dart';
import 'package:notes/screens/graph_view.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'fact_writer_fake.dart';

/// What a screen reader gets of the surfaces that are painted by hand: a page of the editor (its number, its lines and its text), what
/// is selected on it (kind and place, announced when it changes), its connectors, the nodes of a graph, and that nothing that can be
/// tapped on the main screens is left without a name.
void main() {
  setUpAll(AppDatabase.initFfi);

  DrawingStroke line(double x, double y) => DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i < 20; i++) Offset(x + i * 4, y + (i.isEven ? 0 : 10))]);

  /// The semantics nodes below [from] (the whole tree when null), parents first.
  Iterable<SemanticsNode> walk(SemanticsNode from) sync* {
    yield from;
    final children = <SemanticsNode>[];
    from.visitChildren((c) {
      children.add(c);
      return true;
    });
    for (final c in children) {
      yield* walk(c);
    }
  }

  // ignore: deprecated_member_use
  Iterable<SemanticsNode> allNodes(WidgetTester tester) => walk(tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!);

  Iterable<SemanticsNode> withLabel(WidgetTester tester, Pattern label) => allNodes(tester).where((n) => n.label.contains(label));

  Future<(NoteRepository, String)> openEditor(WidgetTester tester, {void Function(dynamic note)? fill}) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.strokes[0] = [line(100, 200), line(100, 350), line(100, 500)];
      note.textBoxes[0] = [
        TextBoxWidgetModel(id: 'A', position: const Offset(450, 100), size: const Size(200, 0), initialText: 'Start here'),
        TextBoxWidgetModel(id: 'B', position: const Offset(450, 400), size: const Size(200, 0), initialText: 'The end'),
      ];
      note.strokes[0]!.add(DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i < 12; i++) Offset(300.0 + i * 10, 250)], link: StrokeLink(from: LinkEnd.to('A'), to: LinkEnd.to('B'))));
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await settleEditor(tester);
    return (repo, id);
  }

  testWidgets('a page says its number, its strokes and its text', (tester) async {
    final handle = tester.ensureSemantics();
    await openEditor(tester);
    final page = withLabel(tester, 'Page 1,').toList();
    expect(page, hasLength(1));
    expect(page.single.label, 'Page 1, 4 strokes, text: Start here The end');
    await closeEditor(tester);
    handle.dispose();
  });

  testWidgets('the text of a page is cut short, and nothing is read for it', (tester) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.textBoxes[0] = [TextBoxWidgetModel(id: 'long', position: const Offset(100, 100), size: const Size(300, 0), initialText: List.filled(200, 'word').join(' '))];
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await settleEditor(tester);
    final label = withLabel(tester, 'Page 1,').single.label;
    expect(label, startsWith('Page 1, 0 strokes, text: word word'));
    expect(label, endsWith('...'));
    expect(label.length, lessThan(340));
    await closeEditor(tester);
    handle.dispose();
  });

  testWidgets('a selection is announced with its kind and where it is on the page', (tester) async {
    final handle = tester.ensureSemantics();
    await openEditor(tester);
    expect(withLabel(tester, 'Selected'), isEmpty);
    // the picking mode: a tap on a drawing picks it
    final pageTop = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(pageTop + const Offset(110, 205));
    await tester.pump(const Duration(milliseconds: 100));
    var selected = withLabel(tester, 'Selected').toList();
    if (selected.isEmpty) {
      // (the pen is the tool to start with: the arrow picks)
      await tester.tap(find.text('Select'));
      await tester.pumpAndSettle();
      await tester.tapAt(pageTop + const Offset(110, 205));
      await tester.pump(const Duration(milliseconds: 100));
      selected = withLabel(tester, 'Selected').toList();
    }
    expect(selected, hasLength(1));
    expect(selected.single.label, 'Selected drawing, top left of page 1');
    expect(selected.single.getSemanticsData().flagsCollection.isLiveRegion, isTrue, reason: 'a change is announced');
    // a tap on nothing lets go of it, and the live region is gone
    await tester.tapAt(pageTop + const Offset(700, 850));
    await tester.pump(const Duration(milliseconds: 100));
    expect(withLabel(tester, 'Selected'), isEmpty);
    // and it can be picked again
    await tester.pump(const Duration(seconds: 1));
    await tester.tapAt(pageTop + const Offset(110, 205));
    await tester.pump(const Duration(milliseconds: 100));
    expect(withLabel(tester, 'Selected drawing'), hasLength(1));
    await closeEditor(tester);
    handle.dispose();
  });

  testWidgets('the label of a page follows what is typed in a text box', (tester) async {
    final handle = tester.ensureSemantics();
    await openEditor(tester);
    expect(withLabel(tester, 'Page 1,').single.label, contains('Start here'));
    // a tap on a box opens it for writing
    final pageTop = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(pageTop + const Offset(470, 112));
    await tester.pumpAndSettle();
    final box = find.byType(EditableText).first;
    await tester.enterText(box, 'Something else');
    await tester.pump(const Duration(milliseconds: 100));
    final label = withLabel(tester, 'Page 1,').single.label;
    expect(label, contains('Something else'));
    expect(label, isNot(contains('Start here')));
    await closeEditor(tester);
    handle.dispose();
  });

  testWidgets('a connector tells what it joins', (tester) async {
    final handle = tester.ensureSemantics();
    await openEditor(tester);
    expect(withLabel(tester, 'Connector from').single.label, 'Connector from Start here to The end');
    await closeEditor(tester);
    handle.dispose();
  });

  testWidgets('a graph is a list of its nodes, each with its links, and a tap by a screen reader opens it', (tester) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late GraphService service;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      Future<void> make(String title, List<String> boxes) async {
        final id = await repo.createNote(title: title);
        final n = (await repo.loadNote(id))!;
        n.textBoxes[0] = [for (var i = 0; i < boxes.length; i++) TextBoxWidgetModel(id: '$title$i', position: Offset(10, 10.0 + i * 60), initialText: boxes[i])];
        await repo.saveNote(n);
      }

      await make('Biology', [
        'Mitochondria produce the energy of the cell and make ATP molecules for the cell.',
        'The cell nucleus holds the DNA and controls the cell activity of the organism.',
        'Ribosomes in the cell build proteins from the instructions of the DNA in the nucleus.',
      ]);
      await make('Contract law', [
        'An offer and its acceptance form a contract between the two parties of the contract.',
        'Consideration is needed to make the contract binding for both parties in contract law.',
        'A breach of contract gives the other party the right to damages under contract law.',
      ]);
      service = GraphService(repo, ai: factWriterService());
    });
    await tester.pumpWidget(MaterialApp(home: GraphView(service: service, onOpen: (id, page) {})));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('graph-generate')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('graph-create-go')));
    for (var i = 0; i < 40 && find.byKey(const ValueKey('graph-canvas')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    await tester.pump();
    await tester.pump(const Duration(seconds: 1)); // (the dialog that made it is gone, and what is under it is there for a screen reader again)
    final list = withLabel(tester, RegExp(r'^Graph, \d+ nodes?$')).toList();
    expect(list, hasLength(1));
    expect(list.single.getSemanticsData().role, SemanticsRole.list);
    final items = allNodes(tester).where((n) => n.getSemanticsData().role == SemanticsRole.listItem).toList();
    expect(items.length, greaterThanOrEqualTo(6));
    for (final item in items) {
      expect(item.label, matches(RegExp(r', \d+ links?$')));
      expect(item.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    }
    expect(find.byKey(const ValueKey('graph-details')), findsNothing);
    tester.semantics.tap(find.semantics.byLabel(RegExp(r', \d+ links?$')).first);
    await tester.pump();
    expect(find.byKey(const ValueKey('graph-details')), findsOneWidget, reason: 'it opens as a tap on it does');
    handle.dispose();
  });

  testWidgets('nothing that can be tapped on the dashboard, the folder view or the editor is without a name', (tester) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      await repo.createNote(title: 'Lecture 1');
      await repo.createNote(title: 'Lecture 2');
    });
    Future<void> settle() async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(MaterialApp(home: DashboardView(repository: repo, onOpenNote: (_) {}, onJoinSession: () {})));
    await settle();
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

    await tester.pumpWidget(MaterialApp(home: FolderView(repository: repo, onOpenNote: (_) {})));
    await settle();
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

    late String id;
    await tester.runAsync(() async => id = await repo.createNote(title: 'Editor note'));
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await settleEditor(tester);
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await closeEditor(tester);
    handle.dispose();
  });
}
