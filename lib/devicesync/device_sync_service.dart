import 'dart:async';
import '../history/note_history.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../cloudsync/cloud_sync_service.dart';
import 'package:notation_content/collab/invite.dart';
import 'package:notation_content/collab/transport.dart';
import '../collab/host_election.dart';
import '../data/settings_repository.dart';
import '../l10n/language.dart';
import '../web/temporary_session.dart';
import 'device_trust.dart';
import 'identity_keeper.dart';
import 'live_notes.dart';
import 'pairing.dart';
import '../collab/webrtc_linker.dart' show WebRtcLinker;
import 'peer_state.dart';
import 'secret_rotation.dart';
import 'sync_accounts.dart';
import 'sync_devices.dart';
import 'sync_diag.dart';
import 'sync_hub.dart';
import 'sync_keys.dart';
import 'sync_library.dart';
import 'sync_link.dart';
import 'sync_room.dart';
import 'sync_rooms.dart';
import 'sync_run.dart';
import 'sync_session.dart';
import 'temporary_browser.dart';
import '../collab/webrtc_transport.dart' show defaultIceServers;

export 'pairing.dart' show JoinRequest;
export 'peer_state.dart';
export 'sync_rooms.dart' show RoomOpener, LinkerFactory;

part 'device_sync_live.dart';

/// The profile of the person, which sync reads and (when a device is added) replaces.
abstract class SyncProfile implements ProfileAccess {
  /// Takes the id and name of the profile this device was added to.
  Future<void> adopt(String id, String name);
}

/// Syncing the profile between the devices of one person: name and id, notes, folders and settings (see [SyncSession] for what
/// happens between two devices, `docs/profile-sync.md` for the whole).
///
///  * **Adding a device.** [offerLink] makes (the first time) the secret of the profile and a link that holds it. The other
///    device opens the link ([joinWith]); both show six digits; the person says yes on the device that made the link.
///  * **Staying in sync.** With [auto] on (a choice the person makes, as it tells the server that this device is online) the
///    device stays in the profile's room on the signalling server; when another device of the profile is there too, they
///    connect directly and sync, again when something changed and every few minutes. With it off, [syncNow] looks for the
///    other devices for a couple of minutes, once. The sync through a cloud folder runs beside it, for the devices that are not
///    online at the same time.
///  * **Working on a note live.** While a note is open (and [liveTogether] is on) the device is in the room too, and tells the
///    others which notes it has open; a note that is open on two devices is worked on live over a direct connection.
///
/// What the server sees: that some device that knows the secret is connected to a room (whose name changes every day), and when it
/// sends something. Every message in the room is sealed with a key from the secret, with a random nonce of its own, and padded to
/// the same size: the server cannot read which notes are open, nor tell that the same note is opened again, nor how many are open.
/// Every device proves itself with its device secret.
class DeviceSyncService extends ChangeNotifier implements SyncHub {
  final SettingsRepository _settings;
  final SyncKeyStore _keys;
  final SyncLibrary _library;
  final SyncProfile _profile;

  @override
  SettingsRepository get settings => _settings;
  @override
  SyncKeyStore get keys => _keys;
  @override
  SyncProfile get profile => _profile;

  @override
  final DeviceBook book;

  /// The signalling server to use when a link is made (the person's own, or the built-in one); null if there is none.
  @override
  final String? Function() serverOf;

  @override
  final RoomOpener openRoom;
  @override
  final LinkerFactory makeLinker;

  /// Told after a sync changed settings or the profile, so that what shows them can read them again.
  @override
  final VoidCallback? onSettingsChanged;

  /// The sync through a cloud folder (set when the app is put together; null where there is none).
  CloudSyncService? get cloud => _cloud;
  CloudSyncService? _cloud;
  set cloud(CloudSyncService? value) {
    _cloud?.removeListener(_cloudChanged);
    _cloud = value?..addListener(_cloudChanged);
    _cloudChanged();
  }

  /// The library is synced through the cloud folder here: it is on and its service has an account on this device. (The room is used
  /// all the same, to find the other devices that are online and to work on notes live.)
  @override
  bool get cloudCarries => _cloud?.folderNow != null;
  bool _carried = false;

