import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/automations/automation.dart';
import 'package:notes/automations/automation_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/events/event_bus.dart';
import 'package:notes/export/markdown_mirror.dart';
import 'package:notes/export/note_export_service.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

List<String> _names(Directory d) => [
      for (final e in d.listSync(recursive: true))
        if (e is File) e.path.substring(d.path.length + 1).replaceAll(r'\', '/')
    ]..sort();

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late Directory dir;
  late Directory out;
  late MarkdownMirror mirror;

  setUp(() async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    for (final t in ['notes', 'folders', 'text_boxes', 'strokes', 'images', 'settings', 'tasks']) {
      await db.delete(t);
    }
    repo = NoteRepository(db);
    dir = await Directory.systemTemp.createTemp('mirror_');
    out = Directory('${dir.path}/copy');
    mirror = MarkdownMirror(repo, NoteExportService(repo));
  });
  tearDown(() => deleteTree(dir));

  Future<String> notebook(String title, String text, {String? folder, String? picture}) async {
    final id = await repo.createNote(title: title, folderId: folder);
    final note = (await repo.loadNote(id))!;
    note.textBoxes[0] = [TextBoxWidgetModel(id: 'b-$id', position: const Offset(40, 100), size: const Size(300, 60), initialText: text)];
    if (picture != null) note.images[0] = [ImageItem(id: 'i-$id', path: picture, position: const Offset(40, 300), size: const Size(100, 50))];
    await repo.saveNote(note);
    return id;
  }

  Future<void> edit(String id, String text) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final note = (await repo.loadNote(id))!;
    note.textBoxes[0] = [TextBoxWidgetModel(id: 'b-$id', position: const Offset(40, 100), size: const Size(300, 60), initialText: text)];
    await repo.saveNote(note);
  }

  Map<String, Object?> manifest() => (jsonDecode(File('${out.path}/${MarkdownMirror.manifestName}').readAsStringSync()) as Map).cast();

  test('the first run writes the folder tree and the manifest; a second run changes nothing', () async {
    final course = await repo.createFolder('Course');
    final week = await repo.createFolder('Week 1', parentId: course);
    await notebook('Syllabus', 'the syllabus', folder: course);
    await notebook('Notes', 'week one', folder: week);
    await notebook('Loose', 'no folder');
    final r = await mirror.run(out);
    expect((r.written, r.unchanged, r.removed), (3, 0, 0));
    expect(_names(out), ['.notation-mirror.json', 'Course/Syllabus.md', 'Course/Week 1/Notes.md', 'Loose.md']);
    expect(File('${out.path}/Course/Syllabus.md').readAsStringSync(), contains('the syllabus'));
    expect((manifest()['notes'] as Map), hasLength(3));
    final stamp = File('${out.path}/Loose.md').lastModifiedSync();
    final again = await mirror.run(out);
    expect((again.written, again.unchanged), (0, 3));
    expect(File('${out.path}/Loose.md').lastModifiedSync(), stamp);
  });

  test('editing one note rewrites only that file', () async {
    final a = await notebook('Alpha', 'first');
    await notebook('Beta', 'second');
    await mirror.run(out);
    // (mark the other file, so that a rewrite would show)
    final beta = File('${out.path}/Beta.md')..writeAsStringSync('touched');
    await edit(a, 'first, changed');
    final r = await mirror.run(out);
    expect((r.written, r.unchanged), (1, 1));
    expect(File('${out.path}/Alpha.md').readAsStringSync(), contains('first, changed'));
    expect(beta.readAsStringSync(), 'touched');
  });

  test('a renamed or moved note moves its file; a deleted or trashed one removes it; empty folders go', () async {
    final folder = await repo.createFolder('Old');
    final a = await notebook('Alpha', 'a', folder: folder);
    final b = await notebook('Beta', 'b');
    final c = await notebook('Gamma', 'c');
    await mirror.run(out);
    expect(_names(out), contains('Old/Alpha.md'));

    await repo.renameNote(a, 'Alpha two');
    await repo.moveNote(b, folder);
    await repo.trashNote(c);
    final r = await mirror.run(out);
    expect(r.removed, 1);
    expect(r.moved, 2);
    expect(_names(out), ['.notation-mirror.json', 'Old/Alpha two.md', 'Old/Beta.md']);

    await repo.deleteNote(a);
    await repo.moveNote(b, null);
    await mirror.run(out);
    expect(_names(out), ['.notation-mirror.json', 'Beta.md']); // (the folder Old is empty and gone)
  });

  test('a file the mirror did not write is never touched, nor overwritten by a note of the same title', () async {
    out.createSync(recursive: true);
    File('${out.path}/Mine.txt').writeAsStringSync('keep');
    File('${out.path}/Same.md').writeAsStringSync('my own file');
    Directory('${out.path}/Own').createSync();
    File('${out.path}/Own/x.md').writeAsStringSync('mine too');
    final id = await notebook('Same', 'from the app');
    await mirror.run(out);
    expect(File('${out.path}/Same.md').readAsStringSync(), 'my own file');
    expect(File('${out.path}/Same (2).md').readAsStringSync(), contains('from the app'));
    await repo.deleteNote(id);
    await mirror.run(out);
    expect(_names(out), ['.notation-mirror.json', 'Mine.txt', 'Own/x.md', 'Same.md']);
  });

  test('a manifest that points outside the folder deletes nothing outside it', () async {
    final outside = File('${dir.path}/precious.txt')..writeAsStringSync('x');
    out.createSync(recursive: true);
    File('${out.path}/${MarkdownMirror.manifestName}').writeAsStringSync(jsonEncode({
      'notes': {'gone': {'path': '../precious.txt', 'hash': 'h', 'updated': 1}},
    }));
    await mirror.run(out);
    expect(outside.existsSync(), isTrue);
  });

  test('a locked note is not written, and its earlier file is removed', () async {
    final id = await notebook('Secret', 'hidden words');
    await notebook('Open', 'open words');
    await mirror.run(out);
    expect(_names(out), contains('Secret.md'));
    await repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [id]);
    final r = await mirror.run(out);
    expect(r.locked, 1);
    expect(_names(out), ['.notation-mirror.json', 'Open.md']);
    expect(File('${out.path}/${MarkdownMirror.manifestName}').readAsStringSync(), isNot(contains(id)));
  });

  test('pictures and PDFs are copied to attachments/ and linked relatively from every depth', () async {
    final pic = File('${dir.path}/pic.png')..writeAsBytesSync(List.generate(64, (i) => i));
    final pdf = File('${dir.path}/paper.pdf')..writeAsBytesSync(utf8.encode('%PDF-1.4 fake'));
    final folder = await repo.createFolder('Deep');
    final top = await notebook('Top', 'a picture', picture: pic.path);
    final low = await notebook('Low', 'a picture', folder: folder, picture: pic.path);
    await repo.database.update('notes', {'pdf_name': 'paper.pdf', 'pdf_path': pdf.path}, where: 'id = ?', whereArgs: [low]);
    final r = await mirror.run(out);
    expect(r.failed, isEmpty, reason: r.failed.join('; '));

    for (final (note, file, prefix) in [(top, 'Top.md', ''), (low, 'Deep/Low.md', '../')]) {
      final md = File('${out.path}/$file').readAsStringSync();
      final link = RegExp(r'\]\(([^)]*picture-1\.png)\)').firstMatch(md)!.group(1)!;
      expect(link, '${prefix}attachments/$note/picture-1.png');
      expect(File(File('${out.path}/$file').parent.uri.resolve(link).toFilePath()).readAsBytesSync(), List.generate(64, (i) => i));
    }
    expect(File('${out.path}/Deep/Low.md').readAsStringSync(), contains('](../attachments/$low/paper.pdf)'));
    expect(File('${out.path}/attachments/$low/paper.pdf').readAsStringSync(), '%PDF-1.4 fake');

    // deleting the note takes its attachments with it
    await repo.deleteNote(low);
    await mirror.run(out);
    expect(Directory('${out.path}/attachments/$low').existsSync(), isFalse);
    expect(Directory('${out.path}/Deep').existsSync(), isFalse);
    expect(File('${out.path}/attachments/$top/picture-1.png').existsSync(), isTrue);
  });

  test('internal links become relative encoded .md links (falling back to wikilinks) and inline document images are copied', () async {
    final imagesDir = await Directory('${dir.path}/images').create(recursive: true);
    File('${imagesDir.path}/doc-fig.png').writeAsBytesSync([7, 8, 9, 10]);
    final localMirror = MarkdownMirror(repo, NoteExportService(repo, supportDirectory: () async => dir));

    final aFolder = await repo.createFolder('Course A');
    final bFolder = await repo.createFolder('Course B');
    final target = await notebook('Linear Algebra', 'matrices', folder: bFolder);
    final outside = await notebook('Outside Note', 'outside');
    final id = await repo.createNote(title: 'Overview', folderId: aFolder);
    final note = (await repo.loadNote(id))!;
    note.documentText = 'Read [LA](note:$target#^sec1), [Out](note:$outside), [Dead](note:nope), ![fig](image:doc-fig.png).';
    await repo.saveNote(note);

    final r = await localMirror.run(out, folderId: aFolder);
    expect(r.failed, isEmpty, reason: r.failed.join('; '));
    // Re-run over all folders so target is in the mirror plan too.
    final rAll = await localMirror.run(out, verify: true);
    expect(rAll.failed, isEmpty, reason: rAll.failed.join('; '));

    final md = File('${out.path}/Course A/Overview.md').readAsStringSync();
    expect(md, contains('[LA](../Course%20B/Linear%20Algebra.md#^sec1)'));
    expect(md, contains('[Out](../Outside%20Note.md)'));
    expect(md, contains('[[Dead]]'));
    expect(md, contains('![fig](../attachments/$id/doc-fig.png)'));
    expect(File('${out.path}/attachments/$id/doc-fig.png').readAsBytesSync(), [7, 8, 9, 10]);

    // When target is outside the scoped mirror, links fall back to [[Title]].
    final scoped = Directory('${dir.path}/scoped');
    await localMirror.run(scoped, folderId: aFolder);
    final scopedMd = File('${scoped.path}/Overview.md').readAsStringSync();
    expect(scopedMd, contains('[[Linear Algebra]]'));
    expect(scopedMd, contains('[[Outside Note]]'));
    expect(scopedMd, contains('![fig](attachments/$id/doc-fig.png)'));
  });

  test('only the notes of one folder, with the tree starting there', () async {
    final a = await repo.createFolder('A');
    final sub = await repo.createFolder('Sub', parentId: a);
    await notebook('In A', 'x', folder: a);
    await notebook('In sub', 'y', folder: sub);
    await notebook('Outside', 'z');
    await mirror.run(out, folderId: a);
    expect(_names(out), ['.notation-mirror.json', 'In A.md', 'Sub/In sub.md']);
  });

  test('the automation action runs in the background queue, on closing a note and on the tick', () async {
    final id = await notebook('Alpha', 'words');
    final s = AutomationService(repo, TaskRepository(repo.database), exporter: NoteExportService(repo));
    await s.load();
    expect(AutomationAction.mirrorMarkdown.worksAfter(AutomationEvent.noteClosed), isTrue);
    expect(chainable(AutomationAction.mirrorMarkdown), isFalse);
    await s.add(Automation(id: 'm', event: AutomationEvent.noteClosed, action: AutomationAction.mirrorMarkdown, params: {'dir': out.path}));
    await s.bus.emit(AppEvent('noteClosed', noteId: id, title: 'Alpha'));
    await s.filesDone;
    expect(File('${out.path}/Alpha.md').existsSync(), isTrue);
    expect(s.runsOf('m').first.result, contains('Markdown copy: 1 written'));

    // the tick checks every note again: a copy that was damaged is made again
    File('${out.path}/Alpha.md').deleteSync();
    await s.bus.emit(const AppEvent('tick'));
    await s.filesDone;
    expect(File('${out.path}/Alpha.md').existsSync(), isTrue);
  });
}
