part of 'assistant_chat.dart';

/// How many passages are read with the sentence model at most for one question (the rest, by their words, until a later question).
const _embedPerQuestion = 32;

final _visualWord = RegExp(
  r'\b(diagram|diagrams|figure|figures|chart|charts|graph|graphs|plot|plots|image|images|picture|pictures|photo|photos|illustration|sketch|drawing|drawings|handwriting|visual|show|see|look|bild|bilder|diagramm|diagramme|abbildung|abbildungen|grafik|grafiken|zeichnung|zeichnungen|schéma|figure|graphique|image|dessin)\b',
  caseSensitive: false,
  unicode: true,
);

/// What is read for a question: the note, the notes, the notes a question names.
extension _Reading on AssistantChat {
  /// The note whole, put first in the conversation: a service reuses the beginning of a request that did not change, and the note
  /// stays the same from question to question while what is around it (the page in view, the date) does not. [lead] goes before what
  /// was said, [text] where the passages would. Null when the note is not given so: a small model, a part of the note, pictures of
  /// its pages, or notes named with `@`. The note stays something the person says, never a standing instruction.
  ({List<AiTurn> lead, String text})? _noteFirst(_Read read) {
    if (ai.contextChars < _roomyChars || !read.excerpts.complete || read.excerpts.text.isEmpty || read.images.isNotEmpty || _mention.isNotEmpty || _mentioned.isNotEmpty) return null;
    return (
      lead: [AiTurn(true, '${AiTexts.noteFirst.fill()}\n\n${read.excerpts.text}'), AiTurn(false, AiTexts.noteRead.fill())],
      text: '${read.about}\n\n${AiTexts.noteAbove.fill()}',
    );
  }