  void _cloudChanged() {
    if (_disposed || cloudCarries == _carried) return;
    _carried = cloudCarries;
    notifyListeners();
  }

  /// The cloud accounts of the app, which a sync hands from one device to the other (the newer of each wins).
  @override
  final SyncedAccounts? accounts;

  /// How long a temporary browser may stay away before this device takes it out of the list.
  @override
  final Duration temporaryLife;

  @override
  final Duration heartbeat, offlineAfter, resync, changeDelay, offerFor, joinFor, manualFor, checkEvery, checkFor, rollCallWait;

  /// After a device was taken out: how often a device that has the new secret visits the room of the old one for the devices that do not
  /// (see [RotationState]), and for how long.
  @override
  final Duration graceEvery, graceFor;

  /// Asks the person before more than [bulkDeleteLimit] deletions from another device are applied; the sync settings attach to it.
  @override
  late final BulkDeleteGuard bulkDelete = BulkDeleteGuard()..onChange = () {
      if (!_disposed) notifyListeners();
    };

  /// Told when the secret of the profile was changed on this device (taking a device out, or being given the new one): what was made with
  /// the old one - the sign-in file of a cloud folder - is not good any more.
  @override
  Future<void> Function()? onSecretRotated;

  DeviceSyncService({
    required SettingsRepository settings,
    required SyncKeyStore keys,
    required SyncLibrary library,
    required SyncProfile profile,
    required this.serverOf,
    Stream<String>? changes,
    this.history,
    RoomOpener? openRoom,
    LinkerFactory? makeLinker,
    List<Map<String, Object>> Function()? iceServers,
    this.onSettingsChanged,
    this.accounts,
    LiveNotes? live,
    this.heartbeat = const Duration(seconds: 45),
    this.offlineAfter = const Duration(seconds: 130),
    this.resync = const Duration(minutes: 5),
    this.changeDelay = const Duration(seconds: 20),
    this.offerFor = const Duration(minutes: 10),
    this.joinFor = const Duration(minutes: 4),
    this.manualFor = const Duration(minutes: 2),
    this.checkEvery = const Duration(minutes: 10),
    this.checkFor = const Duration(seconds: 60),
    this.rollCallWait = const Duration(seconds: 5),
    this.temporaryLife = const Duration(hours: 1),
    this.graceEvery = const Duration(minutes: 10),
    this.graceFor = const Duration(minutes: 2),
  })  : _settings = settings,
        _keys = keys,
        _library = library,
        _profile = profile,
        book = DeviceBook(settings.get, settings.set),
        openRoom = openRoom ??
            ((server, secret) async {
              final room = ServerSyncRoom(server, secret);
              await room.connect();
              return room;
            }),
        makeLinker = makeLinker ?? ((room, me) => WebRtcLinker(room, me, iceServers: iceServers?.call() ?? defaultIceServers)) {
    _library.otherDevices = () => {for (final d in book.active) if (d.id != ids.identity?.id) d.id};
    _changesSub = changes?.listen((id) {
      if (!_library.isApplying(id)) run.localChanged();
    });
    _historySub = history?.edits.listen((_) => run.localChanged());
    if (live != null) this.live = live;
  }
  StreamSubscription<String>? _changesSub, _historySub;

  /// The histories of the notes, which go to the person's own devices with them.
  @override
  final NoteHistory? history;

  // ---- what is known

  @override
  SyncSecret? secret;
  @override
  String? server;
  bool _auto = false;
  bool _check = false;
  bool _liveTogether = true;
  String _deviceName = '';
  bool _loaded = false;
  @override
  final Map<String, DateTime> lastSync = {};
  @override
  final Map<String, PeerState> peerStates = {};

  // ---- the parts
  @override
  late final IdentityKeeper ids = IdentityKeeper(this);
  @override
  late final SecretRotation rotation = SecretRotation(this);
  @override
  late final TemporaryBrowser temp = TemporaryBrowser(this);
  @override
  late final Pairing pairing = Pairing(this);
  @override
  late final SyncRooms rooms = SyncRooms(this);
  @override
  late final SyncRun run = SyncRun(this);

  @override
  bool get disposed => _disposed;
  @override
  bool get loaded => _loaded;

  /// This device is part of a profile that syncs (it has the secret).
  @override
  bool get isSetUp => secret != null;

