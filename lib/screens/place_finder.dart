/// Where in the notes of a course a question is about: the search for it, the notes it looks in, and choosing a place by hand. Used
/// for the problems of a sheet and the questions of a past paper.
library;

import 'package:flutter/material.dart' hide Text;

import '../ai/note_knowledge.dart';
import '../app/app_services.dart';
import '../automations/note_sorter.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../llm/embedding_service.dart';
import '../review/mastery.dart';
import '../style/paper_tokens.dart';

/// Where in the notes [only] the question [text] is about: at most two places. The words alone find them while there is no
/// sentence model.
typedef PlaceFinder = Future<List<Place>> Function(String text, Set<String> only);

PlaceFinder appPlaceFinder(AppServices app) {
  final embedder = app.embeddings;
  bool ready() => (app.aiSwitch?.enabled ?? true) && embedder != null && embedder.installed;
  final TextEmbedder model = embedder ?? const NoEmbedder();
  final knowledge = NoteKnowledge(app.repository, model, NoteSorter(app.repository, model, ready: ready), ready: ready);
  return (text, only) async {
    if (text.trim().isEmpty || only.isEmpty) return const [];
    final found = await knowledge.retrieve(text.length > 1500 ? text.substring(0, 1500) : text, only: only, relevant: true, notes: 2, passages: 4, neighbours: false, connect: false);
    if (found.weak) return const [];
    final passages = [...found.passages]..sort((a, b) => b.score.compareTo(a.score));
    return {for (final p in passages) Place(p.noteId, p.page)}.take(2).toList();
  };
}

/// Asks for a note of [notes] (titles by id) and a page of it; null: cancelled, or there is no note to choose.
Future<Place?> askPlace(BuildContext context, Map<String, String> notes) async {
  if (notes.isEmpty) return null;
  var note = notes.keys.first;
  var page = '';
  return showDialog<Place>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('Where it is in your notes'),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButton<String>(
            key: const ValueKey('paper-place-note'),
            isExpanded: true,
            value: note,
            items: [for (final e in notes.entries) DropdownMenuItem(value: e.key, child: Text.verbatim(e.value, overflow: TextOverflow.ellipsis))],
            onChanged: (v) => setState(() => note = v ?? note),
          ),
          const SizedBox(height: Paper.gapM),
          TextField(key: const ValueKey('paper-place-page'), keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr('Page (empty: the whole note)')), onChanged: (v) => page = v),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('paper-place-save'),
            onPressed: () {
              final n = int.tryParse(page.trim());
              Navigator.pop(context, Place(note, n == null || n < 1 ? null : n - 1));
            },
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
}
