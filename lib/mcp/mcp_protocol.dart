import '../ai/ai_texts.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math' show Random;

import '../core/app_version.dart';
import 'mcp_approvals.dart';

/// The revision of the Model Context Protocol that has no `initialize` handshake: every request says what it speaks.
const mcpModernVersion = '2026-07-28';

/// The revisions that begin with an `initialize` request, newest first. (Most clients still speak these.)
const mcpLegacyVersions = ['2025-11-25', '2025-06-18', '2025-03-26'];

const _versionKey = 'io.modelcontextprotocol/protocolVersion';
const _serverInfoKey = 'io.modelcontextprotocol/serverInfo';

/// An answer to a tool call that is a failure the agent can read and act on (not found, not allowed, not valid), as opposed to a
/// request that is broken.
class McpToolError implements Exception {
  final String message;
  McpToolError(this.message);
  @override
  String toString() => message;
}

/// Something an agent can call: a name, how it is described to the model, the arguments it takes, and what it does.
class McpTool {
  final String name;
  final String description;

  /// A JSON schema of the arguments.
  final Map<String, Object?> inputSchema;

  /// How much harm it can do (see [McpKind]); the tools of the app are classified in one table, `mcpToolKinds`.
  final McpKind kind;

  /// Changes something (a note, a folder, a task); it is off while the person allows reading only.
  bool get changes => kind != McpKind.read;

  /// Removes or overwrites whole content, or cannot be taken back by the person with the version history or the trash: the person is asked.
  bool get destructive => kind == McpKind.destructive;

  /// Whether it is listed now (a tool that looks into something that may not be there); null: always.
  final Future<bool> Function()? listed;

  /// Does it; the result is the text the agent reads. Fails with [McpToolError].
  final Future<String> Function(Map<String, Object?> args) run;

  /// What a call is about, in the person's words (the title of the note, the name of the folder), for the card that asks; null: unknown.
  final Future<String?> Function(Map<String, Object?> args)? target;

  /// Checked before any approval prompt is shown (throws [McpToolError] to reject early).
  final Future<void> Function(Map<String, Object?> args)? guard;

  const McpTool({
    required this.name,
    required this.description,
    required this.inputSchema,
    bool changes = false,
    bool destructive = false,
    McpKind? kind,
    this.target,
    this.guard,
    this.listed,
    required this.run,
  }) : kind = kind ?? (destructive ? McpKind.destructive : (changes ? McpKind.write : McpKind.read));

  McpTool withKind(
    McpKind kind, {
    Future<String?> Function(Map<String, Object?> args)? target,
    Future<void> Function(Map<String, Object?> args)? guard,
  }) =>
      McpTool(name: name, description: description, inputSchema: inputSchema, kind: kind, target: target ?? this.target, guard: guard ?? this.guard, listed: listed, run: run);

  Map<String, Object?> toJson() => {
        'name': name,
        'title': name.replaceAll('_', ' '),
        'description': AiText.changed('mcp.$name') ?? description,
        'inputSchema': AiText.describe('mcp.$name', inputSchema),
        'annotations': {
          'readOnlyHint': !changes,
          if (changes) 'destructiveHint': destructive,
          if (changes) 'idempotentHint': false,
          'openWorldHint': false,
        },
      };
}

/// A thing an agent can read (a note), found by its URI.
class McpResource {
  final String uri, name, mimeType;
  final String? title, description;
  const McpResource({required this.uri, required this.name, this.title, this.description, this.mimeType = 'text/markdown'});

  Map<String, Object?> toJson() => {'uri': uri, 'name': name, if (title != null) 'title': title, if (description != null) 'description': description, 'mimeType': mimeType};
}

/// One page of resources and where the next one begins (null: that was the last).
class McpResourcePage {
  final List<McpResource> items;
  final String? nextCursor;
  const McpResourcePage(this.items, [this.nextCursor]);
}

