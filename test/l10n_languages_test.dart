import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/l10n/generated/app_localizations.g.dart';
import 'package:notes/l10n/german.dart';
import 'package:notes/l10n/icu_format.dart';
import 'package:notes/l10n/language.dart';

Set<String> placeholders(String text) => {for (final m in RegExp(r'\{[A-Za-z0-9_]+\}').allMatches(text)) m.group(0)!};

void main() {
  group('the tables of the languages', () {
    for (final language in languageEntries) {
      test('${language.code}: only English texts of the app as keys, nothing empty, the {placeholders} unchanged', () {
        final stale = [for (final k in language.texts.keys) if (!germanTexts.containsKey(k)) k];
        final empty = [for (final e in language.texts.entries) if (e.value.trim().isEmpty) e.key];
        final changed = [for (final e in language.texts.entries) if (!(placeholders(e.key).containsAll(placeholders(e.value)) && placeholders(e.value).containsAll(placeholders(e.key)))) e.key];
        expect(stale, isEmpty, reason: 'keys that are no English text of the app (misspelt, or gone from the code)');
        expect(empty, isEmpty);
        expect(changed, isEmpty, reason: 'a {placeholder} was changed, dropped or added');
      });
    }

    test('all 5 ARB files are valid JSON, valid ICU, match placeholders, and stay in sync with generated maps', () {
      final enFile = File('lib/l10n/arb/app_en.arb');
      expect(enFile.existsSync(), isTrue);
      final en = jsonDecode(enFile.readAsStringSync()) as Map<String, Object?>;
      expect(en['@@locale'], 'en');

      final enPlaceholders = <String, Set<String>>{};
      final enMessages = <String, String>{};
      for (final e in en.entries) {
        if (e.key.startsWith('@')) continue;
        expect(e.value, isA<String>(), reason: 'app_en.arb[${e.key}]');
        final text = e.value! as String;
        expect(validateIcuMessage(text), isTrue, reason: 'invalid ICU in app_en.arb[${e.key}]');
        enPlaceholders[e.key] = icuPlaceholders(text);
        if (e.key.startsWith('msg_')) enMessages[e.key] = text;
      }

      for (final code in ['de', 'fr', 'es', 'it']) {
        final file = File('lib/l10n/arb/app_$code.arb');
        expect(file.existsSync(), isTrue, reason: file.path);
        final arb = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
        expect(arb['@@locale'], code, reason: file.path);
        final generated = AppLocalizations.messageTables[code]!;
        var msgCount = 0;
        for (final e in arb.entries) {
          if (e.key.startsWith('@')) continue;
          expect(enPlaceholders.containsKey(e.key), isTrue, reason: 'unknown key ${e.key} in app_$code.arb');
          final text = e.value! as String;
          expect(text.trim(), isNotEmpty, reason: 'empty value ${e.key} in app_$code.arb');
          expect(validateIcuMessage(text), isTrue, reason: 'invalid ICU ${e.key} in app_$code.arb');
          expect(icuPlaceholders(text), enPlaceholders[e.key], reason: 'placeholders differ for ${e.key} in app_$code.arb');
          final english = enMessages[e.key];
          if (english != null) {
            msgCount++;
            expect(generated[english], text, reason: 'generated table out of sync for $code:${e.key}; run dart run tool/l10n_gen.dart');
          }
        }
        expect(generated.length, msgCount, reason: 'generated table length mismatch for $code');
      }
    });

    test('a language is offered once it has texts, not before', () {
      expect(AppLanguage.names.keys, contains('en'));
      expect(AppLanguage.names.keys, contains('de'));
      for (final l in languageEntries) {
        expect(AppLanguage.names.containsKey(l.code), l.texts.isNotEmpty, reason: l.code);
      }
      expect(AppLanguage.supportedLocales.map((l) => l.languageCode), AppLanguage.names.keys);
    });

    test('a text missing from a language is shown in English', () {
      final before = AppLanguage.instance;
      addTearDown(() => AppLanguage.instance = before);
      AppLanguage.instance = AppLanguage.inMemory('de');
      expect(tr('Cancel'), germanTexts['Cancel'] ?? 'Cancel');
      expect(tr('A text no table has'), 'A text no table has');
      expect(tr('{n} apples', {'n': 3}), contains('3'));
    });
  });
}
