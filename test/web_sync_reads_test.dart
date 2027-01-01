// In a browser a file is loaded when it is first wanted, and a read that cannot wait for that throws. So each place that reads a
// file at once is listed here, with why it finds the file there.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _known = {
  'lib/data/audio_repository.dart': 1, // not in a browser
  'lib/editor/canvas_arrange_ops.dart': 1, // a picture of the open note: the editor holds them loaded
  'lib/pdf/pdf_forms.dart': 1, // not in a browser
  'lib/web/web_files_web.dart': 1, // writes out a changed file, which is loaded
  'packages/notation_content/lib/collab/replica.dart': 1, // a picture that is not loaded is held back and sent later
};

void main() {
  test('no new place reads a file at once', () {
    final read = RegExp(r'\.(readAsBytesSync|readAsStringSync|readAsLinesSync|openSync|copySync|renameSync)\(');
    final found = <String, int>{};
    for (final root in ['lib', 'packages/notation_content/lib']) {
      for (final e in Directory(root).listSync(recursive: true)) {
        final path = e.path.replaceAll(r'\', '/');
        if (e is! File || !path.endsWith('.dart') || path == 'lib/web/lazy_file_system.dart') continue;
        final n = [for (final line in e.readAsLinesSync()) if (!line.trimLeft().startsWith('//') && read.hasMatch(line)) line].length;
        if (n > 0) found[path] = n;
      }
    }
    expect(found, _known, reason: 'Read with await where you can. Else make sure the file is loaded (holdWebFiles, ensureWebFile) and list it here.');
  });
}
