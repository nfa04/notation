import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/nativeshare/native_share_provider.dart';
import 'package:notes/nativeshare/share_model.dart';
import 'package:notes/nativeshare/shared_folder_sync.dart';
import 'package:notes/review/course.dart';
import 'package:notes/review/deck_share.dart';
import 'package:notes/review/grades.dart';
import 'package:notes/review/timetable.dart';

import '../devicesync/harness.dart';
import '../support/temp_dir.dart';
import 'fake_share_provider.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Device alice, bob;
  late FakeShareHub hub;
  late CardRepository aCards, bCards;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('shared_decks_');
    alice = await Device.create('alice-laptop', root);
    bob = await Device.create('bob-laptop', root);
    hub = FakeShareHub();
    aCards = CardRepository(alice.db, settings: alice.settings);
    bCards = CardRepository(bob.db, settings: bob.settings);
  });
  tearDown(() async {
    await alice.db.close();
    await bob.db.close();
    await deleteTree(root);
  });

  const place = 'Notation Shares/Physics (Notation 3fa9c1)';

  NativeShare given(String rootId) => NativeShare(id: 's1', providerId: 'fake', direction: ShareDirection.outgoing, kind: ShareKind.folder, rootId: rootId, name: 'Physics', place: place, createdAt: 1);
  NativeShare received(String rootId) => NativeShare(
      id: 's1', providerId: 'fake', direction: ShareDirection.incoming, kind: ShareKind.folder, rootId: rootId, name: 'Physics', place: 'alice@$place', role: ShareRole.editor, owner: 'Alice', createdAt: 1);

  Future<void> run(Device d, String user, NativeShare s) async {
    final r = await SharedFolderSync(share: s, provider: hub.as(user), library: d.library, db: d.db, settings: d.settings, deviceId: d.identity.id, deviceName: d.name, retryDelays: const []).run();
    expect(r.sync.problems, isEmpty);
  }

  Future<String> folder(String name) async {
    final f = await alice.repo.createFolder(name);
    await hub.as('alice').share(place, const SharePerson('bob', 'bob'), ShareRole.editor);
    return f;
  }

  Future<List<ReviewCard>> cardsOf(CardRepository c, String group) async => [for (final id in await c.cardIdsIn(group)) (await c.byIds([id]))[id]!];

  /// A deck of Alice's with two cards, one of them answered, given to the course folder [f].
  Future<String> aliceDeck(String f) async {
    final id = await aCards.handDeck('Waves', course: f);
    final group = '${CardRepository.handPrefix}$id';
    final c1 = await aCards.createCard(group, 'What is a wave?', 'A disturbance');
    await aCards.createCard(group, 'Unit of frequency?', 'Hertz');
    await aCards.review((await aCards.byIds([c1]))[c1]!, Recall.good);
    return group;
  }

  group('a shared deck', () {
    test('the bundle has the cards and no review state', () async {
      final f = await folder('Physics');
      final group = await aliceDeck(f);
      final b = (await DeckShare(alice.db, alice.settings).bundleOf(group, folder: f, course: true, owner: 'Alice'))!;
      expect(b.cards, hasLength(2));
      final text = b.encode();
      for (final word in ['"log"', '"base"', 'interval', 'reps', 'lapses', 'stability', 'difficulty', '"due"', 'ease']) {
        expect(text, isNot(contains(word)), reason: word);
      }
      expect(DeckBundle.decode(text)!.cards.map((c) => c['f']), contains('What is a wave?'));
    });

    test('goes to the receiver with its cards, without the owner\'s answers, and keeps the receiver\'s own', () async {
      final f = await folder('Physics');
      final group = await aliceDeck(f);
      await run(alice, 'alice', given(f));
      await run(bob, 'bob', received(f));

      final followed = (await DeckShare(bob.db, bob.settings).followed()).values.single;
      expect(followed.owner, 'Alice');
      expect(followed.name, 'Waves');
      final mine = await cardsOf(bCards, followed.group);
      expect(mine.map((c) => c.card.front), unorderedEquals(['What is a wave?', 'Unit of frequency?']));
      expect(mine.every((c) => c.schedule.reps == 0 && c.schedule.lapses == 0), isTrue, reason: 'Alice answered a card; nobody else sees that');
      expect((await bCards.decks())[followed.group]?.course, f, reason: 'a deck of the course goes into the course');

      final first = mine.firstWhere((c) => c.card.front.startsWith('What'));
      await bCards.review(first, Recall.good);
      final after = (await bCards.byIds([first.id]))[first.id]!;
      expect(after.schedule.reps, 1);

      // Alice edits a card and adds one; her own answers go on
      final aCardIds = await aCards.cardIdsIn(group);
      await aCards.editCard(aCardIds.first, 'What is a wave? (physics)', 'A disturbance that carries energy');
      await aCards.createCard(group, 'Speed of light?', '3e8 m/s');
      await run(alice, 'alice', given(f));
      await run(bob, 'bob', received(f));

      final updated = await cardsOf(bCards, followed.group);
      expect(updated, hasLength(3));
      final edited = updated.firstWhere((c) => c.id == first.id);
      expect(edited.card.front, 'What is a wave? (physics)');
      expect(edited.schedule.reps, 1, reason: 'Bob\'s own review stays');
      expect(edited.schedule.due, after.schedule.due);
      expect((await bCards.log(first.id)).length, 1);
      // and nothing of Bob's came back to Alice
      expect((await aCards.byIds(aCardIds)).values.where((c) => c.schedule.reps > 0), hasLength(1));
      expect(await alice.settings.get('${DeckBundle.keyPrefix}${DeckBundle.idOf(group)}'), isNot(contains('reps')));
    });

    test('a card the receiver deleted, and a deck the receiver deleted, do not come back', () async {
      final f = await folder('Physics');
      await aliceDeck(f);
      await run(alice, 'alice', given(f));
      await run(bob, 'bob', received(f));
      final d = (await DeckShare(bob.db, bob.settings).followed()).values.single;
      final cards = await cardsOf(bCards, d.group);
      await bCards.remove(cards.first.id);
      await run(alice, 'alice', given(f));
      await run(bob, 'bob', received(f));
      expect(await cardsOf(bCards, d.group), hasLength(1));
      await bCards.deleteDeck(d.group);
      await run(alice, 'alice', given(f));
      await run(bob, 'bob', received(f));
      expect(await bCards.cardIdsIn(d.group), isEmpty);
    });

    test('a private copy is the receiver\'s own and does not follow the owner', () async {
      final f = await folder('Physics');
      final group = await aliceDeck(f);
      await run(alice, 'alice', given(f));
      await run(bob, 'bob', received(f));
      final share = DeckShare(bob.db, bob.settings);
      final d = (await share.followed()).values.single;
      final copy = await share.privateCopy(d.group, 'Waves (mine)');
      expect(DeckShare.isFollowedGroup(copy), isFalse);
      final mine = await cardsOf(bCards, copy);
      expect(mine.map((c) => c.card.front), unorderedEquals(['What is a wave?', 'Unit of frequency?']));
      expect(mine.every((c) => c.schedule.reps == 0), isTrue);
      await bCards.editCard(mine.first.id, 'My own question', 'mine');

      await aCards.createCard(group, 'Speed of light?', '3e8 m/s');
      await run(alice, 'alice', given(f));
      await run(bob, 'bob', received(f));
      expect(await cardsOf(bCards, copy), hasLength(2), reason: 'the copy stays as it was made');
      expect((await cardsOf(bCards, copy)).map((c) => c.card.front), contains('My own question'));
      expect(await cardsOf(bCards, d.group), hasLength(3));
    });

    test('a deck can be published into any shared folder, and is no course deck there', () async {
      final f = await folder('Study group');
      final hid = await aCards.handDeck('Loose');
      final group = '${CardRepository.handPrefix}$hid';
      await aCards.createCard(group, 'Q', 'A');
      await DeckShare(alice.db, alice.settings).publish(group, f);
      await run(alice, 'alice', given(f));
      await run(bob, 'bob', received(f));
      final d = (await DeckShare(bob.db, bob.settings).followed()).values.single;
      expect((await bCards.decks())[d.group]?.course, isNull);
      expect(await cardsOf(bCards, d.group), hasLength(1));
    });
  });

  group('a shared course', () {
    test('carries notes, the timetable and the course, but not the owner\'s grades', () async {
      final f = await folder('Physics');
      final n = await alice.note('Waves', 'w');
      await alice.repo.moveNote(n, f);
      final courses = CourseRepository(alice.settings);
      await courses.save(Course(
        folderId: f,
        term: 'Autumn',
        teacher: 'Dr Lee',
        target: 55,
        plans: const ['plan1'],
        parts: const [Assessment(id: 'p1', name: 'Midterm', weight: 2, grade: 88)],
      ));
      final tt = Timetable(folderId: f, slots: [TimetableSlot(id: 'a', weekday: 1, startMinutes: 600, endMinutes: 690, room: 'H1')]);
      await alice.settings.set('${TimetableRepository.keyPrefix}$f', jsonEncode(tt.toJson()));
      await aliceDeck(f);

      await run(alice, 'alice', given(f));
      await run(bob, 'bob', received(f));

      expect(await bob.text(n), 'w');
      final c = CourseRepository(bob.settings);
      await c.load();
      final got = c.of(f)!;
      expect(got.term, 'Autumn');
      expect(got.teacher, 'Dr Lee');
      expect(got.parts.single.name, 'Midterm');
      expect(got.parts.single.grade, isNull, reason: 'grades are the owner\'s');
      expect(got.target, isNull);
      expect(got.plans, isEmpty);
      final t = Timetable.fromJson(jsonDecode((await bob.settings.get('${TimetableRepository.keyPrefix}$f'))!))!;
      expect(t.slots.single.room, 'H1');
      expect(await DeckShare(bob.db, bob.settings).followed(), hasLength(1));
    });

    test('Bob\'s own grades survive an update of the course', () async {
      final f = await folder('Physics');
      final courses = CourseRepository(alice.settings);
      await courses.save(Course(folderId: f, term: 'Autumn', parts: const [Assessment(id: 'p1', name: 'Midterm')]));
      await run(alice, 'alice', given(f));
      await run(bob, 'bob', received(f));
      final bc = CourseRepository(bob.settings);
      await bc.load();
      await bc.save(bc.of(f)!.copyWith(parts: const [Assessment(id: 'p1', name: 'Midterm', grade: 70)]));
      await courses.save(courses.of(f)!.copyWith(term: 'Spring'));
      await run(alice, 'alice', given(f));
      await run(bob, 'bob', received(f));
      await bc.load();
      expect(bc.of(f)!.term, 'Spring');
      expect(bc.of(f)!.parts.single.grade, 70);
    });

    test('a shared timetable update does not change the receiver\'s reminder', () async {
      final f = await folder('Physics');
      final slot = TimetableSlot(id: 'a', weekday: 1, startMinutes: 600, endMinutes: 690);
      final at = TimetableRepository(alice.settings);
      await at.save(Timetable(folderId: f, slots: [slot], remind: true, remindMinutes: 30));
      await run(alice, 'alice', given(f));
      await run(bob, 'bob', received(f));
      final bt = TimetableRepository(bob.settings);
      await bt.load();
      expect(bt.of(f)!.remind, isFalse, reason: 'Alice\'s reminder is hers');
      await bt.save(bt.of(f)!.copyWith(remind: true, remindMinutes: 5));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await at.save(at.of(f)!.copyWith(slots: [slot, slot.copyWith(weekday: 3)], remindMinutes: 45));
      await run(alice, 'alice', given(f));
      await run(bob, 'bob', received(f));
      await bt.load();
      expect(bt.of(f)!.slots, hasLength(2), reason: 'the slots travel');
      expect((bt.of(f)!.remind, bt.of(f)!.remindMinutes), (true, 5));
      expect(await bob.settings.get('${TimetableRepository.keyPrefix}$f'), isNot(contains('remind')));
    });
  });
}
