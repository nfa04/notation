import 'package:flutter_test/flutter_test.dart';
import 'package:notes/screens/speaker_notes.dart';

void main() {
  const pptx = '## Slide 1: Intro\n\nSay hello.\nThen the plan.\n\n## Slide 3\n\n> What the speaker says.\n> Second line.\n';

  test('the notes are the lines under a slide heading, by slide number', () {
    expect(parseSpeakerNotes(pptx), {1: 'Say hello.\nThen the plan.', 3: 'What the speaker says.\nSecond line.'});
  });

  test('German headings, other text and page breaks are handled', () {
    final doc = '# Summary\n\nText.\n\n## Folie 2\n\nSag etwas.\n\\pagebreak\n\nNot a note.\n\n## Chapter 5\n\nNot a slide.';
    expect(parseSpeakerNotes(doc), {2: 'Sag etwas.'});
    expect(parseSpeakerNotes(''), isEmpty);
  });

  test('notes are set in the section of the slide, added in order, and taken away when empty; the rest stays', () {
    const heading = '## Slide 2';
    var doc = withSpeakerNotes(pptx, 2, 'New one.', heading: heading);
    expect(parseSpeakerNotes(doc), {1: 'Say hello.\nThen the plan.', 2: 'New one.', 3: 'What the speaker says.\nSecond line.'});
    expect(doc.indexOf('## Slide 2'), lessThan(doc.indexOf('## Slide 3')));
    doc = withSpeakerNotes(doc, 1, 'Changed.', heading: '## Slide 1');
    expect(parseSpeakerNotes(doc)[1], 'Changed.');
    expect(doc, contains('## Slide 1: Intro'), reason: 'the heading with the title stays');
    doc = withSpeakerNotes(doc, 2, '', heading: heading);
    expect(parseSpeakerNotes(doc).keys, [1, 3]);
    expect(withSpeakerNotes(doc, 9, '', heading: '## Slide 9'), doc);
    expect(withSpeakerNotes('', 4, 'Hi', heading: '## Slide 4'), '## Slide 4\n\nHi\n');
    expect(withSpeakerNotes('Some text.', 1, 'Hi', heading: '## Slide 1'), 'Some text.\n\n## Slide 1\n\nHi\n');
  });

  test('a typed line that looks like a heading does not cut the notes in two', () {
    final doc = withSpeakerNotes('', 1, 'First\n## Slide 7\nlast', heading: '## Slide 1');
    expect(parseSpeakerNotes(doc), {1: 'First\n## Slide 7\nlast'});
  });
}
