import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../util/request_meter.dart';
import '../data/settings_repository.dart';
import '../sync/caldav_service.dart' show SecretStore;
import 'ai_prompt.dart';
import 'text_provider.dart';
import '../l10n/language.dart';
import '../util/user_message.dart';

/// Where a provider of the OpenAI kind is, and what it is asked for. The key is
/// not part of this: it lives in the platform keystore.
class OpenAiConfig {
  /// Up to and including the version, e.g. `https://api.openai.com/v1` or
  /// `http://localhost:11434/v1` (Ollama).
  final String baseUrl;
  final String model;

  /// The least time between the start of one request and the next, in seconds (0: none). For services that limit how many
  /// requests a minute may be made (the free plan of Gemini), where a long job such as the facts of many notes would otherwise be refused.
  final int pauseSeconds;

  /// How many requests of one long job (the facts of many notes, the questions of a quiz...) are sent at the same time. 1: one after the
  /// other. A service that allows many at once (OpenAI, OpenRouter) is much faster with 4 to 8; a server of your own may only have the
  /// memory for one.
  final int parallel;

  /// How much the model reads at once, in tokens (0: not known): from the service's model list, or typed by the person.
  final int contextTokens;

  const OpenAiConfig({this.baseUrl = defaultBaseUrl, this.model = '', this.pauseSeconds = 0, this.parallel = 1, this.contextTokens = 0});

  static const maxPauseSeconds = 600;
  static const maxParallel = 32;
  static const maxContextTokens = 10000000;

  /// [contextTokens] is what is known of the new [model]: the size of the old one does not stay with another model.
  OpenAiConfig withModel(String model, {int contextTokens = 0}) =>
      OpenAiConfig(baseUrl: baseUrl, model: model, pauseSeconds: pauseSeconds, parallel: parallel, contextTokens: model == this.model && this.contextTokens > 0 ? this.contextTokens : contextTokens);

  static const defaultBaseUrl = 'https://api.openai.com/v1';

  /// Whether [uri] may be contacted: `https` anywhere, or `http` only for loopback (`localhost`, `127.0.0.1`, `::1`).
  static bool isAllowedUrl(Uri uri) {
    if (uri.host.isEmpty) return false;
    if (uri.scheme == 'https') return true;
    if (uri.scheme != 'http') return false;
    final host = uri.host.toLowerCase();
    return host == 'localhost' || host == '127.0.0.1' || host == '[::1]' || host == '::1';
  }

  bool get complete => baseUrl.trim().isNotEmpty && model.trim().isNotEmpty;

  /// The address requests go to.
  Uri get chatUrl {
    var base = baseUrl.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    return Uri.parse(base.endsWith('/chat/completions') ? base : '$base/chat/completions');
  }

  String encode() => jsonEncode({'baseUrl': baseUrl, 'model': model, if (pauseSeconds > 0) 'pause': pauseSeconds, if (parallel > 1) 'parallel': parallel, if (contextTokens > 0) 'context': contextTokens});

  static OpenAiConfig decode(String? text) {
    try {
      final m = jsonDecode(text ?? '') as Map<String, dynamic>;
      return OpenAiConfig(
        baseUrl: m['baseUrl'] as String? ?? defaultBaseUrl,
        model: m['model'] as String? ?? '',
        pauseSeconds: ((m['pause'] as num?)?.toInt() ?? 0).clamp(0, maxPauseSeconds),
        parallel: ((m['parallel'] as num?)?.toInt() ?? 1).clamp(1, maxParallel),
        contextTokens: ((m['context'] as num?)?.toInt() ?? 0).clamp(0, maxContextTokens),
      );
    } catch (_) {
      return const OpenAiConfig();
    }
  }
}

/// One of the services the person has set up: a name to pick it by, and where it is and what it is asked for. The key is in the keystore
/// under the id.
class OpenAiProfile {
  final String id;
  final String name;
  final OpenAiConfig config;

  const OpenAiProfile(this.id, this.name, this.config);

  /// The name, or the host of the address when none was given.
  String get title {
    if (name.trim().isNotEmpty) return name.trim();
    final host = Uri.tryParse(config.baseUrl.trim())?.host ?? '';
    return host.isEmpty ? 'New provider' : host;
  }

  OpenAiProfile copyWith({String? name, OpenAiConfig? config}) => OpenAiProfile(id, name ?? this.name, config ?? this.config);

  Map<String, Object?> toJson() => {'id': id, 'name': name, ...jsonDecode(config.encode()) as Map<String, dynamic>};

  static OpenAiProfile? fromJson(Object? m) {
    if (m is! Map || m['id'] is! String) return null;
    return OpenAiProfile(m['id'] as String, m['name'] as String? ?? '', OpenAiConfig.decode(jsonEncode(m)));
  }
}

class _MemorySecret implements SecretStore {
  String? _v;
  @override
  Future<String?> read() async => _v;
  @override
  Future<void> write(String value) async => _v = value;
  @override
  Future<void> delete() async => _v = null;
}

/// Sends a request and gives the body of the answer as it arrives. Throws on an
/// answer that is not a success, with what the server said. Tests pass a fake.
typedef OpenAiTransport = Stream<String> Function(Uri url, Map<String, String> headers, String body, AiCancel? cancel);

/// Any service that speaks the OpenAI chat API (`/chat/completions`): OpenAI
/// itself, OpenRouter, Groq, or a server of your own such as Ollama, LM Studio or
/// vLLM. The text to summarize goes to the address set here and nowhere else.
class OpenAiProvider extends ChangeNotifier implements TextModelProvider, ContextSized, ToolCalling, VisionCapable, OffDevice, ParallelRequests {
  static const _configKey = 'ai_openai_config'; // before there were several: becomes the first profile
  static const _profilesKey = 'ai_openai_profiles';

