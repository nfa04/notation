import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/note_sort.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Database db;
  late NoteRepository repo;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('note_pagination_');
    db = await AppDatabase.open(path: '${root.path}/n.db');
    repo = NoteRepository(db);
  });

  tearDown(() async {
    if (db.isOpen) await db.close();
    await deleteTree(root);
  });

  Future<({String folderA, String folderB, List<String> allIds})> seedLibrary() async {
    final folderA = await repo.createFolder('Alpha');
    final folderB = await repo.createFolder('Beta');
    final allIds = <String>[];
    final baseMs = DateTime(2026, 1, 1).millisecondsSinceEpoch;

    await db.transaction((txn) async {
      for (var i = 0; i < 150; i++) {
        final id = 'n-${i.toString().padLeft(3, '0')}';
        allIds.add(id);
        final folderId = switch (i % 3) {
          0 => folderA,
          1 => folderB,
          _ => null,
        };
        final favorite = i % 5 == 0 ? 1 : 0;
        final lockMode = i % 15 == 0 ? 1 : (i % 15 == 7 ? 2 : 0);
        final isPdf = i % 4 == 0;
        // Include untitled, locked notes with extreme real titles, duplicate titles, and mixed casing.
        final String title;
        if (i % 15 == 0) {
          title = 'AAA Locked Secret $i';
        } else if (i % 15 == 7) {
          title = 'ZZZ Locked Secret $i';
        } else if (i == 2 || i == 41) {
          title = '';
        } else if (i == 14 || i == 83) {
          title = 'Untitled Note';
        } else if (i % 10 == 3) {
          title = 'Same Title';
        } else {
          final letter = String.fromCharCode(65 + ((i * 7) % 26));
          final lower = i.isEven ? letter : letter.toLowerCase();
          title = '${lower}Note-${(150 - i).toString().padLeft(3, '0')}';
        }
        // Intentionally introduce duplicate updated_at timestamps every 6 notes to test tie-breaking.
        final updatedAt = baseMs + (i ~/ 6) * 10000;
        await txn.insert('notes', {
          'id': id,
          'title': title,
          'folder_id': folderId,
          'favorite': favorite,
          'lock_mode': lockMode,
          'pdf_name': isPdf ? 'doc_$i.pdf' : null,
          'pdf_path': isPdf ? '/tmp/doc_$i.pdf' : null,
          'created_at': updatedAt,
          'updated_at': updatedAt,
        });
      }

      // Add trashed notes across scopes to verify they are excluded everywhere.
      for (var j = 0; j < 10; j++) {
        await txn.insert('notes', {
          'id': 'trash-$j',
          'title': 'Trashed $j',
          'folder_id': j.isEven ? folderA : null,
          'favorite': j % 2 == 0 ? 1 : 0,
          'lock_mode': j == 0 ? 1 : 0,
          'created_at': baseMs,
          'updated_at': baseMs + 999999,
          'deleted_at': baseMs + 1000000,
        });
      }
    });

    return (folderA: folderA, folderB: folderB, allIds: allIds);
  }

  test('listNotesPage matches sortNotes across all NoteSort modes and starredFirst', () async {
    await seedLibrary();
    final all = await repo.listNotes();
    expect(all.length, 150);

    for (final sort in NoteSort.values) {
      for (final starredFirst in const [true, false]) {
        final expected = sortNotes(all, sort, starredFirst: starredFirst);
        final p0 = await repo.listNotesPage(sort: sort, starredFirst: starredFirst, limit: 50, offset: 0);
        final p1 = await repo.listNotesPage(sort: sort, starredFirst: starredFirst, limit: 50, offset: 50);
        final p2 = await repo.listNotesPage(sort: sort, starredFirst: starredFirst, limit: 50, offset: 100);
        final p3 = await repo.listNotesPage(sort: sort, starredFirst: starredFirst, limit: 50, offset: 150);

        expect(p0.map((n) => n.id).toList(), expected.sublist(0, 50).map((n) => n.id).toList(), reason: 'sort=$sort starredFirst=$starredFirst page 0');
        expect(p1.map((n) => n.id).toList(), expected.sublist(50, 100).map((n) => n.id).toList(), reason: 'sort=$sort starredFirst=$starredFirst page 1');
        expect(p2.map((n) => n.id).toList(), expected.sublist(100, 150).map((n) => n.id).toList(), reason: 'sort=$sort starredFirst=$starredFirst page 2');
        expect(p3, isEmpty);

        final combined = [...p0, ...p1, ...p2].map((n) => n.id).toList();
        expect(combined.toSet().length, 150);
      }
    }
  });

  test('locked notes sort by shownTitle rather than stored title', () async {
    await db.insert('notes', {
      'id': 'locked-a',
      'title': 'AAA real title',
      'lock_mode': 1,
      'created_at': 1000,
      'updated_at': 1000,
    });
    await db.insert('notes', {
      'id': 'open-b',
      'title': 'Bravo',
      'lock_mode': 0,
      'created_at': 2000,
      'updated_at': 2000,
    });
    await db.insert('notes', {
      'id': 'open-m',
      'title': 'Mango',
      'lock_mode': 0,
      'created_at': 3000,
      'updated_at': 3000,
    });

    final asc = await repo.listNotesPage(sort: NoteSort.titleAscending, starredFirst: false);
    // 'Bravo' < 'Locked note' < 'Mango'
    expect(asc.map((n) => n.id).toList(), ['open-b', 'locked-a', 'open-m']);
  });

  test('listNotesPage filters by folderId, unfiledOnly, favoritesOnly, and onlyIds', () async {
    final seeded = await seedLibrary();
    final all = await repo.listNotes();

    final inA = await repo.listNotesPage(folderId: seeded.folderA, limit: 200);
    expect(
      inA.map((n) => n.id).toList(),
      sortNotes(all.where((n) => n.folderId == seeded.folderA), NoteSort.changed).map((n) => n.id).toList(),
    );

    final unfiled = await repo.listNotesPage(unfiledOnly: true, limit: 200);
    expect(
      unfiled.map((n) => n.id).toList(),
      sortNotes(all.where((n) => n.folderId == null), NoteSort.changed).map((n) => n.id).toList(),
    );

    final favs = await repo.listNotesPage(favoritesOnly: true, limit: 200);
    expect(
      favs.map((n) => n.id).toList(),
      sortNotes(all.where((n) => n.favorite), NoteSort.changed).map((n) => n.id).toList(),
    );

    final favsInB = await repo.listNotesPage(folderId: seeded.folderB, favoritesOnly: true, limit: 200);
    expect(
      favsInB.map((n) => n.id).toList(),
      sortNotes(all.where((n) => n.folderId == seeded.folderB && n.favorite), NoteSort.changed).map((n) => n.id).toList(),
    );

    expect(await repo.listNotesPage(onlyIds: const {}), isEmpty);

    final subsetIds = seeded.allIds.where((id) => id.endsWith('0') || id.endsWith('5')).toSet();
    final subsetPage0 = await repo.listNotesPage(onlyIds: subsetIds, sort: NoteSort.titleAscending, limit: 10, offset: 0);
    final subsetPage1 = await repo.listNotesPage(onlyIds: subsetIds, sort: NoteSort.titleAscending, limit: 10, offset: 10);
    final expectedSubset = sortNotes(all.where((n) => subsetIds.contains(n.id)), NoteSort.titleAscending);
    expect([...subsetPage0, ...subsetPage1].map((n) => n.id).toList(), expectedSubset.take(20).map((n) => n.id).toList());
  });

  test('listNotesPage handles >500 onlyIds safely past SQLite parameter limit', () async {
    final ids = <String>{};
    await db.transaction((txn) async {
      for (var i = 0; i < 620; i++) {
        final id = 'big-${i.toString().padLeft(4, '0')}';
        ids.add(id);
        await txn.insert('notes', {
          'id': id,
          'title': 'Note ${(620 - i).toString().padLeft(4, '0')}',
          'favorite': i % 7 == 0 ? 1 : 0,
          'created_at': 1000 + i,
          'updated_at': 1000 + i,
        });
      }
    });

    final all = await repo.listNotes();
    final expected = sortNotes(all, NoteSort.titleAscending, starredFirst: true);

    final p0 = await repo.listNotesPage(onlyIds: ids, sort: NoteSort.titleAscending, starredFirst: true, limit: 250, offset: 0);
    final p1 = await repo.listNotesPage(onlyIds: ids, sort: NoteSort.titleAscending, starredFirst: true, limit: 250, offset: 250);
    final p2 = await repo.listNotesPage(onlyIds: ids, sort: NoteSort.titleAscending, starredFirst: true, limit: 250, offset: 500);
    final p3 = await repo.listNotesPage(onlyIds: ids, sort: NoteSort.titleAscending, starredFirst: true, limit: 250, offset: 620);

    expect(p0.map((n) => n.id).toList(), expected.sublist(0, 250).map((n) => n.id).toList());
    expect(p1.map((n) => n.id).toList(), expected.sublist(250, 500).map((n) => n.id).toList());
    expect(p2.map((n) => n.id).toList(), expected.sublist(500, 620).map((n) => n.id).toList());
    expect(p3, isEmpty);
  });

  test('noteScopeCounts and noteIdsInFolders return accurate non-trashed counts and ids', () async {
    final seeded = await seedLibrary();
    final counts = await repo.noteScopeCounts();
    expect(counts.all, 150);
    expect(counts.favorites, 30); // i % 5 == 0 for 0..149 -> 30
    expect(counts.unfiled, 50); // i % 3 == 2 for 0..149 -> 50

    expect(await repo.noteIdsInFolders(const {}), isEmpty);

    final inA = await repo.noteIdsInFolders({seeded.folderA});
    final inAOpen = await repo.noteIdsInFolders({seeded.folderA}, excludeLocked: true);
    expect(inA.length, 50);
    // folderA has i % 3 == 0; locked are i % 15 == 0 (10 notes) and i % 15 == 7 (none divisible by 3).
    expect(inAOpen.length, 40);
    expect(inA.any((id) => id.startsWith('trash-')), isFalse);

    final both = await repo.noteIdsInFolders({seeded.folderA, seeded.folderB});
    expect(both.length, 100);

    // >500 folderIds chunking check
    final manyFolders = {seeded.folderA, for (var i = 0; i < 550; i++) 'missing-folder-$i'};
    final chunked = await repo.noteIdsInFolders(manyFolders);
    expect(chunked.length, 50);
  });
}
