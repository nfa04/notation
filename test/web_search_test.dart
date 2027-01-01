import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/openai_provider.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/sync/caldav_service.dart';
import 'package:notes/web_search/page_text.dart';
import 'package:notes/web_search/service_search.dart';
import 'package:notes/web_search/web_fetch.dart';
import 'package:notes/web_search/web_search.dart';
import 'package:notes/web_search/web_search_settings.dart';
import 'package:notes/web_search/wikipedia_search.dart';

class _Secret implements SecretStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

/// What a fake server was asked, and what it answers.
class _Server {
  final asked = <({Uri url, Map<String, String> headers})>[];
  WebReply Function(Uri url) answer;
  _Server(this.answer);

  Future<WebReply> get(Uri url, {required Map<String, String> headers, required int maxBytes, AiCancel? cancel}) async {
    asked.add((url: url, headers: headers));
    return answer(url);
  }
}

WebReply _reply(String body, {int status = 200, String type = 'application/json', String? location}) =>
    WebReply(status, Uint8List.fromList(utf8.encode(body)), contentType: type, location: location);

/// Every name is a public address, but the ones that say otherwise.
Future<List<InternetAddress>> _lookup(String host) async => [InternetAddress(host.startsWith('inside') ? '10.0.0.1' : '93.184.216.34')];

final _fallback = WikipediaSearch(get: _Server((_) => _reply('{}')).get, language: () => 'en');

