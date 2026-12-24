import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/export/backup_seal.dart';
import 'package:notes/lock/lock_crypto.dart';
import 'package:path/path.dart' as p;

import '../support/quick_seal.dart';
import '../support/temp_dir.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('backup_seal');
  });

  tearDown(() => deleteTree(dir));

  Future<File> sealBytes(String name, Uint8List payload, {String passphrase = 'correct horse', int chunk = 256, LockKdf kdf = quickSealKdf}) async {
    final file = File(p.join(dir.path, name));
    final writer = await BackupSeal.create(file, passphrase, kdf: kdf, chunk: chunk);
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
    var at = 33; // 8 magic + 1 kind + 4 cost + 16 salt + 4 chunk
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

  // Two files made outside the app, with libsodium (and Python's PBKDF2): the 150 bytes below, in pieces of 64, passphrase "correct horse".
  final goldenPlain = Uint8List.fromList(List.generate(150, (i) => (i * 31 + 7) & 0xff));
  const golden = {
    // key function 1, 1000 rounds: the form of every backup sealed before Argon2id came. It must open for ever.
    'PBKDF2':
      'TlROQktVUDEBAAAD6AABAgMEBQYHCAkKCwwNDg8AAABAAAAAaAEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAfiqLDymgQzR9vO79Z4eNNo+jUxEy5rl3D0TM6Ui'
      '3GRvf8lBJNC3Yplr8E1P4dAGc71X/Vz9qUOJPGjgnfHysSAjEwUYoxakapqvUZbuPRIQAAAAaAICAgICAgICAgICAgICAgICAgICAgICAnRJ84Dpg2vInEpx'
      '0xpomYZKxU2b1AxsGuik4l8Q7FR2L9nOu4OWwV8GJBNLRZV5/jQC/RKdTVQ8g0k6SwEXTAmxvN6P3bCeD+lXl0kB6ctPgAAAPgMDAwMDAwMDAwMDAwMDAwMD'
      'AwMDAwMDA3ZfmPvc0UuioFWC+vUa3W5zhE5mBbL0g0eQ13oSDeFWD60kdu3V',
    // key function 2, 1 lane, 2 passes, 1 MiB
    'Argon2id':
      'TlROQktVUDECAQIAAQABAgMEBQYHCAkKCwwNDg8AAABAAAAAaAEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBARKIpaOKfg7wD1O2XD9JZzPKHmiL7vgo8U3cxasq'
      'H7KL9iB5B+dAkHAw0bVsSeEdy4G3feBN2Bg6Z4FRF/x76WG8iKrh2c0PHB0TP031LuIIAAAAaAICAgICAgICAgICAgICAgICAgICAgICAnGeSORRBQ262XLB'
      'kg3bbUT65giqRZv4f1BwiTOmO9svZt2aQNIV4exabbDW/ckcmsqceOko+sIfEQdPgrEeWorGX2m3ixBlKlaWPR3rASalgAAAPgMDAwMDAwMDAwMDAwMDAwMD'
      'AwMDAwMDA/A0JXZcr4YjWHRbsrdEEjd2/AOL+XkJrT8RfokHLIwtkEUfVCGu',
  };

  for (final MapEntry(key: name, value: sealed) in golden.entries) {
    test('a backup sealed with $name by other code opens', () async {
      final file = File(p.join(dir.path, 'golden.seal'))..writeAsBytesSync(base64Decode(sealed));
      final out = File(p.join(dir.path, 'golden.out'));
      await BackupSeal.open(file, out, 'correct horse');
      expect(await out.readAsBytes(), goldenPlain);
      await expectLater(
        BackupSeal.open(file, File(p.join(dir.path, 'golden.wrong')), 'wrong'),
        throwsA(isA<BackupException>().having((e) => e.problem, 'problem', BackupProblem.wrongPassphrase)),
      );
    });
  }

  test('a new backup is sealed with Argon2id at 64 MiB and 3 passes unless told otherwise, and opens', () async {
    final file = File(p.join(dir.path, 'standard.seal'));
    final writer = await BackupSeal.create(file, 'correct horse');
    await writer.write(goldenPlain);
    await writer.close();
    expect((await file.readAsBytes()).sublist(8, 13), [2, 1, 3, 0, 64]); // (Argon2id, 1 lane, 3 passes, 64 MiB)
    final out = File(p.join(dir.path, 'standard.out'));
    await BackupSeal.open(file, out, 'correct horse');
    expect(await out.readAsBytes(), goldenPlain);
  });

  test('a header that asks for an unknown key function or an absurd cost is refused before any work, and leaves no target file', () async {
    final raw = base64Decode(golden['Argon2id']!);
    for (final (label, start, problem) in [
      ('unknown function', [3, 1, 2, 0, 1], BackupProblem.unsupported),
      ('no lanes', [2, 0, 2, 0, 1], BackupProblem.damaged),
      ('too many lanes', [2, 9, 2, 0, 1], BackupProblem.damaged),
      ('no passes', [2, 1, 0, 0, 1], BackupProblem.damaged),
      ('255 passes', [2, 1, 255, 0, 1], BackupProblem.damaged),
      ('no memory', [2, 1, 2, 0, 0], BackupProblem.damaged),
      ('64 GiB', [2, 1, 2, 255, 255], BackupProblem.damaged),
      ('no rounds', [1, 0, 0, 0, 0], BackupProblem.damaged),
      ('4 billion rounds', [1, 255, 255, 255, 255], BackupProblem.damaged),
    ]) {
      final file = File(p.join(dir.path, 'absurd.seal'))..writeAsBytesSync(Uint8List.fromList(raw)..setAll(8, start));
      final out = File(p.join(dir.path, 'absurd.out'));
      await expectLater(
        BackupSeal.open(file, out, 'correct horse'),
        throwsA(isA<BackupException>().having((e) => e.problem, label, problem)),
        reason: label,
      );
      expect(await out.exists(), isFalse, reason: label);
    }
  });

  test('a cost that the header cannot hold, or that would not open again, is not written', () async {
    for (final kdf in const [
      LockKdf.argon2id(memoryKiB: 1500, iterations: 1, parallelism: 1),
      LockKdf.argon2id(memoryKiB: 512 * 1024, iterations: 1, parallelism: 1),
    ]) {
      final file = File(p.join(dir.path, 'unfit.seal'));
      await expectLater(BackupSeal.create(file, 'pw', kdf: kdf), throwsArgumentError);
      expect(await file.exists(), isFalse);
    }
  });
}
