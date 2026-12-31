import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../ai/flashcards.dart';
import '../ai/fsrs.dart';
import '../core/deck_keys.dart';
import '../data/card_repository.dart';
import '../data/page_move_repository.dart';
import '../data/learning_repository.dart';
import '../data/locked_outgoing.dart';
import '../data/settings_repository.dart';
import '../devicesync/card_sync.dart';
import '../data/picture_refs.dart';
import '../util/whole_number.dart';

/// A deck of flashcards as it is shared with other people: what the cards say (front, back, kind, occlusion regions and their
/// pictures), never how well anyone knows them. A person's schedule (FSRS state), their answers and their mastery stay on their own
/// devices: nothing of it is in a bundle, and nothing in a bundle could set it.
///
/// A bundle travels as the value of the setting `deckshare:<deck id>` through a shared folder (see `SharedExtras`), so it uses the
/// share that is there, with its people and roles. The owner's deck is the truth: receivers get the new and the changed cards, keep
/// their own answers on every card, and may make a private copy that the owner cannot change.
class DeckBundle {
  static const keyPrefix = 'deckshare:';
  static const formatVersion = 1;
  static const maxCards = 5000;
  static const maxBytes = 12 * 1024 * 1024;

  /// Pictures (for occlusion cards) are taken along up to this many bytes in all; a bigger deck is shared without them.
  static const maxPictureBytes = 3 * 1024 * 1024;

  final String id, name, owner;

  /// The library folder whose share carries the deck.
  final String folder;

  /// Whether the deck belongs to the course of [folder] (the receiver then puts it in that course).
  final bool course;

  /// When the content last changed on the owner's side; a digest of the content says that it did.
  final int rev;
  final String digest;
  final List<Map<String, Object?>> cards;
  final Map<String, ({int width, int height, String png})> pictures;

  const DeckBundle({
    required this.id,
    required this.name,
    required this.owner,
    required this.folder,
    required this.course,
    required this.rev,
    required this.digest,
    required this.cards,
    this.pictures = const {},
  });

  static final _id = RegExp(r'^[A-Za-z0-9_-]{1,60}$');

  /// The key of a deck of the owner: the same deck always gets the same one.
  static String idOf(String group) => deckBundleId(group);

  String get key => '$keyPrefix$id';

  String encode() => jsonEncode({
        'v': formatVersion,
        'id': id,
        'name': name,
        'owner': owner,
        'folder': folder,
        if (course) 'course': true,
        'rev': rev,
        'digest': digest,
        'cards': cards,
        if (pictures.isNotEmpty) 'pictures': {for (final e in pictures.entries) e.key: {'w': e.value.width, 'h': e.value.height, 'png': e.value.png}},
      });

  /// Null when [text] is not a bundle this version can use. What is in it is not trusted: only the fields that are known are taken, and
  /// a card that is not of the shape is left out.
  static DeckBundle? decode(String? text) {
    if (text == null || text.isEmpty || text.length > maxBytes) return null;
    try {
      final j = jsonDecode(text);
      if (j is! Map || j['v'] != formatVersion) return null;
      final id = j['id'], name = j['name'], folder = j['folder'], list = j['cards'];
      if (id is! String || !_id.hasMatch(id) || name is! String || folder is! String || list is! List || list.length > maxCards) return null;
      final cards = <Map<String, Object?>>[];
      final seen = <String>{};
      for (final c in list) {
        if (c is! Map) continue;
        final cid = c['id'], f = c['f'], b = c['b'], k = c['k'];
        if (cid is! String || cid.isEmpty || cid.length > 100 || f is! String || b is! String || k is! String || !seen.add(cid)) continue;
        if (k != CardKind.basic && k != CardKind.cloze && k != CardKind.region) continue;
        if (f.length > 20000 || b.length > 20000) continue;
        cards.add({'id': cid, 'f': f, 'b': b, 'k': k, if (c['p'] is int) 'p': c['p'], if (c['m'] is String && (c['m'] as String).length <= 20000) 'm': c['m']});
      }
      final pictures = <String, ({int width, int height, String png})>{};
      final pj = j['pictures'];
      if (pj is Map) {
        for (final e in pj.entries) {
          final v = e.value;
          if (e.key is! String || v is! Map || v['w'] is! int || v['h'] is! int || v['png'] is! String) continue;
          pictures[e.key as String] = (width: v['w'] as int, height: v['h'] as int, png: v['png'] as String);
        }
      }
      return DeckBundle(
        id: id,
        name: name.length > 200 ? name.substring(0, 200) : name,
        owner: j['owner'] is String ? ((j['owner'] as String).length > 80 ? (j['owner'] as String).substring(0, 80) : j['owner'] as String) : '',
        folder: folder,
        course: j['course'] == true,
        rev: j['rev'] is int ? j['rev'] as int : 0,
        digest: j['digest'] is String ? j['digest'] as String : '',
        cards: cards,
        pictures: pictures,
      );
    } catch (_) {
      return null;
    }
  }
}

