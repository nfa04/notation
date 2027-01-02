import '../util/user_message.dart';
import 'dart:async';
import 'package:flutter/foundation.dart' show debugPrint;
import 'dart:convert';
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:notation_content/collab/compression.dart';
import 'package:notation_content/collab/secure_box.dart';
import 'package:notation_content/collab/transport.dart';
import '../history/note_history.dart';
import 'history_sync.dart';
import '../l10n/language.dart';
import 'sync_accounts.dart';
import 'sync_devices.dart';
import 'sync_diag.dart';
import 'sync_keys.dart';
import 'sync_library.dart';
import 'audio_sync.dart';
import '../data/card_sync.dart';
import '../data/picture_refs.dart';
import '../review/mock_exam.dart' show MockExamRepository;
import 'device_trust.dart';
import 'sealed_lock.dart';
import 'blob_exchange.dart';

/// How a meeting of two devices ended.
enum SyncEnd {
  /// The libraries were brought together.
  done,

  /// The other device is not one this profile accepts (or this one was told it is not wanted any more).
  refused,

  /// The connection broke, or the other side did not follow the protocol.
  failed,
}

class SyncOutcome {
  final SyncEnd end;
  final String? problem;

  /// The device on the other side, once it said who it is.
  final String? peerId;
  final String? peerName;

  /// A new device was added to the profile in this meeting.
  final bool paired;

  /// This device was taken out of the profile by the other devices.
  final bool removedSelf;

  /// How many notes, folders and settings were taken in or deleted here.
  final int changes;

  /// For a meeting that was about a live session on one note: the link to go on with.
  final LiveLink? live;

  /// This device turned a sync of the libraries away, as it does not sync its notes now (nothing went wrong here).
  final bool declined;

  /// The meeting handed over (or took) the new secret of the profile after a device was taken out; no libraries were synced.
  final bool rotated;

  /// How many deletions the other device asked for were not applied, because there were more than [bulkDeleteLimit] and the person did not
  /// say yes (or there was nobody to ask).
  final int heldDeletions;

  const SyncOutcome(this.end, {this.problem, this.peerId, this.peerName, this.paired = false, this.removedSelf = false, this.changes = 0, this.live, this.declined = false, this.rotated = false, this.heldDeletions = 0});

  bool get ok => end == SyncEnd.done;
}

/// The result of a meeting that was about working live on one note: the device on the other side has proved who it is, and
/// [channel] is the line to it, free for the live session to use (it has its own sealing, with [secret]).
class LiveLink {
  final String noteId;
  final String peerId;
  final PeerChannel channel;

  /// The secret of the session (see `SessionInvite`), which the device that hosts the session made and sent over the proven line.
  final Uint8List secret;

  const LiveLink(this.noteId, this.peerId, this.channel, this.secret);
}

/// This device offered a link: a device that comes with its secret is a new one, and the person here decides whether it is let in.
class PairingOffer {
  /// Asks the person; [code] is what both screens must show.
  final Future<bool> Function(String deviceName, String code) approve;

  /// The profile's server and secret, handed to the new device with the yes - only when the meeting is in the room of a browser's code
  /// ([ConnectLink]), where the other device came without them. Never sent before the person said yes.
  final ({String server, SyncSecret secret})? handOver;

  const PairingOffer(this.approve, {this.handOver});
}

/// This device came with a link: it shows the code and asks the person whether the device that offered the link shows the same
/// one. Only a yes lets the session go on - a device that is not the one the person holds gets nothing from this one and
/// does not become its profile.
class PairingJoin {
  final Future<bool> Function(String code) confirm;

  /// Takes the profile (id and name) of the device that let this one in.
  final Future<void> Function(String profileId, String profileName) adopt;

  /// This device came with a browser's code, not with the profile's secret: the yes must bring the profile's server and secret, which
  /// are handed to this (and a yes without them is not a way in).
  final void Function(String server, SyncSecret secret)? received;

  const PairingJoin(this.confirm, this.adopt, {this.received});
}

/// The person this device belongs to.
abstract class ProfileAccess {
  String get id;
  String get name;
}

/// One meeting of two devices over a direct connection: they prove who they are to each other, and bring their libraries
/// together. Everything is sealed with a key from the secret of the profile on top of what the connection does.
///
/// 1. **Who is there.** Each device says its id, public key and a random number. Each then signs both numbers and both ids with
///    its device secret and the other checks the signature against the public key it has on its list. A device that is not on
///    the list can only get in through *pairing*: one device offered a link, the other came with it; both show six digits that
///    come from the secret, both public keys and both random numbers; the person on the offering device says yes.
/// 2. **The lists of devices** are merged, so that a new device is known everywhere and a removed one is not let in again.
/// 3. **Manifests** (a line for each note, folder, setting and deletion) are exchanged, each side works out what it wants, asks
///    for it, and is sent it. Newer replaces older; a note changed on both sides is kept twice.
class SyncSession {
  static const protocol = 2;

  final PeerChannel channel;
  final SyncSecret secret;
  final String roomName;
  final DeviceIdentity identity;
  final String deviceName;
  final DeviceBook book;
  final ProfileAccess profile;
  final SyncLibrary library;
  final PairingOffer? offer;
  final PairingJoin? join;
  final void Function(String what, double? fraction)? onProgress;
  final Duration step;

  /// This device wants to work on note [liveNote] live with the other one, instead of syncing the libraries (the other device
  /// hosts the session).
  final String? liveNote;

  /// The cloud accounts of this device, exchanged at the end of a meeting (null: this device has none to give or take).
  final SyncedAccounts? accounts;

  /// This device is a browser that is here for a while only: it neither takes nor gives cloud accounts, and says so to the other device.
  final bool visiting;

  /// Whether the device [peerId] is such a browser, as far as this device knows from letting it in. (The list of devices and the other
  /// device itself say it too.)
  final bool Function(String peerId)? isVisitor;

  /// Whether this device syncs its notes now. Off (it is only in the room for a note it works on live, and the person did not ask for
  /// the automatic sync), a meeting about the libraries is turned away; one about a live session is not.
  final bool syncsLibrary;

  /// Notes that are not here yet are only listed, and their content is asked for when the person opens them (a browser that is here
  /// for a while only; see `SyncLibrary.plan`).
  final bool lazyNotes;

