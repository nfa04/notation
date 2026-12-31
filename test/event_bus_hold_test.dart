import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/events/event_bus.dart';

void main() {
  test('what is announced before the listener is there reaches it, in order, and the announcer waits for that', () async {
    final bus = EventBus()..hold(), got = <String>[];
    var delivered = false;
    final first = bus.emit(const AppEvent('appStarted'))..then((_) => delivered = true);
    unawaited(bus.emit(const AppEvent('captureReceived')));
    await pumpEventQueue();
    expect(delivered, isFalse);
    bus.listen((e) => got.add(e.type));
    bus.release();
    await first;
    await bus.emit(const AppEvent('tick'));
    expect(got, ['appStarted', 'captureReceived', 'tick']);
  });
}
