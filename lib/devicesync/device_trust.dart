import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../l10n/language.dart';
import '../core/hlc.dart';
import 'sync_keys.dart';
import 'sync_library.dart' show SyncManifest;

/// What decides who may be on the list of devices, and what happens when a device is taken off it (step 3.7 of the hardening plan).
/// Kept apart from the session and the device list so that those only call it.

/// **Approval of a new device.** A device is added to the profile by a person saying yes on a device that is in it. That device signs the
/// new device's id, key and time of joining with its own device secret (the *approval*), and the approval travels with the entry of the
/// list. Another device that hears of a new entry from a peer takes it in only when it carries a valid approval of a device that is on
/// its own list: a peer that merely lists a device, or a forged entry, adds nothing. A device a person added by hand (the pairing on this
/// very device, the sign-in with the recovery key) is a different door and does not need it.
///
/// An approval is worth as much as the device that gave it. When that one is taken out, the device that takes it out signs anew for those it
/// had approved and that stay; one that is not on that list was added behind the person's back, and is held until they say yes (see
/// `DeviceBook.held`).
class DeviceApproval {
  DeviceApproval._();

  static List<int> message(String id, Uint8List key, int addedAt) => utf8.encode('notation-device-approval-v1|$id|${base64.encode(key)}|$addedAt');

  static Future<Uint8List> sign(DeviceIdentity approver, String id, Uint8List key, int addedAt) => approver.sign(message(id, key, addedAt));

  /// Whether [signature] is [approverKey]'s approval of the device [id] with [key] that joined at [addedAt].
  static Future<bool> verify(Uint8List approverKey, String id, Uint8List key, int addedAt, Uint8List signature) =>
      DeviceIdentity.verify(approverKey, message(id, key, addedAt), signature);
}

/// How long a device that signed in with the recovery key stays *pending*: the other devices show it and any of them can revoke it (or
/// confirm it); after this it counts as one of the profile like any other.
const pendingWindow = Duration(days: 7);

/// More deletions than this in one sync, from one other device, are asked about first.
const bulkDeleteLimit = 50;

/// A sync that would delete [count] notes, folders and graphs because the device [from] did, waiting for the person's answer.
class BulkDeleteRequest {
  final int count;
  final String from;
  final Completer<bool> _answer = Completer<bool>();

  BulkDeleteRequest(this.count, this.from);

  Future<bool> get answer => _answer.future;
  bool get answered => _answer.isCompleted;

  void _complete(bool allow) {
    if (!_answer.isCompleted) _answer.complete(allow);
  }
}

/// Asks the person about big deletions that come from another device. [attached] counts the screens that can show the question (the sync
/// settings); with none, a sync is not waiting for an answer nobody can give: the deletions are held back and [held] says so, until
/// a sync runs while a screen is open.
class BulkDeleteGuard {
  /// How long the question waits for an answer; none counts as no.
  final Duration patience;

  BulkDeleteGuard({this.patience = const Duration(minutes: 5)});

  final List<BulkDeleteRequest> requests = [];
  int _attached = 0;
  void Function()? onChange;

  /// The latest deletions that were held back for lack of a screen or an answer (count and device), until the person gets to decide.
  ({int count, String from})? held;

  void attach() => _attached++;
  void detach() {
    if (_attached > 0) _attached--;
  }

  /// Whether [count] deletions from the device [from] may be applied. Not more than [bulkDeleteLimit] always may; beyond it the person
  /// is asked. Without a screen to ask on, or without an answer in time, they may not (and are asked again at the next sync).
  Future<bool> allow(int count, String from) async {
    if (count <= bulkDeleteLimit) return true;
    if (_attached == 0) {
      held = (count: count, from: from);
      onChange?.call();
      return false;
    }
    final r = BulkDeleteRequest(count, from);
    requests.add(r);
    onChange?.call();
    final yes = await r.answer.timeout(patience, onTimeout: () => false);
    requests.remove(r);
    if (yes) {
      held = null;
    } else {
      held = (count: count, from: from);
    }
    r._complete(false);
    onChange?.call();
    return yes;
  }

  void answer(BulkDeleteRequest r, bool allow) {
    r._complete(allow);
  }
}

/// **Rollback detection** for a cloud folder: each device remembers the newest thing it has seen in the manifest of every other device
/// (the highest version of any note, folder, setting, graph or deletion it lists, a hybrid logical clock, see `Hlc`) and refuses a
/// manifest of that device that is older, with a warning. A service that serves an old copy of a device's files (a restored backup, or
/// somebody who holds the folder) would otherwise have it taken for what the device now has.
class ManifestWatermarks {
  static const settingKey = 'sync_manifest_marks';

