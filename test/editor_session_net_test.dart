import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/mcp/agent_editable.dart';
import 'package:notes/models/editor_handles.dart';
import 'package:notes/style/stylus_settings.dart';
import 'package:notes/painters/canvas_painters.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'support/note_shape.dart';

/// What the editor does with a change, kept as it is while the state behind it is moved into classes of its own: every kind of change
/// is taken back and done again exactly, and each of those reaches the database by itself (nothing here asks for a save). And erasing a
/// line builds nothing but the lines of the page.
void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late String id;

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote(title: 'Net');
      await repo.settings.set('draw_bar_more', '1'); // (symmetry and clearing the page are folded away by default)
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, stylus: StylusSettings.inMemory())));
    await settleEditor(tester);
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));
  }

  Map<String, Object?> shown(WidgetTester tester) => noteShape((tester.state<State>(find.byType(FixedPageNoteEditor)) as dynamic).debugSnapshot());

  Offset onPage(WidgetTester tester, double x, double y, [int page = 0]) => tester.getTopLeft(find.byKey(ValueKey('page-$page'))) + Offset(x, y);

  Future<void> pen(WidgetTester tester, List<Offset> way, {PointerDeviceKind kind = PointerDeviceKind.stylus}) async {
    await tester.sendEventToBinding(PointerDownEvent(pointer: 9, position: way.first, kind: kind, buttons: kPrimaryButton));
    await tester.pump();
    for (var i = 1; i < way.length; i++) {
      for (var k = 1; k <= 8; k++) {
        await tester.sendEventToBinding(PointerMoveEvent(pointer: 9, position: Offset.lerp(way[i - 1], way[i], k / 8)!, kind: kind, buttons: kPrimaryButton));
        await tester.pump(const Duration(milliseconds: 8));
      }
    }
    await tester.sendEventToBinding(PointerUpEvent(pointer: 9, position: way.last, kind: kind));
    await tester.pump();
  }

  Future<void> tapOn(WidgetTester tester, Finder item) async {
    await tester.ensureVisible(item.first);
    await tester.pumpAndSettle();
    await tester.tap(item.first);
    await tester.pumpAndSettle();
  }

  /// The database comes to hold [wanted] without being asked to.
  Future<void> saved(WidgetTester tester, Map<String, Object?> wanted, String after) async {
    Set<String> differences = {'never looked'};
    for (var i = 0; i < 40 && differences.isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      final note = await tester.runAsync(() => repo.loadNote(id));
      differences = shapeDifferences(noteShape(note!), wanted);
    }
    expect(differences, isEmpty, reason: 'not saved after $after');
  }

  /// [act] changes the note; it is saved, taken back exactly, saved, done again exactly and saved.
  Future<void> change(WidgetTester tester, String name, Future<void> Function() act) async {
    final before = shown(tester);
    await act();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 700)); // (what is not a line becomes a step a moment later)
    final after = shown(tester);
    expect(shapeDifferences(before, after), isNotEmpty, reason: '$name changed nothing');
    await saved(tester, after, name);
    await tapOn(tester, find.byKey(const ValueKey('undo-any')));
    expect(shapeDifferences(shown(tester), before), isEmpty, reason: 'taking back: $name');
    await saved(tester, before, 'taking back $name');
    await tapOn(tester, find.byKey(const ValueKey('redo-any')));
    expect(shapeDifferences(shown(tester), after), isEmpty, reason: 'doing again: $name');
    await saved(tester, after, 'doing again $name');
  }

  testWidgets('each kind of change is taken back and done again exactly, and saved each time', (tester) async {
    await open(tester);
    await change(tester, 'a line', () => pen(tester, [onPage(tester, 100, 200), onPage(tester, 300, 260)]));
    await change(tester, 'a dot', () => pen(tester, [onPage(tester, 500, 200)]));
    await change(tester, 'a line that changes nothing else (quiet)', () => pen(tester, [onPage(tester, 100, 400), onPage(tester, 300, 460)]));
    await change(tester, 'erasing a line', () => pen(tester, [onPage(tester, 200, 370), onPage(tester, 200, 490)], kind: PointerDeviceKind.invertedStylus));

    await tapOn(tester, find.byKey(const ValueKey('symmetry-picker')));
    await tapOn(tester, find.byKey(const ValueKey('symmetry-leftRight')));
    await change(tester, 'a line and its mirror image', () => pen(tester, [onPage(tester, 120, 600), onPage(tester, 220, 660)]));
    await tapOn(tester, find.byKey(const ValueKey('symmetry-picker')));
    await tapOn(tester, find.byKey(const ValueKey('symmetry-off')));

    await tapOn(tester, find.byIcon(Symbols.gesture));
    await pen(tester, [onPage(tester, 60, 160), onPage(tester, 360, 160), onPage(tester, 360, 300), onPage(tester, 60, 300), onPage(tester, 60, 160)]);
    await tester.pumpAndSettle();
    await change(tester, 'moving a selection to the next page', () => pen(tester, [onPage(tester, 200, 230), onPage(tester, 200, 330, 1)]));
    await tapOn(tester, find.byIcon(Symbols.gesture));

    await change(tester, 'another title', () async => (tester.state<State>(find.byType(FixedPageNoteEditor)) as TitleSetter).setNoteTitle('Another title'));
    await change(tester, 'text from the assistant', () async {
      final editor = tester.state<State>(find.byType(FixedPageNoteEditor)) as AgentEditable;
      editor.agentApi.insertText('Written by the assistant.').ignore();
      await letRead(tester, 800);
    });
    await change(tester, 'clearing the page', () => tapOn(tester, find.byKey(const ValueKey('clear-page'))));

    await pen(tester, [onPage(tester, 100, 900), onPage(tester, 400, 900)]);
    await tester.pumpAndSettle();
    await tapOn(tester, find.byIcon(Symbols.auto_fix_normal));
    await tapOn(tester, find.byKey(const ValueKey('stroke-size')));
    await tapOn(tester, find.byKey(const ValueKey('erase-partly')));
    await change(tester, 'erasing part of a line', () => pen(tester, [onPage(tester, 250, 870), onPage(tester, 250, 930)], kind: PointerDeviceKind.mouse));
    await closeEditor(tester);
  });

  testWidgets('erasing a line builds nothing but the lines of the page', (tester) async {
    await open(tester);
    await pen(tester, [onPage(tester, 100, 200), onPage(tester, 300, 260)]);
    await pen(tester, [onPage(tester, 100, 400), onPage(tester, 300, 460)]);
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));
    final bar = tester.widget(find.byType(AppBar));
    final layer = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is InkLayerPainter);
    final painter = tester.widget<CustomPaint>(layer.first).painter;
    await pen(tester, [onPage(tester, 200, 370), onPage(tester, 200, 490)], kind: PointerDeviceKind.invertedStylus);
    await tester.pump();
    expect((tester.widget<CustomPaint>(layer.first).painter! as InkLayerPainter).strokes, hasLength(1));
    expect(identical(tester.widget<CustomPaint>(layer.first).painter, painter), isFalse);
    expect(identical(tester.widget(find.byType(AppBar)), bar), isTrue, reason: 'the editor was built for erasing a line');
    await tester.pump(const Duration(seconds: 1));
    await closeEditor(tester);
  });
}
