import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/brush_library.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/extensions/extension_brush_desc.dart';
import 'package:notes/models/brush.dart';
import 'package:notes/models/brush_build.dart';
import 'package:notation_content/models/brush_desc.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

void main() {
  sqfliteFfiInit();
  setUpAll(AppDatabase.initFfi);

  const id = 'ext:inks/nib';
  const params = BrushParams(width: 2.5, pressure: 0.7, smoothing: 0.4, taper: 0.3, opacity: 0.8, jitter: 0.2, nibAngle: -45, nibFlatness: 0.3);

  void extensionOn() {
    Brushes.sync('ext:', const [ParamBrush(id, 'Nib', params)]);
    CustomBrushes.syncInstalledExtension({id: descOfExtensionBrush('Nib', params)});
  }

  void extensionOff() {
    Brushes.sync('ext:', const []);
    CustomBrushes.syncInstalledExtension(const {});
    CustomBrushes.syncEmbeddedExtension(const {});
  }

  tearDown(extensionOff);

  late Directory root;
  late Database dbA, dbB;
  late NoteRepository repoA, repoB;
  late NoteFileService serviceA, serviceB;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('extbrush_');
    dbA = await AppDatabase.open(path: '${root.path}/a.db');
    dbB = await AppDatabase.open(path: '${root.path}/b.db');
    repoA = NoteRepository(dbA);
    repoB = NoteRepository(dbB);
    serviceA = NoteFileService(repoA, supportDirectory: () async => Directory('${root.path}/sa').create());
    serviceB = NoteFileService(repoB, supportDirectory: () async => Directory('${root.path}/sb').create());
  });
  tearDown(() async {
    await dbA.close();
    await dbB.close();
    await deleteTree(root);
  });

  Future<String> drawn() async {
    final noteId = await repoA.createNote(title: 'Sketch');
    final n = (await repoA.loadNote(noteId))!;
    n.strokes[0] = [DrawingStroke(id: 's1', color: Colors.black, width: 4, points: [for (var i = 0; i < 8; i++) Offset(i * 9.0, i * 3.0)], brush: id)];
    await repoA.saveNote(n);
    return noteId;
  }

  test('the look of an extension brush is a designed ink brush that draws the same', () {
    final built = descOfExtensionBrush('Nib', params).build(asId: id) as ParamBrush;
    expect(built.id, id);
    expect(built.params.width, 2.5);
    expect(built.params.nibAngle, 135, reason: 'a nib turned half a round looks the same');
    expect(built.params.opacity, 0.8);
  });

  test('the file carries the look of an extension brush, and a device without the extension draws the lines with it, also after a restart', () async {
    extensionOn();
    final bytes = (await serviceA.exportBytes(await drawn()))!;
    final names = ZipDecoder().decodeBytes(bytes).files.map((f) => f.name).where((n) => n.startsWith('brushes/')).toList();
    expect(names, hasLength(1));
    expect(names.single, startsWith('brushes/ext-'));
    final parsed = decodeNoteFile(bytes);
    expect(parsed.brushes, isEmpty, reason: 'not a brush of the menu');
    expect(parsed.extensionBrushes.keys, [id]);

    extensionOff(); // (another device: the extension is not there)
    expect(Brushes.byId(id), isNull);
    final result = await serviceB.importBytes(bytes);
    expect(result.warnings, isEmpty);
    final brush = Brushes.byId(id);
    expect(brush, isA<ParamBrush>());
    expect((brush as ParamBrush).params.width, 2.5);
    expect(Brushes.unlisted, isNot(contains(id)));
    expect(extensionsMissingFor([id]), isEmpty, reason: 'it is drawn right, so nothing to warn about');
    expect(Brushes.creative.map((b) => b.id), isNot(contains(id)));
    final copy = (await repoB.loadNote(result.noteId))!;
    expect(copy.strokes[0]!.single.brush, id);

    // restart: the copy is in the library of the device
    extensionOff();
    expect(Brushes.byId(id), isNull);
    await BrushLibrary(repoB.settings).load();
    expect(Brushes.byId(id), isNotNull);
    // and it travels on in files made on this device
    final again = decodeNoteFile((await serviceB.exportBytes(result.noteId))!);
    expect(again.extensionBrushes.keys, [id]);

    // the extension, when it is there, is the one that draws
    Brushes.sync('ext:', const [ParamBrush(id, 'Nib', BrushParams(width: 9))]);
    expect((Brushes.byId(id) as ParamBrush).params.width, 9);
  });

  test('a note drawn on a device that has the extension keeps the look in its library, so synced devices have it too', () async {
    extensionOn();
    await BrushLibrary(repoA.settings).keepExtensionBrush(id, descOfExtensionBrush('Nib', params));
    final stored = await repoA.settings.allWhere((k) => k.startsWith(BrushLibrary.keyPrefix));
    expect(stored.keys.single, 'brush:$id');
    extensionOff();
    await BrushLibrary(repoA.settings).load();
    expect(Brushes.byId(id), isNotNull);
  });

  test('a file without the look draws the lines with the pen, and a damaged one is left out', () async {
    extensionOn();
    final bytes = (await serviceA.exportBytes(await drawn()))!;
    final archive = ZipDecoder().decodeBytes(bytes);
    final out = Archive();
    for (final f in archive.files) {
      if (f.name.startsWith('brushes/')) continue;
      out.addFile(ArchiveFile(f.name, f.size, f.content));
    }
    out.addFile(ArchiveFile('brushes/ext-bad.strokedesc', 5, [123, 125, 0, 1, 2]));
    final stripped = Uint8List.fromList(ZipEncoder().encode(out));
    extensionOff();
    final parsed = decodeNoteFile(stripped);
    expect(parsed.extensionBrushes, isEmpty);
    expect(parsed.warnings, hasLength(1));
    await serviceB.importBytes(stripped);
    expect(Brushes.byId(id), isNull);
  });
}
