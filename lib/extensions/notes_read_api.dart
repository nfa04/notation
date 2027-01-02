import 'dart:math' as math;

import '../ai/document_index.dart';
import '../ai/note_knowledge.dart';
import '../ai/rank_terms.dart';
import '../ai/search_passages.dart';
import '../data/note_repository.dart';
import '../graph/concept_answer.dart';
import '../graph/concept_index.dart';
import 'package:notation_content/search/search_query.dart';
import 'extension_host.dart';

/// The calls of the extension API that read the person's other notes: searching, listing and reading them, and the text of their
/// PDFs. They belong to no open note, so the editor (for the assistant and the extensions) and the weekly review's assistant answer
/// them the same way. A locked note is not read.
/// A piece of a note that a search or a read gave to the assistant: what it has to cite it by (`[Title - Page 3]`) and the text.
typedef NoteHit = ({String noteId, String title, String label, int? page, String text});

mixin NotesReadApi on ExtensionApi implements ConceptApi {
  NoteRepository get notesRepository;

  /// Set by the assistant of all notes: what finds the passages that fit a question (the words and what they mean). Without it the
  /// search goes by the words alone: the notes with all the words that say something first, then those with some of them.
  NoteKnowledge? notesKnowledge;

  /// Set by the assistant: told what a search or a read gave back, so that its citations can be checked against it.
  void Function(List<NoteHit> hits)? onNotesSeen;

  /// Set by the assistant when the person chose what it may look in: only these notes are found, listed and read.
  Set<String>? notesScope;

  /// Set by the assistant: what note [id] is called in the marks of its passages (two notes of the same title have to be told apart).
  String Function(String id, String title, String folder)? nameOfNote;

  Future<String?> _nameOf(String id) async {
    final name = nameOfNote;
    final info = name == null ? null : await notesRepository.noteInfo(id);
    if (name == null || info == null) return null;
    return name(id, info.title, (await notesRepository.listFolders()).where((f) => f.id == info.folderId).firstOrNull?.name ?? '');
  }

  bool _inScope(String id) => notesScope?.contains(id) ?? true;

  /// Set by the assistant: told every note whose text a call gave back, to know what an answer drew on.
  void Function(String noteId)? onNoteGiven;

  Set<String>? _conceptScope(Set<String>? only) {
    final scope = notesScope;
    if (scope == null) return only;
    return only == null ? scope : scope.intersection(only);
  }

  @override
  Future<bool> hasConcepts({Set<String>? only}) => ConceptIndex.of(notesRepository).hasData(only: _conceptScope(only));

  @override
  Future<String> concept(String name, {String? to, Set<String>? only}) async {
    final found = await conceptAnswer(notesRepository, name, to: to, only: _conceptScope(only), nameOf: _nameOf);
    onNotesSeen?.call([for (final s in found.sources) (noteId: s.noteId, title: s.title, label: s.page == null ? 'Title' : 'Page ${s.page! + 1}', page: s.page, text: s.text)]);
    for (final id in {for (final s in found.sources) s.noteId}) {
      onNoteGiven?.call(id);
    }
    return found.text;
  }

  @override
  Future<List<Map<String, Object?>>> searchNotes(String query, {int limit = 10}) async {
    final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) throw ExtensionError('"query" is empty.');
    final repo = notesRepository;
    final titles = {for (final n in await repo.listNotes()) if (_inScope(n.id)) n.id: n.title};
    final knowledge = notesKnowledge;
    if (knowledge != null) {
      // (the passages that fit best, with their pages: a locked note has no passages)
      final found = await knowledge.retrieve(query, notes: limit.clamp(3, 8), passages: limit, relevant: true, neighbours: false, connect: false, only: notesScope);
      final passages = [for (final p in found.passages) if (titles.containsKey(p.noteId)) p];
      if (passages.isNotEmpty || knowledge.ready()) {
        String snippet(String t) {
          final one = t.replaceAll(RegExp(r'\s+'), ' ').trim();
          return one.length > 600 ? '${one.substring(0, 600)}...' : one;
        }

        // (how many pages each note has, so that reading on is asked for a page that is there)
        final ids = {for (final p in passages.take(limit)) p.noteId};
        final counts = {for (final (i, n) in (await Future.wait([for (final id in ids) _pageCount(repo, id)])).indexed) ids.elementAt(i): n};
        final out = [
          for (final p in passages.take(limit))
            {'id': p.noteId, 'title': titles[p.noteId], 'name': ?nameOfNote?.call(p.noteId, p.title, p.folder), 'label': p.label, 'page': p.page == null ? null : p.page! + 1, 'pages': counts[p.noteId], 'snippet': snippet(p.text), 'score': double.parse(p.score.toStringAsFixed(3))},
        ];
        onNotesSeen?.call([for (final m in out) (noteId: '${m['id']}', title: '${m['title']}', label: '${m['label']}', page: m['page'] == null ? null : (m['page'] as int) - 1, text: '${m['snippet']}')]);
        for (final m in out) {
          onNoteGiven?.call('${m['id']}');
        }
        return out;
      }
    }
    final seen = <String, List<SearchSource>>{};
    for (final s in await repo.text.searchSources()) {
      (seen[s.noteId] ??= []).add(s);
    }
    // the words that say something are looked for, without their accents; a query of none but small words is looked for as it is
    final telling = questionWords(query);
    final asked = telling.isEmpty ? [for (final w in words) (word: w, stem: w)] : telling;
    final fold = telling.isEmpty ? (String t) => t.toLowerCase() : foldedText;
    // of each note: where every word was found first, and how much the places count
    final hits = <String, ({List<({String text, int at, int length})?> first, List<int> places})>{};
    final notesWith = List<int>.filled(asked.length, 0);
    for (final e in seen.entries) {
      if (!titles.containsKey(e.key)) continue;
      final first = List<({String text, int at, int length})?>.filled(asked.length, null);
      final places = List<int>.filled(asked.length, 0);
      for (final s in e.value) {
        final low = fold(s.text);
        for (final (i, w) in asked.indexed) {
          var length = w.word.length, at = low.indexOf(w.word);
          if (at < 0 && w.stem != w.word) {
            length = w.stem.length;
            at = low.indexOf(w.stem);
          }
          if (at < 0) continue;
          places[i] += s.place == SearchPlace.title ? 5 : 1;
          first[i] ??= (text: s.text, at: at, length: length);
        }
      }
      for (var i = 0; i < asked.length; i++) {
        if (first[i] != null) notesWith[i]++;
      }
      hits[e.key] = (first: first, places: places);
    }
    // (a word that few notes have tells more)
    final weights = [for (final n in notesWith) math.log(1 + hits.length / (1 + n))];
    final found = <({String id, bool all, double score, int places, String snippet})>[];
    for (final e in hits.entries) {
      final matched = [for (var i = 0; i < asked.length; i++) if (e.value.first[i] != null) i];
      final all = matched.length == asked.length;
      if (matched.isEmpty || (telling.isEmpty && !all)) continue;
      final rarest = matched.reduce((a, b) => weights[b] > weights[a] ? b : a);
      final s = e.value.first[rarest]!;
      final snippet = s.text.substring((s.at - 50).clamp(0, s.text.length), (s.at + s.length + 70).clamp(0, s.text.length)).replaceAll(RegExp(r'\s+'), ' ').trim();
      found.add((id: e.key, all: all, score: matched.fold(0.0, (sum, i) => sum + weights[i]), places: e.value.places.fold(0, (sum, n) => sum + n), snippet: snippet));
    }
    // notes with all the words first, then by the words they have, then by how often and where
    found.sort((a, b) => a.all != b.all ? (a.all ? -1 : 1) : (b.score != a.score ? b.score.compareTo(a.score) : b.places.compareTo(a.places)));
    final out = [for (final f in found.take(limit)) {'id': f.id, 'title': titles[f.id], 'snippet': f.snippet}];
    onNotesSeen?.call([for (final m in out) (noteId: '${m['id']}', title: '${m['title']}', label: 'Title', page: null, text: '${m['snippet']}')]);
    for (final f in found.take(limit)) {
      onNoteGiven?.call(f.id);
    }
    return out;
  }

  Future<int> _pageCount(NoteRepository repo, String id) async {
    final pages = {for (final c in await passagesForSearch(repo, id, spoken: false)) ?c.page};
    return pages.isEmpty ? 0 : pages.reduce(math.max) + 1;
  }

  @override
  Future<Map<String, Object?>> readNote(String id, {int? page}) async {
    final repo = notesRepository;
    final title = (await repo.listNotes()).where((n) => n.id == id && _inScope(n.id)).firstOrNull?.title;
    if (title == null) throw ExtensionError('There is no such note, or it is locked.');
    final name = await _nameOf(id);
    final chunks = await passagesForSearch(repo, id, spoken: false);
    if (chunks.isEmpty) {
      final text = await repo.text.noteText(id, limit: 20000);
      if (text.isEmpty) throw ExtensionError('There is no such note, or it is locked.');
      onNotesSeen?.call([(noteId: id, title: title, label: 'Title', page: null, text: text)]);
      onNoteGiven?.call(id);
      return {'id': id, 'title': title, 'name': ?name, 'text': text, 'pages': 0};
    }
    // (the passages of one page together, in the order of the pages; what is on no page is first)
    final byPage = <int?, List<DocChunk>>{};
    for (final c in chunks) {
      (byPage[c.page] ??= []).add(c);
    }
    final order = byPage.keys.toList()..sort((a, b) => (a ?? -1).compareTo(b ?? -1));
    final pages = order.whereType<int>().fold<int>(0, (m, p) => p + 1 > m ? p + 1 : m);
    if (page != null && page < 1) throw ExtensionError('Pages start at 1.');
    // (a page past the end is the last one, and the model is told: asking again would only cost a round)
    final asked = page;
    final past = page != null && page > pages;
    if (past) page = pages;
    final shown = <int?>[for (final k in order) if (page == null || k == page - 1) k];
    final text = StringBuffer();
    final hits = <NoteHit>[];
    for (final k in shown) {
      var body = byPage[k]!.map((c) => c.text.trim()).where((t) => t.isNotEmpty).join('\n');
      if (body.isEmpty) continue;
      final label = k == null ? 'Title' : 'Page ${k + 1}';
      // (a whole note is read as far as 20 000 characters; what is left is read page by page)
      final room = 20000 - text.length;
      final cut = page == null && body.length > room;
      if (cut) body = body.substring(0, math.max(0, room));
      text.write('${text.isEmpty ? '' : '\n\n'}$label:\n$body');
      hits.add((noteId: id, title: title, label: label, page: k, text: body));
      if (cut) {
        text.write('\n[The note goes on: read the rest page by page with "page".]');
        break;
      }
    }
    if (text.isEmpty) throw ExtensionError('Page $page of the note has no text.');
    onNotesSeen?.call(hits);
    onNoteGiven?.call(id);
    final said = past ? '[The note has $pages page${pages == 1 ? '' : 's'}: there is no page $asked, this is the last one.]\n' : '';
    return {'id': id, 'title': title, 'name': ?name, 'text': '$said$text', 'pages': pages, 'page': ?page};
  }

  @override
  Future<List<Map<String, Object?>>> listNotes({String? folder, int limit = 20}) async {
    final repo = notesRepository;
    final all = await repo.listFolders();
    final folders = {for (final f in all) f.id: f.name};
    String? only;
    if (folder != null) {
      final found = all.where((f) => f.name.toLowerCase() == folder.trim().toLowerCase()).firstOrNull;
      only = (found ?? (throw ExtensionError('There is no folder "$folder". The folders are: ${all.map((f) => f.name).join(', ')}.'))).id;
    }
    String two(int n) => n.toString().padLeft(2, '0');
    return [
      for (final n in (await repo.listNotes()).where((n) => (only == null || n.folderId == only) && _inScope(n.id)).take(limit))
        {'id': n.id, 'title': n.locked ? 'Locked note' : n.title, 'folder': folders[n.folderId], 'updated': '${n.updatedAt.year.toString().padLeft(4, '0')}-${two(n.updatedAt.month)}-${two(n.updatedAt.day)}', 'starred': n.favorite},
    ];
  }
}
