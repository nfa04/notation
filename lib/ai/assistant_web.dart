part of 'assistant_chat.dart';

/// The web for one question: the two tools, the card they wait for and the mark they leave on the conversation.
///
/// What keeps web text (written by strangers) from doing anything: the app alone opens pages, and only results of a search the person
/// approved, by their number; every search waits for a tap on the exact words sent; what a page says reaches the model marked as data
/// with the app's own marks taken out; and once any of it was in a conversation, every change is asked about ([AssistantChat.webRead]).

const _webSearchName = 'web.search', _webReadName = 'web.read';

/// A result the model was told of, by its number.
class _WebFound {
  final int number;
  final WebHit hit;
  final WebSearch by;
  DateTime? readAt;
  bool excerpt = false;
  _WebFound(this.number, this.hit, this.by);
}

/// What a question with Web on has searched and read.
class _WebTurn {
  WebSearch search;
  final ChatMessage answer;

  /// What the person typed, without what is quoted with it.
  final String question;

  /// [question], with the words of the one before it when it leans on that one: what the search words are compared with.
  String about;

  /// The words that were searched for, and the titles and excerpts they found: further words of the model may come from there too.
  final known = StringBuffer();

  /// [AssistantChat._lockEvents] as the question was sent.
  final int locks;

  /// Every result told of, by number.
  final found = <int, _WebFound>{};

  /// The numbers of the last approved search, and how many of them may still be read.
  var last = <int>{};
  int readsLeft = 0;

  /// The person said no: no further card in this question.
  bool refused = false;

  /// "Search freely for this question" was tapped: it is not offered again, and the question opens [maxFreePages] pages at most.
  bool tappedFree = false;

  /// How many more searches go out without a card (0: every one asks).
  int freeLeft = 0;

  /// Something else than the open note was read since the tap: what is searched for next may come from it.
  bool elsewhere = false;

  /// How many pages were opened for the question.
  int opened = 0;

  /// The searches made, the newest apart (see [WebProgress.earlier]).
  final past = <WebProgress>[];
  WebProgress? current;

  _WebTurn(this.search, this.answer, this.locks, this.question) : about = question;

  /// Words of the question to offer beside [words], when those have nothing to do with it or with what was found; else null (also when the
  /// question names nothing: "look it up").
  String? instead(String words) {
    final subject = searchSubject(about);
    return subject.isEmpty || sharesWords(words, subject) || sharesWords(words, '$known') ? null : subject;
  }

  void endFree() => freeLeft = 0;

  /// [call] with the citations of web pages in its texts as the pages' servers (as links with [links]), for what it writes.
  AgentCall written(AgentCall call, {required bool links}) {
    if (found.isEmpty) return call;
    final sources = [for (final f in found.values) WebSource(number: f.number, title: '', site: f.hit.site, url: f.hit.url, readAt: f.readAt ?? DateTime.now())];
    Object? out(Object? value) => switch (value) {
          final String text => webWritten(text, sources, links: links),
          final List list => [for (final v in list) out(v)],
          final Map map => {for (final e in map.entries) '${e.key}': out(e.value)},
          _ => value,
        };
    return AgentCall(call.name, {for (final e in call.args.entries) e.key: out(e.value)}, id: call.id, error: call.error);
  }

  /// The words of the note [id] were given to the model (a search of the notes, a read, a note embedded in another).
  void gave(String id, String? openNote) {
    if (id != openNote) elsewhere = true;
  }

  /// A tool is about to run. One that reaches further than the open note ([openNote]) may bring back what the person has not seen
  /// the search words could hold: the next search gets its card again. (What is not known to stay is taken to reach further.)
  void ran(AgentTool tool, Map<String, Object?> args, String? openNote) {
    final id = '${args['id'] ?? args['noteId'] ?? args['note'] ?? ''}';
    if (!(_stayHere.contains(tool.name) || tool.changesNote) || (id.isNotEmpty && id != openNote)) elsewhere = true;
  }
}

/// The tools that give the model nothing but the open note, the web, or how to use tools.
const _stayHere = {
  _webSearchName, _webReadName, 'tools.more', 'work.check', 'note.get', 'note.pages', 'note.find', 'note.inspect', 'note.view', 'pdf.read', 'pdf.search', 'textBoxes.list', 'images.list', 'pages.list', //
};

