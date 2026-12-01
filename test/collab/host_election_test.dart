import 'package:flutter_test/flutter_test.dart';
import 'package:notes/collab/host_election.dart';

void main() {
  test('the lowest id hosts, whoever asks', () {
    expect(electHost('b', ['c', 'a']), 'a');
    expect(electHost('a', ['c', 'b']), 'a');
    expect(electHost('c', ['b', 'a']), 'a');
  });

  test('everyone gets the same answer from the same set, in any order', () {
    final ids = ['0f', '9a', '3c', 'e1'];
    final answers = {for (final me in ids) electHost(me, ids.where((i) => i != me).toList().reversed)};
    expect(answers, {'0f'});
  });

  test('alone with the note there is nothing to decide', () {
    expect(electHost('a', const []), isNull);
  });

  test('the list given is left as it was', () {
    final others = ['z', 'y'];
    electHost('m', others);
    expect(others, ['z', 'y']);
  });
}
