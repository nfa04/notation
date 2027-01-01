import 'package:flutter_test/flutter_test.dart';
import 'package:notes/core/setting_policy.dart';
import 'package:notes/core/setting_registry.dart';

import '../support/setting_key_scan.dart';

/// The rules by name that decided before every key was declared: the registry has to answer the same for every key the app has.
bool _bySyncList(String key) =>
    const {
      'collab_name', 'app_accent', 'app_language', 'calendar_theme', 'features_areas', 'features_enabled', 'ai_enabled', 'ai_summary_config', 'automations', 'ocr_language',
      'spell_languages', 'spell_personal', 'whisper_language', 'translate_to', 'straighten_lines', 'toolbar_layout', 'toolbar_profiles', 'sync_cloud_on', 'sync_cloud_provider',
      'sync_cloud_mode', 'sync_cloud_outside', 'native_shares', 'sync_cloud_folder', 'sync_signin_verifier', 'card_retention', 'card_new_per_day', 'focus_config',
    }.contains(key) ||
    _madePrefixes.any(key.startsWith);

const _madePrefixes = [
  'a11y_', 'study_plan:', 'course:', 'planpart:', 'handin:', 'course_ai:', 'course_colors:', 'quote_source:', 'quote_headings:', 'quote_text:', 'mock_exam:', 'focus:', 'timetable:',
  'timetable_alarm:', 'deckpub:', 'deckshare:', 'deckin:', 'courseshare:', 'brush:', 'view:', 'stylus_', 'cite:', 'citation_style',
  'automation:',
];

bool _byNameExcluded(String key) {
  if (_madePrefixes.any(key.startsWith)) return false;
  final k = key.toLowerCase();
  return RegExp(r'(token|passw|secret|credential|private|pair|identity|verifier|apikey|api_key|(^|_)key$|^key_|keystore|signin)').hasMatch(k) ||
      const {'profile_id', 'profile_ids_before', 'shared_with_me', 'google_drive_client_id', 'googledrive_client_id', 'google_drive_client_secret', 'googledrive_client_secret'}.contains(k) ||
      const ['sync_', 'lock_guess', 'graph_background_', 'graph_from:', 'ice_relay', 'acct_fp_'].any(k.startsWith) ||
      const ['_share_links', '_links'].any(k.endsWith);
}

