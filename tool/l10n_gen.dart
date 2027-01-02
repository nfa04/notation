// Generates Dart localization tables and AppLocalizations.delegate from ARB files.
//
//   dart run tool/l10n_gen.dart --export-arb   export/sync lib/l10n/arb/app_{en,de,fr,es,it}.arb from current Dart tables
//   dart run tool/l10n_gen.dart                validate ARB files and write lib/l10n/generated/app_localizations*.g.dart
//   dart run tool/l10n_gen.dart --check        validate ARB files and verify generated files match byte-for-byte
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:notes/l10n/french.dart';
import 'package:notes/l10n/german.dart';
import 'package:notes/l10n/icu_format.dart';
import 'package:notes/l10n/italian.dart';
import 'package:notes/l10n/spanish.dart';

const _arbDir = 'lib/l10n/arb';
const _outDir = 'lib/l10n/generated';
const _locales = ['en', 'de', 'fr', 'es', 'it'];
const _localeSymbols = {
  'de': (varName: 'generatedGermanTexts', pluralVar: 'generatedGermanPlurals', file: 'app_localizations_de.g.dart', label: 'German'),
  'fr': (varName: 'generatedFrenchTexts', pluralVar: 'generatedFrenchPlurals', file: 'app_localizations_fr.g.dart', label: 'French'),
  'es': (varName: 'generatedSpanishTexts', pluralVar: 'generatedSpanishPlurals', file: 'app_localizations_es.g.dart', label: 'Spanish'),
  'it': (varName: 'generatedItalianTexts', pluralVar: 'generatedItalianPlurals', file: 'app_localizations_it.g.dart', label: 'Italian'),
};

const _existingTables = {
  'de': germanTexts,
  'fr': frenchTexts,
  'es': spanishTexts,
  'it': italianTexts,
};

String _slug(String input) {
  final lower = input.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_').replaceAll(RegExp(r'^_+|_+$'), '');
  if (lower.isEmpty) return 'text';
  return lower.length <= 24 ? lower : lower.substring(0, 24).replaceAll(RegExp(r'_+$'), '');
}

String _hash8(String input) => sha256.convert(utf8.encode(input)).toString().substring(0, 8);

String arbKeyForMessage(String english) => 'msg_${_slug(english)}_${_hash8(english)}';

String arbKeyForPlural(String one, String many) => 'plural_${_slug(one)}_${_hash8('$one\u0000$many')}';

String _escapeDartString(String s) {
  final sb = StringBuffer("'");
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    switch (c) {
      case 92: // \
        sb.write(r'\\');
      case 39: // '
        sb.write(r"\'");
      case 36: // $
        sb.write(r'\$');
      case 10: // \n
        sb.write(r'\n');
      case 13: // \r
        sb.write(r'\r');
      case 9: // \t
        sb.write(r'\t');
      case 0: // \u0000
        sb.write(r'\u0000');
      default:
        sb.writeCharCode(c);
    }
  }
  sb.write("'");
  return sb.toString();
}

