part of 'assistant_chat.dart';

/// How many times the model is asked for one request, and how many calls of one answer are looked at: a model that takes much (see
/// [_roomyChars]) is given more of both. (A model that goes round in circles must come to an end, and each call of a good one takes
/// a moment of the person's attention.)
const _agentRounds = 8, _roomyRounds = 24;
const _agentCalls = 5, _roomyCalls = 10;

/// How many tokens a request was over the limit of the service, when it says so ("Limit 8000, Requested 8093").
@visibleForTesting
int? tokensOver(String error) {
  final m = RegExp(r'Limit:? ([\d,]+), Requested:? ([\d,]+)', caseSensitive: false).firstMatch(error);
  if (m == null) return null;
  int of(int i) => int.parse(m[i]!.replaceAll(',', ''));
  final over = of(2) - of(1);
  return over > 0 ? over : null;
}

AiPrompt _continuePrompt(String system, String user, List<AiTurn> turns, List<AiImage> images) {
  if (turns.every((t) => t.calls.isEmpty && t.resultOf == null)) {
    return AiPrompt(system: system, user: user, history: List.of(turns), images: images);
  }
  final plain = <AiTurn>[];
  final results = <String>[];
  void flushResults() {
    if (results.isEmpty) return;
    plain.add(AiTurn(true, 'Tool results:\n${results.join('\n')}'));
    results.clear();
  }

  for (final t in turns) {
    if (t.resultOf != null) {
      results.add(t.text);
      continue;
    }
    flushResults();
    if (t.calls.isNotEmpty) {
      if (t.text.trim().isNotEmpty) plain.add(AiTurn(false, t.text));
    } else {
      plain.add(t);
    }
  }
  flushResults();
  var nextUser = user;
  if (nextUser.isEmpty) {
    if (plain.isNotEmpty && plain.last.fromUser) {
      nextUser = plain.removeLast().text;
    } else {
      nextUser = AiTexts.answerFromTools.fill();
    }
  }
  return AiPrompt(system: system, user: nextUser, history: plain, images: images);
}

/// What the calls of one reply are done with.
class _Turn {
  final List<AgentTool> tools;
  final ChatMessage answer;
  final Set<String> done;

  /// Only answering; else whether the person's own message asked for a change.
  final bool readOnly, directly;

  /// Whether there is an open note that is worked on (not a conversation about all notes).
  final bool openNote;

  /// Beside a note with more sources: what the tools give back of the open note is something to check citations against (see [_citable]).
  final bool beside;
  final Set<String>? open;
  final String? Function(String name)? groupOf;

  const _Turn(this.tools, this.answer, this.done, {required this.readOnly, required this.directly, required this.openNote, this.beside = false, this.open, this.groupOf});
}

/// A call that can be done.
class _Ready {
  final AgentCall call;
  final AgentTool tool;
  final AgentAction action;
  final ExtensionPermission? permission;

  /// The same call again has the same.
  final String key;
  final bool ask;

  const _Ready(this.call, this.tool, this.action, this.permission, this.key, {required this.ask});
}

/// The assistant's work with tools: the rounds, the calls and what is allowed.
extension _Rounds on AssistantChat {
  /// The tools that read the open note itself, from what the assistant reads anyway ([index]): whole pages, and a search in it (with the
  /// sentence model when there is one), plus visual inspection of pages or pictures when the model supports images. They need no asking.
  List<AgentTool> _noteTools(List<AiImage> roundImages, ChatMessage answer) => [
        AgentTool(
          name: 'note.pages',
          usage: 'note.pages {"from", "to"?} : $notePagesDoes',
          parameters: notePagesArguments,
          describe: (args) => AgentAction(tr('Read pages of the note')),
          run: (api, args) async {
            int? number(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}'.trim());
            final from = number(args['from'] ?? args['page']);
            if (from == null || from < 1) throw ExtensionError('"from" has to be a page number from 1.');
            final to = number(args['to']) ?? from;
            final doc = (await index!()).written;
            final pages = [for (var p = from - 1; p < math.min(to, from + 19); p++) p];
            final there = doc.pageCount;
            // (one running text without pages is all there is to read)
            final e = doc.select('', math.max(2000, ai.contextChars ~/ 2), focus: there == 0 ? const QuestionFocus(QuestionScope.whole) : QuestionFocus(QuestionScope.pages, pages));
            if (there == 0 && doc.chunks.isNotEmpty) return e.text;
            if (from > there) return 'The note has only $there pages.';
            return e.text.isEmpty ? 'Nothing is written on page${pages.length > 1 ? 's $from to $to' : ' $from'}.' : e.text;
          },
        ),
        AgentTool(
          name: 'note.find',
          usage: 'note.find {"query"} : $noteFindDoes',
          parameters: noteFindArguments,
          describe: (args) => AgentAction(tr('Look for "{text}" in the note', {'text': '${args['query'] ?? ''}'})),
          run: (api, args) async {
            final query = '${args['query'] ?? args.values.firstOrNull ?? ''}'.trim();
            if (query.isEmpty) throw ExtensionError('"query" has to be text.');
            var doc = await index!();
            final embed = this.embed;
            final asked = embed == null ? null : await embed(query);
            if (asked != null) doc = doc.withVectors(await _vectorsOf(doc, query, embed!));
            final e = doc.select(query, math.max(1500, ai.contextChars ~/ 4), queryVector: asked);
            return e.pages.isEmpty && asked == null ? 'Nothing in the note has these words.' : e.text;
          },
        ),
        if (ai.canSeeImages && (pageImages != null || imageById != null))
          AgentTool(
            name: 'note.view',
            usage: 'note.view {"page"?, "imageId"?} : $noteViewDoes',
            parameters: noteViewArguments,
            describe: (args) {
              final p = args['page'];
              return AgentAction(p != null ? tr('Look at page {n}', {'n': '$p'}) : tr('Look at picture'));
            },
            run: (api, args) async {
              final rawId = args['imageId']?.toString().trim();
              if (rawId != null && rawId.isNotEmpty && imageById != null) {
                final img = await imageById!(rawId);
                if (img == null) throw ExtensionError('There is no picture with the id "$rawId".');
                roundImages.add(img);
                return 'Attached picture "$rawId" below.';
              }
              final rawPage = args['page'];
              final pageNum = rawPage is num ? rawPage.toInt() : int.tryParse('${rawPage ?? ''}'.trim());
              if (pageNum == null || pageNum < 1) throw ExtensionError('"page" must be a 1-based page number, or give "imageId".');
              if (pageImages == null) throw ExtensionError('Page rendering is not available here.');
              final loaded = await pageImages!(pageNum - 1);
              if (loaded.isEmpty) return 'Page $pageNum has no visual image available.';
              roundImages.addAll(loaded);
              final label = tr('Page {n}', {'n': pageNum});
              if (!answer.known.any((k) => k.mark == label)) {
                answer.known = [...answer.known, KnownMark(label, page: pageNum - 1)];
                answer.given = '${answer.given}\n\n[$label image]';
              }
              return 'Attached image of $label below.';
            },
          ),
      ];

