import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/transport.dart';

import 'flaky_network.dart';

/// The misbehaving network of the crowd tests must be able to cut every link of a guest, or a "silent" link that is cut again later can
/// keep swallowing what the guest sends (and the test blames the session for a stroke that no link could carry).
void main() {
  late LoopbackHub hub;
  late Link link;

  setUp(() {
    hub = LoopbackHub();
    hub.host.incoming.listen((c) => c.messages.listen((_) {})); // (a host is present, and listens to what comes in)
    link = Link(hub, Random(1));
  });

  Future<bool> closedSoon(PeerChannel c) => c.closed.then((_) => true).timeout(const Duration(seconds: 1), onTimeout: () => false);

  test('a link that is being made while the network is cut is cut as well', () async {
    final making = link.connect();
    await link.cut();
    final c = await making;
    c.messages.listen((_) {});
    expect(await closedSoon(c), isTrue);
  });

  test('a link that is made while the cut is still closing the others stays one that can be cut', () async {
    final first = await link.connect();
    first.messages.listen((_) {});
    final cutting = link.cut(); // (waits for the first link to close)
    final second = await link.connect();
    second.messages.listen((_) {});
    await cutting;
    expect(await closedSoon(first), isTrue);
    // the second one was made after the cut began: it is not cut by it, but it is known, and the next cut gets it
    await link.cut();
    expect(await closedSoon(second), isTrue);
  });
}