  /// Whether this device sends PDFs and media apart from the notes, by hash and only what the other device lacks (see [BlobExchange]); off,
  /// it acts as a device of an older version, which gets and gives whole notes.
  final bool splitFiles;

  /// This device answers a request for a live session: given the note and the device that asks, it gives the secret of the
  /// session it hosts on that note, or null if it hosts none.
  final Future<Uint8List?> Function(String noteId, String peerId)? liveSecretFor;

  /// The histories of the notes, brought together too when both sides can. Only for a meeting of one's own devices: a history holds
  /// what was erased, so a meeting with someone else (a share) is never given one.
  final NoteHistory? history;

  /// Asks whether [count] deletions that the device [from] made may be applied here (see [BulkDeleteGuard]); without it they are applied
  /// as they come. Asked only above [bulkDeleteLimit], and after the rest of the meeting (the other device does not wait for the answer).
  final Future<bool> Function(int count, String from)? confirmBulkDelete;

  /// After a device was taken out: the new secret this device owes the device [peerId] (null: none), what to do when the other device has
  /// it now, and what to do with the new secret another device gave this one (see [RotationState]).
  final Uint8List? Function(String peerId)? rotationFor;
  final Future<void> Function(String peerId)? rotationDelivered;

  /// A device that was taken out was told so (it forgets the profile).
  final Future<void> Function(String peerId)? removedTold;
  final Future<void> Function(Uint8List secret, String peerId)? onRotation;

  late final SecureBox _box = SecureBox(secret.messageKey);
  final List<Map<String, Object?>> _queue = [];
  Completer<void>? _waiting;
  bool _gone = false;
  StreamSubscription<Uint8List>? _sub;

  SyncSession({
    required this.channel,
    required this.secret,
    required this.roomName,
    required this.identity,
    required this.deviceName,
    required this.book,
    required this.profile,
    required this.library,
    this.offer,
    this.join,
    this.onProgress,
    this.step = const Duration(seconds: 30),
    this.liveNote,
    this.liveSecretFor,
    this.accounts,
    this.visiting = false,
    this.isVisitor,
    this.syncsLibrary = true,
    this.lazyNotes = false,
    this.splitFiles = true,
    this.history,
    this.confirmBulkDelete,
    this.rotationFor,
    this.rotationDelivered,
    this.removedTold,
    this.onRotation,
  });

  // ---- the line

  /// Whether the other device reads compressed messages (it said so in its `hi`; an older one does not).
  bool _peerUnpacks = false;

  Future<void> _send(Map<String, Object?> message) async {
    final json = Uint8List.fromList(utf8.encode(jsonEncode(message)));
    await channel.send(await _box.seal(_peerUnpacks ? await packMessage(json) : json));
  }

  // For a live meeting: what arrives that is not sealed for this meeting is the live session's own traffic, which starts as soon as
  // the other side is through. It is kept until the line is handed over.
  final List<Uint8List> _raw = [];
  StreamController<Uint8List>? _handoff;

  bool get _liveMode => liveNote != null || liveSecretFor != null;

  /// Messages are taken one after the other, in the order they came: telling a message that is not for this meeting from one that is
  /// takes longer the bigger it is, and a small message that overtook a big one would reach the live session first.
  Future<void> _inbox = Future.value();

  void _listen() {
    _sub = channel.messages.listen((data) {
      _inbox = _inbox.then((_) async {
        final handed = _handoff;
        if (handed != null) {
          handed.add(data); // the line belongs to the live session now
          return;
        }
        try {
          final plain = await unpackMessage(await _box.open(data));
          _queue.add((jsonDecode(utf8.decode(plain)) as Map).cast<String, Object?>());
        } catch (_) {
          // not sealed with the secret of this profile: dropped, unless it is what the live session sends
          if (_liveMode) {
            final out = _handoff;
            if (out != null) {
              out.add(data);
            } else if (_raw.length < 64) {
              _raw.add(data);
            }
          }
          return;
        }
        final w = _waiting;
        if (w != null && !w.isCompleted) w.complete();
      });
    });
    // (after the messages that came before it: what the other device said last, a refusal say, is read before the line counts as gone)
    channel.closed.then((_) {
      _inbox = _inbox.then((_) {
        _gone = true;
        final w = _waiting;
        if (w != null && !w.isCompleted) w.complete();
      });
    });
  }

  /// The next message, which must be of type [type] - or [refusal], with which the other device turns the meeting away ([why]).
  Future<Map<String, Object?>> _nextOr(String type, String refusal, String why, String? peerId, String? peerName) async {
    await _wait(step);
    if (_queue.first['t'] == refusal) throw _Stop(SyncEnd.refused, why, peerId, peerName);
    return _next(type);
  }