/// Scans `lib/` for `trCount(..., one, many)` string literal pairs.
List<({String one, String many})> _scanTrCountPairs() {
  final literal = RegExp(r'''\'((?:[^'\\\n]|\\.)*)'|"((?:[^"\\\n]|\\.)*)"''');
  final space = RegExp(r'\s*');
  String unescape(String s) => s.replaceAllMapped(RegExp(r'\\(.)'), (m) => switch (m.group(1)) { 'n' => '\n', 't' => '\t', final c => c! });

  ({String text, int end})? joined(String source, int at) {
    final parts = StringBuffer();
    var i = at;
    var any = false;
    while (true) {
      final m = literal.matchAsPrefix(source, i);
      if (m == null) break;
      parts.write(m.group(1) ?? m.group(2));
      any = true;
      i = m.end;
      final next = space.matchAsPrefix(source, i)!.end;
      if (literal.matchAsPrefix(source, next) != null) {
        i = next;
        continue;
      }
      break;
    }
    return any ? (text: parts.toString(), end: i) : null;
  }

  final start = RegExp(r"""\btrCount\((?:[^,()]|\((?:[^()]|\([^()]*\))*\))*,\s*(?=['"])""");
  final seen = <String, ({String one, String many})>{};
  for (final entity in Directory('lib').listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart') || entity.path.startsWith('lib/l10n')) continue;
    final source = entity.readAsStringSync();
    for (final m in start.allMatches(source)) {
      final first = joined(source, m.end);
      if (first == null) continue;
      final comma = RegExp(r'\s*,\s*').matchAsPrefix(source, first.end);
      final second = comma == null ? null : joined(source, comma.end);
      if (second == null) continue;
      if (first.text.contains(r'$') || second.text.contains(r'$')) continue;
      final one = unescape(first.text);
      final many = unescape(second.text);
      final key = '$one\u0000$many';
      seen.putIfAbsent(key, () => (one: one, many: many));
    }
  }
  final list = seen.values.toList()..sort((a, b) => '${a.one}\u0000${a.many}'.compareTo('${b.one}\u0000${b.many}'));
  return list;
}

/// Builds an ICU plural message: uses CLDR `one` when singular carries `{n}`, else exact `=1` so count 0 never shows hardcoded `1`.
String _buildIcuPlural(String one, String many) => one.contains('{n}') ? '{n, plural, one{$one} other{$many}}' : '{n, plural, =1{$one} other{$many}}';

void _exportArb() {
  Directory(_arbDir).createSync(recursive: true);
  final englishStrings = germanTexts.keys.toList()..sort();
  final pluralPairs = _scanTrCountPairs();

  // Build deterministic key -> English mapping.
  final msgKeys = <String, String>{};
  final usedKeys = <String>{};
  for (final en in englishStrings) {
    final key = arbKeyForMessage(en);
    if (!usedKeys.add(key)) {
      stderr.writeln('ARB key collision for: $en ($key)');
      exit(1);
    }
    msgKeys[en] = key;
  }

  final enMap = <String, Object?>{'@@locale': 'en'};
  for (final en in englishStrings) {
    final key = msgKeys[en]!;
    enMap[key] = en;
    final places = icuPlaceholders(en).toList()..sort();
    if (places.isNotEmpty) {
      enMap['@$key'] = {
        'placeholders': {
          for (final p in places) p: {'type': 'Object'},
        },
      };
    }
  }
  for (final pair in pluralPairs) {
    // Only emit plural entries whose `one` and `many` are in the master English table.
    if (!germanTexts.containsKey(pair.one) || !germanTexts.containsKey(pair.many)) continue;
    final pKey = arbKeyForPlural(pair.one, pair.many);
    final icu = _buildIcuPlural(pair.one, pair.many);
    if (!validateIcuMessage(icu)) continue;
    enMap[pKey] = icu;
    final places = icuPlaceholders(icu).toList()..sort();
    enMap['@$pKey'] = {
      'x-source-one': pair.one,
      'x-source-many': pair.many,
      'placeholders': {
        for (final p in places) p: {'type': p == 'n' ? 'int' : 'Object'},
      },
    };
  }

  const encoder = JsonEncoder.withIndent('  ');
  File('$_arbDir/app_en.arb').writeAsStringSync('${encoder.convert(enMap)}\n');

  for (final code in ['de', 'fr', 'es', 'it']) {
    final table = _existingTables[code]!;
    final locMap = <String, Object?>{'@@locale': code};
    for (final en in englishStrings) {
      final value = table[en];
      if (value != null) locMap[msgKeys[en]!] = value;
    }
    for (final pair in pluralPairs) {
      final oneVal = table[pair.one];
      final manyVal = table[pair.many];
      if (oneVal == null || manyVal == null) continue;
      final pKey = arbKeyForPlural(pair.one, pair.many);
      if (!enMap.containsKey(pKey)) continue;
      final icu = _buildIcuPlural(oneVal, manyVal);
      if (validateIcuMessage(icu)) locMap[pKey] = icu;
    }
    File('$_arbDir/app_$code.arb').writeAsStringSync('${encoder.convert(locMap)}\n');
  }

  stdout.writeln('Exported ${englishStrings.length} messages and ${pluralPairs.length} plural pairs to $_arbDir/app_*.arb');
}

