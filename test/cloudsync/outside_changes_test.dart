import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/outside_changes.dart';

/// Finding what was changed in the cloud folder outside the app, from the listing and the manifests' claims.
void main() {
  /// A fake folder: path -> (etag, hash, id inside). Counts what the detector fetched.
  late Map<String, ({String? etag, String? hash, String? id})> files;
  late List<String> hashed;
  late List<String> idRead;

  setUp(() {
    files = {};
    hashed = [];
    idRead = [];
  });

  void put(String path, String id, {String? hash, String? etag}) => files[path] = (etag: etag ?? 'e-$path', hash: hash ?? 'h-$id', id: id);

  Future<OutsideScan> scan(Map<String, NoteClaim> claims, {Map<String, SeenFile> previous = const {}}) => detectOutsideChanges(
    tree: {for (final e in files.entries) e.key: e.value.etag},
    claims: claims,
    previous: previous,
    hashOf: (p) async {
      hashed.add(p);
      return files[p]!.hash;
    },
    noteIdOf: (p) async {
      idRead.add(p);
      return files[p]!.id;
    },
  );

  Future<List<OutsideChange>> changes(Map<String, NoteClaim> claims) async => (await scan(claims)).changes;

  NoteClaim claim(String path, [Set<String> hashes = const {}, Set<String> other = const {}]) => NoteClaim(path, hashes, otherPaths: other);

  group('nothing changed', () {
    test('a file with the claimed hash at the claimed path is no change', () async {
      put('Biology/Cell.notation', 'a');
      expect(await changes({'a': claim('Biology/Cell.notation', {'h-a'})}), isEmpty);
    });

    test('an empty folder and no claims is nothing', () async {
      expect(await changes({}), isEmpty);
    });

    test('files that are not notes and the bookkeeping folder are ignored', () async {
      put('Biology/readme.txt', 'x');
      put('.notation-sync/devices/d.json', 'x');
      put('.notation-sync/stray.notation', 'x');
      put('.Notation-Sync/stray.notation', 'x');
      put('Biology/', 'x');
      put('notation', 'x');
      put('Biology/notanote.notation.bak', 'x');
      final r = await scan({});
      expect(r.changes, isEmpty);
      expect(hashed, isEmpty);
    });

    test('a case-only rename of a folder or file is the same place', () async {
      put('biology/cell structure.NOTATION', 'a');
      expect(await changes({'a': claim('Biology/Cell structure.notation', {'h-a'})}), isEmpty);
    });
  });

  group('new files', () {
    test('a file no manifest knows is new, with the id inside it', () async {
      put('Inbox.notation', 'n1');
      expect(await changes({}), [const NewFile('Inbox.notation', 'n1')]);
    });

    test('the legacy .uninote ending counts too, with any case', () async {
      put('Old.uninote', 'n1');
      put('Loud.NOTATION', 'n2');
      expect(await changes({}), [const NewFile('Loud.NOTATION', 'n2'), const NewFile('Old.uninote', 'n1')]);
    });

    test('a file whose id is not in the claims is new even where another note is claimed to be (its place was taken)', () async {
      put('A.notation', 'other');
      final c = await changes({'a': claim('A.notation', {'h-a'})});
      expect(c, [const Missing('a', 'A.notation'), const NewFile('A.notation', 'other')]);
    });

    test('two unknown files with the same id: the first is the note, the second a copy of it', () async {
      put('One.notation', 'n');
      put('Two.notation', 'n');
      expect(await changes({}), [const NewFile('One.notation', 'n'), const NewFile('Two.notation', 'n', copyOf: 'One.notation')]);
    });

    test('a file that is not a note (no readable id) is left out, named, and not remembered', () async {
      put('Broken.notation', 'x');
      files['Broken.notation'] = (etag: 'e', hash: 'h', id: null);
      final r = await scan({});
      expect(r.changes, isEmpty);
      expect(r.unreadable, ['Broken.notation']);
      expect(r.seen, isEmpty);
    });
  });

  group('edits', () {
    test('a hash no device wrote at the claimed path is an outside edit', () async {
      put('A.notation', 'a', hash: 'typed-in-nextcloud');
      expect(await changes({'a': claim('A.notation', {'h-a'})}), [const Edited('a', 'A.notation')]);
    });

    test('a hash that matches an older claim of another device is a file mid-upload, not an edit', () async {
      put('A.notation', 'a', hash: 'newer');
      expect(await changes({'a': claim('A.notation', {'older', 'newer'})}), isEmpty);
      put('A.notation', 'a', hash: 'older');
      expect(await changes({'a': claim('A.notation', {'older', 'newer'})}), isEmpty);
    });

    test('an edit with a case-changed path is reported at the path as listed', () async {
      put('a.NOTATION', 'a', hash: 'x');
      expect(await changes({'a': claim('A.notation', {'h-a'})}), [const Edited('a', 'a.NOTATION')]);
    });
  });

  group('moves', () {
    test('the same id at another path is a move (also a rename)', () async {
      put('Biology/Cell structure.notation', 'a');
      expect(await changes({'a': claim('Cell structure.notation', {'h-a'})}), [const Moved('a', 'Cell structure.notation', 'Biology/Cell structure.notation')]);
    });

    test('moved and edited gives both', () async {
      put('New/Name.notation', 'a', hash: 'typed');
      expect(await changes({'a': claim('Old.notation', {'h-a'})}), [const Moved('a', 'Old.notation', 'New/Name.notation'), const Edited('a', 'New/Name.notation')]);
    });

    test('a note that was moved over another one: both are told apart by the id inside', () async {
      put('B.notation', 'a'); // a was moved to where b was claimed
      put('A.notation', 'b');
      final c = await changes({'a': claim('A.notation', {'h-a'}), 'b': claim('B.notation', {'h-b'})});
      expect(c, unorderedEquals([const Moved('a', 'A.notation', 'B.notation'), const Moved('b', 'B.notation', 'A.notation')]));
    });

    test('a place another device recently put the note at is no move, and the note is not missing', () async {
      put('New/A.notation', 'a');
      expect(await changes({'a': claim('A.notation', {'h-a'}, {'New/A.notation'})}), isEmpty);
    });

    test('mid-upload edit at a recent place is still no outside edit', () async {
      put('New/A.notation', 'a', hash: 'newer');
      expect(await changes({'a': claim('A.notation', {'h-a', 'newer'}, {'New/A.notation'})}), isEmpty);
    });
  });

  group('missing', () {
    test('a claimed note that is nowhere is missing', () async {
      expect(await changes({'a': claim('A.notation', {'h-a'})}), [const Missing('a', 'A.notation')]);
    });

    test('several missing notes are all listed, for the confirmation of many deletions', () async {
      final c = await changes({for (final i in ['a', 'b', 'c']) i: claim('$i.notation', {'h-$i'})});
      expect(c, [const Missing('a', 'a.notation'), const Missing('b', 'b.notation'), const Missing('c', 'c.notation')]);
    });

    test('a file at the claimed place that cannot be read (being uploaded) does not make the note missing', () async {
      files['A.notation'] = (etag: 'e', hash: 'partial', id: null);
      expect(await changes({'a': claim('A.notation', {'h-a'})}), isEmpty);
    });

    test('a file that could not be hashed at all is the same', () async {
      files['A.notation'] = (etag: 'e', hash: null, id: 'a');
      expect(await changes({'a': claim('A.notation', {'h-a'})}), isEmpty);
    });
  });

  group('duplicates', () {
    test('two files with the same id: the one at the claimed path is the note, the other is a copy', () async {
      put('A.notation', 'a');
      put('A (copy).notation', 'a');
      expect(await changes({'a': claim('A.notation', {'h-a'})}), [const NewFile('A (copy).notation', 'a', copyOf: 'A.notation')]);
    });

    test('a copy that was edited at the claimed path: the note is edited, the copy is new', () async {
      put('A.notation', 'a', hash: 'edited');
      put('Copy.notation', 'a');
      expect(await changes({'a': claim('A.notation', {'h-a'})}), [const Edited('a', 'A.notation'), const NewFile('Copy.notation', 'a', copyOf: 'A.notation')]);
    });

    test('neither at the claimed place: the one with a known hash is the moved note, the other a copy', () async {
      put('X/A.notation', 'a', hash: 'typed');
      put('Y/A.notation', 'a');
      expect(await changes({'a': claim('A.notation', {'h-a'})}), [const Moved('a', 'A.notation', 'Y/A.notation'), const NewFile('X/A.notation', 'a', copyOf: 'Y/A.notation')]);
    });

    test('a leftover at a place a device recently used, with a known hash, is ignored', () async {
      put('A.notation', 'a');
      put('Old/A.notation', 'a');
      expect(await changes({'a': claim('A.notation', {'h-a'}, {'Old/A.notation'})}), isEmpty);
    });
  });

  group('what is fetched', () {
    test('a file with the same etag as last time is neither hashed nor opened again', () async {
      put('A.notation', 'a', etag: 'v1');
      final first = await scan({'a': claim('A.notation', {'h-a'})});
      expect(hashed, ['A.notation']);
      expect(first.seen['A.notation']!.hash, 'h-a');
      hashed.clear();
      idRead.clear();
      final second = await scan({'a': claim('A.notation', {'h-a'})}, previous: first.seen);
      expect(hashed, isEmpty);
      expect(idRead, isEmpty);
      expect(second.changes, isEmpty);
    });

    test('a changed etag fetches again and sees the edit', () async {
      put('A.notation', 'a', etag: 'v1');
      final first = await scan({'a': claim('A.notation', {'h-a'})});
      put('A.notation', 'a', etag: 'v2', hash: 'typed');
      final second = await scan({'a': claim('A.notation', {'h-a'})}, previous: first.seen);
      expect(hashed, ['A.notation', 'A.notation']);
      expect(second.changes, [const Edited('a', 'A.notation')]);
    });

    test('an unchanged edited file stays an edit until the claims catch up (the seen hash is compared again)', () async {
      put('A.notation', 'a', etag: 'v1', hash: 'typed');
      final first = await scan({'a': claim('A.notation', {'h-a'})});
      hashed.clear();
      final again = await scan({'a': claim('A.notation', {'h-a'})}, previous: first.seen);
      expect(again.changes, [const Edited('a', 'A.notation')]);
      expect(hashed, isEmpty);
      final caught = await scan({'a': claim('A.notation', {'h-a', 'typed'})}, previous: first.seen);
      expect(caught.changes, isEmpty);
    });

    test('files without an etag are always fetched', () async {
      files['A.notation'] = (etag: null, hash: 'h-a', id: 'a');
      final first = await scan({'a': claim('A.notation', {'h-a'})});
      await scan({'a': claim('A.notation', {'h-a'})}, previous: first.seen);
      expect(hashed.length, 2);
    });

    test('the previous scan is found again when only the case of the path changed', () async {
      put('A.notation', 'a', etag: 'v1');
      final first = await scan({'a': claim('A.notation', {'h-a'})});
      files = {'a.notation': files['A.notation']!};
      hashed.clear();
      await scan({'a': claim('A.notation', {'h-a'})}, previous: first.seen);
      expect(hashed, isEmpty);
    });
  });

  group('reading the id from file bytes', () {
    Uint8List zip(Map<String, String> entries) {
      final a = Archive();
      entries.forEach((n, c) => a.add(ArchiveFile.bytes(n, utf8.encode(c))));
      return Uint8List.fromList(ZipEncoder().encode(a));
    }

    test('reads note.id from manifest.json', () {
      final bytes = zip({'manifest.json': jsonEncode({'format': 'uninote', 'version': 1, 'note': {'id': 'abc-1', 'title': 'T'}})});
      expect(noteIdOfFileBytes(bytes), 'abc-1');
    });

    test('is null for anything that is not a note file', () {
      expect(noteIdOfFileBytes(Uint8List.fromList([1, 2, 3])), isNull);
      expect(noteIdOfFileBytes(zip({'other.txt': 'x'})), isNull);
      expect(noteIdOfFileBytes(zip({'manifest.json': 'not json'})), isNull);
      expect(noteIdOfFileBytes(zip({'manifest.json': jsonEncode({'format': 'other', 'note': {'id': 'a'}})})), isNull);
      expect(noteIdOfFileBytes(zip({'manifest.json': jsonEncode({'format': 'uninote', 'note': {}})})), isNull);
      expect(noteIdOfFileBytes(zip({'manifest.json': jsonEncode({'format': 'uninote', 'note': {'id': ''}})})), isNull);
    });
  });
}
