// The files made for another app or the printer go again, and nothing else does.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/export/shared_files.dart';
import 'package:path/path.dart' as p;

import '../support/temp_dir.dart';

void main() {
  late Directory root;
  final cache = SharedFiles.cache;
  final copies = SharedFiles.pluginCopies;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('shared_files_');
    SharedFiles.cache = () async => root;
    SharedFiles.pluginCopies = true;
  });

  tearDown(() async {
    SharedFiles.cache = cache;
    SharedFiles.pluginCopies = copies;
    await deleteTree(root);
  });

  Future<File> write(File f, {Duration age = Duration.zero}) async {
    await f.create(recursive: true);
    await f.writeAsString('x');
    await f.setLastModified(DateTime.now().subtract(age));
    return f;
  }

  const old = Duration(hours: 2);

  test('a start removes the old files of its own folders and no other', () async {
    final stale = await write(await SharedFiles.file('a.pdf', noteId: 'n1'), age: old);
    final fresh = await write(await SharedFiles.file('b.pdf', noteId: 'n2'));
    final report = await write(await SharedFiles.file('report.txt'), age: old);
    final copy = await write(File(p.join(root.path, SharedFiles.pluginFolder, 'a.pdf')), age: old);
    final beside = await write(File(p.join(root.path, 'a.pdf')), age: old);
    final elsewhere = await write(File(p.join(root.path, 'other', 'a.pdf')), age: old);

    await SharedFiles.sweep();

    expect([for (final f in [stale, report, copy]) await f.exists()], everyElement(isFalse));
    expect([for (final f in [fresh, beside, elsewhere]) await f.exists()], everyElement(isTrue));
  });

  test('putting a note away removes its files however new, also after a start', () async {
    final one = await write(await SharedFiles.file('a.pdf', noteId: 'n1'));
    final two = await write(await SharedFiles.file('b.pdf', noteId: 'n2'));
    final copy = await write(File(p.join(root.path, SharedFiles.pluginFolder, 'a.pdf')));

    await SharedFiles.sweep();
    await SharedFiles.forgetNote('n1');

    expect(await one.exists(), isFalse);
    expect(await copy.exists(), isFalse);
    expect(await two.exists(), isTrue);
  });

  test('putting away a note that was never shared touches nothing', () async {
    final copy = await write(File(p.join(root.path, SharedFiles.pluginFolder, 'a.pdf')));
    await SharedFiles.forgetNote('n3');
    expect(await copy.exists(), isTrue);
  });
}