  /// Finds what the notes say about [q] (with the [previous] question, for a follow-up that says little) in [budget] characters: the
  /// passages, marked with their notes, after the date of today. [answer] gets the notes they come from.
  Future<String> _readNotes(NoteKnowledge knowledge, String q, String previous, int budget, ChatMessage answer) async {
    var need = retrievalNeed(q, hasAnswer: previous.isNotEmpty && messages.length > 2, hasMentions: _mention.isNotEmpty);
    // ("summarise @Lecture" is about that note, which is given, and not about all of them)
    if (need == RetrievalNeed.broad && _mention.isNotEmpty) {
      final rest = _mentioned.fold(q, (t, title) => t.replaceAll('@$title', ' ').replaceAll(title, ' '));
      if (overviewSubject(rest).isEmpty) need = RetrievalNeed.none;
    }
    var found = const Retrieval([], []);
    // (the notes together with the open one: where the person is in it counts as in a question about it alone)
    final here = await _here(q);
    final room = math.max(800, budget - _mention.length - here.about.length);
    if (need == RetrievalNeed.none) {
      // (a greeting, or work on the answer just given: the notes are not read, and the answer is not offered as coming from them)
    } else {
      final broad = need == RetrievalNeed.broad && here.page.isEmpty;
      final query = broad ? broadQuery(q, previous) : rewriteQuery(q, previous);
      final lastAnswer = messages.length >= 3 ? messages[messages.length - 3] : null;
      final prefer = {if (lastAnswer != null && !lastAnswer.fromUser) for (final s in lastAnswer.sources) s.noteId};
      // (what the notes need to give follows the question: a few passages for a narrow one, many for a broad one, and only as many
      // as the model has room for; what does not fit the question is left out, not used to fill the room)
      final many = (room ~/ 800).clamp(8, 40);
      final roomy = ai.contextChars >= 20000;
      void tell(String s) {
        status = s;
        _notify();
      }

      final only = scoping == null ? null : _within;
      final sides = broad ? comparedSides(query) : null;
      if (sides != null) {
        // (each side has half of the room, whatever the notes say more about)
        final one = await knowledge.retrieve(sides.$1, notes: 4, passages: many ~/ 2, relevant: true, only: only, status: tell);
        final other = await knowledge.retrieve(sides.$2, notes: 4, passages: many ~/ 2, relevant: true, only: only, status: tell);
        final had = {for (final p in one.passages) (p.noteId, p.label, p.text)};
        found = Retrieval(
          [...one.notes, for (final n in other.notes) if (!one.notes.any((o) => o.id == n.id)) n],
          [...one.fitting(room ~/ 2).passages, for (final p in other.fitting(room ~/ 2).passages) if (!had.contains((p.noteId, p.label, p.text))) p],
          byWords: math.max(one.byWords, other.byWords),
          weak: one.weak && other.weak,
        );
      } else if (broad && !asksAboutRecent(query)) {
        found = await knowledge.overview(overviewSubject(query), budget: room - math.min(600, room ~/ 6), only: only, status: tell);
      } else {
        found = await knowledge.retrieve(query,
          notes: broad ? (many ~/ 3).clamp(4, 12) : (roomy ? 6 : 4), passages: broad ? many : (roomy ? 12 : 8), relevant: true, prefer: {...prefer, ?scoping?.here}, only: only, status: tell);
      }
    }
    if (here.page.isNotEmpty) {
      bool given(Passage p) => p.at == null && here.page.any((h) => h.noteId == p.noteId && h.page == p.page);
      found = found.withPassages([...here.page, for (final p in found.passages) if (!given(p)) p]);
    }
    // (only what there is room for, and from here on nothing else: what is not given is no source)
    found = found.withPassages([for (final p in found.passages) p.named(_nameOf(p.noteId, p.title, p.folder))]).fitting(room);
    answer.notesOf = found.total;
    // (where the person is was asked about: that fits)
    answer.fit = need == RetrievalNeed.none || here.page.isNotEmpty ? NotesFit.good : found.passages.isEmpty ? NotesFit.nothing : found.weak ? NotesFit.weak : NotesFit.good;
    answer.byWords = found.byWords;
    answer.sources = [
      for (final p in found.passages) ChatSource(p.noteId, p.title, p.page),
    ].fold<List<ChatSource>>([], (list, s) => list.any((o) => o.noteId == s.noteId && o.page == s.page) ? list : (list..add(s)));
    // (each note with its id, so that the model can read the rest of one, or file it)
    final seenMarks = <String>{};
    answer.known = [
      for (final p in found.passages)
        if (seenMarks.add('${p.noteId}|${p.label}')) KnownMark('${p.title} - ${p.label}', title: p.title, page: p.page, noteId: p.noteId, audioId: p.audioId, at: p.at),
    ];
    final ids = {for (final p in found.passages) p.title: p.noteId}; // (the names are one note's each)
    final notes = ids.isEmpty ? '' : '\n\nThe notes, with their ids: ${ids.entries.map((e) => '"${e.key}" (id ${e.value})').join('; ')}.';
    final covered = {for (final p in found.passages) p.noteId}.length;
    final overview = found.total == 0 ? '' : '\n\n${AiTexts.aboutOverview.fill({'given': '$covered', 'all': '${found.total}'})}${found.left.isEmpty ? '' : ' Not given: ${_titles(found.left, room ~/ 10)}.'}';
    final mention = _mention.isEmpty ? '' : '\n\n$_mention';
    final heard = found.passages.any((p) => p.at != null) ? '\n\nPassages marked with $spokenMark and a time are what was said in a recording of the note, at that time of it (a model heard it: it can be misheard). Cite one with its whole mark.' : '';
    final doubt = answer.fit == NotesFit.weak ? '\n\n${AiTexts.aboutWeak.fill()}' : '';
    return answer.given = '${_today()}$notes$overview$mention$heard${here.about}$doubt\n\n${need == RetrievalNeed.none && found.passages.isEmpty ? '(The notes were not looked at for this message.)' : found.passages.isEmpty ? '(No note has anything about this.)' : found.render(room)}';
  }

  /// [titles] in quotes, as many as fit [budget] characters.
  String _titles(List<String> titles, int budget) {
    final out = StringBuffer();
    for (final t in titles) {
      if (out.isNotEmpty && out.length + t.length > budget) return '$out, ...';
      out.write('${out.isEmpty ? '' : ', '}"$t"');
    }
    return '$out';
  }

  /// Where the person is in the open note, when that note is one of the sources next to others: what is told of it, and for a question
  /// about "this page" the text of that page.
  Future<({String about, List<Passage> page})> _here(String question) async {
    final where = whereAmI?.call(), id = scoping?.here;
    if (where == null || id == null || !(_within?.contains(id) ?? false)) return (about: '', page: const <Passage>[]);
    final name = _nameOf(id, where.title.trim(), '');
    final selected = where.selected?.trim() ?? '';
    final at = where.page;
    final about = [
      'The user has the note "$name" open${at == null ? '' : ' and is looking at page ${at + 1}'}.',
      if (selected.isNotEmpty) 'Selected by the user:\n${selected.length > 3000 ? '${selected.substring(0, 3000)}...' : selected}',
    ].join('\n\n');
    final doc = at != null && asksAboutThisPage(question) ? await index?.call() : null;
    return (
      about: '\n\n$about',
      page: [
        for (final (i, c) in (doc?.chunks ?? const <DocChunk>[]).indexed)
          if (c.page == at && c.at == null && c.page != null) Passage(id, where.title.trim(), c.where, c.page, c.text, 1, rank: 1000.0 - i),
      ],
    );
  }

