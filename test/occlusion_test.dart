import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/ai/fsrs.dart';
import 'package:notes/ai/spaced_repetition.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/devicesync/card_sync.dart';
import 'package:notes/export/anki_export.dart';
import 'package:notes/export/anki_import.dart';
import 'package:notes/screens/occlusion_editor.dart';
import 'package:notes/screens/review_export.dart';
import 'package:notes/screens/review_view.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'support/temp_dir.dart';

Future<Uint8List> _png(int w, int h) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), ui.Paint()..color = const ui.Color(0xFF3366CC));
  final image = await recorder.endRecording().toImage(w, h);
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
  image.dispose();
  return bytes;
}

Future<Database> _db() async {
  final dir = Directory.systemTemp.createTempSync('occlusion_');
  addTearDown(() => deleteTreeSync(dir));
  return AppDatabase.open(path: '${dir.path}/notes.db');
}

/// Lets real time pass (pictures decode, the database answers) until [finder] finds something.
Future<void> _until(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 40 && finder.evaluate().isEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);
  final now = DateTime(2026, 12, 2, 10);
  const boxes = [
    [0.1, 0.1, 0.3, 0.2],
    [0.5, 0.5, 0.2, 0.2],
  ];

  group('the covers of a card', () {
    test('go into the card\'s media and come back, with a place left empty by a box that was taken away', () {
      const base = RegionCard(picture: 'p', width: 40, height: 20, masks: [
        [0.1, 0.1, 0.3, 0.2],
        [0, 0, 0, 0],
        [0.5, 0.5, 0.2, 0.2],
      ], hideAll: true, rev: 3);
      final cards = RegionCard.coverCards(base, labels: ['a', 'b', 'c']);
      expect(cards, hasLength(2), reason: 'none for the empty place');
      final back = RegionCard.of(Flashcard(cards.last.front, cards.last.back, kind: cards.last.kind, media: jsonDecode(jsonEncode(cards.last.media)) as Map<String, Object?>))!;
      expect((back.ask, back.hideAll, back.rev), (2, true, 3));
      expect(back.masks, base.masks);
      expect(cards.last.back, 'c');
      expect(back.coversOn(front: true), hasLength(2), reason: 'the empty place is no cover');
    });

    test('hide one: only the asked cover is on the question; hide all: the others stay, the asked one is marked', () {
      const one = RegionCard(picture: 'p', width: 1, height: 1, masks: boxes, ask: 1);
      expect([for (final c in one.coversOn(front: true)) (c.$2, c.$3)], [(true, true)]);
      expect([for (final c in one.coversOn(front: false)) (c.$2, c.$3)], [(true, false)]);
      final all = one.withCovers(boxes, hideAll: true, ask: 1);
      expect([for (final c in all.coversOn(front: true)) (c.$2, c.$3)], [(false, true), (true, true)]);
      expect([for (final c in all.coversOn(front: false)) (c.$2, c.$3)], [(false, true), (true, false)]);
    });
  });

  test('saving covers makes a card each; editing keeps the card and its history of a box that stays and removes the card of a box taken away', () async {
    final db = await _db();
    final cards = CardRepository(db);
    final id = await cards.putPicture(Uint8List.fromList([1, 2, 3]), width: 40, height: 20);
    final base = RegionCard(picture: id, width: 40, height: 20, note: 'n1', page: 1);
    final first = await cards.saveOcclusion('n1', base.withCovers([...boxes, [0.7, 0.1, 0.2, 0.2]], hideAll: false), labels: ['one', 'two', 'three'], now: now);
    expect((first.added, first.updated, first.removed), (3, 0, 0));
    var all = await cards.all(source: 'n1');
    expect(all, hasLength(3));
    final keep = all.firstWhere((c) => RegionCard.of(c.card)!.ask == 2);
    await cards.review(keep, Recall.good, now: now);
    final dropped = all.firstWhere((c) => RegionCard.of(c.card)!.ask == 1);

    // the middle box goes, the first one is moved, the last one keeps its number
    final edited = await cards.saveOcclusion(
        'n1',
        base.withCovers([
          [0.2, 0.2, 0.3, 0.2],
          [0, 0, 0, 0],
          [0.7, 0.1, 0.2, 0.2],
        ], hideAll: true),
        labels: ['uno', '', 'three'],
        now: now);
    expect((edited.added, edited.updated, edited.removed), (0, 2, 1));
    all = await cards.all(source: 'n1');
    expect(all.map((c) => c.id), isNot(contains(dropped.id)));
    expect(all, hasLength(2));
    final kept = all.firstWhere((c) => c.id == keep.id);
    expect(kept.schedule.reps, 1, reason: 'the history of the box that stayed');
    expect(await cards.log(keep.id), hasLength(1));
    final moved = RegionCard.of(all.firstWhere((c) => RegionCard.of(c.card)!.ask == 0).card)!;
    expect((moved.hideAll, moved.rev), (true, 2));
    expect(moved.masks.first, [0.2, 0.2, 0.3, 0.2]);
    expect(all.firstWhere((c) => RegionCard.of(c.card)!.ask == 0).card.back, 'uno');
    expect(await cards.picture(id), isNotNull);
    expect(await db.query('sync_tombstones', where: 'id = ?', whereArgs: [dropped.id]), hasLength(1));
    await db.close();
  });

  testWidgets('the editor: draw two boxes, save two cards; later delete one box, one card is left and the other keeps its history', (tester) async {
    late Database db;
    late CardRepository cards;
    late Uint8List png;
    await tester.runAsync(() async {
      db = await _db();
      cards = CardRepository(db);
      png = await _png(40, 20);
    });
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> settle() => tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150))).then((_) => tester.pump(const Duration(milliseconds: 100)));

    int? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => result = await openOcclusionEditor(context, cards, png: png, source: 'n1'),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await _until(tester, find.byKey(const ValueKey('occlusion-area')));
    expect(find.byKey(const ValueKey('occlusion-area')), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('occlusion-save'))).onPressed, isNull, reason: 'no box yet');

    final area = tester.getRect(find.byKey(const ValueKey('occlusion-area')));
    await tester.dragFrom(area.topLeft + Offset(area.width * 0.1, area.height * 0.1), Offset(area.width * 0.3, area.height * 0.3));
    await tester.pump();
    await tester.dragFrom(area.topLeft + Offset(area.width * 0.6, area.height * 0.5), Offset(area.width * 0.3, area.height * 0.3));
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('occlusion-label-0')), 'Nucleus');
    await tester.tap(find.byKey(const ValueKey('occlusion-hide-all')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('occlusion-save')));
    await settle();
    await settle();
    await tester.pump(const Duration(seconds: 1));
    expect(result, 2);
    var all = <ReviewCard>[];
    await tester.runAsync(() async => all = await cards.all(source: 'n1'));
    expect(all, hasLength(2));
    final asked = {for (final c in all) RegionCard.of(c.card)!.ask: c};
    expect(asked[0]!.card.back, 'Nucleus');
    expect(RegionCard.of(asked[0]!.card)!.hideAll, isTrue);
    expect(RegionCard.of(asked[1]!.card)!.masks, hasLength(2));
    await tester.runAsync(() => cards.review(asked[1]!, Recall.good, now: now));

    // again: the existing covers are there; take the first away
    await tester.tap(find.text('open'));
    await _until(tester, find.byKey(const ValueKey('occlusion-label-0')));
    expect(find.byKey(const ValueKey('occlusion-label-0')), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const ValueKey('occlusion-label-0'))).controller!.text, 'Nucleus');
    final a2 = tester.getRect(find.byKey(const ValueKey('occlusion-area')));
    await tester.tapAt(a2.topLeft + Offset(a2.width * 0.2, a2.height * 0.2));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('occlusion-delete')));
    await tester.pump();
    expect(find.byKey(const ValueKey('occlusion-label-0')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('occlusion-save')));
    await settle();
    await settle();
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() async => all = await cards.all(source: 'n1'));
    expect(all, hasLength(1));
    expect(all.single.id, asked[1]!.id);
    expect(all.single.schedule.reps, 1);
    await tester.runAsync(() => db.close());
  });

  testWidgets('the review shows the picture with the covers in both ways, on a phone', (tester) async {
    late Database db;
    late CardRepository cards;
    await tester.runAsync(() async {
      db = await _db();
      cards = CardRepository(db);
      final id = await cards.putPicture(await _png(40, 20), width: 40, height: 20);
      await cards.saveOcclusion('n1', RegionCard(picture: id, width: 40, height: 20, note: 'n1').withCovers(boxes, hideAll: true), now: now);
    });
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: ReviewScreen(cards: cards, clock: () => now)));
    await _until(tester, find.byKey(const ValueKey('card-picture')));
    expect(find.byKey(const ValueKey('card-picture')), findsOneWidget);
    expect(find.byKey(const ValueKey('edit-occlusion')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.runAsync(() => db.close());
  });

  test('covers travel to another library; the newer edit wins on both', () async {
    final a = await _db(), b = await _db();
    final ca = CardRepository(a), cb = CardRepository(b);
    final sa = CardSync(a, scheduler: () async => Fsrs()), sb = CardSync(b, scheduler: () async => Fsrs());
    final png = await _png(40, 20);
    final id = await ca.putPicture(png, width: 40, height: 20);
    final base = RegionCard(picture: id, width: 40, height: 20, note: 'n1');
    await ca.saveOcclusion('n1', base.withCovers(boxes, hideAll: false), labels: ['x', 'y'], now: now);
    final deck = await sa.deck('n1');
    final p = (await sa.picture(id))!;
    expect(await sb.applyPicture(id, p.png, p.width, p.height), isTrue);
    await sb.applyDeck('n1', deck);
    var theirs = await cb.all(source: 'n1');
    expect(theirs, hasLength(2));
    expect(RegionCard.of(theirs.first.card)!.masks, boxes);

    // an edit on b (a higher rev with JSON that sorts later) still wins over the old version
    await cb.saveOcclusion('n1', base.withCovers([
      [0.9, 0.9, 0.05, 0.05],
      boxes[1],
    ], hideAll: true), labels: ['x', 'y'], now: now.add(const Duration(hours: 1)));
    await sa.applyDeck('n1', await sb.deck('n1'));
    await sb.applyDeck('n1', await sa.deck('n1'));
    for (final c in [ca, cb]) {
      final got = await c.all(source: 'n1');
      expect(got.map((e) => RegionCard.of(e.card)!.masks.first), everyElement([0.9, 0.9, 0.05, 0.05]));
      expect(got.every((e) => RegionCard.of(e.card)!.hideAll), isTrue);
    }
    await a.close();
    await b.close();
  });

  test('the Anki package has the Image Occlusion note type with the covers as parts of the picture, and the cards come back', () async {
    final db = await _db();
    final cards = CardRepository(db);
    final png = await _png(40, 20);
    final id = await cards.putPicture(png, width: 40, height: 20);
    await cards.saveOcclusion(
        'n1',
        RegionCard(picture: id, width: 40, height: 20, note: 'n1').withCovers([
          [0.1, 0.2, 0.3, 0.1],
          [0, 0, 0, 0],
          [0.5, 0.5, 0.25, 0.125],
        ], hideAll: true),
        labels: ['Nucleus', '', 'Membrane'],
        now: now);
    final anki = [for (final c in await cards.all()) await ankiCardOf(c, deck: 'Biology', cards: cards, occlusionNotes: true)];
    final work = Directory.systemTemp.createTempSync('occlusion_anki');
    addTearDown(() => deleteTreeSync(work));
    final bytes = await ankiPackage(anki, workDirectory: work, now: now);
    final zip = ZipDecoder().decodeBytes(bytes);
    final media = jsonDecode(utf8.decode(zip.findFile('media')!.content)) as Map<String, dynamic>;
    expect(media.values.where((n) => (n as String).startsWith('notation-original-')), hasLength(1));
    final file = File('${work.path}/c.anki2')..writeAsBytesSync(zip.findFile('collection.anki2')!.content);
    final col = await databaseFactoryFfi.openDatabase(file.path, options: OpenDatabaseOptions(readOnly: true, singleInstance: false));
    final models = jsonDecode((await col.query('col')).single['models'] as String) as Map;
    final io = models.values.cast<Map>().singleWhere((m) => m['name'] == 'Notation: Image Occlusion');
    expect([for (final f in io['flds'] as List) (f as Map)['name']], ['Occlusion', 'Image', 'Header', 'Back Extra', 'Comments']);
    expect(io['type'], 1);
    final notes = await col.query('notes');
    expect(notes, hasLength(1), reason: 'one note for the picture');
    final fields = (notes.single['flds'] as String).split('\x1f');
    expect(fields[0],
        '{{c1::image-occlusion:rect:left=.1000:top=.2000:width=.3000:height=.1000:oi=1}}<br>{{c3::image-occlusion:rect:left=.5000:top=.5000:width=.2500:height=.1250:oi=1}}');
    expect(fields[1], startsWith('<img src="notation-'));
    expect(fields[4], '1: Nucleus<br>3: Membrane');
    expect((await col.query('cards', orderBy: 'ord')).map((c) => c['ord']), [0, 2]);
    await col.close();

    // and an import of it gives the cards back, each asking for its cover
    final read = await readAnkiPackage(bytes, workDirectory: work, now: now);
    expect(read, hasLength(2));
    expect([for (final c in read) c.regionMedia!['ask']], [0, 2]);
    expect([for (final c in read) c.back], ['Nucleus', 'Membrane']);
    expect(read.first.picture, png);

    // with the note type off, the covers are drawn into two pictures (the fallback for an Anki before 23.10)
    final plain = await ankiCardOf((await cards.all()).first, deck: 'Biology', cards: cards, occlusionNotes: false);
    expect((plain.occlusion, plain.frontPicture != null, plain.backPicture != null), (null, true, true));
    await db.close();
  });

  test('the Occlusion field writes nothing for an empty place and keeps hide-one covers without oi', () {
    expect(ankiOcclusionText(const [[0, 0, 0, 0], [0.25, 0.5, 0.5, 0.25]], hideAll: false), '{{c2::image-occlusion:rect:left=.2500:top=.5000:width=.5000:height=.2500}}');
  });
}
