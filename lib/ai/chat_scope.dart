import 'dart:convert';

import '../data/note_repository.dart';
import '../review/course.dart' show CourseRepository;
import 'note_knowledge.dart';

/// What the assistant may answer from: the open note, another note, the notes of a course or a folder, or all of them.
enum ScopeKind { here, note, course, folder, all }

/// One chip of the sources of a conversation: what it names and whether it is switched on.
class ScopeItem {
  final ScopeKind kind;

  /// The note, or the folder of the course or folder (empty for all notes).
  final String id;

  /// What it is called ('' for the open note and for all notes: their chips say so in the person's language).
  final String title;
  final bool on;
  const ScopeItem(this.kind, {this.id = '', this.title = '', this.on = true});

  ScopeItem copyWith({bool? on}) => ScopeItem(kind, id: id, title: title, on: on ?? this.on);

  bool same(ScopeItem other) => other.kind == kind && other.id == id;

  Map<String, Object?> toJson() => {'k': kind.name, if (id.isNotEmpty) 'i': id, if (title.isNotEmpty) 't': title, if (!on) 'off': true};

  static ScopeItem? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = ScopeKind.values.where((k) => k.name == j['k']).firstOrNull;
    if (kind == null) return null;
    return ScopeItem(kind, id: j['i'] is String ? j['i'] as String : '', title: j['t'] is String ? j['t'] as String : '', on: j['off'] != true);
  }
}

/// The sources of a conversation: what the assistant looks in. It limits what the model is given, not only what is shown.
class ChatScope {
  final List<ScopeItem> items;
  const ChatScope(this.items);

  Iterable<ScopeItem> get on => items.where((i) => i.on);

  /// Only the note the person is in: answered from that note as it is shown.
  bool get onlyHere => on.length == 1 && on.first.kind == ScopeKind.here;

  /// Whether the two are the same chips, on and off.
  bool sameAs(ChatScope other) => items.length == other.items.length && [for (var i = 0; i < items.length; i++) i].every((i) => items[i].same(other.items[i]) && items[i].on == other.items[i].on);

  List<Object?> toJson() => [for (final i in items) i.toJson()];

  static ChatScope fromJson(Object? j) => ChatScope([if (j is List) for (final i in j) ?ScopeItem.fromJson(i)]);

  /// The one course of the scope when it is all that is on; null otherwise. What is made from it belongs to the course.
  ScopeItem? get course => on.length == 1 && on.first.kind == ScopeKind.course ? on.first : null;

  /// The notes the items that are on stand for, without the locked ones: what may be read. A course or folder has its subfolders too.
  Future<Set<String>> notes(NoteRepository repository) async {
    final open = [for (final n in await repository.listNotes()) if (!n.locked) n];
    final folders = await repository.listFolders();
    final out = <String>{};
    for (final item in on) {
      switch (item.kind) {
        case ScopeKind.all:
          out.addAll(open.map((n) => n.id));
        case ScopeKind.here || ScopeKind.note:
          out.addAll([for (final n in open) if (n.id == item.id) n.id]);
        case ScopeKind.course || ScopeKind.folder:
          final inside = {item.id};
          var grown = true;
          while (grown) {
            grown = false;
            for (final f in folders) {
              if (f.parentId != null && inside.contains(f.parentId) && inside.add(f.id)) grown = true;
            }
          }
          out.addAll([for (final n in open) if (inside.contains(n.folderId)) n.id]);
      }
    }
    return out;
  }

  /// What can be added: all notes, the courses, the folders and the notes (not the locked ones, not [except]).
  static Future<List<ScopeItem>> choices(NoteRepository repository, {String? except}) async {
    final courses = CourseRepository(repository.settings);
    await courses.load();
    final ofCourse = courses.courses.keys.toSet();
    courses.dispose();
    final folders = await repository.listFolders();
    return [
      const ScopeItem(ScopeKind.all),
      for (final f in folders)
        if (ofCourse.contains(f.id)) ScopeItem(ScopeKind.course, id: f.id, title: f.name),
      for (final f in folders)
        if (!ofCourse.contains(f.id)) ScopeItem(ScopeKind.folder, id: f.id, title: f.name),
      for (final n in await repository.listNotes())
        if (!n.locked && n.id != except) ScopeItem(ScopeKind.note, id: n.id, title: n.title.trim().isEmpty ? 'Untitled' : n.title.trim()),
    ];
  }
}

/// What a conversation needs to take its passages from other sources than it started with.
class ScopeSource {
  final NoteRepository notes;
  final NoteKnowledge knowledge;

  /// What the conversation starts with: the open note, a course, or all notes.
  final ScopeItem start;

  /// Keeps the open note as it is, before it is read with the others.
  final Future<void> Function()? save;
  const ScopeSource(this.notes, this.knowledge, this.start, {this.save});

  String? get here => start.kind == ScopeKind.here ? start.id : null;

  /// What can be added to a conversation of [source] (see [ChatScope.choices]).
  static Future<List<ScopeItem>> choicesOf(ScopeSource source) => ChatScope.choices(source.notes, except: source.here);

  ChatScope get initial => ChatScope([start]);

  /// The text a conversation is kept as: the list of its messages as it always was, with the sources beside it when they were changed.
  /// [web]: web text was in the conversation (see `AssistantChat.webRead`); it is kept with it, also when there is nothing else.
  /// [from]: where foreign text of the conversation is from (the names of `TextSource`), kept the same way.
  static String? encode(ChatScope? scope, ChatScope? initial, List<Object?> messages, {bool web = false, List<String> from = const []}) {
    final chosen = scope != null && initial != null && !scope.sameAs(initial);
    if (!chosen && !web && from.isEmpty) return messages.isEmpty ? null : jsonEncode(messages);
    return jsonEncode({if (chosen) 's': scope.toJson(), 'm': messages, if (web) 'web': true, if (from.isNotEmpty) 'from': from});
  }
}