  /// The secret of the profile (null before there is one); the sync through a cloud folder seals its files with a key from it.
  SyncSecret? get profileSecret => secret;

  /// Stay in the room and sync whenever another device is there too (the server learns when this device is online).
  @override
  bool get auto => _auto;

  /// Look for the other devices from time to time (when the app starts, comes to the front, and every [checkEvery]): the device
  /// is in the room for [checkFor] and syncs if another is there. The server learns of these short visits, not of more.
  @override
  bool get check => _check;

  /// Work on a note that is open on two devices at the same time, live: while a note is open the device is in the room and tells the
  /// others (sealed) which notes it has open. Off: it does not say, nothing is worked on live, and the copies come together at the
  /// next sync.
  @override
  bool get liveTogether => _liveTogether;

  @override
  String get deviceName => _deviceName;
  String? get deviceId => ids.identity?.id;

  /// This device's identity (its id and the key it proves it by), once it has one; null before.
  DeviceIdentity? get identity => ids.identity;

  /// The signalling server this device's room is on: the one its profile was linked with, or else the one in the live collaboration
  /// settings (a device that signed in through a cloud folder was never linked, so it has none of its own).
  @override
  String? get signalServer => server ?? serverOf();

  /// The other devices of the profile.
  List<PeerState> get peers => [
        for (final d in book.active)
          if (d.id != ids.identity?.id) peerStates.putIfAbsent(d.id, () => PeerState(d.id, d.name))
            ..name = d.name
            ..temporary = temp.devices.containsKey(d.id)
            ..lastSync = lastSync[d.id],
      ];

  /// The devices that wait for a yes here, as a device that was taken out had let them in (see [DeviceBook.held]); [approveDevice] or
  /// [removeDevice] answers.
  List<PairedDevice> get heldDevices => book.held;

  /// Whether this device is in the room on the signalling server now.
  bool get connected => rooms.room?.connected ?? false;

  /// Why the last attempt to reach the server or another device did not work.
  String? get problem => ids.outOfStep
      ? tr(
          'The other devices have another key for this device than the one it signs with, so they refuse it. Sign out of the profile on this device and sign in again.',
        )
      : problemText;
  @override
  String? problemText;

  /// Whether the entry of this device on its own list holds another key than the one it signs with (see [IdentityKeeper.diagSelf]).
  bool get keyOutOfStep => ids.outOfStep;

  Future<void> load() async {
    _deviceName = (await _settings.get(SyncSettingKeys.deviceName)) ?? _defaultDeviceName();
    _auto = (await _settings.get(SyncSettingKeys.auto)) == '1';
    _check = (await _settings.get(SyncSettingKeys.check)) == '1';
    _liveTogether = (await _settings.get(SyncSettingKeys.live)) != '0';
    final bytes = await _keys.profileSecret();
    secret = bytes == null || bytes.length != SyncSecret.length ? null : SyncSecret(bytes);
    // who this device is: needed by more than the room (the sync through a cloud folder, the list of the other devices), and
    // the room may never open when the folder carries the sync
    if (secret != null) await ids.ensure();
    server = await _settings.get(SyncSettingKeys.server);
    temp.isTemporary = kIsWeb && temporaryMarked;
    try {
      final saved = jsonDecode((await _settings.get(SyncSettingKeys.temp)) ?? '{}') as Map;
      for (final e in saved.entries) {
        temp.devices[e.key as String] = e.value as int;
      }
    } catch (_) {}
    temp.start();
    try {
      final last = jsonDecode((await _settings.get(SyncSettingKeys.last)) ?? '{}') as Map;
      for (final e in last.entries) {
        lastSync[e.key as String] = DateTime.fromMillisecondsSinceEpoch(e.value as int);
      }
    } catch (_) {
      // forgotten times are only shown as never
    }
    await _library.loadPeerLocks();
    await book.load();
    await rotation.load();
    ids.diagSelf('start');
    syncDiag(
      'start: profile ${secret == null ? 'none' : _profile.id}, server ${server ?? serverOf() ?? 'none'}, name $_deviceName, web=$kIsWeb',
    );
    _loaded = true;
    notifyListeners();
    run.scheduleChecks();
    await temp.expireTemporaryDevices();
    await rooms.applyPolicy();
  }