/// A key for every declaration, the keys the app writes and names that try the rules.
const _known = [
    'a11y_big_targets', 'a11y_bold', 'a11y_contrast', 'a11y_reduce_motion', 'a11y_roomy_text', 'a11y_text_scale', 'a11y_x1', 'acct_at_x1',
    'acct_fp_x1', 'adapter_auto_new_lines', 'adapter_auto_train', 'adapter_trained_at', 'adapter_trained_lines', 'ai_enabled', 'ai_input_size',
    'ai_on_device_model', 'ai_openai_config', 'ai_openai_key', 'ai_openai_profiles', 'ai_openai_token', 'ai_own_actions', 'ai_provider',
    'ai_selection_solve_config', 'ai_summary_config', 'ai_text:', 'ai_text:x1', 'ai_x1_config', 'api_key', 'app_accent', 'app_language',
    'app_platform_look', 'assistant_agent_mode', 'assistant_chat:', 'assistant_chat:x1', 'assistant_may_edit', 'automation:x1', 'automations', 'automations_ask',
    'automations_fired', 'automations_log', 'automations_meetings', 'automations_seen', 'automations_status', 'brush:ext-token-1', 'brush:x1',
    'caldav_event_calendars', 'caldav_last_sync', 'caldav_password', 'caldav_task_calendar', 'caldav_url', 'caldav_user', 'calendar_deadline_layer',
    'calendar_theme', 'calendar_timetable_layer', 'card_new_per_day', 'card_retention', 'card_write:x1', 'citation_style',
    'citation_style_folder:f1', 'citation_style_note:n1', 'citation_stylex1', 'cite:identity2017', 'cite:pairwise2020', 'cite:passweg2019',
    'cite:private2018', 'cite:secretan2015', 'cite:tokenization2021', 'cite:web_links', 'cite:x1', 'cloud_audio_devices', 'cloud_audio_orphans',
    'cloud_history', 'cloud_layout_migrated', 'cloud_mode_cleanup', 'cloud_outside_scan', 'cloud_published', 'cloud_published_hash',
    'cloud_published_mode', 'cloud_swept_blobs', 'coach_auto_skip', 'coach_depth', 'collab_name', 'collab_server', 'course:x1', 'course_ai:x1',
    'course_colors:x1', 'courseshare:x1', 'deckin:x1', 'deckpub:x1', 'deckshare:x1', 'device_calendars', 'draw_bar_more', 'draw_phone_pins',
    'dropbox_app_key', 'dropbox_sharing', 'dropbox_uploads', 'echo_dismissed', 'echo_prefs', 'embedding_model', 'export_ai_footnotes',
    'export_choices_pdf', 'export_choices_x1', 'export_study_tape', 'extension_gallery_url', 'extension_import_map/ext:a/b/importer',
    'extension_import_map/ext:a/b/my_key', 'extension_import_map/ext:a/token/importer', 'extension_import_map/ext:x1/x1/x1',
    'extension_import_map/x1', 'extensions_dev', 'extensions_from_store', 'extensions_revoked', 'extensions_settings', 'extensions_state',
    'extensions_update_check', 'features_areas', 'features_enabled', 'features_known', 'first_day_of_week', 'first_win_note_study',
    'first_win_note_x1', 'first_win_steps_x1', 'first_wins_done', 'focus:x1', 'focus_config', 'focus_running', 'fts_indexed',
    'google_drive_client_id', 'google_drive_client_secret', 'googledrive_client_id', 'googledrive_client_secret', 'googledrive_uploads',
    'graph_background_destination', 'graph_background_enabled', 'graph_background_limit', 'graph_background_reading', 'graph_background_used',
    'graph_background_x1', 'graph_from:', 'graph_from:x1', 'hand_profile', 'handin:x1', 'handin:x1:x1', 'handwriting_quality', 'handwriting_reader',
    'handwriting_uncertainty', 'handwriting_weights', 'handwriting_word_bias', 'hidden_chat:x1', 'hidden_study:x1', 'high_refresh',
    'high_refresh_battery', 'history_budget_mb', 'ice_relay_urls', 'ice_relay_user', 'ice_relayx1', 'inbox_applied:x1', 'inbox_applied:x1:x1',
    'index_handwriting', 'intro_done', 'keyboard_shortcuts', 'links_indexed', 'lock_guess:n1', 'lock_guess:x1', 'lock_guessx1', 'margin_prefs',
    'math_model', 'math_second_look', 'math_weights', 'mcp_access', 'mcp_allow_deletions', 'mcp_enabled', 'mcp_export_folder', 'mcp_port',
    'mcp_token', 'mirror_only_auto', 'mirror_target', 'mock_exam:', 'mock_exam:x1', 'native_share_left', 'native_shares', 'nextcloud_uploads',
    'note_mode_x1', 'note_page_x1', 'notes_kind', 'notes_sort', 'notes_starred_first', 'nserver_address', 'nserver_admin', 'nserver_device_id',
    'nserver_device_sent', 'nserver_mode', 'nserver_username', 'ocr_language', 'onedrive_client_id', 'onedrive_share_links', 'onedrive_sharing',
    'onedrive_uploads', 'onion_back', 'onion_next', 'onnx_acceleration', 'onnx_pad_fixed_sizes', 'palettes', 'pdf_dpi', 'pdf_handwriting_text',
    'pen_colors', 'pen_seen', 'phone_nav', 'planpart:x1', 'profile_id', 'profile_ids_before', 'published:x1', 'quote_headings:x1', 'quote_source:',
    'quote_source:note:x1', 'quote_source:x1', 'quote_text:x1', 'quote_text:x1/', 'quote_text:x1/x1', 'rail_hidden', 'recent_searches',
    'reminders_study', 'reminders_task_time', 'reminders_tasks', 'review_typed_accents', 'review_typed_vocabulary', 's3_access_key', 's3_bucket',
    's3_endpoint', 's3_region', 's3_uploads', 'saved_searches', 'settings_advanced', 'share_s1_announced', 'share_s1_cloud_published',
    'share_s1_cloud_published_hash', 'share_s1_seen', 'share_s1_sync_manifest_marks', 'share_x1_announced', 'share_x1_cloud_audio_devices',
    'share_x1_cloud_audio_orphans', 'share_x1_cloud_layout_migrated', 'share_x1_cloud_mode_cleanup', 'share_x1_cloud_outside_scan',
    'share_x1_cloud_published', 'share_x1_cloud_published_hash', 'share_x1_cloud_published_mode', 'share_x1_cloud_swept_blobs', 'share_x1_seen',
    'share_x1_sync_manifest_marks', 'shared_with_me', 'sidebar_order', 'spell_languages', 'spell_personal', 'spell_show_checked',
    'stabiliser_strength', 'straighten_lines', 'straighten_strength', 'study_device', 'study_jobs', 'study_minutes_per_page', 'study_plan:x1',
    'study_plan_gaps_seen:x1', 'study_plans', 'study_session_running', 'study_slides_coach', 'study_tasks_here', 'stylus_barrel', 'stylus_curve',
    'stylus_fast_ink', 'stylus_fingers', 'stylus_hover', 'stylus_predict', 'stylus_predict_frames', 'stylus_pressure', 'stylus_question_mark',
    'stylus_sensitivity', 'stylus_tilt', 'stylus_x1', 'sync_audio_peers', 'sync_auto', 'sync_check', 'sync_cloud_folder', 'sync_cloud_last',
    'sync_cloud_mode', 'sync_cloud_on', 'sync_cloud_outside', 'sync_cloud_provider', 'sync_cloud_provider_device', 'sync_cloud_seen',
    'sync_device_id', 'sync_device_identity', 'sync_device_name', 'sync_device_seed', 'sync_devices', 'sync_last', 'sync_live', 'sync_lock_peers',
    'sync_manifest_marks', 'sync_profile_secret', 'sync_profile_secret_previous', 'sync_rotation', 'sync_server', 'sync_signin_seen',
    'sync_signin_verifier', 'sync_signin_via', 'sync_sound_needed', 'sync_sound_seen', 'sync_temp_devices', 'sync_x1', 'timetable:x1',
    'timetable_alarm:x1', 'toolbar_layout', 'toolbar_layout_device', 'toolbar_profiles', 'toolbar_profiles_device', 'toolbar_scope',
    'transcribe_recordings', 'translate_glossary', 'translate_language', 'translate_to', 'trash_keep_days', 'trash_last_auto_empty', 'tutor_on:x1',
    'tutor_uses_recall', 'update_check_dismissed', 'update_check_found', 'update_check_last', 'update_check_on', 'upgrade_copy_first_run',
    'view:key', 'view:x1', 'web_search', 'welcome_note', 'whisper_language', 'whisper_model', 'workspace_tabs', 'x_secret', 'zoom_box_level',
];