/// A deck the person publishes into a shared folder.
class PublishedDeck {
  /// The deck as [CardRepository] knows it (`hand:<row>` or the source of the cards).
  final String group;

  /// The folder whose share carries it.
  final String folder;

  /// It is there because it belongs to the course of the folder (not because the person chose the folder for it).
  final bool course;

  const PublishedDeck(this.group, this.folder, this.course);
}

/// A deck that came from somebody else, as the receiver's device knows it.
class FollowedDeck {
  final String id;

  /// The deck here (`hand:shared-<id>`).
  final String group;
  final String owner, name, folder;
  final int rev;

  const FollowedDeck(this.id, this.group, this.owner, this.name, this.folder, this.rev);
}

/// Publishing decks, following decks, and private copies, on one database. Everything about review state stays out: see [DeckBundle].
class DeckShare {
  /// The setting that says a deck is published into a folder's share: `deckpub:<deck id>` -> `{"group": ..., "folder": ...}` (empty: not any more).
  static const publishPrefix = 'deckpub:';

  /// The setting of a deck that is followed: `deckin:<deck id>` -> who gave it and what was taken.
  static const followPrefix = 'deckin:';

  /// The rows of the decks that came from people start with this (`hand:shared-<deck id>`).
  static const groupPrefix = '${CardRepository.handPrefix}shared-';

  final Database db;
  final SettingsRepository settings;

  DeckShare(this.db, this.settings);

  LearningRepository get _learning => LearningRepository(db);

  static bool isFollowedGroup(String group) => group.startsWith(groupPrefix);

  // ---- the owner

  /// What the owner chose to publish: deck group -> folder.
  Future<Map<String, String>> chosen() async {
    final out = <String, String>{};
    for (final e in (await settings.allWhere((k) => k.startsWith(publishPrefix))).entries) {
      try {
        final j = jsonDecode(e.value.value);
        if (j is Map && j['group'] is String && j['folder'] is String) out[j['group'] as String] = j['folder'] as String;
      } catch (_) {}
    }
    return out;
  }

  /// Publishes the deck [group] into the share of [folder]: its cards go to the people the folder is shared with.
  Future<void> publish(String group, String folder) => settings.set('$publishPrefix${DeckBundle.idOf(group)}', jsonEncode({'group': group, 'folder': folder}));

  /// Stops publishing the deck (the people keep the cards they have).
  Future<void> unpublish(String group) async {
    final key = '$publishPrefix${DeckBundle.idOf(group)}';
    if (await settings.get(key) != null) await settings.set(key, '');
  }

