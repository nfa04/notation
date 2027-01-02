import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/origin.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/editor/origin_spans.dart';
import 'package:notes/editor/rich_text_controller.dart';
import 'package:notes/export/note_markdown.dart';
import 'package:notation_content/models/rich_text.dart';

/// The span on text the assistant made: how it follows editing, what counts as changed, and what an export says of it.
const made = 'Greece had many small city-states.';

RichInlineTextController text(String value, [int start = 0, int? end]) => RichInlineTextController()
  ..text = value
  ..attributes.add(TextSpanAttribute(start: start, end: end ?? value.length, type: AttributeType.origin, value: 'r1'));

String marked(RichInlineTextController c) => [for (final r in originRuns(c.text, c.attributes)) c.text.substring(r.start, r.end)].join('|');

void type(RichInlineTextController c, int at, String s, [int removed = 0]) => c.text = c.text.replaceRange(at, at + removed, s);

void main() {
  group('editing', () {
    test('typing before or after is the person\'s; typing inside stays in the span', () {
      final c = text(made);
      type(c, 0, 'Note: ');
      type(c, c.text.length, ' My own words.');
      expect(marked(c), made);
      type(c, c.text.indexOf('many'), 'very ');
      expect(marked(c), 'Greece had very many small city-states.');
    });

    test('a span split into blocks and joined again is one stretch', () {
      final c = text(made);
      type(c, c.text.indexOf('many'), '\n\n');
      expect(originRuns(c.text, c.attributes), hasLength(1));
      type(c, c.text.indexOf('\n\n'), '', 2);
      expect(marked(c), made);
    });

    test('a span that is replaced as a whole is gone', () {
      final c = text('Before. $made', 8);
      type(c, 8, 'Something else entirely.', made.length);
      expect(c.attributes.where((a) => a.type == AttributeType.origin), isEmpty);
    });

    test('a letter corrected in a single word keeps the mark', () {
      final c = text('Athens');
      type(c, 4, 'm', 1);
      expect(marked(c), 'Athems');
    });

    test('clearing the formatting keeps where the text came from', () {
      final c = text(made);
      c.selection = TextSelection(baseOffset: 0, extentOffset: made.length);
      c.clearAttributes();
      expect(marked(c), made);
    });

    test('cut and pasted elsewhere, and copied, it is still marked', () {
      final c = text('$made\n\nMine.', 0, made.length);
      c.originMemory = OriginMemory(() => [(text: c.text, attributes: c.attributes)]);
      type(c, 0, '', made.length);
      type(c, c.text.length, '\n\n$made');
      expect(marked(c), made);
      type(c, c.text.length, '\n\n$made'); // (and a copy of it)
      expect(marked(c), '$made\n\n$made');
    });

    test('a small fix of the agent is not marked, a sentence is', () {
      expect(addedRanges('The cat sat on the mat.', 'The cat sat on the hat.'), isEmpty);
      final added = addedRanges('Greece.', 'Greece. It had many small city-states.');
      expect(added, hasLength(1));
    });
  });

  group('citations and how much was changed', () {
    test('a number in brackets in code or a formula is no citation', () {
      const code = '```python\nx = a[1]\n```';
      expect(linkCitations('Said [1].\n\n$code\n\nAnd [1].', 1, 'r1'), 'Said [¹](ai:r1/1).\n\n$code\n\nAnd [¹](ai:r1/1).');
      expect(linkCitations('Take `a[1]` [1].', 1, 'r1'), 'Take `a[1]` [¹](ai:r1/1).');
      expect(linkCitations(r'With $x[1]$ and $$y[1]$$ [1].', 1, 'r1'), r'With $x[1]$ and $$y[1]$$ [¹](ai:r1/1).');
      expect(linkCitations(r'It costs $5 [1], not $6 [1].', 1, 'r1'), r'It costs $5 [¹](ai:r1/1), not $6 [¹](ai:r1/1).');
      expect(linkCitations('Said [1].\n```\na[1]', 1, 'r1'), 'Said [¹](ai:r1/1).\n```\na[1]', reason: 'a block that is still open');
    });

    test('a citation is a link while it is in the note and a number for a model', () {
      final linked = linkCitations('Athens was one [1].', 1, 'r1');
      expect(linked, 'Athens was one [¹](ai:r1/1).');
      expect(plainCitations(linked), 'Athens was one [1].');
      expect(originLink('ai:r1/1'), (id: 'r1', n: 1));
      expect(originLink('https://example.org'), isNull);
    });

    test('more than half changed is told apart from a fix', () {
      final record = OriginRecord(id: 'r1', at: DateTime(2026), words: originWords(made), textHash: originTextHash(made));
      expect(originEdited(record, made, made), 0);
      expect(originEdited(record, 'Greece had many little city-states.', 'Greece had many little city-states.'), lessThan(0.5));
      expect(originEdited(record, 'Rome was one large empire with roads.', 'Rome was one large empire with roads.'), greaterThan(0.5));
    });

    test('a record keeps what it was given, and one with no words for a source keeps none', () {
      final record = OriginRecord(id: 'r1', at: DateTime(2026), sources: const [OriginSource(1, null), OriginSource(2, '', page: 3, quote: 'city', digest: 't:ab')]);
      final back = OriginRecord.fromRow(NoteAiRow(noteId: 'n', kind: NoteAiRow.originKind, key: 'r1', content: record.content, createdAt: record.at))!;
      expect((back.sources.first.note, back.sources.first.quote), (null, ''));
      expect((back.sources.last.page, back.sources.last.quote, back.sources.last.digest), (3, 'city', 't:ab'));
    });
  });

  group('exports', () {
    test('without the option nothing is said, and citations are plain numbers', () {
      final value = 'Athens was one [¹](ai:r1/1).';
      final out = originForExport(value, [TextSpanAttribute(start: 0, end: value.length, type: AttributeType.origin, value: 'r1')]);
      expect(out.text, 'Athens was one ^1^.');
      expect(out.attributes.where((a) => a.type == AttributeType.origin), isEmpty);
    });

    test('with it, a footnote says what the assistant made', () {
      final out = originForExport(made, text(made).attributes.toList(), footnotes: {'r1': 'Made with the assistant from History'});
      expect(out.text, '$made[^ai1]\n\n[^ai1]: Made with the assistant from History\n');
      expect(out.next, 2);
    });

    test('the Markdown of a note, with and without', () async {
      final note = NoteData(id: 'n')
        ..documentText = made
        ..documentSpans = text(made).attributes.toList();
      expect((await noteToMarkdown(note)).markdown, isNot(contains('[^ai')));
      expect((await noteToMarkdown(note, footnotes: {'r1': 'Made with the assistant'})).markdown, contains('[^ai1]: Made with the assistant'));
    });
  });
}