  static String _defaultDeviceName() => kIsWeb ? 'Web browser' : switch (Platform.operatingSystem) {
      'android' => 'Android',
      'ios' => 'iPhone/iPad',
      'macos' => 'Mac',
      'windows' => 'Windows PC',
      'linux' => 'Linux PC',
      _ => 'Device',
    };

  Future<void> setDeviceName(String name) async {
    final n = name.trim();
    if (n.isEmpty || n == _deviceName) return;
    _deviceName = n;
    await _settings.set(SyncSettingKeys.deviceName, n);
    // (the others learn the name from the list of devices, at the next sync)
    final me = ids.identity?.id;
    if (me != null) await book.rename(me, n, DateTime.now().millisecondsSinceEpoch);
    notifyListeners();
  }

  /// Starts the profile on this device alone (its secret and identity), without a signalling server: for the sync through a cloud
  /// folder, which needs a profile but no other device. Does nothing when the profile exists.
  Future<void> ensureProfile() async {
    if (secret != null) return;
    final me = await ids.ensure();
    final fresh = SyncSecret.create();
    await _keys.setProfileSecret(fresh.bytes);
    secret = fresh;
    syncDiag('ensureProfile: started a profile on ${me.id}');
    if (book.find(me.id) == null) {
      await book.add(PairedDevice(id: me.id, name: _deviceName, publicKey: me.publicKey, addedAt: DateTime.now().millisecondsSinceEpoch));
    }
    ids.diagSelf('ensureProfile');
    notifyListeners();
  }

  /// The id and name of the profile of the person (what a device that signs in with the recovery key takes over).
  String get profileId => _profile.id;
  String get profileName => _profile.name;

  /// Tells whoever shows the devices that the list changed (a device was added by something other than a pairing: see `CloudSignIn`).
  void refreshPeers() {
    if (!_disposed) notifyListeners();
  }

  /// This device becomes part of the profile whose [secret] it was given, without a link and without anyone saying yes on another
  /// device: it signed in with the recovery key (see `CloudSignIn`). It takes over the id and name of the profile and starts a list of
  /// devices with itself on it; the others are read from the cloud folder. Throws when the device is part of a profile already.
  ///
  /// [server] is the signalling server the devices of the profile meet on (the sign-in file says which): without it the device could not
  /// find them to work on a note live, unless it happens to have the same one in its settings.
  Future<DeviceIdentity> joinWithSecret(
    SyncSecret secret,
    String profileId,
    String profileName, {
    String server = '',
    bool recovery = false,
  }) async {
    if (this.secret != null) {
      throw StateError(
        tr(
          'This device is part of a profile already. Leave it first to sign in to another.',
        ),
      );
    }
    final me = await ids.ensure();
    await _keys.setProfileSecret(secret.bytes);
    this.secret = secret;
    if (server.isNotEmpty) {
      await _settings.set(SyncSettingKeys.server, server);
      this.server = server;
    }
    syncDiag(
      'joinWithSecret: ${me.id} (${keyTag(me.publicKey)}) signs in to profile $profileId, server ${server.isEmpty ? '(none given)' : server}',
    );
    await book.clear();
    await book.add(
      PairedDevice(
        id: me.id,
        name: _deviceName,
        publicKey: me.publicKey,
        addedAt: DateTime.now().millisecondsSinceEpoch,
        recovery: recovery,
      ),
    );
    ids.diagSelf('joinWithSecret');
    if (profileId.isNotEmpty) await _profile.adopt(profileId, profileName);
    peerStates.clear();
    lastSync.clear();
    run.scheduleChecks();
    onSettingsChanged?.call();
    notifyListeners();
    return me;
  }

  /// Makes [url] the signalling address of this device's room (the Notation server: `wss://host/api`) and moves the room there. The
  /// token of the account goes with it (see `ReconnectingSocket.tokenFor`).
  Future<void> useSignalServer(String url) async {
    if (server == url) return;
    await _settings.set(SyncSettingKeys.server, url);
    server = url;
    await rooms.close();
    await rooms.applyPolicy();
    notifyListeners();
  }

