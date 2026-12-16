import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/editor/rich_text_controller.dart';
import 'package:notes/spelling/hunspell.dart';
import 'package:notes/spelling/spell_service.dart';

import 'spelling/hunspell_test.dart' show english, englishWords;

void main() {
  late SpellService service;

  setUp(() async {
    final prefs = <String, String>{};
    service = SpellService((k) async => prefs[k], (k, v) async => prefs[k] = v, languages: const []);
    service.checker.dictionaries = [await HunspellDictionary.parse(utf8.encode(english), utf8.encode(englishWords))];
  });

  List<String> markedWords(RichInlineTextController controller) => [
        for (final r in controller.misspelled) controller.text.substring(r.start, r.end),
      ];

  test('shifts misspelled ranges accurately on insertions, deletions, and touched words', () {
    final c = RichInlineTextController();
    addTearDown(c.dispose);
    c.useSpelling(service);

    c.text = 'the teh cat xyzzy dog';
    c.recheckSpelling();
    expect(markedWords(c), ['teh', 'xyzzy']);

    // Insert before the first misspelled word: both misspelled ranges shift right by 4.
    c.value = const TextEditingValue(text: 'the very teh cat xyzzy dog', selection: TextSelection.collapsed(offset: 9));
    expect(markedWords(c), ['teh', 'xyzzy']);

    // Delete after the first misspelled word and before the second: first stays, second shifts left by 4.
    c.value = const TextEditingValue(text: 'the very teh xyzzy dog', selection: TextSelection.collapsed(offset: 13));
    expect(markedWords(c), ['teh', 'xyzzy']);

    // Edit touching the first misspelled word ('teh' -> 'txeh'): first range drops, second shifts accurately.
    c.value = const TextEditingValue(text: 'the very txeh xyzzy dog', selection: TextSelection.collapsed(offset: 11));
    expect(markedWords(c), ['xyzzy']);

    // Insert after the remaining misspelled word: its range stays untouched.
    c.value = const TextEditingValue(text: 'the very txeh xyzzy dogs', selection: TextSelection.collapsed(offset: 24));
    expect(markedWords(c), ['xyzzy']);
  });

  test('fallback diff path works when multiple edits occur without lastEdit matching _checkedText', () {
    final c = RichInlineTextController();
    addTearDown(c.dispose);
    c.useSpelling(service);

    c.text = 'the teh cat xyzzy dog';
    c.recheckSpelling();
    expect(markedWords(c), ['teh', 'xyzzy']);

    // First edit clears 'teh' via touched-range drop and updates _checkedText.
    // Simulate a case where lastEdit.of != _checkedText by wrapping text in Markdown marks
    // (which triggers recursive _textChanged so lastEdit.of is an intermediate string).
    c.value = const TextEditingValue(text: '**the** teh cat xyzzy dog', selection: TextSelection.collapsed(offset: 7));
    expect(markedWords(c), ['teh', 'xyzzy']);
  });

  test('shifts misspelled ranges quickly on a large document', () {
    final c = RichInlineTextController();
    addTearDown(c.dispose);
    c.useSpelling(service);

    final prefix = List.filled(20000, 'the cat ').join(); // 160,000 chars
    final base = '$prefix teh $prefix xyzzy';
    c.text = base;
    c.recheckSpelling();
    expect(markedWords(c), ['teh', 'xyzzy']);

    final insertAt = prefix.length + 5; // between 'teh' and 'xyzzy'
    final edits = <TextEditingValue>[];
    var current = base;
    for (var i = 0; i < 100; i++) {
      current = '${current.substring(0, insertAt)}a${current.substring(insertAt)}';
      edits.add(TextEditingValue(text: current, selection: TextSelection.collapsed(offset: insertAt + 1)));
    }

    final watch = Stopwatch()..start();
    for (final v in edits) {
      c.value = v;
    }
    watch.stop();

    expect(markedWords(c), ['teh', 'xyzzy']);
    expect(watch.elapsedMilliseconds, lessThan(2000));
  });
}
