import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/cloud_folder.dart';

Uint8List _bytes(List<int> l) => Uint8List.fromList(l);

/// What moving a file has to do, whatever the service: a rename, a move into new nested directories, a replaced target, a source
/// that is not there (no error, and nothing at the target is touched), and a move to the top of the folder.
Future<void> moveContract(CloudFolder f) async {
  await f.write('m/one', _bytes([1]));
  await f.move('m/one', 'm/renamed');
  expect(await f.read('m/one'), isNull);
  expect(await f.read('m/renamed'), _bytes([1]));
  expect(await f.list('m'), ['renamed']);
  await f.move('m/renamed', 'x/y/z/deep file');
  expect(await f.read('x/y/z/deep file'), _bytes([1]));
  expect(await f.read('m/renamed'), isNull);
  expect(await f.list('m'), isEmpty);
  expect(await f.list('x/y/z'), ['deep file']);
  await f.write('t/target', _bytes([9, 9]));
  await f.move('x/y/z/deep file', 't/target'); // replaced
  expect(await f.read('t/target'), _bytes([1]));
  expect(await f.list('t'), ['target']);
  expect(await f.list('x/y/z'), isEmpty);
  await f.move('gone/none', 'q/none'); // not there: nothing happens
  expect(await f.read('q/none'), isNull);
  await f.move('gone/none', 't/target');
  expect(await f.read('t/target'), _bytes([1]), reason: 'a move of nothing leaves the target alone');
  await f.move('t/target', 'top.bin');
  expect(await f.read('top.bin'), _bytes([1]));
  expect(await f.read('t/target'), isNull);
  await f.move('top.bin', 'top.bin'); // onto itself: nothing
  expect(await f.read('top.bin'), _bytes([1]));
  await f.delete('top.bin');
}

/// Moving a directory with what is below it (every service but a bare listing of keys does it in one request).
Future<void> moveDirContract(CloudFolder f) async {
  await f.write('d/a/1', _bytes([1]));
  await f.write('d/a/2', _bytes([2]));
  await f.write('d/b', _bytes([3]));
  await f.move('d/a', 'd/c');
  expect(await f.read('d/c/1'), _bytes([1]));
  expect(await f.read('d/c/2'), _bytes([2]));
  expect(await f.read('d/a/1'), isNull);
  expect((await f.list('d/c')).toSet(), {'1', '2'});
  expect(await f.read('d/b'), _bytes([3]));
  await f.write('d/c/3', _bytes([4])); // the directory under its new name is a directory like any other
  expect((await f.list('d/c')).toSet(), {'1', '2', '3'});
  await f.write('d/a/new', _bytes([5])); // and its old name is free again
  expect(await f.list('d/a'), ['new']);
}