  /// The id of the profile that was the only one before there were several (its key is [_secret]).
  static const firstProfileId = 'default';

  final SettingsRepository? _settings;
  final SecretStore _secret;
  final OpenAiTransport _send;
  final Future<void> Function(Duration) _sleep;
  final Future<String> Function(Uri url, Map<String, String> headers) _get;
  final SecretStore Function(String profileId) _secretFor;
  final Map<String, SecretStore> _secrets = {};

  /// [secretFor] gives the place of the key of any profile but the first (the keystore, in the app).
  /// [sleep] waits (it is told to wait and nothing else; tests pass one that does not take the time).
  OpenAiProvider({SettingsRepository? settings, required SecretStore secret, OpenAiTransport? transport, Future<void> Function(Duration)? sleep, Future<String> Function(Uri url, Map<String, String> headers)? get, SecretStore Function(String profileId)? secretFor})
      : _get = get ?? _dioGet,
        _secretFor = secretFor ?? ((_) => _MemorySecret()),
        _settings = settings,
        _secret = secret,
        _send = transport ?? _dioTransport,
        _sleep = sleep ?? Future.delayed;

  /// How often a request that the service turned away as too many (429) is tried again, and the longest wait that is worth it:
  /// a quota that comes back tomorrow is not waited for.
  static const _retries = 3;
  static const _longestWait = Duration(seconds: 90);

  // Requests start one after the other, at least the configured pause apart.
  Future<void> _gate = Future.value();
  DateTime? _lastStart;

  Future<void> _waitOurTurn(AiCancel? cancel) async {
    final before = _gate;
    final mine = Completer<void>();
    _gate = mine.future;
    try {
      await before;
      final pause = Duration(seconds: config.pauseSeconds);
      final last = _lastStart;
      if (last != null && pause > Duration.zero) {
        final wait = pause - DateTime.now().difference(last);
        if (wait > Duration.zero) await _waitCancellable(wait, cancel);
      }
      _lastStart = DateTime.now();
    } finally {
      mine.complete();
    }
  }

  /// Waits [wait], in pieces so that a stop is noticed.
  Future<void> _waitCancellable(Duration wait, AiCancel? cancel) async {
    var left = wait;
    while (left > Duration.zero && !(cancel?.cancelled ?? false)) {
      final step = left < const Duration(seconds: 1) ? left : const Duration(seconds: 1);
      await _sleep(step);
      left -= step;
    }
  }

  List<OpenAiProfile> _profiles = [const OpenAiProfile(firstProfileId, '', OpenAiConfig())];
  String _activeId = firstProfileId;
  final Map<String, String> _keys = {};
  final Set<String> _noVision = {};
  final Set<String> _thinking = {};

  /// Models that refuse to think "low" (Gemma at Google AI Studio takes no level at all), and those that refuse "none".
  final Set<String> _noEffort = {}, _noNone = {};

  /// Models that think at length even when asked for "low": they are asked for "none".
  final Set<String> _longThinkers = {};

  /// The models whose service says when an answer is at its end: one of theirs that stops without that was broken off on the way.
  final Set<String> _saysEnd = {};

  static bool _isCutOffReason(Object? reason) {
    if (reason is! String) return false;
    final r = reason.toLowerCase();
    return r == 'length' || r == 'max_tokens';
  }

  String get _modelStamp => '${config.baseUrl.trim()}|${config.model.trim()}';

  @override
  bool get supportsImages => config.complete && !_noVision.contains(_modelStamp);

  OpenAiProfile get _active => _profiles.firstWhere((p) => p.id == _activeId, orElse: () => _profiles.first);

  /// Every service that is set up, and the one that answers.
  List<OpenAiProfile> get profiles => List.unmodifiable(_profiles);
  OpenAiProfile get activeProfile => _active;

  /// The address, model and pause of the service that answers.
  OpenAiConfig get config => _active.config;
  String get _key => _keys[_active.id] ?? '';
  bool get hasKey => _key.isNotEmpty;
  bool profileHasKey(String id) => (_keys[id] ?? '').isNotEmpty;

  /// For the form: a key left empty there keeps this one.
  String get currentKey => _key;

  SecretStore _secretOf(String id) => id == firstProfileId ? _secret : _secrets.putIfAbsent(id, () => _secretFor(id));

  Future<void> load() async {
    _keys.clear();
    final saved = await _settings?.get(_profilesKey);
    final list = <OpenAiProfile>[];
    var active = '';
    try {
      final m = jsonDecode(saved ?? '') as Map<String, dynamic>;
      active = m['active'] as String? ?? '';
      for (final j in (m['profiles'] as List? ?? const [])) {
        final p = OpenAiProfile.fromJson(j);
        if (p != null && list.every((q) => q.id != p.id)) list.add(p);
      }
    } catch (_) {}
    if (list.isEmpty) {
      // what was saved before there were several
      list.add(OpenAiProfile(firstProfileId, '', OpenAiConfig.decode(await _settings?.get(_configKey))));
    }
    _profiles = list;
    _activeId = list.any((p) => p.id == active) ? active : list.first.id;
    for (final p in _profiles) {
      _keys[p.id] = await _secretOf(p.id).read() ?? '';
    }
    notifyListeners();
  }

  Future<void> _persist() => _settings?.set(_profilesKey, jsonEncode({'active': _activeId, 'profiles': [for (final p in _profiles) p.toJson()]})) ?? Future.value();

  Future<void> _writeKey(String id, String key) => key.isEmpty ? _secretOf(id).delete() : _secretOf(id).write(key);