  /// The tool that opens a group of [agentToolGroups]: what it answers is how to use the tools in it.
  AgentTool _moreTool(List<AgentTool> all, Set<String> open) => AgentTool(
        name: 'tools.more',
        usage: 'tools.more {"group"} : ${AiTexts.moreToolsDoes.fill()} Groups: ${agentToolGroups.keys.join(', ')}.',
        parameters: {
          'type': 'object',
          'properties': {'group': {'type': 'string', 'enum': agentToolGroups.keys.toList()}},
          'required': ['group'],
        },
        describe: (args) => AgentAction(tr('Look at more tools')),
        run: (api, args) async {
          final group = '${args['group'] ?? args.values.firstOrNull ?? ''}'.trim();
          final tools = agentToolGroups[group];
          if (tools == null) throw ExtensionError('There is no group "$group". There are: ${agentToolGroups.keys.join(', ')}.');
          open.add(group);
          return 'These tools can be used now:\n${[for (final t in all) if (tools.$2.contains(t.name)) '- ${t.usage}'].join('\n')}';
        },
      );

  /// Works on [request]: the model answers, and as long as that answer has calls in it, they are done (with leave) and it is told what
  /// came of them. The answer that has no calls is what the person reads. With [readOnly] (a question, or a locked chat) it only
  /// answers, and may read more of the note on the way; nothing is asked of the person and nothing is changed. With [mayStart] it may
  /// then ask to edit ([startEditing]): true when it did. [directly]: the person's own message asked for a change (see [agentFreeInNote]).
  Future<bool> _act(NoteAgent agent, String request, String previous, List<AiTurn> history, ChatMessage answer, AiCancel cancel, {bool readOnly = false, bool directly = false, bool mayStart = false, List<AiImage> attachedImages = const []}) async {
    // (what the tools may give back in all of this turn, and what the searches and reads of the notes give: the passages to cite)
    _toolLeft = math.max(3000, ai.contextChars ~/ 2);
    final api = agent.api;
    final reading = _reading;
    final reader = reading != null && api is NotesReadApi ? api : null;
    reader?.notesKnowledge = reading;
    reader?.notesScope = scoping == null || _scope!.onlyHere ? null : _within;
    reader?.onNotesSeen = (hits) => _seen(answer, hits);
    reader?.nameOfNote = _nameOf;
    // (also with the open note as the only source, when the tools reach other notes)
    final asked = api is NotesReadApi ? api : null;
    asked?.onNoteGiven = (id) {
      _gave.add(id);
      _webTurn?.gave(id, scoping?.here ?? openNote);
    };
    final within = _within, scope = _scope;
    final limited = scoping != null && within != null && scope != null && !scope.onlyHere && !scope.on.any((i) => i.kind == ScopeKind.all);
    final here = scoping?.here;
    // a conversation beside a note that draws on more than that note still works on it, in a turn that may change things; not when
    // it is locked or not one of the sources, whose text stays where it is
    final beside = scoping != null && reading != null && index != null && !readOnly;
    final openToo = beside && here != null && (within?.contains(here) ?? false);
    // (its text goes with the request: the answer draws on it)
    if (openToo) _gave.add(here);
    final sources = await _makerSources();
    final make = <AgentTool>[
      if (makers case final m?)
        ...makerTools(m, sources: sources, mayUseRecall: () async => settings != null && await settings!.get(StudentContextSource.settingKey) != '0', openNote: scoping?.here ?? openNote, cancel: cancel, onProgress: (line) {
          status = line;
          _notify();
        }),
      if (!readOnly && !_tutoring && jobs != null) _jobTool(answer, sources),
      // (in a turn with Web on only; they change nothing, so also when only reading and with the tutor)
      if (_webTurn case final turn?) ..._webTools(turn),
    ];
    try {
      return await _actRounds(limited ? ScopedNotesApi.agentFor(agent, within, openNote: here, openTools: openToo) : agent, request, previous, history, answer, cancel,
          readOnly: readOnly, directly: directly, mayStart: mayStart, openToo: openToo, hidden: beside && !openToo, attachedImages: attachedImages, make: make);
    } finally {
      asked?.onNoteGiven = null;
      reader?.notesKnowledge = null;
      reader?.onNotesSeen = null;
      reader?.nameOfNote = null;
      reader?.notesScope = null;
    }
  }

  /// The passages a search or a read of the notes gave to the model, kept as the ones it was given: they may be cited (the marks), they
  /// are the sources of the answer, and the check of the citations reads them.
  void _seen(ChatMessage answer, List<NoteHit> hits) {
    for (final h in hits) {
      _webTurn?.gave(h.noteId, scoping?.here ?? openNote);
    }
    final given = StringBuffer(answer.given);
    for (final h in hits) {
      final title = _names[h.noteId] ?? h.title;
      final mark = '$title - ${h.label}';
      if (!answer.known.any((k) => k.mark == mark)) {
        final said = h.label.startsWith(spokenMark) ? _reading?.momentOf(h.noteId, h.label) : null;
        answer.known = [...answer.known, KnownMark(mark, title: title, page: h.page, noteId: h.noteId, audioId: said?.audioId ?? '', at: said?.at)];
        given.write('\n\n[$mark]\n${h.text}');
      }
      if (!answer.sources.any((o) => o.noteId == h.noteId && o.page == h.page)) answer.sources = [...answer.sources, ChatSource(h.noteId, title, h.page)];
    }
    answer.given = given.toString();
  }

