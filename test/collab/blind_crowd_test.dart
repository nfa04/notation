import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/invite.dart';
import 'package:notation_content/collab/session.dart';

import '../support/temp_dir.dart';
import 'fake_blind_server.dart';
import 'flaky_network.dart';

/// Port of `test/collab/crowd_test.dart` to blind mode: 4 to 10 peers in a server-relayed blind
/// session with links that drop, die silently, come back, and snapshots that prune the op log.

class BlindMember {
  final String name;
  final BlindClientLink link;
  final Screen screen;
  late final CollabSession session;
  final List<String> drawn = [];
  BlindMember(this.name, this.link, this.screen);

  String draw(int page, {double y = 10}) {
    final id = screen.draw(name, page, y: y);
    drawn.add(id);
    session.localChanged();
    return id;
  }
}

void main() {
  late Directory dir;
  late Random random;
  late FakeBlindServer server;
  late SessionInvite invite;
  late List<BlindMember> members;
  final everything = <String>{};

  setUp(() {
    dir = Directory.systemTemp.createTempSync('blind_crowd_');
    random = Random(2026);
    server = FakeBlindServer(maxPeers: 12, snapshotIntervalOps: 20);
    invite = SessionInvite.create('ws://localhost:1', random: Random(9));
    members = [];
    everything.clear();
  });

  tearDown(() async {
    for (final m in members) {
      m.link
        ..down = true
        ..silent = false;
      await m.session.end();
      m.session.dispose();
    }
    deleteTreeSync(dir);
  });

  Future<void> settledMembers() => waitUntil(
        () =>
            members.every((m) => m.session.state == SessionState.live) &&
            members.every((m) => m.session.participants.length == members.length),
        () =>
            'everybody is live (${members.where((m) => m.session.state != SessionState.live).map((m) => '${m.name}:${m.session.state.name}').join(', ')})',
      );

  Future<void> joinAll(int count, {bool allAtOnce = false, Screen? initial}) async {
    final fresh = <BlindMember>[];
    final welcomes = <Future<Welcome>>[];

    Future<void> ask(int i) async {
      final idx = members.length + fresh.length;
      final name = i % 3 == 0 ? 'Sam' : 'Guest$i';
      final screen = (idx == 0 && initial != null) ? initial : Screen(dir);
      final m = BlindMember('Guest$i', BlindClientLink(server, random), screen);
      final welcomed = Completer<Welcome>();
      fresh.add(m);
      m.session = await CollabSession.joinBlind(
        invite,
        m.link,
        name: name,
        userId: uidOf(idx),
        into: (idx == 0 && initial != null) ? initial.note : null,
        onWelcome: welcomed.complete,
        imageSaver: m.screen.binding.saveImage,
        timings: const CollabTimings(snapshotEveryOps: 20),
      );
      welcomes.add(welcomed.future.then((w) {
        if (!(idx == 0 && initial != null)) {
          m.screen.note
            ..title = w.note.title
            ..strokes = w.note.strokes
            ..textBoxes = w.note.textBoxes
            ..images = w.note.images
            ..highlights = w.note.highlights
            ..documentText = w.note.documentText;
        }
        m.session.attach(m.screen.binding);
        return w;
      }));
    }

    if (allAtOnce) {
      await Future.wait([for (var i = 0; i < count; i++) ask(i)]);
    } else {
      for (var i = 0; i < count; i++) {
        await ask(i);
        await welcomes.last.timeout(const Duration(seconds: 5));
      }
    }
    await Future.wait(welcomes).timeout(const Duration(seconds: 10));
    members.addAll(fresh);
    await settledMembers();
  }

  Future<void> expectConverged([String why = '']) async {
    String lack() => [
          for (final m in members)
            if (!m.screen.strokeIds.containsAll(everything))
              '${m.name} lacks ${everything.difference(m.screen.strokeIds).length}',
        ].join(', ');

    await waitUntil(() => lack().isEmpty, () => 'everybody has all ${everything.length} strokes $why: ${lack()}');
    for (final m in members) {
      expect(m.screen.strokeIds, everything, reason: '${m.name} has nothing extra $why');
    }
  }

  Future<void> expectSameCrowd() async {
    final expected = {for (final m in members) m.session.site};
    bool same(CollabSession s) =>
        s.participants.length == expected.length &&
        s.participants.map((p) => p.site).toSet().containsAll(expected) &&
        s.participants.every((p) => p.name != p.site);
    await waitUntil(
      () => members.every((m) => same(m.session)),
      () => 'everybody agrees on the ${expected.length} participants and their names',
    );
  }

  Future<void> expectSamePages(Map<String, int> pages) async {
    final names = {for (final m in members) m.session.site: m.name};
    List<String> wrong() => [
          for (final m in members)
            for (final e in pages.entries)
              if (m.session.viewing[e.key] != e.value)
                '${m.name} sees ${names[e.key]} on ${m.session.viewing[e.key]}, not ${e.value}',
          for (final m in members)
            for (final k in m.session.viewing.keys)
              if (!pages.containsKey(k)) '${m.name} sees ${names[k] ?? k} on an unannounced page',
        ];
    await waitUntil(() => wrong().isEmpty, () => 'everybody knows who is on which page: ${wrong().join('; ')}');
  }

  Future<void> everyoneBack({bool wake = true}) async {
    for (final m in members) {
      m.link
        ..down = false
        ..silent = false;
    }
    if (wake) {
      for (final m in members) {
        m.session.wake();
      }
    }
    await settledMembers();
  }

  for (final count in [4, 7, 10]) {
    test('$count people, one after the other: everything drawn concurrently reaches everybody', () async {
      await joinAll(count);
      await expectSameCrowd();
      for (var round = 0; round < 3; round++) {
        for (final m in members) {
          everything.add(m.draw(0, y: 30.0 + round * 5));
          everything.add(m.draw(members.indexOf(m) + 1, y: 60));
        }
        await Future<void>.delayed(Duration(milliseconds: random.nextInt(60)));
      }
      await expectConverged();
      await expectSameCrowd();
    });
  }

  test('10 people asking at the same moment all converge and see the same crowd', () async {
    await joinAll(10, allAtOnce: true);
    await expectSameCrowd();
    for (final m in members) {
      everything.add(m.draw(0));
    }
    await expectConverged('after everybody drew');
  });

  test('who is on which page is known to all 8, also after some of them were away and came back', () async {
    await joinAll(8);
    final pages = <String, int>{};
    for (var i = 0; i < members.length; i++) {
      members[i].session.announcePage(i + 1);
      pages[members[i].session.site] = i + 1;
    }
    await expectSamePages(pages);

    for (final m in members.take(4)) {
      m.link.down = true;
      await m.link.cut();
    }
    await waitUntil(() => members.last.session.participants.length == 4, 'stayers see four go');
    members[0].session.announcePage(9);
    pages[members[0].session.site] = 9;
    await everyoneBack();
    await expectSamePages(pages);
    await expectSameCrowd();
  });

  test('half of the 8 lose the link at once, the others keep drawing; when the half is back everybody has everything', () async {
    await joinAll(8);
    final away = members.take(4).toList();
    for (final m in away) {
      m.link.down = true;
      await m.link.cut();
    }
    await waitUntil(() => members.last.session.participants.length == 4, 'stayers see four go');

    for (var round = 0; round < 3; round++) {
      for (final m in members) {
        everything.add(m.draw(round));
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    final stayers = members.skip(4).toList();
    await waitUntil(
      () => stayers.every((m) => m.screen.strokeIds.containsAll({for (final s in stayers) ...s.drawn})),
      'the ones that stayed see each other',
    );

    await everyoneBack();
    await expectConverged('after the four came back');
    await expectSameCrowd();
  });

  test('a link that dies without a sound loses nothing for 3 of 6 people', () async {
    await joinAll(6);
    for (final m in members.take(3)) {
      m.link.silent = true;
    }
    for (final m in members) {
      everything.add(m.draw(0, y: 20));
      everything.add(m.draw(1, y: 40));
    }
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(members.first.screen.strokeIds.length, lessThan(everything.length));

    for (final m in members.take(3)) {
      m.link.silent = false;
      await m.link.cut();
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
    for (final m in members) {
      m.session.wake();
    }
    await settledMembers();
    await expectConverged('after the silent ones were cut');
    await expectSameCrowd();
  });

  test('a network that is gone for a while and comes back: every peer reconnects by itself', () async {
    await joinAll(8);
    for (final m in members) {
      m.link.down = true;
      await m.link.cut();
    }
    await waitUntil(() => members.every((m) => m.session.state == SessionState.reconnecting), 'all try to get back');
    for (final m in members) {
      everything.add(m.draw(0, y: 70));
    }
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    for (final m in members) {
      expect(m.session.state, SessionState.reconnecting);
      m.link.down = false;
    }
    await waitUntil(
      () => members.every((m) => m.session.state == SessionState.live),
      'every peer got back by itself',
      timeout: const Duration(seconds: 30),
    );
    await settledMembers();
    await expectConverged('after the network came back');
    await expectSameCrowd();
  });

  test('server cuts every socket at once: 10 peers reconnect and converge with nobody listed twice', () async {
    await joinAll(10);
    for (var i = 0; i < 3; i++) {
      everything.add(members[i].draw(0));
    }
    await server.cutAll();
    for (final m in members.skip(5)) {
      everything.add(m.draw(1));
    }
    for (final m in members) {
      m.session.wake();
    }
    await settledMembers();
    await expectConverged('after server cut every link');
    await expectSameCrowd();
    for (final m in members) {
      everything.add(m.draw(3));
    }
    await expectConverged('and still live after it');
  });

  test('late joiner catches up from snapshot plus tail ops while away peers also converge', () async {
    await joinAll(4);
    // Draw enough rounds to trigger snapshot upload & op-log pruning (snapshotIntervalOps: 20).
    for (var r = 0; r < 6; r++) {
      for (final m in members) {
        everything.add(m.draw(r % 2, y: 10.0 * r));
      }
      await Future<void>.delayed(const Duration(milliseconds: 140));
    }
    await expectConverged('before snapshot');
    await waitUntil(() => server.snapshotSeq > 0, 'leader uploaded a snapshot and pruned log');

    for (final m in members.take(2)) {
      m.link.down = true;
      await m.link.cut();
    }
    await waitUntil(() => members.last.session.participants.length == 2, 'two went away');

    final late = BlindMember('Late', BlindClientLink(server, random), Screen(dir));
    final welcomed = Completer<Welcome>();
    late.session = await CollabSession.joinBlind(
      invite,
      late.link,
      name: 'Late',
      userId: uidOf(99),
      onWelcome: welcomed.complete,
      imageSaver: late.screen.binding.saveImage,
      timings: const CollabTimings(snapshotEveryOps: 20),
    );
    final w = await welcomed.future.timeout(const Duration(seconds: 5));
    late.screen.note
      ..strokes = w.note.strokes
      ..title = w.note.title;
    late.session.attach(late.screen.binding);
    members.add(late);

    everything.add(late.draw(0));
    for (final x in members.take(2)) {
      everything.add(x.draw(1));
    }
    await everyoneBack();
    await expectConverged('after late joiner and away peers converged');
    await expectSameCrowd();
  });

  for (final seed in [1, 2, 3]) {
    test('9 people for 40 rounds of drawing, drops, silent deaths, and server cuts (seed $seed)', () async {
      final r = Random(seed);
      await joinAll(9);
      final pages = <String, int>{};
      for (var round = 0; round < 40; round++) {
        for (final m in members) {
          final x = r.nextInt(100);
          if (x < 55) {
            everything.add(m.draw(r.nextInt(4), y: r.nextDouble() * 100));
          } else if (x < 62 && !m.link.down) {
            m.link.down = true;
            await m.link.cut();
          } else if (x < 67 && !m.link.down && !m.link.silent) {
            m.link.silent = true;
          } else if (x < 85 && (m.link.down || m.link.silent)) {
            m.link.down = false;
            if (m.link.silent) {
              m.link.silent = false;
              await m.link.cut();
            }
            m.session.wake();
          } else if (x < 92) {
            final p = r.nextInt(6);
            m.session.announcePage(p);
            pages[m.session.site] = p;
          }
        }
        if (r.nextInt(100) < 6) await server.cutAll();
        await Future<void>.delayed(Duration(milliseconds: 20 + r.nextInt(60)));
      }
      for (final m in members) {
        if (m.link.silent) {
          m.link.silent = false;
          await m.link.cut();
        }
      }
      await everyoneBack();
      await expectConverged('after 40 rounds (seed $seed): ${everything.length} strokes');
      await expectSameCrowd();
      await expectSamePages(pages);
    });
  }
}