/// Whether [words] that no card showed may go out after "Search freely": short, on one line, and nothing in them that could be an
/// address, an e-mail address or a long number.
bool _mayGoUnseen(String words) =>
    words.runes.length <= 100 &&
    words.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length <= 12 &&
    // (a line break, or a character that cannot be seen)
    !RegExp(r'[\u0000-\u001f\u007f-\u009f\u00ad\u034f\u061c\u115f\u1160\u17b4\u17b5\u180b-\u180f\u200b-\u200f\u2028-\u202e\u2060-\u206f\u3164\ufe00-\ufe0f\ufeff\uffa0\ufff0-\ufff8\u{e0000}-\u{e0fff}]', unicode: true).hasMatch(words) &&
    !words.contains('@') &&
    !RegExp(r'://|\bwww\.|[\p{L}\p{N}-]+\.\p{L}{2,}(?![\p{L}\p{N}])|\d{1,3}(\.\d{1,3}){3}', caseSensitive: false, unicode: true).hasMatch(words) &&
    !RegExp(r'\p{Nd}{6,}', unicode: true).hasMatch(words);

/// Text written by strangers as it may be given to the model: nothing in it can pass for a mark of the app (a citation, a page, a
/// call of a tool, the end of the material).
String _webText(String s) => s
    .replaceAll(RegExp('[\u0000-\u0008\u000b-\u001f\u007f-\u009f\u200b-\u200f\u2028\u2029\u202a-\u202e\u2066-\u2069]'), '')
    .replaceAll('[', '(')
    .replaceAll(']', ')')
    .replaceAll(RegExp(r'<(?=\s*/?\s*tool)', caseSensitive: false), '‹')
    .replaceAll(RegExp(r'<{3,}'), '<')
    .replaceAll(RegExp(r'>{3,}'), '>')
    .replaceAll(handwritingMark.trim(), '');

String _webLine(String s, [int most = 300]) {
  final line = _webText(s).replaceAll(RegExp(r'\s+'), ' ').trim();
  return line.length > most ? '${line.substring(0, most)}...' : line;
}

String _webData(String material) => '${AiTexts.webData.fill()}\n<<<web\n$material\nweb>>>';

extension _Web on AssistantChat {
  List<AgentTool> _webTools(_WebTurn turn) => [
        AgentTool(
          name: _webSearchName,
          usage: 'web.search {"words"} : ${AiTexts.webSearchDoes.fill()}',
          parameters: const {
            'type': 'object',
            'properties': {'words': {'type': 'string'}},
            'required': ['words'],
          },
          describe: (args) => AgentAction(tr('Search the web')),
          run: (api, args) => _searchTool(turn, '${args['words'] ?? args.values.firstOrNull ?? ''}'.trim()),
        ),
        AgentTool(
          name: _webReadName,
          usage: 'web.read {"number"} : ${AiTexts.webReadDoes.fill()}',
          parameters: const {
            'type': 'object',
            'properties': {'number': {'type': 'array', 'items': {'type': 'integer'}}},
            'required': ['number'],
          },
          describe: (args) => AgentAction(tr('Read web pages')),
          run: (api, args) => _readTool(turn, args['number'] ?? args['numbers'] ?? args.values.firstOrNull),
        ),
      ];

  /// The card: the words to send, and whether "Search freely" was tapped (null: no search). Stop and a lock take it away.
  Future<({String words, bool freely})?> _askWords(_WebTurn turn, String words, {bool nothingFound = false, String? problem, bool fallback = false, String? instead}) async {
    final cancel = _cancel;
    // (words proposed from a note that was locked since are not put before the person)
    if (_lockEvents != turn.locks) stop();
    if (cancel?.cancelled ?? true) return null;
    final done = Completer<({String words, bool freely})?>();
    _webAsk = WebAsk(
      words: words,
      goesTo: turn.search.name,
      costs: turn.search.costs,
      nothingFound: nothingFound,
      problem: problem,
      fallback: fallback,
      canSearchFreely: !turn.tappedFree,
      instead: instead,
      searchWeb: (sent, {bool freely = false}) {
        // (what is sent is what is in the field at this tap, as it is)
        if (sent.trim().isNotEmpty && !done.isCompleted) done.complete((words: sent, freely: freely && !turn.tappedFree));
      },
      skipWeb: () {
        if (!done.isCompleted) done.complete(null);
      },
    );
    status = tr('Waiting for your answer...');
    _notify();
    try {
      return await done.future;
    } finally {
      _webAsk = null;
      _notify();
    }
  }

