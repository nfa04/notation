/// The source of the upgrade steps in `lib/data/database_schema.dart`, as `migrations_frozen_test.dart` digests it. Plain Dart.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Comments and line breaks are no part of a step.
String _code(String source) => source.replaceAll(RegExp(r'^\s*//.*$', multiLine: true), '').replaceAll(RegExp(r'''\s//[^'"\n]*$''', multiLine: true), '').replaceAll(RegExp(r'\s+'), ' ').trim();

/// The top-level constant [name] with its value, or null when there is none.
String? _definition(String schema, String name) {
  final start = RegExp('^(?:const|final)\\b[^=\\n]*\\s$name\\b\\s*=', multiLine: true).firstMatch(schema);
  if (start == null) return null;
  final next = RegExp(r'^(?:const|final|///|//|[A-Z]\w*[<\s]|void )', multiLine: true).allMatches(schema, start.end).firstOrNull;
  return schema.substring(start.start, next?.start ?? schema.length);
}

Set<String> _names(String source) => {for (final m in RegExp(r'(?<![\w.])_[a-zA-Z]\w*').allMatches(source)) m.group(0)!};

/// For every step up to [last]: the digest of its entry in `migrations`, together with the constants it names that no new install
/// is made from (those that `createStatements` names too are the schema of today and may change with it).
Map<int, String> migrationDigests(String schema, {required int last}) {
  String block(String from, String to) {
    final i = schema.indexOf(from);
    return schema.substring(i, schema.indexOf(to, i));
  }

  final current = _names(_code(block('const List<String> createStatements = [', '\n];')));
  final steps = block('const Map<int, List<String>> migrations = {', '\n};');
  final entries = RegExp(r'^  (\d+):', multiLine: true).allMatches(steps).toList();
  final out = <int, String>{};
  for (var i = 0; i < entries.length; i++) {
    final version = int.parse(entries[i].group(1)!);
    if (version > last) continue;
    final source = steps.substring(entries[i].start, i + 1 < entries.length ? entries[i + 1].start : steps.length);
    final used = StringBuffer(_code(source));
    final seen = <String>{...current};
    final open = [..._names(_code(source))];
    while (open.isNotEmpty) {
      final name = open.removeLast();
      if (!seen.add(name)) continue;
      final definition = _definition(schema, name);
      if (definition == null) continue;
      used.write('\n${_code(definition)}');
      open.addAll(_names(_code(definition)));
    }
    out[version] = sha256.convert(utf8.encode('$used')).toString().substring(0, 12);
  }
  return {for (final k in out.keys.toList()..sort()) k: out[k]!};
}
