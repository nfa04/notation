import 'dart:ui';

import 'package:flutter/material.dart' show MaterialApp;
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/l10n/dates.dart';
import 'package:notes/l10n/language.dart';
import 'package:notes/screens/calendar_view.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  // no region from the device unless a test gives one
  setUp(() => systemLocales = () => const []);

  tearDown(() {
    systemLocales = () => PlatformDispatcher.instance.locales;
    AppLanguage.instance = AppLanguage.inMemory();
    FirstWeekday.instance = FirstWeekday.inMemory();
  });

  test('month and weekday names follow the app language', () {
    AppLanguage.instance = AppLanguage.inMemory('en');
    expect(monthName(3), 'March');
    expect(weekdayName(1), 'Mon');
    AppLanguage.instance = AppLanguage.inMemory('de');
    expect(monthName(3), 'März');
    expect(monthName(10, short: true), 'Okt.');
    expect(weekdayName(7, short: false), 'Sonntag');
    AppLanguage.instance = AppLanguage.inMemory('fr');
    expect(monthName(2), 'février');
    expect(weekdayName(1, short: false), 'lundi');
    AppLanguage.instance = AppLanguage.inMemory('es');
    expect(monthName(1), 'enero');
    AppLanguage.instance = AppLanguage.inMemory('it');
    expect(weekdayName(3, short: false), 'mercoledì');
  });

  test('dates are written the way the language does', () {
    AppLanguage.instance = AppLanguage.inMemory('de');
    expect(formatDate(DateTime(2026, 10, 5)), '5.10.2026');
    AppLanguage.instance = AppLanguage.inMemory('en');
    expect(formatDate(DateTime(2026, 10, 5)), '10/5/2026');
  });

  test('the first day of the week follows the language, and the setting overrides it', () {
    AppLanguage.instance = AppLanguage.inMemory('en');
    expect(FirstWeekday.instance.weekday, 7);
    AppLanguage.instance = AppLanguage.inMemory('de');
    expect(FirstWeekday.instance.weekday, 1);
    FirstWeekday.instance = FirstWeekday.inMemory('sunday');
    expect(FirstWeekday.instance.weekday, 7);
    FirstWeekday.instance = FirstWeekday.inMemory('saturday');
    expect(FirstWeekday.instance.weekday, 6);
    FirstWeekday.instance = FirstWeekday.inMemory('monday');
    AppLanguage.instance = AppLanguage.inMemory('en');
    expect(FirstWeekday.instance.weekday, 1);
  });

  test('the month grid starts on the chosen weekday', () {
    final october = DateTime(2026, 10, 1); // a Thursday
    expect(monthGrid(october).first, DateTime(2026, 9, 28)); // Monday
    expect(monthGrid(october, 7).first, DateTime(2026, 9, 27)); // Sunday
    expect(monthGrid(october, 6).first, DateTime(2026, 9, 26)); // Saturday
    expect(monthGrid(october, 4).first, october); // Thursday: no days before
    expect(weekStartOf(DateTime(2026, 10, 7), 7), DateTime(2026, 10, 4));
  });

  test('the region of the device is used when its language is the app language', () {
    AppLanguage.instance = AppLanguage.inMemory('en');
    systemLocales = () => const [Locale('en', 'GB')];
    expect(dateLocale(), 'en_GB');
    expect(formatDate(DateTime(2026, 10, 5)), '05/10/2026');
    expect(FirstWeekday.instance.weekday, 1);
    systemLocales = () => const [Locale('en', 'US')];
    expect(dateLocale(), 'en_US');
    expect(formatDate(DateTime(2026, 10, 5)), '10/5/2026');
    expect(FirstWeekday.instance.weekday, 7);
    // another language on the device: no region to borrow
    systemLocales = () => const [Locale('de', 'DE')];
    expect(dateLocale(), 'en');
    // the first locale whose language matches
    systemLocales = () => const [Locale('de', 'CH'), Locale('en', 'AU')];
    expect(dateLocale(), 'en_AU');
    AppLanguage.instance = AppLanguage.inMemory('de');
    systemLocales = () => const [Locale('de', 'CH')];
    expect(dateLocale(), 'de_CH');
    // German app on an English system: German names, Monday
    systemLocales = () => const [Locale('en', 'US')];
    expect(dateLocale(), 'de');
    expect(monthName(3), 'März');
    expect(FirstWeekday.instance.weekday, 1);
    // a region intl does not have falls back to the language
    systemLocales = () => const [Locale('de', 'ZZ')];
    expect(dateLocale(), 'de');
  });

  for (final (country, first) in [('GB', 'Mon'), ('US', 'Sun')]) {
    testWidgets('the calendar header starts on $first for en_$country', (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      AppLanguage.instance = AppLanguage.inMemory('en');
      systemLocales = () => [Locale('en', country)];
      late TaskRepository repo;
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        repo = TaskRepository(db);
      });
      await tester.pumpWidget(MaterialApp(home: CalendarView(repository: repo)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();
      final names = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
      final leftmost = names.reduce((a, b) => tester.getTopLeft(find.text(a).first).dx <= tester.getTopLeft(find.text(b).first).dx ? a : b);
      expect(leftmost, first);
    });
  }
}
