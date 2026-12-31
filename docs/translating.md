# Translating the app

The words of the app are written in English in the code. All 5 languages (`en`, `de`, `fr`, `es`, `it`) are stored in standard
**ARB** (Application Resource Bundle) JSON files under `lib/l10n/arb/app_<locale>.arb` as the single source of truth, supporting
**ICU MessageFormat** (`{n, plural, ...}`, `{x, select, ...}`, `#`, exact `=0`/`=1` branches, and apostrophe escaping).

## Pipeline & generated files

`tool/l10n.yaml` configures the ARB directory and output paths. `dart run tool/l10n_gen.dart` validates all 5 ARB files and generates:

* `lib/l10n/generated/app_localizations.g.dart` — defines `AppLocalizations` and `AppLocalizations.delegate` (registered in
  `MaterialApp.localizationsDelegates` in `lib/main.dart`) with `supportedLocales`, `of(BuildContext)`, and `maybeOf(BuildContext)`.
* `lib/l10n/generated/app_localizations_{de,fr,es,it}.g.dart` — generated `generated<Language>Texts` and `generated<Language>Plurals` maps.
* `lib/l10n/{german,french,spanish,italian}.dart` — thin 3-line re-export shims keeping `germanTexts`, `frenchTexts`, `spanishTexts`, and
  `italianTexts` compatible for tests and existing callers.

At runtime, `lib/l10n/icu_format.dart` (`formatIcuMessage`, `validateIcuMessage`, `icuPlaceholders`) formats messages using CLDR
plural rules from `package:intl` (`Intl.pluralLogic`), supporting `zero`, `one`, `two`, `few`, `many`, and `other` categories plus
`select` blocks. `lib/l10n/language.dart` routes `tr()`, `trCount()`, and `trPlural()` through this formatter.

```
dart run tool/l10n_gen.dart --export-arb   # extract/sync ARB files from the language tables
dart run tool/l10n_gen.dart                # validate ARB files and regenerate lib/l10n/generated/*.g.dart
dart run tool/l10n_gen.dart --check        # CI sync guard: fail if ARB files or generated outputs drift
```

## Filling in a language that is started

`app_fr.arb`, `app_es.arb` and `app_it.arb` are filled in (French says *vous*, Spanish and Italian *tú* and *tu*). A text that is new
in the code is missing from them until it is added, so run the tool below before a release. While a language has no entries it is not
offered in the settings; the first entry makes it appear.

```
dart run tool/translation_todo.dart fr            # what is missing, as JSON {"English": ""}
dart run tool/translation_todo.dart fr --german   # the same with the German text as a hint
dart run tool/translation_todo.dart fr --dart     # the same as lines for the table:  'English': '',
dart run tool/translation_todo.dart fr --check    # problems in what was written
flutter test test/l10n_languages_test.dart        # ARB schema, ICU syntax, and generated-file sync check
flutter test test/l10n_icu_test.dart              # CLDR plural/select/escaping and AppLocalizations.delegate tests
```

The English texts in `lib/l10n/arb/app_en.arb` (mirrored by `germanTexts`) are kept complete by `test/german_coverage_test.dart`, so
they are the list of everything the app says.

## Rules for an entry

* Each ARB file has `"@@locale": "<code>"` and deterministic `msg_<slug>_<hash8>` (or `plural_<slug>_<hash8>`) keys derived from the
  English text. Do not rename keys manually.
* Keep `@<key>` placeholder metadata in `app_en.arb` in sync when adding placeholders.
* `{n}`, `{name}`, ... are filled in by the app: keep each one, spelled the same, once or as often as the English has it.
* Keep the line breaks (`\n`) and the Markdown (`**`, `` ` ``) of the English; keep names of things in the app as they are written in the
  English where they are proper names (Notation, Nextcloud).
* Counts use `trCount(n, one, many)` or `trPlural(n, one, many)` in code and ICU plural syntax (`{n, plural, =1{...} other{...}}`) in
  the ARB file. Languages with more than two CLDR plural categories (`zero`, `one`, `two`, `few`, `many`, `other`) are supported directly
  via `Intl.pluralLogic`.
* After editing any file under `lib/l10n/arb/`, run `dart run tool/l10n_gen.dart` and commit the regenerated files under
  `lib/l10n/generated/`.

## Adding a language that has no file yet

1. Add `lib/l10n/arb/app_<code>.arb` with `"@@locale": "<code>"`.
2. Add the language to `tool/l10n_gen.dart` and run `dart run tool/l10n_gen.dart`.
3. Add a thin shim `lib/l10n/<language>.dart` re-exporting the generated map.
4. Add a `LanguageEntry('<code>', '<name in that language>', <language>Texts)` to `languageEntries` in `lib/l10n/language.dart`.
5. Add it to `tool/translation_todo.dart`.
6. A language written right to left (Arabic, Hebrew) also needs the layout checked; the app has not been tried that way.

Flutter's own widgets (date pickers, the Material texts) come with Flutter's localizations for the language; they are there for
French, Spanish and Italian.
