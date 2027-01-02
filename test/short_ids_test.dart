import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/short_ids.dart';

void main() {
  const a = 'myd2yu6u-a255fd0951f7456e', b = '3f2b1c44-9a1d-4c0e-8f11-0123456789ab';

  test('the model is given short names, and the app gets the real ids back', () {
    final ids = ShortIds();
    final p = ids.prompt(AiPrompt(system: 'Open: $a', user: '"Cells" (id $b), again $a', history: [
      AiTurn(false, '', calls: [AiToolCall('1', 'notes_read', const {'id': b, 'text': 'see $a'})]),
      const AiTurn(true, 'Title: $b', resultOf: '1'),
    ]));
    expect(p.system, 'Open: id1');
    expect(p.user, '"Cells" (id id2), again id1');
    expect(p.history.first.calls.single.args, {'id': 'id2', 'text': 'see $a'});
    expect(p.history.last.text, 'Title: id2');
    expect(ids.args(const {'id': 'id2', 'ids': ['id1', 'x'], 'text': 'id1', 'page': 3}), {'id': b, 'ids': [a, 'x'], 'text': 'id1', 'page': 3});
    expect(ids.restore('Done (id id1), not id7 or myid1.'), 'Done (id $a), not id7 or myid1.');
    // (the same names in the next request)
    expect(ids.shorten('$a $b'), 'id1 id2');
  });

  test('what is no id stays', () {
    final ids = ShortIds();
    for (final t in const ['2026-12-24T09:30', 'well-known', 'https://a.example/page-1', 'deadbeef-12']) {
      expect(ids.shorten(t), t);
    }
    expect(ids.args(const {'id': 'id1'}), {'id': 'id1'});
  });

  test('ids a model writes beside names are not shown', () {
    const a = 'mydcs8n4-9d4c925f6232a74e', b = 'mybxz5c4-184a3fbfe3159f2c';
    expect(ShortIds.hide('Two notes: "Cell biology" ($a) and "Old draft" (id $b).'), 'Two notes: "Cell biology" and "Old draft".');
    expect(ShortIds.hide('- Old draft (ID: `$b`)\n- Cells, id $a\n- Third'), '- Old draft\n- Cells\n- Third');
    expect(ShortIds.hide('Call 079-1234567 (room 12), see [Page 1].'), 'Call 079-1234567 (room 12), see [Page 1].');
  });
}
