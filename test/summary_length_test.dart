import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/note_ai.dart';

void main() {
  test('the slider runs from a few sentences to 40 % of what is read', () {
    expect(NoteAi.summaryWordsAt(0, 5000), 60);
    expect(NoteAi.summaryWordsAt(1, 5000), 2000);
    final mid = NoteAi.summaryWordsAt(0.5, 5000);
    expect(mid, greaterThan(60));
    expect(mid, lessThan(2000));
    expect(NoteAi.summaryWordsAt(1, 100), 120); // a tiny note still has room to move
  });

  test('the phrase names the length', () {
    expect(NoteAi.summaryLengthPhrase(60), contains('a few sentences'));
    expect(NoteAi.summaryLengthPhrase(900), 'about 900 words');
  });
}
