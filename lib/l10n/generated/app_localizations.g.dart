// GENERATED CODE - DO NOT EDIT BY HAND.
// Source: lib/l10n/arb/app_*.arb (run `dart run tool/l10n_gen.dart`).
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/widgets.dart';

import '../icu_format.dart';
import 'app_localizations_de.g.dart';
import 'app_localizations_es.g.dart';
import 'app_localizations_fr.g.dart';
import 'app_localizations_it.g.dart';

/// Flutter `Localizations` wrapper generated from `lib/l10n/arb/app_{en,de,fr,es,it}.arb`.
class AppLocalizations {
  /// The resolved locale for this localization instance.
  final Locale locale;

  const AppLocalizations(this.locale);

  /// Supported locales in canonical order.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('de'),
    Locale('fr'),
    Locale('es'),
    Locale('it'),
  ];

  /// Delegate registered in `MaterialApp.localizationsDelegates`.
  static const LocalizationsDelegate<AppLocalizations> delegate = _AppLocalizationsDelegate();

  /// Message tables by language code.
  static const Map<String, Map<String, String>> messageTables = <String, Map<String, String>>{
    'de': generatedGermanTexts,
    'fr': generatedFrenchTexts,
    'es': generatedSpanishTexts,
    'it': generatedItalianTexts,
  };

  /// ICU plural tables by language code (`one\u0000many` -> ICU MessageFormat).
  static const Map<String, Map<String, String>> pluralTables = <String, Map<String, String>>{
    'de': generatedGermanPlurals,
    'fr': generatedFrenchPlurals,
    'es': generatedSpanishPlurals,
    'it': generatedItalianPlurals,
  };

  static AppLocalizations? maybeOf(BuildContext context) => Localizations.of<AppLocalizations>(context, AppLocalizations);

  static AppLocalizations of(BuildContext context) => maybeOf(context) ?? const AppLocalizations(Locale('en'));

  /// Formats an arbitrary ICU template using this instance's locale.
  String formatIcu(String template, [Map<String, Object?> args = const {}]) =>
      formatIcuMessage(template, locale: locale.toLanguageTag(), args: args);

  /// Translates [english] using the generated table for [locale] and formats placeholders/ICU blocks.
  String translate(String english, [Map<String, Object?> args = const {}]) {
    final resolved = messageTables[locale.languageCode]?[english] ?? english;
    if (args.isEmpty && !resolved.contains('{')) return resolved;
    return formatIcuMessage(resolved, locale: locale.toLanguageTag(), args: args);
  }

  /// Formats a plural pair using the generated ICU plural template for [locale] when present.
  String plural(int count, String one, String many, [Map<String, Object?> extraArgs = const {}]) {
    final key = '$one\u0000$many';
    final icu = pluralTables[locale.languageCode]?[key];
    final args = extraArgs.isEmpty ? <String, Object?>{'n': count} : <String, Object?>{'n': count, ...extraArgs};
    if (icu != null) return formatIcuMessage(icu, locale: locale.toLanguageTag(), args: args);
    final fallback = messageTables[locale.languageCode]?[count == 1 ? one : many] ?? (count == 1 ? one : many);
    return formatIcuMessage(fallback, locale: locale.toLanguageTag(), args: args);
  }
}

class _AppLocalizationsDelegate extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => const {'en', 'de', 'fr', 'es', 'it'}.contains(locale.languageCode);

  @override
  Future<AppLocalizations> load(Locale locale) => SynchronousFuture<AppLocalizations>(AppLocalizations(locale));

  @override
  bool shouldReload(covariant _AppLocalizationsDelegate old) => false;
}
