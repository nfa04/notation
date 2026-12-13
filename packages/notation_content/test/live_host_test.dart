// These run on the plain Dart VM (`dart test`): a live session (the host with its door, the guests, the merging of what they draw and
// write) has to work without Flutter, so that a server can host one.
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:notation_content/collab/invite.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notation_content/collab/secure_box.dart';
import 'package:notation_content/collab/session.dart';
import 'package:notation_content/collab/transport.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/ui_types.dart';
import 'package:test/test.dart';

/// A guest's way to the host, over memory: it can be down (no new connection) and cut (its links are closed, as when a phone changes from
/// wifi to mobile data).
class Link implements JoinTransport {
  final LoopbackHub hub;
  bool down = false;
  final List<PeerChannel> _open = [];
  Link(this.hub);

  @override
  void Function(String stage)? onStage;

  @override
  Future<PeerChannel> connect() async {
    if (down) throw StateError('no network');
    final c = await hub.guest.connect();
    _open.add(c);
    unawaited(c.closed.then((_) => _open.remove(c)));
    return c;
  }

  Future<void> cut() async {
    for (final c in List.of(_open)) {
      await c.close();
    }
  }
}

/// The note as the owner of a session holds it (an editor does, in the app; a server holds it in memory).
class Holder {
  final NoteData note = NoteData(id: 'n');
  final Directory dir;
  late final CollabBinding binding;
  int _drawn = 0;
  Holder(this.dir) {
    binding = CollabBinding(
      note: () => note,
      change: (f) => f(),
      makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
      saveImage: (id, bytes, ext) => (File('${dir.path}/$id.$ext')..writeAsBytesSync(bytes)).path,
      onNoteField: (f, d) => Replica.applyNoteField(note, f, d),
    );
  }

  String draw(String who, int page, {double y = 10}) {
    final id = '$who-${_drawn++}';
    (note.strokes[page] ??= []).add(DrawingStroke(id: id, color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i < 6; i++) Offset(10.0 + i * 5, y + i)]));
    return id;
  }

  Set<String> get strokeIds => {for (final l in note.strokes.values) for (final s in l) s.id};
}

class Guest {
  final String name;
  final Link link;
  final Holder holder;
  late final CollabSession session;
  Guest(this.name, this.link, this.holder);

  String draw(int page, {double y = 10}) {
    final id = holder.draw(name, page, y: y);
    session.localChanged();
    return id;
  }
}

String uidOf(int i) => (i + 1).toString().padLeft(16, '0');

