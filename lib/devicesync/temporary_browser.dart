import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../web/temporary_session.dart';
import 'sync_devices.dart';
import 'sync_hub.dart';

/// A browser that is part of the profile for a while only: the guard against closing its tab, the notes it lists and fetches when they are
/// opened, and the temporary browsers a device takes out of its list when they were not seen for an hour.
class TemporaryBrowser {
  final SyncHub hub;
  TemporaryBrowser(this.hub);

  DeviceBook get book => hub.book;

  bool isTemporary = false;
  bool isUnsynced = false;
  Timer? _timer;
  final Map<String, int> devices = {};

  /// This browser holds a temporary session: it signs out when its tab is closed (see lib/web/temporary_session_web.dart).
  bool get temporary => isTemporary && hub.isSetUp;

  /// Something changed here that no sync has carried to another device yet (a temporary session only: closing the tab would lose it).
  bool get unsynced => temporary && isUnsynced;

  /// The tab must not be closed lightly: there are changes no other device has, a sync is under way, or a note is open (what is typed
  /// in it may not be saved yet).
  bool get _mustStay => temporary && (isUnsynced || hub.run.active > 0 || hub.openNotes.isNotEmpty);

  void updateLeaveGuard() => warnBeforeLeaving(_mustStay);

  /// A browser that is here for a while only does not take every note of the profile: it lists them, and a note comes when it is opened
  /// ([fetchNote]). Only in the browser, and only for a temporary session - a device that is part of the profile for good keeps all.
  bool get lazyNotes => kIsWeb && temporary;

  /// Makes sure the content of note [id] is here before it is opened: a note that is only listed is asked for from the other devices
  /// (at most [fetchFor]). True if the note can be opened (it is here in full, or this device keeps every note anyway).
  Future<bool> fetchNote(String id) async {
    if (!await hub.library.isStub(id)) return true;
    hub.library.request(id);
    final until = DateTime.now().add(fetchFor);
    var last = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      while (DateTime.now().isBefore(until) && !hub.disposed) {
        if (hub.run.running.isEmpty && DateTime.now().difference(last) >= const Duration(seconds: 6)) {
          last = DateTime.now();
          hub.run.syncOnlinePeers(force: true);
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
        if (!await hub.library.isStub(id)) return true;
      }
      return false;
    } finally {
      hub.library.withdraw(id);
    }
  }

  /// How long [fetchNote] waits for the other devices.
  static const fetchFor = Duration(seconds: 45);

  
  Future<void> save() => hub.settings.set(SyncSettingKeys.temp, jsonEncode(devices));

  /// Takes the temporary browsers out of the list that were not seen for [hub.temporaryLife] (one that is online now is seen now). The
  /// removal is carried to the other devices of the profile like any other.
  Future<void> expireTemporaryDevices() async {
    if (devices.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    var changed = false;
    for (final id in devices.keys.toList()) {
      if (book.find(id) == null) {
        devices.remove(id); // (taken out by hand, or by another device)
        changed = true;
      } else if (hub.peerStates[id]?.online ?? false) {
        devices[id] = now;
      } else if (now - devices[id]! > hub.temporaryLife.inMilliseconds) {
        devices.remove(id);
        changed = true;
        if (!hub.disposed) await hub.removeDevice(id, rotate: false);
      }
    }
    if (changed && !hub.disposed) await save();
  }

  /// Browser: ends the temporary session now. The profile is left, the tab is marked as gone and the page opens again, which throws
  /// away what the browser held of it.
  Future<void> signOutTemporary() async {
    await hub.leave();
    markTemporary(); // (a browser that was paired the usual way is signed out the same way: marked, then its tab is gone)
    isTemporary = false;
    isUnsynced = false;
    warnBeforeLeaving(false);
    endTemporary();
    reloadPage();
  }

  /// Starts taking out the browsers that were not seen for a while, every few minutes.
  void start() => _timer ??= Timer.periodic(const Duration(minutes: 5), (_) => unawaited(expireTemporaryDevices()));

  void dispose() => _timer?.cancel();
}
