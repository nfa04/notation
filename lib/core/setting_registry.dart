/// Every key of the `settings` table, declared once: whether it syncs, whether a library backup carries it, and what it is.
///
/// A key that is not here never syncs and is not written into a backup. `test/core/setting_registry_test.dart` searches `lib/` for the
/// keys the app reads and writes and fails for one that is missing.
library;

import 'deck_keys.dart';
import 'field_merge.dart';
import 'quote_keys.dart';

/// Whether a library backup carries a key.
enum SettingBackup {
  /// Written into a backup and restored from one.
  kept,

  /// A credential, an identity, state of this device, or what a restore must not overwrite.
  never,

  /// The rest of the key is a name that something else chose (an extension): left out when the whole key reads like that of a secret.
  keptUnlessSecretName,
}

/// One declaration: an exact key, or (with [prefix]) every key that starts with [name] and, where given, ends with [suffix].
class SettingKey {
  final String name;
  final bool prefix;
  final String suffix;
  final bool synced;
  final SettingBackup backup;

  /// A key that a shared folder also has of its own, as `share_<id>_<name>` (see `FolderSync.keyPrefix`): that one stays on the device
  /// and is in a backup.
  final bool perShare;
  final String about;

  const SettingKey(this.name, this.about, {this.prefix = false, this.suffix = '', this.synced = false, this.backup = SettingBackup.kept, this.perShare = false});

  bool matches(String key) => prefix ? key.length >= name.length + suffix.length && key.startsWith(name) && key.endsWith(suffix) : key == name;
}

/// Travels between the devices of the profile, and is in a backup.
const _synced = _Synced();

class _Synced {
  const _Synced();
  SettingKey call(String name, String about, {SettingBackup backup = SettingBackup.kept}) => SettingKey(name, about, synced: true, backup: backup);
  SettingKey prefix(String name, String about) => SettingKey(name, about, prefix: true, synced: true);
}

SettingKey _local(String name, String about, {bool perShare = false}) => SettingKey(name, about, perShare: perShare);
SettingKey _localPrefix(String name, String about, {String suffix = ''}) => SettingKey(name, about, prefix: true, suffix: suffix);
SettingKey _never(String name, String about) => SettingKey(name, about, backup: SettingBackup.never);
SettingKey _neverPrefix(String name, String about) => SettingKey(name, about, prefix: true, backup: SettingBackup.never);

// ---- what a person made: kinds of documents, kept as JSON under a prefix of the settings

/// What a document holds of notes. A lock goes by it: what a kind says here is what is left out of everything that is sent, taken into
/// the encrypted block of a locked note, and removed from a copy of the library.
sealed class Holds {
  const Holds();
}

/// No words and no picture of a note (it may name one by its id).
final class HoldsNothing extends Holds {
  const HoldsNothing();
}

/// A document of such a kind can be words of one note: then it goes with the note as a whole. [ofNotes] says whether [key] is one of
/// [notes].
final class KeyedByNote extends Holds {
  final bool Function(String key, Set<String> notes) ofNotes;
  const KeyedByNote(this.ofNotes);
}

/// Parts of a document are of notes. `LockedOutgoing`, `LockedStudy` and `referencedPictures` each say, for every [Embedded], which.
final class Embeds extends Holds {
  final Embedded what;
  const Embeds(this.what);
}

enum Embedded { exam, plan }

/// Stays on its device, where `HiddenText` encrypts what drew on a locked note.
final class SealedOnDevice extends Holds {
  const SealedOnDevice();
}

/// How a document says that it was removed. (A setting that is simply deleted would come back from the next device.)
enum DocumentRemoval {
  /// The value is empty.
  emptyValue,

  /// The value is an object with `"removed": true`.
  removedMember,

  /// The value is an object with `"deleted": true`.
  deletedMember,

  /// Never removed, only changed; or the setting itself is deleted and the document does not travel.
  none,
}

/// How two versions of one document are put together.
enum DocumentMerge {
  /// The one written later is taken as a whole.
  latest,

  /// The app merges them itself (study plans: `StudyPlanner.takeSynced`).
  own,

  /// Field by field, by the clocks kept in the value (see `field_merge.dart`); the kind says its [DocumentKind.shape].
  fields,
}

/// One kind of document: every key that starts with [prefix].
class DocumentKind {
  final String prefix;
  final String about;
  final Holds holds;
  final bool synced;
  final DocumentRemoval removal;
  final DocumentMerge merge;

