import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import 'package:notation_content/core/content_text.dart';
import '../data/settings_repository.dart';
import 'french.dart';
import 'german.dart';
import 'icu_format.dart';
import 'italian.dart';
import 'spanish.dart';

/// A language the app can come in: its code, its name in its own language and its translation table (English text -> text).
class LanguageEntry {
  final String code, name;
  final Map<String, String> texts;
  const LanguageEntry(this.code, this.name, this.texts);
}

/// The languages besides English. To add one: make `lib/l10n/<language>.dart` with its table and put it here (`docs/translating.md`).
/// A language whose table is still empty is not offered, so a table can be started without showing an English app under another name.
const languageEntries = [
  LanguageEntry('de', 'Deutsch', germanTexts),
  LanguageEntry('fr', 'Français', frenchTexts),
  LanguageEntry('es', 'Español', spanishTexts),
  LanguageEntry('it', 'Italiano', italianTexts),
];

/// The translation tables of the languages that are offered, by language code (English is the text in the code).
final _tables = {for (final l in languageEntries) if (l.texts.isNotEmpty) l.code: l.texts};

/// The generated ICU plural tables by language code (`one\u0000many` -> ICU MessageFormat).
const _pluralTables = <String, Map<String, String>>{
  'de': generatedGermanPlurals,
  'fr': generatedFrenchPlurals,
  'es': generatedSpanishPlurals,
  'it': generatedItalianPlurals,
};

/// The language of the app: what the person chose in the settings, or the language of the device.
///
/// The words of the app are written in English in the code; [tr] looks each one up in the
/// translation of the language in use and falls back to the English text, so a missing
/// translation shows English rather than nothing.
class AppLanguage extends ChangeNotifier {
  static const _key = 'app_language';

  /// The one the app uses. Tests that need another make their own with [AppLanguage.inMemory].
  static AppLanguage instance = AppLanguage.inMemory();

  /// The languages the app comes in, by code, with their name in their own language.
  static Map<String, String> get names => {'en': 'English', for (final l in languageEntries) if (l.texts.isNotEmpty) l.code: l.name};

  static List<Locale> get supportedLocales => [for (final code in names.keys) Locale(code), if (pseudoRtl) const Locale('ar')];

  final SettingsRepository? _settings;

  AppLanguage(SettingsRepository this._settings) {
    contentTranslator = tr;
    contentLog = debugPrint;
  }

  /// Remembers nothing: for tests and previews.
  AppLanguage.inMemory([String choice = 'system']) : _settings = null, _choice = choice {
    contentTranslator = tr;
    contentLog = debugPrint;
  }

  String _choice = 'system';

  /// "system" (follow the device) or a language code.
  String get choice => _choice;

  /// The language in use, as a code.
  String get code {
    if (names.containsKey(_choice)) return _choice;
    final device = PlatformDispatcher.instance.locale.languageCode;
    return names.containsKey(device) ? device : 'en';
  }

  /// Test-only: a right-to-left pseudo language (the text stays as it is, the layout goes right to left).
  @visibleForTesting
  static bool pseudoRtl = false;

  Locale get locale => Locale(pseudoRtl ? 'ar' : code);

  Future<void> load() async {
    final saved = await _settings?.get(_key);
    if (saved != null && (saved == 'system' || names.containsKey(saved))) _choice = saved;
  }

  Future<void> choose(String choice) async {
    if (choice == _choice) return;
    _choice = choice;
    await _settings?.set(_key, choice);
    notifyListeners();
  }
}

/// [text] in the language in use. `{name}` placeholders and ICU MessageFormat (`plural` / `select`) are formatted from [args].
String tr(String text, [Map<String, Object?>? args]) {
  final code = AppLanguage.instance.code;
  final out = _tables[code]?[text] ?? text;
  if (!out.contains('{')) return out;
  return formatIcuMessage(out, locale: code, args: args ?? const {});
}

/// One or many using CLDR plural rules and generated ICU plural templates when available.
String trPlural(int n, String one, String many, [Map<String, Object?>? extraArgs]) {
  final code = AppLanguage.instance.code;
  final args = extraArgs == null || extraArgs.isEmpty ? <String, Object?>{'n': n} : <String, Object?>{'n': n, ...extraArgs};
  final icu = _pluralTables[code]?['$one\u0000$many'];
  if (icu != null) {
    final formatted = formatIcuMessage(icu, locale: code, args: args);
    // Avoid showing a hardcoded "1 ..." singular template for count 0 in locales where CLDR puts 0 in `one` (e.g. French).
    if (n != 0) return formatted;
    final oneText = _tables[code]?[one] ?? one;
    if (oneText.contains('{n}')) return formatted;
  }
  final oneText = _tables[code]?[one] ?? one;
  final manyText = _tables[code]?[many] ?? many;
  final picked = n == 0 && !oneText.contains('{n}')
      ? manyText
      : Intl.pluralLogic<String>(n, locale: code, one: oneText, other: manyText);
  return formatIcuMessage(picked, locale: code, args: args);
}

/// One or many: [one] for singular, else [many] (per CLDR rules); both support `{n}`.
String trCount(int n, String one, String many) => trPlural(n, one, many);

/// How long ago [t] was, in words: 'just now', '5 min ago', '1 hour ago', '3 days ago'.
String agoText(DateTime t, {DateTime? now}) {
  final d = (now ?? DateTime.now()).difference(t);
  if (d.inMinutes < 1) return tr('just now');
  if (d.inMinutes < 60) return tr('{n} min ago', {'n': d.inMinutes});
  if (d.inHours < 24) return trCount(d.inHours, '{n} hour ago', '{n} hours ago');
  return trCount(d.inDays, '{n} day ago', '{n} days ago');
}
