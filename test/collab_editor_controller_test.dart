import 'package:flutter_test/flutter_test.dart';
import 'package:notes/screens/collab_editor_controller.dart';

void main() {
  test('what was told to the others is plain state; changed tells what shows the session', () {
    final c = CollabEditorController();
    var told = 0;
    c.addListener(() => told++);
    expect(c.session, isNull);
    expect(c.announcedPeople, 0);
    expect(c.announcedPage, isNull);
    expect(c.readingHere, (true, false, false));
    c.announcedPeople = 2;
    c.announcedPage = 3;
    c.announcedSheet = 1;
    c.readingHere = (false, true, false);
    expect(told, 0);
    c.changed();
    c.changed();
    expect(told, 2);
    expect(c.version, 2);
    c.dispose();
  });
}