  /// What in a document is a field of its own, for [DocumentMerge.fields].
  final DocumentShape? shape;

  /// The member of the value that says which form it has; null: it says none.
  final String? versionMember;

  /// Whether a document names pictures of the card picture store, which are then not cleaned away.
  final bool namesPictures;

  /// Whether its documents can be large: they are not read ahead at the start.
  final bool large;

  const DocumentKind(this.prefix, this.about, {required this.holds, this.synced = true, this.removal = DocumentRemoval.none, this.merge = DocumentMerge.latest, this.shape, this.versionMember, this.namesPictures = false, this.large = false});
}

const _nothing = HoldsNothing();

bool _quotesOf(String key, Set<String> notes) => notes.contains(quoteContentNote(key));
bool _deckOf(String key, Set<String> notes) => notes.any((n) => key == 'deckshare:${deckBundleId(n)}');

/// A new thing a person makes is declared here (not as a plain [SettingKey]).
const documentKinds = <DocumentKind>[
  DocumentKind('study_plan:', 'Study plans (StudyPlanner).', holds: Embeds(Embedded.plan), removal: DocumentRemoval.deletedMember, merge: DocumentMerge.own, versionMember: 'v'),
  DocumentKind('course:', 'Courses (CourseRepository).', holds: _nothing, removal: DocumentRemoval.removedMember, merge: DocumentMerge.fields, shape: DocumentShape(lists: {'parts'}, sets: {'plans'})),
  DocumentKind('planpart:', 'The course a study plan is of.', holds: _nothing),
  DocumentKind('handin:', 'Hand-ins of a course.', holds: _nothing),
  DocumentKind('course_ai:', 'The role of the AI in a course (AiRoleRepository).', holds: _nothing),
  DocumentKind('course_colors:', 'What the highlight colours mean in a course (QuoteStore).', holds: _nothing),
  DocumentKind('quote_source:', 'The source a quote is of.', holds: _nothing),
  DocumentKind(quoteHeadingsPrefix, 'The headings the quotes of a note were put under.', holds: KeyedByNote(_quotesOf)),
  DocumentKind(quoteTextPrefix, 'Words typed where a scan could not be read.', holds: KeyedByNote(_quotesOf)),
  DocumentKind('mock_exam:', 'Practice exams.', holds: Embeds(Embedded.exam), removal: DocumentRemoval.removedMember, namesPictures: true, merge: DocumentMerge.fields, shape: DocumentShape(maps: {'q', 'answers', 'pics', 'marks'}, sets: {'flags', 'made'}, writeOnce: {'start', 'end'}), large: true),
  DocumentKind('focus:', 'Stretches of the focus timer (FocusRepository).', holds: _nothing),
  DocumentKind('timetable:', 'Class timetables (TimetableRepository).', holds: _nothing, removal: DocumentRemoval.removedMember, merge: DocumentMerge.fields, shape: DocumentShape(lists: {'slots'}, order: {'slots': ['day', 'from']})),
  DocumentKind('timetable_alarm:', 'Reminders of a timetable.', holds: _nothing),
  DocumentKind('deckpub:', 'Decks given to others (DeckShare).', holds: _nothing, removal: DocumentRemoval.emptyValue),
  // (a bundle carries its pictures inside itself)
  DocumentKind('deckshare:', 'Shared decks.', holds: KeyedByNote(_deckOf), versionMember: 'v', large: true),
  DocumentKind('deckin:', 'Decks followed.', holds: _nothing),
  DocumentKind('courseshare:', 'Shared course notebooks (SharedExtras).', holds: _nothing),
  DocumentKind('automation:', 'One automation rule each (AutomationRules).', holds: _nothing, removal: DocumentRemoval.emptyValue),
  DocumentKind('brush:', 'Designed brushes (BrushLibrary).', holds: _nothing, removal: DocumentRemoval.removedMember),
  DocumentKind('view:', 'Saved views (ViewRepository).', holds: _nothing, removal: DocumentRemoval.emptyValue),
  DocumentKind('cite:', 'The sources of the citation library (CitationRepository).', holds: _nothing, removal: DocumentRemoval.emptyValue),
  DocumentKind('citation_style', 'The citation style, of the library, a note or a folder.', holds: _nothing, removal: DocumentRemoval.emptyValue),
  DocumentKind('assistant_chat:', 'Conversations with the assistant.', holds: SealedOnDevice(), synced: false, large: true),
  DocumentKind('hidden_chat:', 'Messages that drew on a locked note (encrypted).', holds: SealedOnDevice(), synced: false, large: true),
  DocumentKind('hidden_study:', 'Study content made from a locked note (encrypted).', holds: SealedOnDevice(), synced: false, large: true),
];