  /// Stops using [url] as the signalling address (after signing out of that Notation server) and falls back to the default one.
  Future<void> releaseSignalServer(String url) async {
    if (server == null || server!.replaceFirst(RegExp(r'/+$'), '') != url) return;
    await _settings.remove(SyncSettingKeys.server);
    server = null;
    await rooms.close();
    await rooms.applyPolicy();
    notifyListeners();
  }

  Future<void> setAuto(bool value) async {
    if (_auto == value) return;
    _auto = value;
    // (a note that is worked on live goes on: an open note keeps the device in the room without the automatic sync)
    await _settings.set(SyncSettingKeys.auto, value ? '1' : '0');
    notifyListeners();
    rooms.announce();
    await rooms.applyPolicy();
  }

  Future<void> setLiveTogether(bool value) async {
    if (_liveTogether == value) return;
    _liveTogether = value;
    await _settings.set(SyncSettingKeys.live, value ? '1' : '0');
    notifyListeners();
    if (rooms.room != null) rooms.hello(ask: true); // (the others learn what is open here now, or that nothing is)
    await rooms.applyPolicy();
    unawaited(_evaluateLive());
  }

  Future<void> setCheck(bool value) async {
    if (_check == value) return;
    _check = value;
    await _settings.set(SyncSettingKeys.check, value ? '1' : '0');
    notifyListeners();
    run.scheduleChecks();
  }

  /// Takes the device [id] out of the profile. With [rotate] (the default) the profile gets a new secret too, which the other devices are
  /// given at their next meeting over their proven, sealed lines; the removed device still has the old one, with which it can no longer
  /// read what is made from now on, and is told to forget the profile when it shows up in the old room. (A browser that was only here
  /// for a while goes without: [expireTemporaryDevices].)
  @override
  Future<void> removeDevice(String id, {bool rotate = true}) async {
    await book.remove(id, DateTime.now().millisecondsSinceEpoch);
    await book.vouchFor(id, await ids.ensure());
    peerStates.remove(id);
    await _library.forgetMarks(id);
    if (rotate && secret != null && id != ids.identity?.id) await rotation.rotate(id);
    notifyListeners();
  }

  /// A device of the profile says yes to the device [id] that signed in with the recovery key or is held: it is not pending any more, and the other
  /// devices take the approval at their next meeting.
  Future<void> approveDevice(String id) async {
    final me = await ids.ensure();
    if (await book.approve(id, me)) {
      onSettingsChanged?.call();
      notifyListeners();
    }
  }

  /// This device leaves the profile: the secret and the list of devices are forgotten here (the notes stay).
  @override
  Future<void> leave() async {
    // the sessions with the devices of the profile end: this one is not one of them any more
    for (final note in {..._hosts.keys, ..._joinedHost.keys, ...?live?.ownNotes}) {
      await _leaveLive(note);
    }
    await rooms.close();
    syncDiag('leave: ${ids.identity?.id} leaves the profile');
    await _keys.setProfileSecret(null);
    await rotation.clear(apply: false);
    await book.clear();
    // (what the others have of this device - its key under its id - is not trusted again by a device that comes back as the same one:
    // it comes back as a new one, which is also the way out of an id whose key got out of step)
    await ids.forget();
    ids.outOfStep = false;
    await _settings.remove(SyncSettingKeys.server);
    secret = null;
    server = null;
    pairing.offering = false;
    peerStates.clear();
    lastSync.clear();
    run.stopWindows();
    await setAuto(false);
    notifyListeners();
  }

  /// What the sync reads and writes; the screen tells it which notes are open.
  @override
  SyncLibrary get library => _library;

  /// The app is back in front: the connection to the room, which may have been cut in the background, is made again.
  void wake() {
    rooms.room?.wake();
    run.startCheck();
    if (rooms.missedWhileHidden) {
      rooms.missedWhileHidden = false;
      run.syncOnlinePeers();
    }
  }

  @override
  Future<void> forceAuto() async {
    _auto = true;
    await _settings.set(SyncSettingKeys.auto, '1');
  }

  // ---- working on one note live on two devices

  /// The live sessions of the app (set when there are any to start).
  @override
  LiveNotes? get live => _live;
  LiveNotes? _live;
  StreamSubscription<String>? _editorsReady;

