// The app's own web search against the real services. Run by hand, never on CI:
//
//   flutter test --no-pub tool/web_search_check/live_test.dart
//
// Wikipedia and the reading of pages need nothing. A service is searched for real when its key is in the environment
// (OPENROUTER_API_KEY, OPENAI_API_KEY, OLLAMA_API_KEY, GROQ_API_KEY; the model by OPENROUTER_MODEL and OPENAI_MODEL); a search may cost a few cents.
// Without a key, a made-up one is sent: it shows that the address is right and that the refusal is said in words.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/openai_provider.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/sync/caldav_service.dart';
import 'package:notes/web_search/page_text.dart';
import 'package:notes/web_search/service_search.dart';
import 'package:notes/web_search/web_fetch.dart';
import 'package:notes/web_search/web_search.dart';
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

/// The app's request: to Wikipedia as the app makes it, to other sites under a name that says nothing of the app.
Future<WebReply> _get(Uri url, {required Map<String, String> headers, required int maxBytes, AiCancel? cancel}) async {
  // (about ten requests a minute are answered: not more are made, but for the check of that limit)
  if (_paced && url.host.endsWith('.wikipedia.org')) await Future<void>.delayed(const Duration(milliseconds: 6500));
  final watch = Stopwatch()..start();
  final reply = await webGet(url, headers: {...headers, if (!url.host.endsWith('.wikipedia.org')) 'User-Agent': 'Mozilla/5.0 (compatible; search-check)'}, maxBytes: maxBytes, cancel: cancel);
  _say('    ${reply.status} ${url.host}${url.path} ${reply.bytes.length} bytes, ${watch.elapsedMilliseconds} ms${reply.retryAfter == null ? '' : ', asks to wait ${reply.retryAfter!.inSeconds} s'}');
  return reply;
}

var _paced = true;

// ignore: avoid_print
void _say(String s) => print(s);
String _start(String s, [int most = 140]) => (s.length > most ? '${s.substring(0, most)}...' : s).replaceAll('\n', ' / ');

void _show(List<WebHit> hits) {
  for (final h in hits) {
    _say('  - ${h.title} | ${h.url} | ${_start(h.snippet, 90)}');
  }
}

void main() {
  for (final (language, words) in [
    ('en', 'photosynthesis light reactions'),
    ('de', 'Satz von Bayes'),
    ('fr', 'théorème de Pythagore'),
    ('it', 'C++ & "puntatori"'),
    ('de', 'Bernoulli equation incompressible flow derivation streamline'),
    ('en', 'qzxvkw jjqpfh wwzzkq'),
  ]) {
    test('Wikipedia ($language): $words', () async {
      final wiki = WikipediaSearch(get: _get, language: () => language);
      final hits = await wiki.search(words);
      _say('${hits.length} results');
      _show(hits);
      if (words.startsWith('qz')) return expect(hits, isEmpty);
      expect(hits, isNotEmpty);
      expect(hits.any((h) => RegExp(r'<|&\w+;').hasMatch(h.snippet)), isFalse, reason: 'markup left in a snippet');
      final page = await wiki.read(hits.first);
      _say('  read: ${page.text.length} characters, excerpt only: ${page.excerptOnly}: ${_start(page.text)}');
      expect(page.excerptOnly, isFalse);
    });
  }

  test('Wikipedia, asked too often: the app waits and gets its answer', () async {
    _paced = false;
    addTearDown(() => _paced = true);
    final url = Uri.https('en.wikipedia.org', '/w/api.php', {'action': 'query', 'format': 'json', 'list': 'search', 'srsearch': 'osmosis', 'srlimit': '1'});
    Duration? wait;
    for (var i = 0; i < 15 && wait == null; i++) {
      wait = (await _get(url, headers: const {}, maxBytes: maxWebBytes)).retryAfter;
    }
    if (wait == null) return _say('  no limit was met');
    // (the last seconds of the wait are left to the app)
    if (wait.inSeconds > 10) await Future<void>.delayed(wait - const Duration(seconds: 10));
    final watch = Stopwatch()..start();
    final hits = await WikipediaSearch(get: _get, language: () => 'en').search('osmosis');
    _say('  ${hits.length} results after ${watch.elapsed.inSeconds} s');
    expect(hits, isNotEmpty);
  }, timeout: const Timeout(Duration(minutes: 3)));

  for (final address in [
    'https://docs.python.org/3/tutorial/classes.html',
    'https://developer.mozilla.org/en-US/docs/Web/HTTP/Overview',
    'http://www.gutenberg.org/files/11/11-0.txt',
    'https://plato.stanford.edu/entries/kant-moral/',
    'https://www.britannica.com/science/photosynthesis',
    'https://arxiv.org/abs/1706.03762',
    'https://stackoverflow.com/questions/231767/what-does-the-yield-keyword-do-in-python',
    'https://openstax.org/books/biology-2e/pages/8-1-overview-of-photosynthesis',
  ]) {
    test('Page: $address', () async {
      try {
        final page = await readWebPage(WebHit(title: 't', url: Uri.parse(address)), get: _get);
        _say('  read: ${page.text.length} characters: ${_start(page.text, 200)}');
      } catch (e) {
        // (a site may refuse; the app then takes the excerpt of the search)
        _say('  not read: $e');
      }
    });
  }

  for (final (kind, base, key, model) in [
    (SearchHost.openRouter, 'https://openrouter.ai/api/v1', 'OPENROUTER_API_KEY', Platform.environment['OPENROUTER_MODEL'] ?? 'openai/gpt-4o-mini'),
    (SearchHost.openAi, 'https://api.openai.com/v1', 'OPENAI_API_KEY', Platform.environment['OPENAI_MODEL'] ?? 'gpt-4o-mini'),
    (SearchHost.ollama, 'https://ollama.com/v1', 'OLLAMA_API_KEY', 'gpt-oss:20b'),
    (SearchHost.groq, 'https://api.groq.com/openai/v1', 'GROQ_API_KEY', 'openai/gpt-oss-120b'),
  ]) {
    final own = Platform.environment[key] ?? '';
    test('${kind.name}, ${own.isEmpty ? 'without a key' : 'with a key'}', () async {
      final provider = OpenAiProvider(secret: _Secret());
      await provider.save(OpenAiConfig(baseUrl: base, model: model), own.isEmpty ? 'not-a-key' : own);
      final search = ServiceSearch.of(provider, fallback: WikipediaSearch(get: _get, language: () => 'en'), get: _get)!;
      expect(search.kind, kind);
      if (own.isEmpty) {
        try {
          _show(await search.search('photosynthesis light reactions'));
          fail('a made-up key was taken');
        } on TestFailure {
          rethrow;
        } catch (e) {
          _say('  refused (${e.runtimeType}): $e');
        }
        return;
      }
      final watch = Stopwatch()..start();
      final hits = await search.search('photosynthesis light reactions');
      _say('${hits.length} results in ${watch.elapsedMilliseconds} ms');
      _show(hits);
      expect(hits, isNotEmpty);
      var read = 0;
      for (final h in hits.take(3)) {
        try {
          final page = await search.read(h);
          read++;
          _say('  read: ${page.text.length} characters, excerpt only: ${page.excerptOnly}: ${_start(page.text)}');
        } catch (e) {
          _say('  not read: $e'); // (some sites refuse; the app takes the next one)
        }
      }
      expect(read, greaterThan(0));
    }, timeout: const Timeout(Duration(minutes: 3)));
  }
}