/// The templates of resource URIs (how an agent can build one it has not listed).
class McpResourceTemplate {
  final String uriTemplate, name, description, mimeType;
  const McpResourceTemplate({required this.uriTemplate, required this.name, required this.description, this.mimeType = 'text/markdown'});

  Map<String, Object?> toJson() => {'uriTemplate': uriTemplate, 'name': name, 'description': description, 'mimeType': mimeType};
}

/// What an agent can read besides the tools: resources, read only (so they are offered whatever the person allows).
abstract class McpResources {
  /// Fails with [McpToolError] for a cursor it did not give.
  Future<McpResourcePage> listResources(String? cursor);

  /// The text of the resource; fails with [McpToolError] when there is none, or it must not be given (a locked note).
  Future<String> readResource(String uri);

  List<McpResourceTemplate> get resourceTemplates;
  List<McpPrompt> get prompts;
}

/// An argument of a prompt.
class McpPromptArgument {
  final String name, description;
  final bool required;
  const McpPromptArgument(this.name, this.description, {this.required = true});

  Map<String, Object?> toJson() => {'name': name, 'description': description, 'required': required};
}

/// A ready-made request the person can pick in the agent's client: it gives the messages to start with.
class McpPrompt {
  final String name, title, description;
  final List<McpPromptArgument> arguments;

  /// The messages (`role` and `content`) for these arguments. Fails with [McpToolError].
  final Future<List<Map<String, Object?>>> Function(Map<String, String> args) build;
  const McpPrompt({required this.name, required this.title, required this.description, this.arguments = const [], required this.build});

  Map<String, Object?> toJson() => {'name': name, 'title': title, 'description': description, 'arguments': [for (final a in arguments) a.toJson()]};
}

/// The headers of a request that mirror its body (see [McpProtocol.handle]); null where there was none.
class McpHeaders {
  final String? version, method, name;

  /// `Mcp-Session-Id`: how an agent that began with `initialize` is told from another (the server keeps no state but the agent's name).
  final String? session;
  const McpHeaders({this.version, this.method, this.name, this.session});
}

/// What goes back: the JSON-RPC message and the HTTP status that carries it.
class McpReply {
  final int status;
  final Map<String, Object?> body;

  /// Headers to send with it (the session of an agent that has just said who it is).
  final Map<String, String> headers;
  const McpReply(this.body, [this.status = 200, this.headers = const {}]);
}

/// The Model Context Protocol for a list of tools, apart from any transport: it takes a decoded JSON-RPC message (and the headers of
/// the HTTP request it came in, if it did) and gives the reply. It speaks the stateless revision ([mcpModernVersion]) and the ones
/// that begin with `initialize` ([mcpLegacyVersions]), told apart by how a request begins; it keeps no session.
class McpProtocol {
  final String name, version;

  /// How the agent is told to use the server.
  final String instructions;

  /// The tools there are, and whether the person allows changes (tools that change something are not offered, and refuse, when not).
  final List<McpTool> Function() tools;
  final bool Function() canChange;

  /// The resources and prompts, if the server has them (they only read, so they are there whether changes are allowed or not).
  final McpResources? resources;

  /// Told when a tool that changes something has done it: the tool, the arguments it was given and what it answered (so that the
  /// person can be shown what an agent is doing).
  final void Function(McpTool tool, Map<String, Object?> args, String result)? onChanged;

  /// Where the person is asked before a destructive tool runs; null: nobody can be asked, so such a call is refused.
  McpApprover? approver;

  /// Whether destructive tools run without asking (the setting "Allow deletions without asking").
  final bool Function() allowDeletions;

  /// How long the person is given to answer.
  final Duration approvalTimeout;

  final McpRateLimiter _limiter;

  McpProtocol({
    required this.tools,
    required this.canChange,
    this.resources,
    this.name = 'Notation',
    String? version,
    this.instructions = '',
    this.onChanged,
    this.approver,
    this.allowDeletions = _never,
    this.approvalTimeout = const Duration(minutes: 2),
    DateTime Function()? clock,
  })  : version = version ?? (appVersion.name.isEmpty ? 'unknown' : appVersion.name),
        _limiter = McpRateLimiter(clock: clock);

