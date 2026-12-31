import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../data/settings_repository.dart';

/// How the assistant takes part in the work of a course (problem sheets, essays, exam sheets): a student chooses it per course.
enum AiRole {
  /// The default: the person tries first; a draft or a solution is offered after an attempt, or when it is asked for.
  youFirst('You do it first', 'You try first. A draft or solution is offered after your attempt, or when you ask for it.'),

  /// The assistant offers a first version at once.
  draftFirst('Drafts first', 'The assistant offers a first version at once, for you to work from.');

  const AiRole(this.title, this.description);

  /// English source texts, shown through `tr()`.
  final String title, description;

  /// The role called [name]; [youFirst] for none or one this version does not know.
  static AiRole byName(Object? name) => values.firstWhere((r) => r.name == name, orElse: () => youFirst);
}

/// The folder of the course that a note in [folderId] belongs to: that folder or the nearest folder around it that is one of [courses]
/// (a course has the notes of its subfolders too, as in `ChatScope.notes`); null outside a course. [parents] is the folder around each
/// folder. Folders that are each other's parents (as two devices can make them) end the walk.
String? courseFolderOf(String? folderId, Map<String, String?> parents, Set<String> courses) {
  final seen = <String>{};
  for (var id = folderId; id != null && seen.add(id); id = parents[id]) {
    if (courses.contains(id)) return id;
  }
  return null;
}

/// The [AiRole] chosen for each course, kept in the settings as `course_ai:<folder id>` (synced to the person's other devices, not told
/// to those a course is shared with).
///
/// It is a setting of its own and not a part of `Course.toJson`: an older version of the app that saves a course drops the fields it does
/// not know, which would lose the choice.
class AiRoleRepository extends ChangeNotifier {
  static const keyPrefix = 'course_ai:';

  final SettingsRepository settings;
  StreamSubscription<String>? _sync;

  AiRoleRepository(this.settings) {
    _sync = settings.changedBySync.listen((key) {
      if (key.startsWith(keyPrefix)) unawaited(load());
    });
  }

  Map<String, AiRole> _roles = const {};

  /// The role of the course in [folderId] (the default when none was chosen).
  AiRole roleOf(String? folderId) => _roles[folderId] ?? AiRole.youFirst;

  /// The role for a note in [folderId]: that of the course it belongs to (see [courseFolderOf]), the default outside a course.
  AiRole roleIn(String? folderId, Map<String, String?> parents, Set<String> courses) => roleOf(courseFolderOf(folderId, parents, courses));

  Future<void> load() async {
    final all = await settings.under(keyPrefix);
    _roles = {for (final e in all.entries) e.key.substring(keyPrefix.length): AiRole.byName(_decode(e.value.value)['role'])};
    notifyListeners();
  }

  Future<void> save(String folderId, AiRole role) async {
    // (fields a newer version keeps beside the role stay)
    final old = _decode(await settings.get('$keyPrefix$folderId'));
    await settings.set('$keyPrefix$folderId', jsonEncode({...old, 'role': role.name}));
    _roles = {..._roles, folderId: role};
    notifyListeners();
  }

  static Map<String, Object?> _decode(String? text) {
    try {
      final j = text == null ? null : jsonDecode(text);
      return j is Map ? j.cast<String, Object?>() : const {};
    } on FormatException {
      return const {};
    }
  }

  @override
  void dispose() {
    _sync?.cancel();
    super.dispose();
  }
}
