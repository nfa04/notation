import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/mastery_service.dart';

import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  test('the index follows the cards and the evidence log, and the log goes with its note', () async {
    final dir = Directory.systemTemp.createTempSync('mastery_service_');
    addTearDown(() => deleteTreeSync(dir));
    final db = await AppDatabase.open(path: '${dir.path}/notes.db');
    final cards = CardRepository(db), log = MasteryRepository(db);
    final service = MasteryService(cards: cards, log: log, delay: const Duration(milliseconds: 20));
    addTearDown(service.dispose);
    final now = DateTime.now();

    /// Does [act], then waits until the index shows [seen] (it is made again a moment after a change).
    Future<void> after(Future<void> Function() act, bool Function() seen) async {
      await act();
      for (var i = 0; i < 500 && !seen(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    await service.refresh();
    expect(service.index.forNote('n1', now).recall, isNull);
    await after(() => log.add(MasteryEntry.now('n1', 1, page: 0, at: now)), () => service.index.forNote('n1', now).recall != null);
    expect(service.index.forNote('n1', now).recall, isNotNull);
    await after(() => cards.addAll('n2', [const Flashcard('Q', 'A', page: 1)]), () => service.index.forNote('n2', now).cards == 1);
    expect(service.index.forNote('n2', now).cards, 1);
    final c = (await cards.all()).single;
    await after(() => cards.review(c, Recall.good), () => service.index.forNote('n2', now).recall != null);
    expect(service.index.forNote('n2', now).recall, isNotNull);
    await after(() => log.removeNote('n1'), () => service.index.forNote('n1', now).recall == null);
    expect(service.index.forNote('n1', now).recall, isNull);
    expect(await log.all(), isEmpty);
    await db.close();
  });
}