/// The calls that are handed their key: the key is written out (and found) where they are called, or is one of another device.
/// Before a line is added here, make sure that every key that can arrive there is declared.
const _handed = {
  r"""ai/ai_service.dart: template.task.settingsKey""",
  r"""ai/tutor.dart: key""",
  r"""citations/citation_repository.dart: '$prefix$id'""",
  r"""collab/collab_service.dart: key""",
  r"""collab/notation_server_storage.dart: k""",
  r"""collab/s3_storage.dart: k""",
  r"""collab/share_storage.dart: _key""",
  r"""collab/share_storage.dart: this._key""",
  r"""data/app_database.dart: key""",
  r"""data/automation_rules.dart: key""",
  r"""data/brush_library.dart: key""",
  r"""data/hidden_text.dart: '$prefix\uffff'""",
  r"""data/hidden_text.dart: key""",
  r"""data/hidden_text.dart: prefix""",
  r"""data/locked_graphs.dart: r['key']""",
  r"""data/locked_study.dart: key""",
  r"""data/open_notes_copy.dart: key""",
  r"""data/open_notes_copy.dart: prefix""",
  r"""data/open_notes_copy.dart: r['key']""",
  r"""data/picture_refs.dart: k.prefix""", // (of documentKinds)
  r"""devicesync/sync_devices.dart: key""",
  r"""devicesync/sync_library.dart: s.key""",
  r"""extensions/extension_service.dart: key""",
  r"""nativeshare/shared_extras.dart: s.key""",
  r"""review/deck_share.dart: key""",
  r"""review/quote_store.dart: key""",
  r"""screens/background_reading_settings.dart: key""",
  r"""screens/editor/editor_study_tools.dart: key""",
  r"""search/search_memory.dart: key""",
  r"""style/accessibility.dart: key""",
  r"""style/stylus_settings.dart: key""",
  r"""sync/caldav_service.dart: k""",
  r"""web_search/web_search_settings.dart: key""",
};

