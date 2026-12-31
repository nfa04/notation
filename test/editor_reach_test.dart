import 'package:flutter_test/flutter_test.dart';

import '../tool/editor_reach.dart';

void main() {
  test('the note editor\'s state shares no more with its parts and adapters than test/editor_reach.txt says', () {
    final found = editorReach(), allowed = readReach();
    for (final e in found.entries) {
      expect([for (final n in e.value) if (!allowed[e.key]!.contains(n)) n], isEmpty, reason: 'new in "${e.key}": see tool/editor_reach.dart');
      expect([for (final n in allowed[e.key]!) if (!e.value.contains(n)) n], isEmpty, reason: 'gone from "${e.key}": run dart run tool/editor_reach.dart');
    }
  });

  test('the lists are of what is there: a comment or a string does not count, what is put into a string does', () {
    expect(code('a(); // _x\n/* _y */ b(\'_z \$_kept \${_also + 1}\');'), allOf(isNot(contains('_x')), isNot(contains('_y')), isNot(contains('_z')), contains('_kept'), contains('_also')));
    expect(editorReach()['field'], containsAll(['_strokesPerPage', '_undoStack', '_tools', '_penDownNote', '_currentActiveStroke']));
  });
}
