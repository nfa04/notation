import 'package:sqflite_common_ffi/sqflite_ffi.dart' show Database;

import '../../algebra/chemistry.dart' show chemistryChecking;
import '../../citations/citation_repository.dart';
import '../../citations/citation_service.dart';
import '../../features/feature.dart';
import 'package:notation_content/models/authorship.dart';
import '../../profile/user_profile.dart';
import '../../data/settings_repository.dart';
import '../../data/note_repository.dart';

/// Who the person is, which tools they want, and the sources they cite.
class PersonModule {
  final Authorship authorship;
  final UserProfile profile;
  final FeatureSettings features;
  final CitationService citations;

  PersonModule._(this.authorship, this.profile, this.features, this.citations);

  factory PersonModule({required Database db, required SettingsRepository settings, required NoteRepository repository}) {
    // who the person is (a name and an id of their own), and which tools they want
    final authorship = Authorship();
    final profile = UserProfile(settings.get, settings.set, authorship: authorship);
    final features = FeatureSettings(settings.get, settings.set);
    // the chemistry pack of the maths checker follows the use area (the sciences)
    features.addListener(() => chemistryChecking = features.chemistry);
    final citations = CitationService(
      CitationRepository(settings, legacy: db),
      enabled: () => features.on(Feature.citations),
      // the folders a note is in, nearest first, for the style a folder chooses
      folderChain: (noteId) async {
        final folders = {for (final f in await repository.listFolders()) f.id: f.parentId};
        final chain = <String>[];
        for (var id = (await repository.noteInfo(noteId))?.folderId; id != null && !chain.contains(id); id = folders[id]) {
          chain.add(id);
        }
        return chain;
      },
      // where each source is cited, for the library
      citedIn: (isSource) async {
        final titles = {for (final n in await repository.listNotes()) n.id: n.title};
        final out = <String, List<NoteRef>>{};
        for (final e in (await repository.knowledge.noteCitations(isSource: isSource)).entries) {
          for (final key in e.value) {
            (out[key] ??= []).add((id: e.key, title: titles[e.key] ?? ''));
          }
        }
        return out;
      },
    );
    return PersonModule._(authorship, profile, features, citations);
  }
}
