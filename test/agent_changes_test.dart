import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/agent_changes.dart';
import 'package:notes/editor/rich_text_controller.dart';
import 'package:notes/models/rich_text.dart';

const _start = 'Alpha stays. Beta is old. Gamma stays.';

RichInlineTextController _text(String words) => RichInlineTextController()..text = words;

/// One step of the assistant that replaces [find] with [put] in [c].
void _step(AgentChanges changes, RichInlineTextController c, String find, String put, {String summary = 'step'}) {
  changes.begin([c]);
  final at = c.text.indexOf(find);
  c.replaceRanges([(start: at, end: at + find.length, text: put)]);
  changes.record(summary, [c]);
}

AgentTextChange _only(AgentChanges changes) => changes.open.single as AgentTextChange;

void _type(RichInlineTextController c, String words) => c.value = TextEditingValue(text: words);

void main() {
  test('a reworded sentence is one place, with the sentence before and after', () {
    final changes = AgentChanges(), c = _text(_start);
    _step(changes, c, 'old', 'new');
    final change = _only(changes);
    expect((change.before, change.after, change.kind), ('Beta is old.', 'Beta is new.', AgentChangeKind.reworded));
    expect(c.text.substring(change.start, change.end), 'Beta is new.');
  });

  test('typing before and after does not move it off its words; undo leaves the typing', () {
    final changes = AgentChanges(), c = _text(_start);
    _step(changes, c, 'old', 'new');
    _type(c, 'First. ${c.text}');
    _type(c, '${c.text} Last.');
    expect(_only(changes).intact, isTrue);
    expect(changes.undo(changes.open.single), AgentUndo.done);
    expect(c.text, 'First. $_start Last.');
    expect(changes.isEmpty, isTrue);
  });

  test('typed into since: nothing is taken back', () {
    final changes = AgentChanges(), c = _text(_start);
    _step(changes, c, 'old', 'new');
    _type(c, c.text.replaceFirst('is new', 'is very new'));
    expect(changes.undo(changes.open.single), AgentUndo.changed);
    expect(c.text, 'Alpha stays. Beta is very new. Gamma stays.');
    expect(changes.open, hasLength(1));
  });

  test('added and removed text are taken back exactly', () {
    final changes = AgentChanges(), c = _text('One.');
    _step(changes, c, 'One.', 'One.\n\nTwo.');
    expect((_only(changes).kind, _only(changes).before), (AgentChangeKind.added, ''));
    _type(c, '${c.text} Mine.');
    expect(changes.undo(changes.open.single), AgentUndo.done);
    expect(c.text, 'One. Mine.');

    final d = _text('Keep me.\nDrop me.\nAnd me.');
    _step(changes, d, 'Drop me.\n', '');
    expect(_only(changes).kind, AgentChangeKind.removed);
    changes.undo(changes.open.single);
    expect(d.text, 'Keep me.\nDrop me.\nAnd me.');
  });

  test('formatting alone is a change, and undo takes the formatting off', () {
    final changes = AgentChanges(), c = _text(_start);
    changes.begin([c]);
    c.attributes.add(TextSpanAttribute(start: 13, end: 17, type: AttributeType.bold));
    changes.record('bold', [c]);
    expect(_only(changes).kind, AgentChangeKind.formatted);
    expect(changes.undo(changes.open.single), AgentUndo.done);
    expect(c.attributes, isEmpty);
    expect(c.text, _start);
  });

  test('a later step on an open change keeps the oldest words; one that gives them back drops the mark', () {
    final changes = AgentChanges(), c = _text(_start);
    _step(changes, c, 'old', 'new');
    _step(changes, c, 'new', 'newest', summary: 'again');
    expect((_only(changes).before, _only(changes).after), ('Beta is old.', 'Beta is newest.'));
    expect(_only(changes).steps, {'step', 'again'});
    _step(changes, c, 'newest', 'old');
    expect(changes.isEmpty, isTrue);
  });

  test('a later step elsewhere is a second place; undo of one and of all', () {
    final changes = AgentChanges(), c = _text(_start);
    _step(changes, c, 'Gamma stays.', 'Gamma goes.');
    _step(changes, c, 'Alpha stays.', 'Alpha, the first letter, stays.');
    expect(changes.open, hasLength(2));
    expect(changes.undo(changes.open.first), AgentUndo.done);
    expect(changes.open, hasLength(1));
    expect(changes.undoAll(), 0);
    expect(c.text, _start);
  });

  test('undo all does what it can and says how many stay', () {
    final changes = AgentChanges(), c = _text(_start);
    _step(changes, c, 'Alpha stays.', 'Alpha moves.');
    _step(changes, c, 'Gamma stays.', 'Gamma goes.');
    _type(c, c.text.replaceFirst('moves', 'moves a lot'));
    expect(changes.undoAll(), 1);
    expect(c.text, 'Alpha moves a lot. Beta is old. Gamma stays.');
  });

  test('the undo of the note takes the mark with it, and its redo brings it back', () async {
    final changes = AgentChanges(), c = _text('One.');
    _step(changes, c, 'One.', 'One.\n\nTwo.');
    _type(c, 'One.');
    await null;
    expect(changes.isEmpty, isTrue);
    _type(c, 'One.\n\nTwo.');
    await null;
    expect(_only(changes).after, '\n\nTwo.');
  });

  test('keep leaves the words and takes the mark', () {
    final changes = AgentChanges(), c = _text(_start);
    _step(changes, c, 'old', 'new');
    changes.keep(changes.open.single);
    expect(changes.isEmpty, isTrue);
    expect(c.text, contains('Beta is new.'));
  });

  test('what is not text: a later change of the same is one with it', () {
    final changes = AgentChanges();
    var title = 'A';
    AgentOtherChange to(String next) {
      final was = title;
      title = next;
      return AgentOtherChange('title $next', kind: AgentChangeKind.title, key: 'title', applied: () => title == next, reverted: () => title == was, revert: () => title = was);
    }

    changes.begin(const []);
    changes.record('title B', const [], others: [to('B')]);
    changes.begin(const []);
    changes.record('title C', const [], others: [to('C')]);
    expect(changes.open, hasLength(1));
    expect(changes.undo(changes.open.single), AgentUndo.done);
    expect(title, 'A');
  });
}