  /// The decks that go with the share of [folder]: those the person chose for it, and every deck given to the course of the folder.
  Future<List<PublishedDeck>> publishedIn(String folder) async {
    final out = <PublishedDeck>[];
    final seen = <String>{};
    for (final e in (await chosen()).entries) {
      if (e.value == folder && seen.add(e.key)) out.add(PublishedDeck(e.key, folder, false));
    }
    for (final d in await _learning.list(LearningRepository.decksGroup, kind: 'deck')) {
      if (d.data['course'] != folder) continue;
      final group = d.id.startsWith('src:') ? d.id.substring(4) : '${CardRepository.handPrefix}${d.id}';
      // (what came from somebody else is not given on)
      if (isFollowedGroup(group)) continue;
      if (seen.add(group)) out.add(PublishedDeck(group, folder, true));
    }
    return out;
  }

  /// Where a published deck stands: the folder it is published into, or null.
  Future<String?> publishedFolderOf(String group) async {
    final chose = (await chosen())[group];
    if (chose != null) return chose;
    final row = CardRepository.deckRowId(group);
    if (row == null) return null;
    final item = await _learning.get(row);
    final c = item?.data['course'];
    return c is String && c.isNotEmpty ? c : null;
  }

  Future<String> _nameOf(String group) async {
    final row = CardRepository.deckRowId(group);
    final item = row == null ? null : await _learning.get(row);
    final n = item?.data['name'];
    if (n is String && n.trim().isNotEmpty) return n.trim();
    final note = await db.query('notes', columns: ['title'], where: 'id = ?', whereArgs: [group]);
    if (note.isNotEmpty && (note.single['title'] as String).trim().isNotEmpty) return (note.single['title'] as String).trim();
    return group.startsWith(CardRepository.handPrefix) ? '' : group;
  }

  /// The bundle of the deck [group] as it is now, for [folder]; [kept] is the one published before (its `rev` stays while nothing changed).
  /// Null: no such deck, or nothing in it.
  Future<DeckBundle?> bundleOf(String group, {required String folder, required bool course, required String owner, DeckBundle? kept}) async {
    // (cards of a locked note are not given away)
    final locked = await LockedOutgoing.lockedNotes(db);
    final rows = [for (final r in await CardRepository.contentIn(db, group)) if (!locked.contains(r['source'])) r];
    if (rows.isEmpty) return null;
    final moves = await PageMoveStore(db).all(); // (the pages as they are now)
    final cards = [
      for (final r in rows)
        {
          'id': r['id'],
          'f': r['front'],
          'b': r['back'],
          'k': r['kind'] ?? CardKind.basic,
          'p': ?moves[r['source']]?.current(r['page'] as int?, r['created_at'] as int) ?? (moves.containsKey(r['source']) ? null : r['page'] as int?),
          // (what the person wrote when they got a card wrong is theirs and is not given away with the deck)
          if (r['media'] is String) 'm': ?_withoutInk(r['media'] as String),
        },
    ];
    final name = await _nameOf(group);
    final wanted = <String>{};
    for (final c in cards) {
      if (c['k'] == CardKind.region && c['m'] is String) {
        try {
          final pic = (jsonDecode(c['m'] as String) as Map)['picture'];
          if (pic is String) wanted.add(pic);
        } catch (_) {}
      }
    }
    final sync = CardSync(db, scheduler: () async => Fsrs());
    final pictures = <String, ({int width, int height, String png})>{};
    var bytes = 0;
    for (final id in wanted) {
      final p = await sync.picture(id);
      if (p == null) continue;
      bytes += p.png.length;
      if (bytes > DeckBundle.maxPictureBytes) {
        pictures.clear();
        break;
      }
      pictures[id] = (width: p.width, height: p.height, png: base64.encode(p.png));
    }
    final digest = sha1.convert(utf8.encode(jsonEncode([name, course, cards, pictures.keys.toList()..sort()]))).toString().substring(0, 20);
    final same = kept != null && kept.digest == digest && kept.folder == folder && kept.owner == owner;
    return DeckBundle(
      id: DeckBundle.idOf(group),
      name: name,
      owner: owner,
      folder: folder,
      course: course,
      rev: same ? kept.rev : DateTime.now().millisecondsSinceEpoch,
      digest: digest,
      cards: cards.length > DeckBundle.maxCards ? cards.sublist(0, DeckBundle.maxCards) : cards,
      pictures: pictures,
    );
  }