  set live(LiveNotes? value) {
    _editorsReady?.cancel();
    _live?.changes.removeListener(_sessionChanged);
    _live = value;
    _lastStatus.clear();
    value?.changes.addListener(_sessionChanged);
    // (the editor of a note that was reported open registers a moment later, once it has loaded the note: a session can start then)
    _editorsReady = value?.editorsReady.listen((note) {
      if (_openNotes.contains(note)) unawaited(_evaluateLive());
    });
  }

  final Map<String, ({bool host, int people, bool ended})> _lastStatus = {};

  /// A session changed: when the host is left alone the note is saved and synced (the devices that were in it have it already, the
  /// others get it); when it is over for this device, what the devices had counts as agreed, so that the copies that follow - each
  /// device saved the note at its own moment - are not taken for changes made on both sides.
  void _sessionChanged() {
    final l = _live;
    if (_disposed || l == null) return;
    for (final note in {..._lastStatus.keys, ..._openNotes, ...l.ownNotes}) {
      final st = l.status(note);
      if (st == null) continue;
      final prev = _lastStatus[note];
      _lastStatus[note] = st;
      if (prev != null && prev.host && st.host && prev.people > 1 && (st.people <= 1 || st.ended)) unawaited(_publishLive(note));
      if (prev != null && !prev.ended && st.ended) {
        // (only the devices that were in it: one that was not, or left early, may have changed the note on its own meanwhile)
        unawaited(_library.markNoteAgreed(note, _liveWith.remove(note) ?? const {}));
        // (the host closed the note, or went: the room says who hosts now, if the note is still open on two devices)
        unawaited(Future<void>.delayed(Duration.zero, _evaluateLive));
      }
    }
  }


  /// At most this many open notes are told to the other devices.
  static const maxOpenNotes = 12;

  Set<String> _openNotes = const {};

  @override
  Set<String> get openNotes => _openNotes;
  final Map<String, _OwnHost> _hosts = {};
  final Set<String> _joiningLive = {};
  @override
  final Map<String, int> liveFailures = {};
  Timer? _liveRetry;

  /// The notes that are open on the screen of this device now. A note that is open on two devices of the profile is worked on live
  /// (with the automatic sync on, as that is what lets the devices know about each other): the device with the lower id hosts a
  /// session, the other joins it. The sessions go over the direct connection between the devices, after both proved who they are.
  void setOpenNotes(Set<String> ids) {
    if (setEquals(ids, _openNotes)) return;
    _openNotes = Set.unmodifiable(ids);
    notifyListeners(); // (the tab of a temporary browser must not be closed while a note is open)
    if (rooms.room != null) rooms.hello(ask: true); // (the others answer with what they have open)
    unawaited(rooms.applyPolicy().then((_) => _evaluateLive())); // (a note that is open brings the device into the room, the last one closed takes it out)
  }

  final Set<String> _hostingStarting = {};

  /// The device that hosts the session this device joined, by note.
  final Map<String, String> _joinedHost = {};

  /// The devices this device is in a live session with, by note: the host for a guest, the guests that are still connected for the
  /// host. When the session ends, the note counts as agreed with them, and only them.
  final Map<String, Set<String>> _liveWith = {};

  @override
  Future<void> evaluateLive() => _evaluateLive();

  @override
  void acceptLive(LiveLink link) => _acceptLive(link);

  @override
  Future<Uint8List?> liveSecretFor(String note, String peer) => _liveSecretFor(note, peer);

  // ---- what the parts keep, as the screens ask for it

  /// The link that is on offer now, if any.
  SyncLink? get offeredLink => pairing.offeredLink;

  /// Devices that ask to be added and wait for a yes.
  List<JoinRequest> get requests => List.unmodifiable(pairing.requests);

  /// At most this many devices wait for a yes at once.
  static const maxRequests = Pairing.maxRequests;

  /// Makes the link for another device to join this profile with (and, the first time, the profile's secret) and waits for it
  /// for a while. Throws when there is no signalling server to use.
  Future<SyncLink> offerLink() => pairing.offerLink();
  void stopOffering() => pairing.stopOffering();

  /// The person's answer to a device that asks to be added.
  void answer(int requestId, bool yes) => pairing.answer(requestId, yes);

  /// This device came with a link and is looking for the device that made it.
  bool get joining => pairing.joining;

