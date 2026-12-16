import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/export/backup_seal.dart';
import 'package:path/path.dart' as p;

import '../support/temp_dir.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('backup_seal');
  });

  tearDown(() => deleteTree(dir));

  Future<File> sealBytes(String name, Uint8List payload, {String passphrase = 'correct horse', int chunk = 256, int iterations = 1000}) async {
    final file = File(p.join(dir.path, name));
    final writer = await BackupSeal.create(file, passphrase, iterations: iterations, chunk: chunk);
    // Write in uneven slices to exercise buffering and chunk boundary handling.
    var offset = 0;
    var step = 37;
    while (offset < payload.length) {
      final end = (offset + step).clamp(0, payload.length);
      await writer.write(Uint8List.sublistView(payload, offset, end));
      offset = end;
      step = (step + 53) % 197 + 1;
    }
    await writer.close();
    return file;
  }

  List<int> chunkOffsets(Uint8List raw) {
    final offsets = <int>[];
    var at = 33; // 8 magic + 1 kind + 4 iterations + 16 salt + 4 chunk
    while (at < raw.length) {
      offsets.add(at);
      final field = ByteData.sublistView(raw, at, at + 4).getUint32(0);
      at += 4 + (field & 0x7fffffff);
    }
    expect(at, raw.length);
    return offsets;
  }

  test('round-trips empty, exact-chunk, and multi-chunk streams', () async {
    for (final (label, size) in [('empty', 0), ('exact', 256 * 3), ('multi', 256 * 4 + 73)]) {
      final plain = Uint8List.fromList(List.generate(size, (i) => (i * 31 + 7) & 0xff));
      final sealed = await sealBytes('$label.seal', plain, chunk: 256);
      final head = await sealed.openRead(0, 16).fold<List<int>>([], (a, b) => a..addAll(b));
      expect(BackupSeal.isSealed(head), isTrue, reason: label);

      final out = File(p.join(dir.path, '$label.out'));
      await BackupSeal.open(sealed, out, 'correct horse');
      expect(await out.readAsBytes(), plain, reason: label);
    }
  });

  test('wrong passphrase throws wrongPassphrase and leaves no target file', () async {
    final plain = Uint8List.fromList(List.generate(600, (i) => i & 0xff));
    final sealed = await sealBytes('wrong.seal', plain, chunk: 256);
    final out = File(p.join(dir.path, 'wrong.out'));

    await expectLater(
      BackupSeal.open(sealed, out, 'wrong passphrase'),
      throwsA(isA<BackupException>().having((e) => e.problem, 'problem', BackupProblem.wrongPassphrase)),
    );
    expect(await out.exists(), isFalse);
  });

  test('tampered chunk throws damaged (later chunk) or wrongPassphrase (chunk 0) and leaves no target file', () async {
    final plain = Uint8List.fromList(List.generate(900, (i) => (i * 13) & 0xff));
    final sealed = await sealBytes('tamper.seal', plain, chunk: 256);
    final raw = await sealed.readAsBytes();
    final offsets = chunkOffsets(raw);
    expect(offsets.length, greaterThanOrEqualTo(3));

    // Tamper later chunk
    final later = Uint8List.fromList(raw);
    later[offsets[2] + 4 + 24 + 5] ^= 0xff;
    final laterFile = File(p.join(dir.path, 'later.seal'))..writeAsBytesSync(later);
    final laterOut = File(p.join(dir.path, 'later.out'));
    await expectLater(
      BackupSeal.open(laterFile, laterOut, 'correct horse'),
      throwsA(isA<BackupException>().having((e) => e.problem, 'problem', BackupProblem.damaged)),
    );
    expect(await laterOut.exists(), isFalse);

    // Tamper first chunk
    final first = Uint8List.fromList(raw);
    first[offsets[0] + 4 + 24 + 5] ^= 0xff;
    final firstFile = File(p.join(dir.path, 'first.seal'))..writeAsBytesSync(first);
    final firstOut = File(p.join(dir.path, 'first.out'));
    await expectLater(
      BackupSeal.open(firstFile, firstOut, 'correct horse'),
      throwsA(isA<BackupException>().having((e) => e.problem, 'problem', BackupProblem.wrongPassphrase)),
    );
    expect(await firstOut.exists(), isFalse);
  });

  test('truncated stream throws damaged and leaves no target file', () async {
    final plain = Uint8List.fromList(List.generate(800, (i) => i & 0xff));
    final sealed = await sealBytes('trunc.seal', plain, chunk: 256);
    final raw = await sealed.readAsBytes();
    final offsets = chunkOffsets(raw);
    expect(offsets.length, greaterThanOrEqualTo(3));

    for (final (label, cut) in [
      ('mid-chunk', raw.length - 5),
      ('missing-last-chunk', offsets.last),
      ('mid-length-prefix', offsets[1] + 2),
    ]) {
      final cutFile = File(p.join(dir.path, '$label.seal'))..writeAsBytesSync(raw.sublist(0, cut));
      final out = File(p.join(dir.path, '$label.out'));
      await expectLater(
        BackupSeal.open(cutFile, out, 'correct horse'),
        throwsA(isA<BackupException>().having((e) => e.problem, label, BackupProblem.damaged)),
      );
      expect(await out.exists(), isFalse, reason: label);
    }
  });

  test('trailing bytes after last chunk throw damaged and leave no target file', () async {
    final plain = Uint8List.fromList(List.generate(400, (i) => i & 0xff));
    final sealed = await sealBytes('trailing.seal', plain, chunk: 256);
    final raw = await sealed.readAsBytes();
    final withTrailing = File(p.join(dir.path, 'with_trailing.seal'))..writeAsBytesSync([...raw, 0x01, 0x02, 0x03]);
    final out = File(p.join(dir.path, 'trailing.out'));

    await expectLater(
      BackupSeal.open(withTrailing, out, 'correct horse'),
      throwsA(isA<BackupException>().having((e) => e.problem, 'problem', BackupProblem.damaged)),
    );
    expect(await out.exists(), isFalse);
  });
}