  /// The bundles of the decks that go with the share of [folder], brought up to date in the settings (written only when a deck changed).
  /// What is returned is what the share's manifest carries.
  Future<List<DeckBundle>> refreshPublished(String folder, {required String owner}) async {
    final out = <DeckBundle>[];
    for (final d in await publishedIn(folder)) {
      final key = '${DeckBundle.keyPrefix}${DeckBundle.idOf(d.group)}';
      final old = DeckBundle.decode(await settings.get(key));
      final b = await bundleOf(d.group, folder: folder, course: d.course, owner: owner, kept: old);
      if (b == null) continue;
      if (old == null || old.rev != b.rev || old.digest != b.digest) await settings.set(key, b.encode());
      out.add(b);
    }
    return out;
  }

  // ---- the receiver

  /// The decks that came from people, by deck id.
  Future<Map<String, FollowedDeck>> followed() async {
    final out = <String, FollowedDeck>{};
    for (final e in (await settings.allWhere((k) => k.startsWith(followPrefix))).entries) {
      try {
        final j = jsonDecode(e.value.value);
        if (j is! Map) continue;
        final id = e.key.substring(followPrefix.length);
        out[id] = FollowedDeck(id, '$groupPrefix$id', j['owner'] as String? ?? '', j['name'] as String? ?? '', j['folder'] as String? ?? '', (j['rev'] as num?)?.toInt() ?? 0);
      } catch (_) {}
    }
    return out;
  }

  /// Who gave the deck [group], or null when it is not one that was given.
  Future<FollowedDeck?> followedAs(String group) async {
    if (!isFollowedGroup(group)) return null;
    return (await followed())[group.substring(groupPrefix.length)];
  }

  static String _receiverCardId(String deck, String ownerCardId) => sha1.convert(utf8.encode('$deck\n$ownerCardId')).toString();

  /// Takes a bundle in: new cards are added (never answered, due now), cards the owner changed get the new text, and everything the
  /// person answered stays - their schedule and their log are not touched. Cards the person deleted stay deleted, and cards the owner
  /// removed stay here (the person's answers are theirs). A deck the person deleted is not brought back. The answer is how many cards
  /// were added or changed.
  ///
  /// [owner] is who gave it (the share's owner; the bundle's own word when empty). [course]: the folder of the course it goes into, if any.
  Future<int> import(DeckBundle b, {String owner = '', String? course, DateTime? now}) async {
    final group = '$groupPrefix${b.id}';
    final row = CardRepository.deckRowId(group)!;
    final existing = await _learning.get(row, includeRemoved: true);
    if (existing != null && existing.removed) return 0; // (deleted here: it stays deleted)
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final label = owner.trim().isNotEmpty ? owner.trim() : b.owner;
    final courseFolder = b.course ? course : null;
    if (existing == null) {
      await _learning.put(LearningRepository.decksGroup, 'deck', {'name': b.name, 'course': ?courseFolder}, id: row);
    }
    final sync = CardSync(db, scheduler: () async => Fsrs());
    for (final e in b.pictures.entries) {
      try {
        final png = base64.decode(e.value.png);
        await sync.applyPicture(e.key, Uint8List.fromList(png), e.value.width, e.value.height);
      } catch (err) {
        debugPrint('[deck_share] could not import picture ${e.key}: $err');
      }
    }
    final gone = {for (final r in await db.query('sync_tombstones', where: 'kind = ?', whereArgs: ['card'])) r['id'] as String};
    final mine = {for (final r in await db.query('review_cards', where: 'source = ?', whereArgs: [group])) r['id'] as String: r};
    var changed = 0;
    await db.transaction((txn) async {
      for (final c in b.cards) {
        final id = _receiverCardId(b.id, c['id'] as String);
        if (gone.contains(id)) continue;
        final front = (c['f'] as String).trim(), back = (c['b'] as String).trim();
        final here = mine[id];
        if (here == null) {
          // (never answered: due = created_at, the mark of a new card)
          await txn.insert('review_cards', {'id': id, 'source': group, 'front': front, 'back': back, 'page': c['p'], 'kind': c['k'], 'media': c['m'], 'due': at, 'created_at': at},
              conflictAlgorithm: ConflictAlgorithm.ignore);
          changed++;
        } else if (here['front'] != front || here['back'] != back || here['kind'] != c['k'] || !_sameMedia(here['media'], c['m']) || here['page'] != c['p']) {
          // only what the card says changes; its schedule columns, its log and what the person wrote when they got it wrong are theirs
          await txn.update('review_cards', {'front': front, 'back': back, 'page': c['p'], 'kind': c['k'], 'media': _withInkOf(here['media'], c['m'])}, where: 'id = ?', whereArgs: [id]);
          changed++;
        }
      }
    });
    await settings.set('$followPrefix${b.id}', jsonEncode({'owner': label, 'name': b.name, 'folder': b.folder, 'rev': b.rev, 'course': ?courseFolder}));
    if (changed > 0) cardsChangedElsewhere();
    return changed;
  }

