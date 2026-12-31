import 'setting_registry.dart';

/// Visibility classification for entries in the `settings` table.
enum SettingScope {
  /// Synchronized between devices of the profile (may still be excluded from backups, e.g. `sync_cloud_*`).
  synced,

  /// Local to this device only, non-secret (e.g. UI caches, window state, per-device layout).
  local,

  /// Sensitive, credential-bearing, or device-identity key; never synced and excluded from library backups.
  secret,
}

/// What the rest of the app asks about a `settings` key; the keys themselves are declared in [settingKeys].
///
/// Historically these rules lived in two separate places (`syncedSetting` in `lib/devicesync/sync_library.dart` and
/// `isSecretSetting` in `lib/export/library_backup.dart`). Keeping them together makes overlap explicit and prevents
/// new secrets or domain keys from drifting between sync and backup policies.
class SettingPolicy {
  SettingPolicy._();

  static final Set<String> syncedExactKeys = Set.unmodifiable([for (final k in settingKeys) if (k.synced && !k.prefix) k.name]);

  static final List<String> syncedPrefixes = List.unmodifiable([for (final k in settingKeys) if (k.synced && k.prefix) k.name]);

  static final RegExp _secretPattern = RegExp(
    r'(token|passw|secret|credential|private|pair|identity|verifier|apikey|api_key|(^|_)key$|^key_|keystore|signin)',
  );

  /// Whether the words of [key] are those of a secret. Only for keys whose name the app did not choose: a part that something else named
  /// ([SettingBackup.keptUnlessSecretName]), and a key without a declaration that a backup from another version brings.
  static bool _secretName(String key) {
    final k = key.toLowerCase();
    return _secretPattern.hasMatch(k) || const ['sync_', 'lock_guess', 'graph_background_', 'graph_from:', 'ice_relay'].any(k.startsWith) || k.endsWith('_links');
  }

  /// Whether [key] travels between devices of the profile.
  static bool isSynced(String key) => settingKeyFor(key)?.synced ?? false;

  /// Whether [key] must be omitted from library backups: declared as never kept, or not declared at all.
  ///
  /// A few synced `sync_cloud_*` keys and `sync_signin_verifier` are left out on purpose, so restoring a backup onto another profile never
  /// hijacks its cloud sync target or sign-in verifier.
  static bool excludedFromBackup(String key) => switch (settingKeyFor(key)?.backup) {
        null || SettingBackup.never => true,
        SettingBackup.kept => false,
        SettingBackup.keptUnlessSecretName => _secretName(key),
      };

  /// Whether a restore leaves [key] out. A backup made by another version may hold keys this one has no declaration for: they come back
  /// (so that nothing is lost), unless their name says they are secrets.
  static bool excludedFromRestore(String key) => settingKeyFor(key) == null ? _secretName(key) : excludedFromBackup(key);

  /// Whether [key] was left out of a backup only because nothing declares it: the backup says so.
  static bool isUnknown(String key) => settingKeyFor(key) == null && !_secretName(key);

  /// High-level scope for [key]. Synced keys take precedence over backup-only exclusions for `sync_cloud_*` /
  /// `sync_signin_verifier`; all other backup-excluded keys are classified as [SettingScope.secret].
  static SettingScope scopeOf(String key) {
    if (isSynced(key)) return SettingScope.synced;
    if (excludedFromBackup(key)) return SettingScope.secret;
    return SettingScope.local;
  }
}
