import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/note_delta.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/pdf/pdf_forms.dart';
import 'package:pdf_overlay/pdf_overlay.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'pdf_forms_fixture.dart';
import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  const values = {
    'name': ['Ada Lovelace'],
    '1:agree': ['Yes'],
    'country': ['Germany', 'France'],
    'bio': ['line one\nline two ünï ✓'],
  };

  test('what was filled in is kept in the database and in a note file, and read back', () async {
    final dir = await Directory.systemTemp.createTemp('forms_');
    addTearDown(() => deleteTree(dir));
    final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    final files = NoteFileService(repo, supportDirectory: () async => dir);
    final id = await repo.createNote();
    final note = (await repo.loadNote(id))!;
    expect(note.formValues, isEmpty);
    note.formValues = {for (final e in values.entries) e.key: List.of(e.value)};
    await repo.saveNote(note);
    expect((await repo.loadNote(id))!.formValues, values);
    expect((await repo.loadNote((await files.importBytes((await files.exportBytes(id))!)).noteId))!.formValues, values);

    // taken away again
    final back = (await repo.loadNote(id))!..formValues = {};
    await repo.saveNote(back);
    expect((await repo.loadNote(id))!.formValues, isEmpty);
  });

  test('damaged values in the database or a file are left out, never thrown', () {
    expect(decodeFormValues(null), isEmpty);
    expect(decodeFormValues(''), isEmpty);
    expect(decodeFormValues('not json'), isEmpty);
    expect(decodeFormValues('[1,2]'), isEmpty);
    expect(decodeFormValues('{"a":["x"],"b":"y","c":[1],"d":["p","q"]}'), {
      'a': ['x'],
      'd': ['p', 'q'],
    });
    expect(encodeFormValues({}), isNull);
  });

  test('a database of version 70 gets the column for the values, and keeps its notes', () async {
    final dir = await Directory.systemTemp.createTemp('forms_mig_');
    addTearDown(() => deleteTree(dir));
    final path = '${dir.path}/n.db';
    var db = await AppDatabase.open(path: path);
    final repo = NoteRepository(db);
    final id = await repo.createNote();
    await db.execute('ALTER TABLE notes DROP COLUMN form_values');
    await db.execute('PRAGMA user_version = 70');
    await db.close();

    db = await AppDatabase.open(path: path);
    final again = NoteRepository(db);
    final note = (await again.loadNote(id))!;
    expect(note.formValues, isEmpty);
    note.formValues = {
      'name': ['x']
    };
    await again.saveNote(note);
    expect((await again.loadNote(id))!.formValues, {
      'name': ['x']
    });
    await db.close();
  });

  group('with the others working on the note', () {
    void send(Replica from, NoteData a, Replica to, NoteData b) {
      for (final op in from.localChanges(a)) {
        to.apply(b, op, makeBox: (i) => TextBoxWidgetModel(id: i, position: Offset.zero), saveImage: (i, bytes, e) => '', onNoteField: (f, d) => Replica.applyNoteField(b, f, d));
      }
    }

    test('a value filled in on one copy is on the other, and a value taken back is gone from it', () {
      final ra = Replica('a'), rb = Replica('b');
      final na = NoteData(id: 'n'), nb = NoteData(id: 'n');
      send(ra, na, rb, nb);
      na.formValues['name'] = ['Ada'];
      na.formValues['country'] = ['Germany', 'France'];
      send(ra, na, rb, nb);
      expect(nb.formValues, {
        'name': ['Ada'],
        'country': ['Germany', 'France'],
      });
      // the other copy fills in a different field, and changes one
      nb.formValues['agree'] = ['Yes'];
      nb.formValues['name'] = ['Ada Lovelace'];
      send(rb, nb, ra, na);
      expect(na.formValues, nb.formValues);
      // taken back to what the PDF has
      na.formValues.remove('agree');
      send(ra, na, rb, nb);
      expect(nb.formValues.containsKey('agree'), isFalse);
      expect(nb.formValues['name'], ['Ada Lovelace']);
    });

    test('a copy that was changed while the other was away sends its values as a delta', () {
      final base = NoteData(id: 'n')..formValues['name'] = ['Ada'];
      final digests = NoteDelta.digests(base);
      final copy = NoteData(id: 'n')..formValues.addAll({'name': ['Ada'], 'city': ['Zürich']});
      final ops = NoteDelta.changesSince(copy, digests);
      expect(ops.map((o) => (o.kind, o.id)), [(ElementKind.field, 'city')]);
      final owner = NoteData(id: 'n')..formValues['name'] = ['Ada'];
      final r = Replica('owner');
      r.localChanges(owner);
      for (final op in ops) {
        r.apply(owner, op, makeBox: (i) => TextBoxWidgetModel(id: i, position: Offset.zero), saveImage: (i, bytes, e) => '', onNoteField: (f, d) => Replica.applyNoteField(owner, f, d));
      }
      expect(owner.formValues, {
        'name': ['Ada'],
        'city': ['Zürich'],
      });
      // and one that took the value away says so
      final gone = NoteData(id: 'n');
      expect(NoteDelta.changesSince(gone, digests).map((o) => (o.id, o.deleted)), [('name', true)]);
    });
  });

  group('the fields of a note\'s PDFs', () {
    test('each page of the note has the fields of the page of the file it shows, with the key its value is kept under', () async {
      final dir = await Directory.systemTemp.createTemp('forms_src_');
      addTearDown(() => deleteTree(dir));
      final a = await formPdf(dir);
      final b = await formPdf(dir, fileName: 'b.pdf');
      final source = PdfFormSource.forNote(
        table: NotePdfs([
          NotePdf(name: 'f.pdf', path: a.path, sha256: 'a', pages: 2),
          NotePdf(name: 'b.pdf', path: b.path, sha256: 'b', pages: 2),
        ], const [PdfPageRef(1, 0), PdfPageRef(0, 0), PdfPageRef.blank(), PdfPageRef(1, 1)]),
      );
      Future<List<String>> keys(int page) async => [for (final f in (await source.page(page, 595, 842)).fields) f.key];
      expect(await keys(0), ['1:name', '1:agree', '1:country']);
      expect(await keys(1), ['name', 'agree', 'country']);
      expect(await keys(2), isEmpty, reason: 'a blank page has none');
      expect(await keys(3), ['1:city']);
      expect(await keys(9), isEmpty);
      final first = (await source.page(0, 595, 842)).fields.first;
      expect(first.field.kind, PdfFormKind.text);
      expect(first.places.single.rect.width, closeTo(200, 0.5));
      expect((await source.all()).map((f) => f.key), ['name', 'agree', 'country', 'city', '1:name', '1:agree', '1:country', '1:city']);

      // one file, its pages as they are; a file that is not there or not a PDF has no fields and is no error
      final one = PdfFormSource.forNote(path: a.path);
      expect([for (final f in (await one.page(1, 595, 842)).fields) f.key], ['city']);
      File('${dir.path}/junk.pdf').writeAsStringSync('not a pdf');
      expect(await PdfFormSource.forNote(path: '${dir.path}/junk.pdf').all(), isEmpty);
      expect(await PdfFormSource.forNote(path: '${dir.path}/missing.pdf').all(), isEmpty);
      expect(await PdfFormSource.empty.all(), isEmpty);
    });
  });
}