  /// Makes a deck of the person's own from the deck [group]: new cards (the same texts and pictures) that nobody else can change and that
  /// start unanswered. The original keeps following its owner. The answer is the group of the copy.
  Future<String> privateCopy(String group, String name, {String? course}) async {
    final rows = await CardRepository.contentIn(db, group);
    final moves = await PageMoveStore(db).all();
    final item = await _learning.put(LearningRepository.decksGroup, 'deck', {'name': name.trim(), 'course': ?course});
    final copy = '${CardRepository.handPrefix}${item.id}';
    final at = DateTime.now().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      for (final r in rows) {
        await txn.insert('review_cards', {
          'id': sha1.convert(utf8.encode(LearningRepository.newId())).toString(),
          'source': copy,
          'front': r['front'],
          'back': r['back'],
          'page': moves.containsKey(r['source']) ? moves[r['source']]!.current(r['page'] as int?, wholeNumber(r['created_at'])) : r['page'],
          'kind': r['kind'] ?? CardKind.basic,
          'media': r['media'],
          'due': at,
          'created_at': at,
        });
      }
    });
    cardsChangedElsewhere();
    return copy;
  }
}

/// The media of a card without what is the person's own: the picture of what they wrote (see `picture_refs.dart`), and the count of
/// changes that comes with it. Null: nothing else is in it.
Map? _shared(Object? media) {
  if (media is! String) return null;
  try {
    final m = jsonDecode(media);
    if (m is! Map) return null;
    final out = {...m}..remove(inkMediaKey);
    if (m.containsKey(inkMediaKey)) out.remove('rev');
    return out.isEmpty ? null : out;
  } on FormatException {
    return null;
  }
}

/// The media of a card as it is given to others.
String? _withoutInk(String media) => media.contains('"$inkMediaKey"') ? (_shared(media) == null ? null : jsonEncode(_shared(media))) : media;

/// Whether a card here says the same as the one published, what the person wrote left aside.
bool _sameMedia(Object? here, Object? published) {
  if (here == published) return true;
  if (here is! String || !here.contains('"$inkMediaKey"')) return false;
  // (the count of changes is not compared: writing on the card raised it here)
  String said(Object? media) => jsonEncode({...?_shared(media)}..remove('rev'));
  return said(here) == said(published);
}

/// The published media with the picture of what the person wrote kept on it.
Object? _withInkOf(Object? here, Object? published) {
  if (here is! String || !here.contains('"$inkMediaKey"')) return published;
  final was = jsonDecode(here) as Map;
  if (was[inkMediaKey] == null) return published;
  // (the count of changes goes on from the one here, so that the new text wins over the old on the person's other devices)
  return jsonEncode({if (published is String) ...jsonDecode(published) as Map, inkMediaKey: was[inkMediaKey], 'rev': ((was['rev'] as num?)?.toInt() ?? 0) + 1});
}
