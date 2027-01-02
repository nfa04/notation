// What is still to be translated into a language of the app, or whether what was written is in order.
//
//   dart run tool/translation_todo.dart fr            the English texts that have no entry in lib/l10n/arb/app_fr.arb, as JSON
//   dart run tool/translation_todo.dart fr --dart     the same as lines for a Dart table:  'English': '',
//   dart run tool/translation_todo.dart fr --german   the JSON with the German text of each as a hint (for the one who translates)
//   dart run tool/translation_todo.dart fr --check    problems in the ARB file: unknown keys, empty, invalid ICU or changed {placeholders}
//
// Reads directly from lib/l10n/arb/app_{en,de,fr,es,it}.arb. Codes: de, fr, es, it.
import 'dart:convert';
import 'dart:io';

import 'package:notes/l10n/icu_format.dart';

const _arbDir = 'lib/l10n/arb';
const _codes = ['de', 'fr', 'es', 'it'];

String _quote(String s) => "'${s.replaceAll(r'\', r'\\').replaceAll("'", r"\'").replaceAll('\n', r'\n')}'";

Map<String, String> _loadArbMessages(String code) {
  final file = File('$_arbDir/app_$code.arb');
  if (!file.existsSync()) {
    stderr.writeln('Missing ARB file: ${file.path}');
    exit(1);
  }
  final raw = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  return {
    for (final e in raw.entries)
      if (!e.key.startsWith('@') && e.value is String) e.key: e.value! as String,
  };
}

void main(List<String> args) {
  final code = args.isEmpty ? null : args.first;
  if (code == null || !_codes.contains(code)) {
    stderr.writeln('Usage: dart run tool/translation_todo.dart <${_codes.join('|')}> [--dart|--german|--check]');
    exit(64);
  }
  final en = _loadArbMessages('en');
  final de = _loadArbMessages('de');
  final table = _loadArbMessages(code);
  final msgKeys = en.keys.where((k) => k.startsWith('msg_')).toList();

  if (args.contains('--check')) {
    var problems = 0;
    for (final e in table.entries) {
      final source = en[e.key];
      String? why;
      if (source == null) {
        why = 'not in app_en.arb (stale or unknown key)';
      } else if (e.value.trim().isEmpty) {
        why = 'empty';
      } else if (!validateIcuMessage(e.value)) {
        why = 'invalid ICU syntax';
      } else {
        final expected = icuPlaceholders(source);
        final actual = icuPlaceholders(e.value);
        if (expected.length != actual.length || !expected.containsAll(actual)) {
          why = 'placeholders differ: $expected -> $actual';
        }
      }
      if (why != null) {
        problems++;
        stdout.writeln('${_quote(source ?? e.key)}: $why');
      }
    }
    final missing = msgKeys.where((k) => !table.containsKey(k)).length;
    stdout.writeln('$code: ${table.length} entries, $missing of ${msgKeys.length} messages missing, $problems problems');
    exit(problems == 0 ? 0 : 1);
  }

  final todo = msgKeys.where((k) => !table.containsKey(k)).toList();
  if (args.contains('--dart')) {
    for (final k in todo) {
      stdout.writeln("  ${_quote(en[k]!)}: '',");
    }
  } else if (args.contains('--german')) {
    stdout.writeln(const JsonEncoder.withIndent('  ').convert({for (final k in todo) en[k]!: {'de': de[k]}}));
  } else {
    stdout.writeln(const JsonEncoder.withIndent('  ').convert({for (final k in todo) en[k]!: ''}));
  }
  stderr.writeln('${todo.length} of ${msgKeys.length} messages to do for $code');
}
