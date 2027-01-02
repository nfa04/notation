import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/devicesync/sync_library.dart' show syncedSetting;
import 'package:notes/features/feature.dart';
import 'package:notes/features/toolbar_profiles.dart' show toolbarPerDeviceFrom;
import 'package:notes/widgets/document_sheet.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/shortcuts/shortcut_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'close_editor.dart';
import 'pick_mode.dart';

/// The editor of a new note on a screen of [size] (logical pixels).
Future<NoteRepository> _open(WidgetTester tester, Size size, {Map<String, String> settings = const {}, bool draw = false}) async {
  final features = FeatureSettings((k) async => null, (k, v) async {});
  tester.view.physicalSize = size * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  late NoteRepository repo;
  late String id;
  await tester.runAsync(() async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    await db.delete('settings');
    repo = NoteRepository(db);
    await repo.settings.set('index_handwriting', '0');
    await repo.settings.set('pdf_handwriting_text', '0');
    if (draw) await repo.settings.set('pen_seen', '1');
    for (final e in settings.entries) {
      await repo.settings.set(e.key, e.value);
    }
    id = await repo.createNote();
  });
  await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, features: features, shortcuts: ShortcutService.inMemory(mac: false))));
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
  await tester.pumpAndSettle();
  return repo;
}

/// The size of every button on screen that is smaller than a finger needs (44), by what it is.
List<String> _smallButtons(WidgetTester tester, Size size, {Finder? within}) {
  final small = <String>[];
  final all = find.byWidgetPredicate((w) => w is IconButton || w is PopupMenuButton);
  for (final e in (within == null ? all : find.descendant(of: within, matching: all)).evaluate()) {
    final box = e.renderObject;
    if (box is! RenderBox || !box.hasSize) continue;
    final r = box.localToGlobal(Offset.zero) & box.size;
    if (r.bottom < 0 || r.top > size.height || r.right < 0 || r.left > size.width) continue;
    if (box.size.width < 43.9 || box.size.height < 43.9) small.add('${e.widget.runtimeType} ${(e.widget as dynamic).tooltip} ${box.size.width.round()}x${box.size.height.round()}');
  }
  return small;
}