  /// Waits up to [timeout] for a message to read; throws when none comes, or the line is gone.
  Future<void> _wait(Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    while (_queue.isEmpty) {
      if (_gone) throw _Stop(SyncEnd.failed, tr('The connection to the other device was lost'));
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) throw _Stop(SyncEnd.failed, tr('The other device did not answer'));
      _waiting = Completer<void>();
      await _waiting!.future.timeout(left, onTimeout: () {});
    }
  }

  /// The next message, which must be of type [type].
  Future<Map<String, Object?>> _next(String type, {Duration? timeout}) async {
    await _wait(timeout ?? step);
    final m = _queue.removeAt(0);
    if (m['t'] != type) throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'));
    return m;
  }

  // ---- the meeting

  Future<SyncOutcome> run() async {
    String? peerId, peerName;
    var paired = false;
    var changes = 0;
    _listen();
    try {
      // 1. who is there
      // Each side first commits to its random number and key, and only reveals them when it has the other's commitment: a device
      // in the middle cannot pick its numbers and key after seeing the honest ones, so it cannot make the six digits of a
      // pairing come out the same on both screens.
      final myNonce = newNonce();
      final myKey = base64.encode(identity.publicKey);
      await _send({'t': 'hi', 'v': protocol, 'id': identity.id, 'name': deviceName, 'commit': _commit(identity.id, myNonce, myKey), 'live': ?liveNote, 'offering': offer != null, 'z': 1});
      final hi = await _next('hi');
      _peerUnpacks = hi['z'] == 1;
      if (hi['v'] != protocol) throw _Stop(SyncEnd.failed, tr('The other device runs a different version of the sync'));
      peerId = hi['id'] as String?;
      peerName = hi['name'] as String?;
      final theirCommit = hi['commit'] as String?;
      if (peerId == null || theirCommit == null || peerId == identity.id) throw _Stop(SyncEnd.failed, tr('The other device did not say who it is'));
      final myGot = lazyNotes ? 0 : await library.peers.gotFrom(peerId); // (read before anything is sent: a device that turns the meeting away closes the line)
      await _send({'t': 'reveal', 'nonce': myNonce, 'key': myKey});
      final reveal = await _next('reveal');
      final peerNonce = reveal['nonce'] as String?;
      final peerKeyText = reveal['key'] as String?;
      if (peerNonce == null || peerKeyText == null || _commit(peerId, peerNonce, peerKeyText) != theirCommit) {
        throw _Stop(SyncEnd.refused, tr('The other device did not keep to what it first said'), peerId, peerName);
      }
      final peerKey = Uint8List.fromList(base64.decode(peerKeyText));
      if (peerKey.length != 32) throw _Stop(SyncEnd.failed, tr('The other device did not say who it is'));

      // what ties the proof to this very connection (see PeerChannel.binding)
      final binding = await channel.binding();
      final known = book.find(peerId);
      syncDiag(
        'session: ${identity.id} (${keyTag(identity.publicKey)}) meets $peerId ($peerName), which presents key ${keyTag(peerKey)}; ${known == null ? 'not on the list' : 'the list has key ${keyTag(known.publicKey)} for it'}',
      );
      if (known != null && !_same(known.publicKey, peerKey)) {
        syncDiag(
          'session: KEY MISMATCH for $peerId ($peerName): the list has ${keyTag(known.publicKey)}, it presented ${keyTag(peerKey)}. This device ${identity.id} signs with ${keyTag(identity.publicKey)}. The list: ${book.describe()}',
        );
        throw _Stop(SyncEnd.refused, tr('The key of the other device is not the one that was accepted'), peerId, peerName);
      }
      await _send({
        't': 'auth',
        'sig': base64.encode(await identity.sign(DeviceIdentity.meeting(
            room: roomName, signerId: identity.id, idA: identity.id, nonceA: myNonce, idB: peerId, nonceB: peerNonce, binding: binding))),
      });
      final auth = await _next('auth');
      final proven = await DeviceIdentity.verify(
          peerKey,
          DeviceIdentity.meeting(room: roomName, signerId: peerId, idA: identity.id, nonceA: myNonce, idB: peerId, nonceB: peerNonce, binding: binding),
          Uint8List.fromList(base64.decode(auth['sig'] as String)));
      if (!proven) {
        syncDiag(
          'session: $peerId (${keyTag(peerKey)}) did NOT prove it holds that key',
        ); throw _Stop(SyncEnd.refused, tr('The other device could not prove who it is'), peerId, peerName
        );
      }
      syncDiag('session: $peerId proved its key ${keyTag(peerKey)}');

      final peerLive = hi['live'] as String?;
      if (liveNote != null || peerLive != null) {
        return await _liveMeeting(known != null, peerId, peerName, peerLive);
      }

      if (!syncsLibrary && known != null) {
        await _send({'t': 'declined'});
        return SyncOutcome(SyncEnd.refused, peerId: peerId, peerName: peerName, declined: true);
      }
      if (known == null && offer == null && join == null) {
        // a device that was taken out of the profile: it is told so over the line it proved itself on (its own list has this device on it,
        // so it believes this one), and forgets the profile; nothing else is said
        final gone = book.all.where((d) => d.takenOut && d.id == peerId && _same(d.publicKey, peerKey)).firstOrNull;
        if (gone != null) {
          await _send({'t': 'devices', 'list': [for (final d in book.published) d.toJson()]});
          await removedTold?.call(peerId);
          throw _Stop(SyncEnd.refused, tr('The other device was removed from the profile'), peerId, peerName);
        }
      }
      if (known == null) {
        // a device that joins meets every device it finds; it compares a code only with one that made the link (an older device
        // does not say, and is asked as before)
        if (join != null && offer == null && hi['offering'] == false) {
          throw _Stop(SyncEnd.refused, tr('This device is not one of this profile (add it with the link from a device of the profile)'), peerId, peerName);
        }
        paired = await _pairing(peerId, peerName ?? '', myNonce, peerNonce, peerKey, binding);
      }

      // 2. the devices
      onProgress?.call(tr('Comparing the devices...'), null);
      // ('inc': this device reads a manifest with only what changed and acknowledges what it took in; 'got': the last manifest of the
      // other device it took in, so that a database that was restored or emptied is noticed and sent everything)
      try {
        await _send({'t': 'devices', 'list': [for (final d in book.published) d.toJson()], if (_visiting) 'visit': 1, if (!lazyNotes) 'inc': 1, if (!lazyNotes) 'got': myGot, if (!lazyNotes && splitFiles) 'blob': 1, 'inkPics': 1, if (!lazyNotes) 'locks': SealedLock.versionAad, if (!lazyNotes && history != null) 'hist': 1});
      } catch (_) {
        // (a device that does not sync its notes now has answered and closed the line already)
        await _wait(const Duration(milliseconds: 50)).catchError((Object _) {});
        if (_queue.isEmpty || _queue.first['t'] != 'declined') rethrow;
      }
      final devices = await _nextOr('devices', 'declined', tr('The other device does not sync its notes now'), peerId, peerName);
      await book.merge([for (final j in (devices['list'] as List? ?? const [])) ?PairedDevice.fromJson(j)], from: peerId, self: identity.id);
      if (book.find(identity.id) == null) {
        return SyncOutcome(SyncEnd.refused, problem: tr('This device was removed from the profile'), peerId: peerId, peerName: peerName, removedSelf: true);
      }
      if (book.find(peerId) == null) throw _Stop(SyncEnd.refused, tr('The other device was removed from the profile'), peerId, peerName);

      // 3. the libraries
      onProgress?.call(tr('Looking at what changed...'), null);
      // (after a device was taken out: the one that has the new secret gives it instead of syncing, the other takes it; see [RotationState])
      final owed = rotationFor?.call(peerId);
      if (owed != null) {
        await _next('manifest'); // (the other side sends one before it learns what this meeting is for)
        await _send({'t': 'rotate', 'secret': base64.encode(owed)});
        await _next('rotated');
        await rotationDelivered?.call(peerId);
        return SyncOutcome(SyncEnd.done, peerId: peerId, peerName: peerName, rotated: true);
      }
      final mine = await library.manifest();
      final outgoing = await library.peers.outgoingFor(mine, peerId, canIncremental: devices['inc'] == 1 && library.sendsIncremental, theyGot: devices['got'] is int ? devices['got'] as int : null);
      await _send({'t': 'manifest', 'm': outgoing.manifest.toJson()});
      await _wait(step);
      if (_queue.first['t'] == 'rotate') {
        final text = _queue.removeAt(0)['secret'];
        final fresh = text is String ? base64.decode(text) : null;
        if (fresh == null || fresh.length != SyncSecret.length || onRotation == null) throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'), peerId, peerName);
        await onRotation!(Uint8List.fromList(fresh), peerId);
        await _send({'t': 'rotated'});
        return SyncOutcome(SyncEnd.done, peerId: peerId, peerName: peerName, rotated: true);
      }
      final theirs = SyncManifest.fromJson((await _next('manifest'))['m'] as Map);
      _peerAudio = theirs.audio != null;
      await library.rememberPeerSound(peerId, _peerAudio);
      // (0.3.0 reads those of format 2 too and does not say so, but it says 'inkPics', which no version before it does)
      if (!lazyNotes) await library.rememberPeerLocks(peerId, (devices['locks'] is int && (devices['locks'] as int) >= SealedLock.writtenVersion) || (SealedLock.writtenVersion == SealedLock.versionArgon2 && devices['inkPics'] == 1));
      library.deferredIds.clear();

      final plan = await library.plan(peerId, identity.id, theirs, lazy: lazyNotes);
      // (more than [bulkDeleteLimit] deletions at once: applied only after the person said yes, which is asked at the end)
      final bulk = plan.deleteNotes.length + plan.deleteFolders.length + plan.deleteGraphs.length;
      final deferDeletes = confirmBulkDelete != null && bulk > bulkDeleteLimit;
      var held = 0;
      Future<void> applyDeletes() async {
        for (final id in plan.deleteNotes) {
          await library.deleteNote(id, at: plan.deletedAt['note:$id']);
          changes++;
        }
        for (final id in plan.deleteFolders) {
          await library.deleteFolder(id, at: plan.deletedAt['folder:$id']);
          changes++;
        }
        for (final id in plan.deleteGraphs) {
          await library.deleteGraph(id, at: plan.deletedAt['graph:$id']!);
          changes++;
        }
      }

      if (!deferDeletes) await applyDeletes();
      if (plan.deleteCards.isNotEmpty) changes += await library.cards.applyDeletions(plan.deleteCards);
      if (plan.deleteAudio.isNotEmpty) changes += await library.audio.applyDeletions(plan.deleteAudio);
      // (a recording is asked for with the ids of those that are whole here: only the others are sent)
      final wantAudio = <String, List<String>>{if (theirs.audio != null) for (final id in plan.audioNotes) id: [...await library.audio.held(id)]};
      await _send({
        't': 'want',
        'folders': plan.folders,
        'graphs': plan.graphs,
        // (only to a device that syncs cards: an older one does not know the word, and is never sent a deck)
        if (theirs.cards != null) 'cards': plan.cardDecks,
        // (likewise: the key is only there for a device that syncs the evidence log)
        if (theirs.mastery != null) 'mastery': plan.masteryNotes,
        if (theirs.moves != null) 'moves': plan.moveNotes,
        if (theirs.learn != null) 'learn': plan.learnGroups,
        if (theirs.audio != null) 'audio': wantAudio,
        'notes': {for (final e in plan.notes.entries) e.key: {'data': e.value.data, 'meta': e.value.meta}},
        'settings': plan.settings,
      });
      final want = await _next('want');
      final wantFolders = _wantStrings(want['folders']);
      final wantNotes = _wantNotes(want);
      final wantSettings = _wantStrings(want['settings']);
      final wantGraphs = _wantStrings(want['graphs']);

      // the big files: what the notes to be given hold of them is offered by hash, and only what the other device lacks goes over
      final splitting = !lazyNotes && splitFiles && devices['blob'] == 1;
      final sliced = <String, _Sliced>{};
      final needed = splitting ? await _exchangeBlobs(wantNotes, sliced) : <String>{};

      // giving
      if (splitting) await _sendBlobs(sliced, needed);
      for (final f in await library.foldersFor(wantFolders)) {
        final image = await library.folderImage(f.id);
        await _send({'t': 'folder', 'f': f.toJson(), if (image != null) 'img': {'ext': image.ext, 'bytes': base64.encode(image.bytes)}});
      }
      var given = 0;
      for (final e in wantNotes.entries) {
        final info = await library.noteInfo(e.key);
        if (info == null) continue;
        final wantsData = e.value['data'] == true;
        final cut = sliced[e.key];
        final bytes = wantsData ? (cut?.slim ?? await library.noteBytes(e.key, withRecordings: !_peerAudio)) : null;
        if (wantsData && bytes == null) continue; // locked or gone meanwhile
        await _send({'t': 'note', 'n': info.toJson(), 'data': wantsData, 'meta': e.value['meta'] == true, if (!wantsData) 'title': await library.noteTitle(e.key), if (bytes != null) 'bytes': base64.encode(bytes), if (cut != null) 'blobs': cut.refs});
        onProgress?.call(tr('Sending notes...'), wantNotes.isEmpty ? null : ++given / wantNotes.length);
      }
      for (final id in wantGraphs) {
        final got = await library.graphFor(id);
        if (got != null) {
          await _send({
            't': 'graph',
            'g': got.info.toJson(),
            'payload': got.payload,
          });
        }
      }
      // (the pictures go with what names them: cards, the answers of quiz attempts, practice exams. An older device reads them only of
      // cards and leaves the rest of the message alone)
      final theyHave = {...?theirs.cardPictures};
      Future<Map<String, Object?>> picturesFor(Iterable<String> ids) async {
        final pictures = <String, Object?>{};
        if (mine.cards == null) return pictures;
        for (final id in await library.picturesToSend({...ids}.difference(theyHave))) {
          final p = await library.cards.picture(id);
          if (p != null) pictures[id] = {'png': base64.encode(p.png), 'w': p.width, 'h': p.height};
          theyHave.add(id);
        }
        return pictures;
      }

      for (final k in wantSettings) {
        final v = await library.settingValue(k);
        if (v == null) continue;
        final pictures = k.startsWith(MockExamRepository.keyPrefix) ? await picturesFor(examPictures(v.value)) : const <String, Object?>{};
        await _send({'t': 'setting', 's': v.toJson(), if (pictures.isNotEmpty) 'pics': pictures});
      }
      if (want['cards'] is List && mine.cards != null) {
        for (final source in [for (final s in want['cards'] as List) if (s is String) s]) {
          final deck = await library.deckFor(source);
          final pictures = await picturesFor(CardSync.picturesOf(deck));
          await _send({'t': 'cards', 'src': source, 'deck': deck, 'pics': pictures});
        }
      }
      if (want['moves'] is List && mine.moves != null) {
        for (final noteId in [for (final n in want['moves'] as List) if (n is String) n]) {
          await _send({'t': 'moves', 'note': noteId, 'rows': await library.moves.rows(noteId)});
        }
      }
      if (want['mastery'] is List && mine.mastery != null) {
        for (final noteId in [for (final n in want['mastery'] as List) if (n is String) n]) {
          await _send({'t': 'mastery', 'note': noteId, 'rows': await library.evidenceFor(noteId)});
        }
      }
      if (want['learn'] is List && mine.learn != null && theirs.learn != null) {
        for (final grp in [for (final g in want['learn'] as List) if (g is String) g]) {
          final rows = await library.learnRowsFor(grp);
          final pictures = await picturesFor([for (final r in rows) ...answerPictures(r['data'])]);
          await _send({'t': 'learn', 'grp': grp, 'rows': rows, if (pictures.isNotEmpty) 'pics': pictures});
        }
      }
      // (pictures that rows both have name, and the other does not hold: no row differs, so nothing else would bring them. They go as
      // `learn` with no rows, to a device that says it reads that; it takes only those it names itself)
      if (devices['inkPics'] == 1 && mine.cards != null && theirs.learn != null) {
        final lacking = await picturesFor(await referencedPictures(library.database));
        if (lacking.isNotEmpty) await _send({'t': 'learn', 'pics': lacking});
      }
      if (want['audio'] is Map && mine.audio != null) await _giveAudio((want['audio'] as Map).cast<Object?, Object?>());
      await _send({'t': 'end'});

      // taking
      // (after the rows that came with them, and only what something here names: nothing made from a note that is put away here is
      // stored, as its rows were not taken either)
      Future<void> takePictures(Object? pics) async {
        if (pics is! Map || pics.isEmpty) return;
        final wanted = await library.cards.missingPictures();
        for (final e in pics.entries.where((e) => wanted.contains(e.key))) {
          final p = e.value;
          if (e.key is String && p is Map && p['png'] is String && p['w'] is int && p['h'] is int) {
            await library.cards.applyPicture(e.key as String, base64.decode(p['png'] as String), p['w'] as int, p['h'] as int);
          }
        }
      }

      var taken = 0;
      final expected = plan.folders.length + plan.notes.length + plan.settings.length +
          plan.graphs.length + plan.cardDecks.length + plan.masteryNotes.length + plan.moveNotes.length + plan.learnGroups.length + plan.audioNotes.length;
      while (true) {
        final m = await _nextAny();
        final t = m['t'];
        if (t == 'end') break;
        if (t == 'folder') {
          final img = m['img'];
          await library.applyFolder(
            SyncFolder.fromJson(m['f'] as Map),
            image: img is Map ? (ext: '${img['ext']}', bytes: base64.decode(img['bytes'] as String)) : null,
          );
        } else if (t == 'blob') {
          if (!splitting) throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'));
          await _takeBlob(m);
          continue;
        } else if (t == 'note') {
          var bytes = m['bytes'] is String ? Uint8List.fromList(base64.decode(m['bytes'] as String)) : null;
          if (m['blobs'] != null) {
            if (!splitting || bytes == null) throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'));
            bytes = await _joinBlobs(bytes, m['blobs']);
            if (bytes == null) continue; // a file it needed was gone on the other side: the note comes next time
          }
          final info = SyncNote.fromJson(m['n'] as Map);
          await library.applyNote(peerId, info, bytes, data: m['data'] == true, meta: m['meta'] == true, title: m['title'] is String ? m['title'] as String : null, lazy: lazyNotes);
        } else if (t == 'graph') {
          if (m['payload'] is String) {
            await library.applyGraph(
              SyncGraph.fromJson(m['g'] as Map),
              m['payload'] as String,);
          }
        } else if (t == 'cards') {
          if (m['src'] is String && m['deck'] is List) {
            await library.cards.applyDeck(m['src'] as String, m['deck'] as List);
            await takePictures(m['pics']);
          }
        } else if (t == 'moves') {
          if (m['note'] is String && m['rows'] is List) await library.moves.applyRows(m['note'] as String, m['rows'] as List);
        } else if (t == 'mastery') {
          if (m['note'] is String && m['rows'] is List) await library.mastery.applyRows(m['note'] as String, m['rows'] as List);
        } else if (t == 'learn') {
          if (m['grp'] is String && m['rows'] is List) await library.learning.applyRows(m['grp'] as String, m['rows'] as List);
          await takePictures(m['pics']);
          if (m['rows'] == null) continue; // (pictures alone: nothing counts as changed)
        } else if (t == 'audio') {
          if (m['note'] is String && m['meta'] is Map && !lazyNotes) await _audioIn.meta(m['note'] as String, m['meta']);
        } else if (t == 'audiofile') {
          final d = m['d'];
          if (m['note'] is String && m['id'] is String && d is String && !lazyNotes) await _audioIn.piece(m['note'] as String, m['id'] as String, Uint8List.fromList(base64.decode(d)), last: m['last'] == true);
          continue;
        } else if (t == 'setting') {
          await library.applySetting(SyncSettingValue.fromJson(m['s'] as Map));
          await takePictures(m['pics']);
        } else {
          throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'));
        }
        changes++;
        onProgress?.call(tr('Receiving...'), expected == 0 ? null : (++taken / expected).clamp(0.0, 1.0));
      }
      if (plan.folders.isNotEmpty) await library.notes.cutFolderCircles();
      await library.audio.sweep(); // (a note taken in may have brought a recording that was removed here since)
      // what is the same on both now counts as agreed (what was taken in counts already, see `applyNote`); a note that was not exchanged
      // - it was open in an editor on one side - does not, or a later change on top of it would be taken for no change at all
      await library.markAgreed(peerId, theirs);

      // 4. the cloud accounts: the newer of each is taken (they only go over this proven, sealed line). None go to or come from a browser
      // that is here for a while: it may be on somebody else's computer, and what it was given would outlast the visit
      final shareAccounts = accounts != null && !_visiting && devices['visit'] != 1 && !(book.find(peerId)?.visitor ?? false) && !(isVisitor?.call(peerId) ?? false);
      // (the manifest of the other device was taken in: said with the accounts, which is the last message each side sends; an older device
      // ignores the key. What was left alone - a note that is open here - is not acknowledged and is sent again)
      final theirWatermark = theirs.watermark;
      if (theirWatermark != null && !lazyNotes) await library.peers.took(peerId, theirWatermark);
      await _send({
        't': 'accounts',
        'list': [if (shareAccounts) for (final b in await accounts!.export()) b.toJson()],
        if (theirWatermark != null && !lazyNotes)
          'ack': {'w': theirWatermark, 'skip': [...plan.deferred, for (final id in library.deferredIds) ...['n:$id', 'l:$id'], if (deferDeletes) ...[for (final id in plan.deleteNotes) 't:note:$id', for (final id in plan.deleteFolders) 't:folder:$id', for (final id in plan.deleteGraphs) 't:graph:$id']]},
      });
      final theirAccounts = await _next('accounts');
      final ack = theirAccounts['ack'];
      if (ack is Map && outgoing.watermark != 0 && ack['w'] == outgoing.watermark) {
        await library.peers.acknowledge(peerId, outgoing, {for (final k in (ack['skip'] is List ? ack['skip'] as List : const [])) if (k is String) k});
      }
      if (shareAccounts) {
        changes += await accounts!.apply([for (final j in (theirAccounts['list'] as List? ?? const [])) ?AccountBundle.fromJson(j)]);
      }
      // 5. the histories of the notes (what goes wrong here does not undo the sync that is done)
      if (history != null && !lazyNotes && devices['hist'] == 1) {
        try {
          onProgress?.call(tr('Bringing the histories together...'), null);
          changes += await HistorySync(history!, send: _send, next: _nextAny, peerName: peerName ?? peerId, skip: {...library.busy(), ...library.deferredIds}).run();
        } catch (e, stack) {
          debugPrint('The histories were not brought together: $e\n$stack');
        }
      }
      if (deferDeletes) {
        // (the other device is done and gone by now: the answer may take as long as the person needs)
        if (await confirmBulkDelete!(bulk, peerName ?? peerId)) {
          await applyDeletes();
        } else {
          held = bulk;
        }
      }
      await _blobStore.finished();
      return SyncOutcome(SyncEnd.done, peerId: peerId, peerName: peerName, paired: paired, changes: changes, heldDeletions: held);
    } on _Stop catch (s) {
      debugPrint(
        'A sync meeting ended: ${s.end} ${s.problem}${s.peerId == null ? '' : ' (peer ${s.peerId}, ${s.peerName})'}',);
      return SyncOutcome(s.end, problem: s.problem, peerId: s.peerId ?? peerId, peerName: s.peerName ?? peerName, paired: paired, changes: changes);
    } catch (e, stack) {
      debugPrint('A sync meeting failed: $e\n$stack');
      return SyncOutcome(SyncEnd.failed, problem: userMessage(e), peerId: peerId, peerName: peerName, paired: paired, changes: changes);
    } finally {
      await _blobStore.abandonParts();
      await _audioIn.close();
      if (!_handedOver) {
        await _sub?.cancel();
        await channel.close();
      }
    }
  }

  bool _handedOver = false;

  /// (a browser that joins with its code is one from the start, before the session is marked as temporary)
  bool get _visiting => visiting || lazyNotes || join?.received != null;

  // ---- big files (see [BlobExchange])

  /// Whether the other device syncs the lecture recordings itself (its manifest has `audio`): then they are not put in the note files
  /// sent to it; an older device gets them in the note file, which is its only way to have the sound.
  bool _peerAudio = false;

  /// What this meeting takes in of lecture recordings (see AudioSync).
  late final AudioIntake _audioIn = library.audio.intake();

  /// Sends what the other device asked for of recordings: the description of each note's recordings and marks, then the files of the
  /// recordings it does not hold, in pieces (a file is never whole in memory).
  Future<void> _giveAudio(Map<Object?, Object?> want) async {
    for (final e in want.entries) {
      final noteId = e.key;
      if (noteId is! String) continue;
      final has = {for (final id in (e.value is List ? e.value as List : const [])) if (id is String) id};
      final meta = await library.audio.meta(noteId);
      if (meta == null) continue;
      await _send({'t': 'audio', 'note': noteId, 'meta': meta});
      for (final r in meta['rec'] as List) {
        final id = (r as Map)['id'] as String;
        if (has.contains(id)) continue;
        final file = await library.audio.fileOf(noteId, id);
        if (file == null) continue;
        final total = r['b'] as int;
        var sent = 0;
        final buffer = BytesBuilder(copy: false);
        Future<void> flush({required bool last}) async {
          await _send({'t': 'audiofile', 'note': noteId, 'id': id, 'd': base64.encode(buffer.takeBytes()), 'last': last});
        }

        await for (final chunk in file.openRead()) {
          buffer.add(chunk);
          sent += chunk.length;
          if (sent >= total) break;
          if (buffer.length >= BlobExchange.pieceSize) await flush(last: false);
        }
        if (sent >= total) await flush(last: true);
      }
    }
  }

  late final BlobStore _blobStore = BlobStore(library.files.supportDirectory);

  // what this device asked the other one for (hash -> length), and what the other one said is not there any more
  Map<String, int> _wanted = {};
  final Set<String> _goneFiles = {};

  List<String> _wantStrings(Object? raw) {
    if (raw == null) return const [];
    if (raw is! List) throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'));
    return [
      for (final v in raw)
        v is String ? v : throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol')),
    ];
  }

  Map<String, Map<Object?, Object?>> _wantNotes(Map<String, Object?> want) {
    final raw = want['notes'];
    if (raw == null) return const {};
    if (raw is! Map) throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'));
    final out = <String, Map<Object?, Object?>>{};
    for (final e in raw.entries) {
      if (e.key is! String || e.value is! Map) throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'));
      out[e.key as String] = e.value as Map<Object?, Object?>;
    }
    return out;
  }

  /// Cuts the notes about to be given (`wantNotes`) into slim notes and files, offers the files, takes the other device's offer, says what is
  /// lacking here, and takes the other device's answer. Returns the files the other device needs.
  Future<Set<String>> _exchangeBlobs(Map<String, Map<Object?, Object?>> wantNotes, Map<String, _Sliced> sliced) async {
    final offer = <String, int>{};
    for (final e in wantNotes.entries) {
      if (e.value['data'] != true) continue;
      if (await library.noteInfo(e.key) == null) continue;
      final bytes = await library.noteBytes(e.key, withRecordings: !_peerAudio);
      if (bytes == null || bytes.length < BlobExchange.splitMin) continue;
      final split = await splitApart(bytes);
      if (split == null) continue;
      for (final b in split.blobs) {
        offer[b.hash] = b.bytes.length;
      }
      sliced[e.key] = _Sliced(split.slim, {for (final b in split.blobs) b.name: {'h': b.hash, 'n': b.bytes.length}});
    }
    final list = offer.entries.toList();
    for (var i = 0; i == 0 || i < list.length; i += BlobExchange.offerChunk) {
      final end = min(i + BlobExchange.offerChunk, list.length);
      await _send({'t': 'offer', 'l': [for (final e in list.sublist(i, end)) [e.key, e.value]], 'last': end >= list.length});
    }
    final theirs = <String, int>{};
    while (true) {
      final m = await _next('offer');
      for (final x in (m['l'] as List? ?? const [])) {
        if (x is List && x.length == 2 && BlobExchange.isHash(x[0]) && x[1] is int && (x[1] as int) > 0 && (x[1] as int) <= BlobExchange.maxBlobLength) theirs[x[0] as String] = x[1] as int;
      }
      if (theirs.length > BlobExchange.maxOffered) throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'));
      if (m['last'] == true) break;
    }
    final have = await _blobStore.have(theirs);
    final need = [for (final h in theirs.keys) if (!have.contains(h)) h];
    _wanted = {for (final h in need) h: theirs[h]!};
    for (var i = 0; i == 0 || i < need.length; i += BlobExchange.offerChunk) {
      final end = min(i + BlobExchange.offerChunk, need.length);
      await _send({'t': 'need', 'l': need.sublist(i, end), 'last': end >= need.length});
    }
    final asked = <String>{};
    while (true) {
      final m = await _next('need');
      for (final h in (m['l'] as List? ?? const [])) {
        if (h is String && offer.containsKey(h)) asked.add(h);
      }
      if (m['last'] == true) break;
    }
    return asked;
  }

  /// Sends the files in [needed], each once, however many notes hold it.
  Future<void> _sendBlobs(Map<String, _Sliced> sliced, Set<String> needed) async {
    final sent = <String>{};
    for (final e in sliced.entries) {
      final todo = {for (final r in e.value.refs.values) if (needed.contains(r['h']) && !sent.contains(r['h'])) r['h']! as String};
      if (todo.isEmpty) continue;
      final bytes = await library.noteBytes(e.key, withRecordings: !_peerAudio);
      final split = bytes == null ? null : await splitApart(bytes);
      final have = {if (split != null) for (final b in split.blobs) b.hash: b.bytes};
      for (final h in todo) {
        sent.add(h);
        final data = have[h];
        if (data == null) {
          await _send({'t': 'blob', 'h': h, 'gone': true}); // (the note changed since it was offered)
          continue;
        }
        for (final piece in blobPieces(data)) {
          await _send({'t': 'blob', 'h': h, 'd': piece});
        }
      }
    }
  }

  Future<void> _takeBlob(Map<String, Object?> m) async {
    final h = m['h'];
    final length = h is String ? _wanted[h] : null;
    if (h is! String || length == null) throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'));
    if (m['gone'] == true) {
      _goneFiles.add(h);
      return;
    }
    final d = m['d'];
    if (d is! String) throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'));
    try {
      await _blobStore.piece(h, length, Uint8List.fromList(base64.decode(d)));
    } on StateError {
      throw _Stop(SyncEnd.failed, tr('A file that came over does not match what the other device said it was; it was not taken.'));
    }
  }

  /// The note file whole again: the slim one with the files it was sent without (from what came over, or what this device has already).
  /// Null when one of them was not there any more on the other side.
  Future<Uint8List?> _joinBlobs(Uint8List slim, Object? refs) async {
    if (refs is! Map) throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'));
    final parts = <String, Uint8List>{};
    for (final e in refs.entries) {
      final r = e.value;
      if (e.key is! String || r is! Map || !BlobExchange.isHash(r['h']) || r['n'] is! int) throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'));
      final bytes = await _blobStore.read(r['h'] as String, r['n'] as int);
      if (bytes == null) {
        if (_goneFiles.contains(r['h'])) return null;
        throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'));
      }
      parts[e.key as String] = bytes;
    }
    return joinApart(slim, parts);
  }

  /// A meeting about one note: only a device that is on the list is served, and the host sends the secret of its session; the
  /// line then goes to the live session.
  Future<SyncOutcome> _liveMeeting(bool known, String peerId, String? peerName, String? peerLive) async {
    if (!known) throw _Stop(SyncEnd.refused, tr('A live session is only for devices that are in the profile'), peerId, peerName);
    Uint8List secret;
    String note;
    if (liveNote != null && peerLive == null) {
      note = liveNote!;
      final m = await _next('live');
      final text = m['secret'];
      if (text is! String) throw _Stop(SyncEnd.refused, tr('The other device has no live session on this note'), peerId, peerName);
      secret = Uint8List.fromList(base64.decode(text));
    } else if (liveNote == null && peerLive != null) {
      note = peerLive;
      final mine = await liveSecretFor?.call(note, peerId);
      if (mine == null) {
        await _send({'t': 'live', 'no': true});
        throw _Stop(SyncEnd.refused, tr('No live session on this note is hosted here'), peerId, peerName);
      }
      secret = mine;
      await _send({'t': 'live', 'secret': base64.encode(secret)});
    } else {
      throw _Stop(SyncEnd.refused, tr('Both devices asked for a live session'), peerId, peerName);
    }
    if (secret.length != 32) throw _Stop(SyncEnd.failed, tr('The other device did not follow the protocol'), peerId, peerName);
    final out = StreamController<Uint8List>();
    _handoff = out;
    for (final data in _raw) {
      out.add(data);
    }
    _raw.clear();
    _handedOver = true;
    unawaited(channel.closed.then((_) {
      if (!out.isClosed) out.close();
    }));
    return SyncOutcome(SyncEnd.done, peerId: peerId, peerName: peerName, live: LiveLink(note, peerId, _HandoffChannel(channel, out, _sub), secret));
  }

  /// How long the other device may be silent in the middle of the exchange (a connection that is cut without a word shows only so).
  static const silence = Duration(seconds: 90);

  Future<Map<String, Object?>> _nextAny() async {
    await _wait(silence);
    return _queue.removeAt(0);
  }

  /// A device that is not on the list: it can only come in if one side offered a link and the other came with it, and the person
  /// who offered it says yes after comparing the code. Returns whether a device was added.
  Future<bool> _pairing(String peerId, String peerName, String myNonce, String peerNonce, Uint8List peerKey, String binding) async {
    final code = secret.pairingCode(nonceA: myNonce, nonceB: peerNonce, publicKeyA: identity.publicKey, publicKeyB: peerKey, binding: binding);
    if (offer != null && join == null) {
      onProgress?.call(tr('A new device asks to join'), null);
      final yes = await offer!.approve(peerName, code);
      await book.add(PairedDevice(id: identity.id, name: deviceName, publicKey: identity.publicKey, addedAt: _nowIfNew(identity.id))); // (this device is on its own list)
      if (yes) {
        // (the yes is signed with this device's secret: the other devices take the new one in on that, see [DeviceApproval])
        await book.add(await PairedDevice(id: peerId, name: peerName, publicKey: peerKey, addedAt: DateTime.now().millisecondsSinceEpoch, visitor: offer!.handOver != null).approvedWith(identity));
      }
      await _send({
        't': 'pair',
        'ok': yes,
        'profile': {'id': profile.id, 'name': profile.name},
        if (yes) 'devices': [for (final d in book.published) d.toJson()],
        if (yes && offer!.handOver != null) 'server': offer!.handOver!.server,
        if (yes && offer!.handOver != null) 'secret': offer!.handOver!.secret.toText(),
      });
      if (!yes) throw _Stop(SyncEnd.refused, tr('You did not let the new device in'), peerId, peerName);
      return true;
    }
    if (join != null && offer == null) {
      // the person here says whether the other device shows the same code; if not, nothing of that device is taken over
      final same = await join!.confirm(code);
      if (!same) throw _Stop(SyncEnd.refused, tr('The codes were not the same, so this device was not added'), peerId, peerName);
      final reply = await _next('pair', timeout: const Duration(minutes: 5));
      if (reply['ok'] != true) throw _Stop(SyncEnd.refused, tr('The other device did not let this one in'), peerId, peerName);
      final p = reply['profile'] as Map;
      final received = join!.received;
      if (received != null) {
        final server = reply['server'], secret = reply['secret'] is String ? SyncSecret.fromText(reply['secret'] as String) : null;
        if (server is! String || !(server.startsWith('ws://') || server.startsWith('wss://')) || secret == null) {
          throw _Stop(SyncEnd.refused, tr('The other device did not hand over its profile'), peerId, peerName);
        }
        received(server, secret);
      }
      await book.clear(); // the devices of an earlier profile are not part of this one
      await book.merge([for (final j in (reply['devices'] as List? ?? const [])) ?PairedDevice.fromJson(j)], trusted: true); // (the list comes with the yes of the device that let this one in)
      await join!.adopt(p['id'] as String, (p['name'] as String?) ?? '');
      return true;
    }
    throw _Stop(SyncEnd.refused, tr('This device is not one of this profile (add it with the link from a device of the profile)'), peerId, peerName);
  }

  static String _commit(String id, String nonce, String key) =>
      base64.encode(sha256.convert(utf8.encode('notation-commit-v1|$id|$nonce|$key')).bytes);

  int _nowIfNew(String id) => book.all.where((d) => d.id == id).firstOrNull?.addedAt ?? DateTime.now().millisecondsSinceEpoch;

  static bool _same(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

class _Stop implements Exception {
  final SyncEnd end;
  final String problem;
  final String? peerId, peerName;
  _Stop(this.end, this.problem, [this.peerId, this.peerName]);
}

/// The line of a meeting after it was handed to a live session: what arrives goes on to whoever listens, and closing it closes the line.
class _HandoffChannel implements PeerChannel {
  final PeerChannel _inner;
  final StreamController<Uint8List> _out;
  final StreamSubscription<Uint8List>? _sub;

  _HandoffChannel(this._inner, this._out, this._sub);

  @override
  Stream<Uint8List> get messages => _out.stream;

  @override
  Future<void> send(Uint8List message) => _inner.send(message);

  @override
  Future<String> binding() => _inner.binding();

  @override
  Future<void> get closed => _inner.closed;

  @override
  Future<void> close() async {
    await _sub?.cancel();
    if (!_out.isClosed) await _out.close();
    await _inner.close();
  }
}

/// A note cut into the note file without its big files, and the files (name in the note file -> {h: hash, n: length}).
class _Sliced {
  final Uint8List slim;
  final Map<String, Map<String, Object?>> refs;
  _Sliced(this.slim, this.refs);
}
