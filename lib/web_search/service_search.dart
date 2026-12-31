/// The web search of the person's own AI service, where it has one. Which service it is goes by the host of the profile in use and
/// by nothing else: an unknown host is never sent a search. The request is one of its own, with a fixed instruction and the approved
/// words: no note, no history, no title, no tool but the search.
library;

import 'dart:convert';

import '../ai/ai_texts.dart';
import '../ai/openai_provider.dart';
import '../ai/text_provider.dart' show AiCancel;
import '../l10n/language.dart';
import '../util/public_host.dart';
import 'page_text.dart';
import 'web_fetch.dart';
import 'web_search.dart';

enum SearchHost {
  /// openrouter.ai: chat completions with its `web` plugin (it searches once, whatever the model would do), engine exa (a known
  /// price, any model).
  openRouter,

  /// api.openai.com: the Responses API with the `web_search` tool, at most one call of it.
  openAi,

  /// ollama.com: `/api/web_search` with the same key. A local Ollama has none.
  ollama,

  /// api.groq.com: the `browser_search` tool its gpt-oss models have. The search is always asked of the smaller one, whatever model
  /// the chat uses: the others cannot search, and the limits of the chat's own model are left alone.
  groq;

  static SearchHost? of(String host) => switch (host.toLowerCase()) {
        'openrouter.ai' => openRouter,
        'api.openai.com' => openAi,
        'ollama.com' => ollama,
        'api.groq.com' => groq,
        _ => null,
      };
}

class ServiceSearch implements WebSearchWithFallback {
  static const groqSearchModel = 'openai/gpt-oss-20b';

  final OpenAiProvider _provider;
  final SearchHost kind;
  final WebGet _get;
  final HostResolver? _lookup;
  final DateTime Function() _now;

  /// The profile and model the person was told of.
  final String _profile, _model;

  @override
  final String name;

  @override
  final WebSearch fallback;

  ServiceSearch._(this._provider, this.kind, this.fallback, this._get, this._lookup, this._now)
      : name = _provider.destination,
        _profile = _provider.activeProfile.id,
        _model = _provider.config.model;

  /// The search of [provider] as it is set up now; null when it has none.
  static ServiceSearch? of(OpenAiProvider provider, {required WebSearch fallback, WebGet get = webGet, HostResolver? lookup, DateTime Function() now = DateTime.now}) {
    final kind = SearchHost.of(provider.config.chatUrl.host);
    if (kind == null || !provider.config.complete || !provider.hasKey || !OpenAiConfig.isAllowedUrl(provider.config.chatUrl)) return null;
    return ServiceSearch._(provider, kind, fallback, get, lookup, now);
  }

  /// Ollama names no price for its search.
  @override
  bool get costs => kind != SearchHost.ollama;

  @override
  Future<WebPage> read(WebHit hit, {AiCancel? cancel}) => readWebPage(hit, get: _get, lookup: _lookup, cancel: cancel, now: _now);

