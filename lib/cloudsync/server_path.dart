import 'folder_sync.dart';

/// The id of the cloud service that is the Notation server (see `main.dart`).
const notationServerProviderId = 'notation-server';

/// Where the note [noteId] is in the store of the Notation server account, the path its live room is named by (`Notation Sync/Biology/Cell.notation`
/// for readable sync, or `blind/<noteId>` for sealed sync); null when it is not there to be found: the cloud sync is off ([providerId] null)
/// or goes to another service, the account cannot do rooms ([roomsPossible]), or (for readable sync) the note was not uploaded yet.
///
/// [serverRoomsOffered] is the part that does not depend on the note: whether notes can be on the server like this at all.
Future<String?> serverPathOfNote(
  String noteId, {
  required String? providerId,
  required bool encrypted,
  required String folder,
  required bool roomsPossible,
  required Future<String?> Function(String key) get,
}) async {
  if (!serverRoomsOffered(providerId: providerId, encrypted: encrypted, roomsPossible: roomsPossible)) return null;
  if (encrypted) return 'blind/$noteId';
  final file = await FolderSync.publishedNoteFile(get, noteId, place: '$providerId/$folder');
  return file == null ? null : '$folder/$file';
}

/// Whether the notes of this device can be edited live on the Notation server: the sync goes to it and the account has rooms.
bool serverRoomsOffered({required String? providerId, required bool encrypted, required bool roomsPossible}) => providerId == notationServerProviderId && roomsPossible;
