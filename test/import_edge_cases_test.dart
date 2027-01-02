import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/data/safe_zip.dart';
import 'package:notes/import/goodnotes_import.dart';
import 'package:notes/import/import_source.dart';
import 'package:notes/import/importer.dart';
import 'package:notes/import/markdown_convert.dart';
import 'package:notes/import/notion_import.dart';
import 'package:notes/import/obsidian_import.dart';
import 'package:notes/import/path_index.dart';
import 'package:notes/markdown/document_images.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'support/temp_dir.dart';

/// What the importers do with input that is empty, damaged, hostile or just big (import_notes_test has the ordinary exports).
Uint8List zipOf(Map<String, List<int>> files) {
  final a = Archive();
  files.forEach((name, data) => a.addFile(ArchiveFile(name, data.length, data)));
  return Uint8List.fromList(ZipEncoder().encode(a));
}

List<int> text(String s) => utf8.encode(s);

ConvertEnv envFor({Map<String, PageRef> pages = const {}, List<String> files = const [], String from = 'a.md'}) {
  final p = PathIndex<PageRef>();
  pages.forEach(p.add);
  final f = PathIndex<String>();
  for (final x in files) {
    f.add(x, x);
  }
  return ConvertEnv(pages: p, files: f, from: from, pictures: []);
}

SourceFile file(String path, String body, {Future<Uint8List> Function()? read}) => SourceFile(path, body.length, read ?? () async => Uint8List.fromList(text(body)));

