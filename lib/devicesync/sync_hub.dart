
import '../history/note_history.dart';
import 'package:flutter/foundation.dart';

import '../data/settings_repository.dart';
import 'device_sync_service.dart';
import 'device_trust.dart';
import 'identity_keeper.dart';
import 'live_notes.dart';
import 'pairing.dart';
import 'secret_rotation.dart';
import 'sync_accounts.dart';
import 'sync_devices.dart';
import 'sync_keys.dart';
import 'sync_library.dart';
import 'sync_rooms.dart';
import 'sync_run.dart';
import 'sync_session.dart';
import 'temporary_browser.dart';

/// The keys under which the sync settings are kept.
abstract final class SyncSettingKeys {
  static const auto = 'sync_auto';
  static const check = 'sync_check';
  static const live = 'sync_live';
  static const deviceId = 'sync_device_id';
  static const deviceName = 'sync_device_name';
  static const server = 'sync_server';
  static const last = 'sync_last';
  static const temp = 'sync_temp_devices';
}

/// What the parts of a [DeviceSyncService] (who this device is, the new secret after a device was taken out, the browser that is here for a
/// while, adding devices, the room, one run of the sync) may ask of the service and of each other. The service is the only implementation;
/// the parts keep their own state.
abstract class SyncHub {
  SettingsRepository get settings;
  SyncKeyStore get keys;
  SyncLibrary get library;

  /// The histories of the notes (null: none are kept or synced).
  NoteHistory? get history;

  SyncProfile get profile;
  DeviceBook get book;
  String? Function() get serverOf;
  VoidCallback? get onSettingsChanged;
  Future<void> Function()? get onSecretRotated;
  SyncedAccounts? get accounts;
  BulkDeleteGuard get bulkDelete;
  RoomOpener get openRoom;
  LinkerFactory get makeLinker;

  // the waits (see the constructor of the service)
  Duration get heartbeat;
  Duration get offlineAfter;
  Duration get resync;
  Duration get changeDelay;
  Duration get offerFor;
  Duration get joinFor;
  Duration get manualFor;
  Duration get checkEvery;
  Duration get checkFor;
  Duration get rollCallWait;
  Duration get temporaryLife;
  Duration get graceEvery;
  Duration get graceFor;

  /// Whether the service was disposed (work that was under way ends quietly), and whether it has read its settings.
  bool get disposed;
  bool get loaded;
  bool get isSetUp;

  /// The secret of the profile and the signalling server it is on (null before there is a profile).
  SyncSecret? secret;
  String? server;
  String? get signalServer;
  bool get auto;
  bool get check;
  bool get liveTogether;
  String get deviceName;
  bool get cloudCarries;

  /// The other devices as they are known (by id), and when each was synced with last.
  Map<String, PeerState> get peerStates;
  Map<String, DateTime> get lastSync;

  /// Why the last attempt to reach the server or another device did not work.
  String? problemText;

  /// The live sessions, the notes open here, and the failed tries to join one.
  LiveNotes? get live;
  Set<String> get openNotes;
  Map<String, int> get liveFailures;

  /// Tells whoever shows the sync that something changed.
  void changed();

  /// Turns the automatic sync on (a browser that is here for a while: there is no later time to press "Sync now").
  Future<void> forceAuto();

  /// This device leaves the profile.
  Future<void> leave();

  Future<void> removeDevice(String id, {bool rotate = true});

  /// Works out again which notes are worked on live with which device, and accepts a device that asks to join the session of one.
  Future<void> evaluateLive();
  void acceptLive(LiveLink link);
  Future<Uint8List?> liveSecretFor(String note, String peer);

  // ---- the parts
  IdentityKeeper get ids;
  SecretRotation get rotation;
  TemporaryBrowser get temp;
  Pairing get pairing;
  SyncRooms get rooms;
  SyncRun get run;
}
