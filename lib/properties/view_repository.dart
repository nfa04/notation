import '../data/note_repository.dart';
import '../data/settings_repository.dart';
import '../data/synced_collection.dart';
import 'note_view.dart';

/// The saved views of notes (see [NoteViewDef]): backed by [SyncedCollection] under `view:<id>` so they travel
/// between the devices of a profile and are in a library backup with the other settings.
class ViewRepository {
  static const keyPrefix = 'view:';

  final SyncedCollection<NoteViewDef> _collection;

  ViewRepository(SettingsRepository settings)
      : _collection = SyncedCollection<NoteViewDef>(
          settings: settings,
          prefix: keyPrefix,
          encode: (view) => view.encode(),
          decode: (_, raw) => NoteViewDef.decode(raw),
          repoChangeId: 'views',
        );

  /// Fires after a view was saved or deleted here.
  Stream<void> get changes => _collection.changes;

  /// Every view, by name.
  Future<List<NoteViewDef>> all() async {
    final out = await _collection.all();
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  Future<NoteViewDef?> get(String id) => _collection.get(id);

  /// A view with a new id (not saved yet).
  static NoteViewDef blank(String name, {String? folderId, ViewKind kind = ViewKind.table}) =>
      NoteViewDef(id: NoteRepository.newId(), name: name, folderId: folderId, kind: kind);

  Future<void> save(NoteViewDef view) => _collection.put(view.id, view);

  Future<void> delete(String id) => _collection.delete(id);
}
