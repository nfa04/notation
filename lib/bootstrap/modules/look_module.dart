import 'package:sqflite_common_ffi/sqflite_ffi.dart' show Database;

import '../../data/style_repository.dart';
import '../../shortcuts/shortcut_service.dart';
import '../../spelling/spell_service.dart';
import '../../style/accessibility.dart';
import '../../style/app_theme.dart';
import '../../style/style_service.dart';
import '../../style/stylus_settings.dart';
import '../../util/update_check.dart';
import '../../data/settings_repository.dart';

/// How the app looks and is operated on this device, and whether it asks for a newer version of itself.
class LookModule {
  final AppTheme appTheme;
  final AccessibilitySettings accessibility;
  final StylusSettings stylus;
  final ShortcutService shortcuts;
  final StyleService style;
  final SpellService spell;
  final UpdateCheck? updates;

  LookModule._(this.appTheme, this.accessibility, this.stylus, this.shortcuts, this.style, this.spell, this.updates);

  factory LookModule({required Database db, required SettingsRepository settings}) {
    final appTheme = AppTheme(settings);
    final accessibility = AccessibilitySettings(settings);
    final stylus = StylusSettings(settings);
    final shortcuts = ShortcutService(settings);
    final style = StyleService(StyleRepository(db), settings, appTheme);
    final spell = SpellService(settings.get, settings.set);
    // (the opt-in check for a newer version of a sideloaded build: nothing is asked unless the person turned it on, and not in a store build)
    final UpdateCheck? updates = updateCheckExists() ? (UpdateCheck.instance = UpdateCheck(settings.get, settings.set)) : null;

    return LookModule._(appTheme, accessibility, stylus, shortcuts, style, spell, updates);
  }
}