void main() {
  setUpAll(AppDatabase.initFfi);

  for (final (name, size) in const [('phone 390x844', Size(390, 844)), ('small phone 360x640', Size(360, 640)), ('landscape 844x390', Size(844, 390)), ('narrow window 650x900', Size(650, 900))]) {
    testWidgets('probe $name', (tester) async {
      final features = FeatureSettings((k) async => null, (k, v) async {});
      tester.view.physicalSize = size * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      late NoteRepository repo;
      late String id;
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        await db.delete('settings');
        repo = NoteRepository(db);
        await repo.settings.set('index_handwriting', '0');
        await repo.settings.set('pdf_handwriting_text', '0');
        id = await repo.createNote();
      });
      final overflows = <String>[];
      final old = FlutterError.onError;
      FlutterError.onError = (d) {
        if (d.exceptionAsString().contains('overflowed')) {
          overflows.add(d.exceptionAsString().split('\n').first);
        } else {
          old?.call(d);
        }
      };
      addTearDown(() => FlutterError.onError = old);
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, features: features, shortcuts: ShortcutService.inMemory(mac: false))));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
      final bar = tester.getSize(find.byType(AppBar));
      final page = tester.getSize(find.byType(Scrollable).first);
      final small = <String>[];
      var buttons = 0;
      for (final e in find.byWidgetPredicate((w) => w is IconButton || w is InkWell || w is PopupMenuButton).evaluate()) {
        final box = e.renderObject;
        if (box is! RenderBox || !box.hasSize) continue;
        final r = box.localToGlobal(Offset.zero) & box.size;
        if (r.bottom < 0 || r.top > size.height || r.right < 0 || r.left > size.width) continue;
        buttons++;
        if (box.size.width < 44 || box.size.height < 44) small.add('${e.widget.runtimeType} ${box.size.width.round()}x${box.size.height.round()}');
      }
      final bottom = find.byKey(const ValueKey('bottom-toolbar')).evaluate().isEmpty ? Size.zero : tester.getSize(find.byKey(const ValueKey('bottom-toolbar')));
      // ignore: avoid_print
      print('PROBE $name: appBar=${bar.width.round()}x${bar.height.round()} bottomBar=${bottom.height.round()} firstScrollable=${page.width.round()}x${page.height.round()} onScreenButtons=$buttons under44=${small.length} overflows=${overflows.length}');
      // on a phone the bars are one line each: the page keeps most of the screen
      expect(bar.height, lessThanOrEqualTo(56), reason: 'the top bar is the title row, in every mode');
      expect(bottom.height, lessThanOrEqualTo(60), reason: 'the bottom toolbar is one strip');
      expect(find.byKey(const ValueKey('mode-menu')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('bottom-toolbar')), matching: find.byKey(const ValueKey('note-tools-plus'))), findsOneWidget);
      expect(overflows, isEmpty);
      // ignore: avoid_print
      print('PROBE $name small: ${small.toSet().toList().take(12)}');
      // ignore: avoid_print
      print('PROBE $name overflow: ${overflows.take(5)}');
    });
  }

  testWidgets('the top bar holds the same buttons in every mode', (tester) async {
    await _open(tester, const Size(390, 844));
    List<String> top() => [
          for (final e in find.descendant(of: find.byType(AppBar), matching: find.byWidgetPredicate((w) => w is IconButton || w is PopupMenuButton)).evaluate()) '${e.widget.key} ${(e.widget as dynamic).tooltip}',
        ];
    final select = top();
    for (final mode in ['Draw', 'Document', 'Select']) {
      await pickMode(tester, mode);
      await tester.pumpAndSettle();
      expect(top(), select, reason: mode);
      expect(find.byKey(const ValueKey('note-tools-plus')), findsOneWidget, reason: mode);
    }
    await closeEditor(tester); // (the mode the note was left in is written as it closes)
  });

  group('draw tools on a phone', () {
    for (final (name, size) in const [('phone 390x844', Size(390, 844)), ('small phone 360x640', Size(360, 640)), ('landscape 844x390', Size(844, 390))]) {
      testWidgets('every tool is on the bar or in the sheet $name', (tester) async {
        await _open(tester, size, draw: true);
        final upright = size.width < size.height;
        // one slim row on top, and the toolbar's sections behind the plus
        expect(tester.getSize(find.byType(AppBar)).height, lessThanOrEqualTo(56));
        expect(find.byKey(const ValueKey('bottom-toolbar')), findsNothing);
        expect(find.byKey(const ValueKey('mode-menu')), findsOneWidget);
        expect(find.byKey(const ValueKey('undo-any')), findsOneWidget);
        expect(_smallButtons(tester, size, within: find.byType(AppBar)), isEmpty);
        await tester.tap(find.byKey(const ValueKey('note-tools-plus')));
        await tester.pumpAndSettle();
        expect(find.descendant(of: find.byKey(const ValueKey('note-tools-sheet')), matching: find.byKey(const ValueKey('add-text-box'))), findsOneWidget);
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        if (upright) {
          expect(find.byKey(const ValueKey('draw-row')), findsOneWidget);
          expect(tester.getSize(find.byKey(const ValueKey('draw-row'))).height, lessThanOrEqualTo(56));
          // the pinned ones are on the row
          for (final tip in ['Pen', 'Eraser (drawings only)']) {
            expect(find.byTooltip(tip), findsOneWidget, reason: tip);
          }
          expect(find.byKey(const ValueKey('color-opener')), findsOneWidget);
          expect(_smallButtons(tester, size, within: find.byKey(const ValueKey('draw-row'))), isEmpty);
          // the others are in the sheet
          await tester.tap(find.byKey(const ValueKey('draw-more-sheet')));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('draw-sheet')), findsOneWidget);
          expect(find.byKey(const ValueKey('more-tools')), findsNothing);
        } else {
          expect(find.byKey(const ValueKey('draw-column')), findsOneWidget);
          expect(find.byKey(const ValueKey('draw-row')), findsNothing);
          final column = find.byKey(const ValueKey('draw-column'));
          expect(tester.getSize(column).width, lessThanOrEqualTo(60));
          expect(find.descendant(of: column, matching: find.byKey(const ValueKey('stroke-size')), skipOffstage: false), findsOneWidget);
        }
        for (final key in ['highlighter-button', 'fill-bucket-button', 'eyedropper-button', 'insert-space-button', 'clear-page', 'straighten-toggle', 'stroke-size']) {
          final f = find.byKey(ValueKey(key), skipOffstage: false);
          if (f.evaluate().isEmpty) continue; // (a tool that is switched off by default)
          expect(f, upright ? findsWidgets : findsOneWidget, reason: key);
        }
        for (final tip in ['Eraser (drawings only)', 'Lasso: draw around drawings, text boxes and pictures to select them', 'Highlighter (see-through, in the chosen colour)']) {
          expect(find.byTooltip(tip, skipOffstage: false), upright ? findsWidgets : findsOneWidget, reason: tip);
        }
        // the page keeps its room
        if (size.height == 640) {
          expect(tester.getSize(find.byType(Scrollable).first).height, greaterThanOrEqualTo(484));
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('choosing the tools of the row is kept', (tester) async {
      final repo = await _open(tester, const Size(390, 844), draw: true);
      expect(find.byTooltip('Lasso: draw around drawings, text boxes and pictures to select them'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('draw-more-sheet')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('draw-sheet-choose')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pin-lasso')));
      await tester.pumpAndSettle();
      String? saved;
      await tester.runAsync(() async => saved = await repo.settings.get('draw_phone_pins'));
      expect(saved, isNotNull);
      expect(saved, isNot(contains('lasso')));
      expect(saved, contains('eraser'));
    });

    testWidgets('the wide bar is as it was', (tester) async {
      await _open(tester, const Size(1000, 800), draw: true);
      expect(find.byKey(const ValueKey('more-tools')), findsOneWidget);
      expect(find.byKey(const ValueKey('draw-row')), findsNothing);
      expect(find.byKey(const ValueKey('draw-column')), findsNothing);
    });
  });

  group('document mode on a phone', () {
    for (final (name, size) in const [('phone 390x844', Size(390, 844)), ('small phone 360x640', Size(360, 640)), ('landscape 844x390', Size(844, 390))]) {
      testWidgets('the format row stands above the keyboard $name', (tester) async {
        await _open(tester, size);
        await pickMode(tester, 'Document');
        await tester.pumpAndSettle();
        final row = find.byKey(const ValueKey('doc-phone-row'));
        expect(row, findsOneWidget);
        expect(find.byKey(const ValueKey('doc-style')), findsOneWidget, reason: 'the style menu is in the row');
        expect(find.byTooltip('Bold'), findsOneWidget);
        expect(tester.getSize(row).height, lessThanOrEqualTo(56));
        expect(tester.getSize(find.byType(AppBar)).height, lessThanOrEqualTo(56));
        expect(find.byKey(const ValueKey('bottom-toolbar')), findsNothing);
        expect(find.byKey(const ValueKey('note-tools-plus')), findsOneWidget);
        expect(_smallButtons(tester, size, within: row), isEmpty);
        final page = tester.getSize(find.byType(Scrollable).first);
        if (size.height == 640) expect(page.height, greaterThanOrEqualTo(484), reason: 'the page keeps at least what it had before');
        // the keyboard comes up: the row is directly above it, and the page keeps some room
        final keyboard = size.height * 0.4;
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard * 3);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
        final rect = tester.getRect(row);
        expect(rect.bottom, closeTo(size.height - keyboard, 1.0), reason: 'directly above the keyboard');
        expect(page.height, greaterThan(0));
        // the groups that are less used open in a sheet and hold the tools of the wide bar
        await tester.tap(find.byKey(const ValueKey('doc-more')));
        await tester.pumpAndSettle();
        final sheet = find.byKey(const ValueKey('doc-sheet'));
        expect(sheet, findsOneWidget);
        for (final tip in ['Align left', 'Bulleted list', 'Comment', 'Track changes', 'Insert a table']) {
          expect(find.descendant(of: sheet, matching: find.byTooltip(tip), skipOffstage: false), findsOneWidget, reason: tip);
        }
        expect(_smallButtons(tester, size, within: sheet), isEmpty);
        expect(tester.takeException(), isNull);
      });
    }

    for (final (name, size) in const [('phone 390x844', Size(390, 844)), ('small phone 360x640', Size(360, 640))]) {
      testWidgets('the text is shown at its real size on $name, and the page view is one tap away', (tester) async {
        await _open(tester, size);
        await pickMode(tester, 'Document');
        await tester.pumpAndSettle();
        final view = find.byKey(const ValueKey('text-view'));
        expect(view, findsOneWidget);
        // the sheet is as wide as the screen: a line of text is 16 units in 16 dp, not shrunk with an A4 sheet of 800 units
        final sheet = find.descendant(of: view, matching: find.byType(DocumentSheet));
        expect(tester.getSize(sheet).width, size.width);
        expect(tester.getSize(view).height, greaterThan(size.height * 0.5));
        // the page view is the sheet shrunk to the screen, and the same button brings the text view back
        await tester.tap(find.byKey(const ValueKey('doc-view-toggle')));
        await tester.pumpAndSettle();
        expect(view, findsNothing);
        expect(find.byType(DocumentSheet), findsOneWidget);
        expect(tester.getSize(find.byType(DocumentSheet)).width, 800);
        await tester.tap(find.byKey(const ValueKey('doc-view-toggle')));
        await tester.pumpAndSettle();
        expect(view, findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('the wide bar is as it was', (tester) async {
      await _open(tester, const Size(1000, 800));
      await pickMode(tester, 'Document');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('doc-phone-row')), findsNothing);
      expect(find.byKey(const ValueKey('text-view')), findsNothing);
      expect(find.byKey(const ValueKey('doc-style')), findsOneWidget);
    });
  });

  group('toolbars per device', () {
    Future<String?> value(WidgetTester tester, NoteRepository repo, String key) async => await tester.runAsync<String?>(() => repo.settings.get(key));

    testWidgets('only this device: the arrangement is kept under keys that are not synced, and the shared one is left alone', (tester) async {
      final repo = await _open(tester, const Size(390, 844), settings: {'toolbar_scope': 'all', 'toolbar_layout': '{"top":["note","mode","insert","page","tools","history","files","more"],"bottom":[],"hidden":[]}'});
      await tester.tap(find.byKey(const ValueKey('toolbar-more-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('customize-toolbar')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('toolbar-per-device')));
      await tester.pumpAndSettle();
      // a change made while it is on: the section of the page is switched off
      final pageSwitch = find.descendant(of: find.byKey(const ValueKey('toolbar-page')), matching: find.byType(Switch));
      await tester.ensureVisible(pageSwitch);
      await tester.pumpAndSettle();
      await tester.tap(pageSwitch);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(await value(tester, repo, 'toolbar_scope'), 'device');
      final own = await value(tester, repo, 'toolbar_layout_device');
      expect(own, isNotNull);
      expect(own, contains('"hidden":["page"]'));
      final shared = await value(tester, repo, 'toolbar_layout');
      expect(shared, contains('"hidden":[]'), reason: 'the shared arrangement is as it was');
      expect(syncedSetting('toolbar_layout_device'), isFalse);
      expect(syncedSetting('toolbar_profiles_device'), isFalse);
      expect(syncedSetting('toolbar_scope'), isFalse);
      expect(syncedSetting('toolbar_layout'), isTrue);
    });

    testWidgets('until the person chooses, a phone keeps its own toolbars and a wide screen shares them (the rule), and a chosen scope wins', (tester) async {
      expect(toolbarPerDeviceFrom(null, phone: true), isTrue);
      expect(toolbarPerDeviceFrom(null, phone: false), isFalse);
      expect(toolbarPerDeviceFrom('all', phone: true), isFalse);
      expect(toolbarPerDeviceFrom('device', phone: false), isTrue);
      for (final (size, on) in const [(Size(390, 844), true)]) {
        await _open(tester, size);
        await tester.tap(find.byKey(const ValueKey('toolbar-more-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('customize-toolbar')));
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(find.descendant(of: find.byKey(const ValueKey('toolbar-per-device')), matching: find.byType(Switch))).value, on, reason: '$size');
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a device that keeps its own toolbars reads them, not the shared ones', (tester) async {
      await _open(tester, const Size(390, 844), settings: {
        'toolbar_scope': 'device',
        'toolbar_layout': '{"top":["note","mode","insert","page","tools","history","files","more"],"bottom":[],"hidden":[]}',
        'toolbar_layout_device': '{"top":["mode","insert","note","page","tools","history","files","more"],"bottom":[],"hidden":["tools"]}',
      });
      await tester.tap(find.byKey(const ValueKey('toolbar-more-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('customize-toolbar')));
      await tester.pumpAndSettle();
      final tools = tester.widget<Switch>(find.descendant(of: find.byKey(const ValueKey('toolbar-tools')), matching: find.byType(Switch)));
      expect(tools.value, isFalse, reason: 'the section is off on this device');
      expect(tester.widget<Switch>(find.descendant(of: find.byKey(const ValueKey('toolbar-per-device')), matching: find.byType(Switch))).value, isTrue);
    });
  });
}