  Future<String> _searchTool(_WebTurn turn, String proposed) async {
    if (proposed.isEmpty) throw ExtensionError('"words" has to be the words to search for.');
    if (turn.refused) return AiTexts.webSaidNo.fill();
    final cancel = _cancel;
    var words = proposed;
    var nothing = false, fallback = false;
    String? problem;
    while (true) {
      final String sent;
      // (words of the model that have nothing to do with the question: the person sees them, whatever was tapped before)
      final instead = identical(words, proposed) ? turn.instead(words) : null;
      // (after "Search freely", within the limits of the app; checked here, right before anything is sent)
      if (turn.freeLeft > 0 && !turn.elsewhere && instead == null && _mayGoUnseen(words)) {
        // (words proposed from a note that was locked since are not sent)
        if (_lockEvents != turn.locks) stop();
        if (cancel?.cancelled ?? true) return AiTexts.webSaidNo.fill();
        sent = words;
        turn.freeLeft--;
      } else {
        final said = await _askWords(turn, words, nothingFound: nothing, problem: problem, fallback: fallback, instead: instead);
        if (cancel?.cancelled ?? true) return AiTexts.webSaidNo.fill();
        if (said == null) {
          turn
            ..refused = true
            ..endFree();
          // (the person gave up on a search that did not work: that is not a search they did not want)
          return problem != null ? AiTexts.webFailed.fill() : nothing ? AiTexts.webNothing.fill() : AiTexts.webSaidNo.fill();
        }
        sent = said.words;
        if (said.freely) {
          turn
            ..tappedFree = true
            ..freeLeft = maxFreeSearches - 1
            ..elsewhere = false;
        } else if (turn.freeLeft > 0) {
          turn.freeLeft--;
        }
      }
      words = sent;
      turn.known.write(' $sent');
      nothing = false;
      problem = null;
      fallback = false;
      final search = turn.search;
      if (turn.current case final before?) turn.past.add(WebProgress(before.words, before.pages));
      _webProgress = turn.current = WebProgress(sent, const [], List.of(turn.past));
      turn.answer
        ..webSearches = [...turn.answer.webSearches, sent]
        ..webBy = search.name;
      status = tr('Searching {name}...', {'name': search.name});
      _notify();
      final List<WebHit> hits;
      try {
        hits = await untilStopped(_searchFor(search, turn, sent, cancel), cancel, limit: webWait, onLimit: () => StateError(tr('{name} took too long.', {'name': search.name})));
      } catch (e) {
        if (cancel?.cancelled ?? true) return AiTexts.webSaidNo.fill();
        problem = userMessage(e);
        _webProgress = null;
        // (an error ends searching freely: what is tried next takes a tap)
        turn.endFree();
        // (another service is only offered: it takes a tap of its own)
        if (search is WebSearchWithFallback) {
          turn.search = search.fallback;
          fallback = true;
        }
        continue;
      }
      if (cancel?.cancelled ?? true) return AiTexts.webSaidNo.fill();
      final usable = [for (final h in hits) if (webAddress(h.url) != null) h].take(maxWebHits).toList();
      if (usable.isEmpty) {
        // (searching freely, the model is told and may word it anew; else the card comes back)
        if (turn.freeLeft > 0) return AiTexts.webNothing.fill();
        nothing = true;
        _webProgress = null;
        continue;
      }
      final first = turn.found.length + 1;
      for (final (i, h) in usable.indexed) {
        turn.found[first + i] = _WebFound(first + i, h, search);
        turn.known.write(' ${h.title} ${_webLine(h.snippet)}');
      }
      turn.last = {for (var i = 0; i < usable.length; i++) first + i};
      turn.readsLeft = maxWebPages;
      _webRead = true;
      return _webData([
        for (final (i, h) in usable.indexed)
          '(W${first + i}) ${_webLine(h.title, 200)} - ${_webLine(h.site, 100)}${h.snippet.trim().isEmpty ? '' : '\n${_webLine(h.snippet)}'}',
      ].join('\n\n'));
    }
  }