  /// Makes what was sent of the open note in a turn beside more sources something its citations are checked against: each passage of
  /// [doc] that is in [sent], under its mark, after the passages of the other notes. (A conversation about the note alone has them in
  /// what it was given; here that is the passages of the other notes.) Nothing goes to the model from this.
  void _citable(ChatMessage answer, DocumentIndex doc, String sent) {
    String flat(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();
    final told = flat(sent);
    var given = answer.given;
    for (final c in doc.chunks) {
      final text = flat(c.text);
      if (text.isEmpty || !told.contains(text)) continue;
      if (!answer.known.any((k) => k.mark == c.where)) answer.known = [...answer.known, KnownMark(c.where, page: c.page, audioId: c.audioId, at: c.at)];
      final passage = '\n\n[${c.where}]\n${c.text}';
      if (!given.contains(passage)) given = '$given$passage';
    }
    answer.given = given;
  }

  Future<bool> _actRounds(NoteAgent agent, String request, String previous, List<AiTurn> history, ChatMessage answer, AiCancel cancel, {bool readOnly = false, bool directly = false, bool mayStart = false, bool openToo = false, bool hidden = false, List<AiImage> attachedImages = const [], List<AgentTool> make = const []}) async {
    // (the assistant of all notes has no open note: none of the tools that work inside one)
    final knowledge = _reading;
    final allNotes = knowledge != null;
    // (the passages that fit are given with the question whatever the model: they are found on the device in a moment, so the usual
    // question is answered in one round; a model with tools searches again with its own words only when they do not answer it)
    const prefill = true;
    final roundImages = <AiImage>[];
    final all = [
      if (allNotes && !openToo) ...[for (final t in agent.allTools) if (notesAgentTools.contains(t.name) || t.name.startsWith('ext_')) t] else ...[...agent.allTools, if (index != null) ..._noteTools(roundImages, answer)],
      ...make,
      if (_tutoring) _askTool(choiceOnly: _textCalls || !ai.canCallTools),
    ];
    final names = {for (final t in all) t.name};
    // (a look-up of concepts is offered only when some were read from the notes it may see)
    var concepts = false;
    if (agent.api case final ConceptApi look when names.contains('notes.concept')) concepts = await look.hasConcepts();
    if (!concepts) {
      all.removeWhere((t) => t.name == 'notes.concept');
      names.remove('notes.concept');
    }
    String? groupOf(String name) => allNotes && notesAgentCore.contains(name) ? null : agentGroupOf(name);
    final open = <String>{};
    bool closed(String group) => !open.contains(group) && agentToolGroups[group]!.$2.any(names.contains);
    final more = _moreTool(all, open);
    // (only reading: the tools that need no more than what the assistant reads anyway)
    bool reads(AgentTool t) => !t.changesNote && t.permission != ExtensionPermission.assistantTool && (t.permission == null || t.permission == ExtensionPermission.noteRead || granted.contains(t.permission));
    // ([startEditing] only goes with the request: a model that writes its calls as text is not offered it)
    List<AgentTool> usable() => readOnly
        ? [for (final t in all) if (reads(t) && groupOf(t.name) == null) t, if (mayStart && !_textCalls && ai.canCallTools) startEditing]
        : [for (final t in all) if (groupOf(t.name) == null || open.contains(groupOf(t.name))) t, if (agentToolGroups.keys.any(closed)) more];
    String moreText() => readOnly ? '' : agentMoreTools(open, only: names);
    final userSystem = ai.template(AiTask.assistant).system;
    final canView = ai.canSeeImages && (!allNotes || openToo) && (pageImages != null || imageById != null);
    final follow = readOnly && !_tutoring && ai.contextChars >= _roomyChars;
    String bare(bool native) => readOnly
        ? askSystem(allNotes ? ai.template(AiTask.notesAssistant).system : userSystem, textTools: native ? null : usable(), allNotes: allNotes, prefilled: prefill, canViewImages: canView, mayStart: mayStart && native)
        : allNotes && !openToo
            ? notesAgentSystem(tools: native ? null : usable(), more: moreText(), prefilled: prefill, hidden: hidden)
            : [
                native ? agentSystemNative(more: moreText(), canViewImages: canView) : agentSystem(usable(), more: moreText(), canViewImages: canView),
                if (openToo) AiTexts.besideNote.fill(),
              ].join('\n\n');
    String systemFor(bool native) => [bare(native), if (_followsChat && ai.contextChars >= _roomyChars) AiTexts.chatFollows.fill(), if (_tutoring) AiTexts.tutorRole.fill(), if (_webTurn case final web?) AiTexts.webOn.fill({'question': web.question.length > 600 ? '${web.question.substring(0, 600)}...' : web.question}), if (follow) AiTexts.nextQuestions.fill()].join('\n\n');

    final used = history.fold<int>(0, (sum, t) => sum + t.text.length) + systemFor(_textCalls || !ai.canCallTools).length;
    var budget = (ai.contextChars - used).clamp(1000, 1 << 30);
    var user = '';
    var userImages = <AiImage>[];
    var turns = <AiTurn>[];
    var visionStripped = false;
    // (where the request itself is in [turns]: before it, the note when it is given first, and what was said)
    var first = 0;
    Future<void> prepare() async {
      userImages = [...attachedImages];
      var lead = const <AiTurn>[];
      if (openToo) {
        // the passages of the sources, and the open note as the assistant of one note is given it, each with half the room
        final given = await _readNotes(knowledge!, request, previous, budget ~/ 2, answer);
        final read = await _read(request, previous, budget ~/ 2);
        userImages = [...attachedImages, ...read.images];
        final whole = _noteFirst(read);
        lead = whole?.lead ?? const [];
        user = [
          if (given.isNotEmpty) 'Passages of the notes:\n$given',
          agentRequest(_withStudent(whole?.text ?? read.text, note: readOnly ? '' : read.excerpts.text), request, whereAmI == null ? agent.selected?.call()?.trim() : null),
        ].join('\n\n');
        _citable(answer, await index!(), read.excerpts.text);
      } else if (allNotes) {
        final found = await _readNotes(knowledge, request, previous, budget, answer);
        final given = _withStudent(found);
        user = readOnly ? ai.converseNotesPrompt(given, request).user : notesAgentRequest(given, request);
        if (readOnly) answer.prompt = ai.converseNotesPrompt(given, request, history: history, images: userImages);
      } else {
        final read = await _read(request, previous, budget);
        userImages = [...attachedImages, ...read.images];
        answer.pages = read.excerpts.pages.isNotEmpty ? read.excerpts.pages : read.visualPages;
        answer.given = read.text;
        answer.known = read.marks;
        final whole = _noteFirst(read);
        lead = whole?.lead ?? const [];
        final body = _withStudent(whole?.text ?? read.text, note: readOnly ? '' : read.excerpts.text);
        // (what is selected is in what was read, when there is a [whereAmI] to say it)
        user = readOnly ? ai.conversePrompt(body, request).user : agentRequest(body, request, whereAmI == null ? agent.selected?.call()?.trim() : null);
        if (readOnly) answer.prompt = ai.conversePrompt(body, request, history: [...lead, ...history], images: userImages);
      }
      if (visionStripped) userImages = [];
      turns = [for (final t in [...lead, ...history]) visionStripped && t.images.isNotEmpty ? AiTurn(t.fromUser, t.text) : t];
      first = turns.length;
    }

    await prepare();
    final done = <String>{};
    final rounds = ai.contextChars >= _roomyChars ? _roomyRounds : _agentRounds;
    final most = ai.contextChars >= _roomyChars ? _roomyCalls : _agentCalls;
    var shrunk = false, lessRoom = false, reminded = false, silent = false, wroteCall = false;
    // (an answer that was held back because it may say that something was done)
    var unseen = '';
    var room = math.max(1200, ai.answerTokens);
    // (what was held back is shown after all when nothing better came: it may say that something was done, so the truth stands below it)
    bool showUnseen() {
      if (unseen.isEmpty || !_nothingTried(answer)) return false;
      answer.text = '$unseen\n\n${tr('(Nothing was changed.)')}';
      return true;
    }

    void stopped() {
      // (what was shown already stays)
      if (answer.text.trim().isEmpty) answer.text = tr('(stopped)');
      answer.cutOff = false;
    }

    for (var round = 0; round < rounds; round++) {
      cancel.cutOff = false;
      roundImages.clear();
      status = tr('Thinking...');
      _notify();
      final native = !_textCalls && ai.canCallTools;
      // (a call of a tool that is not at hand is still known by its name: one of a group opens the group, one that would change the note
      // while answering is told why it cannot)
      final tools = [...usable(), for (final t in all) if (!usable().contains(t)) t];
      final String reply;
      final List<AiToolCall> sent;
      final List<AgentCall> calls;
      try {
        if (native) {
          // the service takes the tools with the request and answers with calls: nothing for the model to write as text
          final r = await ai.generateWithTools(
            AiPrompt(system: systemFor(true), user: user, history: turns, exact: true, images: userImages),
            [for (final t in usable()) t.spec],
            maxTokens: room,
            cancel: cancel,
            onPartial: (partial) {
              answer.text = follow ? _splitNext(partial).text : partial;
              _notify();
            },
          );
          reply = r.text;
          sent = r.calls;
          calls = [
            for (final c in r.calls) AgentCall(tools.where((t) => t.wire == c.name).firstOrNull?.name ?? c.name, c.args, id: c.id, error: c.error),
          ];
        } else {
          reply = await ai.generate(
            AiPrompt(system: systemFor(false), user: user, history: turns, exact: true, images: userImages),
            maxTokens: room,
            cancel: cancel,
            whole: false,
            onPartial: (partial) {
              answer.text = follow ? _splitNext(visibleAnswer(partial)).text : visibleAnswer(partial);
              _notify();
            },
          );
          sent = const [];
          calls = parseToolCalls(reply);
        }
      } on ToolsNotSupported catch (e) {
        // this model or server takes no tools: from now on the calls are written as text (only at the start, before any call was made)
        if (!native || round > 0) rethrow;
        debugPrint('no tools with the request, calls as text instead: $e');
        _textCalls = true;
        round--;
        continue;
      } on ImagesNotSupported {
        if (visionStripped) rethrow;
        visionStripped = true;
        userImages = const [];
        for (var i = 0; i < turns.length; i++) {
          if (turns[i].images.isNotEmpty) {
            turns[i] = AiTurn(turns[i].fromUser, turns[i].text, calls: turns[i].calls, resultOf: turns[i].resultOf);
          }
        }
        if (user == 'Here are the requested image(s):') {
          user = AiTexts.noPictures.fill();
        }
        round--;
        continue;
      } catch (e) {
        // (a service that counts the room for the answer too, and is only a little over: less room for it, and nothing is left out)
        final over = tokensOver('$e');
        if (!lessRoom && over != null && room - over - 100 >= 1200 && AssistantChat._wasTooLarge(e, cancel)) {
          lessRoom = true;
          room -= over + 100;
          answer.text = '';
          round--;
          continue;
        }
        // (the request was too large for the service: once more with less)
        if (shrunk || !AssistantChat._wasTooLarge(e, cancel)) {
          // (only asking again failed, at a limit for example: the answer there was is not lost for it)
          if (showUnseen()) return false;
          rethrow;
        }
        shrunk = true;
        answer.text = '';
        if (round == 0) {
          budget = math.min(budget, answer.given.length) ~/ 2;
          await prepare();
        } else {
          final shorter = _shorten(turns, user, first: first, native: native);
          if (shorter == null) {
            if (showUnseen()) return false;
            rethrow;
          }
          user = shorter;
          _toolLeft ~/= 2;
        }
        round--;
        continue;
      }
      final written = native || calls.isEmpty ? reply : visibleAnswer(reply);
      final split = follow ? _splitNext(written) : (text: written, next: const <String>[], cut: false);
      if (cancel.cancelled) {
        if (answer.text.trim().isEmpty) answer.text = split.text.trim();
        if (answer.text.isEmpty) showUnseen();
        stopped();
        return false;
      }
      if (native && mayStart && calls.any((c) => c.name == startEditing.name)) return true;
      // (a call that stands in the answer as text was not made, whatever the answer says)
      if (native && calls.isEmpty && !wroteCall && !cancel.cutOff && round + 1 < rounds && _writesCall(split.text, [...usable(), if (_followsChat) ...agentTools])) {
        wroteCall = true;
        if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
        turns.add(AiTurn(false, reply));
        user = AiTexts.writtenCall.fill();
        userImages = [];
        answer.text = '';
        continue;
      }
      // (a change was asked for and none worked: the answer must not say that it was made. Once, the model is told so)
      if (calls.isEmpty && directly && !reminded && !cancel.cutOff && round + 1 < rounds && _noChangeWorked(answer)) {
        reminded = true;
        if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
        if (reply.trim().isNotEmpty) turns.add(AiTurn(false, reply));
        user = AiTexts.nothingChanged.fill();
        userImages = [];
        answer.text = '';
        continue;
      }
      // (a change was asked for and none was even tried: a model may say "Done" all the same. Once, it is told that nothing was done)
      if (calls.isEmpty && directly && !_tutoring && !reminded && !cancel.cutOff && round + 1 < rounds && !split.text.trim().endsWith('?') && _nothingTried(answer)) {
        reminded = true;
        unseen = split.text.trim();
        if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
        if (reply.trim().isNotEmpty) turns.add(AiTurn(false, reply));
        user = [AiTexts.nothingTried.fill(), ?_aboutLastChange].join('\n\n');
        userImages = [];
        answer.text = '';
        continue;
      }
      // (no change was asked for in words the app knows, but the answer says that one was made, and none was. A bare "Done." after a search is about the search)
      if (calls.isEmpty && !directly && mayStart && !reminded && !cancel.cutOff && round + 1 < rounds && !request.contains('?') && saysItChanged(split.text) && _nothingTried(answer) && (split.text.trim().length > 8 || answer.steps.isEmpty)) {
        reminded = true;
        unseen = split.text.trim();
        if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
        turns.add(AiTurn(false, reply));
        user = AiTexts.nothingTried.fill();
        userImages = [];
        answer.text = '';
        continue;
      }
      // (nothing at all came back, which happens now and then: asked once more, the same way)
      if (calls.isEmpty && !silent && split.text.trim().isEmpty && unseen.isEmpty && round + 1 < rounds && !answer.steps.any((s) => !s.isNote)) {
        silent = true;
        answer.text = '';
        continue;
      }
      if (calls.isEmpty) {
        // (the list of what was done is the app's, in what the model is given of earlier answers: some write one of their own)
        answer.text = split.text.replaceFirst(RegExp(r'\s*\(Actions taken:[^\n]*\)\s*$'), '').trim();
        if (answer.text.isEmpty) showUnseen();
        answer.next = split.next;
        answer.cutOff = cancel.cutOff && !cancel.cancelled && !split.cut;
        if (answer.cutOff) {
          answer.prompt = _continuePrompt(systemFor(false), user, turns, userImages);
        }
        if (answer.text.isEmpty) {
          final worked = answer.steps.any((s) => !s.isNote);
          answer.text = worked ? tr('Done.') : tr('The model gave no answer.');
          answer.failed = !worked;
        }
        return false;
      }
      // (what was written next to the calls is part of the work, not of the answer)
      final words = native || reply.contains('<tool') ? split.text.replaceAll('```', '').trim() : '';
      if (words.isNotEmpty) answer.steps = [...answer.steps, AgentStep.note(words.length > 200 ? '${words.substring(0, 200)}...' : words)];
      answer.text = '';
      final results = <String>[];
      // (calls next to each other that only read, and need no leave, run at the same time; calls next to each other that need the
      // same leave are asked about together and run one after the other; any other runs alone and in its place)
      // (before any call is weighed: what the model was given so far may be somebody else's writing)
      await _lookForeign(answer);
      var at = 0;
      while (at < calls.length) {
        if (at >= most) {
          results.add('${calls[at++].name}: not done, there were too many calls at once.');
          continue;
        }
        if (_tutoring && calls[at].name == 'tutor.ask') {
          final call = calls[at++];
          final refused = call.error ?? _askQuestion(answer, call.args, choiceOnly: !native && !ai.canCallTools, seen: results.join('\n'));
          if (refused != null) {
            results.add('${call.name}: $refused');
            continue;
          }
          // (the turn ends with the question: what else was asked for is not done)
          answer.text = split.text.replaceAll('```', '').trim();
          if (words.isNotEmpty && answer.steps.lastOrNull?.isNote == true) answer.steps = answer.steps.sublist(0, answer.steps.length - 1);
          return false;
        }
        final turn = _Turn(tools, answer, done, readOnly: readOnly, directly: directly, openNote: !allNotes || openToo, beside: openToo, open: open, groupOf: groupOf);
        final together = _together(agent, turn, calls, at, most);
        if (together != null) {
          results.addAll(await _askTogether(agent, turn, together));
          at += together.length;
        } else {
          var end = at + 1;
          if (_atOnce(tools, calls[at], readOnly)) {
            while (end < calls.length && end < most && _atOnce(tools, calls[end], readOnly)) {
              end++;
            }
          }
          final made = await Future.wait([for (final call in calls.sublist(at, end)) _call(agent, turn, call)]);
          // (in the order of the calls, so that the room for results is shared out the same way whichever came first)
          results.addAll([for (final result in made) result()]);
          at = end;
        }
        if (cancel.cancelled) {
          stopped();
          return false;
        }
        // (the job goes on by itself: the turn is over)
        if (answer.job != null) {
          answer.text = tr('This goes on by itself, also when you leave this note.');
          return false;
        }
      }
      if (native) {
        // every call is answered, each under its own id
        if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
        turns.add(AiTurn(false, reply, calls: sent));
        for (final (i, c) in sent.indexed) {
          turns.add(AiTurn(false, results[i], resultOf: c.id));
        }
        user = roundImages.isEmpty ? '' : 'Here are the requested image(s):';
        userImages = List.of(roundImages);
      } else {
        turns
          ..add(AiTurn(true, user, images: userImages))
          ..add(AiTurn(false, reply));
        user = readOnly ? 'Results:\n${results.join('\n')}\n\nRead more if you need to, otherwise answer the question.' : agentResults(results);
        userImages = List.of(roundImages);
      }
    }
    // the rounds are used up: once more without tools, to say what was done and what is left
    answer.unfinished = true;
    answer.text = '';
    status = tr('Writing...');
    _notify();
    var said = '';
    try {
      cancel.cutOff = false;
      final flat = _continuePrompt(systemFor(!_textCalls && ai.canCallTools), user, turns, userImages);
      final reply = await ai.generate(
        AiPrompt(system: flat.system, user: '${flat.user}\n\n${AiTexts.outOfRounds.fill()}', history: flat.history, exact: true, images: flat.images),
        maxTokens: math.max(1200, ai.answerTokens),
        cancel: cancel,
        whole: false,
        onPartial: (partial) {
          answer.text = follow ? _splitNext(visibleAnswer(partial)).text : visibleAnswer(partial);
          _notify();
        },
      );
      final split = follow ? _splitNext(visibleAnswer(reply)) : (text: visibleAnswer(reply), next: const <String>[], cut: false);
      said = split.text.trim();
      answer.next = split.next;
    } catch (e) {
      debugPrint('what was done could not be said: $e');
    }
    if (said.isNotEmpty) {
      answer.text = said;
    } else if (cancel.cancelled) {
      stopped();
    } else {
      answer.text = tr('The assistant stopped after {n} rounds without finishing.', {'n': rounds});
    }
    return false;
  }

  /// Halves the longest of what the tools gave back (in [turns] from the request at [first] on, and [user] when it is that too):
  /// the new [user], null when nothing is long enough to be worth it.
  String? _shorten(List<AiTurn> turns, String user, {required int first, required bool native}) {
    // (with calls written as text, what came of them is what the app said after the request)
    final at = [for (var i = first; i < turns.length; i++) if (turns[i].resultOf != null || (!native && i > first && turns[i].fromUser)) i];
    final longest = at.fold<int>(native ? 0 : user.length, (most, i) => math.max(most, turns[i].text.length));
    if (longest < 1200) return null;
    String cut(String text) => text.length * 2 < longest ? text : fitText(text, text.length ~/ 2);
    for (final i in at) {
      final t = turns[i];
      turns[i] = AiTurn(t.fromUser, cut(t.text), images: t.images, resultOf: t.resultOf);
    }
    return native ? user : cut(user);
  }

  /// Whether [call] may run at the same time as its neighbours: it only reads, and nobody has to be asked. (Looking at a picture
  /// is left out: the pictures go to the model in the order they were asked for.)
  bool _atOnce(List<AgentTool> tools, AgentCall call, bool readOnly) {
    final tool = call.error == null ? tools.where((t) => t.name == call.name).firstOrNull : null;
    // (a search waits for its card, and pages are counted and shown one after the other)
    if (tool == null || !tool.onlyReads || tool.name == 'note.view' || tool.name == _webSearchName || tool.name == _webReadName) return false;
    final permission = tool.permissionFor(call.args);
    return permission == null || _covered(permission) || (readOnly && permission == ExtensionPermission.noteRead);
  }

  /// Whether changes of the note were tried in this turn, and every one of them failed (not: was refused by the person).
  static bool _noChangeWorked(ChatMessage answer) {
    final changes = answer.steps.where((s) => s.tool?.changesNote ?? false);
    return changes.isNotEmpty && changes.every((s) => s.state == AgentStepState.failed);
  }

  /// Whether [text] has the call of one of [tools] in it that would change something ("note.replaceText {...}").
  static bool _writesCall(String text, List<AgentTool> tools) =>
      tools.any((t) => !t.onlyReads && RegExp('(?:${RegExp.escape(t.name)}|${RegExp.escape(t.wire)})`?\\s*[({]').hasMatch(text));

  /// Whether nothing that changes or makes something was tried in this turn: the note was only read, if anything.
  static bool _nothingTried(ChatMessage answer) => !answer.steps.any((s) => s.tool != null && !s.tool!.onlyReads);

  /// What [call] would do and what it needs, or why it is not done. Nothing is asked or shown yet.
  ({_Ready? ready, String? failed, String reply}) _prepare(_Turn turn, AgentCall call, Set<String> done) {
    ({_Ready? ready, String? failed, String reply}) not(String? summary, String reply) => (ready: null, failed: summary, reply: reply);
    if (call.error != null) return not(tr('A call that could not be read'), call.error!);
    final tools = turn.tools;
    final tool = tools.where((t) => t.name == call.name).firstOrNull;
    if (tool == null) return not(call.name, 'there is no tool "${call.name}". There are: ${tools.map((t) => t.name).join(', ')}.');
    // (a tool of a group that was not opened, called by its name: it is meant, and the group is open from now on)
    final group = (turn.groupOf ?? agentGroupOf)(tool.name);
    if (group != null) turn.open?.add(group);
    // (what is written somewhere says where it is from by itself: the numbers of the web are those of this answer only)
    if (_webTurn case final web? when !tool.onlyReads) call = web.written(call, links: tool.changesNote);
    // (asking the person the same thing twice is no use: the model is going round in circles)
    // (the same text for the note is the same call, wherever it is to go: a text that was added is not added once more elsewhere)
    final key = jsonEncode([call.name, tool.name == 'note.insertText' && call.args['text'] is String ? (call.args['text'] as String).trim() : call.args]);
    if (done.contains(key)) return not(null, '${call.name}: ${AiTexts.repeatedTool.fill()}');
    final AgentAction action;
    try {
      action = tool.describe(call.args);
    } on ExtensionError catch (e) {
      return not(call.name, '${call.name}: ${e.message}');
    }
    if (deletesMoved([for (final s in turn.answer.steps) if (s.state == AgentStepState.done && s.tool != null) (s.tool!.name, s.args)], tool.name, call.args)) {
      return not(action.summary, '${call.name}: nothing was deleted. You moved this text before, in this same request: it stands in the note only once, at its new place, and nothing is left at the old one.');
    }
    final permission = tool.permissionFor(call.args);
    final readOnly = turn.readOnly;
    if (readOnly && (tool.changesNote || (tool is MakerTool && !tool.onlyReads) || (permission != null && permission != ExtensionPermission.noteRead && !granted.contains(permission)))) {
      return not(action.summary, '${call.name}: ${AiTexts.readOnlyTool.fill()}');
    }
    return (ready: _Ready(call, tool, action, permission, key, ask: _needsLeave(turn, tool, permission)), failed: null, reply: '');
  }

  /// Whether the person has to say yes to a call of [tool].
  bool _needsLeave(_Turn turn, AgentTool tool, ExtensionPermission? permission) {
    // before any other rule: once web text was in the conversation, whatever does not only read is asked about, whatever was allowed
    if (_webRead && !tool.onlyReads) return true;
    // then: after other foreign text, what reaches beyond the open note is asked about, whatever was allowed
    if (_foreign.isNotEmpty && asksAfterForeignText(tool.name, onlyReads: tool.onlyReads, directly: turn.directly, openNote: turn.openNote, maker: tool is MakerTool)) return true;
    if (permission == null || (turn.readOnly && permission == ExtensionPermission.noteRead)) return false;
    if (turn.readOnly) return !_covered(permission);
    // study material: a job the model starts itself is always asked about; asked for, it is free for the open note, and reaching other
    // notes follows the rule for reading them
    if (tool is MakerTool && !tool.onlyReads) return !turn.directly || (permission == ExtensionPermission.notesReadAll && !_covered(permission));
    if (tool.name == jobPlanName) return _jobNeedsLeave(turn, permission);
    // the person's own message asked for a change: what the note's undo takes back, cards and a new note are made at once
    if (turn.directly) return !(turn.openNote ? agentFreeInNote : agentFreeAnywhere).contains(tool.name) && !_covered(permission);
    // the model's own idea to edit (a page it read may have put it there): everything that changes is asked about, whatever was
    // allowed for the chat before or came with it ([granted]); only what is allowed from a card of this turn counts
    if (!tool.onlyReads) return !_thisTurn.contains(permission);
    return !_covered(permission);
  }

  /// What [ready] would change, tried on [scratch] copies of the text (they are changed, so that the next change can be tried on top);
  /// null for a tool that does not change the text. Fails with [ExtensionError] when it cannot be done.
  AgentPreview? _tried(_Ready ready, List<RichInlineTextController>? scratch) => scratch == null ? null : ready.tool.preview?.call(scratch, ready.call.args);

  AgentStep _step(ChatMessage answer, _Ready ready, AgentPreview? preview) {
    final step = AgentStep(ready.tool, ready.action, ready.ask ? AgentStepState.asking : AgentStepState.running, ready.permission)
      ..preview = preview
      ..afterWeb = ready.ask && _webRead && !ready.tool.onlyReads
      ..foreign = ready.ask && !_webRead && _foreignHolds(ready.tool) ? foreignTextReason(_foreign) : ''
      ..args = ready.call.args;
    answer.steps = [...answer.steps, step];
    return step;
  }

  /// A call that cannot be done is shown too, with why: the person should not have to guess what went wrong.
  String _refuse(ChatMessage answer, String? summary, String why) {
    if (summary == null) return why;
    answer.steps = [...answer.steps, AgentStep(null, AgentAction(summary), AgentStepState.failed)..result = why];
    _notify();
    return 'Error: $why';
  }

  /// Does [call], if the person lets it happen. What comes back is for the model, once it is called: what is read is counted against
  /// the room of the turn then (see [_fit]).
  Future<String Function()> _call(NoteAgent agent, _Turn turn, AgentCall call) async {
    final answer = turn.answer;
    final (:ready, :failed, :reply) = _prepare(turn, call, turn.done);
    if (ready == null) {
      final said = _refuse(answer, failed, reply);
      return () => said;
    }
    // what it would change is tried on copies first: the person looks at that when asked, and a change that cannot be done is not asked about
    AgentPreview? preview;
    final copies = agent.copies;
    if (ready.ask && ready.tool.preview != null && copies != null) {
      final scratch = copies();
      try {
        preview = _tried(ready, scratch);
      } on ExtensionError catch (e) {
        final said = _refuse(answer, ready.action.summary, '${call.name}: ${e.message}');
        return () => e is ToldError ? 'Error: ${call.name}: ${e.forModel}' : said;
      } finally {
        for (final c in scratch) {
          c.dispose();
        }
      }
    }
    final step = _step(answer, ready, preview);
    if (ready.ask) {
      final choice = await _ask([step]);
      if (choice == AgentChoice.deny) return _denied(call, step);
      _allowFor(ready, choice);
      step.state = AgentStepState.running;
    }
    return _run(agent, turn, ready, step);
  }

  /// The calls from [at] on that need the same leave, to ask about on one card (as they would be after one another); null when there
  /// are not two of them.
  List<({_Ready ready, AgentPreview? preview})>? _together(NoteAgent agent, _Turn turn, List<AgentCall> calls, int at, int most) {
    final found = <({_Ready ready, AgentPreview? preview})>[];
    final seen = {...turn.done};
    List<RichInlineTextController>? scratch;
    try {
      for (var i = at; i < calls.length && i < most; i++) {
        final ready = _prepare(turn, calls[i], seen).ready;
        if (ready == null || !ready.ask || (found.isNotEmpty && ready.permission != found.first.ready.permission)) break;
        AgentPreview? preview;
        if (ready.tool.preview != null) {
          scratch ??= agent.copies?.call();
          try {
            preview = _tried(ready, scratch);
          } on ExtensionError {
            break; // (it may need what comes before it: it is looked at again when its turn comes)
          }
        }
        seen.add(ready.key);
        found.add((ready: ready, preview: preview));
      }
    } finally {
      for (final c in scratch ?? const <RichInlineTextController>[]) {
        c.dispose();
      }
    }
    return found.length < 2 ? null : found;
  }

  /// Asks once about [calls], then does them in their order; each has its own result.
  Future<List<String>> _askTogether(NoteAgent agent, _Turn turn, List<({_Ready ready, AgentPreview? preview})> calls) async {
    final together = Object();
    final steps = [for (final c in calls) _step(turn.answer, c.ready, c.preview)..together = together];
    final choice = await _ask(steps);
    if (choice != AgentChoice.deny) _allowFor(calls.first.ready, choice);
    for (final step in steps) {
      step.state = choice == AgentChoice.deny ? AgentStepState.refused : AgentStepState.running;
    }
    _notify();
    final results = <String>[];
    for (final (i, c) in calls.indexed) {
      if (choice == AgentChoice.deny) {
        results.add(_denied(c.ready.call, steps[i])());
      } else if (_cancel?.cancelled ?? false) {
        steps[i].state = AgentStepState.refused;
        results.add('${c.ready.call.name}: not done, the user stopped.');
      } else {
        results.add((await _run(agent, turn, c.ready, steps[i]))());
      }
    }
    return results;
  }

  String Function() _denied(AgentCall call, AgentStep step) {
    step.state = AgentStepState.refused;
    _notify();
    return () => '${call.name}: the user did not allow this.';
  }

  /// Keeps what a card allowed. After web text, a card for a change covers only the calls on it: nothing is kept.
  void _allowFor(_Ready ready, AgentChoice choice) {
    if (_webRead && !ready.tool.onlyReads || _foreignHolds(ready.tool)) return;
    if (ready.permission case final permission?) _allow(choice, permission);
  }

  void _allow(AgentChoice choice, ExtensionPermission permission) {
    if (asksEachTurn(permission)) {
      _thisTurn.add(permission);
    } else if (choice == AgentChoice.always) {
      _allowed.add(permission);
      _thisTurn.add(permission);
    }
  }

  Future<String Function()> _run(NoteAgent agent, _Turn turn, _Ready ready, AgentStep step) async {
    final _Ready(:call, :tool, :action, :permission, :key) = ready;
    status = action.summary;
    _notify();
    // (marked before it runs, so that the same call next to it is seen as done already; taken out again when it does not work)
    turn.done.add(key);
    try {
      // (the note as it is, kept first: whatever the assistant does can be gone back from)
      if (tool.changesNote) await agent.beforeChange?.call(action.summary);
      step.tried = true;
      _webTurn?.ran(tool, call.args, scoping?.here ?? openNote);
      final String result;
      try {
        if (tool is MakerTool) {
          await saveOpenNote?.call();
          final made = await tool.make(call.args);
          result = made.text;
          // (what it drew on is put away with the answer when one of the notes is locked)
          _gave.addAll(made.noteIds);
          if (!tool.onlyReads) {
            step.made = ChatMade(made);
            turn.answer.made = [...turn.answer.made, step.made!];
            onChanged?.call();
          }
        } else {
          result = await tool.run(agent.api, call.args);
        }
      } catch (_) {
        // (it may have changed something before it failed: that is compared and kept too; what the tool said stays what is told)
        try {
          if (tool.changesNote) await agent.afterChange?.call(action.summary);
        } catch (_) {}
        rethrow;
      }
      if (tool.changesNote) await agent.afterChange?.call(action.summary);
      // (what was read before may not be so any more: it can be read again)
      if (!tool.onlyReads) turn.done.removeWhere((k) => turn.tools.any((t) => t.onlyReads && k.startsWith('[${jsonEncode(t.name)},')));
      // (something that needed leave changed something: the lists on screen are to show it)
      if (permission != null && !(turn.readOnly || permission == ExtensionPermission.noteRead || permission == ExtensionPermission.notesReadAll)) onChanged?.call();
      if (tool.name == 'notes.create') {
        step.madeNote = RegExp(r'\(id (.+)\)\.$').firstMatch(result)?[1];
        final made = step.madeNote;
        if (made != null) step.madeStamp = await agent.api.noteStamp(made);
      }
      if (!tool.onlyReads) await _markWritten(tool, step);
      // (what was read of the open note, to check what the answer cites of it; read again, as the turn may have changed it)
      final ofNote = turn.beside && const {'note.get', 'note.pages', 'note.find', 'pdf.read', 'pdf.search'}.contains(tool.name) && '${call.args['id'] ?? ''}'.isEmpty;
      final doc = ofNote ? await index!() : null;
      step.state = AgentStepState.done;
      final lost = deletedForHeading([for (final s in turn.answer.steps) if (s.state == AgentStepState.done && s.tool != null && s != step) (s.tool!.name, s.args)], tool.name, call.args);
      return () {
        final told = '${_fit(call.name, result)}$lost';
        if (doc != null) _citable(turn.answer, doc, told);
        return told;
      };
    } catch (e) {
      step
        ..state = AgentStepState.failed
        ..result = userMessage(e);
      turn.done.remove(key);
      final lost = deletedBefore([for (final s in turn.answer.steps) if (s.state == AgentStepState.done && s.tool != null) (s.tool!.name, s.args)], call.name, call.args);
      return () => 'Error in ${call.name}: ${e is ToldError ? e.forModel : step.result}$lost';
    } finally {
      _notify();
    }
  }

  /// What the model is told came of [name]: what is read may be longer than it can take in, so one result has a share of its room,
  /// and the turn has a budget.
  String _fit(String name, String result) {
    if (_toolLeft <= 0) return '$name: ${AiTexts.turnFull.fill()}';
    final cap = math.min(math.max(1500, ai.contextChars ~/ 4), _toolLeft);
    final shown = result.length > cap
        ? '${result.substring(0, cap)}\n[Truncated: $cap of ${result.length} characters shown. ${AiTexts.readInParts.fill()}]'
        : result;
    _toolLeft -= shown.length;
    return '$name: $shown';
  }

  /// Waits for what the person says about [steps] (one card).
  Future<AgentChoice> _ask(List<AgentStep> steps) async {
    final choice = _choice = Completer<AgentChoice>();
    status = tr('Waiting for your answer...');
    _notify();
    final said = await choice.future;
    _choice = null;
    return said;
  }
}
