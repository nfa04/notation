import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/editor/rich_text_controller.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/extensions/note_format.dart';
import 'package:notes/markdown/markdown_formatting.dart' show decideChanges;
import 'package:notation_content/models/rich_text.dart';

import 'support/fake_model.dart';

RichInlineTextController text(String t) => RichInlineTextController()..text = t;

NoteFormat fmt(Map<String, Object?> json) => NoteFormat.fromJson(json);

/// A note in which text can be moved too, as in the one that is open.
class _Editor extends _Note implements PlacingApi {
  _Editor(super.t);
  @override
  Future<bool> moveText(String t, {String? after, String? before, bool atStart = false, bool atEnd = false}) async => moveNoteText([body], t, after: after, before: before, atStart: atStart, atEnd: atEnd);
  @override
  Future<({bool changed, List<String> apart})> arrangeText(String text) async => arrangeNoteText([body], text);
  @override
  Future<String?> sectionOf(String heading) async => sectionOfNoteText([body], heading);
  @override
  Future<String> placeOfText(String t) async => placeOfNoteText([body], t);
}

/// A note in memory: the API an assistant works on in these tests.
class _Note extends ExtensionApi {
  final RichInlineTextController body;
  String title = 'Biology';
  final tasks = <String>[];
  _Note(String t) : body = text(t);

  @override
  Future<Map<String, Object?>> note() async => {'id': 'n', 'title': title, 'text': body.text};
  @override
  Future<void> insertText(String t) async => body.text = '${body.text}\n$t';
  @override
  Future<void> insertTextAt(String t, {String? after, String? before, bool atStart = false}) async => insertNoteText([body], t, after: after, before: before, atStart: atStart);
  @override
  Future<int> replaceText(String find, String replacement, {bool all = false}) async => replaceNoteText([body], find, replacement, all: all, keepNumbers: true);
  @override
  Future<String> formatText(Map<String, Object?> options) async => formatNoteText([body], NoteFormat.fromJson(options));
  @override
  Future<void> setTitle(String t) async => title = t;
  @override
  Future<void> addTask(String t, {String? due}) async => tasks.add('$t|$due');

  @override
  Future<int> resolveChanges({required bool accept}) async {
    final edits = decideChanges(body.text, accept: accept);
    body.replaceRanges(edits);
    return edits.length;
  }

  final pageNames = ['one', 'two', 'three'];
  final taskRows = <Map<String, Object?>>[
    {'id': 't1', 'title': 'Buy milk', 'due': '2026-12-24', 'done': false},
    {'id': 't2', 'title': 'Call Sam', 'due': null, 'done': true},
  ];
  @override
  Future<List<Map<String, Object?>>> pages() async => [
        for (var i = 0; i < pageNames.length; i++) {'page': i + 1, 'kind': 'notebook', 'strokes': i, 'textBoxes': 0, 'images': 0},
      ];
  @override
  Future<int> addPage({int? at}) async {
    pageNames.insert((at ?? pageNames.length + 1) - 1, 'new');
    return at ?? pageNames.length;
  }

  @override
  Future<void> deletePage(int page) async => pageNames.removeAt(page - 1);
  @override
  Future<void> movePage(int page, int to) async => pageNames.insert(to - 1, pageNames.removeAt(page - 1));
  @override
  Future<List<Map<String, Object?>>> listTasks({bool? done}) async => [for (final t in taskRows) if (done == null || t['done'] == done) t];
  @override
  Future<void> completeTask(String id, {bool done = true}) async => taskRows.firstWhere((t) => t['id'] == id)['done'] = done;
  @override
  Future<void> updateTask(String id, {String? title, String? due, bool setDue = false}) async {
    final t = taskRows.firstWhere((t) => t['id'] == id);
    if (title != null) t['title'] = title;
    if (setDue) t['due'] = due;
  }

  @override
  Future<void> removeTask(String id) async => taskRows.removeWhere((t) => t['id'] == id);
}

/// A note where writing fails after it has written.
class _HalfWay extends _Note {
  _HalfWay(super.t);
  @override
  Future<void> insertText(String t) async {
    await super.insertText(t);
    throw ExtensionError('It stopped half way.');
  }
}