  /// A manifest this much older than the newest seen still passes: versions are times, and the newest thing in a manifest can leave it
  /// when the thing is deleted for good while a clock that was ahead had made it. Rolling a device's files back by less than this is not
  /// told from that.
  static const slack = Duration(hours: 1);

  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;
  final String prefix;

  ManifestWatermarks(this._read, this._write, {this.prefix = ''});

  /// The newest version in [m] (0 for a manifest that lists nothing).
  static int newest(SyncManifest m) {
    var top = 0;
    void see(int v) {
      final n = Hlc.clamped(Hlc.norm(v)); // (a version from a clock that is far ahead counts as no more than a day ahead, as when versions are compared)
      if (n > top) top = n;
    }

    for (final n in m.allNotes) {
      see(n.version);
    }
    for (final f in m.folders) {
      see(f.hlc);
    }
    for (final s in m.settings) {
      see(s.hlc);
    }
    for (final g in m.graphs) {
      see(g.hlc);
    }
    for (final t in m.tombs) {
      see(Hlc.fromMs(t.at));
    }
    return top;
  }

  Future<Map<String, int>> _load() async {
    try {
      final raw = await _read('$prefix$settingKey');
      if (raw == null || raw.isEmpty) return {};
      return {for (final e in (jsonDecode(raw) as Map).entries) e.key as String: (e.value as num).toInt()};
    } catch (_) {
      return {};
    }
  }

  /// Takes the manifest of the device [id] (called [name]) into account: throws a [StateError] with a warning when it is older than one
  /// seen before, otherwise remembers the newest version it holds.
  Future<void> check(String id, String name, SyncManifest m) async {
    final marks = await _load();
    final now = newest(m), seen = marks[id] ?? 0;
    final slackVersions = Hlc.fromMs(slack.inMilliseconds);
    if (seen > 0 && now + slackVersions < seen) {
      throw StateError(tr('The files of {device} in the cloud folder are older than ones seen before, so they were not taken (the folder may have been put back to an earlier state). To accept them anyway, take {device} out of the profile and add it again.', {'device': name}));
    }
    if (now > seen) {
      marks[id] = now;
      await _write('$prefix$settingKey', jsonEncode(marks));
    }
  }

  /// Forgets what was seen of [id] (it was taken out of the profile, or this device left it).
  Future<void> forget([String? id]) async {
    final marks = await _load();
    if (id == null) {
      marks.clear();
    } else {
      marks.remove(id);
    }
    await _write('$prefix$settingKey', jsonEncode(marks));
  }
}

/// **A new secret when a device is taken out.** The device that removed another makes a new profile secret and puts the old one aside as
/// the *previous* secret. The new secret reaches the others at their next meeting over the proven, sealed line (see
/// `SyncSession`): each side is on the list of the other and neither is the removed one. Until all have it, the devices that have the
/// new secret visit the room of the old one now and then, where those that do not are still to be found; they then hand it over. The
/// removed device is told, in the same room, that it was removed and forgets the profile; the visits go on for it (the list [tell]) after
/// all the others have the secret, until it was told or [keepFor] has passed.
///
/// Kept in the settings under [settingKey]: who is still owed the secret, and since when. The secrets themselves are in the key store.
class RotationState {
  static const settingKey = 'sync_rotation';

  /// How long the old room is still visited for devices that did not come: after this they are to be added again.
  static const keepFor = Duration(days: 30);

  /// The devices that still have to be given the new secret.
  final Set<String> owed;

  /// The removed devices that still have to be told (in the old room) that they were taken out. They may show up long after all the
  /// others have the new secret, so the old room is visited for them too, until they were told or [keepFor] has passed.
  final Set<String> tell;

  /// When the secret was changed (ms since the epoch).
  final int at;

  RotationState(this.owed, this.at, [Set<String>? tell]) : tell = tell ?? <String>{};

  bool get done => owed.isEmpty && tell.isEmpty;

  bool expired([int? now]) => (now ?? DateTime.now().millisecondsSinceEpoch) - at > keepFor.inMilliseconds;

  String toText() => jsonEncode({'owed': owed.toList(), if (tell.isNotEmpty) 'tell': tell.toList(), 'at': at});

  static RotationState? parse(String? text) {
    if (text == null || text.isEmpty) return null;
    try {
      final j = jsonDecode(text) as Map;
      return RotationState({for (final id in (j['owed'] as List)) id as String}, j['at'] as int, {for (final id in (j['tell'] as List? ?? const [])) id as String});
    } catch (_) {
      return null;
    }
  }
}
