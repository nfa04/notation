import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../../data/card_repository.dart';
import '../../data/note_data.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../review/course.dart';
import '../../review/mastery.dart';
import '../../review/study_planner.dart';
import '../review_export.dart' show ankiSourcePrefix;

/// The name of a source of cards as a person reads it: the note's title, "Facts of the graph", the Anki deck, or the deck made by
/// hand ([decks]: see `CardRepository.handDecks`).
String cardSourceName(String source, Map<String, String> titles, [Map<String, String> decks = const {}]) {
  if (source.startsWith(CardRepository.handPrefix)) return decks[source.substring(CardRepository.handPrefix.length)] ?? tr('A deleted deck');
  if (source == CardRepository.graphSource) return tr('Facts of the graph (older cards)');
  if (source == CardRepository.pictureSource) return tr('Pictures');
  if (source.startsWith(ankiSourcePrefix)) return tr('Anki: {deck}', {'deck': source.substring(ankiSourcePrefix.length)});
  return titles[source] ?? tr('A deleted note');
}

/// Whether the cards of [source] belong to a note that is not there any more.
bool isDeletedSource(String source, Map<String, String> titles) => MasteryIndex.isNoteSource(source) && !titles.containsKey(source);

/// One deck of cards in the hub (the cards of a source, or of a deck made by hand): how many it has and how many are due. [ids] are
/// its cards when they are not simply those of the source [source] (cards were moved).
typedef HubDeck = ({String source, int count, int due, Set<String>? ids});

/// The decks there are and the names of those made by hand.
Future<({List<HubDeck> decks, Map<String, String> names})> loadHubDecks(CardRepository cards, DateTime now) async {
  final names = await cards.handDecks();
  final meta = await cards.learning.allCardMeta();
  // (without a card moved to a deck, the sources are counted without reading every card)
  if (!meta.values.any((m) => names.containsKey(m.deckId))) {
    final counts = await cards.sourceCounts();
    return (
      decks: [for (final MapEntry(key: source, value: count) in counts.entries) (source: source, count: count, due: await cards.dueCount(now: now, source: source), ids: null)],
      names: names,
    );
  }
  final groups = <String, List<String>>{};
  final mixed = <String>{}; // (the decks that are not just the cards of one source)
  for (final c in await cards.all()) {
    final group = CardRepository.groupOf(c, meta, names);
    (groups[group] ??= []).add(c.id);
    if (group != c.source) mixed.addAll([group, c.source]);
  }
  return (
    decks: [
      for (final MapEntry(key: group, value: ids) in groups.entries)
        if (mixed.contains(group))
          (source: group, count: ids.length, due: (await cards.dueIds(ids, now: now)).length, ids: ids.toSet())
        else
          (source: group, count: ids.length, due: await cards.dueCount(now: now, source: group), ids: null),
    ],
    names: names,
  );
}

/// The notes and folders the hub reads, and the course it is narrowed to (none: everything). What belongs to a course is what is in its
/// folder or below it; what belongs to no folder shows only without a course.
class HubScope {
  /// The folder of the course chosen; null: all.
  final String? courseId;
  final Course? course;

  /// Whether the notes and folders have been read.
  final bool loaded;
  final List<NoteSummary> notes;
  final Map<String, String> folderNames;
  final Map<String, String> noteTitles;

  final Set<String> _folders;
  final Set<String> _notes;

  HubScope._(this.courseId, this.course, this.loaded, this.notes, this.folderNames, this.noteTitles, this._folders, this._notes);

  factory HubScope({String? courseId, Course? course, bool loaded = false, List<NoteSummary> notes = const [], List<FolderEntry> folders = const []}) {
    final inCourse = <String>{?courseId};
    for (var grew = courseId != null; grew;) {
      grew = false;
      for (final f in folders) {
        if (f.parentId != null && inCourse.contains(f.parentId) && inCourse.add(f.id)) grew = true;
      }
    }
    return HubScope._(
      courseId,
      course,
      loaded,
      notes,
      {for (final f in folders) f.id: f.name},
      {for (final n in notes) n.id: n.shownTitle},
      inCourse,
      {for (final n in notes) if (n.folderId != null && inCourse.contains(n.folderId)) n.id},
    );
  }

  bool get all => courseId == null;

  bool hasNote(String noteId) => all || _notes.contains(noteId);

  bool hasFolder(String? folderId) => all || (folderId != null && _folders.contains(folderId));

  /// A plan is the course's when the course names it or a part of it is from one of the course's notes.
  bool hasPlan(StudyPlanEntry p) => all || (course?.plans.contains(p.id) ?? false) || p.units.any((u) => _notes.contains(u.noteId));
}

/// Whether [text] has what was typed in [query] (letters in any case).
bool hubMatches(String text, String query) => query.trim().isEmpty || text.toLowerCase().contains(query.trim().toLowerCase());

/// The list of a tab of the hub: as wide as a page is read comfortably, in the middle of a wide window.
class HubList extends StatelessWidget {
  static const maxWidth = 720.0;

  final List<Widget> children;

  const HubList({super.key, required this.children});

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final side = box.maxWidth > maxWidth + 32 ? (box.maxWidth - maxWidth) / 2 : 16.0;
        return ListView(padding: EdgeInsets.fromLTRB(side, 8, side, 32), children: children);
      });
}

/// The top of a library tab: the search field, then the New button and what else the tab can do.
class HubToolbar extends StatelessWidget {
  final String name;
  final ValueChanged<String> onSearch;
  final Widget? newButton;
  final List<Widget> actions;

  const HubToolbar({super.key, required this.name, required this.onSearch, this.newButton, this.actions = const []});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            key: ValueKey('hub-search-$name'),
            onChanged: onSearch,
            decoration: InputDecoration(prefixIcon: const Icon(Symbols.search), hintText: tr('Search'), border: const OutlineInputBorder(), isDense: true),
          ),
          if (newButton != null || actions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(children: [
                Expanded(child: Align(alignment: AlignmentDirectional.centerStart, child: newButton ?? const SizedBox.shrink())),
                ...actions,
              ]),
            ),
        ]),
      );
}

/// One way of making something new.
typedef HubNew = ({String key, IconData icon, String label, VoidCallback onPressed});

/// The one "New" button of a tab: a plain button (named by what it makes) when there is one way, a menu when there are several.
class HubNewButton extends StatelessWidget {
  final String name;
  final List<HubNew> ways;

  const HubNewButton({super.key, required this.name, required this.ways});

  @override
  Widget build(BuildContext context) {
    Widget label(String text) => Text.verbatim(text, maxLines: 1, overflow: TextOverflow.ellipsis);
    if (ways.length == 1) {
      final w = ways.single;
      return FilledButton.icon(key: ValueKey(w.key), onPressed: w.onPressed, icon: const Icon(Symbols.add), label: label(w.label));
    }
    return MenuAnchor(
      menuChildren: [
        for (final w in ways) MenuItemButton(key: ValueKey(w.key), leadingIcon: Icon(w.icon), onPressed: w.onPressed, child: Text.verbatim(w.label)),
      ],
      builder: (context, menu, _) => FilledButton.icon(key: ValueKey('hub-new-$name'), onPressed: () => menu.isOpen ? menu.close() : menu.open(), icon: const Icon(Symbols.add), label: label(tr('New'))),
    );
  }
}

class HubQuiet extends StatelessWidget {
  final String text;

  const HubQuiet(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 12),
        child: Text.verbatim(text, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );
}
