import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';

import '../data/settings_repository.dart';
import 'language.dart';

bool _symbolsReady = false;

/// The locales of the device, first choice first; tests replace it.
List<Locale> Function() systemLocales = () => PlatformDispatcher.instance.locales;

/// The locale the dates are written in: the app's language, with the region of the device when the device's language is the same
/// (system en_GB + app English: en_GB; system de_DE + app English: plain en, as there is no region to borrow).
String dateLocale() {
  _ensureSymbols();
  final code = AppLanguage.instance.code;
  for (final l in systemLocales()) {
    if (l.languageCode != code) continue;
    final country = l.countryCode;
    if (country == null || country.isEmpty) return code;
    final full = '${code}_$country';
    return DateFormat.localeExists(full) ? full : code;
  }
  return code;
}

/// The month and day names of every language (intl keeps them in the program, so this needs no file and no waiting: it works in the
/// browser too). Called before the first [DateFormat] is made.
void _ensureSymbols() {
  if (_symbolsReady) return;
  _symbolsReady = true;
  initializeDateFormatting();
}

/// A [DateFormat] for [skeleton] (such as `yMMMMEEEd`) in the language of the app.
DateFormat dateFormat(String skeleton) {
  _ensureSymbols();
  return DateFormat(skeleton, dateLocale());
}

/// The date as the language writes it (en 10/5/2026, de 05.10.2026).
String formatDate(DateTime d) {
  _ensureSymbols();
  return DateFormat.yMd(dateLocale()).format(d);
}

/// The name of month [month] (1-12): "October", "Oktober", "octobre"; [short]: "Oct", "Okt.", "oct.".
String monthName(int month, {bool short = false}) {
  _ensureSymbols();
  final symbols = DateFormat('', dateLocale()).dateSymbols;
  return short ? symbols.SHORTMONTHS[month - 1] : symbols.MONTHS[month - 1];
}

/// The name of weekday [weekday] (1 = Monday ... 7 = Sunday): "Mon" / "Monday"; "Mo." / "Montag".
String weekdayName(int weekday, {bool short = true}) {
  _ensureSymbols();
  final symbols = DateFormat('', dateLocale()).dateSymbols;
  final list = short ? symbols.SHORTWEEKDAYS : symbols.WEEKDAYS;
  return list[weekday % 7]; // (intl counts from Sunday)
}

/// The first day of the week the calendar shows: what the person chose, or what the language does.
class FirstWeekday extends ChangeNotifier {
  static const _key = 'first_day_of_week';

  /// The choices: automatic (the language's way) or a weekday.
  static const choices = ['auto', 'monday', 'sunday', 'saturday'];

  /// The one the app uses. Tests that need another make their own with [FirstWeekday.inMemory].
  static FirstWeekday instance = FirstWeekday.inMemory();

  final SettingsRepository? _settings;

  FirstWeekday(SettingsRepository this._settings);

  /// Remembers nothing: for tests and previews.
  FirstWeekday.inMemory([String choice = 'auto']) : _settings = null, _choice = choice;

  String _choice = 'auto';

  String get choice => _choice;

  /// 1 = Monday ... 7 = Sunday.
  int get weekday {
    switch (_choice) {
      case 'monday':
        return 1;
      case 'sunday':
        return 7;
      case 'saturday':
        return 6;
    }
    _ensureSymbols();
    // (intl: 0 = Monday ... 6 = Sunday)
    return DateFormat('', dateLocale()).dateSymbols.FIRSTDAYOFWEEK + 1;
  }

  Future<void> load() async {
    final saved = await _settings?.get(_key);
    if (saved != null && choices.contains(saved)) _choice = saved;
  }

  Future<void> choose(String choice) async {
    if (choice == _choice || !choices.contains(choice)) return;
    _choice = choice;
    await _settings?.set(_key, choice);
    notifyListeners();
  }
}

/// The first day of the week that holds [day], at midnight, for weeks that start on [first] (1 = Monday ... 7 = Sunday).
DateTime weekStartOf(DateTime day, int first) => DateTime(day.year, day.month, day.day - (day.weekday - first + 7) % 7);