  /// Saves the address and model, and the key (an empty one is deleted; many
  /// servers on your own machine need none), of the service that answers. [name] renames it.
  Future<void> save(OpenAiConfig config, String key, {String? name, String? id}) async {
    id ??= _active.id;
    if (_profiles.every((p) => p.id != id)) return;
    final clean = OpenAiConfig(baseUrl: config.baseUrl.trim(), model: config.model.trim(), pauseSeconds: config.pauseSeconds.clamp(0, OpenAiConfig.maxPauseSeconds), parallel: config.parallel.clamp(1, OpenAiConfig.maxParallel), contextTokens: config.contextTokens > 0 ? config.contextTokens.clamp(0, OpenAiConfig.maxContextTokens) : contextTokensOf(config.baseUrl, config.model));
    _profiles = [for (final p in _profiles) p.id == id ? p.copyWith(name: name?.trim(), config: clean) : p];
    _keys[id] = key.trim();
    _noVision.remove('${clean.baseUrl}|${clean.model}');
    _thinking.remove('${clean.baseUrl}|${clean.model}');
    _noEffort.remove('${clean.baseUrl}|${clean.model}');
    _noNone.remove('${clean.baseUrl}|${clean.model}');
    _longThinkers.remove('${clean.baseUrl}|${clean.model}');
    notifyListeners();
    await _persist();
    await _writeKey(id, _keys[id]!);
  }

  /// Makes [id] the service that answers.
  Future<void> selectProfile(String id) async {
    if (id == _activeId || _profiles.every((p) => p.id != id)) return;
    _activeId = id;
    notifyListeners();
    await _persist();
  }

  String keyOf(String id) => _keys[id] ?? '';