final List<DocumentKind> _kindsLongestFirst = [...documentKinds]..sort((a, b) => b.prefix.length - a.prefix.length);

/// The kind of document [key] is, or null when it is none.
DocumentKind? documentKindFor(String key) {
  for (final k in _kindsLongestFirst) {
    if (key.startsWith(k.prefix)) return k;
  }
  return null;
}

/// The declarations. Where two match a key, an exact one wins over a prefix, and a longer prefix over a shorter one.
final List<SettingKey> settingKeys = List.unmodifiable(<SettingKey>[
  // ---- synced: how the app looks and behaves for the person
  _synced('collab_name', 'The name of the person, shown to others.'),
  _synced('app_accent', 'The accent colour.'),
  _synced('app_language', 'The language of the app.'),
  _synced('calendar_theme', 'The look of the calendar.'),
  _synced('features_areas', 'What the person uses the app for.'),
  _synced('features_enabled', 'The features that are switched on.'),
  _synced('ai_enabled', 'Whether AI features are shown.'),
  _synced('ai_summary_config', 'The prompt for summaries.'),
  _synced('automations', 'The automation rules as one list, for versions up to 0.3 (see AutomationRules).'),
  _synced('ocr_language', 'The language scans are read in.'),
  _synced('spell_languages', 'The dictionaries of the spell check.'),
  _synced('spell_personal', 'The words the person added to the dictionary.'),
  _synced('whisper_language', 'The language recordings are read in.'),
  _synced('translate_to', 'The language last translated to.'),
  _synced('straighten_lines', 'Whether drawn lines are straightened.'),
  _synced('toolbar_layout', 'The tools of the editor bar.'),
  _synced('toolbar_profiles', 'The saved sets of the editor bar.'),
  _synced('native_shares', 'The folders and notes shared through a cloud account.'),
  _synced('card_retention', 'How much of the cards should be remembered.'),
  _synced('card_new_per_day', 'New cards a day.'),
  _synced('focus_config', 'The lengths of the focus timer.'),
  // (synced, but a restore onto another profile must not take over its cloud sync or its sign-in)
  _synced('sync_cloud_on', 'Whether cloud sync is on.', backup: SettingBackup.never),
  _synced('sync_cloud_provider', 'The cloud account that is synced with.', backup: SettingBackup.never),
  _synced('sync_cloud_mode', 'Encrypted or readable cloud sync.', backup: SettingBackup.never),
  _synced('sync_cloud_outside', 'Whether changes made in the cloud folder by others are taken in.', backup: SettingBackup.never),
  _synced('sync_cloud_folder', 'The folder of the cloud sync.', backup: SettingBackup.never),
  _synced('sync_signin_verifier', 'What a recovery key is checked against.', backup: SettingBackup.never),

  // ---- synced: preferences whose key ends in a name
  _synced.prefix('a11y_', 'Accessibility settings.'),
  _synced.prefix('stylus_', 'Stylus settings.'),

  // ---- what the person made (see [documentKinds])
  for (final k in documentKinds) SettingKey(k.prefix, k.about, prefix: true, synced: k.synced),

  // ---- this device: look and layout
  _local('app_platform_look', 'The platform look.'),
  _local('calendar_deadline_layer', 'Whether deadlines are shown in the calendar.'),
  _local('calendar_timetable_layer', 'Whether the timetable is shown in the calendar.'),
  _local('draw_bar_more', 'Whether the drawing bar is unfolded.'),
  _local('draw_phone_pins', 'The tools pinned on a phone.'),
  _local('echo_dismissed', 'Echoes that were closed.'),
  _local('echo_prefs', 'What echoes are shown.'),
  _local('first_day_of_week', 'The first day of the week.'),
  _local('first_wins_done', 'The first steps that were done.'),
  _localPrefix('first_win_note_', 'The note made for a first step.'),
  _localPrefix('first_win_steps_', 'The first steps ticked off.'),
  _local('high_refresh', 'Whether the fast rate of the screen is asked for.'),
  _local('high_refresh_battery', 'Below which battery level it is not.'),
  _local('intro_done', 'Whether the introduction was seen.'),
  _local('keyboard_shortcuts', 'Changed keyboard shortcuts.'),
  _local('margin_prefs', 'What the margin shows.'),
  _localPrefix('note_mode_', 'The mode a note was left in.'),
  _localPrefix('note_page_', 'The page a note was left on.'),
  _local('notes_kind', 'Which notes a folder shows.'),
  _local('notes_sort', 'How notes are sorted.'),
  _local('notes_starred_first', 'Whether starred notes come first.'),
  _local('onion_back', 'Pages shown through, backwards.'),
  _local('onion_next', 'Pages shown through, forwards.'),
  _local('palettes', 'Imported colour palettes.'),
  _local('pen_colors', 'Pen colours that were added.'),
  _local('pen_seen', 'Whether a pen was ever used here.'),
  _local('phone_nav', 'The navigation on a phone.'),
  _local('rail_hidden', 'Whether the sidebar is hidden.'),
  _local('recent_searches', 'Recent searches.'),
  _local('saved_searches', 'Saved searches.'),
  _local('settings_advanced', 'Whether advanced settings are shown.'),
  _local('sidebar_order', 'The order of the sidebar.'),
  _local('stabiliser_strength', 'The line stabiliser.'),
  _local('straighten_strength', 'How much lines are straightened.'),
  _local('toolbar_layout_device', 'The editor bar of this device.'),
  _local('toolbar_profiles_device', 'The saved sets of this device.'),
  _local('toolbar_scope', 'Whether the editor bar is per device.'),
  _local('welcome_note', 'The welcome note that was made.'),
  _local('workspace_tabs', 'The open tabs.'),
  _local('zoom_box_level', 'The zoom of the writing box.'),

  // ---- this device: choices and state of features
  _local('features_known', 'The features this device has seen.'),
  _local('transcribe_recordings', 'Whether recordings are read by themselves.'),
  _local('translate_language', 'The language of the translate dialog.'),
  _local('translate_glossary', 'Words with a set translation.'),
  _local('spell_show_checked', 'Whether checked words are shown.'),
  _local('index_handwriting', 'Whether handwriting is read for the search.'),
  _local('pdf_dpi', 'The sharpness of PDF pages.'),
  _local('pdf_handwriting_text', 'Whether exported PDFs carry the text of handwriting.'),
  _local('export_ai_footnotes', 'Whether exports footnote what AI wrote.'),
  _local('export_study_tape', 'Whether exports keep study tape.'),
  _localPrefix('export_choices_', 'What was last chosen when exporting.'),
  _local('history_budget_mb', 'How much room earlier versions may take.'),
  _local('trash_keep_days', 'How long the trash is kept.'),
  _local('trash_last_auto_empty', 'When the trash was last emptied by itself.'),
  _local('reminders_tasks', 'Whether tasks remind.'),
  _local('reminders_task_time', 'When in the day they do.'),
  _local('reminders_study', 'Whether studying reminds.'),
  _local('update_check_on', 'Whether updates are looked for.'),
  _local('update_check_last', 'When they were last looked for.'),
  _local('update_check_found', 'The newer version found.'),
  _local('update_check_dismissed', 'The version that was waved away.'),

  // ---- this device: study
  _local('coach_auto_skip', 'Whether the coach skips pages by itself.'),
  _local('coach_depth', 'How deep the coach goes.'),
  _localPrefix('card_write:', 'Whether the cards of a group are answered by writing.'),
  _local('focus_running', 'The focus timer that runs here.'),
  _local('review_typed_accents', 'Whether typed answers need accents.'),
  _local('review_typed_vocabulary', 'Whether vocabulary is typed.'),
  _local('study_device', 'The name of this device in study plans.'),
  _local('study_jobs', 'Jobs that run or wait (JobRunner).'),
  _local('study_minutes_per_page', 'The reading pace.'),
  _localPrefix('study_plan_gaps_seen:', 'Gaps of a plan that were shown.'),
  _local('study_plans', 'Study plans of older versions.'),
  _local('study_session_running', 'The study session that runs here.'),
  _local('study_slides_coach', 'Whether slides are studied with the coach.'),
  _local('study_tasks_here', 'Whether this device makes the to-dos of plans.'),

  // ---- this device: AI and recognition
  _local('ai_provider', 'Which AI is used.'),
  _local('ai_openai_profiles', 'The AI services that were set up (their keys are in the key store).'),
  _localPrefix('ai_', 'The prompts of the AI features (AiTask.settingsKey) and the service set up by older versions.', suffix: '_config'),
  _localPrefix('ai_text:', 'Changed instructions to the model (AiTexts).'),
  _local('ai_input_size', 'How much text the model is given.'),
  _local('ai_own_actions', 'The person\'s own AI actions.'),
  _local('ai_on_device_model', 'The model on this device.'),
  _local('embedding_model', 'The model for the search by meaning.'),
  _local('whisper_model', 'The model for recordings.'),
  _local('web_search', 'How the web is looked up.'),
  _local('tutor_uses_recall', 'Whether the tutor knows what was remembered.'),
  _local('assistant_may_edit', 'Whether the assistant may change notes.'),
  _local('assistant_agent_mode', 'The Ask or Agent switch of older versions.'),
  _local('assistant_follow_concepts', 'Whether the assistant follows the connections between concepts.'),
  _localPrefix('tutor_on:', 'What the tutor works on in a note.'),
  _local('handwriting_reader', 'The handwriting model.'),
  _local('handwriting_quality', 'Its quality.'),
  _local('handwriting_weights', 'Its size.'),
  _local('handwriting_uncertainty', 'When a reading is marked as unsure.'),
  _local('handwriting_word_bias', 'Whether known words are preferred.'),
  _local('hand_profile', 'The person\'s handwriting, for writing like it.'),
  _local('math_model', 'The formula model.'),
  _local('math_weights', 'Its size.'),
  _local('math_second_look', 'Whether formulas are read twice.'),
  _local('adapter_auto_train', 'Whether the reader learns the handwriting by itself.'),
  _local('adapter_auto_new_lines', 'Lines since it last learned.'),
  _local('adapter_trained_lines', 'Lines it learned from.'),
  _local('adapter_trained_at', 'When it did.'),
  _local('onnx_acceleration', 'Whether models may use an accelerator.'),
  _local('onnx_pad_fixed_sizes', 'Whether inputs are padded to fixed sizes.'),
  _neverPrefix('graph_background_', 'Consent to reading notes for the graph in the background, and its use.'),
  _neverPrefix('graph_from:', 'What a graph was made of (hashes of the text).'),

  // ---- this device: the library
  _local('links_indexed', 'Whether the links of notes were indexed.'),
  _local('fts_indexed', 'Whether the text of notes was indexed.'),
  _local('upgrade_copy_first_run', 'Since when the copy from before an upgrade is kept.'),
  _localPrefix('published:', 'The page a note was published as.'),
  _localPrefix('inbox_applied:', 'Changes taken from the inbox of a shared note.'),
  _never('shared_with_me', 'Notes others shared.'),
  _never('profile_id', 'The id of the person.'),
  _never('db_cleanup', 'Whether the database file still has to be rewritten once (see `DatabaseCleanup`).'),
  _never('db_checkpoint_pending', 'That the write-ahead log still has to be cut off (see `ScrubCheckpoint`).'),
  _never('profile_ids_before', 'The ids this device had before it took over another profile.'),

  // ---- this device: automations
  _local('automations_ask', 'Questions an automation asked.'),
  _local('automations_fired', 'When rules last ran here.'),
  _local('automations_log', 'What rules did here.'),
  _local('automations_meetings', 'Meetings a note was made for.'),
  _local('automations_seen', 'What rules have seen here.'),
  _local('automations_status', 'How the last run of a rule went.'),

  // ---- this device: extensions
  _local('extensions_state', 'Which extensions are on, and what they may do.'),
  _local('extensions_revoked', 'Extensions taken back by the store.'),
  _local('extensions_from_store', 'Which came from the store.'),
  _local('extensions_update_check', 'When updates were last looked for.'),
  _local('extensions_dev', 'Folders of extensions being written.'),
  _local('extensions_settings', 'Settings of extensions (their secrets are in the key store).'),
  _local('extension_gallery_url', 'The address of another gallery.'),
  const SettingKey('extension_import_map/', 'What an importer of an extension made before.', prefix: true, backup: SettingBackup.keptUnlessSecretName),

  // ---- accounts and services (passwords and tokens are in the key store)
  _local('caldav_url', 'The calendar account.'),
  _local('caldav_user', 'Its user.'),
  _local('caldav_task_calendar', 'Its calendar for tasks.'),
  _local('caldav_event_calendars', 'Its calendars for events.'),
  _local('caldav_last_sync', 'When it was last synced.'),
  _local('device_calendars', 'The calendars of the device that are shown.'),
  _local('mirror_target', 'Where tasks are put as events.'),
  _local('mirror_only_auto', 'Which tasks are.'),
  _local('mcp_enabled', 'Whether the MCP server runs.'),
  _local('mcp_port', 'Its port.'),
  _local('mcp_access', 'Read or write.'),
  _local('mcp_allow_deletions', 'Whether it may delete.'),
  _local('mcp_export_folder', 'Where it may export to.'),
  _local('collab_server', 'Another server for live sessions.'),
  _neverPrefix('ice_relay', 'The relay for live sessions, with its user.'),
  _local('s3_endpoint', 'The S3 account.'),
  _local('s3_region', 'Its region.'),
  _local('s3_bucket', 'Its bucket.'),
  _never('s3_access_key', 'Its access key id.'),
  _local('s3_uploads', 'Copies put there, to take off again.'),
  _local('nextcloud_uploads', 'Copies put there, to take off again.'),
  _local('dropbox_uploads', 'Copies put there, to take off again.'),
  _local('onedrive_uploads', 'Copies put there, to take off again.'),
  _local('googledrive_uploads', 'Copies put there, to take off again.'),
  _local('dropbox_sharing', 'Whether sharing was granted.'),
  _local('onedrive_sharing', 'Whether sharing was granted.'),
  _never('dropbox_app_key', 'An own app registration.'),
  _local('onedrive_client_id', 'An own app registration.'),
  _never('googledrive_client_id', 'An own app registration.'),
  _never('google_drive_client_id', 'An own app registration.'),
  _never('googledrive_client_secret', 'Its secret.'),
  _never('google_drive_client_secret', 'Its secret.'),
  _never('onedrive_share_links', 'Links that shares gave out.'),
  _local('nserver_address', 'The Notation server.'),
  _local('nserver_username', 'The account there.'),
  _local('nserver_mode', 'Blind or transparent.'),
  _local('nserver_device_id', 'The id of this device there.'),
  _local('nserver_admin', 'Whether the account is an administrator.'),
  _local('nserver_device_sent', 'What the server was last told of this device.'),
  _localPrefix('acct_at_', 'When an account was last changed, for giving it to another device.'),
  _neverPrefix('acct_fp_', 'What an account was last seen to hold, on this device.'),
  _local('native_share_left', 'Shares that were left.'),

  // ---- device sync and cloud folders
  _neverPrefix('sync_', 'State of the device and cloud sync: identity, devices, marks. (The synced `sync_*` keys are declared above.)'),
  _neverPrefix('lock_guess', 'Wrong guesses at a lock.'),
  _local('cloud_published', 'What was put in the cloud folder.', perShare: true),
  _local('cloud_published_mode', 'How.', perShare: true),
  _local('cloud_published_hash', 'The manifest that was put there.', perShare: true),
  _local('cloud_audio_devices', 'Which devices sync recordings.', perShare: true),
  _local('cloud_audio_orphans', 'Sound files to take off.', perShare: true),
  _local('cloud_layout_migrated', 'Whether the folder has the current layout.', perShare: true),
  _local('cloud_outside_scan', 'What the folder held, to see changes of others.', perShare: true),
  _local('cloud_swept_blobs', 'When unused files were last taken off.', perShare: true),
  _local('cloud_mode_cleanup', 'Files to take off after a change of mode.', perShare: true),
  _local('cloud_history', 'What of the history was sent.'),
  // (a share's own marks of what it has seen; the device sync's are under `sync_`)
  _localPrefix('share_', 'The marks of a shared folder.', suffix: '_sync_manifest_marks'),
  _localPrefix('share_', 'What a shared folder was told of this device.', suffix: '_announced'),
  _localPrefix('share_', 'What a shared folder held.', suffix: '_seen'),
]);

final Map<String, SettingKey> _exact = {for (final k in settingKeys) if (!k.prefix) k.name: k};
final List<SettingKey> _prefixes = [for (final k in settingKeys) if (k.prefix) k]..sort((a, b) => (b.name.length + b.suffix.length) - (a.name.length + a.suffix.length));

/// The declaration of [key]; null when it has none.
SettingKey? settingKeyFor(String key) {
  final exact = _exact[key];
  if (exact != null) return exact;
  if (key.startsWith('share_')) {
    for (final k in _exact.values) {
      if (k.perShare && key.endsWith('_${k.name}')) return _shareOwn;
    }
  }
  for (final k in _prefixes) {
    if (k.matches(key)) return k;
  }
  return null;
}

const _shareOwn = SettingKey('share_', 'The state of one shared folder (see SettingKey.perShare).', prefix: true);
