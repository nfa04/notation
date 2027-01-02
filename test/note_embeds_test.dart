import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/app/app_services.dart';
import 'package:notes/block_editor/block_editor.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/navigation/navigation_requests.dart';
import 'package:notes/style/app_theme.dart';
import 'package:notes/style/style_service.dart';
import 'package:notes/sync/caldav_service.dart';
import 'package:notes/sync/device_calendar_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/link_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/repo_changes.dart';
import 'package:notes/markdown/live_markdown.dart';
import 'package:notes/markdown/markdown_parser.dart';
import 'package:notes/markdown/note_embed_view.dart';
import 'package:notes/markdown/note_embeds.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _doc = '''# Plan

Intro text ^intro

## Goals

- first goal ^g1
- second goal

### Detail

deep text

## Other

other text
across two lines ^two
''';

void main() {
  group('parsing', () {
    test('embeds and links with headings, blocks and aliases', () {
      expect(embedOfLine('![[A]]'), const EmbedRef('A'));
      expect(embedOfLine('![[A#H]]'), const EmbedRef('A', heading: 'H'));
      expect(embedOfLine('  ![[A Note#^x1|shown]]  '), const EmbedRef('A Note', block: 'x1', alias: 'shown'));
      expect(embedOfLine('text ![[A]]'), isNull);
      expect(embedOfLine('![[A]] text'), isNull);
      expect(EmbedRef.parse('A#^x')!.block, 'x');
      expect(EmbedRef.parse('#only heading'), isNull);
      expect(EmbedRef.parse('note:abc#H')!.id, 'abc');
    });

    test('embeds are cut out of a text, but not out of code', () {
      final parts = splitEmbeds('one\n![[A]]\ntwo\nthree\n```\n![[B]]\n```');
      expect(parts.map((p) => p.embed?.target), [null, 'A', null]);
      expect(parts.last.text, contains('![[B]]'));
    });

    test('anchors', () {
      expect(anchorOf('a paragraph ^abc-1'), 'abc-1');
      expect(anchorOf('x^2'), isNull);
      expect(anchorStart('word ^id1', 0, 9), 4);
      expect(anchorStart('word', 0, 4), -1);
      expect(anchorsOf(_doc), {'intro', 'g1', 'two'});
    });

    test('a [[link]] to a heading or a block is a link run, an embed line is plain text', () {
      final blocks = parseMarkdown('See [[Algebra#^k1]] and [[Algebra|the book]].');
      final links = blocks.single.runs.where((r) => r.link != null).toList();
      expect(links.map((r) => r.link), ['wiki:Algebra#^k1', 'wiki:Algebra']);
      expect(links.map((r) => r.text), ['Algebra#^k1', 'the book']);
      expect(parseMarkdown('![[Algebra]]').single.runs.where((r) => r.link != null), isEmpty);
    });
  });

  group('extraction', () {
    test('a section runs to the next heading as high or higher', () {
      expect(extractSection(_doc, 'goals'), '## Goals\n\n- first goal ^g1\n- second goal\n\n### Detail\n\ndeep text');
      expect(extractSection(_doc, 'Detail'), '### Detail\n\ndeep text');
      expect(extractSection(_doc, 'Other'), '## Other\n\nother text\nacross two lines ^two');
      expect(extractSection(_doc, 'Missing'), isNull);
    });

    test('a block is the paragraph or the list item with the anchor, without it', () {
      expect(extractBlock(_doc, 'intro'), 'Intro text');
      expect(extractBlock(_doc, 'g1'), '- first goal');
      expect(extractBlock(_doc, 'two'), 'other text\nacross two lines');
      expect(extractBlock(_doc, 'nope'), isNull);
      expect(extractBlock('quote\n\n^own', 'own'), 'quote');
    });

    test('fragments are found in the text', () {
      expect(_doc.substring(offsetOfFragment(_doc, '^g1')!).startsWith('- first goal'), isTrue);
      expect(_doc.substring(offsetOfFragment(_doc, 'detail')!).startsWith('### Detail'), isTrue);
      expect(offsetOfFragment(_doc, '^zzz'), isNull);
    });

    test('a block gets a short random anchor, and keeps one it has', () {
      const text = 'first\nline two\n\n- item a\n- item b';
      final r = withAnchorAt(text, 8, random: math.Random(1))!;
      expect(r.text, matches(RegExp(r'^first\nline two \^[a-z0-9]{6}\n\n- item a\n- item b$')));
      expect(r.id, hasLength(6));
      expect(extractBlock(r.text, r.id), 'first\nline two');
      final again = withAnchorAt(r.text, 2)!;
      expect(again.text, r.text);
      expect(again.id, r.id);
      final item = withAnchorAt(text, text.indexOf('item b'))!;
      expect(item.text, endsWith('- item b ^${item.id}'));
      expect(item.text, contains('- item a\n'));
      expect(withAnchorAt('a\n\nb', 2), isNull);
    });
  });

  group('loops', () {
    test('a note is not shown inside itself, and not deeper than three levels', () {
      expect(embedVerdict(['a'], 'b'), EmbedVerdict.ok);
      expect(embedVerdict(['a', 'b'], 'a'), EmbedVerdict.loop);
      expect(embedVerdict(['a', 'b', 'c'], 'd'), EmbedVerdict.ok);
      expect(embedVerdict(['a', 'b', 'c', 'd'], 'e'), EmbedVerdict.deep);
    });
  });

  group('library', () {
    late Database db;
    late NoteRepository notes;
    late LinkRepository links;

    setUpAll(AppDatabase.initFfi);
    setUp(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      notes = NoteRepository(db);
      links = LinkRepository(db);
    });
    tearDown(() => db.close());

    test('a note is found by its title (without case) or its id; trashed and locked ones are not', () async {
      final a = await notes.createNote(title: 'Algebra');
      await db.update('notes', {'document_text': 'Some text ^k'}, where: 'id = ?', whereArgs: [a]);
      final found = await links.embedTarget('algebra');
      expect(found!.id, a);
      expect(found.text, 'Some text ^k');
      expect((await links.embedTarget('note:$a'))!.title, 'Algebra');
      expect(await links.embedTarget('Nothing'), isNull);
      await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [a]);
      expect(await links.embedTarget('Algebra'), isNull);
    });

    test('embeds and block links count as backlinks', () async {
      final target = await notes.createNote(title: 'Algebra');
      final embeds = await notes.createNote(title: 'Embeds');
      final blockLink = await notes.createNote(title: 'Block link');
      final wiki = await notes.createNote(title: 'Wiki');
      final none = await notes.createNote(title: 'None');
      await db.update('notes', {'document_text': 'Before\n\n![[algebra#Groups]]\n'}, where: 'id = ?', whereArgs: [embeds]);
      await db.update('notes', {'document_text': 'See [the proof](note:$target#^p1)'}, where: 'id = ?', whereArgs: [blockLink]);
      await db.update('notes', {'document_text': 'See [[Algebra#^p1]]'}, where: 'id = ?', whereArgs: [wiki]);
      await db.update('notes', {'document_text': 'Nothing about ![[Geometry]]'}, where: 'id = ?', whereArgs: [none]);
      final found = await links.linksTo(target);
      expect(found.map((l) => l.noteId).toSet(), {embeds, blockLink, wiki});
      expect(found.firstWhere((l) => l.noteId == embeds).snippet, contains('![[algebra#Groups]]'));
      expect(linkedNoteIds('x [a](note:abc#^k1) y [b](note:def)'), {'abc', 'def'});
    });
  });

  group('in the block editor', () {
    final notesById = <String, EmbedNote>{};
    final opened = <(String, String?)>[];
    late RepoChanges hub;
    late EmbedResolver resolver;

    EmbedNote note(String id, String title, String text) => EmbedNote(id: id, title: title, text: text, updatedAt: DateTime(2026));

    setUp(() {
      notesById.clear();
      opened.clear();
      hub = RepoChanges();
      resolver = EmbedResolver(
        hub: hub,
        lookup: (target) async {
          final t = target.toLowerCase();
          for (final n in notesById.values) {
            if (n.title.toLowerCase() == t || 'note:${n.id}' == t) return n;
          }
          return null;
        },
        open: (id, fragment) => opened.add((id, fragment)),
        active: () => (id: 'host', title: 'Host'),
      );
    });
    tearDown(() => resolver.dispose());

    Future<void> show(WidgetTester tester, String text) async {
      final c = LiveMarkdownController()..value = TextEditingValue(text: text, selection: const TextSelection.collapsed(offset: 0));
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.pumpWidget(MaterialApp(
        home: EmbedScope(
          resolver: resolver,
          child: Scaffold(
            body: CustomScrollView(slivers: [
              SliverToBoxAdapter(child: BlockEditor(controller: c, focusNode: focus, style: documentTextStyle(16), width: 700, autofocus: true)),
            ]),
          ),
        ),
      ));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    testWidgets('an embed shows the note read-only, opens it when tapped and follows changes of the source', (tester) async {
      notesById['b'] = note('b', 'Beta', '# Beta\n\nThe beta text ^q1\n\n## Part\n\npart text');
      await show(tester, 'Caret here\n\n![[Beta]]\n\n![[Beta#Part]]\n\n![[Beta#^q1]]\n\nend');
      expect(find.byKey(const ValueKey('embed-b')), findsNWidgets(3));
      expect(find.textContaining('The beta text', findRichText: true), findsWidgets);
      expect(find.textContaining('part text', findRichText: true), findsWidgets);

      // the source changes
      notesById['b'] = note('b', 'Beta', '# Beta\n\nThe beta text ^q1\n\n## Part\n\nchanged part text');
      hub.announce(RepoKind.note, ['b']);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.textContaining('changed part text', findRichText: true), findsWidgets);

      await tester.tap(find.byKey(const ValueKey('embed-b')).at(2));
      await tester.pump();
      expect(opened, [('b', '^q1')]);
    });

    testWidgets('a note that is not there shows a quiet placeholder', (tester) async {
      await show(tester, 'Caret here\n\n![[Nowhere]]');
      expect(find.byKey(const ValueKey('embed-missing')), findsOneWidget);
      expect(find.text('Note not found'), findsOneWidget);
    });

    testWidgets('notes that embed each other stop at the loop', (tester) async {
      notesById['a'] = note('a', 'Alpha', 'alpha text\n\n![[Beta]]');
      notesById['b'] = note('b', 'Beta', 'beta text\n\n![[Alpha]]');
      await show(tester, 'Caret here\n\n![[Alpha]]');
      expect(find.byKey(const ValueKey('embed-a')), findsOneWidget);
      expect(find.byKey(const ValueKey('embed-b')), findsOneWidget);
      expect(find.byKey(const ValueKey('embed-loop')), findsOneWidget);
    });

    testWidgets('a note embedded in the note that is written shows as a loop', (tester) async {
      notesById['host'] = note('host', 'Host', 'host text');
      await show(tester, 'Caret here\n\n![[Host]]');
      expect(find.byKey(const ValueKey('embed-loop')), findsOneWidget);
    });

    testWidgets('a note of fixed pages is a card with its title', (tester) async {
      notesById['p'] = note('p', 'Sketches', '');
      await show(tester, 'Caret here\n\n![[Sketches]]');
      expect(find.byKey(const ValueKey('embed-card')), findsOneWidget);
      expect(find.text('Sketches'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('embed-p')));
      expect(opened, [('p', null)]);
    });
  });

  group('resolver and navigation', () {
    test('what was found is kept in the resolver and forgotten when the library changes', () async {
      final hub = RepoChanges();
      var asked = 0;
      final r = EmbedResolver(
        hub: hub,
        lookup: (t) async {
          asked++;
          return t == 'A' ? EmbedNote(id: 'a', title: 'A', text: 't', updatedAt: DateTime(2026)) : null;
        },
      );
      addTearDown(r.dispose);
      expect(r.known('A').$1, isFalse);
      expect((await r.find('A'))!.id, 'a');
      expect(r.known('a').$2!.id, 'a');
      hub.announce(RepoKind.task);
      expect(r.known('A').$1, isTrue);
      hub.announce(RepoKind.note, ['a']);
      expect(r.known('A').$1, isFalse);
      expect(asked, 1);
    });

    test('tapped links open by id, with the place; a [[link]] is looked up by title', () async {
      final opened = <(String, String?)>[];
      final r = EmbedResolver(
        hub: RepoChanges(),
        lookup: (t) async => t == 'Algebra' ? EmbedNote(id: 'alg', title: 'Algebra', text: '', updatedAt: DateTime(2026)) : null,
        open: (id, f) => opened.add((id, f)),
      );
      addTearDown(r.dispose);
      expect(await followNoteLink(r, 'note:abc#^k1'), isTrue);
      expect(await followNoteLink(r, 'wiki:Algebra#Groups'), isTrue);
      expect(await followNoteLink(r, 'wiki:Algebra#^x'), isTrue);
      expect(await followNoteLink(r, 'wiki:Nothing'), isTrue);
      expect(await followNoteLink(r, 'note:plain'), isFalse);
      expect(await followNoteLink(null, 'wiki:Algebra'), isFalse);
      expect(opened, [('abc', '^k1'), ('alg', 'Groups'), ('alg', '^x')]);
    });

    test('a place in a note waits for its editor, is told to the ones listening, and is given up when reached', () async {
      final nav = NavigationRequests();
      final told = <String>[];
      nav.destinations.listen((d) => told.add(d.noteId));
      nav.go(const AtFragment('n1', '^abc'));
      await Future<void>.delayed(Duration.zero);
      expect(told, ['n1']);
      expect(nav.pending<AtFragment>('n1')?.fragment, '^abc');
      expect(nav.waiting<AtFragment>(), isTrue);
      nav.done(nav.pending<AtFragment>('n1')!);
      expect(nav.pending<AtFragment>('n1'), isNull);
      expect(nav.waiting<AtFragment>(), isFalse);
      expect(const OpenNoteRequest('n', fragment: '^x').fragment, '^x');
    });

    Future<AppServices> services(WidgetTester tester) async {
      late NoteRepository notes;
      late TaskRepository tasks;
      late SettingsRepository settings;
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        notes = NoteRepository(db);
        tasks = TaskRepository(db);
        settings = SettingsRepository(db);
      });
      return AppServices(repository: notes, tasks: tasks, caldav: CalDavService(settings, tasks), device: DeviceCalendarService(settings), style: StyleService.inMemory(), appTheme: AppTheme.inMemory());
    }

    const text = 'one\n\ntwo\n\nthree\n\nfour ^here\n\nfive';

    Future<LiveMarkdownController> showIn(WidgetTester tester, AppServices app, {String body = text}) async {
      final c = LiveMarkdownController()..value = TextEditingValue(text: body, selection: const TextSelection.collapsed(offset: 0));
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.pumpWidget(MaterialApp(
        home: AppScope(
          services: app,
          child: Scaffold(
            body: CustomScrollView(slivers: [
              SliverToBoxAdapter(child: BlockEditor(controller: c, focusNode: focus, style: documentTextStyle(16), width: 700, autofocus: true)),
            ]),
          ),
        ),
      ));
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      return c;
    }

    testWidgets('an editor that is open already scrolls to the block it is asked for', (tester) async {
      final app = await services(tester);
      app.navigation.attachShell(owner: app, editorOf: (_) => null, heldNotes: () => {}, context: () => null, activeNote: () => (id: 'n1', title: 'N'));
      addTearDown(() => app.navigation.detachShell(app));
      final c = await showIn(tester, app);
      expect(c.selection.baseOffset, 0);
      app.navigation.go(const AtFragment('n1', '^here'));
      await tester.pump();
      expect(c.selection.baseOffset, text.indexOf('four'));
      expect(app.navigation.pending<AtFragment>('n1'), isNull);
    });

    testWidgets('an editor that opens after the request takes it, one of another note does not, and a heading works too', (tester) async {
      final app = await services(tester);
      app.navigation.attachShell(owner: app, editorOf: (_) => null, heldNotes: () => {}, context: () => null, activeNote: () => (id: 'n2', title: 'N'));
      addTearDown(() => app.navigation.detachShell(app));
      app.navigation.go(const AtFragment('n1', '^here'));
      app.navigation.go(const AtFragment('n2', 'Second part'));
      const doc = '# First\n\ntext\n\n## Second part\n\nmore';
      final c = await showIn(tester, app, body: doc);
      expect(c.selection.baseOffset, doc.indexOf('## Second'));
      expect(app.navigation.pending<AtFragment>('n2'), isNull);
      expect(app.navigation.pending<AtFragment>('n1')?.fragment, '^here');
    });

    testWidgets('the app resolver opens a note by publishing a request with the place', (tester) async {
      final app = await services(tester);
      final got = <NavigationRequest>[];
      app.navigation.requests.listen(got.add);
      app.embeds.open!('n9', '^abc');
      await tester.pump();
      expect((got.single as OpenNoteRequest).fragment, '^abc');
      expect((got.single as OpenNoteRequest).noteId, 'n9');
    });
  });
}
