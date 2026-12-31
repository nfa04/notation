import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/l10n/generated/app_localizations.g.dart';
import 'package:notes/l10n/icu_format.dart';
import 'package:notes/l10n/language.dart';

void main() {
  tearDown(() => AppLanguage.instance = AppLanguage.inMemory());

  group('formatIcuMessage CLDR plural rules', () {
    test('en and de select one for 1 and other for 0/2/5', () {
      const en = '{n, plural, one{# note} other{# notes}}';
      expect(formatIcuMessage(en, locale: 'en', args: {'n': 0}), '0 notes');
      expect(formatIcuMessage(en, locale: 'en', args: {'n': 1}), '1 note');
      expect(formatIcuMessage(en, locale: 'en', args: {'n': 2}), '2 notes');

      const de = '{n, plural, one{# Notiz} other{# Notizen}}';
      expect(formatIcuMessage(de, locale: 'de', args: {'n': 0}), '0 Notizen');
      expect(formatIcuMessage(de, locale: 'de', args: {'n': 1}), '1 Notiz');
      expect(formatIcuMessage(de, locale: 'de', args: {'n': 5}), '5 Notizen');
    });

    test('fr puts 0 and 1 in one per CLDR', () {
      const fr = '{n, plural, one{# note} other{# notes}}';
      expect(formatIcuMessage(fr, locale: 'fr', args: {'n': 0}), '0 note');
      expect(formatIcuMessage(fr, locale: 'fr', args: {'n': 1}), '1 note');
      expect(formatIcuMessage(fr, locale: 'fr', args: {'n': 2}), '2 notes');
    });

    test('es and it format singular and plural correctly', () {
      const es = '{n, plural, one{# nota} other{# notas}}';
      expect(formatIcuMessage(es, locale: 'es', args: {'n': 1}), '1 nota');
      expect(formatIcuMessage(es, locale: 'es', args: {'n': 3}), '3 notas');

      const it = '{n, plural, one{# nota} other{# note}}';
      expect(formatIcuMessage(it, locale: 'it', args: {'n': 1}), '1 nota');
      expect(formatIcuMessage(it, locale: 'it', args: {'n': 4}), '4 note');
    });

    test('pl supports one / few / many / other', () {
      const pl = '{n, plural, one{# notatka} few{# notatki} many{# notatek} other{# notatki}}';
      expect(formatIcuMessage(pl, locale: 'pl', args: {'n': 1}), '1 notatka');
      expect(formatIcuMessage(pl, locale: 'pl', args: {'n': 2}), '2 notatki');
      expect(formatIcuMessage(pl, locale: 'pl', args: {'n': 4}), '4 notatki');
      expect(formatIcuMessage(pl, locale: 'pl', args: {'n': 5}), '5 notatek');
      expect(formatIcuMessage(pl, locale: 'pl', args: {'n': 22}), '22 notatki');
    });

    test('ar supports zero / one / two / few / many / other', () {
      const ar = '{n, plural, zero{none} one{single} two{pair} few{few:#} many{many:#} other{other:#}}';
      expect(formatIcuMessage(ar, locale: 'ar', args: {'n': 0}), 'none');
      expect(formatIcuMessage(ar, locale: 'ar', args: {'n': 1}), 'single');
      expect(formatIcuMessage(ar, locale: 'ar', args: {'n': 2}), 'pair');
      expect(formatIcuMessage(ar, locale: 'ar', args: {'n': 3}), 'few:3');
      expect(formatIcuMessage(ar, locale: 'ar', args: {'n': 11}), 'many:11');
      expect(formatIcuMessage(ar, locale: 'ar', args: {'n': 100}), 'other:100');
    });

    test('exact =0 / =1 override CLDR categories', () {
      const tpl = '{n, plural, =0{No items} =1{One item} other{# items}}';
      expect(formatIcuMessage(tpl, locale: 'fr', args: {'n': 0}), 'No items');
      expect(formatIcuMessage(tpl, locale: 'en', args: {'n': 1}), 'One item');
      expect(formatIcuMessage(tpl, locale: 'en', args: {'n': 7}), '7 items');
    });
  });

  group('formatIcuMessage select, nesting, escaping and fallback', () {
    test('nested select inside plural and plural inside select', () {
      const tpl = '{n, plural, =0{No {kind, select, note{notes} other{items}}} =1{One {kind, select, note{note} other{item}}} other{# {kind, select, note{notes} other{items}}}}';
      expect(formatIcuMessage(tpl, locale: 'en', args: {'n': 0, 'kind': 'note'}), 'No notes');
      expect(formatIcuMessage(tpl, locale: 'en', args: {'n': 1, 'kind': 'folder'}), 'One item');
      expect(formatIcuMessage(tpl, locale: 'en', args: {'n': 3, 'kind': 'note'}), '3 notes');

      const outerSelect = '{kind, select, note{{n, plural, one{# note} other{# notes}}} other{{n, plural, one{# item} other{# items}}}}';
      expect(formatIcuMessage(outerSelect, locale: 'en', args: {'kind': 'note', 'n': 2}), '2 notes');
      expect(formatIcuMessage(outerSelect, locale: 'en', args: {'kind': 'other', 'n': 1}), '1 item');
    });

    test('apostrophe escaping preserves contractions and literal braces/hashes', () {
      expect(formatIcuMessage("Don't delete {name}", locale: 'en', args: {'name': 'Note'}), "Don't delete Note");
      expect(formatIcuMessage("It''s '{literal}' {x}", locale: 'en', args: {'x': 'ok'}), "It's {literal} ok");
      expect(formatIcuMessage("{n, plural, one{'#'# item} other{'#'# items}}", locale: 'en', args: {'n': 3}), '#3 items');
    });

    test('malformed templates degrade gracefully without throwing', () {
      expect(formatIcuMessage('Unclosed {name', locale: 'en', args: {'name': 'A'}), 'Unclosed {name');
      expect(formatIcuMessage('{n, plural, one{x}}', locale: 'en', args: {'n': 1}), '{n, plural, one{x}}');
      expect(validateIcuMessage('{n, plural, one{x}}'), isFalse);
      expect(validateIcuMessage('{n, select, a{1} other{2}}'), isTrue);
      expect(validateIcuMessage('Simple {name} text'), isTrue);
      expect(validateIcuMessage('Unbalanced } brace'), isFalse);
      expect(icuPlaceholders('{n, plural, =1{One {kind}} other{# {kind}}}'), {'n', 'kind'});
    });

    test('trPlural never displays hardcoded 1 for count 0 in French', () {
      AppLanguage.instance = AppLanguage.inMemory('fr');
      expect(trPlural(0, '1 note', '{n} notes'), '0 notes');
      expect(trPlural(0, '{n} note', '{n} notes'), '0 note');
      expect(trPlural(1, '1 note', '{n} notes'), '1 note');
      expect(trPlural(4, '1 note', '{n} notes'), '4 notes');
    });
  });

  testWidgets('AppLocalizations.delegate switches translations with MaterialApp locale', (tester) async {
    Widget buildFor(Locale locale) => MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Builder(
            builder: (context) {
              final l10n = AppLocalizations.of(context);
              return Column(
                children: [
                  Text(l10n.translate('Settings')),
                  Text(l10n.plural(2, '1 note', '{n} notes')),
                ],
              );
            },
          ),
        );

    await tester.pumpWidget(buildFor(const Locale('en')));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('2 notes'), findsOneWidget);

    await tester.pumpWidget(buildFor(const Locale('de')));
    await tester.pumpAndSettle();
    expect(find.text('Einstellungen'), findsOneWidget);
    expect(find.text('2 Notizen'), findsOneWidget);

    await tester.pumpWidget(buildFor(const Locale('fr')));
    await tester.pumpAndSettle();
    expect(find.text('Réglages'), findsOneWidget);
  });
}
