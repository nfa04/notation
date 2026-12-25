part of 'assistant_chat.dart';

/// How many times the model is asked for one request, and how many calls of one answer are looked at: a model that takes much (see
/// [_roomyChars]) is given more of both. (A model that goes round in circles must come to an end, and each call of a good one takes
/// a moment of the person's attention.)
const _agentRounds = 8, _roomyRounds = 24;
const _agentCalls = 5, _roomyCalls = 10;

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
            final e = doc.select('', math.max(2000, ai.contextChars ~/ 2), focus: QuestionFocus(QuestionScope.pages, pages));
            final there = doc.pageCount;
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
  /// came of them. The answer that has no calls is what the person reads. With [readOnly] (the Ask mode) it only answers, and may
  /// read more of the note on the way; nothing is asked of the person and nothing is changed.
  Future<void> _act(NoteAgent agent, String request, String previous, List<AiTurn> history, ChatMessage answer, AiCancel cancel, {bool readOnly = false, List<AiImage> attachedImages = const []}) async {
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
    asked?.onNoteGiven = _gave.add;
    final within = _within, scope = _scope;
    final limited = scoping != null && within != null && scope != null && !scope.onlyHere && !scope.on.any((i) => i.kind == ScopeKind.all);
    final here = scoping?.here;
    try {
      await _actRounds(limited ? ScopedNotesApi.agentFor(agent, within, openNote: here) : agent, request, previous, history, answer, cancel, readOnly: readOnly, attachedImages: attachedImages);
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

  Future<void> _actRounds(NoteAgent agent, String request, String previous, List<AiTurn> history, ChatMessage answer, AiCancel cancel, {bool readOnly = false, List<AiImage> attachedImages = const []}) async {
    // (the assistant of all notes has no open note: none of the tools that work inside one)
    final knowledge = _reading;
    final allNotes = knowledge != null;
    // (the passages that fit are given with the question whatever the model: they are found on the device in a moment, so the usual
    // question is answered in one round; a model with tools searches again with its own words only when they do not answer it)
    const prefill = true;
    final roundImages = <AiImage>[];
    final all = allNotes ? [for (final t in agent.allTools) if (notesAgentTools.contains(t.name) || t.name.startsWith('ext_')) t] : [...agent.allTools, if (index != null) ..._noteTools(roundImages, answer)];
    final names = {for (final t in all) t.name};
    String? groupOf(String name) => allNotes && notesAgentCore.contains(name) ? null : agentGroupOf(name);
    final open = <String>{};
    bool closed(String group) => !open.contains(group) && agentToolGroups[group]!.$2.any(names.contains);
    final more = _moreTool(all, open);
    // (only reading: the tools that need no more than what the assistant reads anyway)
    bool reads(AgentTool t) => !t.changesNote && t.permission != ExtensionPermission.assistantTool && (t.permission == null || t.permission == ExtensionPermission.noteRead || granted.contains(t.permission));
    List<AgentTool> usable() => readOnly
        ? [for (final t in all) if (reads(t) && groupOf(t.name) == null) t]
        : [for (final t in all) if (groupOf(t.name) == null || open.contains(groupOf(t.name))) t, if (agentToolGroups.keys.any(closed)) more];
    String moreText() => readOnly ? '' : agentMoreTools(open, only: names);
    final userSystem = ai.template(AiTask.assistant).system;
    final canView = ai.canSeeImages && !allNotes && (pageImages != null || imageById != null);
    final follow = readOnly && ai.contextChars >= _roomyChars;
    String bare(bool native) => readOnly
        ? askSystem(allNotes ? ai.template(AiTask.notesAssistant).system : userSystem, textTools: native ? null : usable(), allNotes: allNotes, prefilled: prefill, canViewImages: canView)
        : allNotes
            ? notesAgentSystem(tools: native ? null : usable(), more: moreText(), prefilled: prefill)
            : (native ? agentSystemNative(more: moreText(), canViewImages: canView) : agentSystem(usable(), more: moreText(), canViewImages: canView));
    String systemFor(bool native) => follow ? [bare(native), AiTexts.nextQuestions.fill()].join('\n\n') : bare(native);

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
      if (allNotes) {
        final given = await _readNotes(knowledge, request, previous, budget, answer);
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
        final body = whole?.text ?? read.text;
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
    var shrunk = false;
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
            maxTokens: math.max(1200, ai.answerTokens),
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
            maxTokens: math.max(1200, ai.answerTokens),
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
        // (the request was too large for the service: once more with less)
        if (shrunk || !AssistantChat._wasTooLarge(e, cancel)) rethrow;
        shrunk = true;
        answer.text = '';
        if (round == 0) {
          budget = math.min(budget, answer.given.length) ~/ 2;
          await prepare();
        } else {
          final shorter = _shorten(turns, user, first: first, native: native);
          if (shorter == null) rethrow;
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
        stopped();
        return;
      }
      if (calls.isEmpty) {
        answer.text = split.text.trim();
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
        return;
      }
      // (what was written next to the calls is part of the work, not of the answer)
      final words = native || reply.contains('<tool') ? split.text.replaceAll('```', '').trim() : '';
      if (words.isNotEmpty) answer.steps = [...answer.steps, AgentStep.note(words.length > 200 ? '${words.substring(0, 200)}...' : words)];
      answer.text = '';
      final results = <String>[];
      // (calls next to each other that only read, and need no leave, run at the same time; any other runs alone and in its place)
      var at = 0;
      while (at < calls.length) {
        if (at >= most) {
          results.add('${calls[at++].name}: not done, there were too many calls at once.');
          continue;
        }
        var end = at + 1;
        if (_atOnce(tools, calls[at], readOnly)) {
          while (end < calls.length && end < most && _atOnce(tools, calls[end], readOnly)) {
            end++;
          }
        }
        final made = await Future.wait([for (final call in calls.sublist(at, end)) _call(agent, tools, call, answer, done, readOnly: readOnly, open: open, groupOf: groupOf)]);
        // (in the order of the calls, so that the room for results is shared out the same way whichever came first)
        results.addAll([for (final result in made) result()]);
        at = end;
        if (cancel.cancelled) {
          stopped();
          return;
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
    if (tool == null || !tool.onlyReads || tool.name == 'note.view') return false;
    final permission = tool.permissionFor(call.args);
    return permission == null || _covered(permission) || (readOnly && permission == ExtensionPermission.noteRead);
  }

  /// Does [call], if the person lets it happen. What comes back is for the model, once it is called: what is read is counted against
  /// the room of the turn then (see [_fit]).
  Future<String Function()> _call(NoteAgent agent, List<AgentTool> tools, AgentCall call, ChatMessage answer, Set<String> done, {bool readOnly = false, Set<String>? open, String? Function(String name)? groupOf}) async {
    // (a call that cannot be done is shown too, with why: the person should not have to guess what went wrong)
    String Function() failed(String summary, String why) {
      answer.steps = [...answer.steps, AgentStep(null, AgentAction(summary), AgentStepState.failed)..result = why];
      _notify();
      return () => 'Error: $why';
    }

    if (call.error != null) return failed(tr('A call that could not be read'), call.error!);
    final tool = tools.where((t) => t.name == call.name).firstOrNull;
    if (tool == null) return failed(call.name, 'there is no tool "${call.name}". There are: ${tools.map((t) => t.name).join(', ')}.');
    // (a tool of a group that was not opened, called by its name: it is meant, and the group is open from now on)
    final group = (groupOf ?? agentGroupOf)(tool.name);
    if (group != null) open?.add(group);
    // (asking the person the same thing twice is no use: the model is going round in circles)
    final key = jsonEncode([call.name, call.args]);
    if (done.contains(key)) return () => '${call.name}: ${AiTexts.repeatedTool.fill()}';
    final AgentAction action;
    try {
      action = tool.describe(call.args);
    } on ExtensionError catch (e) {
      return failed(call.name, '${call.name}: ${e.message}');
    }
    final permission = tool.permissionFor(call.args);
    if (readOnly && (tool.changesNote || (permission != null && permission != ExtensionPermission.noteRead && !granted.contains(permission)))) {
      return failed(action.summary, '${call.name}: ${AiTexts.readOnlyTool.fill()}');
    }
    final ask = permission != null && !_covered(permission) && !(readOnly && permission == ExtensionPermission.noteRead);
    // what it would change is tried on copies first: the person looks at that when asked, and a change that cannot be done is not asked about
    AgentPreview? preview;
    final previewer = tool.preview, copies = agent.copies;
    if (ask && previewer != null && copies != null) {
      final scratch = copies();
      try {
        preview = previewer(scratch, call.args);
      } on ExtensionError catch (e) {
        return failed(action.summary, '${call.name}: ${e.message}');
      } finally {
        for (final c in scratch) {
          c.dispose();
        }
      }
    }
    final step = AgentStep(tool, action, ask ? AgentStepState.asking : AgentStepState.running, permission)..preview = preview;
    answer.steps = [...answer.steps, step];
    if (ask) {
      final choice = await _ask(step);
      if (choice == AgentChoice.deny) {
        step.state = AgentStepState.refused;
        _notify();
        return () => '${call.name}: the user did not allow this.';
      }
      if (choice == AgentChoice.always || choice == AgentChoice.once && asksEachTurn(permission)) (asksEachTurn(permission) ? _thisTurn : _allowed).add(permission);
      step.state = AgentStepState.running;
    }
    status = action.summary;
    _notify();
    // (marked before it runs, so that the same call next to it is seen as done already; taken out again when it does not work)
    done.add(key);
    try {
      // (the note as it is, kept first: whatever the assistant does can be gone back from)
      if (tool.changesNote) await agent.beforeChange?.call(action.summary);
      step.tried = true;
      final result = await tool.run(agent.api, call.args);
      if (tool.changesNote) await agent.afterChange?.call(action.summary);
      // (something that needed leave changed something: the lists on screen are to show it)
      if (permission != null && !(readOnly || permission == ExtensionPermission.noteRead || permission == ExtensionPermission.notesReadAll)) onChanged?.call();
      step.state = AgentStepState.done;
      return () => _fit(call.name, result);
    } catch (e) {
      step
        ..state = AgentStepState.failed
        ..result = userMessage(e);
      done.remove(key);
      return () => 'Error in ${call.name}: ${step.result}';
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

  /// Waits for what the person says about [step].
  Future<AgentChoice> _ask(AgentStep step) async {
    final choice = _choice = Completer<AgentChoice>();
    status = tr('Waiting for your answer...');
    _notify();
    final said = await choice.future;
    _choice = null;
    return said;
  }
}