Future<void> waitUntil(bool Function() ok, Object what, {Duration timeout = const Duration(seconds: 20)}) async {
  final end = DateTime.now().add(timeout);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('gave up waiting for: ${what is String Function() ? what() : what}');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory dir;
  late LoopbackHub hub;
  late SessionInvite invite;
  late Holder hostHolder;
  late CollabSession host;
  late List<Guest> guests;

  void startHost({CollabTimings timings = const CollabTimings()}) {
    hub = LoopbackHub();
    invite = SessionInvite.create('ws://localhost:1', random: Random(9));
    host = CollabSession.host(invite, hub.host, hostHolder.binding, name: 'Anna', userId: uidOf(0), timings: timings);
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('live_host_');
    hostHolder = Holder(dir);
    hostHolder.note
      ..title = 'Seminar'
      ..documentText = 'DOC START ';
    hostHolder.note.textBoxes[0] = [TextBoxWidgetModel(id: 'shared', position: Offset.zero, initialText: 'START ')];
    hostHolder.draw('host', 0);
    guests = [];
    startHost();
  });

  tearDown(() async {
    for (final g in guests) {
      g.link.down = true;
      await g.session.end();
      g.session.dispose();
    }
    await host.end();
    host.dispose();
    dir.deleteSync(recursive: true);
  });

  /// [name] asks to join, the host says yes, and the guest makes its note from the welcome.
  Future<Guest> join(String name, {CollabTimings timings = const CollabTimings()}) async {
    final g = Guest(name, Link(hub), Holder(dir));
    final welcomed = Completer<Welcome>();
    g.session = await CollabSession.join(invite, g.link, name: name, userId: uidOf(guests.length + 1), onWelcome: welcomed.complete, imageSaver: g.holder.binding.saveImage, timings: timings);
    await waitUntil(() => host.pending.length == 1, 'the request of $name');
    expect(host.pending.single.name, name);
    await host.approve(host.pending.single.id);
    final w = await welcomed.future.timeout(const Duration(seconds: 5));
    g.holder.note
      ..title = w.note.title
      ..strokes = w.note.strokes
      ..textBoxes = w.note.textBoxes
      ..documentText = w.note.documentText;
    g.session.attach(g.holder.binding);
    guests.add(g);
    return g;
  }

  Future<void> settled() => waitUntil(() => guests.every((g) => g.session.state == SessionState.live) && host.participants.length == guests.length + 1,
      () => 'everybody is in the session (${guests.map((g) => '${g.name}:${g.session.state.name}').join(', ')}; the host sees ${host.participants.length})');

  Set<String> everything() => {...hostHolder.strokeIds, for (final g in guests) ...g.holder.strokeIds};

  /// Every replica has every stroke, and the same texts.
  Future<void> converged(Set<String> strokes, String why) async {
    String? wrong() {
      for (final (who, h) in [('host', hostHolder), for (final g in guests) (g.name, g.holder)]) {
        if (h.strokeIds.length != strokes.length || !h.strokeIds.containsAll(strokes)) return '$who has ${h.strokeIds.length} of ${strokes.length} strokes';
        if (h.note.documentText != hostHolder.note.documentText) return '$who has another document text: "${h.note.documentText}" and not "${hostHolder.note.documentText}"';
        if (h.note.textBoxes[0]!.single.text != hostHolder.note.textBoxes[0]!.single.text) {
          return '$who has another box text: "${h.note.textBoxes[0]!.single.text}" and not "${hostHolder.note.textBoxes[0]!.single.text}"';
        }
      }
      return null;
    }

    await waitUntil(() => wrong() == null, () => '$why: ${wrong()}');
  }

  test('the host approves guests, who get the note as it is, and what they draw and write is merged and fanned out', () async {
    final ben = await join('Ben');
    final cy = await join('Cy');
    final dee = await join('Dee');
    await settled();
    expect(host.pending, isEmpty);
    for (final g in guests) {
      expect(g.holder.note.title, 'Seminar');
      expect(g.holder.strokeIds, hostHolder.strokeIds, reason: 'the welcome has the stroke the host drew first');
      expect(g.holder.note.textBoxes[0]!.single.text, 'START ');
      expect(g.holder.note.documentText, 'DOC START ');
    }
    // they all draw at once, on a shared page and on their own
    final drawn = {...hostHolder.strokeIds};
    for (var round = 0; round < 3; round++) {
      drawn.add(hostHolder.draw('host', round % 2, y: 5.0 * round));
      host.localChanged();
      for (final g in guests) {
        drawn.add(g.draw(0, y: 30));
        drawn.add(g.draw(guests.indexOf(g) + 1, y: 60));
      }
    }
    // and they write in the same box and in the same document, each at another place
    ben.holder.note.textBoxes[0]!.single.text = '[Ben] START ';
    ben.session.localChanged();
    cy.holder.note.textBoxes[0]!.single.text = 'START [Cy]';
    cy.session.localChanged();
    dee.holder.note.documentText = 'DOC [Dee] START ';
    dee.session.localChanged();
    hostHolder.note.documentText = 'DOC START [Anna]';
    host.localChanged();
    await converged(drawn, 'after drawing and writing at once');
    expect(hostHolder.note.textBoxes[0]!.single.text, allOf(contains('[Ben]'), contains('[Cy]'), contains('START')));
    expect(hostHolder.note.documentText, allOf(contains('[Dee]'), contains('[Anna]')));
    expect(host.participants.map((p) => p.name), unorderedEquals(['Anna', 'Ben', 'Cy', 'Dee']));
    for (final g in guests) {
      expect(g.session.participants.length, 4);
    }
  });

  test('a guest whose link is cut comes back with its token, without the host being asked, and gets what it missed', () async {
    final ben = await join('Ben');
    final cy = await join('Cy');
    await settled();
    final drawn = {...hostHolder.strokeIds};
    ben.link.down = true;
    await ben.link.cut();
    await waitUntil(() => host.participants.length == 2, 'the host sees that Ben is gone');
    // while he is away: the others draw, and he draws too
    drawn.add(cy.draw(0));
    drawn.add(hostHolder.draw('host', 1));
    host.localChanged();
    drawn.add(ben.draw(2));
    ben.link.down = false;
    ben.session.wake();
    await waitUntil(() => ben.session.state == SessionState.live && host.participants.length == 3, 'Ben is back');
    expect(host.pending, isEmpty, reason: 'he proved himself with his token: nobody was asked');
    await converged(drawn, 'after Ben came back');
  });

  test('guests tell what texts they have seen, and the host collects what was deleted from them', () async {
    await host.end();
    host.dispose();
    const timings = CollabTimings(collectTextsAfter: 12, collectEvery: Duration(milliseconds: 40));
    startHost(timings: timings);
    final ben = await join('Ben', timings: timings);
    final cy = await join('Cy', timings: timings);
    await settled();
    final r = Random(5);
    for (var round = 0; round < 30; round++) {
      for (final (who, h, s) in [('Ben', ben.holder, ben.session), ('Cy', cy.holder, cy.session), ('host', hostHolder, host)]) {
        final box = h.note.textBoxes[0]!.single;
        final t = box.text;
        if (t.length > 30 && r.nextBool()) {
          // deletes a stretch of text
          final at = r.nextInt(t.length - 10);
          box.text = t.replaceRange(at, at + 8, '');
        } else {
          final spots = [0, for (var i = 0; i < t.length; i++) if (t[i] == ' ') i + 1];
          final at = spots[r.nextInt(spots.length)];
          box.text = '${t.substring(0, at)}[$who$round] ${t.substring(at)}';
        }
        s.localChanged();
      }
      await Future<void>.delayed(Duration(milliseconds: round % 8 == 7 ? 300 : 15 + r.nextInt(30)));
    }
    final all = [host, ben.session, cy.session];
    await converged(everything(), 'after writing');
    for (final s in all) {
      s.replica.collectAfter = 1;
    }
    await waitUntil(() => host.replica.textCollections > 0 && all.every((s) => s.replica.deletedInTexts == 0),
        () => 'deleted characters were collected: ${[for (final s in all) s.replica.deletedInTexts]}, ${host.replica.textCollections} collections');
    await converged(everything(), 'after the collection');
  });

  test('many guests at once, links dropping: everybody ends with everything, and the note written to a file reads back the same on every replica', () async {
    final random = Random(2026);
    for (var i = 0; i < 5; i++) {
      await join('Guest$i');
    }
    await settled();
    final drawn = {...hostHolder.strokeIds};
    for (var round = 0; round < 12; round++) {
      for (final g in guests) {
        final x = random.nextInt(100);
        if (x < 60) {
          drawn.add(g.draw(random.nextInt(3), y: 5.0 * round));
        } else if (x < 75 && !g.link.down) {
          g.link.down = true;
          await g.link.cut();
        } else if (g.link.down) {
          g.link.down = false;
          g.session.wake();
        }
      }
      drawn.add(hostHolder.draw('host', round % 3, y: 3.0 * round));
      host.localChanged();
      await Future<void>.delayed(Duration(milliseconds: 10 + random.nextInt(40)));
    }
    for (final g in guests) {
      g.link.down = false;
      g.session.wake();
    }
    await settled();
    await converged(drawn, 'after the crowd drew');
    // the host's note is written with the note file and read back; every replica holds the same
    // (the strokes of a page are in the order they arrived, which is not the same on every device: they are put in order of their ids first)
    Uint8List file(NoteData n) {
      final sorted = NoteData(id: n.id, title: n.title, documentText: n.documentText)
        ..strokes = {for (final e in n.strokes.entries) e.key: [...e.value]..sort((a, b) => a.id.compareTo(b.id))}
        ..textBoxes = n.textBoxes;
      return encodeNoteFile(NoteFileParts(sorted, createdAt: DateTime.utc(2026, 1, 1), updatedAt: DateTime.utc(2026, 1, 2)));
    }

    final back = decodeNoteFile(file(hostHolder.note)).note;
    expect(back.strokes.values.expand((l) => l).map((s) => s.id).toSet(), drawn);
    expect(back.textBoxes[0]!.single.text, hostHolder.note.textBoxes[0]!.single.text);
    for (final g in guests) {
      expect(sameNoteContent(file(g.holder.note), file(hostHolder.note)), isTrue, reason: '${g.name} holds another note than the host');
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('the cipher of the session seals in the plain VM, and apart from the loop too', () async {
    final key = Uint8List.fromList(List.generate(32, (i) => i));
    for (final size in [10, 5000, 20000, 300 * 1024]) {
      final plain = Uint8List.fromList(List.generate(size, (i) => i * 7 % 251));
      final box = SecureBox(key);
      final sealed = await box.seal(plain, aad: [1, 2]);
      expect(sealed.length, plain.length + 24 + 16);
      expect(await box.open(sealed, aad: [1, 2]), plain);
      expect(await openApart(key, await sealApart(key, plain)), plain);
      await expectLater(box.open(sealed), throwsA(anything), reason: 'another associated data does not open');
    }
  });
}
