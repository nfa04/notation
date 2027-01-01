import 'dart:async';

import '../data/note_data.dart';
import '../models/canvas_models.dart';
import '../ui_types.dart' show Offset;
import 'replica.dart';
import 'session_hub.dart';
import 'session_types.dart';

/// The note the session works on: the screen's (a [CollabBinding]), or while there is none a copy that is kept up to date and handed to
/// the owner of the note to save; what arrives while there is neither is kept aside.
class NoteHolder {
  final SessionHub hub;
  NoteHolder(this.hub);

  SessionRole get role => hub.role;
  String get site => hub.site;
  Replica get replica => hub.replica;
  set replica(Replica r) => hub.replica = r;

  /// The screen's hold on the note (null while no screen shows it).
  CollabBinding? binding;

  /// The note as the session keeps it while there is no screen.
  NoteData? headless;

  /// Called (a moment after) changes from others were applied while no screen shows the note: the note
  /// that holds them is to be kept.
  void Function(NoteData note)? onHeadlessChanged;
  Timer? _headlessTimer;

  /// Whether the first welcome has come (the note was made from it) and the screen is going away: the whole note goes to the host once
  /// the session holds it again.
  bool _sendAllLater = false;

  final List<CollabOp> _buffered = [];

  /// Readings of handwriting that came while no screen showed the note (a guest that was just let in has not opened it yet): the next
  /// screen is given them, they are not sent again. By what they are (`texts`, `corrected`, ...), then by the key of the strokes.
  final Map<String, Map<Object?, Object?>> _readings = {};

  /// What the others read or corrected: given to the screen, or kept for the one that comes.
  void takeReadings(Map<String, Object?> readings) {
    final take = binding?.onReadings;
    if (take != null) return take(readings);
    for (final e in readings.entries) {
      final of = e.value;
      if (of is! Map) continue;
      final kept = _readings.putIfAbsent(e.key, () => {});
      if (kept.length < 5000) kept.addAll(of);
    }
  }

  /// Sends the whole note to the host, deleted things included.
  void sendAll() {
    final note = binding?.note() ?? headless;
    if (note == null) {
      _sendAllLater = true;
      return;
    }
    _sendAllLater = false;
    replica.localChanges(note, readImage: hub.imageReader); // (what is in the note counts as known from now on)
    final ops = replica.state(note, readImage: hub.imageReader, includeDeleted: true);
    hub.retryHeldPictures();
    if (ops.isEmpty) return;
    final json = [for (final o in ops) o.toJson()];
    if (hub.isBlind) {
      unawaited(hub.blindLink.sendOps(json));
      return;
    }
    if (hub.hostPeer == null) return;
    unawaited(hub.hostPeer!.send({'t': 'ops', 'ops': json}).then((_) {}, onError: (Object _) {}));
  }

  /// The note's owner (the editor) takes over a note that was made from the welcome: from now on changes
  /// go to and come from the screen.
  void attach(CollabBinding binding) {
    final held = headless;
    this.binding = binding;
    headless = null;
    _headlessTimer?.cancel();
    hub.pdfs.provider = binding.pdf ?? hub.pdfs.provider;
    if (held != null) {
      // The note on the screen was made from the welcome; changes that came in since were applied to the
      // headless copy. Bring the screen up to date with all of it, then carry on with the screen as the note.
      final old = replica;
      final catchUp = old.state(held, readImage: hub.imageReader, includeDeleted: true);
      replica = Replica(site, clock: old.clock, collectAfter: hub.timings.collectTextsAfter)
        ..holdBack.addAll(old.holdBack)
        ..wholeTexts = old.wholeTexts
        ..mergesTexts = old.mergesTexts
        ..translatesWholeTexts = old.translatesWholeTexts;
      binding.change(() {
        final note = binding.note();
        for (final op in catchUp) {
          replica.apply(note, op, makeBox: binding.makeBox, saveImage: binding.saveImage, onNoteField: binding.onNoteField);
        }
        if (old.picturesHeld) {
          // a picture whose file was not loaded has no change above: it goes on the screen as it is (and to the others as a new one)
          final there = {for (final list in note.images.values) for (final m in list) m.id};
          held.images.forEach((page, list) {
            final missing = [for (final m in list) if (!there.contains(m.id)) m];
            if (missing.isNotEmpty) note.images.putIfAbsent(page, () => []).addAll(missing);
          });
        }
      });
    }
    // anything else the screen has counts as known (and goes out at the next change)
    replica.localChanges(binding.note(), readImage: hub.imageReader);
    hub.retryHeldPictures();
    if (_sendAllLater) sendAll();
    hub.changed();
    if (_readings.isNotEmpty) {
      // (a moment later: the screen is still being set up)
      scheduleMicrotask(() {
        if (!identical(this.binding, binding) || _readings.isEmpty) return;
        final kept = Map<String, Object?>.of(_readings);
        _readings.clear();
        binding.onReadings?.call(kept);
      });
    }
  }

