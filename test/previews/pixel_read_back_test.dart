import 'package:flutter_test/flutter_test.dart';
import 'package:notes/previews/note_preview.dart';

void main() {
  // (the check that keeps pictures of notes out of browsers that make up the pixels a page reads: where pixels are read back true,
  // as here, it must say so, or no browser would get pictures)
  test('pixels read back true are recognised', () async {
    expect(await NotePreviews.pixelsReadBackTrue(), isTrue);
  });
}
