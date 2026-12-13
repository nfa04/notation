import 'package:flutter_test/flutter_test.dart';
import 'package:notes/graph/echo_prefs.dart';

void main() {
  test('nothing saved or unreadable gives the standard', () {
    expect(EchoPrefs.parse(null), EchoPrefs.standard);
    expect(EchoPrefs.parse('not json'), EchoPrefs.standard);
  });

  test('round trip and out-of-range values are brought into range', () {
    final p = EchoPrefs.standard.copyWith(similarFrom: 0.7, max: 5, delayMs: 3000, words: false);
    expect(EchoPrefs.parse(p.encode()), p);
    final wild = EchoPrefs.parse('{"similarFrom":5,"max":99,"delayMs":1}');
    expect(wild.similarFrom, EchoPrefs.maxSimilar);
    expect(wild.max, 5);
    expect(wild.delayMs, 500);
  });
}