  /// The screen that showed the note is gone (the person went elsewhere in the app); the session goes
  /// on with [note], the note as it was saved, taking in changes from others until a screen takes over again.
  void detach(NoteData note) {
    binding = null;
    headless = note;
    if (_buffered.isNotEmpty) {
      final ops = List.of(_buffered);
      _buffered.clear();
      _applyToHeadless(ops);
      if (role == SessionRole.host) hub.flushAny(); // (whole texts of an older app among them are changes of this device now)
    }
    if (_sendAllLater) sendAll();
  }

  /// The screen is going away: until [detach] gives the session a note to hold, what comes in is kept aside.
  void suspend() {
    // (a line still being drawn when the screen goes is a line of the note as it is)
    for (final id in replica.holdBack) {
      hub.lanes.wet.ended(id, kept: true);
    }
    replica.holdBack.clear();
    hub.flushLocal();
    binding = null;
    headless = null;
  }

  void _applyToHeadless(List<CollabOp> ops) {
    final note = headless!;
    for (final op in ops) {
      replica.apply(note, op,
          makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
          saveImage: hub.headlessImageSaver ?? (id, bytes, ext) => throw StateError('no place for pictures'),
          onNoteField: (f, d) => Replica.applyNoteField(note, f, d));
    }
    _headlessTimer?.cancel();
    _headlessTimer = Timer(const Duration(seconds: 1), () => onHeadlessChanged?.call(note));
  }

  /// Gives the note that was made from the welcome (with its id) to the session to keep up to date while there is no screen.
  void adopt(NoteData note) {
    if (binding == null) headless = note;
  }

  void takeRemote(Map<String, Object?> m) {
    final rawOps = m['ops'];
    if (rawOps is! List) return;
    final ops = [for (final j in rawOps) ?CollabOp.fromJson(j)];
    if (ops.isEmpty) return;
    for (final o in ops) {
      if (o.kind == ElementKind.stroke) hub.lanes.wet.finished(o.id); // the finished line takes the place of the one that was growing
    }
    final binding = this.binding;
    if (binding != null) {
      binding.change(() {
        final note = binding.note();
        for (final op in ops) {
          replica.apply(note, op, makeBox: binding.makeBox, saveImage: binding.saveImage, onNoteField: binding.onNoteField);
        }
      });
    } else if (headless != null) {
      _applyToHeadless(ops);
    } else {
      _buffered.addAll(ops);
    }
  }

  /// Takes in changes that did not come over the session (made on a copy while its owner was away) as if the
  /// person here had made them: put into the note, and sent to the others. They replace what is there.
  void applyExternal(List<CollabOp> ops) {
    if (ops.isEmpty || hub.state == SessionState.ended) return;
    final raw = Replica('external');
    final binding = this.binding;
    if (binding != null) {
      binding.change(() {
        final note = binding.note();
        for (final op in ops) {
          raw.apply(note, op, makeBox: binding.makeBox, saveImage: binding.saveImage, onNoteField: binding.onNoteField);
        }
      });
      hub.localChanged();
    } else if (headless != null) {
      final note = headless!;
      for (final op in ops) {
        raw.apply(note, op,
            makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
            saveImage: hub.headlessImageSaver ?? (id, bytes, ext) => throw StateError('no place for pictures'),
            onNoteField: (f, d) => Replica.applyNoteField(note, f, d));
      }
      final out = replica.localChanges(note, readImage: hub.imageReader);
      if (out.isNotEmpty && hub.state == SessionState.live && role == SessionRole.host) unawaited(hub.relayOps([for (final o in out) o.toJson()]));
      _headlessTimer?.cancel();
      _headlessTimer = Timer(const Duration(seconds: 1), () => onHeadlessChanged?.call(note));
    }
  }

  void dispose() => _headlessTimer?.cancel();
}
