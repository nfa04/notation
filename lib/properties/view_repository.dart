import 'dart:async';

import '../data/note_repository.dart';
import '../data/repo_changes.dart';
import '../data/settings_repository.dart';
import 'note_view.dart';

/// The saved views of notes (see [NoteViewDef]): one setting each, `view:<id>` with the definition as JSON, so they travel between the
/// devices of a profile and are in a library backup with the other settings. A view that is deleted is kept as an empty setting (a removed
/// setting would come back from another device).
class ViewRepository {
  static const keyPrefix = 'view:';

  final SettingsRepository _settings;

  ViewRepository(this._settings);

  final _changes = StreamController<void>.broadcast();

  /// Fires after a view was saved or deleted here.
  Stream<void> get changes => _changes.stream;

  void _changed() {
    if (!_changes.isClosed) _changes.add(null);
    RepoChanges.shared.announce(RepoKind.setting, const ['views']);
  }

  /// Every view, by name.
  Future<List<NoteViewDef>> all() async {
    final values = await _settings.allWhere((k) => k.startsWith(keyPrefix));
    final out = [for (final v in values.values) if (v.value.isNotEmpty) ?NoteViewDef.decode(v.value)];
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  Future<NoteViewDef?> get(String id) async {
    final v = await _settings.get('$keyPrefix$id');
    return v == null || v.isEmpty ? null : NoteViewDef.decode(v);
  }

  /// A view with a new id (not saved yet).
  static NoteViewDef blank(String name, {String? folderId, ViewKind kind = ViewKind.table}) =>
      NoteViewDef(id: NoteRepository.newId(), name: name, folderId: folderId, kind: kind);

  Future<void> save(NoteViewDef view) async {
    await _settings.set('$keyPrefix${view.id}', view.encode());
    _changed();
  }

  Future<void> delete(String id) async {
    await _settings.set('$keyPrefix$id', '');
    _changed();
  }
}
