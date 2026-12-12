import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/note_ai.dart';

void main() {
  test('the slider runs from 100 to 2500 words', () {
    expect(NoteAi.summaryWordsAt(0), 100);
    expect(NoteAi.summaryWordsAt(1), 2500);
    final mid = NoteAi.summaryWordsAt(0.5);
    expect(mid, greaterThan(100));
    expect(mid, lessThan(2500));
  });

  test('the phrase names the length', () {
    expect(NoteAi.summaryLengthPhrase(900), 'about 900 words');
  });
}
