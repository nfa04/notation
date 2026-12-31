import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test('GraphService exposes progress ValueListenable that stays idle on empty generation and updates cleanly', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    final repo = NoteRepository(db);
    final service = GraphService(repo, enabled: () => true);

    expect(service.progress.value.active, isFalse);
    expect(service.progress.value.stage, isEmpty);

    final states = <GraphBuildProgress>[];
    void listener() => states.add(service.progress.value);
    service.progress.addListener(listener);

    final result = await service.generate('notes');
    expect(result, isNull);
    expect(states.any((s) => s.active), isTrue);
    expect(service.progress.value.active, isFalse);

    service.progress.removeListener(listener);
    service.dispose();
  });
}
