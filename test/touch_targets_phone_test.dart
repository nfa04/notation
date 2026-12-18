import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/dashboard_view.dart';
import 'package:notes/screens/phone_nav_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Every tappable thing on screen that is smaller than a finger needs (44 x 44), by what it is. Buttons, chips, list rows and ink wells
/// with a tap are counted; what is off screen is not.
List<String> smallTargets(WidgetTester tester, Size size) {
  final small = <String>[];
  bool tappable(Widget w) =>
      w is IconButton || w is PopupMenuButton || w is ButtonStyleButton || w is FilterChip || w is ActionChip || w is ChoiceChip || w is ListTile && w.onTap != null || w is InkWell && w.onTap != null;
  final seen = <RenderObject>{};
  for (final e in find.byWidgetPredicate(tappable).evaluate()) {
    final box = e.renderObject;
    if (box is! RenderBox || !box.hasSize || !seen.add(box)) continue;
    // (an ink well inside a button or a list row is the same target as the button)
    var inside = false;
    e.visitAncestorElements((a) {
      if (a.widget != e.widget && tappable(a.widget) && e.widget is InkWell) inside = true;
      return !inside;
    });
    if (inside) continue;
    final r = box.localToGlobal(Offset.zero) & box.size;
    if (r.bottom <= 0 || r.top >= size.height || r.right <= 0 || r.left >= size.width) continue;
    if (box.size.width < 43.9 || box.size.height < 43.9) small.add('${e.widget.runtimeType} ${box.size.width.round()}x${box.size.height.round()} at ${r.topLeft}');
  }
  return small;
}

void main() {
  setUpAll(AppDatabase.initFfi);
  const phone = Size(390, 844);

  Future<NoteRepository> open(WidgetTester tester, Widget Function(NoteRepository) home) async {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      for (var i = 0; i < 6; i++) {
        await repo.createNote(title: 'Note $i');
      }
    });
    await tester.pumpWidget(MaterialApp(home: home(repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    return repo;
  }

  testWidgets('the check finds a button that is too small', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Align(alignment: Alignment.topLeft, child: IconButton(visualDensity: VisualDensity.compact, padding: EdgeInsets.zero, constraints: const BoxConstraints(), icon: const Icon(Icons.add), onPressed: () {})))));
    expect(smallTargets(tester, const Size(800, 600)), hasLength(1));
  });

  testWidgets('the dashboard on a phone has no target smaller than 44 px', (tester) async {
    await open(tester, (repo) => DashboardView(repository: repo, onOpenNote: (_) {}, onJoinSession: () {}));
    expect(smallTargets(tester, phone), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the choice of the bar at the foot of a phone has no target smaller than 44 px', (tester) async {
    await open(tester, (repo) => Scaffold(body: PhoneNavSettings(settings: repo.settings)));
    expect(smallTargets(tester, phone), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the bar at the foot of a phone has destinations of 44 px or more', (tester) async {
    await open(
      tester,
      (repo) => Scaffold(
        bottomNavigationBar: NavigationBar(destinations: [for (final i in defaultPhoneNav) NavigationDestination(icon: Icon(phoneNavChoices[i]!.icon), label: phoneNavChoices[i]!.label)]),
      ),
    );
    for (final d in find.byType(NavigationDestination).evaluate()) {
      final s = (d.renderObject as RenderBox).size;
      expect(s.height, greaterThanOrEqualTo(44));
      expect(s.width, greaterThanOrEqualTo(44));
    }
    await tester.pumpWidget(const SizedBox());
  });
}