  /// The date of today, for the model: "the latest", "this week" and "the exam next Monday" need it; and the time, for "in 20 minutes".
  String _today() {
    final now = DateTime.now();
    const days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    final said = messages.where((m) => m.fromUser).lastOrNull?.text ?? '';
    final ahead = [clockFor(said, now), daysAhead(said, now)].where((s) => s.isNotEmpty).join(' ');
    return 'Today is ${days[now.weekday - 1]}, ${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}.${ahead.isEmpty ? '' : ' $ahead'}';
  }

  /// The text of the notes a question refers to, each whole as far as it fits (together at most a quarter of what the model can take
  /// in); a longer note gives the passages that fit [question] instead of its start. Each comes with its id so that the model can use
  /// the tools on it.
  Future<String> _mentions(List<NoteRef> refs, String question) async {
    final read = lookup?.read;
    if (read == null || refs.isEmpty) return '';
    final each = (ai.contextChars ~/ 4 ~/ refs.length).clamp(500, 1 << 30);
    final parts = <String>[];
    for (final r in refs) {
      try {
        // (more is read than fits, to pick the passages from)
        final text = (await read(r.id, math.max(each * 8, 40000) + 1)).trim();
        String body;
        if (text.isEmpty) {
          body = '(The note has no text.)';
        } else if (text.length <= each) {
          body = text;
        } else {
          final picked = DocumentIndex(chunkText(r.title, null, text)).select(question, each).text.trim();
          body = '${picked.isEmpty ? text.substring(0, each) : picked}\n...\n${AiTexts.aboutGoesOn.fill()}';
        }
        parts.add('[${r.title} (id ${r.id})]\n$body');
      } catch (e) {
        debugPrint('a mentioned note could not be read: $e');
      }
    }
    return parts.isEmpty ? '' : '${AiTexts.aboutMentions.fill()}\n\n${parts.join('\n\n')}';
  }