  static bool _never() => false;

  /// The agents that said who they are with `initialize`, by the session id they were given: their names. Oldest first, a few at most.
  final _sessions = <String, String>{};
  static const _maxSessions = 64;

  /// The agents the person allowed destructive calls of "until it disconnects" (by session id, or by name for one that has no session).
  final _trusted = <String>{};

  /// Forgets what was allowed for the agents and how many calls they made (the server stopped, the token changed: they are not connected now).
  void disconnectAll() {
    _sessions.clear();
    _trusted.clear();
    _limiter.clear();
  }

  static String _newSession() {
    final random = Random.secure();
    return List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  Future<void> _tail = Future.value();

  /// Runs [job] after the ones before it: two agents (or one that does not wait) must not change a note at the same time.
  Future<T> _serially<T>(Future<T> Function() job) {
    final done = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        done.complete(await job());
      } catch (e, s) {
        done.completeError(e, s);
      }
    });
    return done.future;
  }

  static McpReply _error(Object? id, int code, String message, {int status = 200, Object? data}) =>
      McpReply({'jsonrpc': '2.0', 'id': id, 'error': {'code': code, 'message': message, 'data': ?data}}, status);

  static const _supported = [mcpModernVersion, ...mcpLegacyVersions];

  /// Decodes `=?base64?...?=`, how a header carries a value that is not plain ASCII.
  static String _headerValue(String v) {
    if (v.startsWith('=?base64?') && v.endsWith('?=') && v.length >= 11) {
      try {
        return utf8.decode(base64.decode(v.substring(9, v.length - 2)));
      } on FormatException {
        return v;
      }
    }
    return v;
  }

  /// The reply to one message, or null when it needs none (a notification).
  Future<McpReply?> handle(Object? message, [McpHeaders headers = const McpHeaders()]) async {
    if (message is! Map || message['method'] is! String) return _error(null, -32600, 'Invalid request', status: 400);
    final id = message['id'];
    final method = message['method'] as String;
    final notification = !message.containsKey('id');
    final params = message['params'] is Map ? (message['params'] as Map).cast<String, Object?>() : <String, Object?>{};
    final meta = params['_meta'] is Map ? (params['_meta'] as Map).cast<String, Object?>() : const <String, Object?>{};
    final asked = meta[_versionKey];
    final modern = method != 'initialize' && asked != null;

    if (modern) {
      if (asked != mcpModernVersion) {
        return _error(id, -32022, 'Unsupported protocol version', status: 400, data: {'supported': _supported, 'requested': asked});
      }
      String? mismatch;
      if (headers.version != mcpModernVersion) {
        mismatch = 'MCP-Protocol-Version has to be $mcpModernVersion, as in the body';
      } else if (headers.method != method) {
        mismatch = 'Mcp-Method has to be $method, as in the body';
      } else if (method == 'tools/call' && (headers.name == null || _headerValue(headers.name!) != params['name'])) {
        mismatch = 'Mcp-Name has to be the name of the tool, as in the body';
      }
      if (mismatch != null) return _error(id, -32020, 'Header mismatch: $mismatch', status: 400);
    } else if (headers.version != null && !mcpLegacyVersions.contains(headers.version)) {
      return _error(id, -32022, 'Unsupported protocol version', status: 400, data: {'supported': _supported, 'requested': headers.version});
    }

    if (notification) return null;

    Map<String, Object?> result(Map<String, Object?> r, {bool cacheable = false}) =>
        {'jsonrpc': '2.0', 'id': id, 'result': {if (modern) 'resultType': 'complete', ...r, if (modern && cacheable) ...{'ttlMs': 0, 'cacheScope': 'private'}}};

    switch (method) {
      case 'initialize':
        final wanted = params['protocolVersion'];
        final chosen = mcpLegacyVersions.contains(wanted) ? wanted : mcpLegacyVersions.first;
        final who = params['clientInfo'] is Map ? (params['clientInfo'] as Map)['name'] : null;
        final session = _newSession();
        if (who is String && who.trim().isNotEmpty) {
          _sessions[session] = who.trim().length > 80 ? who.trim().substring(0, 80) : who.trim();
          while (_sessions.length > _maxSessions) {
            final old = _sessions.keys.first;
            _sessions.remove(old);
            _trusted.remove(old);
            _limiter.forget(old);
          }
        }
        return McpReply(result({
          'protocolVersion': chosen,
          'capabilities': _capabilities,
          'serverInfo': {'name': name, 'version': version},
          if (instructions.isNotEmpty) 'instructions': AiText.changed(AiTexts.mcpIntro.id) ?? instructions,
        }), 200, {if (_sessions.containsKey(session)) 'Mcp-Session-Id': session});
      case 'ping':
        return McpReply(result({}));
      case 'server/discover':
        return McpReply(result({
          'supportedVersions': _supported,
          'capabilities': _capabilities,
          '_meta': {
            _serverInfoKey: {'name': name, 'version': version},
          },
          if (instructions.isNotEmpty) 'instructions': AiText.changed(AiTexts.mcpIntro.id) ?? instructions,
        }, cacheable: true));
      case 'tools/list':
        return McpReply(result({
          'tools': [for (final t in tools()) if ((canChange() || !t.changes) && (t.listed == null || await t.listed!())) t.toJson()],
        }, cacheable: true));
      case 'tools/call':
        return _call(id, params, headers, meta, result);
      case 'resources/list':
      case 'resources/templates/list':
      case 'resources/read':
      case 'prompts/list':
      case 'prompts/get':
        final r = resources;
        if (r != null) return _content(r, method, id, params, result);
    }
    return _error(id, -32601, 'Method not found: $method', status: modern ? 404 : 200);
  }

  /// Who is calling: a key for what is kept about it, the name to show the person, and whether it has a verified `initialize` session.
  ({String key, String name, bool hasSession}) _clientOf(McpHeaders headers, Map<String, Object?> meta) {
    final session = headers.session;
    final named = session == null ? null : _sessions[session];
    if (named != null) return (key: session!, name: named, hasSession: true);
    final info = meta['io.modelcontextprotocol/clientInfo'];
    final who = info is Map && info['name'] is String && (info['name'] as String).trim().isNotEmpty ? (info['name'] as String).trim() : null;
    if (who != null) return (key: 'name:$who', name: who, hasSession: false);
    return (key: 'unnamed', name: 'An agent', hasSession: false);
  }

  /// Null when the call may go ahead; otherwise what the agent is told (too fast, or the person said no).
  Future<String?> _allowed(McpTool tool, Map<String, Object?> args, McpHeaders headers, Map<String, Object?> meta) async {
    final client = _clientOf(headers, meta);
    final wait = _limiter.take(client.key, tool.kind);
    if (wait != null) {
      final seconds = (wait.inMilliseconds / 1000).ceil();
      return 'Slow down: ${client.name} has made too many ${tool.destructive ? 'deleting' : 'changing'} calls in a minute. Wait about $seconds seconds and try again.';
    }
    if (tool.guard != null) await tool.guard!(args);
    if (!tool.destructive || allowDeletions() || _trusted.contains(client.key)) return null;
    final asker = approver;
    if (asker == null) return 'This needs the person\'s approval, and Notation has no window to ask in right now. Nothing was changed.';
    String? target;
    try {
      target = await tool.target?.call(args);
    } on McpToolError {
      rethrow;
    } catch (_) {
      // (a card without the name of the thing is better than none)
    }
    McpDecision decision;
    try {
      decision = await asker.ask(McpApprovalRequest(client: client.name, tool: tool.name, target: target)).timeout(approvalTimeout, onTimeout: () => McpDecision.deny);
    } catch (_) {
      decision = McpDecision.deny;
    }
    if (decision == McpDecision.deny) return 'The person did not allow ${tool.name}${target == null ? '' : ' on "$target"'} (denied, or no answer in time). Nothing was changed. Do not try again unless the person asks for it.';
    if (decision == McpDecision.forClient && client.hasSession) _trusted.add(client.key);
    return null;
  }

  Map<String, Object?> get _capabilities => {
        'tools': {'listChanged': false},
        if (resources != null) ...{
          'resources': {'subscribe': false, 'listChanged': false},
          'prompts': {'listChanged': false},
        },
      };

  Future<McpReply> _content(McpResources r, String method, Object? id, Map<String, Object?> params, Map<String, Object?> Function(Map<String, Object?>, {bool cacheable}) result) async {
    try {
      switch (method) {
        case 'resources/list':
          final cursor = params['cursor'];
          if (cursor != null && cursor is! String) return _error(id, -32602, '"cursor" has to be a string');
          final page = await r.listResources(cursor as String?);
          return McpReply(result({'resources': [for (final x in page.items) x.toJson()], if (page.nextCursor != null) 'nextCursor': page.nextCursor}));
        case 'resources/templates/list':
          return McpReply(result({'resourceTemplates': [for (final t in r.resourceTemplates) t.toJson()]}, cacheable: true));
        case 'resources/read':
          final uri = params['uri'];
          if (uri is! String || uri.isEmpty) return _error(id, -32602, '"uri" has to be the address of a resource');
          final text = await r.readResource(uri);
          return McpReply(result({
            'contents': [
              {'uri': uri, 'mimeType': 'text/markdown', 'text': text},
            ],
          }));
        case 'prompts/list':
          return McpReply(result({'prompts': [for (final p in r.prompts) p.toJson()]}, cacheable: true));
        default: // prompts/get
          final prompt = r.prompts.where((p) => p.name == params['name']).firstOrNull;
          if (prompt == null) return _error(id, -32602, 'Unknown prompt: ${params['name']}');
          final given = params['arguments'] is Map ? (params['arguments'] as Map) : const {};
          final args = <String, String>{for (final e in given.entries) if (e.value != null) '${e.key}': '${e.value}'};
          for (final a in prompt.arguments) {
            if (a.required && (args[a.name] ?? '').trim().isEmpty) return _error(id, -32602, 'Missing argument: ${a.name}');
          }
          return McpReply(result({'description': prompt.description, 'messages': await prompt.build(args)}));
      }
    } on McpToolError catch (e) {
      // (a resource that is not there, a locked note: told as a protocol error, as the specification has it)
      return _error(id, method == 'resources/read' ? -32002 : -32602, e.message);
    } catch (e) {
      return _error(id, -32603, 'That did not work: $e');
    }
  }

  Future<McpReply> _call(Object? id, Map<String, Object?> params, McpHeaders headers, Map<String, Object?> meta, Map<String, Object?> Function(Map<String, Object?>, {bool cacheable}) result) async {
    final tool = tools().where((t) => t.name == params['name']).firstOrNull;
    if (tool == null) return _error(id, -32602, 'Unknown tool: ${params['name']}');
    final args = params['arguments'];
    if (args != null && args is! Map) return _error(id, -32602, '"arguments" has to be an object');

    Map<String, Object?> done(String text, bool failed) => result({
          'content': [
            {'type': 'text', 'text': text},
          ],
          'isError': failed,
        });

    if (tool.changes && !canChange()) {
      return McpReply(done('Changes are switched off in Notation (Settings, Connect an AI agent): this tool is read only for now.', true));
    }
    try {
      final given = (args as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
      if (tool.changes) {
        final refused = await _allowed(tool, given, headers, meta);
        if (refused != null) return McpReply(done(refused, true));
      }
      final text = await _serially(() => tool.run(given));
      if (tool.changes) {
        try {
          onChanged?.call(tool, given, text);
        } catch (_) {
          // (what the person is shown never fails the call)
        }
      }
      return McpReply(done(text, false));
    } on McpToolError catch (e) {
      return McpReply(done(e.message, true));
    } catch (e) {
      return McpReply(done('That did not work: $e', true));
    }
  }
}