  /// A new, empty service, which answers from now on (it is filled in at once).
  /// (The one empty service that exists before anything is set up is filled in instead of being left empty beside the new one.)
  Future<OpenAiProfile> addProfile([String name = '']) async {
    final only = _profiles.length == 1 ? _profiles.first : null;
    if (only != null && only.name.isEmpty && only.config.model.isEmpty && !profileHasKey(only.id)) {
      _activeId = only.id;
      return only;
    }
    var id = 'p${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    while (_profiles.any((p) => p.id == id)) {
      id += 'x';
    }
    final profile = OpenAiProfile(id, name.trim(), const OpenAiConfig());
    _profiles = [..._profiles, profile];
    _keys[id] = '';
    _activeId = id;
    notifyListeners();
    await _persist();
    return profile;
  }

  /// Removes a service and its key. The last one is not removed but emptied.
  Future<void> removeProfile(String id) async {
    if (_profiles.every((p) => p.id != id)) return;
    await _writeKey(id, '');
    _keys.remove(id);
    if (_profiles.length == 1) {
      _profiles = [OpenAiProfile(id, '', const OpenAiConfig())];
      _keys[id] = '';
    } else {
      _profiles = [for (final p in _profiles) if (p.id != id) p];
      if (_activeId == id) _activeId = _profiles.first.id;
    }
    notifyListeners();
    await _persist();
  }

  List<String>? _models;
  String? _modelsFor; // the address and key the list was read with

  /// Every model the service offers (`GET <address>/models`), the last list kept until the address or key changes
  /// ([refresh]: ask again). Throws with what went wrong.
  Future<List<String>> listModels({bool refresh = false}) async {
    final stamp = '${config.baseUrl.trim()}|$_key';
    if (!refresh && _models != null && _modelsFor == stamp) return _models!;
    final ids = await listModelsAt(config.baseUrl, _key);
    _models = ids;
    _modelsFor = stamp;
    return ids;
  }

  /// What the model lists read so far said of how much each model reads (tokens), by address and model.
  final Map<(String, String), int> _sizes = {};

  /// The context size of [model] at [baseUrl], as a model list that was opened said it (0: not known).
  int contextTokensOf(String baseUrl, String model) => _sizes[(_baseOf(baseUrl), model.trim())] ?? 0;

  static String _baseOf(String baseUrl) {
    var base = baseUrl.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    return base.endsWith('/chat/completions') ? base.substring(0, base.length - '/chat/completions'.length) : base;
  }

  /// The names services give the size under: OpenRouter, Groq, Mistral and LM Studio, vLLM, Gemini.
  static const _sizeNames = ['context_length', 'context_window', 'max_context_length', 'max_model_len', 'inputTokenLimit', 'input_token_limit'];

  /// The smallest size [model]'s entry says (OpenRouter names the model's and the serving provider's, which may be less); 0: none.
  static int _sizeIn(Map model) {
    final top = model['top_provider'];
    final said = [for (final name in _sizeNames) model[name], if (top is Map) top['context_length']].whereType<num>().where((n) => n >= 1);
    return said.isEmpty ? 0 : said.map((n) => n.clamp(1, OpenAiConfig.maxContextTokens).toInt()).reduce(math.min);
  }

  /// The models of any address with any key (the form that is not saved yet).
  Future<List<String>> listModelsAt(String baseUrl, String key) async {
    final base = _baseOf(baseUrl);
    final url = Uri.parse('$base/models');
    if (!OpenAiConfig.isAllowedUrl(url)) {
      throw StateError('Refusing non-HTTPS remote OpenAI URL: $url');
    }
    final body = await _get(url, {
      'Accept': 'application/json',
      if (key.trim().isNotEmpty) 'Authorization': 'Bearer ${key.trim()}',
    });
    final json = jsonDecode(body);
    final list = json is Map ? (json['data'] ?? json['models']) : json;
    final ids = <String>{};
    for (final m in (list as List? ?? const [])) {
      if (m is String) ids.add(m);
      if (m is! Map || (m['id'] ?? m['name']) is! String) continue;
      final id = ((m['id'] ?? m['name']) as String).replaceFirst(RegExp(r'^models/'), '');
      ids.add(id);
      final size = _sizeIn(m);
      if (size > 0) {
        _sizes[(base, id)] = size;
      } else {
        _sizes.remove((base, id));
      }
    }
    return ids.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  /// Asks a short question with a form that is not saved (nothing is kept), and gives the answer; throws what went wrong.
  Future<String> tryOut(OpenAiConfig config, String key) async {
    final probe = OpenAiProvider(secret: _MemorySecret(), transport: _send, sleep: _sleep, get: _get);
    await probe.save(config, key);
    return probe.complete(const AiPrompt(system: 'Answer in one short sentence.', user: 'Say that the connection works.'), maxTokens: 30);
  }

  /// Switches to [model] and keeps everything else as it is.
  Future<void> selectModel(String model) =>
      save(config.withModel(model, contextTokens: contextTokensOf(config.baseUrl, model)), _key);

  static Future<String> _dioGet(Uri url, Map<String, String> headers) async {
    if (!OpenAiConfig.isAllowedUrl(url)) {
      throw StateError('Refusing non-HTTPS remote OpenAI URL: $url');
    }
    final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 20), receiveTimeout: const Duration(seconds: 30)));
    try {
      final r = await dio.getUri<String>(url, options: Options(headers: headers, responseType: ResponseType.plain, validateStatus: (_) => true));
      final status = r.statusCode ?? 0;
      if (status < 200 || status >= 300) throw AiServiceError(_explain(status, r.data ?? ''), status: status, retryAfter: status == 429 ? _retryAfter(r.headers.value('retry-after'), r.data ?? '') : null);
      return r.data ?? '';
    } on DioException catch (e) {
      throw StateError(tr('Could not reach {host}: {error}', {'host': url.host, 'error': e.message ?? e.error ?? e.type.name}));
    } finally {
      dio.close();
    }
  }

  /// Sends [body] to [url] on the server of the profile in use, with its key and by the same rules as a question, and gives the whole
  /// answer (the web search of a service; see `ServiceSearch`).
  Future<String> postJson(Uri url, Map<String, Object?> body, {required String profile, AiCancel? cancel}) async {
    await _waitOurTurn(cancel);
    if (cancel?.cancelled ?? false) return '';
    // (looked at after the pause, together with the key: nothing is waited for between this and the request, so the key of another
    // service chosen meanwhile cannot go to this address)
    if (_active.id != profile || url.host != config.chatUrl.host || !OpenAiConfig.isAllowedUrl(url)) {
      throw StateError(tr('The AI service was changed. Nothing was searched.'));
    }
    final headers = {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (_key.isNotEmpty) 'Authorization': 'Bearer $_key',
    };
    return (await _send(url, headers, jsonEncode(body), cancel).toList()).join();
  }

  @override
  bool get sendsOffDevice {
    final host = (Uri.tryParse(config.baseUrl.trim())?.host ?? '').toLowerCase();
    return !(host == 'localhost' || host == '::1' || host == '[::1]' || host.startsWith('127.'));
  }

  @override
  String get destination => _active.title;

  @override
  String get id => 'openai-compatible';

  @override
  String get label => 'OpenAI-compatible service';

  @override
  String get description =>
      'OpenAI, OpenRouter, Groq, or your own server (Ollama, LM Studio, vLLM...). The highlighted text is sent '
      'to the address you set below.';

  @override
  int get parallelRequests => config.parallel;

  /// Services of this kind take long texts (and charge by the token). With a known size: what is left after the room for the answer
  /// and the thinking, at a careful 3 characters a token (German and formulas take more tokens than English). Else about 12 000 tokens.
  @override
  int get contextChars {
    final tokens = config.contextTokens;
    if (tokens <= 0) return 48000;
    final int reserve = math.min(8192, tokens ~/ 4);
    return math.max(3500, (tokens - reserve) * 3);
  }

  @override
  ProviderState get state => config.complete ? ProviderState.ready : ProviderState.unavailable;

  @override
  String? get reason => config.complete ? null : 'Set the address and the model name below.';

  @override
  Future<void> prepare() async {}

  @override
  Future<String> complete(
    AiPrompt prompt, {
    int maxTokens = 256,
    void Function(String partial)? onPartial,
    AiCancel? cancel,
  }) async {
    return (await _complete(prompt, const [], maxTokens, onPartial, cancel)).text;
  }

  @override
  Future<AiToolReply> completeWithTools(
    AiPrompt prompt,
    List<AiToolSpec> tools, {
    int maxTokens = 256,
    void Function(String partial)? onPartial,
    AiCancel? cancel,
  }) =>
      _complete(prompt, tools, maxTokens, onPartial, cancel);

  static bool _hasImages(AiPrompt prompt) => prompt.images.isNotEmpty || prompt.history.any((t) => t.images.isNotEmpty);

  /// A refusal of the request itself (not of the key or the rate): with pictures attached, worth another try as text only.
  static bool _clientRefusal(_Refused e) =>
      const {400, 404, 413, 415, 422}.contains(e.status) || RegExp(r'\b(400|404|413|415|422)\b').hasMatch(e.message);

  static bool _isVisionRefusal(String message) =>
      RegExp(r'\b(image|images|image_url|vision|multimodal|media)\b|expected.*string|content.*string|invalid.*content|unsupported.*type', caseSensitive: false)
          .hasMatch(message);

  Future<AiToolReply> _complete(AiPrompt prompt, List<AiToolSpec> tools, int maxTokens, void Function(String)? onPartial, AiCancel? cancel) async {
    if (!config.complete) throw StateError(reason!);
    if (cancel?.cancelled ?? false) return const AiToolReply('');
    if (_hasImages(prompt) && _noVision.contains(_modelStamp)) {
      return _complete(prompt.withoutImages(), tools, maxTokens, onPartial, cancel); // text only
    }
    try {
      return await _paced(prompt, tools, 'max_tokens', maxTokens, onPartial, cancel);
    } on _Refused catch (e) {
      // newer OpenAI models want another name for the limit
      if (e.message.contains('max_completion_tokens')) {
        try {
          return await _paced(prompt, tools, 'max_completion_tokens', maxTokens, onPartial, cancel);
        } on _Refused catch (e2) {
          if (tools.isNotEmpty && RegExp(r'\b(tools?|functions?)\b', caseSensitive: false).hasMatch(e2.message) && e2.message.contains('400')) {
            throw ToolsNotSupported(e2.message);
          }
          if (_hasImages(prompt) && _clientRefusal(e2)) {
            if (_isVisionRefusal(e2.message)) {
              _noVision.add(_modelStamp);
              notifyListeners();
            }
            return _complete(prompt.withoutImages(), tools, maxTokens, onPartial, cancel);
          }
          throw AiServiceError(e2.message, status: e2.status, retryAfter: e2.retryAfter);
        }
      }
      // (a model that cannot take tools says so: the caller then asks for the calls as text instead)
      if (tools.isNotEmpty && RegExp(r'\b(tools?|functions?)\b', caseSensitive: false).hasMatch(e.message) && e.message.contains('400')) {
        throw ToolsNotSupported(e.message);
      }
      if (_hasImages(prompt) && _clientRefusal(e)) {
        if (_isVisionRefusal(e.message)) {
          _noVision.add(_modelStamp);
          notifyListeners();
        }
        return _complete(prompt.withoutImages(), tools, maxTokens, onPartial, cancel);
      }
      throw AiServiceError(e.message, status: e.status, retryAfter: e.retryAfter);
    }
  }

  /// [_ask] after the pause that is set, and again (after what the service says to wait, or a growing wait) when it answers 429.
  Future<AiToolReply> _paced(AiPrompt prompt, List<AiToolSpec> tools, String limitName, int maxTokens, void Function(String)? onPartial, AiCancel? cancel) async {
    for (var attempt = 0;; attempt++) {
      await _waitOurTurn(cancel);
      if (cancel?.cancelled ?? false) return const AiToolReply('');
      try {
        return await _ask(prompt, tools, limitName, maxTokens, onPartial, cancel);
      } on _Refused catch (e) {
        final asked = e.asked;
        if (asked != null && e.status == 400 && _refusesEffort(e.message, asked.gemini)) {
          (asked.effort == 'none' ? _noNone : _noEffort).add(asked.stamp);
          attempt--; // asked again without it: not one of the tries after a 429
          continue;
        }
        if (e.status != 429 || attempt >= _retries) rethrow;
        final wait = e.retryAfter ?? Duration(seconds: 5 << attempt); // 5, 10, 20 s when the service does not say
        if (wait > _longestWait) rethrow;
        await _waitCancellable(wait + const Duration(milliseconds: 500), cancel);
        if (cancel?.cancelled ?? false) return const AiToolReply('');
      }
    }
  }

  /// Whether a 400 is about the thinking level that was sent. Gemini names it; other services are many and word it in their own ways.
  static bool _refusesEffort(String message, bool gemini) => gemini
      ? RegExp(r'thinking.?(level|budget)|reasoning.?effort', caseSensitive: false).hasMatch(message)
      : RegExp(r'reasoning|effort|think(ing)?\b', caseSensitive: false).hasMatch(message) && !message.contains('max_completion_tokens');

  // Google AI Studio: Gemini thinks before it answers (unseen, and nothing comes meanwhile), so it is asked to think little
  bool get _gemini => config.chatUrl.host == 'generativelanguage.googleapis.com';

  /// The `reasoning_effort` that goes with [prompt]; null: none is sent. Other than to Gemini, only to a model that was seen thinking,
  /// for an answer thinking adds little to: "low", or "none" for a model that thinks at length in spite of it; the other of the two
  /// where one is refused, and nothing where both are.
  String? _effortFor(AiPrompt prompt) {
    final low = _noEffort.contains(_modelStamp) ? null : 'low';
    if (_gemini) return low;
    if (!prompt.noThinking || !_thinking.contains(_modelStamp)) return null;
    final none = _noNone.contains(_modelStamp) ? null : 'none';
    return _longThinkers.contains(_modelStamp) ? none ?? low : low ?? none;
  }

  /// What Gemini may think on top of the answer: its thinking counts against the
  /// limit, and without room for it answers are cut short or empty.
  static const _geminiThinking = 2048;

  /// More thinking than this (characters) in spite of "low" is at length. An estimate, not measured.
  static const _longThinking = 6000;

  static Map<String, Object?> _userMessage(String text, List<AiImage> images) {
    if (images.isEmpty) return {'role': 'user', 'content': text};
    return {
      'role': 'user',
      'content': [
        if (text.isNotEmpty) {'type': 'text', 'text': text},
        for (final img in images) ...[
          if (img.label.isNotEmpty) {'type': 'text', 'text': '[${img.label}]'},
          {'type': 'image_url', 'image_url': {'url': 'data:${img.mimeType};base64,${base64Encode(img.bytes)}'}},
        ],
      ],
    };
  }

  /// The conversation as the service wants it: what the assistant asked of tools and what the tools answered keep their form.
  static List<Map<String, Object?>> _messages(AiPrompt prompt) => [
        {'role': 'system', 'content': prompt.system},
        for (final turn in prompt.history)
          if (turn.resultOf != null)
            {'role': 'tool', 'tool_call_id': turn.resultOf, 'content': turn.text}
          else if (turn.calls.isNotEmpty)
            {
              'role': 'assistant',
              'content': turn.text.isEmpty ? null : turn.text,
              'tool_calls': [
                for (final c in turn.calls)
                  {
                    'id': c.id,
                    'type': 'function',
                    'function': {'name': c.name, 'arguments': jsonEncode(c.args)},
                    if (c.extra != null) 'extra_content': c.extra,
                  },
              ],
            }
          else if (turn.fromUser)
            _userMessage(turn.text, turn.images)
          else
            {'role': 'assistant', 'content': turn.text},
        if (prompt.user.isNotEmpty || prompt.images.isNotEmpty) _userMessage(prompt.user, prompt.images),
      ];

  Future<AiToolReply> _ask(AiPrompt prompt, List<AiToolSpec> tools, String limitName, int maxTokens, void Function(String)? onPartial, AiCancel? cancel, {bool brokenOff = false}) async {
    // (whoever counts the requests is told before each one, and may stop it by throwing. Here, before anything of the service or its key
    // is read: nothing may be waited for between reading them and sending, or the key of one service could go to the address of another)
    await aiRequestSending();
    final gemini = _gemini, effort = _effortFor(prompt), stamp = _modelStamp;
    final withThinkingRoom = gemini || _thinking.contains(_modelStamp);
    final body = jsonEncode({
      'model': config.model,
      'stream': true,
      limitName: withThinkingRoom ? maxTokens + _geminiThinking : maxTokens,
      'reasoning_effort': ?effort,
      'messages': _messages(prompt),
      if (tools.isNotEmpty)
        'tools': [
          for (final t in tools)
            {
              'type': 'function',
              'function': {'name': t.name, 'description': t.description, if (t.parameters != null) 'parameters': t.parameters},
            },
        ],
    });
    final chatUri = config.chatUrl;
    if (_key.isNotEmpty && !OpenAiConfig.isAllowedUrl(chatUri)) {
      throw StateError('Refusing to send API key over non-HTTPS remote OpenAI URL: $chatUri');
    }
    final headers = {
      'Content-Type': 'application/json',
      'Accept': 'text/event-stream, application/json',
      if (_key.isNotEmpty) 'Authorization': 'Bearer $_key',
    };
    final text = StringBuffer();
    final other = StringBuffer(); // an answer that is not a stream: one JSON document
    var pending = '';
    var sawThinking = false;
    var reasoned = 0; // characters of thinking in the reasoning field
    var hitLimit = false;
    var streamed = false, ended = false;
    Object? streamError;
    // the calls come in pieces (a name, then the arguments bit by bit), by their place in the list
    final pieces = <int, ({String id, StringBuffer name, StringBuffer args, Object? extra})>{};

    // (some services send the same text under two names: the longest counts)
    int reasoningLength(Map? map) {
      var longest = 0;
      for (final key in const ['reasoning', 'reasoning_content', 'thought']) {
        final v = map?[key];
        if (v is String && v.length > longest) longest = v.length;
      }
      return longest;
    }

    bool hasReasoningTokens(Map<String, dynamic> json) {
      final usage = json['usage'];
      if (usage is! Map) return false;
      final details = usage['completion_tokens_details'];
      if (details is! Map) return false;
      final tokens = details['reasoning_tokens'];
      return tokens is num && tokens > 0;
    }

    void collect(List calls) {
      for (final raw in calls.whereType<Map>()) {
        final at = (raw['index'] as num?)?.toInt() ?? pieces.length;
        final fn = raw['function'] as Map?;
        final p = pieces[at] ??= (id: '', name: StringBuffer(), args: StringBuffer(), extra: null);
        final id = raw['id'] is String && (raw['id'] as String).isNotEmpty ? raw['id'] as String : p.id;
        pieces[at] = (id: id, name: p.name..write(fn?['name'] ?? ''), args: p.args..write(fn?['arguments'] ?? ''), extra: raw['extra_content'] ?? p.extra);
      }
    }

    void line(String l) {
      if (!l.startsWith('data:')) {
        other.writeln(l);
        return;
      }
      final data = l.substring(5).trim();
      if (data == '[DONE]') ended = true;
      if (data.isEmpty || data == '[DONE]') return;
      streamed = true;
      try {
        final json = jsonDecode(data) as Map<String, dynamic>;
        // (said at the end, outside of this try: an error in the middle of the stream must not pass for an empty answer)
        if (json['error'] != null) streamError = json['error'];
        if (hasReasoningTokens(json)) sawThinking = true;
        final choices = json['choices'] as List?;
        final delta = (choices == null || choices.isEmpty ? null : (choices.first as Map)['delta']) as Map?;
        if (choices != null && choices.isNotEmpty && (choices.first as Map)['finish_reason'] is String) ended = true;
        if (choices != null && choices.isNotEmpty && _isCutOffReason((choices.first as Map)['finish_reason'])) {
          hitLimit = true;
          cancel?.cutOff = true;
        }
        final thought = reasoningLength(delta);
        reasoned += thought;
        if (thought > 0) sawThinking = true;
        final piece = delta?['content'];
        if (piece is String && piece.isNotEmpty) {
          if (piece.contains(_thoughtOpens)) sawThinking = true;
          text.write(piece);
          final shown = _withoutThinking(text.toString());
          if (shown.isNotEmpty) onPartial?.call(shown);
        }
        if (delta?['tool_calls'] is List) collect(delta!['tool_calls'] as List);
      } catch (_) {} // a keep-alive or something we do not know
    }

    try {
      await for (final chunk in _send(config.chatUrl, headers, body, cancel)) {
        if (cancel?.cancelled ?? false) break;
        pending += chunk;
        final lines = pending.split('\n');
        pending = lines.removeLast();
        lines.map((l) => l.trimRight()).where((l) => l.isNotEmpty).forEach(line);
      }
    } on DioException catch (e) {
      throw _Refused(tr('Could not reach {host}: {error}', {'host': config.chatUrl.host, 'error': e.message ?? e.error ?? e.type.name}));
    } on _Refused catch (e) {
      if (!e.badCall) {
        if (effort != null) e.asked = (effort: effort, stamp: stamp, gemini: gemini);
        rethrow;
      }
      streamError = e.error;
    }
    if (pending.trim().isNotEmpty) line(pending.trim());

    if (text.isEmpty && other.isNotEmpty) {
      try {
        final json = jsonDecode(other.toString()) as Map<String, dynamic>;
        if (json['error'] != null) streamError = json['error'];
        if (hasReasoningTokens(json)) sawThinking = true;
        final choice = (json['choices'] as List).first as Map;
        if (_isCutOffReason(choice['finish_reason'])) {
          hitLimit = true;
          cancel?.cutOff = true;
        }
        final message = choice['message'] as Map;
        final thought = reasoningLength(message);
        reasoned += thought;
        if (thought > 0) sawThinking = true;
        final content = message['content'];
        if (content is String) {
          if (content.contains(_thoughtOpens)) sawThinking = true;
          text.write(content);
        }
        if (message['tool_calls'] is List) collect(message['tool_calls'] as List);
      } catch (_) {}
    }
    final calls = [
      for (final e in (pieces.entries.toList()..sort((a, b) => a.key.compareTo(b.key))))
        _callOf(e.key, e.value.id, e.value.name.toString(), e.value.args.toString(), e.value.extra),
    ];
    final visible = _withoutThinking(text.toString()).trim();
    if (streamError != null && !(cancel?.cancelled ?? false)) {
      if (_isBadCall(streamError)) {
        // (the service checks the calls and refuses one it does not know: it is passed on as it was meant, and the app tells the model what
        // is wrong with it. One that cannot be read is no answer, and is asked for again)
        final meant = _refusedCall(streamError, calls.length);
        if (meant == null) return AiToolReply(visible, [for (final c in calls) if (c.error == null) c]);
        return AiToolReply(visible, [for (final c in calls) if (c.error == null || c.name != meant.name) c, meant]);
      }
      // (what was written until then is kept, as an answer that can be gone on with)
      if (visible.isEmpty || tools.isNotEmpty && calls.isNotEmpty) {
        final e = streamError, status = e is Map ? int.tryParse('${e['status_code'] ?? e['status'] ?? e['code']}') ?? 500 : 500;
        throw _Refused(_explain(status, jsonEncode({'error': e})), status: status, retryAfter: status == 429 ? _retryAfter(null, jsonEncode({'error': e})) : null)
          ..asked = effort == null ? null : (effort: effort, stamp: stamp, gemini: gemini);
      }
      cancel?.cutOff = true;
      return AiToolReply(visible);
    }
    // (half an answer must not pass for a whole one: it is asked for once more, and after that can be gone on with)
    if (ended) _saysEnd.add(stamp);
    if (streamed && !ended && _saysEnd.contains(stamp) && (visible.isNotEmpty || calls.isNotEmpty) && !(cancel?.cancelled ?? false)) {
      if (!brokenOff) return _ask(prompt, tools, limitName, maxTokens, onPartial, cancel, brokenOff: true);
      cancel?.cutOff = true;
      return AiToolReply(visible, [for (final c in calls) if (c.error == null) c]);
    }
    if (hitLimit && visible.isEmpty && calls.isEmpty) sawThinking = true;
    if (sawThinking) _thinking.add(_modelStamp);
    final cancelled = cancel?.cancelled ?? false;
    final allThought = sawThinking && visible.isEmpty && calls.isEmpty;
    // (the <think> part of the text is what is not shown of it)
    final thought = reasoned + text.length - _withoutThinking(text.toString()).length;
    final little = !gemini && prompt.noThinking;
    if (little && !cancelled && effort == 'low' && (allThought || thought > _longThinking)) _longThinkers.add(stamp);
    // Asked again: an answer cut short before there was room for the thinking, and one that was all thinking where the model can now
    // be asked to think less (it was not known to think when the request went out, or it thought on in spite of "low").
    final next = _effortFor(prompt);
    final again = little && allThought && next != null && next != effort && (effort == null || next == 'none');
    if ((again || (!withThinkingRoom && hitLimit && _thinking.contains(_modelStamp))) && !cancelled) {
      cancel?.cutOff = false;
      return _ask(prompt, tools, limitName, maxTokens, onPartial, cancel);
    }
    return AiToolReply(visible, calls);
  }

  /// Whether [error] is about a call of the model that the service would not pass on (Groq checks each one against the tools it was given).
  static bool _isBadCall(Object? error) => error is Map && error['code'] == 'tool_use_failed';

  /// The call that the service refused, from what it says of it; null when it cannot be read. The name as it goes over the wire.
  static AiToolCall? _refusedCall(Object? error, int at) {
    try {
      final raw = (error as Map)['failed_generation'];
      var made = raw is String ? jsonDecode(raw) : raw;
      if (made is List) made = made.first;
      final args = (made as Map)['arguments'] ?? made['parameters'] ?? const {};
      final name = '${made['name'] ?? ''}'.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
      return name.isEmpty ? null : _callOf(at, '', name, args is String ? args : jsonEncode(args), null);
    } catch (_) {
      return null;
    }
  }

  /// A call as the model wrote it; arguments that are not a JSON object are kept as an error for the model to be told.
  static AiToolCall _callOf(int at, String id, String name, String arguments, Object? extra) {
    final callId = id.isEmpty ? 'call_$at' : id;
    if (arguments.trim().isEmpty) return AiToolCall(callId, name, const {}, extra: extra);
    try {
      final args = jsonDecode(arguments);
      if (args is Map) return AiToolCall(callId, name, args.cast<String, Object?>(), extra: extra);
    } catch (_) {}
    return AiToolCall(callId, name, const {}, error: 'The arguments were not a JSON object.', extra: extra);
  }

  /// Models that think aloud put it in `<think>` tags (Gemma: `<thought>`); it is not part of the answer.
  static final _thoughtOpens = RegExp('<(?:think|thought)>');
  static final _thoughtWhole = RegExp(r'<(think|thought)>.*?</\1>', dotAll: true);

  static String _withoutThinking(String s) {
    var out = s.replaceAll(_thoughtWhole, '');
    final open = out.indexOf(_thoughtOpens);
    if (open >= 0) out = out.substring(0, open); // still thinking
    return out.trimLeft();
  }

  static Stream<String> _dioTransport(Uri url, Map<String, String> headers, String body, AiCancel? cancel) async* {
    if (!OpenAiConfig.isAllowedUrl(url)) {
      throw StateError('Refusing non-HTTPS remote OpenAI URL: $url');
    }
    if (cancel?.cancelled ?? false) return;
    final token = CancelToken();
    final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 20)));
    Timer? watcher;
    if (cancel != null) {
      watcher = Timer.periodic(const Duration(milliseconds: 50), (_) {
        if (cancel.cancelled && !token.isCancelled) token.cancel('cancelled');
      });
    }
    try {
      final response = await dio.postUri<ResponseBody>(
        url,
        data: body,
        cancelToken: token,
        options: Options(
          headers: headers,
          responseType: ResponseType.stream,
          validateStatus: (_) => true,
          receiveTimeout: const Duration(minutes: 5),
          sendTimeout: const Duration(seconds: 30),
        ),
      );
      final stream = response.data!.stream.cast<List<int>>().transform(utf8.decoder);
      final status = response.statusCode ?? 0;
      if (status < 200 || status >= 300) {
        final text = await stream.join();
        throw _Refused(_explain(status, text), status: status, error: _errorIn(text), retryAfter: status == 429 ? _retryAfter(response.headers.value('retry-after'), text) : null);
      }
      await for (final chunk in stream) {
        if (cancel?.cancelled ?? false) {
          if (!token.isCancelled) token.cancel('cancelled');
          return;
        }
        yield chunk;
      }
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel && (cancel?.cancelled ?? false)) return;
      rethrow;
    } finally {
      watcher?.cancel();
      dio.close();
    }
  }

  /// How long a 429 says to wait: the `Retry-After` header (seconds), or what Gemini writes in the answer ("retryDelay": "12s",
  /// "Please retry in 12.5s"). Null when it says nothing.
  @visibleForTesting
  static Duration? retryAfterOf(String? header, String body) => _retryAfter(header, body);

  static Duration? _retryAfter(String? header, String body) {
    final seconds = double.tryParse(header?.trim() ?? '');
    if (seconds != null && seconds >= 0) return Duration(milliseconds: (seconds * 1000).round());
    final m = RegExp(r'retryDelay"?\s*:\s*"([\d.]+)s"').firstMatch(body) ?? RegExp(r'retry in ([\d.]+)\s*s', caseSensitive: false).firstMatch(body);
    final found = double.tryParse(m?.group(1) ?? '');
    return found == null ? null : Duration(milliseconds: (found * 1000).round());
  }

  static Object? _errorIn(String body) {
    try {
      return (jsonDecode(body) as Map)['error'];
    } catch (_) {
      return null;
    }
  }

  static String _explain(int status, String body) {
    var detail = body.trim();
    try {
      final error = (jsonDecode(body) as Map)['error'];
      detail = error is Map ? '${error['message']}' : '$error';
    } catch (_) {}
    if (detail.length > 300) detail = '${detail.substring(0, 300)}...';
    final hint = switch (status) {
      401 || 403 => tr(' (is the key right?)'),
      404 => tr(' (is the address or the model name right?)'),
      429 => tr(' (too many requests, or no credit left)'),
      _ => '',
    };
    return tr('The service answered {status}{hint}: {detail}', {'status': status, 'hint': hint, 'detail': detail});
  }
}

/// A refusal by the server, with what it said.
class _Refused implements Exception {
  final String message;

  /// The HTTP status, and for 429 how long the service said to wait (when it did).
  final int? status;
  final Duration? retryAfter;

  /// The error as the service wrote it, when it can be read.
  final Object? error;
  bool get badCall => OpenAiProvider._isBadCall(error);

  /// The `reasoning_effort` the refused request carried, and for which model and address.
  ({String effort, String stamp, bool gemini})? asked;

  _Refused(this.message, {this.status, this.retryAfter, this.error});
  @override
  String toString() => message;
}

/// For tests and for transports that want to refuse the same way.
@visibleForTesting
Exception refusal(String message, {int? status, Duration? retryAfter, Object? error}) => _Refused(message, status: status, retryAfter: retryAfter, error: error);
