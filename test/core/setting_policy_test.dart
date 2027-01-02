import 'package:flutter_test/flutter_test.dart';
import 'package:notes/core/setting_policy.dart';
import 'package:notes/devicesync/sync_library.dart' show syncedSetting;
import 'package:notes/export/library_backup.dart' show isSecretSetting;

void main() {
  test('SettingPolicy delegates match syncedSetting and isSecretSetting', () {
    for (final key in [
      'app_language',
      'view:abc',
      'course:math',
      'study_plan:1',
      'cite:smith2020',
      'sync_cloud_on',
      'sync_signin_verifier',
    ]) {
      expect(syncedSetting(key), isTrue, reason: key);
      expect(SettingPolicy.isSynced(key), isTrue, reason: key);
      expect(SettingPolicy.scopeOf(key), SettingScope.synced, reason: key);
    }

    for (final key in [
      'ai_openai_key',
      'caldav_password',
      'sync_device_identity',
      'lock_guess:n1',
      'profile_id',
      'profile_ids_before',
      'google_drive_client_secret',
      'ice_relay_urls',
      'graph_background_enabled',
    ]) {
      expect(syncedSetting(key), isFalse, reason: key);
      expect(isSecretSetting(key), isTrue, reason: key);
      expect(SettingPolicy.scopeOf(key), SettingScope.secret, reason: key);
    }

    for (final key in ['toolbar_layout_device', 'sidebar_order', 'rail_hidden', 'study_jobs']) {
      expect(syncedSetting(key), isFalse, reason: key);
      expect(isSecretSetting(key), isFalse, reason: key);
      expect(SettingPolicy.scopeOf(key), SettingScope.local, reason: key);
    }
  });

  test('no secret credential pattern leaks into syncedSetting', () {
    const allowedOverlap = {'sync_signin_verifier'};
    for (final key in SettingPolicy.syncedExactKeys) {
      if (allowedOverlap.contains(key)) continue;
      if (key.startsWith('sync_cloud_')) continue;
      expect(SettingPolicy.excludedFromBackup(key), isFalse, reason: 'unexpected backup exclusion on synced key: $key');
    }
  });

  test('what the person made is in the backup, whatever its name has in it', () {
    for (final key in ['cite:passweg2019', 'cite:tokenization2021', 'cite:private2018', 'cite:pairwise2020', 'cite:identity2017', 'cite:secretan2015', 'cite:web_links', 'view:key']) {
      expect(SettingPolicy.excludedFromBackup(key), isFalse, reason: key);
      expect(SettingPolicy.scopeOf(key), SettingScope.synced, reason: key);
    }
    // (no prefix of these may cover what is a secret)
    for (final prefix in SettingPolicy.syncedPrefixes) {
      for (final secret in ['sync_', 'lock_guess', 'graph_background_', 'graph_from:', 'ice_relay', 'profile_id', 'ai_openai_key', 'caldav_password', 'mcp_token']) {
        expect(secret.startsWith(prefix) || prefix.startsWith(secret), isFalse, reason: '$prefix and $secret');
      }
    }
  });
}
