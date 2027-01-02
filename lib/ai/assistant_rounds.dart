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

  /// What the person asked for.
  final String request;

  const _Turn(this.tools, this.answer, this.done, {required this.readOnly, required this.directly, required this.openNote, this.beside = false, this.open, this.groupOf, this.request = ''});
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
    // (what the request is about by its words is at hand at once: a model that has to look for a tool takes the nearest one instead)
    final before = messages.where((m) => !m.fromUser && m != answer).lastOrNull;
    final atHand = toolsNamedIn(request, before: [if (before != null && before.hidden == null) for (final s in before.steps) if (s.tool != null && s.state == AgentStepState.done) s.tool!.name]);
    String? groupOf(String name) {
      if (atHand.contains(name) || allNotes && notesAgentCore.contains(name)) return null;
      final group = agentGroupOf(name);
      return readOnly && agentGroupsWhenReading.contains(group) ? null : group;
    }
    final open = <String>{};
    bool closed(String group) => !open.contains(group) && agentToolGroups[group]!.$2.any(names.contains);
    final more = _moreTool(all, open);
    // (only reading: the tools that need no more than what the assistant reads anyway)
    bool reads(AgentTool t) => !t.changesNote && t.permission != ExtensionPermission.assistantTool && (t.permission == null || t.permission == ExtensionPermission.noteRead || granted.contains(t.permission));
    // ([startEditing] only goes with the request: a model that writes its calls as text is not offered it)
    // (the person wanted no search: the tool for it is not offered any more in this turn)
    bool offered(AgentTool t) => t.name != _webSearchName || !(_webTurn?.refused ?? false);
    List<AgentTool> usable() => readOnly
        ? [for (final t in all) if (offered(t) && reads(t) && groupOf(t.name) == null) t, if (mayStart && !_textCalls && ai.canCallTools) startEditing]
        : [for (final t in all) if (offered(t) && (groupOf(t.name) == null || open.contains(groupOf(t.name)))) t, if (agentToolGroups.keys.any(closed)) more];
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
      user = _asAnswer(user, request);
      if (visionStripped) userImages = [];
      turns = [for (final t in [...lead, ...history]) visionStripped && t.images.isNotEmpty ? AiTurn(t.fromUser, t.text) : t];
      first = turns.length;
    }

    await prepare();
    final done = <String>{};
    final rounds = ai.contextChars >= _roomyChars ? _roomyRounds : _agentRounds;
    final most = ai.contextChars >= _roomyChars ? _roomyCalls : _agentCalls;
    // (how often nothing at all came back)
    var silent = 0;
    var shrunk = false, lessRoom = false, reminded = false, wroteCall = false;
    var busyTimes = 0;
    // how many rounds in a row asked only for what was done already
    var circles = 0;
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
      // (it was told to ask which note is meant: the question is its answer, and no reason to send it back to work)
      if (done.contains('which note')) reminded = true;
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
            _ids.prompt(AiPrompt(system: systemFor(true), user: user, history: turns, exact: true, images: userImages)),
            [for (final t in usable()) t.spec],
            maxTokens: room,
            cancel: cancel,
            onPartial: (partial) {
              answer.text = follow ? _splitNext(partial).text : partial;
              _notify();
            },
          );
          reply = _ids.restore(r.text);
          sent = [for (final c in r.calls) AiToolCall(c.id, c.name, _ids.args(c.args), error: c.error, extra: c.extra)];
          calls = [
            for (final c in sent) AgentCall(tools.where((t) => t.wire == c.name).firstOrNull?.name ?? c.name, c.args, id: c.id, error: c.error),
          ];
        } else {
          reply = _ids.restore(await ai.generate(
            _ids.prompt(AiPrompt(system: systemFor(false), user: user, history: turns, exact: true, images: userImages)),
            maxTokens: room,
            cancel: cancel,
            whole: false,
            onPartial: (partial) {
              answer.text = follow ? _splitNext(visibleAnswer(partial)).text : visibleAnswer(partial);
              _notify();
            },
          ));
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
        // (a service that is overloaded for a moment is asked again: what was done so far is not thrown away for it)
        if (busyTimes < AssistantChat.busyPauses.length && e is AiServiceError && const {500, 502, 503, 504, 529}.contains(e.status) && !cancel.cancelled) {
          status = tr('The AI service is busy. Trying again...');
          answer.text = '';
          _notify();
          final until = DateTime.now().add(AssistantChat.busyPauses[busyTimes++]);
          while (DateTime.now().isBefore(until) && !cancel.cancelled) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          if (cancel.cancelled) {
            stopped();
            return false;
          }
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
      if (native && mayStart && (calls.any((c) => c.name == startEditing.name) || calls.isEmpty && RegExp('^\\W*(?:"name"\\s*:\\s*")?(?:${RegExp.escape(startEditing.name)}|${RegExp.escape(startEditing.wire)})\\b').hasMatch(split.text))) {
        answer.text = '';
        return true;
      }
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
      // (it looked at the tasks, and the one that is meant is not among them: there is nothing to do)
      final notThere = aboutTaskThere(request) && answer.steps.any((s) => s.tool?.name == 'tasks.list' && s.state == AgentStepState.done);
      if (calls.isEmpty && directly && !notThere && !_tutoring && !reminded && !cancel.cutOff && round + 1 < rounds && !split.text.trim().endsWith('?') && _nothingTried(answer)) {
        reminded = true;
        unseen = split.text.trim();
        if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
        if (reply.trim().isNotEmpty) turns.add(AiTurn(false, reply));
        final look = toLookUp(request, {for (final s in answer.steps) ?s.tool?.name});
        final with_ = look == null ? const <String>[] : look.tools.where({for (final t in usable()) t.name}.contains).toList();
        user = [AiTexts.nothingTried.fill(), ?_aboutLastChange, if (look != null && with_.isNotEmpty) AiTexts.lookUp.fill({'what': look.what, 'tools': with_.join(', ')})].join('\n\n');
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
      // (something was told, and the answer is the note as it should be now, written out instead of changed)
      if (calls.isEmpty && !directly && mayStart && !reminded && !cancel.cutOff && round + 1 < rounds && _nothingTried(answer) && tellsFact(request) && RegExp(r'^#{1,6} \S', multiLine: true).allMatches(split.text).length > 1) {
        reminded = true;
        unseen = split.text.trim();
        if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
        turns.add(AiTurn(false, reply));
        user = AiTexts.nothingTried.fill();
        userImages = [];
        answer.text = '';
        continue;
      }
      // (text was taken out to go under a new heading, and stands nowhere: the person must not lose it)
      if (calls.isEmpty && !reminded && !cancel.cutOff && round + 1 < rounds) {
        final made = [for (final s in answer.steps) if (s.state == AgentStepState.done && s.tool != null && !s.tool!.onlyReads) (s.tool!.name, s.args)];
        final gone = made.isEmpty ? '' : deletedForHeading(made.sublist(0, made.length - 1), made.last.$1, made.last.$2);
        if (gone.isNotEmpty) {
          reminded = true;
          if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
          if (reply.trim().isNotEmpty) turns.add(AiTurn(false, reply));
          user = gone.trim();
          userImages = [];
          answer.text = '';
          continue;
        }
      }
      // (the note is written out in the answer as it should be, and is not so)
      if (calls.isEmpty && !reminded && !cancel.cutOff && round + 1 < rounds && !readOnly && (directly || !_nothingTried(answer)) && RegExp(r'^#{1,6} \S', multiLine: true).allMatches(split.text).length > 1) {
        var other = const <String>[];
        try {
          other = onlyInAnswer(split.text, '${(await agent.api.note())['text']}');
        } catch (_) {}
        if (other.isNotEmpty) {
          reminded = true;
          if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
          turns.add(AiTurn(false, reply));
          user = AiTexts.saidNotDone.fill({'lines': other.map((l) => '"$l"').join(', ')});
          userImages = [];
          answer.text = '';
          continue;
        }
      }
      // (three tasks were asked for, and the answer comes after the first; or the star is off the wrong note and not on the right one)
      if (calls.isEmpty && directly && !_tutoring && !reminded && !cancel.cutOff && round + 1 < rounds) {
        final asked = countAsked(request);
        List<AgentStep> made(String tool) => [for (final s in answer.steps) if (s.tool?.name == tool && s.state == AgentStepState.done) s];
        final stars = [for (final s in answer.steps) if (s.tool?.name == 'notes.favorite') s];
        final done = asked == null ? const <AgentStep>[] : made(asked.tool);
        final refused = asked != null && answer.steps.any((s) => s.tool?.name == asked.tool && s.state != AgentStepState.done);
        final open = asked != null && !refused && done.isNotEmpty && done.length < asked.count
            ? 'the user asked for ${asked.count}, and only ${done.length} ${done.length == 1 ? 'was' : 'were'} made (${done.map((s) => '"${s.args['title'] ?? s.args['text']}"').join(', ')}): the other ${asked.count - done.length} with ${asked.tool}; a day is not needed'
            : stars.isNotEmpty && meansOther(request) && stars.every((s) => s.args['on'] == false)
                ? 'the star on the note the user means now (notes.favorite with "on": true)${made('notes.favorite').isEmpty ? ', and the star off the one that got it before (notes.list shows which has one)' : ''}'
                : '';
        if (open.isNotEmpty) {
          reminded = true;
          if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
          if (reply.trim().isNotEmpty) turns.add(AiTurn(false, reply));
          user = AiTexts.stillOpen.fill({'what': open});
          userImages = [];
          answer.text = '';
          continue;
        }
      }
      // (more than one thing was asked for, and one of them was forgotten)
      if (calls.isEmpty && directly && !_tutoring && !reminded && !cancel.cutOff && round + 1 < rounds && !split.text.trim().endsWith('?')) {
        final names = {for (final t in all) t.name};
        final open = [for (final s in stillAsked(request, {for (final s in answer.steps) if (s.tool != null) s.tool!.name})) if (names.any(s.contains)) s];
        if (open.isNotEmpty) {
          reminded = true;
          if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
          if (reply.trim().isNotEmpty) turns.add(AiTurn(false, reply));
          user = AiTexts.stillOpen.fill({'what': open.join(', ')});
          userImages = [];
          answer.text = '';
          continue;
        }
      }
      // (it searched, and answers without a page: the search was for nothing, and nobody can check the answer)
      if (calls.isEmpty && !_tutoring && !reminded && !cancel.cutOff && round + 1 < rounds && _webUnused(split.text)) {
        reminded = true;
        unseen = split.text.trim();
        if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
        if (reply.trim().isNotEmpty) turns.add(AiTurn(false, reply));
        user = AiTexts.webUnread.fill();
        userImages = [];
        answer.text = '';
        continue;
      }
      // (it was to be done for all notes of a kind, and was done for those that were at hand, without a look for others)
      if (calls.isEmpty && !_tutoring && !reminded && !cancel.cutOff && round + 1 < rounds && meansAllNotes(request) && !split.text.trim().endsWith('?')) {
        final did = [for (final s in answer.steps) if (s.state == AgentStepState.done && const {'notes.move', 'notes.tag', 'notes.favorite', 'notes.trash', 'note.addTags', 'note.moveToFolder'}.contains(s.tool?.name)) s];
        if (did.isNotEmpty && !answer.steps.any((s) => s.tool?.name == 'notes.list') && usable().any((t) => t.name == 'notes.list')) {
          reminded = true;
          unseen = split.text.trim();
          if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
          if (reply.trim().isNotEmpty) turns.add(AiTurn(false, reply));
          user = AiTexts.allMeant.fill({'done': did.map((s) => s.action.summary).join('; ')});
          userImages = [];
          answer.text = '';
          continue;
        }
      }
      // (two things were to be done for all of them, and one was left out for some)
      if (calls.isEmpty && !_tutoring && !done.contains('each in both ways') && !cancel.cutOff && round + 1 < rounds && meansAllNotes(request)) {
        Set<String> ids(String tool, {bool tried = false}) => {for (final s in answer.steps) if (s.tool?.name == tool && (tried || s.state == AgentStepState.done) && s.args['id'] != null) '${s.args['id']}'};
        const pair = ['notes.move', 'notes.tag'];
        final open = [
          for (final (one, two) in [(pair[0], pair[1]), (pair[1], pair[0])])
            if (ids(two).isNotEmpty) for (final id in ids(one).difference(ids(two, tried: true))) '"${_noteTitles[id] ?? id}" ($two, id $id)',
        ];
        if (open.isNotEmpty) {
          done.add('each in both ways');
          reminded = true;
          unseen = split.text.trim();
          if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
          if (reply.trim().isNotEmpty) turns.add(AiTurn(false, reply));
          user = AiTexts.stillOpen.fill({'what': open.join(', ')});
          userImages = [];
          answer.text = '';
          continue;
        }
      }
      // (it is asked about other notes, or about what is planned, and answers that it cannot see that, without having looked)
      // (or asks the person what another note says, which was named)
      if (calls.isEmpty && !_tutoring && !reminded && !cancel.cutOff && round + 1 < rounds && (!directly && saysNotThere(split.text) || directly && (asksOtherNotes(request) || toLookUp(request, const {})?.tools.first == 'study.list') && _nothingTried(answer) && (split.text.trim().endsWith('?') || split.text.contains('?') && saysNotThere(split.text)))) {
        final used = {for (final s in answer.steps) if (s.tool != null) s.tool!.name};
        // (a question to all notes: the passages given with it are only the closest, in the words it was asked in)
        final about = toLookUp(request, used) ?? (allNotes && request.contains('?') && !used.any((t) => t.startsWith('notes.') || t.startsWith('pdf.')) ? (what: 'the notes of the user', tools: const ['notes.search', 'notes.list', 'notes.read']) : null);
        final there = about == null ? const <String>[] : about.tools.where({for (final t in usable()) t.name}.contains).toList();
        if (about != null && there.isNotEmpty) {
          reminded = true;
          unseen = split.text.trim();
          if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
          if (reply.trim().isNotEmpty) turns.add(AiTurn(false, reply));
          user = AiTexts.lookUp.fill({'what': about.what, 'tools': there.join(', ')});
          userImages = [];
          answer.text = '';
          continue;
        }
      }
      // (both of two are meant, and it stops after the first)
      if (calls.isEmpty && !reminded && !cancel.cutOff && round + 1 < rounds && !readOnly && wantsBoth(request) && !split.text.trim().endsWith('?')) {
        final did = [for (final s in answer.steps) if (s.state == AgentStepState.done && (s.tool?.changesNote ?? false)) s];
        if (did.length == 1 && const {'note.replaceText', 'note.deleteText', 'note.format'}.contains(did.single.tool!.name) && !'${did.single.args['find'] ?? did.single.args['text'] ?? ''}'.trim().contains('\n')) {
          reminded = true;
          if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
          turns.add(AiTurn(false, reply));
          user = AiTexts.oneOfTwo.fill({'done': did.single.action.summary});
          userImages = [];
          answer.text = '';
          continue;
        }
      }
      // (it added a text, took it out again, and says that it is there)
      if (calls.isEmpty && !reminded && !cancel.cutOff && round + 1 < rounds && (saysItChanged(split.text) || directly && !split.text.trim().endsWith('?') && !wantsBack(request) && !rejectsChange(request) && !meansOther(request)) && onlyAddedAndDeleted([for (final s in answer.steps) if (s.state == AgentStepState.done && s.tool != null && !s.tool!.onlyReads) (s.tool!.name, s.args)])) {
        reminded = true;
        unseen = split.text.trim();
        if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
        turns.add(AiTurn(false, reply));
        user = AiTexts.takenOutAgain.fill();
        userImages = [];
        answer.text = '';
        continue;
      }
      // (something else was meant: it took its change back, and leaves it at that)
      if (calls.isEmpty && !reminded && !cancel.cutOff && round + 1 < rounds && !split.text.trim().endsWith('?') && meansOther(request) && _onlyTookBack(answer)) {
        reminded = true;
        unseen = split.text.trim();
        if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
        turns.add(AiTurn(false, reply));
        user = AiTexts.meantOtherNow.fill({'request': request.length > 300 ? request.substring(0, 300) : request});
        userImages = [];
        answer.text = '';
        continue;
      }
      // (it looked things up and then says nothing of them: an empty answer, "Done.", or the arguments of a call as text)
      if (calls.isEmpty && !reminded && !cancel.cutOff && round + 1 < rounds && unseen.isEmpty && _saysNothing(split.text) && answer.steps.any((s) => s.tool != null) && !answer.steps.any((s) => s.tool != null && !s.tool!.onlyReads && s.state == AgentStepState.done)) {
        reminded = true;
        if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
        if (reply.trim().isNotEmpty) turns.add(AiTurn(false, reply));
        user = AiTexts.nothingSaid.fill();
        userImages = [];
        answer.text = '';
        continue;
      }
      // (a task needs no day: it is added, not asked about)
      if (calls.isEmpty && directly && !reminded && !cancel.cutOff && round + 1 < rounds && asksForDue(request, split.text) && usable().any((t) => t.name == 'tasks.add') && !answer.steps.any((s) => s.tool?.name == 'tasks.add')) {
        reminded = true;
        unseen = split.text.trim();
        if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
        turns.add(AiTurn(false, reply));
        user = AiTexts.noDueNeeded.fill();
        userImages = [];
        answer.text = '';
        continue;
      }
      // (nothing at all came back, which happens now and then: asked once more, the same way)
      if (calls.isEmpty && silent < 2 && split.text.trim().isEmpty && unseen.isEmpty && round + 1 < rounds && (!answer.steps.any((s) => !s.isNote) || _noChangeWorked(answer))) {
        silent++;
        answer.text = '';
        continue;
      }
      if (calls.isEmpty) {
        // (the list of what was done is the app's, in what the model is given of earlier answers: some write one of their own)
        answer.text = ShortIds.hide(split.text.replaceFirst(RegExp(r'\s*\(Actions taken:[^\n]*\)\s*$'), '')).trim();
        if (answer.text.isEmpty) showUnseen();
        answer.next = split.next;
        answer.cutOff = cancel.cutOff && !cancel.cancelled && !split.cut;
        if (answer.cutOff) {
          answer.prompt = _continuePrompt(systemFor(false), user, turns, userImages);
        }
        if (answer.text.isEmpty) {
          final worked = answer.steps.any((s) => !s.isNote);
          // (every change failed: that is not "Done")
          final none = _noChangeWorked(answer);
          answer.text = none ? tr('(Nothing was changed.)') : (worked ? tr('Done.') : tr('The model gave no answer.'));
          answer.failed = none || !worked;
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
        if (calls.skip(at).any((c) => const {'notes.trash', 'notes.addText', 'notes.replaceText'}.contains(c.name))) {
          try {
            _noteTitles = {for (final n in await agent.api.listNotes(limit: 2000)) '${n['id']}': '${n['title']}'};
          } catch (_) {
            _noteTitles = const {}; // (no notes to look through here)
          }
        }
        final turn = _Turn(tools, answer, done, readOnly: readOnly, directly: directly, openNote: !allNotes || openToo, beside: openToo, open: open, groupOf: groupOf, request: request);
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
      // (going round in circles: three times in a row nothing but the same again, or a search that is not wanted. It gets no tools any more, and
      // answers with what it has)
      circles = results.isNotEmpty && results.every((r) => r.endsWith(AiTexts.repeatedTool.fill()) || r.endsWith(AiTexts.webSaidNo.fill())) ? circles + 1 : 0;
      if (circles == 3) break;
    }
    // the rounds are used up: once more without tools, to say what was done and what is left
    answer.unfinished = circles < 3;
    answer.text = '';
    status = tr('Writing...');
    _notify();
    var said = '';
    try {
      cancel.cutOff = false;
      final flat = _continuePrompt(systemFor(!_textCalls && ai.canCallTools), user, turns, userImages);
      final reply = await ai.generate(
        AiPrompt(system: flat.system, user: '${flat.user}\n\n${(circles < 3 ? AiTexts.outOfRounds : AiTexts.inCircles).fill()}', history: flat.history, exact: true, images: flat.images),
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
      // (a model that has called tools all along may call one even now, which leaves no words, or say that it made a change it did not make:
      // asked again without a trace of the calls, only with what came of them)
      bool claims() => (_nothingTried(answer) || _noChangeWorked(answer)) && saysItChanged(said);
      for (var again = 0; again < 3 && (said.isEmpty || claims()) && !cancel.cancelled; again++) {
        final asked = first < turns.length ? turns[first].text : user;
        final cameOf = <String>{for (final t in turns.skip(first)) if (t.resultOf != null && !t.text.endsWith(AiTexts.repeatedTool.fill())) t.text}.join('\n');
        final once = await ai.generate(
          AiPrompt(system: systemFor(!_textCalls && ai.canCallTools), user: [asked, if (cameOf.isNotEmpty) 'What was done and found so far:\n${fitText(cameOf, math.max(2000, ai.contextChars ~/ 4))}', (circles < 3 ? AiTexts.outOfRounds : AiTexts.inCircles).fill(), if (claims()) AiTexts.onlySaid.fill()].join('\n\n'), history: turns.sublist(0, math.min(first, turns.length)), exact: true),
          maxTokens: math.max(1200, ai.answerTokens),
          cancel: cancel,
          whole: false,
        );
        final other = visibleAnswer(once).trim();
        if (other.isNotEmpty) said = other;
      }
    } catch (e) {
      debugPrint('what was done could not be said: $e');
    }
    if (said.isNotEmpty) {
      answer.text = said;
    } else if (cancel.cancelled) {
      stopped();
    } else if (circles == 3) {
      answer.text = tr('The model gave no answer.');
      answer.failed = true;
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
      tools.any((t) => !t.onlyReads && RegExp('(?:${RegExp.escape(t.name)}|${RegExp.escape(t.wire)})(?:`?\\s*[({]|"\\s*,\\s*"(?:arguments|parameters)")').hasMatch(text));

  /// Whether nothing that changes or makes something was tried in this turn: the note was only read, if anything.
  /// Whether all that [answer] did was to take a request back.
  static bool _onlyTookBack(ChatMessage answer) {
    final did = [for (final s in answer.steps) if (s.state == AgentStepState.done && s.tool != null && !s.tool!.onlyReads) s.tool!.name];
    return did.isNotEmpty && did.every((n) => n == 'note.undo');
  }

  /// Whether [text] is no answer: nothing, "Done.", or a piece of JSON.
  static bool _saysNothing(String text) => RegExp(r'^\W*(?:(?:done|ok|okay|fertig|erledigt|fait|hecho|listo|fatto)\W*)?$|^\s*\{[^{}]*\}\s*$', caseSensitive: false).hasMatch(text);

  static bool _nothingTried(ChatMessage answer) => !answer.steps.any((s) => s.tool != null && (!s.tool!.onlyReads || s.tool!.name == 'study.propose'));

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
    // (a section that is to go goes with its lines, whatever the call says of it)
    if (tool.name == 'note.deleteText' && call.args['section'] == false && deletesSection(turn.request) && RegExp(r'^\s*#{1,6} [^\n]+$').hasMatch('${call.args['text']}'.trimRight())) {
      call = AgentCall(call.name, {...call.args, 'section': true}, id: call.id);
    }
    // (a new point for a list goes at its end, also when the heading above it is named: the tool finds the end. Dates may run the other way)
    if (tool.name == 'note.insertText' && call.args['at'] == null && '${call.args['after'] ?? ''}'.trim().isNotEmpty && (RegExp(r'^\s*[-*+] [^\d]*$').hasMatch('${call.args['text']}') || isTotal('${call.args['text']}')) && !wantsFirst(turn.request)) {
      call = AgentCall(call.name, {...call.args, 'at': 'end'}, id: call.id);
    }
    // (a change that was meant for another place is taken back first: the same line is not to stand at both)
    if (tool.name == 'note.replaceText' && call.args['twice'] == true && meansOther(turn.request)) call = AgentCall(call.name, {...call.args}..remove('twice'), id: call.id);
    // (what is written somewhere says where it is from by itself: the numbers of the web are those of this answer only)
    if (_webTurn case final web? when !tool.onlyReads) call = web.written(call, links: tool.changesNote);
    // (something else was meant than what the last answer changed: that is taken back first. Said once, in case nothing is to be taken back)
    if (turn.openNote && _lastChangedNote && !_lastTookBack && tool.changesNote && tool.name != 'note.undo' && (meansOther(turn.request) || keepsOld(turn.request)) && tools.any((t) => t.name == 'note.undo') && turn.answer.steps.every((s) => s.state != AgentStepState.done || !(s.tool?.changesNote ?? false)) && done.add('undo first')) {
      if (keepsOld(turn.request)) return not(null, '${call.name}: not done yet. ${AiTexts.keepOld.fill()}');
      return not(null, '${call.name}: not done yet. What your last answer changed is still in the note, and the user meant something else. Call note.undo first. Then do what they had asked for at the place they mean.');
    }
    // (lines that are to become a table are not taken out first: where they stood would be lost, and what they said. Said three times at most)
    if (tool.name == 'note.deleteText' && turnsInto(turn.request) && !turn.answer.steps.any((s) => s.state == AgentStepState.done && const {'note.insertText', 'note.replaceText'}.contains(s.tool?.name)) && (done.add('turn 1') || done.add('turn 2') || done.add('turn 3'))) {
      return not(null, '${call.name}: nothing was deleted. Do it in one step, so that it stands where these lines stand now: call note.replaceText with all of the lines as "find" and what they are to become as "replacement". Everything the lines say has to be in it.');
    }
    final made = [for (final s in turn.answer.steps) if (s.state == AgentStepState.done && s.tool != null && !s.tool!.onlyReads) (s.tool!.name, s.args)];
    if (addsMoved(made, tool.name, call.args)) return not(null, '${call.name}: nothing was added. You moved this text in this same request: it stands at its new place already, and would be there twice.');
    if (tool.name == 'note.insertText' && call.args['twice'] != true && '${call.args['text'] ?? ''}'.trim().isNotEmpty) {
      String bare(Object? t) => '${t ?? ''}'.trim().replaceFirst(RegExp(r'^(?:[-*+] (?:\[[ xX]\] )?|\d+[.)] )'), '');
      final text = bare(call.args['text']);
      // (the same line once more, with or without the mark of a list. What was taken back or out is not there)
      final last = made.lastWhere((m) => bare(m.$2['text']) == text || m.$1 == 'note.undo', orElse: () => ('', const {}));
      if (last.$1 == 'note.insertText' && done.add('added $text')) {
        return not(null, '${call.name}: nothing was added. You added this line in this same request already: it is in the note, and would be there twice. If it only looks wrong, change it with note.replaceText.');
      }
      // (it was to be deleted: that was meant all along)
      if (last.$1 == 'note.deleteText' && meansOther(turn.request) && _lastCalls.any((c) => c.$1 == 'note.deleteText') && done.add('back $text')) {
        return not(null, '${call.name}: nothing was added. You deleted this in this same request because the user meant it and not what was deleted before ("${turn.request.length > 200 ? turn.request.substring(0, 200) : turn.request}"). That is right as it is: leave it out, and say what you did.');
      }
    }
    if (tool.name == 'note.replaceText') {
      if (wrongShift(turn.request, '${call.args['find'] ?? ''}', '${call.args['replacement'] ?? ''}') case final shift? when done.add('shift')) {
        return not(null, '${call.name}: not done yet. It is moved from the day in this line, not from today: the line says ${shift.was} (day.month.), so the new day is ${shift.now} Call this again with that day, written as in the line.');
      }
    }
    // ("No, directly below ...": the first word is said to the assistant)
    if (tool.name == 'note.insertText' && RegExp(r'^\W*(?:no|nope|nein|non|yes|ja|oui|s\u00ed|si)\W*$', caseSensitive: false).hasMatch('${call.args['text'] ?? ''}') && done.add('no')) {
      return not(null, '${call.name}: nothing was added. "${'${call.args['text']}'.trim()}" is what the user says to you, and no text for the note. Look again what they want: "${turn.request.length > 200 ? turn.request.substring(0, 200) : turn.request}"');
    }
    // (nobody asked for a section to go: a model that is to add a step may delete the steps to write them anew, and lose them)
    if (tool.name == 'note.deleteText' && call.args['section'] == true && !letsGo(turn.request) && (done.add('keep section') || done.add('keep section 2'))) {
      return not(null, '${call.name}: nothing was deleted. The user did not ask for a section to be deleted, and its lines would be lost. Change only what they want: note.insertText adds a line at its place, note.replaceText changes one.');
    }
    // (what the user says to the assistant is written into the note as it stands: "L'examen a lieu en salle 5, finalement.")
    if ((tool.name == 'note.insertText' || tool.name == 'note.replaceText') && (tellsFact(turn.request) || turn.request.trim().split(RegExp(r'\s+')).length > 7)) {
      String words(Object? t) => RegExp(r'[\p{L}\d]+', unicode: true).allMatches('${t ?? ''}'.toLowerCase()).map((m) => m[0]!).join(' ');
      if (words(turn.request) == words(call.args[tool.name == 'note.insertText' ? 'text' : 'replacement']) && done.add('own words')) {
        return not(null, '${call.name}: not done. That is word for word what the user said to you. Work out what it means for the note, and change that: put the new value into the line that has the old one, or write what is missing the way the lines beside it are written. If their very words are to stand in the note, call this again.');
      }
    }
    if (tool.name == 'note.insertText' || tool.name == 'note.replaceText') {
      final said = [for (final m in messages) if (!m.fromUser && m != turn.answer) m.text].lastOrNull;
      final bare = said == null ? null : withoutYes(said, call.args[tool.name == 'note.insertText' ? 'text' : 'replacement']);
      if (bare != null && done.add('yes')) return not(null, '${call.name}: not done. The "yes" at the beginning was your answer to the user, and is no text for the note. Call this again with: "$bare".');
    }
    // (more people, and a line without any amount would go for it: "Compleanno di Sara: sabato")
    if (tool.name == 'note.replaceText' && rescales(turn.request) && !RegExp(r'\d').hasMatch('${call.args['find'] ?? ''}') && (done.add('amounts') || done.add('amounts 2'))) {
      return not(null, '${call.name}: not done. "${call.args['find']}" has no amount in it and stays as it is. The number of people is another one now: change the line that says for how many it is, and work out every amount that depends on it, line by line.');
    }
    // (a point that was filled in is there: once more below it would be twice)
    if (tool.name == 'note.insertText') {
      final text = '${call.args['text'] ?? ''}'.trim(), since = made.skip(made.lastIndexWhere((m) => m.$1 == 'note.undo') + 1);
      final label = since.where((m) => m.$1 == 'note.replaceText').map((m) => '${m.$2['find'] ?? ''}'.trim()).where((f) => f.length > 3 && f.endsWith(':') && text.startsWith(f)).firstOrNull;
      if (label != null && done.add('filled in')) return not(null, '${call.name}: not done. You have filled in "$label" in this request already, and it would be there twice. Is it right as it is? Then you are done. Otherwise change that line with note.replaceText.');
    }
    if (tool.name == 'note.insertText' && isTheQuestion(turn.request, call.args['text']) && (done.add('question') || done.add('question 2'))) {
      return not(null, '${call.name}: not done. That is the question of the user, not its answer. Write the answer itself at that place, as short as the user wants it.');
    }
    // (what was just written is not what is there too much: the line that is left over is the other one)
    if (tool.name == 'note.deleteText' && call.args['section'] != true) {
      String bare(Object? t) => '${t ?? ''}'.trim().replaceFirst(RegExp(r'^(?:[-*+] (?:\[[ xX]\] )?|\d+[.)] )'), '').toLowerCase();
      final undone = made.lastIndexWhere((m) => m.$1 == 'note.undo');
      if (bare(call.args['text']).isNotEmpty && made.skip(undone + 1).any((m) => m.$1 == 'note.replaceText' && bare(m.$2['replacement']) == bare(call.args['text'])) && done.add('own line')) {
        return not(null, '${call.name}: nothing was deleted. "${'${call.args['text']}'.trim()}" is the line you have just written, and what you put into it would be lost. If another line is left over now, delete that one.');
      }
    }
    // (something is to be put in, and would take the place of a line of theirs: "Put Dracula first")
    if (tool.name == 'note.replaceText' && onlyPutsIn(turn.request) && '${call.args['replacement'] ?? ''}'.trim().isNotEmpty && !'${call.args['find'] ?? ''}'.trim().contains('\n')) {
      if (!resemblesOne('${call.args['find'] ?? ''}', ['${call.args['replacement'] ?? ''}']) && (done.add('takes place') || done.add('takes place 2'))) {
        return not(null, '${call.name}: nothing was changed. "${'${call.args['find']}'.trim()}" would be gone from the note, and the user only wants something put in. Call note.insertText with the new line, and that one as "before" or "after". Lists are numbered anew by themselves.');
      }
    }
    // (what was missing is in: "blood pressure" among the normal values, and then a made-up one for the patient as well)
    if ((tool.name == 'note.insertText' || tool.name == 'note.replaceText') && saysMissing(turn.request)) {
      final since = made.skip(made.lastIndexWhere((m) => m.$1 == 'note.undo') + 1);
      final added = [for (final m in since) if (m.$1 == 'note.insertText') '${m.$2['text'] ?? ''}'];
      final to = '${call.args[tool.name == 'note.insertText' ? 'text' : 'replacement'] ?? ''}', from = '${call.args['find'] ?? ''}';
      if (!added.any((t) => from.contains(t.trim())) && addedOnceMore(added, from, to) != null && (done.add('missing is in') || done.add('missing is in 2'))) {
        return not(null, '${call.name}: not done. "${addedOnceMore(added, from, to)}" was missing and is in the note now, where you put it. A second place was not asked for, and a value of the user that is not in the note may not be made up. Say what you added and, if it can be wanted elsewhere too, ask.');
      }
    }
    // (to look something up is to look it up, and not to write what one knows)
    if ((tool.name == 'note.insertText' || tool.name == 'note.replaceText') && asksWeb(turn.request) && tools.any((t) => t.name == 'web.search') && !made.any((m) => m.$1 == 'web.search') && (messages.isEmpty || !messages.last.steps.any((s) => s.tool?.name == 'web.search')) && done.add('web first')) {
      return not(null, '${call.name}: not done yet. The user wants this looked up on the web. Call web.search first, and write what you find there.');
    }
    // (its own report of what it did, put into the note)
    if (tool.name == 'note.insertText' || tool.name == 'note.replaceText') {
      final text = '${call.args[tool.name == 'note.insertText' ? 'text' : 'replacement'] ?? ''}'.trim();
      if (text.isNotEmpty && !text.contains('\n') && saysItChanged(text) && messages.any((m) => !m.fromUser && m.text.contains(text)) && (done.add('own report') || done.add('own report 2'))) {
        return not(null, '${call.name}: not done. "$text" is what you told the user about your change, and no text for the note.${_lastAdded.isEmpty ? '' : ' What you put into the note was: "${_lastAdded.last.trim()}". To put that elsewhere, call note.moveText with it.'}');
      }
      final denied = tellsFact(turn.request) ? deniedIn(turn.request, '${call.args['find'] ?? ''}', text) : null;
      if (denied != null && done.add('denied')) {
        return not(null, '${call.name}: not done. "$denied" tells you what does not hold any more. The note only says what holds now: leave it out, together with what it was before, and call this again.');
      }
      if (tool.name == 'note.replaceText' && text.contains('\n')) {
        String flat(Object? t) => '${t ?? ''}'.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
        final since = made.skip(made.lastIndexWhere((m) => m.$1 == 'note.undo') + 1);
        if (since.any((m) => m.$1 == 'note.insertText' && flat(m.$2['text']) == flat(text)) && done.add('in already')) {
          return not(null, '${call.name}: not done. You put this very text into the note already, and it would be there twice. If the old lines are to go, take them out with note.deleteText.');
        }
      }
    }
    // (nor for a line of theirs, when something was only to be put in and is; what was put in itself, or stands elsewhere now, may go)
    if (tool.name == 'note.deleteText' && call.args['section'] != true && (onlyPutsIn(turn.request) || saysMissing(turn.request))) {
      final put = [for (final m in made) if (m.$1 == 'note.insertText') '${m.$2['text'] ?? ''}'];
      if (put.isNotEmpty && !resemblesOne('${call.args['text'] ?? ''}', put) && (done.add('keep line') || done.add('keep line 2'))) {
        return not(null, '${call.name}: nothing was deleted. The user wants something put into the note and did not ask for this line to go. What you added is in the note: say so, and leave the rest as it is.');
      }
    }
    if (const {'note.insertText', 'note.deleteText', 'note.replaceText'}.contains(tool.name) && made.isEmpty && tools.any((t) => t.name == 'note.moveText')) {
      if (_toMove(turn.request) case final text? when done.add('to move') || done.add('to move 2')) {
        return not(null, '${call.name}: not done. What you added before is in the note and is only to stand elsewhere. Call note.moveText with "text": "$text", and the line the user names as "after" or "before".');
      }
    }
    // ("Bring it back": the note that was put away last, and no other)
    if (tool.name == 'notes.restore' && messages.length > 1) {
      final away = [for (final m in messages.reversed.where((m) => !m.fromUser && m != turn.answer).take(1)) for (final s in m.steps) if (s.state == AgentStepState.done && s.tool?.name == 'notes.trash') '${s.args['id']}'];
      if (away.isNotEmpty && !away.contains(call.args['id']) && done.add('restore')) {
        return not(null, '${call.name}: not done. In your last answer you put ${away.length == 1 ? 'the note with the id "${away.single}"' : 'the notes with the ids ${away.map((a) => '"$a"').join(', ')}'} in the trash, and that is what the user wants back. Call this again with ${away.length == 1 ? 'that id' : 'each of them'}.');
      }
    }
    // (what the request wants of the app is done there, not with the tool that looks most like it)
    if (tool.name == 'tasks.add' && wantsReminder(turn.request) && tools.any((t) => t.name == 'reminders.add') && !made.any((m) => m.$1 == 'reminders.add') && done.add('reminder')) {
      return not(null, '${call.name}: not done. The user wants to be reminded, and a task has no time and does not ring. Call reminders.add with "text" and "at" (day and time).');
    }
    if (tool.name == 'note.view' && asksToCheckWork(turn.request) && tools.any((t) => t.name == 'work.check') && !turn.answer.steps.any((s) => s.tool?.name == 'work.check') && done.add('check work')) {
      return not(null, '${call.name}: not done. To check the work of the user call work.check${call.args['page'] == null ? '' : ' with "page": ${call.args['page']}'}: it goes through it line by line.');
    }
    if ((tool.name == 'note.insertText' || tool.name == 'note.replaceText') && turn.openNote) {
      final text = '${call.args[tool.name == 'note.insertText' ? 'text' : 'replacement'] ?? ''}'.trim();
      if (tool.name == 'note.insertText' && RegExp(r'^[-*] \[ \] [^\n]+$').hasMatch(text)) {
        if (made.any((m) => m.$1 == 'tasks.add' && plainWords(text).contains(plainWords('${m.$2['title'] ?? ''}')))) {
          return not(null, '${call.name}: not done. This is among the tasks of the user already, you added it with tasks.add: it is not to stand in the note as well.');
        }
        // (a note that keeps no tasks itself)
        if (RegExp(r'\b(?:add|create|make|new|neue|erstell\w*|ajoute|nouvelle|anade|nueva|aggiungi|nuova) (?:\w+ )?(?:task|to ?do|aufgabe|tache|tarea|attivita)\b').hasMatch(plainWords(turn.request)) && !namesNote(turn.request) && !RegExp(r'[-*] \[[ xX]\]').hasMatch(turn.answer.given) && tools.any((t) => t.name == 'tasks.add') && done.add('task in app')) {
          return not(null, '${call.name}: not done. The user keeps their tasks in the app, and this note has none: call tasks.add. Only when it is to stand in the note itself, call this again.');
        }
      }
      if (replans(turn.request) && tools.any((t) => t.name == 'study.replan') && !turn.answer.steps.any((s) => '${s.tool?.name}'.startsWith('study.')) && done.add('replan')) {
        return not(null, '${call.name}: not done. The study plan of the user is in the app, not in this note. Call study.list, then study.replan with the id of the plan.');
      }
      if (plansSessions(turn.request) && !wantsItInNote(turn.request) && turn.answer.steps.any((s) => s.tool?.name == 'study.propose' && s.state == AgentStepState.done) && done.add('plan as text')) {
        return not(null, '${call.name}: not done. The sessions you proposed are shown to the user for approval already. They are not to stand in the note as well: say briefly what you proposed.');
      }
      if (plansSessions(turn.request) && tools.any((t) => t.name == 'study.propose') && !turn.answer.steps.any((s) => '${s.tool?.name}'.startsWith('study.')) && done.add('plan sessions')) {
        return not(null, '${call.name}: not done. Learning sessions are planned in the app, which shows them to the user for approval: call study.propose. Only when the user wants the plan as text in the note, call this again.');
      }
    }
    // (another note was named: these change the open one)
    if (const {'note.moveToFolder', 'note.addTags'}.contains(tool.name) && asksOtherNotes(turn.request) && done.add('open note ${tool.name}')) {
      return not(null, '${call.name}: not done. This changes the OPEN note, and the user named another one: call ${tool.name == 'note.addTags' ? 'notes.tag' : 'notes.move'} with the id of that note. Only when the open note is the one that was meant, call this again.');
    }
    if (const {'notes.trash', 'notes.addText', 'notes.replaceText'}.contains(tool.name) && !_justAsked) {
      // (two notes fit what was said, and the model takes one of them, or one after the other: not before the user answered)
      final fit = notesThatFit(turn.request, '${call.args['id']}', _noteTitles);
      if (fit.length > 1) {
        done.add('which note');
        return not(null, '${call.name}: not done. More than one note fits what the user said: ${fit.take(6).map((t) => '"$t"').join(', ')}. Do not choose for them: name these notes and ask which one is meant, in the language of the user.${fit.toSet().length < fit.length ? ' Some have the same title: tell them apart by their folder and day, as notes.list gives them.' : ''}');
      }
    }
    if (const {'note.insertText', 'note.replaceText', 'note.deleteText', 'note.arrange'}.contains(tool.name) && turn.openNote && writesIntoOther(turn.request) && tools.any((t) => t.name == 'notes.addText')) {
      // (unless it is the open one that is named by its title)
      final open = plainWords(whereAmI?.call().title ?? '');
      if ((open.isEmpty || !plainWords(turn.request).contains(open)) && done.add('writes into other')) {
        return not(null, '${call.name}: not done. This changes the OPEN note, and the user named another one. Find its id (notes.search or notes.list) and call ${tool.name == 'note.insertText' ? 'notes.addText' : 'notes.replaceText'} with it. Only when the open note is the one that was meant, call this again.');
      }
    }
    if (const {'tasks.add', 'reminders.add'}.contains(tool.name)) {
      final title = '${call.args['title'] ?? call.args['text'] ?? ''}'.trim();
      // ("Add a task to learn that": read tomorrow, nobody knows what "that" was)
      if (_followsChat && RegExp(r'^(?:\p{L}+ ){1,3}(?:that|this|it|those|them|das|dies|ça|cela|eso|esto|quello|questo)\W*$', caseSensitive: false, unicode: true).hasMatch(title) && done.add('names it $title')) {
        return not(null, '${call.name}: not done. "$title" says nothing when it is read later, without this conversation. Call this again and name what is meant.');
      }
      if (tool.name == 'tasks.add' && call.args['due'] != null && dayOfAnother(turn.request, title) && done.add('day of another $title')) {
        return not(null, '${call.name}: not done. The user gave a day for another task, and none for "$title". Call this again without "due". Only when the day was clearly meant for this one too, call it as it was.');
      }
    }
    if (const {'tasks.add', 'tasks.update', 'reminders.add', 'reminders.update', 'calendar.addEvent'}.contains(tool.name)) {
      final wrong = wrongWeekday(turn.request, call.args['at'] ?? call.args['due'] ?? call.args['start'], DateTime.now());
      if (wrong.isNotEmpty && done.add('weekday ${call.args['title'] ?? call.args['text']}')) return not(null, '${call.name}: not done. $wrong');
    }
    // (moved, not cancelled: a model that takes the old one away first and stops there has lost it)
    if (tool.name == 'reminders.remove' && !endsReminder(turn.request) && !made.any((m) => m.$1 == 'reminders.add') && !turn.answer.steps.any((s) => s.tool?.name == 'reminders.add' && s.state == AgentStepState.done)) {
      return not(null, '${call.name}: not done. The user did not ask to be rid of this reminder. To move or change it, call reminders.update with its id and the new time (and the day it has, unless another was named).');
    }
    if (const {'reminders.add', 'reminders.update'}.contains(tool.name) && isReminderRequest('${call.args['text'] ?? ''}') && done.add('reminder words')) {
      return not(null, '${call.name}: not done. "text" is what the user reads when it rings: only what they are to do, in their language, without "remind me" and without the time.');
    }
    if (tool.name == 'reminders.add' || tool.name == 'reminders.update') {
      final gone = {for (final s in turn.answer.steps) if (s.tool?.name == 'reminders.remove') '${s.args['id']}', if (tool.name == 'reminders.update') '${call.args['id']}'};
      final wrong = movedToOtherDay(turn.request, call.args['text'], call.args['at'], _reminders, gone, DateTime.now());
      if (wrong.isNotEmpty && done.add('other day ${call.args['id'] ?? call.args['text']}')) return not(null, '${call.name}: not done. $wrong');
    }
    // (a day nobody named: the one that was asked for may be another)
    if (tool.name == 'calendar.events') {
      final from = '${call.args['from']}', to = '${call.args['to']}', until = daysToLook(turn.request, from, to);
      if (until != to) call = AgentCall(call.name, {...call.args, 'to': until}, id: call.id);
    }
    // (it is made twice, with its arguments written another way: once is what was asked for)
    if (const {'tasks.add', 'reminders.add', 'calendar.addEvent'}.contains(tool.name)) {
      String what(Map<String, Object?> a) => [for (final k in const ['title', 'text', 'due', 'at', 'start']) plainWords('${a[k] ?? ''}')].join('|');
      if (turn.answer.steps.any((s) => s.tool?.name == tool.name && s.state == AgentStepState.done && what(s.args) == what(call.args))) {
        return not(null, '${call.name}: this was done already in this answer, and it is there. Do not do it again: go on with what is left, or tell the user what was done.');
      }
    }
    // (as many cards as were asked for are there, and the same are made once more in another language)
    if (tool.name == 'cards.add' && turn.answer.steps.any((s) => s.tool?.name == 'cards.add' && s.state == AgentStepState.done) && done.add('cards once')) {
      return not(null, '${call.name}: not done. Flashcards were made already in this answer, and the user has them. Only when they asked for more than that, call this again with the ones that are missing. Otherwise answer now.');
    }
    // (something there already is put off: a new task beside the old one is not that)
    if (tool.name == 'tasks.add' && putsOff(turn.request) && !turn.answer.steps.any((s) => s.tool?.name == 'tasks.list') && tools.any((t) => t.name == 'tasks.list') && done.add('puts off')) {
      return not(null, '${call.name}: not done. The user speaks of something that is there already. Look at tasks.list, and give the task its new day with tasks.update: the days are counted from the one it has. Only when it is not there, add it.');
    }
    // (only the looks were meant: its words stay)
    if (tool.name == 'note.replaceText' && onlyLooks(turn.request)) {
      final kept = plainWords('${call.args['replacement']}').split(' ').toSet(), lost = {for (final w in plainWords('${call.args['find']}').split(' ')) if (w.isNotEmpty && !kept.contains(w)) w};
      if (lost.isNotEmpty && (done.add('only looks') || done.add('only looks 2'))) {
        return not(null, '${call.name}: not done. The user wants it to look better, not to say something else: ${lost.take(6).map((w) => '"$w"').join(', ')} would be gone. Keep every word, and change only headings, lists and formatting.');
      }
    }
    // (a task is to be ticked off: a line in the note that says so does not do that)
    if (const {'note.insertText', 'note.replaceText', 'note.arrange'}.contains(tool.name) && aboutTaskThere(turn.request) && !namesNote(turn.request) && tools.any((t) => t.name == 'tasks.list') && done.add('task is no text')) {
      return not(null, '${call.name}: not done. The user means a task of their task list, not text in the note. Look at tasks.list and use tasks.complete or tasks.delete. When none of them is meant, change nothing, say that there is no such task, and name the ones that come nearest.');
    }
    if (tool.name == 'tasks.add') {
      // (the task that is to be ticked off is not there: adding one to tick that off is not what was meant)
      if (aboutTaskThere(turn.request) && done.add('no such task')) {
        return not(null, '${call.name}: not done. The user did not ask for a new task: "${call.args['title']}" was to be there already. Look at tasks.list. When none of them is meant, change nothing, say that there is no such task, and name the ones that come nearest.');
      }
      // (a day the user did not give: a task that is overdue tomorrow for no reason)
      if ('${call.args['due'] ?? ''}'.startsWith(DateTime.now().toIso8601String().substring(0, 10)) && !mayMeanToday(turn.request)) {
        // (asked for with that day once more: it is added without one, unless the person spoke of today earlier on)
        if (!done.add('due today ${call.args['title']}')) {
          if (!messages.any((m) => m.fromUser && mayMeanToday(m.text))) call = AgentCall(call.name, {...call.args}..remove('due'), id: call.id);
        } else {
          return not(null, '${call.name}: not done. The user did not say that "${call.args['title']}" is due today. Call this again without "due", or with the day they named for it.');
        }
      }
      // (a day that nobody named. It may be in a note that was read, so this is asked once, and then believed)
      if ('${call.args['due'] ?? ''}'.isNotEmpty && !messages.any((m) => m.fromUser && saysWhen(m.text)) && done.add('due from where')) {
        return not(null, '${call.name}: not done yet. The user named no day. Does a note you read say that it is due on ${call.args['due']}? Then call this again just so. Otherwise call it again without "due": a day that was made up is worse than none.');
      }
      if (longPast(call.args['due']) case final why when why.isNotEmpty && done.add('past ${call.args['due']}')) return not(null, '${call.name}: not done. $why');
    }
    // (one of two is to stay: neither both at once, nor one after the other)
    if (tool.name == 'note.deleteText' && speaksOfDouble(turn.request)) {
      String bare(Object? t) => '${t ?? ''}'.trim().replaceFirst(RegExp(r'^(?:[-*+] (?:\[[ xX]\] )?|\d+[.)] )'), '').toLowerCase();
      if (call.args['all'] == true && (done.add('one stays') || done.add('one stays 2'))) {
        return not(null, '${call.name}: nothing was deleted. "all" would take every one of them, and the text would be gone from the note. One is to stay: leave "all" out, and name the heading of the one that goes with "under" when they stand under different ones.');
      }
      final undone = made.lastIndexWhere((m) => m.$1 == 'note.undo');
      if (made.skip(undone + 1).any((m) => m.$1 == 'note.deleteText' && bare(m.$2['text']) == bare(call.args['text'])) && (done.add('other stays') || done.add('other stays 2'))) {
        return not(null, '${call.name}: nothing was deleted. You deleted one of the two already, and the other one is to stay. You are done with it: say what you did.');
      }
    }
    // (what was added before stands at the wrong place: it is moved, not written once more)
    if (tool.name == 'note.insertText' && call.args['twice'] == true && _lastAdded.any((t) => t.trim() == '${call.args['text'] ?? ''}'.trim()) && !made.any((m) => m.$1 == 'note.undo') && done.add('move it')) {
      return not(null, '${call.name}: nothing was added. This text is in the note already, you added it in your last answer. It is to stand there once: bring it to the place that is meant with note.moveText.');
    }
    // (a line with a day became a task without it)
    if (tool.name == 'note.replaceText' || tool.name == 'note.deleteText') {
      final from = '${call.args['find'] ?? call.args['text'] ?? ''}';
      final day = dayOfTaskLost(turn.request, from, [if (tool.name == 'note.replaceText') '${call.args['replacement'] ?? ''}' else for (final (_, a) in made) if (a['text'] is String) a['text'] as String]);
      if (day != null && (done.add('day of task') || done.add('day of task 2') || done.add('day of task 3'))) {
        return not(null, '${call.name}: not done yet. "$day" is only in this line ("${from.trim()}") and would be lost, but it says until when the task is to be done. Write it into the task too${tool.name == 'note.deleteText' ? ' with note.replaceText, then delete this line' : ', and call this again'}.');
      }
    }
    if (tool.name == 'note.undo' && putBackByHand(_lastCalls, made)) {
      return not(null, '${call.name}: nothing was taken back. You put back by hand already what your last answer had changed, and this would undo just that. Go on: do what the user meant now.');
    }
    // (a sentence that became a row of a table: what the table does not say would be lost with it. Said once)
    if (tool.name == 'note.deleteText' && turnsInto(turn.request)) {
      final lost = wordsNotInTable('${call.args['text'] ?? ''}', [for (final (_, a) in made) for (final k in const ['text', 'replacement']) if (a[k] is String) a[k] as String]);
      if (lost.isNotEmpty && done.add('not in table')) {
        return not(null, '${call.name}: nothing was deleted yet. The table does not say what this line says: ${lost.join(', ')} would be lost. Put that into the table first (a column more, for every row) with note.replaceText, then delete the line.');
      }
    }
    // (what the last answer did was not what was meant: it was taken back, and is not done once more)
    if (tool.changesNote && tool.name != 'note.undo' && (meansOther(turn.request) || !_lastTookBack && (wantsBack(turn.request) || rejectsChange(turn.request) || turn.answer.steps.any((s) => s.tool?.name == 'note.undo' && s.state == AgentStepState.done)))) {
      String what(Map<String, Object?> a) => [for (final k in const ['text', 'find', 'replacement', 'after', 'before']) '${a[k] ?? ''}'.trim()].join('\u0000');
      if (_lastCalls.any((c) => c.$1 == tool.name && what(c.$2) == what(call.args)) && (done.add('once more') || done.add('once more 2'))) {
        return not(null, '${call.name}: not done. That is exactly what your last answer did, and the user did not want that ("${turn.request.length > 200 ? turn.request.substring(0, 200) : turn.request}"). ${meansOther(turn.request) ? 'Look which text or place they name now, and change that one.' : 'The note is to be as it was before. If you took it back already, it is: say so.'}');
      }
    }
    // (what the app tells about the note is not for the note)
    if (tool.changesNote && [for (final k in const ['text', 'replacement']) '${call.args[k] ?? ''}'].any((t) => copiesContext(t) && !copiesContext(turn.request)) && (done.add('context') || done.add('context 2'))) {
      return not(null, '${call.name}: not done. "The note is called ..." and "Today is ..." is what the app tells you, and nothing the user wants in the note. Look again what they mean: something in the note, or in the conversation above.');
    }
    // (how far one is, and what is left: said before it is written)
    if (tool.name == 'note.replaceText') {
      final left = restOfRange(turn.request, '${call.args['find'] ?? ''}', '${call.args['replacement'] ?? ''}');
      if (left.isNotEmpty && done.add('rest')) return not(null, '${call.name}: not done yet. ${left.trim()}');
    }
    // (the same is wanted for something else as well: what was added before stays)
    if (const {'note.replaceText', 'note.deleteText'}.contains(tool.name) && wantsSameFor(turn.request)) {
      final find = '${call.args['find'] ?? call.args['text'] ?? ''}'.trim();
      if (find.length > 14 && !'${call.args['replacement'] ?? ''}'.contains(find) && _lastAdded.any((t) => t.contains(find)) && done.add('same for')) {
        return not(null, '${call.name}: not done yet. That is what your last answer put into the note, and it stays there. The user wants the same for something else now, besides it: leave it as it is, and add the new text at the place that is named now: "${turn.request.length > 200 ? turn.request.substring(0, 200) : turn.request}".');
      }
    }
    if (tool.name == 'note.replaceText') {
      final from = '${call.args['find'] ?? ''}', to = '${call.args['replacement'] ?? ''}';
      if (swallowsStep(turn.request, from, to) && (done.add('step') || done.add('step 2'))) {
        return not(null, '${call.name}: not done. "${from.trim()}" is a step of its own and has to stay. What is done before it is a new step: put it in with note.insertText and "before": "${from.trim()}".');
      }
      if (losesRule(turn.request, from, to) && (done.add('rule') || done.add('rule 2'))) {
        return not(null, '${call.name}: not done. The user wants this for one case only, and for all the others "${from.trim()}" still holds: it would be lost. Leave that line as it is, and add the exception to it or below it.');
      }
      final rest = restOfRange(turn.request, from, to);
      if (rest.isNotEmpty && (done.add('range') || done.add('range 2'))) return not(null, '${call.name}: not done. ${rest.trim()}');
      if (!wantsBoth(turn.request)) {
        final since = made.skip(made.lastIndexWhere((m) => m.$1 == 'note.undo') + 1);
        String bare(Object? t) => '${t ?? ''}'.trim();
        final gone = {for (final m in since) if (m.$1 == 'note.deleteText') bare(m.$2['text'])};
        final twice = saidAlready([for (final m in since) if (m.$1 == 'note.insertText' && !gone.contains(bare(m.$2['text']))) bare(m.$2['text'])], from, to);
        if (twice != null && done.add('said twice')) {
          return not(null, '${call.name}: not done. You have added that to the note in this request already: "$twice". Once is enough. If it is better placed in this line, delete "$twice" first and then call this again. Otherwise you are done.');
        }
      }
    }
    // (text was to be added, and a line of the person would go for it. Said once, in case that is meant)
    if (tool.name == 'note.replaceText' && turn.directly && asksToAdd(turn.request) && wipesLine('${call.args['find'] ?? ''}', '${call.args['replacement'] ?? ''}') && (done.add('adds') || done.add('adds 2'))) {
      return not(null, '${call.name}: not done yet. The user asked for text to be added, and this would take their own line "${call.args['find']}" out of the note. Leave it there: call note.insertText with your text and "after" that line. Only if they wanted that line gone, call note.replaceText again.');
    }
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
    final (ready: asPrepared, :failed, :reply) = _prepare(turn, call, turn.done);
    // (no waiting where there is nothing to look up: the same read next to it has to find it marked as done)
    final ready = asPrepared == null || !_hasThing(asPrepared) ? asPrepared : await _named(agent, asPrepared);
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

  static bool _hasThing(_Ready ready) => ready.call.args['id'] is String && (ready.ask || !ready.tool.onlyReads);

  /// [ready] with what it is about called by its name (see [namedAction]).
  static Future<_Ready> _named(NoteAgent agent, _Ready ready) async => !_hasThing(ready)
      ? ready
      : _Ready(ready.call, ready.tool, await namedAction(agent.api, ready.tool.name, ready.call.args, ready.action), ready.permission, ready.key, ask: ready.ask);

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
    final named = [for (final c in calls) (ready: await _named(agent, c.ready), preview: c.preview)];
    final steps = [for (final c in named) _step(turn.answer, c.ready, c.preview)..together = together];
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
      String result;
      try {
        if (tool is MakerTool) {
          await saveOpenNote?.call();
          final made = await tool.make(call.args);
          result = made.text;
          // (what it drew on is put away with the answer when one of the notes is locked)
          _gave.addAll(made.noteIds);
          // (proposed sessions write nothing, but there is something to look at and approve)
          if (!tool.onlyReads || made.kind == MadeKind.sessions && made.count > 0) {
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
      if (tool.name == 'reminders.list') _reminders = result;
      if (tool.name == 'calendar.events') _events = result;
      if (tool.name == 'calendar.addEvent') result = [result, oldEventStands(_events, '${call.args['title'] ?? ''}', '${call.args['start'] ?? ''}')].where((t) => t.isNotEmpty).join('\n');
      if (tool.name == 'calendar.events') result = [result, busyThen(turn.request, result)].where((t) => t.isNotEmpty).join('\n');
      // (the new name of a task is taken for the one it has, and no such task is found)
      if (tool.name == 'tasks.list' && !turn.readOnly && turn.directly) {
        final titles = {for (final m in RegExp(r'^- id (\S+): "(.*)"', multiLine: true).allMatches(result)) m[1]!: m[2]!};
        if (titleMeant(turn.request, titles) case final id?) result += '\n(The user speaks of "${titles[id]}", id $id. Another name they give is the one it is to have from now on.)';
      }
      if (tool.name == 'notes.create') {
        step.madeNote = RegExp(r'\(id (.+)\)\.$').firstMatch(result)?[1];
        final made = step.madeNote;
        if (made != null) step.madeStamp = await agent.api.noteStamp(made);
      }
      if (!tool.onlyReads) await _markWritten(tool, step);
      // (what was read of the open note, to check what the answer cites of it; read again, as the turn may have changed it)
      final ofNote = turn.beside && const {'note.get', 'note.pages', 'note.find', 'pdf.read', 'pdf.search'}.contains(tool.name) && '${call.args['id'] ?? ''}'.isEmpty;
      final doc = ofNote ? await index!() : null;
      // (what was taken out of the note again may be put in once more, at another place)
      if (const {'note.undo', 'note.deleteText'}.contains(tool.name)) turn.done.removeWhere((k) => k != key && RegExp(r'^\["note\.(?:insertText|replaceText|moveText|arrange|setTitle|format)"').hasMatch(k));
      step.state = AgentStepState.done;
      final before = [for (final s in turn.answer.steps) if (s.state == AgentStepState.done && s.tool != null && s != step) (s.tool!.name, s.args)];
      final lost = '${deletedForHeading(before, tool.name, call.args)}${stillToDo(turn.request, before, tool.name, call.args)}${await _afterwards(agent, turn, before, tool.name, call.args)}';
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

  /// What is still to be done after the call of [name] with [args], as the note is now.
  Future<String> _afterwards(NoteAgent agent, _Turn turn, List<(String, Map<String, Object?>)> before, String name, Map<String, Object?> args) async {
    if (!turn.openNote) return '';
    if (name == 'note.undo') {
      final was = _lastAdded.where((t) => t.trim().isNotEmpty && t.length < 1500).lastOrNull;
      return was != null && meansOther(turn.request) && !before.any((b) => b.$1 != 'note.undo') ? '\nWhat you took back had put this into the note: "${was.trim()}". If only the place was wrong, put just that at the place that is meant.' : '';
    }
    if (const {'note.replaceText', 'note.insertText', 'note.format'}.contains(name)) {
      try {
        final note = '${(await agent.api.note())['text']}';
        final hint = '${name == 'note.insertText' ? '' : newNotIn(turn.request, note)}${misquoted(note, args[name == 'note.insertText' ? 'text' : 'replacement'])}';
        if (hint.isNotEmpty) return hint;
      } catch (_) {}
    }
    if (name == 'note.replaceText') {
      try {
        final note = '${(await agent.api.note())['text']}';
        final hint = '${portionsChanged(args['find'], args['replacement'], note)}${peopleLeft(turn.request, note)}${args['all'] == true ? otherCapitals(args['find'], args['replacement'], note) : ''}';
        if (hint.isNotEmpty) return hint;
      } catch (_) {}
    }
    if (name == 'note.insertText' || name == 'note.moveText') {
      try {
        final note = '${(await agent.api.note())['text']}';
        final hint = '${headingLost(turn.request, note, before)}${args['at'] == 'start' ? aboveTitle(note) : ''}${name == 'note.insertText' ? stillEmpty(turn.request, note, args['text']) : ''}${name == 'note.insertText' ? answerApart(turn.request, [for (final m in messages.reversed) if (m.fromUser) m.text].skip(1).take(3), note, args['text']) : ''}';
        if (hint.isNotEmpty) return hint;
      } catch (_) {}
    }
    if (name == 'note.arrange') return daysOutOfOrder(turn.request, args['text']);
    if (name == 'note.setTitle') {
      try {
        return sameAsHeading(turn.request, '${(await agent.api.note())['text']}', args['title']);
      } catch (_) {
        return '';
      }
    }
    // (it went to the end, and the message names the heading it belongs under)
    if (name == 'note.insertText' && args['text'] is String && '${args['after'] ?? ''}${args['before'] ?? ''}'.trim().isEmpty && args['at'] != 'start' && !namesEnd(turn.request)) {
      try {
        final note = '${(await agent.api.note())['text']}', named = namedElsewhere(turn.request, note, args['text'] as String);
        return named.isNotEmpty ? named : pointAtEnd(turn.request, note, args['text']);
      } catch (_) {
        return '';
      }
    }
    if (name != 'note.replaceText' || args['replacement'] is! String) return '';
    try {
      final note = '${(await agent.api.note())['text']}', put = args['replacement'] as String;
      return '${amountsLeft(turn.request, note, [put, for (final (_, a) in before) if (a['replacement'] is String) a['replacement'] as String])}${namedElsewhere(turn.request, note, put)}${leftTwice(turn.request, note, put)}';
    } catch (_) {
      return '';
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
