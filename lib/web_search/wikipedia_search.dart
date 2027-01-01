import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;

import '../ai/text_provider.dart' show AiCancel;
import '../l10n/language.dart';
import 'page_text.dart';
import 'web_fetch.dart';
import 'web_search.dart';

/// Wikimedia asks apps to say where they can be reached (its User-Agent policy) and answers those that do not far less often. The address
/// is the project's, the same for everybody. Not in a browser (see `userAgentHeader`).
const _agent = kIsWeb ? <String, String>{} : {'User-Agent': 'Notation (https://github.com/nfa04/notation)'};

/// Wikipedia through its API: in the language of the question where it is known, else in that of the app, and in English when that finds
/// nothing.
class WikipediaSearch implements WebSearchByLanguage {
  final WebGet _get;
  final String Function() _language;
  final DateTime Function() _now;
  final Future<void> Function(Duration) _sleep;

  WikipediaSearch({WebGet get = webGet, String Function()? language, DateTime Function() now = DateTime.now, Future<void> Function(Duration)? sleep})
      : _get = get,
        _sleep = sleep ?? Future.delayed,
        _language = language ?? (() => AppLanguage.instance.code),
        _now = now;

  @override
  String get name => 'Wikipedia';

  @override
  bool get costs => false;

  /// Wikipedia answers an app without a contact address in its `User-Agent` about ten times a minute (seen 2026-12-27), then 429 with
  /// the seconds left of that minute; with one ([_agent]) 30 in ten seconds were no trouble. One question can take more than that, so a short wait is waited for; a long one is said.
  static const _retries = 2, _longestWait = Duration(seconds: 20);

  static final _busy = RegExp(r'"code"\s*:\s*"(?:cirrussearch-too-busy-error|ratelimited|maxlag|readonly)"');

  Future<WebReply> _patiently(Uri url, AiCancel? cancel) async {
    for (var attempt = 0;; attempt++) {
      final reply = await _get(url, headers: {..._agent, 'Accept': 'application/json'}, maxBytes: maxWebBytes, cancel: cancel);
      // (its search says that it is busy with the status of a good answer, seen 2027-01-01 one time in ten; a moment later it answers)
      final busy = reply.status == 200 && reply.text.length < 2000 && _busy.hasMatch(reply.text);
      if (reply.status != 429 && !busy) return reply;
      final wait = reply.retryAfter ?? Duration(seconds: busy ? 1 + attempt * 3 : 5);
      if (attempt >= _retries || wait > _longestWait) throw StateError(tr('Wikipedia was asked too often. Try again in a minute.'));
      // (a second more: the wait is given in whole seconds)
      for (var left = wait.inSeconds + 1; left > 0; left--) {
        if (cancel?.cancelled ?? false) throw const WebStopped();
        await _sleep(const Duration(seconds: 1));
      }
      if (cancel?.cancelled ?? false) throw const WebStopped();
    }
  }

  Future<Map> _ask(String language, Map<String, String> query, AiCancel? cancel) async {
    final url = Uri.https('$language.wikipedia.org', '/w/api.php', {
      'action': 'query',
      'format': 'json',
      'formatversion': '2',
      // (what a browser needs to be answered from another site, without cookies)
      if (kIsWeb) 'origin': '*',
      ...query,
    });
    final reply = await _patiently(url, cancel);
    if (reply.status != 200) throw StateError(tr('Wikipedia answered {status}.', {'status': reply.status}));
    try {
      final body = jsonDecode(reply.text) as Map;
      if (body['query'] case final Map found) return found;
      // (an answer with neither is one the search could not be made with)
      if (body['error'] == null) return const {};
    } on FormatException {
      // (said below)
    } on TypeError {
      // (said below)
    }
    throw StateError(tr('Wikipedia sent an answer that cannot be read.'));
  }

  @override
  Future<List<WebHit>> search(String words, {AiCancel? cancel}) => _search({_language(), 'en'}, words, cancel);

  @override
  Future<List<WebHit>> searchIn(String language, String words, {AiCancel? cancel}) => _search({language, _language(), 'en'}, words, cancel);

  Future<List<WebHit>> _search(Set<String> languages, String words, AiCancel? cancel) async {
    for (final language in languages) {
      final found = await _ask(language, {'list': 'search', 'srsearch': words, 'srlimit': '$maxWebHits'}, cancel);
      final list = found['search'];
      final hits = [
        if (list is List)
          for (final r in list.whereType<Map>())
            if (r['title'] case final String title when title.isNotEmpty)
              () {
                final snippet = _plain('${r['snippet'] ?? ''}');
                return WebHit(title: title, url: Uri(scheme: 'https', host: '$language.wikipedia.org', pathSegments: ['wiki', title.replaceAll(' ', '_')]), snippet: snippet, excerpt: snippet);
              }(),
      ];
      if (hits.isNotEmpty) return hits.take(maxWebHits).toList();
    }
    return const [];
  }

  @override
  Future<WebPage> read(WebHit hit, {AiCancel? cancel}) async {
    final host = hit.url.host;
    final language = host.endsWith('.wikipedia.org') ? host.substring(0, host.length - '.wikipedia.org'.length) : '';
    if (RegExp(r'^[a-z][a-z-]{1,15}$').hasMatch(language)) {
      try {
        final found = await _ask(language, {'prop': 'extracts', 'explaintext': '1', 'redirects': '1', 'titles': hit.title}, cancel);
        final pages = found['pages'];
        final extract = pages is List && pages.isNotEmpty && pages.first is Map ? (pages.first as Map)['extract'] : null;
        if (extract is String && extract.trim().isNotEmpty) {
          final text = extract.trim();
          return WebPage(hit, text.length > maxPageText ? text.substring(0, maxPageText) : text, _now());
        }
      } catch (_) {
        if (hit.excerpt.trim().isEmpty || (cancel?.cancelled ?? false)) rethrow;
      }
    }
    if (hit.excerpt.trim().isEmpty) throw StateError(tr('The page has no text that can be read.'));
    return WebPage(hit, hit.excerpt, _now(), excerptOnly: true);
  }

  /// A snippet without the markup of the search.
  static String _plain(String html) => html
      .replaceAll(RegExp(r'<[^>]*>'), '')
      .replaceAllMapped(RegExp(r'&#(x[0-9a-fA-F]{1,6}|\d{1,7});'), (m) {
        final n = m[1]!.startsWith('x') ? int.parse(m[1]!.substring(1), radix: 16) : int.parse(m[1]!);
        return n > 0 && n <= 0x10ffff ? String.fromCharCode(n) : '';
      })
      .replaceAll('&quot;', '"')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .trim();
}