void main() {
  group('formatting', () {
    test('a quoted phrase gets bold marks, and asking again changes nothing', () {
      final c = text('One\nSome important words here\nThree');
      expect(formatNoteText([c], fmt({'target': 'important words', 'bold': true})), startsWith('Done'));
      expect(c.text, 'One\nSome **important words** here\nThree');
      expect(formatNoteText([c], fmt({'target': 'important words', 'bold': true})), startsWith('Nothing changed'));
      expect(c.text, 'One\nSome **important words** here\nThree');
      formatNoteText([c], fmt({'target': 'important words', 'bold': false}));
      expect(c.text, 'One\nSome important words here\nThree');
    });

    test('a line becomes a heading, a list, a quote; a paragraph takes it away again', () {
      final c = text('Intro\n\nfirst\nsecond');
      formatNoteText([c], fmt({'target': 'Intro', 'block': 'heading2'}));
      formatNoteText([c], fmt({'target': 'second', 'block': 'bullet'}));
      formatNoteText([c], fmt({'target': 'first', 'block': 'bullet'}));
      expect(c.text, '## Intro\n\n- first\n- second');
      formatNoteText([c], fmt({'target': 'Intro', 'block': 'paragraph'}));
      expect(c.text, 'Intro\n\n- first\n- second');
    });

    test('everything: blank lines, tables and code are left alone, numbering restarts after a gap', () {
      final c = text('a\nb\n\n| x | y |\n|---|---|\n\n```\ncode\n```\nc');
      formatNoteText([c], fmt({'target': 'all', 'block': 'numbered', 'bold': true}));
      expect(c.text, '1. **a**\n2. **b**\n\n| x | y |\n|---|---|\n\n```\ncode\n```\n1. **c**');
    });

    test('bold goes inside a heading mark, and a quote is found through the marks', () {
      final c = text('## Cell **membrane** and wall');
      formatNoteText([c], fmt({'target': 'Cell membrane and wall', 'italic': true}));
      expect(c.text, startsWith('## *Cell'));
      expect(formatNoteText([c], fmt({'target': 'MEMBRANE', 'underline': true})), startsWith('Done'));
      expect(c.attributes.single.type, AttributeType.underline);
    });

    test('colour, size, font and the layout of the paragraph', () {
      final c = text('Title line\nbody');
      formatNoteText([c], fmt({'target': 'Title line', 'color': 'red', 'size': 20, 'font': 'serif', 'align': 'center', 'spacing': 1.5}));
      expect(c.text, startsWith('{align=center spacing=1.5}Title line'));
      expect(c.attributes.map((a) => (a.start, a.end)).toSet(), {(26, 36)});
      expect(c.attributes.map((a) => (a.type, a.value)), containsAll([(AttributeType.color, '#D32F2F'), (AttributeType.size, '20'), (AttributeType.font, 'Serif')]));
      formatNoteText([c], fmt({'target': 'Title line', 'color': 'none'}));
      expect(c.attributes.any((a) => a.type == AttributeType.color), isFalse);
    });

    test('the formatting stays on the text when words around it are replaced', () {
      final c = text('keep this and change that');
      formatNoteText([c], fmt({'target': 'keep this', 'underline': true}));
      replaceNoteText([c], 'change that', 'swap it');
      expect(c.text, 'keep this and swap it');
      expect(c.attributes.single.end, 9);
    });

    test('raised text, lowered text and the yellow highlight are Markdown, as the bar writes them', () {
      final c = text('H2O is a big molecule');
      formatNoteText([c], fmt({'target': '2', 'subscript': true}));
      expect(c.text, 'H~2~O is a big molecule');
      formatNoteText([c], fmt({'target': '2', 'superscript': true}));
      expect(c.text, 'H^2^O is a big molecule');
      formatNoteText([c], fmt({'target': 'big molecule', 'superscript': true}));
      expect(c.text, 'H^2^O is a big molecule');
      expect(c.attributes.single.type, AttributeType.superscript);
      formatNoteText([c], fmt({'target': 'is a', 'highlight': 'yellow'}));
      expect(c.text, 'H^2^O ==is a== big molecule');
      formatNoteText([c], fmt({'target': 'is a', 'highlight': 'none'}));
      expect(c.text, 'H^2^O is a big molecule');
    });

    test('"like" copies the formatting of other text: the kind of line, the looks, the marks, the layout of the paragraph', () {
      final c = text('## Cell **membrane**\n{align=center}Wall of plants\nlast line');
      formatNoteText([c], fmt({'target': 'Cell', 'color': 'red', 'size': 20, 'font': 'serif', 'underline': true}));
      formatNoteText([c], fmt({'target': 'Wall of plants', 'align': 'center'}));
      // the last line becomes what the heading is: the same kind of line, colour, size, font, underline; and bold only where the reference is
      formatNoteText([c], fmt({'target': 'last line', 'like': 'Cell'}));
      expect(c.text, endsWith('\n## last line'));
      final looks = c.attributes.where((a) => c.text.substring(a.start, a.end).contains('last line')).map((a) => '${a.type.name}=${a.value}').toSet();
      expect(looks, {'color=#D32F2F', 'size=20', 'font=Serif', 'underline=null'});
      // like a centred plain line: no heading mark, centred, and the looks of the reference taken off
      formatNoteText([c], fmt({'target': 'Cell', 'like': 'Wall of plants'}));
      expect(c.text, startsWith('{align=center}Cell **membrane**'));
      expect(c.attributes.where((a) => c.text.substring(a.start, a.end).contains('Cell')).map((a) => a.type), isNot(contains(AttributeType.color)));
      // what else is asked for changes what was copied
      formatNoteText([c], fmt({'target': 'last line', 'like': 'Wall of plants', 'bold': true, 'align': 'right'}));
      expect(c.text, endsWith('{align=right}**last line**'));
      expect(() => formatNoteText([c], fmt({'target': 'last line', 'like': 'not there'})), throwsA(isA<ExtensionError>().having((e) => e.message, 'm', contains('copy the formatting from'))));
    });

    test('the formatting can be looked at: lines as written, and the looks Markdown cannot say', () {
      final c = text('# Title\nplain **bold** words\n{align=center}Centred');
      formatNoteText([c], fmt({'target': 'Title', 'color': '#112233', 'font': 'mono'}));
      formatNoteText([c], fmt({'target': 'words', 'size': 16, 'underline': true}));
      final all = describeNoteFormatting([c], ['The written document']);
      expect(all, contains('== The written document =='));
      expect(all, contains('1| # Title'));
      expect(all, contains('2| plain **bold** words'));
      expect(all, contains('3| {align=center}Centred'));
      expect(all, contains('"Title": color=#112233'));
      expect(all, contains('"Title": font=Mono'));
      expect(all, contains('"words": size=16'));
      expect(all, contains('"words": underline'));
      final one = describeNoteFormatting([c], ['d'], target: 'words');
      expect(one, contains('2| plain **bold** words'));
      expect(one, isNot(contains('1| # Title')));
      expect(one, isNot(contains('Centred')));
      expect(() => describeNoteFormatting([c], ['d'], target: 'missing'), throwsA(isA<ExtensionError>()));
      expect(() => describeNoteFormatting([text('')], ['d']), throwsA(isA<ExtensionError>()));
    });

    test('text goes after or before a line, or at the start', () {
      final c = text('Intro\nBody line\nEnd');
      insertNoteText([c], 'New one', after: 'Body');
      expect(c.text, 'Intro\nBody line\nNew one\nEnd');
      insertNoteText([c], 'First', before: 'Intro');
      insertNoteText([c], 'Last', after: 'End');
      expect(c.text, 'First\nIntro\nBody line\nNew one\nEnd\nLast');
      insertNoteText([c], 'Zero', atStart: true);
      expect(c.text, startsWith('Zero\nFirst\n'));
      expect(() => insertNoteText([c], 'x', after: 'nowhere'), throwsA(isA<ExtensionError>()));
    });

    test('a place is found when it is quoted a little differently, never when another one could be meant', () {
      String placed(String note, String after) {
        final c = text(note);
        insertNoteText([c], 'NEW', after: after);
        return c.text;
      }

      const note = 'The “left join” keeps every row – of the first table.\nExercise 3 is due on Tuesday\nExercise 4 is due on Tuesday\nEnd';
      const first = 'The “left join” keeps every row – of the first table.\nNEW\n';
      expect(placed(note, 'The "left join" keeps every row - of the'), startsWith(first));
      expect(placed(note, 'The left join keeps every row of the first table'), startsWith(first));
      expect(placed(note, '"The “left join” keeps...'), startsWith(first));
      expect(placed(note, 'Exercise 3 is due on Tuesday\nExercise 4 is due on Tuesday'), contains('Exercise 4 is due on Tuesday\nNEW\nEnd'));
      expect(placed(note, 'Exercise 4 is due Tuesday'), contains('Exercise 4 is due on Tuesday\nNEW\nEnd'));
      expect(() => placed(note, 'Exercise 5 is due Tuesday'), throwsA(isA<TextNotFound>().having((e) => e.lines, 'lines', contains('End'))));
      expect(() => placed(note, 'Exercise is due Tuesday'), throwsA(isA<TextNotFound>())); // (3 or 4?)
      expect(() => placed(note, 'The first table is due every row'), throwsA(isA<TextNotFound>()));
    });

    test('a new section goes after the whole section, other text right after the heading, and nothing into a table', () {
      const note = '# Joins\nTwo tables.\n## Inner\nPartners.\n\n# Keys\nOne row.';
      final section = text(note);
      insertNoteText([section], '# Views\nA stored query.', after: 'Joins');
      expect(section.text, '# Joins\nTwo tables.\n## Inner\nPartners.\n\n# Views\nA stored query.\n\n# Keys\nOne row.');
      final line = text(note);
      insertNoteText([line], 'In short.', after: 'Joins');
      expect(line.text, startsWith('# Joins\nIn short.\nTwo tables.'));
      final last = text(note);
      insertNoteText([last], '# Views', after: '# Keys');
      expect(last.text, endsWith('One row.\n\n# Views'));
      final table = text('| a | b |\n|---|---|\n| 1 | 2 |\nEnd');
      insertNoteText([table], 'Under it', after: 'a | b');
      expect(table.text, '| a | b |\n|---|---|\n| 1 | 2 |\nUnder it\nEnd');
    });

    test('a text that was moved in this request is not deleted as if it were still at the old place', () {
      const section = '## Locks\nAll or nothing.';
      const moved = ('note.moveText', {'text': section, 'after': 'x'});
      expect(deletesMoved([moved], 'note.deleteText', {'text': '$section\n✎ ask in the exercise'}), isTrue);
      expect(deletesMoved([moved], 'note.replaceText', {'find': section, 'replacement': ''}), isTrue);
      expect(deletesMoved([('note.moveText', {'text': '## Locks', 'after': 'x'})], 'note.deleteText', {'text': section}), isTrue);
      // (a line of it may go, another text too, and all of it once the move was taken back)
      expect(deletesMoved([moved], 'note.deleteText', {'text': 'All or nothing.'}), isFalse);
      expect(deletesMoved([moved], 'note.replaceText', {'find': section, 'replacement': 'x'}), isFalse);
      expect(deletesMoved([moved, ('note.undo', {})], 'note.deleteText', {'text': section}), isFalse);
      expect(deletesMoved(const [], 'note.deleteText', {'text': section}), isFalse);
    });

    test('a heading put into a note: the model is told all the lines that are under it now', () async {
      final tool = agentTools.firstWhere((t) => t.name == 'note.insertText');
      final note = _Editor('- Cells\nHomework: page 34\n- Ribosomes: proteins\nHomework: page 41\n## Dates\nExam in April');
      final told = await tool.run(note, {'text': '## Homework tasks', 'before': 'Homework: page 34'});
      expect(told, allOf(startsWith('Done'), contains('- Cells\n## Homework tasks\nHomework: page 34\n- Ribosomes: proteins\nHomework: page 41\n## Dates\n'), contains('note.moveText'), isNot(contains('Exam in April'))));
      // (nothing to move: a heading with its own text, one with nothing under it)
      expect(await tool.run(note, {'text': '## Sources\nThe book.', 'before': '## Dates'}), isNot(contains('note.moveText')));
      expect(await tool.run(note, {'text': '## Questions'}), isNot(contains('note.moveText')));
      expect(await tool.run(note, {'text': '## Rooms', 'before': '## Dates'}), isNot(contains('note.moveText')));
      // (after another heading it stands below the lines that one has: the model is told that it is empty, and how it gets lines)
      final parent = _Editor('## Biology\n- Cells\n- Ribosomes: proteins');
      expect(await tool.run(parent, {'text': '### Parts of a cell', 'after': '## Biology'}), allOf(contains('no lines under it'), contains('"before" the first of them')));
      expect(parent.body.text, endsWith('proteins\n### Parts of a cell'));
      // (a line put at the end for want of a place: the model is told which section that is, and no more when it named the place itself)
      final two = _Editor('# History\n## Causes\n- coal\n\n## Questions\nWhen was that?');
      expect(await tool.run(two, {'text': '- railways'}), contains('in the section "## Questions". Was it meant for another section?'));
      expect(await tool.run(two, {'text': '- steam', 'after': '- coal'}), isNot(contains('another section')));
      expect(await tool.run(_Editor('# History\nCoal.'), {'text': 'Steam.'}), isNot(contains('another section')));
      // (line breaks written as two characters are line breaks, but not in a formula or in code)
      final broken = _Editor('One.');
      await tool.run(broken, {'text': r'A loop:\n```python\ni = 0\nwhile i < 5:\n    i += 1\n```'});
      expect(broken.body.text, endsWith('A loop:\n```python\ni = 0\nwhile i < 5:\n    i += 1\n```'));
      await tool.run(broken, {'text': r'$a \neq b$ and $\nabla f$, print("a\n")'});
      expect(broken.body.text, endsWith(r'$a \neq b$ and $\nabla f$, print("a\n")'));
      await tool.run(broken, {'text': r'''## New
One thing.\n\nAnother, with $\nu$.'''});
      expect(broken.body.text, endsWith('One thing.\n\nAnother, with \$\\nu\$.'));
      // (the name over the text, as the model reads it, is its top)
      final top = _Editor('One.\nTwo.');
      await tool.run(top, {'text': 'Zero.', 'after': '[Document]'});
      await agentTools.firstWhere((t) => t.name == 'note.moveText').run(top, {'text': 'Two.', 'after': '[Document]'});
      expect(top.body.text, 'Two.\nZero.\nOne.');
      // (a long section is not told whole)
      final long = _Editor([for (var i = 0; i < 40; i++) 'Line $i.'].join('\n'));
      expect(await tool.run(long, {'text': '# All', 'at': 'start'}), allOf(contains('Line 14.\n...'), isNot(contains('Line 15.'))));
    });

    test('new lines in a new order, a number that goes on a list, and a line that is there twice after a replacement', () async {
      AgentTool named(String name) => agentTools.firstWhere((t) => t.name == name);
      const books = 'Books\n1. Frankenstein\n2. The Trial\n3. Emma\n\nfinished: 2';
      final a = _Editor(books);
      expect(await named('note.arrange').run(a, {'text': 'Books\n1. Dracula\n2. Frankenstein\n3. The Trial\n4. Emma\n\nfinished: 2'}), contains('was added: "1. Dracula"'));
      expect(a.body.text, 'Books\n1. Dracula\n2. Frankenstein\n3. The Trial\n4. Emma\n\nfinished: 2');
      // (a line that was left out, or written twice, is still told)
      await expectLater(named('note.arrange').run(a, {'text': 'Books\n1. Dune\n2. Frankenstein\n4. Emma\nfinished: 2'}), throwsA(isA<ToldError>()));
      await expectLater(named('note.arrange').run(a, {'text': '${a.body.text}\n5. Emma'}), throwsA(isA<ToldError>()));
      final b = _Editor(books);
      await named('note.insertText').run(b, {'text': '4. Dracula', 'at': 'end'});
      expect(b.body.text, 'Books\n1. Frankenstein\n2. The Trial\n3. Emma\n4. Dracula\n\nfinished: 2');
      await named('note.insertText').run(b, {'text': '1. Dune', 'before': '1. Frankenstein', 'at': 'start'});
      expect(b.body.text, startsWith('Books\n1. Dune\n2. Frankenstein\n'));
      // (two sections put together: the heading that was left out goes; a line of text that was left out is still told)
      final m = _Editor('# Cell\n\n## Nucleus\nDNA.\n\n## ATP\nMitochondria.\n\n## Nucleus (more)\nMembrane.');
      expect(await named('note.arrange').run(m, {'text': '# Cell\n\n## Nucleus\nDNA.\nMembrane.\n\n## ATP\nMitochondria.'}), contains('"## Nucleus (more)" was not in your text and was taken out'));
      expect(m.body.text, '# Cell\n\n## Nucleus\nDNA.\nMembrane.\n\n## ATP\nMitochondria.');
      await expectLater(named('note.arrange').run(m, {'text': '# Cell\n## ATP\nMitochondria.\n## Nucleus\nMembrane.'}), throwsA(isA<ToldError>()));
      // (a column that is added row by row: the line under the head goes with it)
      final w = _Editor('| River | Km |\n|---|---|\n| Rhine | 1230 |');
      await named('note.replaceText').run(w, {'find': '| River | Km |', 'replacement': '| River | Km | Land |'});
      expect(w.body.text, '| River | Km | Land |\n|---|---|---|\n| Rhine | 1230 |');
      await named('note.replaceText').run(w, {'find': '| River | Km | Land |', 'replacement': '| River | Km |'});
      expect(w.body.text, '| River | Km |\n|---|---|\n| Rhine | 1230 |');
      // (a sentence deleted to get a section of its own, of which only the heading was written)
      const gone = ('note.deleteText', {'text': 'The third normal form: every column depends on the key.'});
      expect(deletedForHeading([gone], 'note.insertText', {'text': '## Third normal form'}), contains('nowhere in the note now'));
      expect(deletedForHeading([gone], 'note.insertText', {'text': '## Third normal form\nEvery column.'}), '');
      expect(deletedForHeading([('note.deleteText', {'text': 'Keys'})], 'note.insertText', {'text': '## Views'}), '');
      // (what leaves the request undone is told)
      const sql = {'text': '## Transactions', 'section': false};
      expect(stillToDo('Delete the section about transactions.', const [], 'note.deleteText', sql), contains('not only its heading'));
      for (final m in ['Delete the heading of the section about transactions.', 'Merge the two sections, remove the second one', 'Remove the duplicate']) {
        expect(stillToDo(m, const [], 'note.deleteText', sql), '', reason: m);
      }
      const put = ('note.insertText', {'text': 'while x:\n  y', 'after': 'for'});
      expect(stillToDo('Add a loop', [put], 'note.deleteText', {'text': 'while x:\n  y'}), contains('added in this request yourself'));
      expect(stillToDo('Add a loop', [put, ('note.undo', const {})], 'note.deleteText', {'text': 'while x:\n  y'}), '');
      expect(stillToDo('I meant the third paragraph, not the second one.', const [], 'note.undo', const {}), contains('do the same there now'));
      expect(stillToDo('Undo that', const [], 'note.undo', const {}), '');
      // (an open line is filled in where it is; an answer below its question is not one)
      final v = _Editor('la maison = house\nla cuisine = ?\nle jardin = garden\nWhen was it?');
      await expectLater(named('note.insertText').run(v, {'text': 'la cuisine = kitchen', 'after': 'le jardin'}), throwsA(isA<ToldError>().having((e) => e.forModel, 'told', contains('"la cuisine = ?" as "find"'))));
      expect(await named('note.insertText').run(v, {'text': 'When was it? In 1517.', 'after': 'When was it?', 'twice': true}), startsWith('Done'));
      expect(await named('note.insertText').run(v, {'text': 'la porte = door', 'after': 'la cuisine'}), startsWith('Done'));
      // (lines that were moved along are named; one that was moved alone, or many, are not)
      final o = _Editor('- a\nhome 34\ntodo\n- b\nhome 41\nexam');
      expect(await named('note.arrange').run(o, {'text': '- a\n- b\nhome 34\nhome 41\ntodo\nexam'}), contains('2 lines changed their place: "home 34", "todo"'));
      final one = _Editor('- a\nhome 34\ntodo\n- b\nhome 41\nexam');
      expect(await named('note.arrange').run(one, {'text': '- a\n- b\nhome 34\ntodo\nhome 41\nexam'}), isNot(contains('changed their place')));
      // (an order moves lines and leaves their words: a line that was written otherwise is named)
      final club = _Editor('## Decided\n- play: Our Town\n## Open\n- posters\n- budget: 300 euros?');
      expect(await named('note.arrange').run(club, {'text': '## Decided\n- play: Our Town\n- budget: 300 euros\n## Open\n- posters'}), allOf(contains('"- budget: 300 euros?" still reads like this'), contains('note.replaceText')));
      expect(await named('note.arrange').run(club, {'text': '## Decided\n- budget: 300 euros?\n- play: Our Town\n## Open\n- posters'}), isNot(contains('still read')));
      // (a table without the signs at its ends, and code that was named with the marks around it)
      final open = _Editor('Prices');
      await named('note.insertText').run(open, {'text': 'Price | Sold\n--- | ---\n2 | 100\n\na | b', 'after': 'Prices'});
      expect(open.body.text, contains('| Price | Sold |\n| --- | --- |\n| 2 | 100 |\n\na | b'));
      final code = _Editor('Adds:\n\n```python\ndef f(x):\n    return x - 1\n```\n\nDone');
      await named('note.replaceText').run(code, {'find': '```python\n\ndef f(x):\n    return x - 1\n```\n', 'replacement': '```python\ndef f(x):\n    return x\n```\n'});
      expect('```'.allMatches(code.body.text), hasLength(2));
      expect(code.body.text, contains('```python\ndef f(x):\n    return x\n```'));
      // (code is shown whole, with the code above it)
      final loops = _Editor('## Loops\n```python\nfor x in y:\n    print(x)\n```\n\n## Functions\nText');
      expect(await named('note.insertText').run(loops, {'text': '```python\nwhile a:\n    b()\n```', 'before': '## Functions'}), contains('for x in y:\n    print(x)\n```\n```python\nwhile a:\n    b()\n```\n## Functions'));
      // (a total that adds up what is changed)
      final budget = _Editor('| Rent | 750 |\n| Food | 320 |\n\nTotal: 1070');
      expect(await named('note.replaceText').run(budget, {'find': '| Rent | 750 |', 'replacement': '| Rent | 780 |'}), contains('"Total: 1070"'));
      expect(await named('note.replaceText').run(budget, {'find': 'Total: 1070', 'replacement': 'Total: 1100'}), isNot(contains('add up')));
      expect(await named('note.replaceText').run(budget, {'find': 'Food', 'replacement': 'Meals'}), isNot(contains('add up')));
      expect(await named('note.insertText').run(budget, {'text': 'Books | 45', 'after': '| Meals'}), contains('"Total: 1100"'));
      expect(await named('note.insertText').run(budget, {'text': 'Pens: 12', 'after': 'Total: 1100'}), contains('one more item'));
      // (a point right under an item that has points is one of them)
      final outline = _Editor('- Main part\n  - Sources\n- Conclusion');
      await named('note.insertText').run(outline, {'text': '- Theory', 'after': 'Main part'});
      await named('note.insertText').run(outline, {'text': '- Appendix', 'after': 'Conclusion'});
      expect(outline.body.text, '- Main part\n  - Theory\n  - Sources\n- Conclusion\n- Appendix');
      // (a time among times)
      final trip = _Editor('## Dienstag\n- 10 Uhr: Museum\n- 18 Uhr: Essen\n\n## Liste');
      expect(await named('note.insertText').run(trip, {'text': '- 15 Uhr: Forum', 'after': '## Dienstag'}), contains('"after": "- 10 Uhr: Museum"'));
      expect(await named('note.insertText').run(trip, {'text': '- 20 Uhr: Kino', 'after': '- 18 Uhr'}), isNot(contains('order of their times')));
      // (two values that are swapped)
      final week = _Editor('Monday: maths\nTuesday: art\nFriday: history');
      expect(await named('note.replaceText').run(week, {'find': 'Monday: maths', 'replacement': 'Monday: history'}), contains('"Friday" gets "maths"'));
      expect(await named('note.replaceText').run(week, {'find': 'Friday: history', 'replacement': 'Friday: maths'}), isNot(contains('twice')));
      expect(await named('note.replaceText').run(week, {'find': 'Tuesday: art', 'replacement': 'Tuesday: music'}), isNot(contains('twice')));
      await named('note.insertText').run(outline, {'text': '- Preface', 'before': 'Theory'});
      expect(outline.body.text, startsWith('- Main part\n  - Preface\n  - Theory'));
      // (what is lost in a table, and an item that is in the other list still)
      final rocks = _Editor('Granite is hard, its colour is grey.\n\n## To read\n- Dune (Herbert)\n\n## Finished\n- Emma');
      expect(await named('note.replaceText').run(rocks, {'find': 'Granite is hard, its colour is grey.', 'replacement': '| Rock | Colour |\n|---|---|\n| Granite | grey |'}), contains('not in the table: hard'));
      expect(await named('note.insertText').run(rocks, {'text': '- Dune (Herbert), 5 stars', 'after': '- Emma'}), contains('"- Dune (Herbert)" too'));
      expect(await named('note.insertText').run(rocks, {'text': '- Ulysses', 'after': '- Emma'}), isNot(contains(' too. Did')));
      // (the line that says just that, not the first place that has it in it; whole words, not a part of one)
      final optics = _Editor(r'$n = \frac{c}{v}$' '\nabout 15 of them\nn = \n5 apples');
      await named('note.replaceText').run(optics, {'find': 'n =', 'replacement': 'n = 1.5'});
      await named('note.replaceText').run(optics, {'find': '5', 'replacement': '6'});
      expect(optics.body.text, r'$n = \frac{c}{v}$' '\nabout 15 of them\nn = 1.5 \n6 apples');
      final verbs = _Editor('| Verb | Yo |\n|---|---|\n| vivir | vivo |\n\n## Notas\n- uno\n- dos\n\n## Fin');
      await named('note.insertText').run(verbs, {'text': 'beber | bebo', 'after': '| vivir | vivo |'});
      await expectLater(named('note.insertText').run(verbs, {'text': '| beber | bebo |', 'after': '| vivir | vivo |'}), throwsA(isA<ToldError>()));
      final memory = _Editor('## Langzeitgedächtnis\nFast unbegrenzt.\n\n## Experimente\n- Sperling');
      await named('note.insertText').run(memory, {'text': '- hält Jahre\n- braucht Wiederholung', 'after': 'Langzeitgedächtnis', 'at': 'end'});
      expect(memory.body.text, startsWith('## Langzeitgedächtnis\nFast unbegrenzt.\n- hält Jahre\n- braucht Wiederholung\n'));
      final chores = _Editor('- [ ] Jo: bulbs\n- [ ] Kim: call');
      await expectLater(named('note.replaceText').run(chores, {'find': '- [ ]', 'replacement': '- [x]'}), throwsA(isA<ToldError>()));
      expect(chores.body.text, isNot(contains('[x]')));
      final git = _Editor('```bash\ngit add a\n```');
      await named('note.replaceText').run(git, {'find': '```bash\ngit add a\n```', 'replacement': '```bash\ngit add a\n git push\n```'});
      expect(git.body.text, '```bash\ngit add a\ngit push\n```');
      final sidesOnce = _Editor('## For\n- quick\n- parents can call\n\n## Against\n- cheating');
      await expectLater(named('note.deleteText').run(sidesOnce, {'text': '- parents can call', 'under': 'Against'}), throwsA(isA<ToldError>()));
      expect(sidesOnce.body.text, contains('parents can call'));
      final now = DateTime.now(), old = DateTime(now.year, now.month, now.day - 300);
      String iso(DateTime d) => d.toIso8601String().substring(0, 10);
      expect(longPast(iso(old)), contains('long past'));
      expect(longPast(iso(DateTime(now.year, now.month, now.day - 3))), isEmpty);
      expect(longPast(null), isEmpty);
      final recall = _Editor('# Memory\nShort-term memory holds about 7 items.\nLong-term memory has no known limit.');
      await expectLater(named('note.insertText').run(recall, {'text': '- Short-term memory holds about 7 items.\n- Long-term memory has no known limit.'}), throwsA(isA<ToldError>()));
      final point = _Editor('- Short-term memory holds about 7 items.');
      await expectLater(named('note.replaceText').run(point, {'find': 'Short-term memory holds about 7 items.', 'replacement': '- Short-term memory holds about 7 items.'}), throwsA(isA<ToldError>()));
      final letter = _Editor('Dear Ms Keller\n\nI study biology. I like it.\n\nKind regards\nMara');
      await expectLater(named('note.insertText').run(letter, {'text': 'I am free from March.', 'after': 'Kind regards'}), throwsA(isA<ToldError>()));
      await expectLater(named('note.insertText').run(letter, {'text': 'I am free from March.', 'at': 'end'}), throwsA(isA<ToldError>()));
      await named('note.insertText').run(letter, {'text': 'Deadline: 31 January', 'at': 'end'});
      expect(letter.body.text, endsWith('Mara\nDeadline: 31 January'));
      final area = _Editor('A circle with r = 3.\nArea = ');
      await expectLater(named('note.insertText').run(area, {'text': 'Area = 28.27', 'after': 'Area ='}), throwsA(isA<ToldError>()));
      final sides = _Editor('## For\n- quick\n- parents can call\n\n## Against\n- parents can call\n- cheating');
      await expectLater(named('note.deleteText').run(sides, {'text': 'parents can call'}), throwsA(isA<ToldError>()));
      expect(sides.body.text, contains('- quick\n- parents can call'));
      expect(await named('note.deleteText').run(sides, {'text': 'parents can call', 'under': '## Against'}), contains('still there'));
      expect(sides.body.text, '## For\n- quick\n- parents can call\n\n## Against\n- cheating');
      final costs = _Editor('## Costs\nSoil 12, pots 30\nSeeds 6\n\n## Next');
      await named('note.insertText').run(costs, {'text': 'Total: 48', 'after': '## Costs', 'at': 'end'});
      expect(costs.body.text, contains('Seeds 6\nTotal: 48\n'));
      final lava = _Editor('| Form | Lava |\n|---|---|\n| flat | thin |');
      await named('note.replaceText').run(lava, {'find': '| Form | Lava |\n|---|---|\n| flat | thin |', 'replacement': '| Kind | Form | Lava |\n| shield | flat | thin |'});
      expect(lava.body.text, '| Kind | Form | Lava |\n|---|---|---|\n| shield | flat | thin |');
      await named('note.insertText').run(verbs, {'text': '- tres', 'after': '## Notas', 'at': 'end'});
      expect(verbs.body.text, '| Verb | Yo |\n|---|---|\n| vivir | vivo |\n| beber | bebo |\n\n## Notas\n- uno\n- dos\n- tres\n\n## Fin');
      final grown = _Editor('| Day | Km | Miles |\n|---|---|\n| Mon | 5 |\n\nEnd');
      await named('note.replaceText').run(grown, {'find': '| Day | Km |\n|---|---|\n| Mon | 5 |', 'replacement': '| Day | Km | Miles |\n|---|---|---|\n| Mon | 5 | 3.1 |'});
      expect(grown.body.text, '| Day | Km | Miles |\n|---|---|---|\n| Mon | 5 | 3.1 |\n\nEnd');
      const took = [('note.deleteText', {'text': '- Dune (Herbert)'})];
      expect(stillToDo('I finished Dune, 5 stars.', took, 'note.insertText', {'text': '- Dune, 5 stars'}), contains('Herbert'));
      expect(stillToDo('I finished Dune, 5 stars.', took, 'note.insertText', {'text': '- Dune (Herbert), 5 stars'}), '');
      final photo = _Editor('- a\n- b');
      await expectLater(named('note.insertText').run(photo, {'text': 'Photo: [Bild](file:board.jpg)', 'at': 'end'}), throwsA(isA<ToldError>()));
      expect(await named('note.insertText').run(photo, {'text': 'Children work.', 'after': '- b'}), contains('not as a point of it'));
      final filled = _Editor(r'$n = \frac{c}{v}$' '\nn = ');
      await named('note.replaceText').run(filled, {'find': 'n =', 'replacement': 'n = 1.5', 'all': true});
      expect(filled.body.text, r'$n = \frac{c}{v}$' '\nn = 1.5 ');
      const table = {'text': '| Rock | Colour |\n|---|---|\n| Granite | grey |'};
      expect(stillToDo('Turn the first two sentences into a table.', const [], 'note.insertText', table), contains('note.deleteText'));
      expect(stillToDo('Add a table of the rocks.', const [], 'note.insertText', table), '');
      expect(stillToDo('Make a table', const [('note.deleteText', {'text': 'Granite is hard and grey.'})], 'note.insertText', {'text': '| Rock | Colour |\n|---|---|\n| Granite | grey |'}), contains('hard'));
      // (a day after the other days, and a number that is changed instead of moving the line)
      final trip2 = _Editor('# Trip\n\n## Montag, 4. Mai\n- a\n\n## Dienstag\n- b\n\n## Packliste\n- c');
      expect(await named('note.insertText').run(trip2, {'text': '## Mittwoch\n- 11 Uhr: Abreise'}), contains('"after": "## Dienstag"'));
      await named('note.moveText').run(trip2, {'text': '## Mittwoch', 'after': '## Dienstag'});
      expect(trip2.body.text.indexOf('## Mittwoch'), lessThan(trip2.body.text.indexOf('## Packliste')));
      expect(await named('note.insertText').run(trip2, {'text': '## Donnerstag\n- frei', 'after': '## Mittwoch'}), isNot(contains('stands apart')));
      expect(await named('note.insertText').run(trip2, {'text': '## Fragen\n- keine'}), isNot(contains('stands apart')));
      final shelf = _Editor('1. Emma\n2. Dune\n3. Ulysses');
      await expectLater(named('note.replaceText').run(shelf, {'find': '2. Dune', 'replacement': '3. Dune'}), throwsA(isA<ToldError>()));
      // (a new first line of a numbered list)
      final top = _Editor('Books\n1. Emma\n2. Dune\n\nfinished: 2');
      await named('note.insertText').run(top, {'text': '1. Dracula', 'at': 'start'});
      expect(top.body.text, 'Books\n1. Dracula\n2. Emma\n3. Dune\n\nfinished: 2');
      await named('note.insertText').run(top, {'text': '0. Ulysses', 'before': '1. Dracula'});
      expect(top.body.text, 'Books\n1. Ulysses\n2. Dracula\n3. Emma\n4. Dune\n\nfinished: 2');
      expect(onlyAddedAndDeleted(const [('note.insertText', {'text': 'a b'}), ('note.deleteText', {'text': 'a b'})]), isTrue);
      expect(onlyAddedAndDeleted(const [('note.insertText', {'text': 'a b'}), ('note.deleteText', {'text': 'c'})]), isFalse);
      expect(onlyAddedAndDeleted(const [('note.insertText', {'text': 'a b'}), ('note.deleteText', {'text': 'a b'}), ('note.insertText', {'text': 'a b'})]), isFalse);
      expect(onlyAddedAndDeleted(const []), isFalse);
      expect(onlyAddedAndDeleted(const [('note.undo', {})]), isFalse);
      expect(onlyAddedAndDeleted(const [('note.insertText', {'text': 'a'}), ('note.moveText', {'text': 'a'}), ('note.undo', {'all': true})]), isTrue);
      // (a column for the head of a table alone)
      final rivers = _Editor('| River | Mouth |\n|---|---|\n| Rhine | North Sea |\n\nEnd');
      expect(await named('note.replaceText').run(rivers, {'find': '| River | Mouth |', 'replacement': '| River | Country | Mouth |'}), contains('same number of cells'));
      expect(await named('note.replaceText').run(rivers, {'find': '|---|---|\n| Rhine | North Sea |', 'replacement': '|---|---|---|\n| Rhine | Germany | North Sea |'}), isNot(contains('same number of cells')));
      // (a line that was put in before, and is written once more with the lines below it)
      final list = _Editor('Books\n1. Dracula\n2. Emma\n3. Dune');
      await expectLater(named('note.replaceText').run(list, {'find': '2. Emma\n3. Dune', 'replacement': '1. Dracula\n2. Emma\n3. Dune'}), throwsA(isA<ToldError>()));
      expect(await named('note.replaceText').run(list, {'find': '2. Emma\n3. Dune', 'replacement': '2. Emma (Austen)\n3. Dune'}), startsWith('Done'));
      // (a line that has its mark already does not get a second one)
      final marked = _Editor('Words\n- la maison\n  - [ ] le toit\n3. rue');
      await named('note.replaceText').run(marked, {'find': 'la maison', 'replacement': '- la maison = house'});
      await named('note.replaceText').run(marked, {'find': 'le toit', 'replacement': '- [x] le toit'});
      expect(marked.body.text, 'Words\n- la maison = house\n  - [x] le toit\n3. rue');
      const ph = {'find': 'pH below 7: basic', 'replacement': 'pH below 7: acidic'};
      expect(stillToDo('Something is the wrong way round. Correct it.', const [], 'note.replaceText', ph), contains('The other one'));
      expect(stillToDo('Something is the wrong way round. Correct it.', const [('note.replaceText', {})], 'note.replaceText', ph), '');
      // (put in again after all was taken back)
      expect(stillToDo('Go back to how it was at the beginning', const [('note.undo', {'all': true})], 'note.insertText', {'text': 'x'}), contains('only wanted back'));
      // (a new section that ended up last, in a note with others like it)
      final days = _Editor('# Trip\n\n## Monday\nForum\n\n## Tuesday\nMuseum\n\n## To pack\nPass');
      expect(await named('note.insertText').run(days, {'text': '## Wednesday\nLeave at 11', 'at': 'end'}), contains('"after": "## Tuesday"'));
      expect(await named('note.moveText').run(days, {'text': '## Wednesday\nLeave at 11', 'before': '## To pack'}), startsWith('Done'));
      expect(days.body.text, contains('Museum\n\n## Wednesday\nLeave at 11\n\n## To pack'));
      // (a heading without its mark)
      final p = _Editor('- cell\n- page 34');
      expect(await named('note.arrange').run(p, {'text': '- cell\nHomework\n- page 34'}), contains('"Homework" is a line of plain text now'));
      // (a line that an earlier call of the same request deleted)
      const lava2 = '| Form | Lava |\n|---|---|\n| Schild | thin |';
      expect(deletedBefore([('note.replaceText', {'find': 'Shields are flat.\nTheir lava is thin.', 'replacement': lava2})], 'note.deleteText', {'text': 'Shields are flat.'}), contains(lava2));
      expect(deletedBefore([('note.replaceText', {'find': 'Shields are flat.', 'replacement': lava2}), ('note.undo', const {})], 'note.replaceText', {'find': 'Shields are flat.', 'replacement': 'x'}), '');
      final rome = _Editor('## Montag\n- 15 Uhr: Forum\n\n## Dienstag\n- 10 Uhr: Museen');
      expect(await named('note.moveText').run(rome, {'text': '- 15 Uhr: Forum', 'after': '## Dienstag'}), contains('"after": "- 10 Uhr: Museen"'));
      expect(deletedBefore([('note.deleteText', {'text': '1. Frankenstein'})], 'note.replaceText', {'find': '1. Frankenstein\n2. The Trial', 'replacement': 'x'}), contains('You deleted "1. Frankenstein"'));
      expect(deletedBefore([('note.deleteText', {'text': '1. Frankenstein'}), ('note.undo', const {})], 'note.replaceText', {'find': '1. Frankenstein', 'replacement': 'x'}), '');
      // (a line said again with more to it is to be completed; a table of lines that are there is told so)
      final d = _Editor('## Painters\n- Raffaello\n\nla maison = house\nle jardin = garden');
      await expectLater(named('note.insertText').run(d, {'text': 'Raffaello: a painter', 'after': 'Raffaello'}), throwsA(isA<ToldError>().having((e) => e.forModel, 'told', contains('note.replaceText'))));
      expect(await named('note.insertText').run(d, {'text': '- Botticelli: a painter', 'after': 'Raffaello'}), startsWith('Done'));
      expect(await named('note.insertText').run(d, {'text': '| F | E |\n|---|---|\n| la maison | house |\n| le jardin | garden |'}), contains('2 lines of the note say the same'));
      // (the whole table written for its first row, and a heading that is left alone)
      final t = _Editor('| River | Km |\n|---|---|\n| Rhine | 1230 |\n| Rhone | 812 |\n\nSource: atlas');
      await expectLater(named('note.replaceText').run(t, {'find': '| River | Km |', 'replacement': '| River | Km | Land |\n|---|---|---|\n| Rhine | 1230 | CH |\n| Rhone | 812 | F |'}), throwsA(isA<ToldError>()));
      expect(await named('note.replaceText').run(t, {'find': '| River | Km |\n|---|---|\n| Rhine | 1230 |\n| Rhone | 812 |', 'replacement': '| River | Km | Land |\n|---|---|---|\n| Rhine | 1230 | CH |\n| Rhone | 812 | F |'}), startsWith('Done'));
      final h = _Editor('## Noyau\nADN.\n\n## Noyau (suite)\nMembrane.');
      expect(await named('note.moveText').run(h, {'text': 'Membrane.', 'after': 'ADN.'}), contains('"## Noyau (suite)" has no lines under it'));
      final c = _Editor(books);
      await expectLater(named('note.replaceText').run(c, {'find': '1. Frankenstein', 'replacement': '3. Emma'}), throwsA(isA<ToldError>().having((e) => e.forModel, 'told', contains('note.arrange'))));
      expect(await named('note.replaceText').run(c, {'find': '1. Frankenstein', 'replacement': '3. Emma', 'twice': true}), contains('twice now'));
      final tick = _Editor('- [ ] free fall\n- [ ] sheet 3');
      expect(await named('note.replaceText').run(tick, {'find': '- [ ] free fall', 'replacement': '- [x] free fall'}), startsWith('Done'));
      await expectLater(named('note.insertText').run(tick, {'text': '![blackboard]()'}), throwsA(isA<ToldError>().having((e) => e.forModel, 'told', contains('shows no picture'))));
    });

    test('the note is put in order in one call, and the model is told which lines it lost', () async {
      final tool = agentTools.firstWhere((t) => t.name == 'note.arrange');
      final note = _Editor('Biology\n- Cells\nHomework: page 34\n- Ribosomes: proteins');
      const wanted = '## Biology\n- Cells\n- Ribosomes: proteins\n### Homework\n';
      await expectLater(tool.run(note, {'text': wanted}), throwsA(isA<ToldError>().having((e) => e.forModel, 'told', allOf(contains('missing'), contains('- Homework: page 34'), isNot(contains('- - Cells'))))));
      expect(note.body.text, startsWith('Biology\n- Cells\nHomework'));
      expect(await tool.run(note, {'text': 'Title: Notes\n$wanted✎ by hand\nHomework: page 34'}), allOf(startsWith('Done'), contains('handwriting')));
      expect(note.body.text, '## Biology\n- Cells\n- Ribosomes: proteins\n### Homework\nHomework: page 34');
    });

    test('a place that is not there: the model is told which lines are, the person is not shown them', () async {
      final tool = agentTools.firstWhere((t) => t.name == 'note.insertText');
      final note = _Note('# Joins\nTwo tables.');
      await expectLater(
        tool.run(note, {'text': 'x', 'after': 'photosynthesis'}),
        throwsA(isA<ToldError>().having((e) => e.forModel, 'told', contains('- # Joins')).having((e) => e.message, 'shown', isNot(contains('Joins')))),
      );
      expect(note.body.text, '# Joins\nTwo tables.');
      // (next to handwriting nothing can go: the text goes to the end, and the model is to say so)
      final mixed = _Note('# Locks\nTyped.');
      // (a line that is there is not added once more, unless it is to stand there twice)
      final twice = _Editor('## Keys\nA primary key names each row.');
      const again = {'text': '## Rows\nA primary key names each row.'};
      await expectLater(tool.run(twice, again), throwsA(isA<ToldError>().having((e) => e.forModel, 'told', contains('note.moveText'))));
      expect(twice.body.text, '## Keys\nA primary key names each row.');
      expect(await tool.run(twice, {...again, 'twice': true}), startsWith('Done'));
      // (a title that is there as plain text is made a heading, not written above itself; one that is a heading is not added next to it)
      final titled = _Editor('Biology 12.3.\n- Cells\n- Joins');
      for (final args in [
        {'text': '# Biology 12.3.', 'at': 'start'},
        {'text': '## Biology 12.3', 'before': 'Biology 12.3.'},
      ]) {
        await expectLater(tool.run(titled, args), throwsA(isA<ToldError>().having((e) => e.forModel, 'told', contains('"find": "Biology 12.3."'))));
      }
      final headed = _Editor('## Biology 12.3\n- Cells');
      await expectLater(tool.run(headed, {'text': '## Biology 12.3', 'before': '## Biology 12.3'}), throwsA(isA<ToldError>()));
      expect(headed.body.text, '## Biology 12.3\n- Cells');
      // (the same heading in another section, or that of a point of a list, is a new one)
      expect(await tool.run(titled, {'text': '## Joins\nTwo tables.'}), startsWith('Done'));
      final parts = _Editor('## Reformation\n### Causes\n- a\n\n## Industry\n- b');
      expect(await tool.run(parts, {'text': '### Causes', 'after': '## Industry'}), startsWith('Done'));
      final listed = _Editor('x');
      await tool.run(listed, {'text': '### - Cells\n- one'});
      expect(listed.body.text, allOf(contains('### Cells\n- one'), isNot(contains('- Cells'))));
      // (handwriting in a passage does not keep its typed lines from being moved or deleted)
      final move = agentTools.firstWhere((t) => t.name == 'note.moveText'), replace = agentTools.firstWhere((t) => t.name == 'note.replaceText');
      final inked = _Editor('## Joins\nTables.\n\n## Locks\nAll or nothing.');
      const section = {'## Locks\nAll or nothing.\n✎ ask in the exercise'};
      expect(await move.run(inked, {'text': section.single, 'before': '## Joins'}), allOf(startsWith('Done'), contains('the handwriting stayed')));
      expect(inked.body.text, '## Locks\nAll or nothing.\n\n## Joins\nTables.');
      expect(await replace.run(inked, {'find': section.single, 'replacement': '## Locks\nA lock waits.\n✎ ask in the exercise'}), allOf(startsWith('Done: replaced'), contains('the handwriting stayed')));
      expect(inked.body.text, '## Locks\nA lock waits.\n\n## Joins\nTables.');
      expect(await replace.run(inked, {'find': '## Locks\nA lock waits.\n✎ ask in the exercise', 'replacement': ''}), startsWith('Done: deleted'));
      expect(inked.body.text.trim(), '## Joins\nTables.');
      final delete = agentTools.firstWhere((t) => t.name == 'note.deleteText');
      final gone = _Editor('## Joins\nTables.\n\n## Locks\nAll or nothing.');
      expect(await delete.run(gone, {'text': '## Locks\nAll or nothing.\n✎ ask in the exercise'}), allOf(startsWith('Done: deleted'), contains('the handwriting stayed')));
      expect(gone.body.text, '## Joins\nTables.');
      // (a heading with lines under it: the model has to say whether it means the section)
      await expectLater(delete.run(gone, {'text': '## Joins'}), throwsA(isA<ToldError>().having((e) => e.forModel, 'told', allOf(contains('1 line'), contains('"section": true')))));
      expect(gone.body.text, '## Joins\nTables.');
      expect(await delete.run(gone, {'text': '## Joins', 'section': false}), contains('the heading alone'));
      expect(gone.body.text, 'Tables.');
      // (the heading is gone already: the rest of the section is what is meant)
      expect(await delete.run(gone, {'text': '## Joins\nTables.'}), startsWith('Done: deleted'));
      expect(gone.body.text.trim(), '');
      // (the numbers moved on: the step is meant, and not the same word in the line before it)
      final moved = _Editor('3. Reposer\n4. Il faut graisser avant de cuire.\n5. Cuire\n\nSamedi');
      await agentTools.firstWhere((t) => t.name == 'note.replaceText').run(moved, {'find': '4. Cuire', 'replacement': '4. Cuire 2 minutes'});
      expect(moved.body.text, '3. Reposer\n4. Il faut graisser avant de cuire.\n5. Cuire 2 minutes\n\nSamedi');
      // (a line copied with a full stop it does not have: it is found all the same, and gets none)
      final stop = _Editor('Musik bis 22 Uhr.\nVermieter kommt um 10 Uhr');
      await agentTools.firstWhere((t) => t.name == 'note.replaceText').run(stop, {'find': 'Vermieter kommt um 10 Uhr.', 'replacement': 'Vermieter kommt um 11 Uhr.'});
      expect(stop.body.text, 'Musik bis 22 Uhr.\nVermieter kommt um 11 Uhr');
      expect(await delete.run(stop, {'text': 'Vermieter kommt um 11 Uhr.', 'section': false}), startsWith('Done: deleted'));
      expect(stop.body.text.trim(), 'Musik bis 22 Uhr.');
      // (a row of a table named without the sign at one of its ends: the whole row is put in, and the whole row goes)
      const table = '| cm | s |\n|---|---|\n| 25 | 1.0 |\n| 50 | 1.4 |\n| 100 | 2.0 |';
      final rows = _Editor('## Pendel\n$table\n\nBericht');
      await agentTools.firstWhere((t) => t.name == 'note.insertText').run(rows, {'text': '75 | 1.7 |', 'after': '50 | 1.4 |'});
      expect(rows.body.text, contains('| 50 | 1.4 |\n| 75 | 1.7 |\n| 100 | 2.0 |'));
      expect(await delete.run(rows, {'text': '75 | 1.7 |', 'section': false}), startsWith('Done: deleted'));
      expect(rows.body.text, '## Pendel\n$table\n\nBericht');
      final whole = _Editor('# A\n\n## B\nOne.\n\n### C\nTwo.\n\n## D\nThree.');
      expect(await delete.run(whole, {'text': 'B', 'section': true}), contains('the whole section'));
      expect(whole.body.text, '# A\n\n## D\nThree.');
      expect(await delete.run(whole, {'text': 'Three.'}), startsWith('Done: deleted'), reason: 'a line is just deleted');
      expect(await tool.run(mixed, {'text': 'A deadlock is a circle.', 'after': '✎ Locks: ask in the exercise'}), allOf(startsWith('Done'), contains('at the end of the typed text')));
      expect(mixed.body.text, '# Locks\nTyped.\nA deadlock is a circle.');
      // (a note of handwriting only has no line to go next to)
      final ink = _Note('');
      expect(await tool.run(ink, {'text': 'x', 'after': 'photosynthesis'}), contains('not at the place'));
      expect(ink.body.text, contains('x'));
    });

    test('selection and clear', () {
      final c = text('a **b** c');
      c.selection = const TextSelection(baseOffset: 0, extentOffset: 9);
      formatNoteText([c], fmt({'target': 'selection', 'clear': true}));
      expect(c.text, 'a b c');
      c.selection = const TextSelection.collapsed(offset: 1);
      expect(() => formatNoteText([c], fmt({'target': 'selection', 'bold': true})), throwsA(isA<ExtensionError>()));
    });

    test('what cannot be done is said', () {
      final c = text('hello');
      expect(() => formatNoteText([c], fmt({'target': 'missing', 'bold': true})), throwsA(isA<ExtensionError>().having((e) => e.message, 'm', contains('not in the note'))));
      expect(() => formatNoteText([text('  ')], fmt({'target': 'all', 'bold': true})), throwsA(isA<ExtensionError>()));
      expect(() => fmt({'target': 'all'}), throwsA(isA<ExtensionError>()));
      expect(() => fmt({'target': 'all', 'glow': true}), throwsA(isA<ExtensionError>().having((e) => e.message, 'm', contains('Unknown formatting'))));
      expect(() => fmt({'target': 'all', 'bold': 'yes'}), throwsA(isA<ExtensionError>()));
      expect(() => fmt({'target': 'all', 'block': 'heading9'}), throwsA(isA<ExtensionError>()));
      expect(() => fmt({'target': 'all', 'size': 400}), throwsA(isA<ExtensionError>()));
    });

    test('replace: first, everywhere, and not there', () {
      final c = text('cat dog cat');
      expect(replaceNoteText([c], 'cat', 'fox'), 1);
      expect(c.text, 'fox dog cat');
      expect(replaceNoteText([c], 'o', '0', all: true), 2);
      expect(c.text, 'f0x d0g cat');
      expect(() => replaceNoteText([c], 'zebra', 'x'), throwsA(isA<ExtensionError>()));
    });
  });

  group('reading the calls', () {
    test('tags, trailing text, braces inside strings, several calls', () {
      final calls = parseToolCalls('Sure.\n<tool>{"name":"note.replaceText","args":{"find":"a}b","replacement":"c"}}</tool> and <tool_call>{"name":"note.get","args":{}}</tool_call>');
      expect(calls.map((c) => c.name), ['note.replaceText', 'note.get']);
      expect(calls.first.args['find'], 'a}b');
    });

    test('a bare or fenced call counts, prose and broken calls do not', () {
      expect(parseToolCalls('```json\n{"name":"note.get","args":{}}\n```').single.name, 'note.get');
      expect(parseToolCalls('{"name":"note.get"}').single.name, 'note.get');
      expect(parseToolCalls('The answer is {"x": 1}.'), isEmpty);
      expect(parseToolCalls('<tool>{"name":"note.get", "args": {</tool>').single.error, isNotNull);
    });

    test('a long text with real line breaks in it is read', () {
      final call = parseToolCalls('<tool>{"name":"note.insertText","args":{"text":"# ARMv8\n\n- one\n\t- two \\"quoted\\""}}</tool>');
      expect(call.single.error, isNull);
      expect(call.single.args['text'], '# ARMv8\n\n- one\n\t- two "quoted"');
    });

    test('small slips in a call are taken as meant, and a call that cannot be says what it had', () async {
      final note = _Note('x');
      Future<String> run(String reply, {bool describe = true}) async {
        final call = parseToolCalls(reply).single;
        final tool = agentTools.firstWhere((t) => t.name == call.name);
        tool.describe(call.args);
        return tool.run(note, call.args);
      }

      await run('<tool>{"name":"note.insertText","text":"flat"}</tool>');
      await run('<tool>{"name":"note.insertText","args":{"content":"renamed"}}</tool>');
      await run('<tool>{"name":"note.insertText","args":{"text":["one","two"]}}</tool>');
      expect(note.body.text, 'x\nflat\nrenamed\none\ntwo');
      final tool = agentTools.firstWhere((t) => t.name == 'note.insertText');
      expect(() => tool.describe({'text': 3, 'other': 'a'}), throwsA(isA<ExtensionError>().having((e) => e.message, 'm', allOf(contains('text (int)'), contains('other (text)')))));
    });

    test('the person does not see the calls being written', () {
      expect(visibleAnswer('Let me format that.<tool>{"name":'), 'Let me format that.');
    });
  });

  group('the assistant acting', () {
    late FakeModel model;
    late _Note note;
    late AssistantChat chat;
    late List<String> replies;

    String call(String name, Map<String, Object?> args) => '<tool>{"name":"$name","args":${_json(args)}}</tool>';

    setUp(() {
      note = _Note('Intro\nThe mitochondria is the powerhouse.');
      replies = [];
      model = FakeModel()..respond = (_) => replies.removeAt(0);
      chat = AssistantChat(
        ai: AiService(providers: [model]),
        index: () async => DocumentIndex(chunkText('Page 1', 0, note.body.text)),
        agent: NoteAgent(api: note, copies: () => [scratchCopy(note.body)]),
      );
    });

    /// A model that answers a question and asks to edit of its own accord, then makes [calls], one reply each: every change is asked about.
    (AssistantChat, _ToolModel) ownIdea(List<AiToolReply> calls) {
      final tools = _ToolModel(chars: 48000)..replies = [const AiToolReply('', [AiToolCall('s', 'note_startEditing', {})]), ...calls];
      final chat = AssistantChat(
        ai: AiService(providers: [tools]),
        index: () async => DocumentIndex(chunkText('Page 1', 0, note.body.text)),
        agent: NoteAgent(api: note, copies: () => [scratchCopy(note.body)]),
      );
      return (chat, tools);
    }

    test('what a change would do is shown while the person is asked, and nothing is changed by it', () async {
      final (chat, _) = ownIdea([
        const AiToolReply('', [AiToolCall('a', 'note_replaceText', {'find': 'powerhouse', 'replacement': 'engine'})]),
        const AiToolReply('', [AiToolCall('b', 'note_format', {'target': 'Intro', 'block': 'heading1'})]),
        const AiToolReply('Done.'),
      ]);
      final done = chat.ask('Could this be better?');
      await pumpEventQueue();
      final first = chat.messages.last.steps.single;
      expect(first.state, AgentStepState.asking);
      expect(first.preview!.lines.join('|'), '  Intro|- The mitochondria is the powerhouse.|+ The mitochondria is the engine.');
      expect(note.body.text, contains('powerhouse'), reason: 'looking is not doing');
      chat.decide(AgentChoice.once);
      await pumpEventQueue();
      final second = chat.messages.last.steps.last;
      expect(second.preview!.lines.join('|'), '- Intro|+ # Intro|  The mitochondria is the engine.');
      chat.decide(AgentChoice.deny);
      await done;
      expect(note.body.text, 'Intro\nThe mitochondria is the engine.');
    });

    test('a version is kept before and after each change of the note, and for nothing else', () async {
      final log = <String>[];
      chat = AssistantChat(
        ai: AiService(providers: [model]),
        index: () async => DocumentIndex(chunkText('Page 1', 0, note.body.text)),
        agent: NoteAgent(
          api: note,
          copies: () => [scratchCopy(note.body)],
          beforeChange: (what) async => log.add('before: $what | ${note.body.text.contains('powerhouse') ? 'old' : 'new'}'),
          afterChange: (what) async => log.add('after: $what | ${note.body.text.contains('powerhouse') ? 'old' : 'new'}'),
        ),
      );
      replies = [
        call('note.get', {}),
        call('note.replaceText', {'find': 'powerhouse', 'replacement': 'engine'}),
        call('tasks.add', {'title': 'Read chapter 2'}),
        call('note.setTitle', {'title': ''}),
        'Done.',
      ];
      final done = chat.ask('Fix it');
      for (var i = 0; i < 4; i++) {
        await pumpEventQueue();
        chat.decide(AgentChoice.always);
      }
      await done;
      expect(log, [
        'before: Replace "powerhouse" | old',
        'after: Replace "powerhouse" | new',
      ], reason: 'not for reading, tasks, or a call that failed before it began');
    });

    test('a change that fails half way is compared all the same, once, and the model is told what the tool said', () async {
      final log = <String>[];
      note = _HalfWay('Intro');
      chat = AssistantChat(
        ai: AiService(providers: [model]),
        index: () async => DocumentIndex(chunkText('Page 1', 0, note.body.text)),
        agent: NoteAgent(
          api: note,
          beforeChange: (what) async => log.add('before: ${note.body.text}'),
          afterChange: (what) async {
            log.add('after: ${note.body.text}');
            throw StateError('no version could be kept');
          },
        ),
      );
      replies = [call('note.insertText', {'text': 'half'}), 'It did not work.'];
      await chat.ask('Add half');
      expect(log, ['before: Intro', 'after: Intro\nhalf']);
      expect(chat.messages.last.steps.single.state, AgentStepState.failed);
      expect(chat.messages.last.steps.single.result, 'It stopped half way.');
    });

    test('pages are looked at freely and changed at once when asked, with versions; tasks are asked about, even to look at', () async {
      final log = <String>[];
      chat = AssistantChat(
        ai: AiService(providers: [model]),
        index: () async => DocumentIndex(chunkText('Page 1', 0, note.body.text)),
        agent: NoteAgent(api: note, beforeChange: (what) async => log.add('before: $what'), afterChange: (what) async => log.add('after: $what')),
      );
      replies = [
        call('pages.list', {}),
        call('pages.move', {'page': '3', 'to': 1.0}),
        call('pages.delete', {'page': 2}),
        call('pages.add', {'at': 2}),
        call('pages.delete', {'page': 'x'}),
        call('tasks.list', {'done': false}),
        call('tasks.complete', {'id': 't1'}),
        call('tasks.update', {'id': 't2', 'title': 'Call Sam back', 'due': ''}),
        'Done.',
      ];
      final done = chat.ask('Tidy up the pages');
      await pumpEventQueue();
      expect(chat.messages.last.steps.map((s) => s.state), [AgentStepState.done, AgentStepState.done, AgentStepState.done, AgentStepState.done, AgentStepState.failed, AgentStepState.asking], reason: 'the first to ask about is the list of tasks');
      final seen = <String>[];
      for (var i = 0; i < 3; i++) {
        seen.add(chat.messages.last.steps.last.action.summary);
        chat.decide(AgentChoice.once);
        await pumpEventQueue();
      }
      await done;
      expect(seen, ['Look at your tasks', 'Tick off the task "Buy milk"', 'Change the task "Call Sam"']);
      expect(note.pageNames, ['three', 'new', 'two']);
      expect(note.taskRows, [
        {'id': 't1', 'title': 'Buy milk', 'due': '2026-12-24', 'done': true},
        {'id': 't2', 'title': 'Call Sam back', 'due': null, 'done': true},
      ]);
      expect(log, [
        'before: Move page 3 to page 1',
        'after: Move page 3 to page 1',
        'before: Delete page 2 with everything on it',
        'after: Delete page 2 with everything on it',
        'before: Add a blank page as page 2',
        'after: Add a blank page as page 2',
      ], reason: 'a version for each change of the pages, none for tasks, and none for the page number that was not one');
      expect(chat.messages.last.steps.where((s) => s.state == AgentStepState.failed).length, 1);
    });

    test('tracked changes are settled after the person has seen what would be left', () async {
      note = _Note('Intro\nThe {--old--}{++new++} word and {++an addition++}.');
      final (chat, _) = ownIdea([
        const AiToolReply('', [AiToolCall('a', 'note_resolveChanges', {'accept': false})]),
        const AiToolReply('', [AiToolCall('b', 'note_resolveChanges', {'accept': true})]),
        const AiToolReply('Done.'),
      ]);
      // (the group of the tool is not open: a call by its name is done all the same)
      final done = chat.ask('What do the suggestions say?');
      await pumpEventQueue();
      final first = chat.messages.last.steps.last;
      expect(first.action.summary, 'Reject all tracked changes');
      expect(first.preview!.lines.join('|'), '  Intro|- The {--old--}{++new++} word and {++an addition++}.|+ The old word and .');
      chat.decide(AgentChoice.once);
      await pumpEventQueue();
      await done;
      expect(note.body.text, 'Intro\nThe old word and .');
      // (nothing is left to settle the second time)
      expect(chat.messages.last.steps.last.state, AgentStepState.failed);
    });

    test('a change that cannot be done is not asked about', () async {
      replies = [call('note.replaceText', {'find': 'not in the note', 'replacement': 'x'}), 'Could not.'];
      await chat.ask('Reword');
      expect(chat.messages.last.steps.single.state, AgentStepState.failed);
      expect(chat.messages.last.steps.single.result, contains('not in the note'));
    });

    test('a change the person asked for is made at once, and the model is told what came of it', () async {
      replies = [call('note.format', {'target': 'Intro', 'block': 'heading1'}), 'Made it a heading.'];
      await chat.ask('Make Intro a heading');
      final step = chat.messages.last.steps.single;
      expect(step.state, AgentStepState.done);
      expect(step.action.summary, contains('Intro'));
      expect((step.change!.kind, step.change!.words), (StepChangeKind.formatted, 'Intro'));
      expect(note.body.text, startsWith('# Intro'));
      expect(chat.messages.last.text, 'Made it a heading.');
      expect(model.prompts.first.system, contains('note.format'));
      expect(model.prompts.first.user, contains('Request: Make Intro a heading'));
      expect(model.prompts.last.user, contains('Done: formatted'));
      expect(model.prompts.last.history.first.text, contains('Request:'));
    });

    test('"allow for this chat" is asked only once; a new conversation asks again', () async {
      replies = [
        call('tasks.add', {'title': 'Cells'}),
        call('tasks.add', {'title': 'Engines'}),
        'Both done.',
      ];
      final done = chat.ask('Add two tasks');
      await pumpEventQueue();
      chat.decide(AgentChoice.always);
      await done;
      expect(note.tasks, ['Cells|null', 'Engines|null']);
      expect(chat.messages.last.steps.map((s) => s.state), [AgentStepState.done, AgentStepState.done]);
      chat.clear();
      replies = [call('tasks.add', {'title': 'Again'}), 'ok'];
      final again = chat.ask('Add a task');
      await pumpEventQueue();
      expect(chat.messages.last.steps.single.state, AgentStepState.asking);
      chat.decide(AgentChoice.deny);
      await again;
      expect(note.tasks, hasLength(2));
    });

    test('a refusal changes nothing and the model is told not to go on', () async {
      replies = [call('tasks.add', {'title': 'Read'}), 'I did not add it.'];
      final done = chat.ask('Add a task');
      await pumpEventQueue();
      chat.decide(AgentChoice.deny);
      await done;
      expect(note.tasks, isEmpty);
      expect(chat.messages.last.steps.single.state, AgentStepState.refused);
      expect(model.prompts.last.user, contains('did not allow'));
    });

    test('reading needs no asking; a failed call is reported to the model, which may try again', () async {
      replies = [
        call('note.get', {}),
        call('note.format', {'target': 'nonsense text', 'bold': true}),
        call('note.format', {'target': 'powerhouse', 'bold': true}),
        'Bolded.',
      ];
      await chat.ask('Bold the powerhouse');
      final steps = chat.messages.last.steps;
      expect(steps.map((s) => s.state), [AgentStepState.done, AgentStepState.failed, AgentStepState.done]);
      expect(steps[1].result, contains('not in the note'));
      expect(note.body.text, contains('**powerhouse**'));
    });

    test('a bad call, an unknown tool and a repeated call are answered without asking', () async {
      replies = [
        '<tool>{"name":"note.format","args":{"target":"Intro"}}</tool>',
        call('network.fetch', {'url': 'https://example.com'}),
        'Could not.',
        'It could not be done.',
      ];
      await chat.ask('Fix things');
      expect(chat.messages.last.steps.map((s) => s.state), [AgentStepState.failed, AgentStepState.failed], reason: 'what went wrong is shown');
      expect(chat.messages.last.steps.first.result, contains('Say what to change'));
      expect(model.prompts[2].user, contains('there is no tool "network.fetch"'));
      expect(chat.messages.last.text, 'It could not be done.');
      expect(model.prompts[1].user, contains('Say what to change'));
    });

    test('what the model took out again it may put in once more', () async {
      final add = call('note.insertText', {'text': 'A new line about cells'}), out = call('note.deleteText', {'text': 'A new line about cells'});
      replies = [add, out, add, add, 'Added a line.'];
      await chat.ask('Add a line about cells to the note');
      expect('A new line about cells'.allMatches(note.body.text), hasLength(1));
      expect(chat.messages.last.text, 'Added a line.');
    });

    test('a model that never stops is stopped, and stop() answers a question that is open with no', () async {
      model.respond = (_) => call('note.get', {'again': DateTime.now().microsecondsSinceEpoch});
      await chat.ask('Fix the loop');
      expect(chat.messages.last.text, contains('stopped after'));

      replies = [call('tasks.add', {'title': 'X'}), 'unreachable'];
      model.respond = (_) => replies.removeAt(0);
      final done = chat.ask('Add a task');
      await pumpEventQueue();
      chat.stop();
      await done;
      expect(note.tasks, isEmpty);
      expect(chat.busy, isFalse);
    });

    group('with a service that takes tools', () {
      late _ToolModel tools;

      setUp(() {
        tools = _ToolModel();
        chat = AssistantChat(
          ai: AiService(providers: [tools]),
          index: () async => DocumentIndex(chunkText('Page 1', 0, note.body.text)),
          agent: NoteAgent(api: note),
        );
      });

      test('the tools go with the request, the answers to the calls come back under their ids, no text protocol is used', () async {
        tools.replies = [
          const AiToolReply('', [AiToolCall('id1', 'note_insertText', {'text': '# Greek\n\nhistory'}), AiToolCall('id2', 'note_setTitle', {'title': 'Greece'})]),
          const AiToolReply('Added it and renamed the note.'),
        ];
        await chat.ask('Add a summary of Greek history');
        expect(note.body.text, endsWith('# Greek\n\nhistory'));
        expect(note.title, 'Greece');
        expect(chat.messages.last.text, 'Added it and renamed the note.');
        expect(chat.messages.last.steps.map((s) => s.state), [AgentStepState.done, AgentStepState.done]);
        final first = tools.prompts.first;
        expect(first.system, isNot(contains('<tool>')));
        expect(tools.specs.first.map((t) => t.name), containsAll(['note_get', 'note_pages', 'note_find', 'note_insertText', 'note_replaceText', 'note_setTitle', 'tasks_add', 'tools_more']));
        // (the tools of the groups are named in the instructions, and come when a group is asked for)
        expect(tools.specs.first.map((t) => t.name), isNot(anyOf(contains('clipboard_write'), contains('note_format'))));
        expect(first.system, contains('planner: '));
        expect(tools.specs.first.firstWhere((t) => t.name == 'note_insertText').parameters!['required'], ['text']);
        final second = tools.prompts.last;
        expect(second.user, isEmpty);
        expect(second.history.where((t) => t.calls.isNotEmpty).single.calls.map((c) => c.id), ['id1', 'id2']);
        expect(second.history.where((t) => t.resultOf != null).map((t) => t.resultOf), ['id1', 'id2']);
      });

      test('a call that is broken or has no such tool is answered under its id too', () async {
        tools.replies = [
          const AiToolReply('', [AiToolCall('a', 'note_insertText', {}, error: 'The arguments were not a JSON object.'), AiToolCall('b', 'web_search', {'q': 'x'})]),
          const AiToolReply('Could not.'),
        ];
        await chat.ask('Fix things');
        expect(chat.messages.last.steps.map((s) => s.state), [AgentStepState.failed, AgentStepState.failed]);
        final answers = tools.prompts.last.history.where((t) => t.resultOf != null).toList();
        expect(answers.map((t) => t.resultOf), ['a', 'b']);
        expect(answers.first.text, contains('not a JSON object'));
        expect(answers.last.text, contains('no tool'));
      });

      test('a service that takes no tools gets the calls as text instead, and is not asked with tools again', () async {
        tools.refuse = true;
        tools.replies = [AiToolReply('<tool>{"name":"note.setTitle","args":{"title":"Text"}}</tool>'), const AiToolReply('Retitled.')];
        await chat.ask('Retitle it');
        expect(note.title, 'Text');
        expect(tools.prompts.first.system, contains('<tool>'));
        expect(tools.specs.length, 1, reason: 'only the one refused request had tools');
      });
    });

    test('a group of tools is opened by asking for it or by calling one of its tools by name', () async {
      // the instructions name every tool, but explain only those at hand
      final system = agentSystem([for (final t in agentTools) if (agentGroupOf(t.name) == null) t], more: agentMoreTools({}));
      expect(system, contains('pages.add'));
      expect(system, isNot(contains('pages.add {')));
      expect(system.length, lessThan(agentSystem(agentTools).length * 0.7));
      replies = [call('tools.more', {'group': 'layout'}), call('pages.list', {}), 'There is one page.'];
      await chat.ask('Add pages if there are few');
      expect(chat.messages.last.steps.map((s) => s.state), [AgentStepState.done, AgentStepState.done]);
      expect(model.prompts[1].user, contains('pages.add {'), reason: 'how to use the tools of the group is told');
      expect(model.prompts[1].system, contains('- pages.list'), reason: 'and they stay at hand');
      expect(model.prompts[1].system, isNot(contains('- layout:')));
    });

    test('the note is read by pages and searched without asking', () async {
      note = _Note('Intro\n\nThe mitochondria is the powerhouse.\n\nThe nucleus keeps the DNA.');
      replies = [call('note.pages', {'from': 1}), call('note.find', {'query': 'nucleus'}), 'Found it.'];
      await chat.ask('Add where the DNA is');
      expect(chat.messages.last.steps.map((s) => s.state), [AgentStepState.done, AgentStepState.done]);
      final results = model.prompts.map((p) => p.user).join('\n');
      expect(results, contains('note.pages: [Page 1]'));
      expect(results, contains('note.find: [Page 1]'));
    });

    group('answering a question with a model that takes tools', () {
      late _ToolModel tools;
      setUp(() {
        tools = _ToolModel(chars: 48000);
        chat = AssistantChat(
          ai: AiService(providers: [tools]),
          index: () async => DocumentIndex(chunkText('Page 1', 0, note.body.text)),
          agent: NoteAgent(api: note, copies: () => [scratchCopy(note.body)]),
        );
      });

      test('it may read more of the note, but nothing is asked and nothing changed', () async {
        tools.replies = [
          const AiToolReply('', [AiToolCall('a', 'note_pages', {'from': 1}), AiToolCall('b', 'note_setTitle', {'title': 'X'})]),
          const AiToolReply('It is the powerhouse (p. 1).'),
        ];
        await chat.ask('What is the mitochondria?');
        expect(chat.messages.last.text, 'It is the powerhouse (p. 1).');
        expect(chat.messages.last.steps.map((s) => s.state), [AgentStepState.done, AgentStepState.failed]);
        expect(note.title, isNot('X'));
        final names = tools.specs.first.map((t) => t.name).toSet();
        expect(names, containsAll(['note_pages', 'note_find', 'note_get', 'pdf_read']));
        expect(names.intersection({'note_setTitle', 'note_insertText', 'tasks_add', 'notes_search', 'tools_more'}), isEmpty);
        expect(tools.prompts.first.user, contains('Question: What is the mitochondria?'));
        expect(tools.prompts.last.history.where((t) => t.resultOf == 'a').single.text, contains('powerhouse'));
        expect(tools.prompts.last.history.where((t) => t.resultOf == 'b').single.text, contains('only reading'));
      });

      test('a service that takes no tools answers from the passages as before', () async {
        tools.refuse = true;
        tools.replies = [const AiToolReply('It is the powerhouse.')];
        await chat.ask('What is it?');
        expect(chat.messages.last.text, 'It is the powerhouse.');
        expect(tools.prompts.single.system, contains('<tool>'));
      });
    });

    test('only answering: the model gets no tools and nothing is asked', () async {
      chat.mayEdit = false;
      replies = ['It is the powerhouse.'];
      await chat.ask('What is it?');
      expect(model.prompts.single.system, isNot(contains('note.format')));
      expect(chat.messages.last.steps, isEmpty);
    });
  });
}

String _json(Map<String, Object?> m) => '{${m.entries.map((e) => '"${e.key}":${e.value is String ? '"${e.value}"' : e.value}').join(',')}}';

/// A model that takes tools with the request: answers with [replies], one for each request.
class _ToolModel extends FakeModel implements ToolCalling {
  _ToolModel({this.chars = 3000});
  final int chars;
  @override
  int get contextChars => chars;
  List<AiToolReply> replies = [];
  final specs = <List<AiToolSpec>>[];
  bool refuse = false;

  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    specs.add(tools);
    if (refuse) throw ToolsNotSupported('this model does not support tools');
    prompts.add(prompt);
    return replies.removeAt(0);
  }

  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    prompts.add(prompt);
    return replies.removeAt(0).text;
  }
}