void main() {
  test('every key the app has syncs and is backed up as it did before the keys were declared', () {
    for (final key in _known) {
      expect(SettingPolicy.isSynced(key), _bySyncList(key), reason: 'sync: $key');
      expect(SettingPolicy.excludedFromBackup(key), _byNameExcluded(key), reason: 'backup: $key');
      expect(SettingPolicy.excludedFromRestore(key), _byNameExcluded(key), reason: 'restore: $key');
    }
  });

  test('every settings key the code reads or writes is declared', () {
    final scan = SettingKeyScan.of('lib');
    expect(scan.found.length, greaterThan(400), reason: 'the search for keys finds too little: see test/support/setting_key_scan.dart');
    final undeclared = <String>{
      for (final f in scan.found)
        // (a key that begins with a made part is one that a shared folder has too)
        for (final key in f.key.startsWith('*') ? [f.key.substring(1), 'share_x1_${f.key.substring(1)}'] : [f.key])
          if (settingKeyFor(key.replaceAll('*', 'x1')) == null) '${f.key}  (${f.where})',
    };
    expect(undeclared, isEmpty,
        reason: 'These settings keys are not declared in lib/core/setting_registry.dart. Add each one there and say whether it syncs and whether a backup carries it '
            '(never for a password, token, id of this device, or anything made from one). An undeclared key is not synced and not written into a backup.');
    expect({for (final u in scan.unclear) if (!_handed.contains(u.call)) '${u.call}  (${u.where})'}, isEmpty,
        reason: 'The key of these calls cannot be told from the source. Write it as a literal or a constant; if the call is handed its key, add the line to '
            '_handed in this test and check that every key that can get there is declared.');
  });

  test('a key that is not declared stays on the device and out of a backup', () {
    for (final key in ['only_here', 'foo_bar', 'x_token']) {
      expect(settingKeyFor(key), isNull, reason: key);
      expect(SettingPolicy.isSynced(key), isFalse, reason: key);
      expect(SettingPolicy.excludedFromBackup(key), isTrue, reason: key);
    }
    // (a restore brings it back: it may be what another version kept; a secret it does not)
    expect(SettingPolicy.excludedFromRestore('only_here'), isFalse);
    expect(SettingPolicy.excludedFromRestore('x_token'), isTrue);
    expect(SettingPolicy.isUnknown('only_here'), isTrue);
    expect(SettingPolicy.isUnknown('x_token'), isFalse);
  });

  test('each key or prefix is declared once', () {
    final names = [for (final k in settingKeys) '${k.prefix} ${k.name} ${k.suffix}'];
    expect(names.toSet().length, names.length);
    for (final k in settingKeys) {
      expect(k.about, isNotEmpty, reason: k.name);
    }
  });
}