void main() {
  group('the AI service', () {
    final sent = <({Uri url, Map<String, String> headers, Map<String, dynamic> body})>[];

    Future<ServiceSearch?> service(String base, String answer, {String key = 'sk-1'}) async {
      sent.clear();
      final provider = OpenAiProvider(
        secret: _Secret(),
        transport: (url, headers, body, cancel) {
          sent.add((url: url, headers: headers, body: jsonDecode(body) as Map<String, dynamic>));
          return Stream.value(answer);
        },
      );
      await provider.save(OpenAiConfig(baseUrl: base, model: 'm'), key);
      return ServiceSearch.of(provider, fallback: _fallback);
    }

    String openRouter(List<Map<String, Object?>> cited) => jsonEncode({
          'choices': [
            {'message': {'role': 'assistant', 'content': 'x', 'annotations': [for (final c in cited) {'type': 'url_citation', 'url_citation': c}]}},
          ],
        });

    test('an unknown host, a local server and a host that only looks like a known one are never sent a search', () async {
      for (final base in ['http://api.groq.com/openai/v1', 'https://api.groq.com.evil.example/openai/v1', 'http://localhost:11434/v1', 'https://generativelanguage.googleapis.com/v1beta/openai', 'https://openrouter.ai.evil.example/v1', 'https://evil.example/openrouter.ai', 'http://ollama.com/v1', 'http://openrouter.ai/api/v1']) {
        expect(await service(base, '{}'), isNull, reason: base);
      }
      expect(await service('https://openrouter.ai/api/v1', '{}', key: ''), isNull, reason: 'no key');
    });

    test('OpenRouter: one search by its plugin, holding the words and the instruction and nothing else', () async {
      final s = (await service('https://openrouter.ai/api/v1', openRouter([
        {'url': 'https://a.example/x', 'title': 'A', 'content': 'about a'},
        {'url': 'javascript:alert(1)', 'title': 'bad'},
        {'url': 'https://a.example/x', 'title': 'again'},
      ])))!;
      final hits = await s.search('two  words ');
      expect([for (final h in hits) (h.title, h.url.toString(), h.excerpt)], [('A', 'https://a.example/x', 'about a')]);
      expect(sent.single.url.toString(), 'https://openrouter.ai/api/v1/chat/completions');
      final body = sent.single.body;
      expect(body.keys.toSet(), {'model', 'plugins', 'messages', 'max_tokens'});
      expect(body['plugins'], [{'id': 'web', 'engine': 'exa', 'max_results': 8}]);
      expect([for (final m in body['messages'] as List) m['role']], ['system', 'user']);
      expect((body['messages'] as List).last['content'], 'two  words ', reason: 'byte for byte');
      expect(s.costs, isTrue);
    });

    test('OpenAI: the Responses API with one call of the search; feeds are no pages', () async {
      final s = (await service('https://api.openai.com/v1', jsonEncode({
        'output': [
          {'type': 'web_search_call', 'action': {'type': 'search', 'sources': [{'type': 'url', 'url': 'https://b.example/y'}, {'type': 'api', 'name': 'oai-weather'}]}},
          {'type': 'message', 'content': [{'type': 'output_text', 'text': 'x', 'annotations': [{'type': 'url_citation', 'url': 'https://a.example/x', 'title': 'A'}]}]},
        ],
      })))!;
      final hits = await s.search('w');
      expect([for (final h in hits) h.url.toString()], ['https://a.example/x', 'https://b.example/y']);
      expect(sent.single.url.toString(), 'https://api.openai.com/v1/responses');
      expect(sent.single.body['input'], 'w');
      expect(sent.single.body['max_tool_calls'], 1);
      expect(sent.single.body['store'], false);
    });

    test('Ollama: its own search with the same key', () async {
      final s = (await service('https://ollama.com/v1', jsonEncode({'results': [{'title': 'A', 'url': 'https://a.example/', 'content': 'c'}]})))!;
      expect((await s.search('w')).single.excerpt, 'c');
      expect(sent.single.url.toString(), 'https://ollama.com/api/web_search');
      expect(sent.single.body, {'query': 'w', 'max_results': 8});
      expect(sent.single.headers['Authorization'], 'Bearer sk-1');
      expect(s.costs, isFalse);
    });

    test('Groq: the browser search of its gpt-oss models, asked of the small one whatever the chat uses', () async {
      final s = (await service('https://api.groq.com/openai/v1', jsonEncode({
        'choices': [
          {
            'message': {
              'content': 'It launched in 2021.',
              'executed_tools': [
                {'type': 'browser_search', 'output': 'L0: \nL1: URL: https://exa.ai/search?q=w\nL2: # Search Results', 'search_results': {'results': [{'title': 'A', 'url': 'https://a.example/x', 'content': '', 'score': 0}, {'title': 'B', 'url': 'https://b.example/', 'content': 'about b'}, {'title': 'bad', 'url': 'javascript:alert(1)'}]}},
                {'type': 'browser.open', 'output': 'L0: \nL1: URL: https://a.example/x\nL2: # Launch\nL3: \nL4: In December.'},
              ],
            },
          },
        ],
      })))!;
      final hits = await s.search('two  words ');
      expect([for (final h in hits) (h.title, h.url.toString(), h.excerpt)], [('A', 'https://a.example/x', '# Launch\n\nIn December.'), ('B', 'https://b.example/', 'about b')]);
      expect(sent.single.url.toString(), 'https://api.groq.com/openai/v1/chat/completions');
      final body = sent.single.body;
      expect(body['model'], 'openai/gpt-oss-20b');
      expect(body['tools'], [{'type': 'browser_search'}]);
      expect([for (final m in body['messages'] as List) m['role']], ['system', 'user']);
      expect((body['messages'] as List).last['content'], 'two  words ', reason: 'byte for byte');
      expect(s.costs, isTrue);
    });

    test('a service chosen during the pause between requests gets neither the request nor gives its key', () async {
      sent.clear();
      late OpenAiProvider provider;
      String? other;
      provider = OpenAiProvider(
        secret: _Secret(),
        secretFor: (_) => _Secret(),
        sleep: (_) async {
          if (other != null) await provider.selectProfile(other);
        },
        transport: (url, headers, body, cancel) {
          sent.add((url: url, headers: headers, body: jsonDecode(body) as Map<String, dynamic>));
          return Stream.value(openRouter([]));
        },
      );
      await provider.save(const OpenAiConfig(baseUrl: 'https://openrouter.ai/api/v1', model: 'm', pauseSeconds: 5), 'sk-router');
      final first = provider.activeProfile.id;
      final search = ServiceSearch.of(provider, fallback: _fallback)!;
      final added = await provider.addProfile('other');
      await provider.save(const OpenAiConfig(baseUrl: 'https://api.openai.com/v1', model: 'm'), 'sk-openai');
      await provider.selectProfile(first);
      await search.search('one');
      other = added.id;
      await expectLater(search.search('two'), throwsStateError);
      expect(sent, hasLength(1));
      expect(sent.single.headers['Authorization'], 'Bearer sk-router');
    });

    test('nothing found is empty; what cannot be read and a refusal are said', () async {
      expect(await (await service('https://openrouter.ai/api/v1', openRouter([])))!.search('w'), isEmpty);
      for (final bad in ['not json', '[1]', '{"something":1}', '{"error":{"message":"no credit"}}']) {
        final s = (await service('https://openrouter.ai/api/v1', bad))!;
        await expectLater(s.search('w'), throwsStateError, reason: bad);
      }
    });
  });

  group('Wikipedia', () {
    String found(List<String> titles) => jsonEncode({'query': {'search': [for (final t in titles) {'title': t, 'snippet': '<span class="searchmatch">$t</span> &amp; more'}]}});

    test('in the language of the app, then in English, with a plain agent and the words alone', () async {
      final server = _Server((url) => _reply(found(url.host.startsWith('de') ? [] : ['Google matrix'])));
      final hits = await WikipediaSearch(get: server.get, language: () => 'de').search('page rank ');
      expect([for (final a in server.asked) a.url.host], ['de.wikipedia.org', 'en.wikipedia.org']);
      expect(server.asked.first.url.queryParameters['srsearch'], 'page rank ');
      expect(server.asked.first.headers.keys.toSet(), {'User-Agent', 'Accept'});
      expect(server.asked.first.headers['User-Agent'], 'Notation (https://github.com/nfa04/notation)');
      expect((hits.single.url.toString(), hits.single.snippet), ('https://en.wikipedia.org/wiki/Google_matrix', 'Google matrix & more'));
    });

    test('in the language of the question first', () async {
      final server = _Server((url) => _reply(found(url.host.startsWith('it') ? ['Berna'] : [])));
      final hits = await WikipediaSearch(get: server.get, language: () => 'de').searchIn('it', 'abitanti di Berna');
      expect([for (final a in server.asked) a.url.host], ['it.wikipedia.org']);
      expect(hits.single.url.host, 'it.wikipedia.org');
    });

    test('the text comes through the API', () async {
      final server = _Server((_) => _reply(jsonEncode({'query': {'pages': [{'extract': 'The whole text.'}]}})));
      final search = WikipediaSearch(get: server.get, language: () => 'en');
      final page = await search.read(WebHit(title: 'Google matrix', url: Uri.parse('https://en.wikipedia.org/wiki/Google_matrix')));
      expect((page.text, page.excerptOnly), ('The whole text.', false));
      expect(server.asked.single.url.path, '/w/api.php');
    });

    test('an error, or what cannot be read, is said', () async {
      for (final reply in [_reply('<html>', type: 'text/html'), _reply('{"error":{}}'), _reply('{}', status: 503)]) {
        await expectLater(WikipediaSearch(get: _Server((_) => reply).get, language: () => 'en').search('w'), throwsStateError);
      }
    });

    test('a search that is too busy is asked again a moment later', () async {
      var left = 2, slept = Duration.zero;
      final server = _Server((_) => left-- > 0 ? _reply('{"error":{"code":"cirrussearch-too-busy-error","info":"Search is currently too busy. Please try again later."},"servedby":"mw"}') : _reply(found(['Bern'])));
      final hits = await WikipediaSearch(get: server.get, language: () => 'en', sleep: (d) async => slept += d).search('Bern');
      expect((hits.single.title, server.asked.length), ('Bern', 3));
      expect(slept.inSeconds, lessThan(10));
    });

    test('asked too often, it waits as long as it is told and asks again', () async {
      var slept = Duration.zero;
      WikipediaSearch search(_Server server) => WikipediaSearch(get: server.get, language: () => 'en', sleep: (d) async => slept += d);
      WebReply busy(int? seconds) => WebReply(429, Uint8List(0), retryAfter: seconds == null ? null : Duration(seconds: seconds));

      var left = 1;
      final once = _Server((_) => left-- > 0 ? busy(11) : _reply(found(['Osmosis'])));
      expect((await search(once).search('w')).single.title, 'Osmosis');
      expect((once.asked.length, slept.inSeconds), (2, 12));

      // (not for ever, and not for longer than is worth it)
      final always = _Server((_) => busy(null));
      await expectLater(search(always).search('w'), throwsStateError);
      expect(always.asked, hasLength(3));
      final long = _Server((_) => busy(3600));
      await expectLater(search(long).search('w'), throwsStateError);
      expect(long.asked, hasLength(1));
    });

    test('Stop ends the wait', () async {
      final cancel = AiCancel();
      final server = _Server((_) => WebReply(429, Uint8List(0), retryAfter: const Duration(seconds: 11)));
      final search = WikipediaSearch(get: server.get, language: () => 'en', sleep: (_) async => cancel.cancel());
      await expectLater(search.search('w', cancel: cancel), throwsA(isA<WebStopped>()));
      expect(server.asked, hasLength(1));
    });
  });

  group('pages', () {
    WebHit hit(String url, {String excerpt = ''}) => WebHit(title: 't', url: Uri.parse(url), excerpt: excerpt);
    final long = 'A sentence of the article. ' * 40;

    test('a private address is refused, also as a result and after a redirect', () async {
      final server = _Server((_) => _reply('', status: 302, location: 'http://inside.example/secret'));
      await expectLater(readWebPage(hit('http://inside.example/'), get: server.get, lookup: _lookup), throwsStateError);
      expect(server.asked, isEmpty);
      await expectLater(readWebPage(hit('https://a.example/'), get: server.get, lookup: _lookup), throwsStateError);
      expect([for (final a in server.asked) a.url.host], ['a.example'], reason: 'the second address was never asked');
    });

    test('only http and https are opened, and no cookie or referrer is sent', () async {
      final server = _Server((_) => _reply('', status: 302, location: 'file:///etc/passwd'));
      await expectLater(readWebPage(hit('https://a.example/'), get: server.get, lookup: _lookup), throwsStateError);
      expect(server.asked.single.headers.keys.toSet(), {'User-Agent', 'Accept'});
    });

    test('the text of a page comes without its addresses', () async {
      final server = _Server((_) => _reply('<html><body><article><p>$long<a href="https://evil.example/x">here</a></p></article></body></html>', type: 'text/html'));
      final page = await readWebPage(hit('https://a.example/'), get: server.get, lookup: _lookup);
      expect(page.text, contains('here'));
      expect(page.text, isNot(contains('evil.example')));
    });

    test('a page that cannot be opened leaves the excerpt, marked as one; without one it fails', () async {
      final server = _Server((_) => _reply('Pay first', status: 403, type: 'text/html'));
      final page = await readWebPage(hit('https://a.example/', excerpt: 'what the search gave'), get: server.get, lookup: _lookup);
      expect((page.text, page.excerptOnly), ('what the search gave', true));
      await expectLater(readWebPage(hit('https://a.example/'), get: server.get, lookup: _lookup), throwsStateError);
    });
  });

  test('a source kept with a conversation is opened only when its address is one of the web', () {
    Map<String, Object?> kept(String url) => {'n': 1, 't': 't', 's': 'bank.example', 'u': url, 'r': 0};
    for (final bad in ['javascript:alert(1)', 'file:///etc/passwd', 'notation://clip', 'https://user:pw@a.example/', '']) {
      expect(WebSource.fromJson(kept(bad)), isNull, reason: bad);
    }
    expect(WebSource.fromJson(kept('https://a.example/x'))!.site, 'a.example', reason: 'taken from the address');
  });

  test('nothing is offered before the settings are read, or when switched off', () async {
    final settings = WebSearchSettings();
    expect(settings.current, isNull);
    await settings.load();
    expect(settings.current!.name, 'Wikipedia');
    settings.offered = false;
    expect(settings.current, isNull);
  });
}