  /// The six digits to compare with those on the other device, once the other device is found.
  String? get joinCode => pairing.joinCode;
  String? get joinProblem => pairing.joinProblem;

  /// Whether the last join worked.
  bool get joined => pairing.joined;

  /// Comes into the profile of [link]: looks for the device that made it, shows the code, and - when the person there says yes -
  /// takes over the profile (id and name) and the notes, folders and settings.
  Future<void> joinWith(SyncLink link) => pairing.joinWith(link);
  void cancelJoin() => pairing.endJoin();

  /// The person's answer to "does the other device show the same code?". A no ends the join and takes nothing over.
  void confirmJoinCode(bool same) => pairing.confirmJoinCode(same);

  /// Whether the code is shown and waits for the person to say it is the same.
  bool get joinCodeNeedsAnswer => pairing.joinCodeNeedsAnswer;

  /// The code that is on offer now for a device with a profile to scan.
  ConnectLink? get connectOffer => pairing.connectCode;

  /// Browser: a device answered the code and the six digits are shown ([joinCode]); [takeConnect] goes on with the join.
  bool get connectAnswered => pairing.connectAnswered;
  Future<ConnectLink> startConnect() => pairing.startConnect();
  void stopConnect() => pairing.stopConnect();
  bool takeConnect() => pairing.takeConnect();
  Future<void> answerConnect(ConnectLink code) => pairing.answerConnect(code);

  /// Phone: it waits for a browser that showed a code.
  bool get answeringConnect => pairing.answeringConnect;

  /// This browser holds a temporary session: it signs out when its tab is closed (see lib/web/temporary_session_web.dart).
  bool get temporary => temp.temporary;

  /// Something changed here that no sync has carried to another device yet (a temporary session only: closing the tab would lose it).
  bool get unsynced => temp.unsynced;

  /// A browser that is here for a while only does not take every note of the profile: it lists them, and a note comes when it is opened
  /// ([fetchNote]).
  bool get lazyNotes => temp.lazyNotes;

  /// Makes sure the content of note [id] is here before it is opened (at most [fetchFor]). True if the note can be opened.
  Future<bool> fetchNote(String id) => temp.fetchNote(id);
  static const fetchFor = TemporaryBrowser.fetchFor;
  Future<void> expireTemporaryDevices() => temp.expireTemporaryDevices();

  /// Browser: ends the temporary session now. The profile is left, the tab is marked as gone and the page opens again.
  Future<void> signOutTemporary() => temp.signOutTemporary();

  /// Whether a manual sync is looking for the other devices.
  bool get lookingForDevices => run.manualUntil != null;

  /// Looks for the other devices of the profile for a couple of minutes and syncs with those that are there; they have to be
  /// looking too (or have the automatic sync on).
  Future<void> syncNow() => run.syncNow();

  /// Asks the other devices to say whether they are there (when the settings are in front, every half minute).
  void refreshStatus() => run.refreshStatus();

  /// How many syncs are under way now.
  int get activeSyncs => run.active;

  /// Counts a sync as under way that never ends (for tests of what waits on syncs).
  @visibleForTesting
  void debugHangSync() => run.active++;

  /// What the sync that is running does now, and how far it is.
  String? get progress => run.progress;
  double? get fraction => run.fraction;

  /// How many times in a row a sync that failed is tried again by itself.
  static const maxRetries = SyncRun.maxRetries;

  /// Some devices have not been given the new secret yet (0: all have it).
  int get devicesWithoutNewSecret => rotation.devicesWithoutNewSecret;

  bool _disposed = false;

  @override
  void notifyListeners() {
    if (_disposed) return;
    temp.updateLeaveGuard();
    super.notifyListeners(); // (work that was under way when the service went away ends quietly)
  }

  @override
  void changed() => notifyListeners();

  @override
  void dispose() {
    _disposed = true;
    _cloud?.removeListener(_cloudChanged);
    _live?.changes.removeListener(_sessionChanged);
    _editorsReady?.cancel();
    pairing.dispose();
    temp.dispose();
    rotation.dispose();
    run.dispose();
    _liveRetry?.cancel();
    for (final h in _hosts.values) {
      h.close();
    }
    _hosts.clear();
    _changesSub?.cancel();
    _historySub?.cancel();
    unawaited(rooms.close());
    super.dispose();
  }
}
