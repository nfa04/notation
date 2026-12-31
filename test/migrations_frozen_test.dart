// The upgrade steps up to 66 are frozen: installs older than every release went through them, and nothing but this test would notice
// a change. They are the same text in every release since. A step is never edited: a change of the schema is a new step.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/migration_source.dart';

const _frozenUpTo = 66;

const _digests = {
  1: '0d6cc95413ef',
  2: 'ed0909ccb461',
  3: '4b4483b4ed16',
  4: 'b156bd5d2ed5',
  5: '8a58f5ea0c80',
  6: '3992862548e5',
  7: 'acd09a824db7',
  8: '182821231a3e',
  9: '888559755c05',
  10: '6c0b93deef9c',
  11: 'da52c08b81c9',
  12: 'de7e0d26e226',
  13: '46c73f6171cc',
  14: '269fb0047677',
  15: '6d9724c5e511',
  16: '5d23921faeb1',
  17: '28d3264129b2',
  18: '9fe3143de86d',
  19: 'd7f1e7eef6ed',
  20: 'f321aca13e61',
  21: 'e3a9513227a6',
  22: 'adfd411007be',
  23: '883bb896a225',
  24: '168d9d3835e3',
  25: 'b4a827e4522e',
  26: '54ba26f8a544',
  27: '2fbe9a591e3d',
  28: '57db73c4385b',
  29: 'd8d59b904755',
  30: 'deafd7f2dc99',
  31: '2311af78af28',
  32: 'f1e85e9c6e01',
  33: '5c20d14bd658',
  34: '4fd652b25756',
  35: '7d825491d6ff',
  36: '67fd25de3afb',
  37: '894782a36a7f',
  38: 'b13d71c81be4',
  39: 'cafdc6e90624',
  40: '2edf9ee4b646',
  41: 'c007759e18b5',
  42: '3766e9eb71cc',
  43: '16110819dbab',
  44: 'ebdf142eee65',
  45: '8b65d8ebb253',
  46: 'fcb7a1369745',
  47: '73129a442948',
  48: '9559fe1ce88a',
  49: '05058e8e9ae5',
  50: '9af6fd66ac9e',
  51: 'c66f486c348e',
  52: '065fc79fe553',
  53: 'f3a51c12482d',
  54: '59e0fdf17c0c',
  55: '88871f1e68ec',
  56: '86d1ce6e5869',
  57: '1c37a504554e',
  58: '5992b71b9e1c',
  59: '2ddc30e9e62c',
  60: 'c72913c924f6',
  61: '95e035b94bde',
  62: 'ba0bcdb839e8',
  63: 'df2f3e669dcd',
  64: '741117d0cc91',
  65: 'a0a966813876',
  66: '6af9833b3c1f',
};

void main() {
  test('the upgrade steps up to $_frozenUpTo are as they were released', () {
    final now = migrationDigests(File('lib/data/database_schema.dart').readAsStringSync(), last: _frozenUpTo);
    expect(now.keys.toList(), _digests.keys.toList(), reason: 'a step was added or removed');
    expect([for (final e in now.entries) if (e.value != _digests[e.key]) e.key], isEmpty,
        reason: 'these steps (or a constant only they use) were edited: take the change back and make a new step');
  });

  test('a change of a step, or of a constant only an old step uses, changes its digest', () {
    final schema = File('lib/data/database_schema.dart').readAsStringSync();
    expect(migrationDigests(schema.replaceFirst('ADD COLUMN theme_image TEXT', 'ADD COLUMN theme_image BLOB'), last: _frozenUpTo)[1], isNot(_digests[1]));
    final moved = schema.replaceFirstMapped(RegExp(r'^(?:const|final)[^=\n]*\s_createTasksV3\b\s*=', multiLine: true), (m) => '${m[0]} /* other */');
    expect(migrationDigests(moved, last: _frozenUpTo)[2], isNot(_digests[2]));
  });
}
