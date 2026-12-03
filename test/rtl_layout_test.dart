import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/app_services.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/features/feature.dart';
import 'package:notes/l10n/language.dart';
import 'package:notes/main.dart';
import 'package:notes/models/canvas_models.dart';
import 'package:notes/painters/canvas_painters.dart';
import 'package:notes/screens/command_palette.dart';
import 'package:notes/screens/dashboard_view.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/folder_view.dart';
import 'package:notes/screens/settings_screen.dart';
import 'package:notes/screens/shortcut_settings.dart';
import 'package:notes/shortcuts/shortcut_service.dart';
import 'package:notes/style/app_theme.dart';
import 'package:notes/style/style_service.dart';
import 'package:notes/sync/caldav_service.dart';
import 'package:notes/sync/device_calendar_service.dart';
import 'package:notes/widgets/notation_sidebar.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Right-to-left smoke test: the screens are shown with a pseudo language that runs right to left (Arabic's direction with the
/// English words of the app), at a phone and at a desktop size. The chrome mirrors; what is a position on paper does not.
void main() {
  setUpAll(AppDatabase.initFfi);

  const sizes = [('phone', Size(390, 844)), ('desktop', Size(1400, 900))];

  Widget rtl(Widget home) => MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
        home: home,
      );

  void size(WidgetTester tester, Size s) {
    tester.view.physicalSize = s;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  /// Collects what the framework complains about while [body] runs.
  Future<List<String>> watch(Future<void> Function() body) async {
    final problems = <String>[];
    final old = FlutterError.onError;
    FlutterError.onError = (d) => problems.add(d.exceptionAsString().split('\n').first);
    try {
      await body();
    } finally {
      FlutterError.onError = old;
    }
    return problems;
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
    await tester.pumpAndSettle();
  }

  Future<NoteRepository> library(WidgetTester tester, {List<DrawingStroke>? ink}) async {
    late NoteRepository repo;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      await db.delete('settings');
      repo = NoteRepository(db);
      await repo.settings.set('index_handwriting', '0');
      await repo.settings.set('pdf_handwriting_text', '0');
      for (final n in await repo.listNotes()) {
        await repo.deleteNote(n.id);
      }
      for (var i = 0; i < 3; i++) {
        final id = await repo.createNote(title: 'Note $i');
        if (ink != null && i == 0) {
          final note = (await repo.loadNote(id))!;
          note.strokes[0] = ink;
          await repo.saveNote(note);
        }
      }
    });
    return repo;
  }

  for (final (name, s) in sizes) {
    group(name, () {
      testWidgets('the dashboard and the folder view show right to left without overflow or errors', (tester) async {
        size(tester, s);
        final repo = await library(tester);
        for (final home in <Widget Function()>[
          () => DashboardView(repository: repo, onOpenNote: (_) {}, onJoinSession: () {}),
          () => FolderView(repository: repo, onOpenNote: (_) {}),
        ]) {
          final problems = await watch(() async {
            await tester.pumpWidget(rtl(home()));
            await settle(tester);
          });
          expect(problems, isEmpty);
          expect(Directionality.of(tester.element(find.byType(Scaffold).first)), TextDirection.rtl);
          await tester.pumpWidget(const SizedBox());
        }
      });

      testWidgets('the editor with its toolbars, the settings, the palette and the shortcut settings', (tester) async {
        size(tester, s);
        final repo = await library(tester);
        final id = (await tester.runAsync(repo.listNotes))!.first.id;
        final features = FeatureSettings((k) async => null, (k, v) async {});
        final problems = await watch(() async {
          await tester.pumpWidget(rtl(FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, features: features, shortcuts: ShortcutService.inMemory(mac: false))));
          await settle(tester);
          // (on a phone the Draw button is past the edge of the strip in either direction: it is brought into view)
          await tester.ensureVisible(find.text('Draw'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Draw'));
          await tester.pumpAndSettle();
          await tester.pumpWidget(const SizedBox());

          await tester.pumpWidget(rtl(SettingsScreen(theme: AppTheme.inMemory(), features: features)));
          await settle(tester);
          await tester.pumpWidget(const SizedBox());

          await tester.pumpWidget(rtl(Scaffold(body: Center(child: CommandPalette(entries: [for (var i = 0; i < 8; i++) PaletteEntry(id: 'e$i', kind: PaletteKind.command, title: 'Command $i', subtitle: 'Sub $i', run: () {})])))));
          await settle(tester);
          expect(find.text('Command 0'), findsWidgets);
          await tester.pumpWidget(const SizedBox());

          await tester.pumpWidget(rtl(Scaffold(body: SingleChildScrollView(child: ShortcutSettings(service: ShortcutService.inMemory(mac: false))))));
          await settle(tester);
          await tester.pumpWidget(const SizedBox());
        });
        expect(problems, isEmpty);
      });

      testWidgets('the whole app, with its sidebar or its menu button', (tester) async {
        size(tester, s);
        AppLanguage.pseudoRtl = true;
        addTearDown(() => AppLanguage.pseudoRtl = false);
        late TaskRepository tasks;
        late CalDavService caldav;
        late DeviceCalendarService device;
        late NoteRepository repo;
        await tester.runAsync(() async {
          final db = await AppDatabase.open(path: inMemoryDatabasePath);
          await db.delete('settings', where: "key IN ('rail_hidden', 'workspace_tabs')");
          repo = NoteRepository(db);
          tasks = TaskRepository(db);
          caldav = CalDavService(SettingsRepository(db), tasks);
          device = DeviceCalendarService.forPlatform(SettingsRepository(db));
        });
        final problems = await watch(() async {
          await tester.pumpWidget(NotationApp(services: AppServices(repository: repo, tasks: tasks, caldav: caldav, device: device, style: StyleService.inMemory(), appTheme: AppTheme.inMemory())));
          await settle(tester);
        });
        expect(problems, isEmpty);
        expect(Directionality.of(tester.element(find.byType(Scaffold).first)), TextDirection.rtl);
        if (name == 'desktop') {
          final bar = tester.getCenter(find.byType(NotationSidebar).first).dx;
          expect(bar, greaterThan(s.width / 2), reason: 'the sidebar is on the right');
        }
        await tester.pumpWidget(const SizedBox());
      });
    });
  }

  testWidgets('the back button is on the right, and a leading icon of a list tile is on the right of its text', (tester) async {
    size(tester, const Size(390, 844));
    await tester.pumpWidget(rtl(Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                appBar: AppBar(title: const Text('Inside'), leading: const BackButton(key: ValueKey('back'))),
                body: ListView(children: const [ListTile(key: ValueKey('tile'), leading: Icon(Icons.folder, key: ValueKey('lead')), title: Text('Folder name', key: ValueKey('text')))]),
              ),
            )),
            child: const Text('Open'),
          ),
        ),
      ),
    )));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(tester.getCenter(find.byKey(const ValueKey('back'))).dx, greaterThan(390 / 2));
    expect(tester.getCenter(find.byKey(const ValueKey('lead'))).dx, greaterThan(tester.getCenter(find.byKey(const ValueKey('text'))).dx));
  });

  testWidgets('the settings page has its back button on the right and its list tiles lead on the right', (tester) async {
    size(tester, const Size(390, 844));
    await tester.pumpWidget(rtl(Builder(
      builder: (context) => Scaffold(
        body: Center(child: TextButton(onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SettingsScreen(theme: AppTheme.inMemory()))), child: const Text('Open'))),
      ),
    )));
    await tester.tap(find.text('Open'));
    await settle(tester);
    expect(tester.getCenter(find.byType(BackButton)).dx, greaterThan(390 / 2), reason: 'the way back is where the reading starts');
    final tiles = find.byWidgetPredicate((w) => w is ListTile && w.leading != null && w.title != null);
    if (tiles.evaluate().isNotEmpty) {
      final tile = tiles.first;
      final lead = tester.getCenter(find.descendant(of: tile, matching: find.byType(Icon)).first).dx;
      expect(lead, greaterThan(tester.getCenter(tile).dx), reason: 'the icon of a tile leads, on the right');
    }
  });

  testWidgets('on a phone the top strip shows the same buttons as in left to right, mirrored (it starts at the right edge)', (tester) async {
    size(tester, const Size(390, 844));
    final repo = await library(tester);
    final id = (await tester.runAsync(repo.listNotes))!.first.id;
    final features = FeatureSettings((k) async => null, (k, v) async {});
    Future<Map<String, double>> positions(Widget Function(Widget) wrap) async {
      await tester.pumpWidget(wrap(FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, features: features, shortcuts: ShortcutService.inMemory(mac: false))));
      await settle(tester);
      final out = <String, double>{};
      for (final b in find.descendant(of: find.byKey(const ValueKey('top-strip')), matching: find.byType(IconButton)).evaluate()) {
        final key = b.widget.key;
        if ('$key'.contains('strip-')) continue; // (the scroll arrows are at opposite edges)
        out['${key ?? out.length}'] = tester.getCenter(find.byWidget(b.widget)).dx;
      }
      final draw = find.text('Draw');
      if (draw.evaluate().isNotEmpty) out['Draw'] = tester.getCenter(draw).dx;
      await tester.pumpWidget(const SizedBox());
      return out;
    }

    final ltr = await positions((w) => MaterialApp(home: w));
    final right = await positions(rtl);
    expect(ltr, isNotEmpty);
    expect(right.keys.toSet(), ltr.keys.toSet(), reason: 'the same buttons are in view when it first shows');
    for (final k in ltr.keys) {
      expect(right[k], closeTo(390 - ltr[k]!, 1.5), reason: '$k is where the mirror of the left-to-right strip puts it');
    }
  });

  testWidgets('a page is not mirrored: a stroke at x 50 is still near the left edge of the page', (tester) async {
    size(tester, const Size(1400, 900));
    final repo = await library(tester, ink: [DrawingStroke(color: Colors.black, width: 3, points: [for (var i = 0; i < 6; i++) Offset(50.0 + i * 10, 80.0)])]);
    final id = (await tester.runAsync(repo.listNotes))!.firstWhere((n) => n.title == 'Note 0').id;
    final features = FeatureSettings((k) async => null, (k, v) async {});
    await tester.pumpWidget(rtl(FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, features: features, shortcuts: ShortcutService.inMemory(mac: false))));
    await settle(tester);
    final ink = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is InkLayerPainter);
    expect(ink, findsWidgets);
    final box = tester.renderObject<RenderBox>(ink.first);
    final strokes = ((tester.widget<CustomPaint>(ink.first)).painter as InkLayerPainter).strokes;
    expect(strokes.single.points.first.dx, 50, reason: 'the page coordinates are what was saved');
    final zero = box.localToGlobal(Offset.zero).dx, at50 = box.localToGlobal(const Offset(50, 80)).dx, at90 = box.localToGlobal(const Offset(90, 80)).dx;
    expect(at50, greaterThan(zero), reason: 'x grows to the right on a page, whatever the language');
    expect(at90, greaterThan(at50));
    final page = box.localToGlobal(Offset.zero).dx + box.size.width / 2;
    expect(at50, lessThan(page), reason: 'x = 50 is on the left half of the paper');
    expect(at50 - zero, lessThan(box.size.width * 0.2), reason: 'close to the left edge of the paper');
  });
}