  /// Reads the note for [question] (with the [previous] question, for a follow-up that says little) in [budget] characters: the whole
  /// of it for a question about all of it, the pages it names, or the passages that fit; with the sentence model when there is one.
  Future<_Read> _read(String question, String previous, int budget) async {
    var doc = await index!();
    final where = whereAmI?.call();
    final pageCount = math.max(doc.pageCount, where?.pageCount ?? 0);
    final query = rewriteQuery(question, previous);
    final short = query != question.trim();
    var focus = focusOf(question, currentPage: where?.page, pageCount: pageCount);
    if (focus.scope == QuestionScope.passages && short && previous.isNotEmpty) focus = focusOf(previous, currentPage: where?.page, pageCount: pageCount);
    Float32List? asked;
    final embed = this.embed;
    if (embed != null && focus.scope != QuestionScope.whole && doc.totalChars > budget) {
      asked = await embed(query);
      if (asked != null) doc = doc.withVectors(await _vectorsOf(doc, query, embed));
    }
    final room = (budget - _mention.length).clamp(800, 1 << 30);
    final said = doc.spoken;
    final Excerpts excerpts;
    if (!said.isEmpty && doc.totalChars > room) {
      // (a long recording is not to crowd out what was written: it has the room the writing leaves, and up to half of it in any case)
      final written = doc.written;
      final heard = said.select(query, math.min(said.totalChars, math.max(room - written.totalChars, room ~/ 2)), focus: focus, queryVector: asked);
      final rest = written.select(query, math.max(800, room - heard.text.length), focus: focus, queryVector: asked);
      excerpts = Excerpts([rest.text, heard.text].where((t) => t.isNotEmpty).join('\n\n'), rest.pages, rest.complete && heard.complete);
    } else {
      excerpts = doc.select(query, room, focus: focus, queryVector: asked);
    }

    final attached = <AiImage>[];
    final attachedPages = <int>[];
    if (ai.canSeeImages && pageImages != null) {
      final visuals = visualPages?.call() ?? const <int>{};
      final wanted = <int>[];
      if (focus.scope == QuestionScope.pages) {
        for (final p in focus.pages) {
          if (visuals.contains(p) && !wanted.contains(p) && wanted.length < 3) wanted.add(p);
        }
      } else {
        final cur = where?.page;
        if (cur != null && visuals.contains(cur)) wanted.add(cur);
        final visualMentioned = _visualWord.hasMatch(question);
        if (visualMentioned || wanted.isEmpty) {
          for (final p in excerpts.pages) {
            if (visuals.contains(p) && !wanted.contains(p) && wanted.length < 2) wanted.add(p);
          }
        }
        if (wanted.isEmpty && visuals.isNotEmpty && (visualMentioned || doc.isEmpty || visuals.length <= 2)) {
          final sorted = visuals.toList()..sort();
          wanted.addAll(sorted.take(2));
        }
      }
      for (final p in wanted) {
        if (attached.length >= 3) break;
        try {
          final imgs = await pageImages!(p);
          if (imgs.isNotEmpty) {
            for (final img in imgs) {
              if (attached.length >= 3) break;
              attached.add(img);
            }
            if (!attachedPages.contains(p)) attachedPages.add(p);
          }
        } catch (e) {
          debugPrint('reading visual page $p failed: $e');
        }
      }
    }

    final attachedLabels = [for (final p in attachedPages) tr('Page {n}', {'n': p + 1})];
    final about = <String>[
      if (where != null && where.title.isNotEmpty) 'The note is called "${where.title}"${pageCount > 1 ? ' and has $pageCount pages' : ''}.'
      else if (pageCount > 1) 'The note has $pageCount pages.',
      if (where?.page != null && pageCount > 1) 'The user is looking at page ${where!.page! + 1}.',
      _today(),
      if (!said.isEmpty)
        '${AiTexts.aboutSpoken.fill({'mark': spokenMark, 'example': said.chunks.first.where})} '
            '${'[$spokenMark'.allMatches(excerpts.text).length} of ${said.chunks.length} stretches of what was said are given.',
      if (excerpts.complete)
        (excerpts.text.trim().isEmpty && attached.isEmpty ? AiTexts.aboutEmpty : AiTexts.aboutComplete).fill()
      else if (focus.scope == QuestionScope.whole)
        AiTexts.aboutTooLong.fill()
      else if (focus.scope == QuestionScope.pages)
        AiTexts.aboutPages.fill({'pages': focus.pages.length == 1 ? 'page ${focus.pages.first + 1}' : 'pages ${focus.pages.map((p) => p + 1).join(', ')}'})
      else
        AiTexts.aboutPartial.fill(),
      if (attached.isNotEmpty)
        AiTexts.aboutImages.fill({'pages': attachedLabels.join(', ')}),
    ];
    final selected = where?.selected?.trim() ?? '';
    final marked = selected.isEmpty ? null : 'Selected by the user:\n${selected.length > 3000 ? '${selected.substring(0, 3000)}...' : selected}';
    final text = [
      about.join(' '),
      if (_mention.isNotEmpty) _mention,
      ?marked,
      if (excerpts.text.isNotEmpty) excerpts.text,
      for (final l in attachedLabels) '[$l image]',
    ].join('\n\n');
    final seen = <String>{};
    final marks = [
      for (final c in doc.chunks)
        if (seen.add(c.where)) KnownMark(c.where, page: c.page, audioId: c.audioId, at: c.at),
      for (final p in attachedPages)
        if (seen.add(tr('Page {n}', {'n': p + 1}))) KnownMark(tr('Page {n}', {'n': p + 1}), page: p),
    ];
    return _Read(excerpts, text, marks, about: [about.join(' '), ?marked].join('\n\n'), images: attached, visualPages: attachedPages);
  }

  /// The vector of each chunk of [doc] that is known: those kept from before, those read earlier in the conversation, and up to
  /// [_embedPerQuestion] more now (first those that share words with [query]).
  Future<List<Float32List?>> _vectorsOf(DocumentIndex doc, String query, Future<Float32List?> Function(String) embed) async {
    await (_keptLoading ??= () async {
      try {
        _vectors.addAll({for (final e in (await keptVectors?.call() ?? const <String, Float32List>{}).entries) vectorKey(e.key): e.value});
      } catch (e) {
        debugPrint('the kept vectors could not be read: $e');
      }
    }());
    final terms = searchTerms(query).toSet();
    // (what the model reads of a passage has its title and heading with it, as in the vectors that are kept)
    final texts = textsToEmbed([for (final c in doc.chunks) (page: c.page, said: c.at != null, text: c.text)]);
    final missing = <String>{for (final t in texts) if (!_vectors.containsKey(vectorKey(t))) t}.toList()
      ..sort((a, b) => searchTerms(b).where(terms.contains).length.compareTo(searchTerms(a).where(terms.contains).length));
    if (missing.isNotEmpty) {
      status = tr('Reading the note...');
      _notify();
    }
    for (final text in missing.take(_embedPerQuestion)) {
      final v = await embed(text);
      if (v == null) break;
      _vectors[vectorKey(text)] = v;
    }
    return [for (final t in texts) _vectors[vectorKey(t)]];
  }
}
