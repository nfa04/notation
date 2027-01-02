import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/note_ai.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/editor/text_box_editing.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/markdown_editor_page.dart';
import 'package:notes/screens/note_ai_sheet.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'cloudsync/memory_cloud_folder.dart';
import 'devicesync/harness.dart';
import 'support/temp_dir.dart';

class _Answering extends ChangeNotifier implements TextModelProvider {
  String answer = 'The AI wrote this.';
  @override
  String get id => 'fake';
  @override
  String get label => 'Fake';
  @override
  String get description => '';
  @override
  ProviderState get state => ProviderState.ready;
  @override
  String? get reason => null;
  @override
  Future<void> prepare() async {}
  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async => answer;
}

void main() {
  setUpAll(AppDatabase.initFfi);

  group('two devices', () {
    late Directory root;
    late Device a, b;
    late MemoryCloudFolder cloud;
    late SyncSecret secret;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('summaries_');
      secret = SyncSecret.create(Random(9));
      cloud = MemoryCloudFolder();
      a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
      b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa');
      for (final d in [a, b]) {
        for (final other in [a, b]) {
          await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
        }
      }
    });
    tearDown(() async {
      await a.db.close();
      await b.db.close();
      await deleteTree(root);
    });

    Future<void> pause() => Future<void>.delayed(const Duration(milliseconds: 5));

    /// One look of [d] at the cloud folder; how many things it took in.
    Future<int> run(Device d) async {
      await pause();
      final r = await FolderSync(folder: cloud, library: d.library, book: d.book, settings: d.settings, deviceId: d.identity.id, deviceName: d.name, key: secret.cloudKey, encrypted: true).run();
      expect(r.problems, isEmpty);
      return r.taken;
    }

    Future<void> rounds() async {
      for (var i = 0; i < 3; i++) {
        await run(a);
        await run(b);
      }
    }

    NoteAi ai(Device d) => NoteAi(d.repo, AiService(providers: [_Answering()]));
    Future<NoteAiRow?> summary(Device d, String id) => d.repo.ai.get(id, 'summary');

    Future<String> shared() async {
      final id = await a.note('Cells', 'Cells make up all living things.');
      await a.repo.ai.put(NoteAiRow(noteId: id, kind: 'summary', content: 'Made by the AI.', model: 'm', createdAt: DateTime.now()));
      await rounds();
      expect((await summary(b, id))!.content, 'Made by the AI.');
      return id;
    }

    /// Nothing more goes either way, and no conflict copy was made.
    Future<void> settled() async {
      await rounds();
      expect(await run(a), 0);
      expect(await run(b), 0);
      expect((await a.db.query('notes')).length, 1, reason: 'no conflict copy');
      expect((await b.db.query('notes')).length, 1, reason: 'no conflict copy');
    }

    test('a summary changed by hand reaches the other device', () async {
      final id = await shared();
      await pause();
      await ai(a).edit((await summary(a, id))!, 'Changed by hand.');
      await rounds();
      expect((await summary(b, id))!.content, 'Changed by hand.');
      expect((await summary(b, id))!.byHand, isTrue);
      await settled();
    });

    test('a newer copy of the note with the older summary does not replace the change, and the change goes back', () async {
      final id = await shared();
      await pause();
      await ai(a).edit((await summary(a, id))!, 'Changed by hand.');
      await pause();
      await b.edit(id, 'Cells make up all living things. More.');
      // (b publishes first, so that a takes the later note before b heard of the change)
      await run(b);
      await run(a);
      expect((await summary(a, id))!.content, 'Changed by hand.');
      await rounds();
      for (final d in [a, b]) {
        expect((await summary(d, id))!.content, 'Changed by hand.', reason: d.name);
        expect(await d.text(id), 'Cells make up all living things. More.', reason: d.name);
      }
      await settled();
    });

    test('a box and a study guide of one device and the text of the other: all are on both', () async {
      final id = await a.note('Cells', 'text');
      final n = (await a.repo.loadNote(id))!;
      n.textBoxes[0] = [TextBoxWidgetModel(id: 'box', position: const Offset(10, 10), initialText: 'one')];
      await a.repo.saveNote(n);
      await rounds();
      await pause();
      await ai(a).write(id, NoteAiKind.studyGuide, 'My own guide.');
      final m = (await a.repo.loadNote(id))!;
      m.textBoxes[0]![0].controller.text = 'one two';
      await a.repo.saveNote(m);
      await pause();
      await b.edit(id, 'changed text');
      await run(b);
      await run(a);
      await rounds();
      for (final d in [a, b]) {
        expect(await d.text(id), 'changed text', reason: d.name);
        expect((await d.repo.loadNote(id))!.textBoxes[0]![0].controller.text, 'one two', reason: d.name);
        expect((await d.repo.ai.get(id, 'studyGuide'))?.content, 'My own guide.', reason: d.name);
      }
      await settled();
    });

    test('an answer kept with the note goes to the other device', () async {
      final id = await shared();
      await pause();
      await a.repo.keepAi(NoteAiRow(noteId: id, kind: 'saved', key: '1', content: 'Kept.', createdAt: DateTime.now()));
      await rounds();
      expect((await b.repo.ai.get(id, 'saved', '1'))?.content, 'Kept.');
      await settled();
    });

    test('making it again over a text of the person goes to the other device', () async {
      final id = await shared();
      await pause();
      await ai(a).edit((await summary(a, id))!, 'Changed by hand.');
      await rounds();
      await pause();
      await ai(a).get(id, NoteAiKind.summary, again: true);
      await rounds();
      expect((await summary(b, id))!.content, 'The AI wrote this.');
      expect((await summary(b, id))!.byHand, isFalse);
      await settled();
    });
  });

  group('in the sheet, on a phone', () {
    late Directory dir;
    late Database db;
    late NoteRepository repo;
    late String id;
    late _Answering provider;

    Future<void> settle(WidgetTester tester, [Finder? until]) async {
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 100));
        if (until != null && i > 12 && until.evaluate().isNotEmpty) break;
        if (until == null && i > 15) break;
      }
    }

    testWidgets('a summary is written, shown with its formula, changed, and making it again asks first', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('summary_ui_');
        db = await AppDatabase.open(path: '${dir.path}/n.db');
        repo = NoteRepository(db);
        id = await repo.createNote(title: 'Cells');
        final n = (await repo.loadNote(id))!;
        n.documentText = 'Cells make up all living things.';
        await repo.saveNote(n);
      });
      addTearDown(() async {
        await tester.runAsync(() async {
          await db.close();
          await deleteTree(dir);
        });
      });
      provider = _Answering();
      final noteAi = NoteAi(repo, AiService(providers: [provider]));
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(onPressed: () => showNoteAiSheet(context, noteAi: noteAi, noteId: id, title: 'Cells', prepare: () async {}), child: const Text('open')),
        ),
      ));
      await tester.tap(find.text('open'));
      await settle(tester, find.byKey(const ValueKey('note-ai-write-summary')));
      expect(find.byKey(const ValueKey('note-ai-write-quiz')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('note-ai-write-summary')));
      await settle(tester, find.byKey(const ValueKey('markdown-field')));
      await tester.enterText(find.byKey(const ValueKey('markdown-field')), r'**Energy** is $E = mc^2$');
      await tester.pump();
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('markdown-mode')), matching: find.text('Preview')));
      await tester.pump();
      expect(find.byKey(const ValueKey('markdown-preview')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('markdown-save')));
      await settle(tester, find.byKey(const ValueKey('note-ai-text')));
      NoteAiRow? row = await tester.runAsync<NoteAiRow?>(() => repo.ai.get(id, 'summary'));
      expect((row!.content, row.model), (r'**Energy** is $E = mc^2$', NoteAiRow.handModel));
      expect(tester.widget<WrittenText>(find.byKey(const ValueKey('note-ai-text'))).text, r'**Energy** is $E = mc^2$');

      await tester.tap(find.byKey(const ValueKey('note-ai-edit')));
      await settle(tester, find.byKey(const ValueKey('markdown-field')));
      await tester.enterText(find.byKey(const ValueKey('markdown-field')), 'Shorter.');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('markdown-save')));
      await settle(tester, find.text('Shorter.'));
      expect((await tester.runAsync<NoteAiRow?>(() => repo.ai.get(id, 'summary')))!.content, 'Shorter.');

      await tester.tap(find.byKey(const ValueKey('note-ai-again')));
      await settle(tester, find.byKey(const ValueKey('own-text-confirm')));
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect((await tester.runAsync<NoteAiRow?>(() => repo.ai.get(id, 'summary')))!.content, 'Shorter.');

      await tester.tap(find.byKey(const ValueKey('note-ai-again')));
      await settle(tester, find.byKey(const ValueKey('own-text-confirm')));
      await tester.tap(find.byKey(const ValueKey('own-text-confirm')));
      await settle(tester, find.text('The AI wrote this.'));
      row = await tester.runAsync<NoteAiRow?>(() => repo.ai.get(id, 'summary'));
      expect((row!.content, row.byHand), ('The AI wrote this.', false));
      expect(tester.takeException(), isNull);
    });
  });
}
