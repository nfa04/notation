import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/screens/ink_reader_controller.dart';

void main() {
  test('what is shown of the readings is plain state, changed tells the tiles and the buttons', () {
    final c = InkReaderController();
    var told = 0;
    c.addListener(() => told++);
    expect(c.marks, isEmpty);
    expect(c.spelling, isEmpty);
    expect(c.chipHidden, isFalse);
    expect(c.refreshDue, isFalse);
    c.chipHidden = true;
    c.refreshDue = true;
    c.seen = 42;
    expect(told, 0, reason: 'a flag is not a change of what is shown');
    c.changed();
    c.changed();
    expect(told, 2);
    expect(c.version, 2);
    c.dispose();
  });

  test('the timers are cancelled when it goes', () {
    final c = InkReaderController();
    var fired = 0;
    c.spellTimer = Timer(const Duration(milliseconds: 30), () => fired++);
    c.marksTimer = Timer(const Duration(milliseconds: 30), () => fired++);
    c.dispose();
    return Future<void>.delayed(const Duration(milliseconds: 80), () => expect(fired, 0));
  });
}
