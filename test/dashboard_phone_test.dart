import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/dashboard_view.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  Future<NoteRepository> open(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      for (final n in await repo.listNotes()) {
        await repo.deleteNote(n.id);
      }
      for (var i = 0; i < 6; i++) {
        await repo.createNote(title: 'Note $i');
      }
    });
    await tester.pumpWidget(MaterialApp(home: DashboardView(repository: repo, onOpenNote: (_) {}, onJoinSession: () {})));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    return repo;
  }

  testWidgets('on a phone the actions are in a menu, two cards sit side by side and one button is at the foot', (tester) async {
    await open(tester, const Size(390, 844));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('select-notes')), findsNothing, reason: 'it is in the menu');
    expect(find.byKey(const ValueKey('dashboard-more')), findsOneWidget);
    expect(find.byKey(const ValueKey('new-from-pdf')), findsOneWidget, reason: 'a PDF has its own button beside New Note');
    expect(find.byKey(const ValueKey('new-note')), findsOneWidget);
    // the bar's buttons stay clear of the menu button the shell puts over the top left corner (56 px)
    expect(tester.getTopLeft(find.byKey(const ValueKey('dashboard-more'))).dx, greaterThan(56));
    final cards = find.byType(Card);
    expect(tester.getTopLeft(cards.at(0)).dy, tester.getTopLeft(cards.at(1)).dy, reason: 'two cards in a row');
    expect(tester.getSize(cards.at(0)).width, lessThan(200));

    await tester.tap(find.byKey(const ValueKey('dashboard-more')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-select-notes')), findsOneWidget);
    expect(find.byKey(const ValueKey('menu-join-session')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('menu-select-notes')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('dashboard-more')), findsNothing, reason: 'selecting notes has its own bar');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('on a phone the buttons cover no note, and the star is off the part of the page where a heading is', (tester) async {
    await open(tester, const Size(390, 844));
    final strip = tester.getRect(find.byKey(const ValueKey('new-note-strip')));
    expect(tester.getRect(find.byType(CustomScrollView)).bottom, lessThanOrEqualTo(strip.top), reason: 'the list ends where the buttons begin');
    for (final key in ['new-note', 'new-from-pdf', 'new-note-more']) {
      final button = tester.getRect(find.byKey(ValueKey(key)));
      expect(strip.expandToInclude(button), strip, reason: key);
    }
    final page = tester.getRect(find.byType(Card).first);
    final star = tester.getRect(find.descendant(of: find.byType(Card).first, matching: find.byWidgetPredicate((w) => w is IconButton && '${w.key}'.contains('star-'))));
    expect(star.top, greaterThan(page.center.dy));
    expect(star.width, greaterThanOrEqualTo(44));
    // large text on a narrow phone: nothing runs over
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.physicalSize = const Size(320, 640) * 3;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('on a wide screen the bar holds one More menu, and New Note has the other ways to start one', (tester) async {
    await open(tester, const Size(1200, 900));
    expect(find.byKey(const ValueKey('dashboard-more')), findsOneWidget);
    expect(find.byKey(const ValueKey('select-notes')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('dashboard-more')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-select-notes')), findsOneWidget);
    expect(find.byKey(const ValueKey('menu-join-session')), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('new-note-more')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('new-from-pdf')), findsOneWidget, reason: 'beside New Note, not in its menu');
    expect(find.byKey(const ValueKey('make-new-from-pdf')), findsNothing);
    expect(find.byKey(const ValueKey('make-import-from-apps')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('with no notes the page says where to start, and the first button makes a note', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    String? opened;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      for (final n in await repo.listNotes()) {
        await repo.deleteNote(n.id);
      }
    });
    await tester.pumpWidget(MaterialApp(home: DashboardView(repository: repo, onOpenNote: (id) => opened = id)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(find.text('No notes yet'), findsOneWidget);
    expect(find.text('Welcome back'), findsNothing);
    expect(find.byKey(const ValueKey('new-note')), findsNothing, reason: 'the box has the button, not a second one at the foot');
    await tester.tap(find.byKey(const ValueKey('empty-new-note')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(opened, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });
}
