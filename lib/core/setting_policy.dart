/// Visibility classification for entries in the `settings` table.
enum SettingScope {
  /// Synchronized between devices of the profile (may still be excluded from backups, e.g. `sync_cloud_*`).
  synced,

  /// Local to this device only, non-secret (e.g. UI caches, window state, per-device layout).
  local,

  /// Sensitive, credential-bearing, or device-identity key; never synced and excluded from library backups.
  secret,
}

/// Single source of truth for which `settings` keys sync between devices and which are excluded from library backups.
///
/// Historically these rules lived in two separate places (`syncedSetting` in `lib/devicesync/sync_library.dart` and
/// `isSecretSetting` in `lib/export/library_backup.dart`). Keeping them here makes overlap explicit and prevents
/// new secrets or domain keys from drifting between sync and backup policies.
class SettingPolicy {
  SettingPolicy._();

  static const Set<String> syncedExactKeys = {
    'collab_name',
    'app_accent',
    'app_language',
    'calendar_theme',
    'features_areas',
    'features_enabled',
    'ai_enabled',
    'ai_summary_config',
    'automations',
    'ocr_language',
    'spell_languages',
    'spell_personal',
    'whisper_language',
    'translate_to',
    'straighten_lines',
    'toolbar_layout',
    'toolbar_profiles',
    'sync_cloud_on',
    'sync_cloud_provider',
    'sync_cloud_mode',
    'sync_cloud_outside',
    'native_shares',
    'sync_cloud_folder',
    'sync_signin_verifier',
    'card_retention',
    'card_new_per_day',
    'focus_config',
  };

  static const List<String> syncedPrefixes = [
    'a11y_',
    // Study plans, one key each (see StudyPlanner).
    'study_plan:',
    // Courses, plan links, hand-ins, AI role and highlight colors (see CourseRepository, AiRoleRepository, QuoteStore).
    'course:',
    'planpart:',
    'handin:',
    'course_ai:',
    'course_colors:',
    'quote_source:',
    'quote_headings:',
    'quote_text:',
    'mock_exam:',
    // Focus timer stretches and class timetables (see FocusRepository, TimetableRepository).
    'focus:',
    'timetable:',
    'timetable_alarm:',
    // Shared decks and course notebooks (see DeckShare, SharedExtras).
    'deckpub:',
    'deckshare:',
    'deckin:',
    'courseshare:',
    // Designed brushes, saved views and stylus settings (see BrushLibrary, ViewRepository).
    'brush:',
    'view:',
    'stylus_',
    // Citation library and styles (see CitationRepository).
    'cite:',
    'citation_style',
  ];

  static final RegExp _secretPattern = RegExp(
    r'(token|passw|secret|credential|private|pair|identity|verifier|apikey|api_key|(^|_)key$|^key_|keystore|signin)',
  );

  static const Set<String> _backupExcludedExact = {
    'profile_id',
    'shared_with_me',
    // (what this database file still has to have done to it, see DatabaseCleanup and ScrubCheckpoint)
    'db_cleanup',
    'db_checkpoint_pending',
    'google_drive_client_id',
    'googledrive_client_id',
    'google_drive_client_secret',
    'googledrive_client_secret',
  };

  static const List<String> _backupExcludedPrefixes = [
    'sync_',
    'lock_guess',
    // Per-device background-reading consent and graph source hashes.
    'graph_background_',
    'graph_from:',
    'ice_relay',
  ];

  static const List<String> _backupExcludedSuffixes = [
    '_share_links',
    '_links',
  ];

  /// Whether [key] travels between devices of the profile.
  static bool isSynced(String key) => syncedExactKeys.contains(key) || syncedPrefixes.any(key.startsWith);

  /// Whether [key] must be omitted from library backups (credentials, tokens, device identity, and `sync_*` state).
  ///
  /// What the person made ([syncedPrefixes]) is never left out: the rest of such a key is a name or an id, not a word of the app, and
  /// a citation of Passweg (`cite:passweg2019`) is no password.
  ///
  /// Note: a handful of non-credential `sync_cloud_*` / `sync_signin_verifier` keys intentionally have both
  /// `isSynced(key) == true` and `excludedFromBackup(key) == true` so restoring a backup onto another profile never
  /// hijacks its cloud sync target or sign-in verifier.
  static bool excludedFromBackup(String key) {
    if (syncedPrefixes.any(key.startsWith)) return false;
    final k = key.toLowerCase();
    return _secretPattern.hasMatch(k) ||
        _backupExcludedExact.contains(k) ||
        _backupExcludedPrefixes.any(k.startsWith) ||
        _backupExcludedSuffixes.any(k.endsWith);
  }

  /// High-level scope for [key]. Synced keys take precedence over backup-only exclusions for `sync_cloud_*` /
  /// `sync_signin_verifier`; all other backup-excluded keys are classified as [SettingScope.secret].
  static SettingScope scopeOf(String key) {
    if (isSynced(key)) return SettingScope.synced;
    if (excludedFromBackup(key)) return SettingScope.secret;
    return SettingScope.local;
  }
}
