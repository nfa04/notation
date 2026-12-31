import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/core/field_merge.dart';

typedef V = ({String value, int hlc});

/// Two versions of one document are put together field by field, the same way on every device.
void main() {
  const shape = DocumentShape(lists: {'parts'}, sets: {'plans'});

  Map<String, Object?> content(String value) => (jsonDecode(value) as Map).cast<String, Object?>()..remove(clocksMember);
  Map<String, Object?> part(String id, [String name = 'n']) => {'id': id, 'name': name};
  final V base = (value: jsonEncode({'folder': 'f', 'term': 'one', 'teacher': 't', 'parts': [part('a'), part('b')]}), hlc: 100);

  /// This version of the app: [from] with [change] made to it.
  V edit(V from, int hlc, void Function(Map<String, Object?> c) change) {
    final c = content(from.value);
    change(c);
    return (value: stampDocument(shape, from.value, from.hlc, jsonEncode(c), hlc), hlc: hlc);
  }

  /// A version from before the clocks: it writes the value anew, without them.
  V oldEdit(V from, int hlc, void Function(Map<String, Object?> c) change) {
    final c = content(from.value);
    change(c);
    return (value: jsonEncode(c), hlc: hlc);
  }

  /// What [mine] is after taking in [theirs], as the sync does it.
  V take(V mine, V theirs) => mergeDocuments(shape, mine.value, mine.hlc, theirs.value, theirs.hlc) ?? (theirs.hlc > mine.hlc ? theirs : mine);

  /// A version from before the clocks takes the later one as a whole, and passes it on as it is.
  V oldTake(V mine, V theirs) => theirs.hlc > mine.hlc ? theirs : mine;

  const orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]];

  /// Every order of taking [versions] in gives the same.
  Map<String, Object?> anyOrder(List<V> versions) {
    final out = {
      for (final o in orders) canonicalJson(content(take(take(versions[o[0]], versions[o[1]]), versions[o[2]]).value)),
    };
    expect(out, hasLength(1));
    return (jsonDecode(out.single) as Map).cast<String, Object?>();
  }

  List<String> ids(Map<String, Object?> c) => [for (final p in c['parts'] as List) (p as Map)['id'] as String];

  test('edits of different fields and items are all kept, in any order', () {
    final long = edit(base, 150, (c) => c['teacher'] = 'other'); // (offline since)
    final one = edit(base, 500, (c) => c['term'] = 'two');
    final two = edit(base, 510, (c) => c['parts'] = [...c['parts'] as List, part('c')]);
    final out = anyOrder([long, one, two]);
    expect(out['teacher'], 'other');
    expect(out['term'], 'two');
    expect(ids(out), ['a', 'b', 'c']);
  });

  test('a removed item stays removed against a copy that still has it', () {
    final without = edit(base, 200, (c) => c['parts'] = [part('b')]);
    final other = edit(base, 300, (c) => c['term'] = 'two');
    expect(ids(anyOrder([without, other, base])), ['b']);
    final empty = edit(without, 400, (c) => c['parts'] = <Object?>[]);
    expect(anyOrder([empty, other, base])['parts'], isNull);
  });

  test('a version from before the clocks, one that relays and one far behind', () {
    final mine = edit(base, 500, (c) => c['term'] = 'mine');
    final theirs = oldEdit(base, 400, (c) => c['teacher'] = 'old build');
    final far = edit(base, 120, (c) => c['parts'] = [...c['parts'] as List, part('c')]);
    final out = anyOrder([mine, theirs, far]);
    // (my later field survives their later-written whole, theirs survives my older copy of the field)
    expect(out['term'], 'mine');
    expect(out['teacher'], 'old build');
    // (what only passes a value on changes nothing)
    final relayed = oldTake(base, mine);
    expect(relayed, mine);
    expect(take(mine, relayed), mine);
  });

  test('a build that keeps members it does not know, but edits, counts as a whole', () {
    final mine = edit(base, 500, (c) => c['term'] = 'mine');
    final kept = (jsonDecode(mine.value) as Map)..['teacher'] = 'kept build';
    final V theirs = (value: jsonEncode(kept), hlc: 600);
    final out = content(take(edit(mine, 550, (c) => c['folder'] = 'g'), theirs).value);
    // (their value is as of 600 in every field: my edit at 550 is older)
    expect(out['folder'], 'f');
    expect(out['teacher'], 'kept build');
  });

  test('damaged or unknown clocks count as none', () {
    for (final c in [1, 'x', {'b': 'no'}, {'b': 1, 'f': {'term': 'x'}, 'o': <String, int>{}, 'h': 'y'}]) {
      final V theirs = (value: jsonEncode({...content(base.value), 'term': 'two', clocksMember: c}), hlc: 300);
      expect(content(take(base, theirs).value)['term'], 'two', reason: '$c');
    }
    expect(take(base, (value: 'not json', hlc: 300)).value, 'not json');
  });

  test('members of a newer version survive', () {
    final newer = edit(base, 200, (c) => c['colour'] = {'z': 1, 'a': 2});
    final mine = edit(base, 300, (c) => c['term'] = 'two');
    expect(content(take(mine, newer).value)['colour'], {'z': 1, 'a': 2});
  });

  test('two devices settle on the same bytes and version, and then stay', () {
    var a = edit(base, 200, (c) => c['term'] = 'two');
    var b = edit(base, 210, (c) => c['teacher'] = 'x');
    final first = take(a, b), second = take(b, a);
    expect(first, second);
    expect(first.hlc, greaterThan(210));
    expect(take(first, second), first);
    // (the same content with other clocks: once, and no new version again and again)
    a = edit(base, 200, (c) => c['term'] = 'two');
    b = edit(base, 300, (c) => c['term'] = 'two');
    for (var round = 0; round < 3; round++) {
      (a, b) = (take(a, b), take(b, a));
    }
    expect(a, b);
    expect(take(a, b), a);
    expect(a.hlc, lessThanOrEqualTo(301));
  });

  test('a removed document is taken as a whole, the later one', () {
    final V removed = (value: jsonEncode({'folder': 'f', 'removed': true}), hlc: 300);
    final edited = edit(base, 200, (c) => c['term'] = 'two');
    expect(mergeDocuments(shape, edited.value, edited.hlc, removed.value, removed.hlc), isNull);
    expect(take(edited, removed), removed);
    expect(take(removed, edited), removed);
    expect(stampDocument(shape, edited.value, 200, removed.value, 300), removed.value);
  });

  test('slots are in the order of the week, whichever device added them', () {
    const week = DocumentShape(lists: {'slots'}, order: {'slots': ['day', 'from']});
    Map<String, Object?> slot(String id, int day, int from) => {'id': id, 'day': day, 'from': from};
    final was = jsonEncode({'slots': [slot('b', 3, 600)]});
    final one = stampDocument(week, was, 100, jsonEncode({'slots': [slot('b', 3, 600), slot('c', 5, 480)]}), 200);
    final two = stampDocument(week, was, 100, jsonEncode({'slots': [slot('a', 1, 900), slot('b', 3, 660)]}), 210);
    final out = mergeDocuments(week, one, 200, two, 210)!;
    expect([for (final s in content(out.value)['slots'] as List) (s as Map)['id']], ['a', 'b', 'c']);
    expect(((content(out.value)['slots'] as List)[1] as Map)['from'], 660);
    expect(mergeDocuments(week, two, 210, one, 200), out);
  });

  test('a list whose items have no id is one field', () {
    final V a = (value: jsonEncode({'parts': [{'name': 'x'}]}), hlc: 100);
    final V b = (value: jsonEncode({'parts': [{'name': 'y'}]}), hlc: 200);
    expect(content(take(a, b).value)['parts'], [{'name': 'y'}]);
  });

  test('only so many removals are noted', () {
    var v = (value: jsonEncode({'parts': [for (var i = 0; i < maxRemovals + 50; i++) part('p$i')]}), hlc: 100);
    v = edit(v, 200, (c) => c['parts'] = <Object?>[]);
    expect(((jsonDecode(v.value) as Map)[clocksMember] as Map)['f'], hasLength(maxRemovals));
  });
}