  Future<String> _readTool(_WebTurn turn, Object? asked) async {
    // (numbers only: an address is never taken, from whoever it comes)
    final numbers = <int>{};
    for (final n in asked is List ? asked : [asked]) {
      final number = n is int ? n : int.tryParse(RegExp(r'^\s*\[?\s*W?\s*(\d{1,3})\s*\]?\s*$', caseSensitive: false).firstMatch('${n ?? ''}')?[1] ?? '');
      if (number == null || !turn.last.contains(number)) {
        throw ExtensionError('Only the numbers of the results of the last search can be read. There is no result "${_webLine('$n', 40)}".');
      }
      numbers.add(number);
    }
    if (numbers.isEmpty) throw ExtensionError('"number" has to be the number of a result of the last search.');
    if (turn.readsLeft <= 0) throw ExtensionError('No more pages can be read for this search: $maxWebPages are the most.');
    final most = turn.tappedFree ? math.min(turn.readsLeft, maxFreePages - turn.opened) : turn.readsLeft;
    if (most <= 0) throw ExtensionError('No more pages can be read for this question: $maxFreePages are the most.');
    final taken = numbers.take(most).toList();
    turn.readsLeft -= taken.length;
    turn.opened += taken.length;
    final cancel = _cancel;
    final items = [for (final n in taken) turn.found[n]!];
    void show(int number, WebReadState state) {
      final progress = _webProgress;
      if (progress == null) return;
      final hit = turn.found[number]!.hit;
      final pages = [...progress.pages];
      final at = pages.indexWhere((p) => identical(p.hit, hit));
      at < 0 ? pages.add((hit: hit, state: state)) : pages[at] = (hit: hit, state: state);
      _webProgress = turn.current = WebProgress(progress.words, pages, progress.earlier);
      _notify();
    }

    for (final item in items) {
      show(item.number, WebReadState.waiting);
    }
    // (one page may take what one result may, shared by those asked for together)
    final room = math.min(maxPageText, math.max(1500, ai.contextChars ~/ 4) ~/ items.length - 300);
    final out = <String>[];
    for (final item in items) {
      if (cancel?.cancelled ?? true) break;
      show(item.number, WebReadState.reading);
      status = tr('Reading {site}...', {'site': item.hit.site});
      _notify();
      try {
        final page = await untilStopped(item.by.read(item.hit, cancel: cancel), cancel, limit: webWait, onLimit: () => StateError(tr('The page took too long.')));
        if (cancel?.cancelled ?? true) break;
        item
          ..readAt = page.readAt
          ..excerpt = page.excerptOnly;
        _webRead = true;
        final text = _webText(page.text);
        out.add('(W${item.number}) ${_webLine(item.hit.title, 200)}\n${page.excerptOnly ? '${AiTexts.webExcerpt.fill()}\n' : ''}'
            '${text.length > room ? '${text.substring(0, room)}...' : text}');
        show(item.number, WebReadState.read);
      } catch (e) {
        if (cancel?.cancelled ?? true) break;
        out.add('(W${item.number}) could not be read.');
        show(item.number, WebReadState.failed);
      }
    }
    final left = numbers.length - taken.length;
    return '${_webData(out.join('\n\n'))}${left > 0 ? '\nNot read, the most pages were reached: $left.' : ''}';
  }

  /// Makes of the citations of the web in [answer] the sources it shows: those it cites, numbered in the order it names them, then
  /// those it read. A number the app did not give is taken out.
  /// (a German question to an app in English: the English Wikipedia has nothing on "Einwohnerzahl")
  Future<List<WebHit>> _searchFor(WebSearch search, _WebTurn turn, String words, AiCancel? cancel) {
    final code = const {'English': 'en', 'German': 'de', 'French': 'fr', 'Spanish': 'es', 'Italian': 'it'}[requestLanguage([words, turn.question])];
    return search is WebSearchByLanguage && code != null ? search.searchIn(code, words, cancel: cancel) : search.search(words, cancel: cancel);
  }

  /// Whether pages were found for this question, none of them was opened, and [answer] names none: it cannot be told where it comes from.
  bool _webUnused(String answer) {
    final turn = _webTurn;
    if (turn == null || turn.refused || turn.found.isEmpty || turn.found.values.any((f) => f.readAt != null)) return false;
    var cited = false;
    replaceWebMarks(answer, (numbers) {
      cited = cited || numbers.any(turn.found.containsKey);
      return '';
    });
    return !cited;
  }

  void _webSources(ChatMessage answer, _WebTurn? turn) {
    final found = turn?.found ?? const <int, _WebFound>{};
    final cited = <int>[];
    replaceWebMarks(answer.text, (numbers) {
      for (final n in numbers) {
        if (found.containsKey(n) && !cited.contains(n)) cited.add(n);
      }
      return '';
    });
    final kept = [...cited, for (final f in found.values) if (f.readAt != null && !cited.contains(f.number)) f.number];
    final renumbered = {for (final (i, n) in kept.indexed) n: i + 1};
    answer
      ..webNumbers = renumbered
      ..text = _webRenumbered(answer.text, renumbered)
      ..web = [
        for (final n in kept)
          WebSource(
              number: renumbered[n]!,
              title: _webLine(found[n]!.hit.title, 200),
              site: found[n]!.hit.site,
              url: found[n]!.hit.url,
              readAt: found[n]!.readAt ?? DateTime.now(),
              used: cited.contains(n),
              excerpt: found[n]!.excerpt || found[n]!.readAt == null),
      ];
  }

  String _webRenumbered(String text, Map<int, int> numbers) {
    const gone = '\u0002';
    final out = replaceWebMarks(text, (cited) {
      final known = [for (final n in cited) if (numbers[n] case final m?) 'W$m'];
      return known.isEmpty ? gone : '[${known.join(', ')}]';
    });
    // (a mark that was taken out takes the space before it along)
    return out.replaceAll(RegExp('[ \t]*$gone'), '');
  }

  /// [said] without the citations of web pages. An earlier answer is given along so: its numbers are not those of a later search.
  String _webUnmarked(String said) => _webRenumbered(said, const {});
}
