import '../data/note_repository.dart';
import '../l10n/language.dart';
import 'package:notation_content/models/page_format.dart';

/// A new, empty board (an infinite canvas for note cards and the connectors between them), in [folderId]. Returns its id.
Future<String> createBoard(NoteRepository repository, {String? folderId}) async {
  final id = await repository.createNote(title: tr('Board'), folderId: folderId);
  final note = (await repository.loadNote(id))!;
  note.pageFormat = PageFormat.board;
  await repository.saveNote(note);
  return id;
}