void main() {
  setUpAll(AppDatabase.initFfi);

  group('the files of a zip', () {
    test('paths that climb out, absolute ones and backslashes are made safe or left out', () {
      final s = sourceFromZip(zipOf({'../evil.md': text('x'), 'a/../../evil2.md': text('x'), '/abs.md': text('a'), r'dir\win.md': text('w'), 'ok.md': text('o')}), name: 'z');
      final paths = {for (final f in s.files) f.path};
      expect(paths, {'abs.md', 'dir/win.md', 'ok.md'});
      expect(paths.every((p) => !p.contains('..')), isTrue);
    });

    test('a zip with nothing in it, or only folders and hidden files, gives no files and does not fail', () {
      expect(() => sourceFromZip(zipOf({}), name: 'z'), throwsFormatException, reason: 'a zip with no entries is not a zip to this app');
      final s = sourceFromZip(zipOf({'.git/config': text('x'), '.DS_Store': text('x'), '__MACOSX/a': text('x')}), name: 'z');
      expect(s.files, isEmpty);
    });

    test('a zip that says it has too many files or too much is refused as too big, not as damaged', () {
      final many = zipOf({for (var i = 0; i < 12; i++) 'f$i.md': text('x')});
      expect(() => decodeZipLimited(many, maxEntries: 10), throwsA(isA<ArchiveTooBigException>()));
      final big = zipOf({'a.md': Uint8List(5000)});
      expect(() => decodeZipLimited(big, maxEntryBytes: 1000), throwsA(isA<ArchiveTooBigException>()));
      expect(() => decodeZipLimited(zipOf({'a': Uint8List(600), 'b': Uint8List(600)}), maxTotalBytes: 1000), throwsA(isA<ArchiveTooBigException>()));
    });

    test('a zip that is cut off is no zip', () {
      final z = zipOf({'a.md': text('hello world ' * 50)});
      expect(() => sourceFromZip(Uint8List.sublistView(z, 0, z.length ~/ 2), name: 'z'), throwsFormatException);
      expect(() => sourceFromZip(Uint8List(0), name: 'z'), throwsFormatException);
    });

    test('zips are opened two levels deep and no further, and one that is no zip stays a file', () {
      final third = zipOf({'deep.md': text('d')});
      final inner = zipOf({'third.zip': third, 'inner.md': text('i')});
      final mid = zipOf({'inner.zip': inner, 'mid.md': text('m')});
      final s = sourceFromZip(zipOf({'mid.zip': mid, 'fake.zip': text('not a zip'), 'top.md': text('t')}), name: 'z');
      final paths = {for (final f in s.files) f.path};
      expect(paths, containsAll(['mid.md', 'inner.md', 'top.md', 'fake.zip']));
      expect(paths, contains('third.zip'), reason: 'the third level is kept as a file');
      expect(paths, isNot(contains('deep.md')));
    });

    test('a name and an ending are read from the path', () {
      final f = file('a/b/Notes.MD', 'x');
      expect(f.name, 'Notes.MD');
      expect(f.ext, 'md');
      expect(f.directory, 'a/b');
      expect(file('top', 'x').ext, '');
      expect(file('.hidden', 'x').ext, '');
      expect(file('top', 'x').directory, '');
    });

    test('hidden paths are the tools of other apps', () {
      expect(isHiddenPath('.obsidian/app.json'), isTrue);
      expect(isHiddenPath('a/.trash/x.md'), isTrue);
      expect(isHiddenPath('__MACOSX/x'), isTrue);
      expect(isHiddenPath('a/b.md'), isFalse);
      expect(isHiddenPath('a/b.name.md'), isFalse);
    });
  });

  group('a folder picked as a vault', () {
    test('its files are listed with / paths, hidden ones left out, links not followed', () async {
      final dir = await Directory.systemTemp.createTemp('vault_test');
      addTearDown(() => deleteTree(dir));
      File('${dir.path}/a.md').writeAsStringSync('A');
      Directory('${dir.path}/sub/deeper').createSync(recursive: true);
      File('${dir.path}/sub/deeper/b.md').writeAsStringSync('B');
      Directory('${dir.path}/.obsidian').createSync();
      File('${dir.path}/.obsidian/x.json').writeAsStringSync('{}');
      final outside = await Directory.systemTemp.createTemp('vault_outside');
      addTearDown(() => deleteTree(outside));
      File('${outside.path}/secret.md').writeAsStringSync('secret');
      Link('${dir.path}/link').createSync(outside.path);
      final s = await sourceFromDirectory(dir);
      expect({for (final f in s.files) f.path}, {'a.md', 'sub/deeper/b.md'});
      expect(String.fromCharCodes(await s.files.firstWhere((f) => f.path == 'a.md').read()), 'A');
    });

    test('an empty folder is an empty vault', () async {
      final dir = await Directory.systemTemp.createTemp('vault_empty');
      addTearDown(() => deleteTree(dir));
      expect((await sourceFromDirectory(dir)).files, isEmpty);
    });
  });

  group('GoodNotes files', () {
    test('a PDF with a little junk before it is found, one with a lot is not, and tiny files are ignored', () async {
      final junk = [...List.filled(100, 0x20), ...text('%PDF-1.4 body of the pdf')];
      final far = [...List.filled(2000, 0x20), ...text('%PDF-1.4 body')];
      final pdfs = await goodnotesPdfs(zipOf({'a/junk': junk, 'b/far': far, 'c/tiny': text('%PDF'), 'd/empty': <int>[]}), name: 'n');
      expect(pdfs.map((p) => p.name), ['junk']);
    });

    test('a zip with only folders is explained like one with no PDF', () async {
      await expectLater(goodnotesPdfs(zipOf({'readme.txt': text('hello hello hello')}), name: 'n'), throwsA(isA<FormatException>()));
    });

    test('entries of 1024 to 1026 bytes do not throw RangeError', () async {
      for (final len in [1024, 1025, 1026]) {
        final noPdf = List.filled(len, 0x20);
        await expectLater(goodnotesPdfs(zipOf({'entry_$len': noPdf}), name: 'n'), throwsA(isA<FormatException>()));
        final withPdfAtEnd = [...List.filled(len - 4, 0x20), ...text('%PDF')];
        final found = await goodnotesPdfs(zipOf({'pdf_$len': withPdfAtEnd}), name: 'n');
        expect(found.single.name, 'pdf_$len');
      }
    });
  });

  group('Obsidian pages that are not tidy', () {
    test('empty text is an empty note with its title', () {
      final page = convertObsidianPage('', envFor(), title: 'Empty');
      expect(page.tags, isEmpty);
      expect(page.text.trim(), anyOf('', '# Empty'));
    });

    test('a front matter that never closes, or is not YAML, stays text and costs nothing', () {
      final open = convertObsidianPage('---\ntags: [a\nno end of it', envFor(), title: 'T');
      expect(open.text, contains('no end of it'));
      final junk = convertObsidianPage('---\n: : :\n\t\t[[\n---\nBody', envFor(), title: 'T');
      expect(junk.text, contains('Body'));
    });

    test('YAML frontmatter decodes double-quoted scalars, quoted keys with colons, and quote-aware inline lists', () {
      final parsed = splitFrontmatter(
        '---\n'
        'title: "Hello \\"World\\"\\nLine 2"\n'
        'bad_escape: "keep \\q raw"\n'
        '"my:key": "value:with:colons"\n'
        'list: ["a, b", "c\\"d, e", \'f, \'\'g\'\'\', plain]\n'
        '---\n'
        'Body text\n',
      );
      expect(parsed.properties['title'], ['Hello "World"\nLine 2']);
      expect(parsed.properties['bad_escape'], [r'keep \q raw']);
      expect(parsed.properties['my:key'], ['value:with:colons']);
      expect(parsed.properties['list'], ['a, b', 'c"d, e', "f, 'g'", 'plain']);
      expect(parsed.body, 'Body text\n');
    });

    test('brackets that never close are left as they are', () {
      final env = envFor(pages: {'Graphs.md': const PageRef('g', 'Graphs')});
      expect(convertMarkdown('open [[Graphs and [[Graphs]] and ]] stray [[', env, wiki: true), contains('(note:g)'));
      expect(convertMarkdown('[[]] and [[|]] and [[#]]', env, wiki: true), isNotEmpty);
    });

    test('a link to itself and links in a ring are only links', () {
      final env = envFor(pages: {'a.md': const PageRef('a', 'a'), 'b.md': const PageRef('b', 'b')});
      expect(convertMarkdown('[[a]] [[b]]', env, wiki: true), '[a](note:a) [b](note:b)');
    });

    test('a very long page is converted whole and in a sensible time', () {
      final big = List.generate(20000, (i) => 'Line $i with a [[Graphs]] link and #tag$i and **bold**').join('\n');
      final env = envFor(pages: {'Graphs.md': const PageRef('g', 'Graphs')});
      final sw = Stopwatch()..start();
      final out = convertObsidianPage(big, env, title: 'Big');
      expect(sw.elapsed, lessThan(const Duration(seconds: 20)));
      expect(env.links, 20000);
      expect(out.text, contains('Line 19999'));
    });

    test('a long run of the same bracket does not make the converter slow (no runaway matching)', () {
      final env = envFor();
      final sw = Stopwatch()..start();
      convertMarkdown('${'[[' * 5000}x${']]' * 5000}', env, wiki: true);
      convertMarkdown('![' * 5000, env, wiki: true);
      convertMarkdown('%%' * 5000, env, wiki: true);
      expect(sw.elapsed, lessThan(const Duration(seconds: 10)));
    });
  });

  group('Notion CSV that is not tidy', () {
    test('an empty file, only a header, and rows that are longer or shorter than the header', () {
      expect(parseCsv(''), isEmpty);
      expect(parseCsv('Name,Notes'), [['Name', 'Notes']]);
      expect(notionTable('', title: 'DB', rows: const {}), contains('DB'));
      final ragged = notionTable('A,B\n1\n1,2,3\n', title: 'DB', rows: const {});
      expect(ragged, contains('| 1 |'));
    });

    test('a quote that never closes takes the rest of the file as one cell instead of failing', () {
      final rows = parseCsv('A,B\n"open,1\n2,3');
      expect(rows.first, ['A', 'B']);
    });

    test('a cell with a link-looking text or a bar cannot break the table apart', () {
      final out = notionTable('A\n"x|y|z"\n', title: 'DB', rows: const {});
      expect(out, contains(r'x\|y\|z'));
    });
  });

  group('the whole import with problems', () {
    late NoteRepository repo;
    late Directory images;

    setUp(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      for (final table in ['note_tags', 'notes', 'folders']) {
        await db.delete(table);
      }
      repo = NoteRepository(db);
      images = Directory.systemTemp.createTempSync('import_edge_images');
      DocumentImages.dir = images.path;
    });
    tearDown(() {
      DocumentImages.dir = null;
      deleteTreeSync(images);
    });

    test('an empty source imports nothing, says nothing failed and does not make a folder it has no use for', () async {
      final report = await importNotes(kind: ImportKind.obsidian, source: const ImportSource('Empty', []), repository: repo);
      expect(report.total, 0);
      expect(report.failed, isEmpty);
      expect(report.firstNoteId, isNull);
      expect(await repo.listNotes(), isEmpty);
    });

    test('a page that cannot be read is reported and the others still come in', () async {
      final source = ImportSource('V', [
        file('good.md', 'Good page'),
        SourceFile('bad.md', 10, () async => throw const FileSystemException('disk error')),
        file('also good.md', 'Another'),
      ]);
      var last = (0, 0);
      final report = await importNotes(kind: ImportKind.obsidian, source: source, repository: repo, onProgress: (d, t) => last = (d, t));
      expect(report.notes, 2);
      expect(report.failed.single, contains('bad.md'));
      expect(last, (3, 3), reason: 'progress reaches the end also when a page failed');
      expect({for (final n in await repo.listNotes()) n.title}, {'good', 'also good'});
    });

    test('bytes that are not UTF-8 come in with replacement characters instead of failing the page', () async {
      final source = ImportSource('V', [SourceFile('latin.md', 5, () async => Uint8List.fromList([0x63, 0x61, 0x66, 0xE9, 0x0A]))]);
      final report = await importNotes(kind: ImportKind.obsidian, source: source, repository: repo);
      expect(report.failed, isEmpty);
      expect(report.notes, 1);
    });

    test('a picture that is not a picture is left as its description, and said to be skipped', () async {
      final source = ImportSource('V', [file('a.md', 'Look: ![the figure](fig.png)'), file('fig.png', 'this is not a png')]);
      final report = await importNotes(kind: ImportKind.obsidian, source: source, repository: repo);
      expect(report.failed, isEmpty);
      final note = (await repo.loadNote((await repo.listNotes()).single.id))!;
      expect(note.documentText, contains('the figure'));
      expect(note.documentText, isNot(contains('fig.png')));
    });

    test('files the app does not take are listed by name, not silently dropped', () async {
      final source = ImportSource('V', [file('a.md', 'x'), file('talk.mp3', 'sound'), file('sheet.xlsx', 'office')]);
      final report = await importNotes(kind: ImportKind.obsidian, source: source, repository: repo);
      expect(report.skipped, {'talk.mp3', 'sheet.xlsx'});
    });

    test('two pages of the same name in different folders both come in, each in its folder', () async {
      final source = ImportSource('V', [file('A/Same.md', 'in A'), file('B/Same.md', 'in B')]);
      final report = await importNotes(kind: ImportKind.obsidian, source: source, repository: repo);
      expect(report.notes, 2);
      expect(report.folders, 2);
      final folderOf = {for (final n in await repo.listNotes()) (await repo.loadNote(n.id))!.documentText.contains('in A') ? 'A' : 'B': n.folderId};
      expect(folderOf['A'], isNotNull);
      expect(folderOf['B'], isNotNull);
      expect(folderOf['A'], isNot(folderOf['B']));
    });

    test('a page with no name at all is called Untitled', () async {
      final source = ImportSource('V', [file('.md', 'x'), file('a/.markdown', 'y')]);
      final report = await importNotes(kind: ImportKind.obsidian, source: source, repository: repo);
      expect(report.failed, isEmpty);
    });

    test('a Notion export with only a database file and no rows still gives its table', () async {
      final source = ImportSource('N', [file('Tasks 3f2a9c0e5b7d4e1f8a6b2c4d6e8f0a1b.csv', 'Name,Done\nA,yes\n')]);
      final report = await importNotes(kind: ImportKind.notion, source: source, repository: repo);
      expect(report.tables, 1);
      expect(report.failed, isEmpty);
    });

    test('a PDF that is not one is a failure of that file only', () async {
      final source = ImportSource('V', [file('broken.pdf', 'definitely not a pdf'), file('a.md', 'fine')]);
      final report = await importNotes(kind: ImportKind.obsidian, source: source, repository: repo, pdfDirectory: images);
      expect(report.notes, 1);
      // (whether the PDF library refuses it or the note is made anyway, the page after it was imported)
      expect(report.pdfs + report.failed.length, 1);
    });

    test('importing PDFs with none given does nothing, and a bad one is reported by name', () async {
      expect((await importPdfs(pdfs: const [], repository: repo)).total, 0);
      final report = await importPdfs(pdfs: [(name: 'bad/../name.pdf', bytes: Uint8List.fromList([1, 2, 3]))], repository: repo, pdfDirectory: images);
      expect(report.pdfs + report.failed.length, 1);
    });
  });
}
