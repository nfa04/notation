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

  test('incremental paragraph recheck on >5,000-char text updates only edited paragraph', () async {
    final c = RichInlineTextController();
    addTearDown(c.dispose);
    c.useSpelling(service);

    const head = 'the teh cat';
    final filler = List.filled(120, 'the cat dog try bake').join('\n'); // > 2,400 chars
    const middle = 'the xyzzy dog';
    const tail = 'the qwerty cat';
    final initial = '$head\n$filler\n$middle\n$filler\n$tail';
    expect(initial.length, greaterThan(5000));

    c.text = initial;
    c.recheckSpelling();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(markedWords(c), ['teh', 'xyzzy', 'qwerty']);
    final headRangeBefore = c.misspelled.first;
    final tailRangeBefore = c.misspelled.last;

    // Edit only the middle paragraph ('xyzzy' -> 'foobar' and 'cat' added) and recheck incrementally.
    final midStart = initial.indexOf(middle);
    final midEnd = midStart + middle.length;
    const replacement = 'the foobar cat dog';
    final edited = initial.replaceRange(midStart, midEnd, replacement);
    const delta = replacement.length - middle.length;

    c.value = TextEditingValue(
      text: edited,
      selection: TextSelection.collapsed(offset: midStart + replacement.length),
    );
    // Incremental recheck updates synchronously on the edited paragraph.
    c.recheckSpelling();

    expect(markedWords(c), ['teh', 'foobar', 'qwerty']);
    expect(c.misspelled.first, headRangeBefore);
    expect(
      c.misspelled.last,
      TextRange(start: tailRangeBefore.start + delta, end: tailRangeBefore.end + delta),
    );
  });

  test('consecutive edits in a paragraph merge dirty bounds before incremental recheck', () async {
    final c = RichInlineTextController();
    addTearDown(c.dispose);
    c.useSpelling(service);

    final filler = List.filled(220, 'the cat dog try bake').join('\n');
    const para = 'the cat dog';
    final initial = 'the teh\n$filler\n$para\n$filler\nthe qwerty';
    expect(initial.length, greaterThan(5000));

    c.text = initial;
    c.recheckSpelling();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(markedWords(c), ['teh', 'qwerty']);

    // First edit at the end of `para`: insert ' xyzzy'.
    final paraStart = initial.indexOf(para);
    var current = initial.replaceRange(paraStart + para.length, paraStart + para.length, ' xyzzy');
    c.value = TextEditingValue(
      text: current,
      selection: TextSelection.collapsed(offset: paraStart + para.length + 6),
    );

    // Second edit earlier in the same paragraph: replace 'cat' with 'blarg'.
    final catAt = current.indexOf('cat', paraStart);
    current = current.replaceRange(catAt, catAt + 3, 'blarg');
    c.value = TextEditingValue(
      text: current,
      selection: const TextSelection.collapsed(offset: 0),
    );

    c.recheckSpelling();
    expect(markedWords(c), ['teh', 'blarg', 'xyzzy', 'qwerty']);
  });

  test('chunked async full recheck on >8,000-char text completes across chunks', () async {
    final c = RichInlineTextController();
    addTearDown(c.dispose);
    c.useSpelling(service);

    final block = List.filled(200, 'the cat dog try bake').join('\n'); // > 4,000 chars per block
    final text = 'the teh\n$block\nthe xyzzy\n$block\nthe qwerty';
    expect(text.length, greaterThan(8000));

    c.text = text;
    c.recheckSpelling();
    // Chunked check yields between chunks, so it has not finished synchronously.
    expect(c.misspelled, isEmpty);

    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(markedWords(c), ['teh', 'xyzzy', 'qwerty']);
  });

  test('chunked async full recheck aborts cleanly on edit or dispose', () async {
    final c = RichInlineTextController();
    c.useSpelling(service);

    final block = List.filled(200, 'the cat dog try bake').join('\n');
    final text = 'the teh\n$block\nthe xyzzy\n$block\nthe qwerty';
    expect(text.length, greaterThan(8000));

    // Abort on edit mid-check.
    c.text = text;
    c.recheckSpelling();
    c.value = const TextEditingValue(text: 'the cat', selection: TextSelection.collapsed(offset: 7));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    // Stale async result from the 8k snapshot must not overwrite the shorter text's state.
    expect(c.misspelled, isEmpty);

    // Abort on dispose mid-check (must not throw when async continuation wakes up).
    c.text = text;
    c.recheckSpelling();
    c.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 20));
  });
}