  @override
  Future<List<WebHit>> search(String words, {AiCancel? cancel}) async {
    // (the words go to the service the card named, or not at all)
    final chat = _provider.config.chatUrl;
    if (_provider.activeProfile.id != _profile || SearchHost.of(chat.host) != kind) {
      throw StateError(tr('The AI service was changed. Nothing was searched.'));
    }
    final instruction = AiTexts.webSearchRequest.fill();
    var base = chat.toString();
    if (base.endsWith('/chat/completions')) base = base.substring(0, base.length - '/chat/completions'.length);
    final (url, body) = switch (kind) {
      SearchHost.openRouter => (
          chat,
          {
            'model': _model,
            'plugins': [
              {'id': 'web', 'engine': 'exa', 'max_results': maxWebHits},
            ],
            'messages': [
              {'role': 'system', 'content': instruction},
              {'role': 'user', 'content': words},
            ],
            'max_tokens': 1000,
          }
        ),
      SearchHost.openAi => (
          Uri.parse('$base/responses'),
          {
            'model': _model,
            'instructions': instruction,
            'input': words,
            'tools': [
              {'type': 'web_search'},
            ],
            'tool_choice': 'required',
            'max_tool_calls': 1,
            'include': ['web_search_call.action.sources'],
            'store': false,
          }
        ),
      SearchHost.groq => (
          chat,
          {
            'model': groqSearchModel,
            'messages': [
              {'role': 'system', 'content': instruction},
              {'role': 'user', 'content': words},
            ],
            'tools': [
              {'type': 'browser_search'},
            ],
            'tool_choice': 'required',
            'reasoning_effort': 'low',
            'max_completion_tokens': 1500,
          }
        ),
      SearchHost.ollama => (Uri.https(chat.host, '/api/web_search'), {'query': words, 'max_results': maxWebHits}),
    };
    final said = await _provider.postJson(url, body, profile: _profile, cancel: cancel);
    if (cancel?.cancelled ?? false) throw const WebStopped();
    final Map json;
    try {
      json = jsonDecode(said) as Map;
    } catch (_) {
      throw StateError(tr('{name} sent an answer that cannot be read.', {'name': name}));
    }
    final error = json['error'];
    if (error != null) {
      final detail = '${error is Map ? error['message'] : error}';
      throw StateError(tr('{name} could not search: {detail}', {'name': name, 'detail': detail.length > 300 ? '${detail.substring(0, 300)}...' : detail}));
    }
    final hits = <WebHit>[];
    final seen = <Uri>{};
    void add(Object? address, Object? title, Object? content) {
      final url = webAddress(address);
      if (url == null || hits.length >= maxWebHits || !seen.add(url)) return;
      var excerpt = content is String ? content.trim() : '';
      if (excerpt.length > 4000) excerpt = excerpt.substring(0, 4000);
      final named = title is String ? title.trim() : '';
      hits.add(WebHit(
          title: named.isEmpty ? '${url.host}${url.path == '/' ? '' : url.path}' : named,
          url: url,
          snippet: excerpt.length > 300 ? '${excerpt.substring(0, 300)}...' : excerpt,
          excerpt: excerpt));
    }

    Iterable<Map> maps(Object? list) => list is List ? list.whereType<Map>() : const [];
    var understood = false;
    switch (kind) {
      case SearchHost.openRouter:
        for (final choice in maps(json['choices'])) {
          final message = choice['message'];
          if (message is! Map) continue;
          understood = true;
          for (final a in maps(message['annotations'])) {
            final cited = a['url_citation'];
            if (cited is Map) add(cited['url'], cited['title'], cited['content']);
          }
        }
      case SearchHost.openAi:
        final output = maps(json['output']).toList();
        understood = json['output'] is List;
        // (what it cites first: those have titles; then what it looked at besides. A feed like "oai-weather" is no page: it has no
        // address)
        for (final item in output) {
          for (final part in maps(item['content'])) {
            for (final a in maps(part['annotations'])) {
              if (a['type'] == 'url_citation') add(a['url'], a['title'], null);
            }
          }
        }
        for (final item in output) {
          final action = item['action'];
          if (item['type'] == 'web_search_call' && action is Map) {
            for (final s in maps(action['sources'])) {
              add(s['url'], s['title'], null);
            }
          }
        }
      case SearchHost.groq:
        for (final choice in maps(json['choices'])) {
          final message = choice['message'];
          if (message is! Map) continue;
          understood = true;
          final tools = maps(message['executed_tools']).toList();
          // (it may open a page it found: what it read there is the excerpt, for a page the app itself cannot open)
          final read = <Uri, String>{};
          for (final t in tools) {
            final page = RegExp(r'^L1: URL: (\S+)\n([\s\S]*)$', multiLine: false).firstMatch('${t['output'] ?? ''}'.trimLeft().replaceFirst(RegExp(r'^L0:[^\n]*\n'), ''));
            final url = page == null ? null : webAddress(page[1]);
            if (url != null) read[url] = page![2]!.replaceAll(RegExp(r'^L\d+: ?', multiLine: true), '').trim();
          }
          for (final t in tools) {
            final found = t['search_results'];
            if (found is! Map) continue;
            for (final r in maps(found['results'])) {
              final own = '${r['content'] ?? ''}'.trim();
              add(r['url'], r['title'], own.isNotEmpty ? own : read[webAddress(r['url'])]);
            }
          }
        }
      case SearchHost.ollama:
        understood = json['results'] is List;
        for (final r in maps(json['results'])) {
          add(r['url'], r['title'], r['content']);
        }
    }
    if (!understood) throw StateError(tr('{name} sent an answer that cannot be read.', {'name': name}));
    return hits;
  }
}