Map<String, Object?> _readArb(String locale) {
  final file = File('$_arbDir/app_$locale.arb');
  if (!file.existsSync()) {
    stderr.writeln('Missing ARB file: ${file.path}');
    exit(1);
  }
  final decoded = jsonDecode(file.readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    stderr.writeln('ARB file ${file.path} must be a JSON object');
    exit(1);
  }
  final declared = decoded['@@locale'];
  if (declared != locale) {
    stderr.writeln('ARB file ${file.path} has @@locale=$declared, expected $locale');
    exit(1);
  }
  return decoded;
}

Map<String, String> _generateOutputs() {
  final enArb = _readArb('en');
  final errors = <String>[];
  final msgKeyToEnglish = <String, String>{};
  final pluralKeyToPair = <String, ({String one, String many})>{};
  final enPlaceholders = <String, Set<String>>{};

  for (final entry in enArb.entries) {
    final key = entry.key;
    if (key.startsWith('@')) continue;
    final val = entry.value;
    if (val is! String) {
      errors.add('app_en.arb[$key]: value must be a string');
      continue;
    }
    if (!validateIcuMessage(val)) {
      errors.add('app_en.arb[$key]: invalid ICU syntax');
      continue;
    }
    enPlaceholders[key] = icuPlaceholders(val);
    if (key.startsWith('plural_')) {
      final meta = enArb['@$key'];
      if (meta is Map<String, Object?> && meta['x-source-one'] is String && meta['x-source-many'] is String) {
        pluralKeyToPair[key] = (one: meta['x-source-one']! as String, many: meta['x-source-many']! as String);
      } else {
        errors.add('app_en.arb[@$key]: missing x-source-one / x-source-many metadata');
      }
    } else if (key.startsWith('msg_')) {
      msgKeyToEnglish[key] = val;
    }
  }

  final generated = <String, String>{};
  for (final code in ['de', 'fr', 'es', 'it']) {
    final arb = _readArb(code);
    final info = _localeSymbols[code]!;
    final texts = <String, String>{};
    final plurals = <String, String>{};

    for (final entry in arb.entries) {
      final key = entry.key;
      if (key.startsWith('@')) continue;
      final val = entry.value;
      if (val is! String) {
        errors.add('app_$code.arb[$key]: value must be a string');
        continue;
      }
      if (!enPlaceholders.containsKey(key)) {
        errors.add('app_$code.arb[$key]: unknown key (not in app_en.arb)');
        continue;
      }
      if (val.trim().isEmpty) {
        errors.add('app_$code.arb[$key]: empty translation');
        continue;
      }
      if (!validateIcuMessage(val)) {
        errors.add('app_$code.arb[$key]: invalid ICU syntax');
        continue;
      }
      final wantPlaces = enPlaceholders[key]!;
      final gotPlaces = icuPlaceholders(val);
      if (wantPlaces.length != gotPlaces.length || !wantPlaces.containsAll(gotPlaces)) {
        errors.add('app_$code.arb[$key]: placeholders differ (expected $wantPlaces, got $gotPlaces)');
        continue;
      }
      final en = msgKeyToEnglish[key];
      if (en != null) {
        texts[en] = val;
      } else {
        final pair = pluralKeyToPair[key];
        if (pair != null) {
          plurals['${pair.one}\u0000${pair.many}'] = val;
        }
      }
    }

    final sb = StringBuffer()
      ..writeln('// GENERATED CODE - DO NOT EDIT BY HAND.')
      ..writeln('// Source: lib/l10n/arb/app_$code.arb (run `dart run tool/l10n_gen.dart`).')
      ..writeln()
      ..writeln('/// Generated ${info.label} translations (English source -> ${info.label}).')
      ..writeln('const Map<String, String> ${info.varName} = <String, String>{');
    for (final e in texts.entries) {
      sb.writeln('  ${_escapeDartString(e.key)}: ${_escapeDartString(e.value)},');
    }
    sb
      ..writeln('};')
      ..writeln()
      ..writeln('/// Generated ${info.label} ICU plural entries (`one\\u0000many` -> ICU MessageFormat).')
      ..writeln('const Map<String, String> ${info.pluralVar} = <String, String>{');
    final sortedPlurals = plurals.keys.toList()..sort();
    for (final k in sortedPlurals) {
      sb.writeln('  ${_escapeDartString(k)}: ${_escapeDartString(plurals[k]!)},');
    }
    sb.writeln('};');
    generated['$_outDir/${info.file}'] = sb.toString();
  }

  // Emit English plural lookup metadata so trCount/trPlural can also resolve English ICU forms uniformly.
  final enPluralsSb = StringBuffer()
    ..writeln('// GENERATED CODE - DO NOT EDIT BY HAND.')
    ..writeln('// Source: lib/l10n/arb/app_*.arb (run `dart run tool/l10n_gen.dart`).')
    ..writeln("import 'package:flutter/foundation.dart' show SynchronousFuture;")
    ..writeln("import 'package:flutter/widgets.dart';")
    ..writeln()
    ..writeln("import '../icu_format.dart';")
    ..writeln("import 'app_localizations_de.g.dart';")
    ..writeln("import 'app_localizations_es.g.dart';")
    ..writeln("import 'app_localizations_fr.g.dart';")
    ..writeln("import 'app_localizations_it.g.dart';")
    ..writeln()
    ..writeln('/// Flutter `Localizations` wrapper generated from `lib/l10n/arb/app_{en,de,fr,es,it}.arb`.')
    ..writeln('class AppLocalizations {')
    ..writeln('  /// The resolved locale for this localization instance.')
    ..writeln('  final Locale locale;')
    ..writeln()
    ..writeln('  const AppLocalizations(this.locale);')
    ..writeln()
    ..writeln('  /// Supported locales in canonical order.')
    ..writeln('  static const List<Locale> supportedLocales = <Locale>[')
    ..writeln("    Locale('en'),")
    ..writeln("    Locale('de'),")
    ..writeln("    Locale('fr'),")
    ..writeln("    Locale('es'),")
    ..writeln("    Locale('it'),")
    ..writeln('  ];')
    ..writeln()
    ..writeln('  /// Delegate registered in `MaterialApp.localizationsDelegates`.')
    ..writeln('  static const LocalizationsDelegate<AppLocalizations> delegate = _AppLocalizationsDelegate();')
    ..writeln()
    ..writeln('  /// Message tables by language code.')
    ..writeln('  static const Map<String, Map<String, String>> messageTables = <String, Map<String, String>>{')
    ..writeln("    'de': generatedGermanTexts,")
    ..writeln("    'fr': generatedFrenchTexts,")
    ..writeln("    'es': generatedSpanishTexts,")
    ..writeln("    'it': generatedItalianTexts,")
    ..writeln('  };')
    ..writeln()
    ..writeln('  /// ICU plural tables by language code (`one\\u0000many` -> ICU MessageFormat).')
    ..writeln('  static const Map<String, Map<String, String>> pluralTables = <String, Map<String, String>>{')
    ..writeln("    'de': generatedGermanPlurals,")
    ..writeln("    'fr': generatedFrenchPlurals,")
    ..writeln("    'es': generatedSpanishPlurals,")
    ..writeln("    'it': generatedItalianPlurals,")
    ..writeln('  };')
    ..writeln()
    ..writeln('  static AppLocalizations? maybeOf(BuildContext context) => Localizations.of<AppLocalizations>(context, AppLocalizations);')
    ..writeln()
    ..writeln('  static AppLocalizations of(BuildContext context) => maybeOf(context) ?? const AppLocalizations(Locale(\'en\'));')
    ..writeln()
    ..writeln('  /// Formats an arbitrary ICU template using this instance\'s locale.')
    ..writeln('  String formatIcu(String template, [Map<String, Object?> args = const {}]) =>')
    ..writeln('      formatIcuMessage(template, locale: locale.toLanguageTag(), args: args);')
    ..writeln()
    ..writeln('  /// Translates [english] using the generated table for [locale] and formats placeholders/ICU blocks.')
    ..writeln('  String translate(String english, [Map<String, Object?> args = const {}]) {')
    ..writeln('    final resolved = messageTables[locale.languageCode]?[english] ?? english;')
    ..writeln('    if (args.isEmpty && !resolved.contains(\'{\')) return resolved;')
    ..writeln('    return formatIcuMessage(resolved, locale: locale.toLanguageTag(), args: args);')
    ..writeln('  }')
    ..writeln()
    ..writeln('  /// Formats a plural pair using the generated ICU plural template for [locale] when present.')
    ..writeln('  String plural(int count, String one, String many, [Map<String, Object?> extraArgs = const {}]) {')
    ..writeln('    final key = \'\$one\\u0000\$many\';')
    ..writeln('    final icu = pluralTables[locale.languageCode]?[key];')
    ..writeln('    final args = extraArgs.isEmpty ? <String, Object?>{\'n\': count} : <String, Object?>{\'n\': count, ...extraArgs};')
    ..writeln('    if (icu != null) return formatIcuMessage(icu, locale: locale.toLanguageTag(), args: args);')
    ..writeln('    final fallback = messageTables[locale.languageCode]?[count == 1 ? one : many] ?? (count == 1 ? one : many);')
    ..writeln('    return formatIcuMessage(fallback, locale: locale.toLanguageTag(), args: args);')
    ..writeln('  }')
    ..writeln('}')
    ..writeln()
    ..writeln('class _AppLocalizationsDelegate extends LocalizationsDelegate<AppLocalizations> {')
    ..writeln('  const _AppLocalizationsDelegate();')
    ..writeln()
    ..writeln('  @override')
    ..writeln('  bool isSupported(Locale locale) => const {${_locales.map((l) => "'$l'").join(', ')}}.contains(locale.languageCode);')
    ..writeln()
    ..writeln('  @override')
    ..writeln('  Future<AppLocalizations> load(Locale locale) => SynchronousFuture<AppLocalizations>(AppLocalizations(locale));')
    ..writeln()
    ..writeln('  @override')
    ..writeln('  bool shouldReload(covariant _AppLocalizationsDelegate old) => false;')
    ..writeln('}');
  generated['$_outDir/app_localizations.g.dart'] = enPluralsSb.toString();

  if (errors.isNotEmpty) {
    for (final e in errors) {
      stderr.writeln(e);
    }
    stderr.writeln('ARB validation failed with ${errors.length} error(s).');
    exit(1);
  }
  return generated;
}

void main(List<String> args) {
  if (args.contains('--export-arb')) {
    _exportArb();
    return;
  }
  final outputs = _generateOutputs();
  if (args.contains('--check')) {
    var stale = 0;
    for (final e in outputs.entries) {
      final f = File(e.key);
      if (!f.existsSync()) {
        stderr.writeln('MISSING generated file: ${e.key}');
        stale++;
        continue;
      }
      final current = f.readAsStringSync();
      if (current != e.value) {
        stderr.writeln('STALE generated file: ${e.key}');
        stale++;
      }
    }
    if (stale > 0) {
      stderr.writeln('Run `dart run tool/l10n_gen.dart` to regenerate.');
      exit(1);
    }
    stdout.writeln('OK: all ${_locales.length} ARB files valid and ${outputs.length} generated files up to date.');
    return;
  }
  Directory(_outDir).createSync(recursive: true);
  for (final e in outputs.entries) {
    File(e.key).writeAsStringSync(e.value);
  }
  stdout.writeln('Generated ${outputs.length} localization files under $_outDir/.');
}
