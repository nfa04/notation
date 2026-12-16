import 'dart:async';

/// How much harm a tool of the server can do. Every tool is in exactly one of these (see `mcpToolKinds` in `mcp_notes.dart`).
enum McpKind {
  /// Looks at something.
  read,

  /// Adds or changes something; a version of a note, or the trash, can bring the old state back, or it is only an addition.
  write,

  /// Removes or overwrites whole content, or cannot be taken back: it waits for the person's leave (see [McpApprover]).
  destructive,
}

/// What the person is asked: which agent wants to do what to which thing.
class McpApprovalRequest {
  /// The name the agent gave itself when it connected (`clientInfo` of `initialize`), or a plain word when it gave none.
  final String client;

  /// The tool, as the agent names it (`delete_page`).
  final String tool;

  /// What it is about, in the person's words: the title of a note, the name of a folder, the title of a task; null when it cannot be told.
  final String? target;

  const McpApprovalRequest({required this.client, required this.tool, this.target});
}

/// The person's answer.
enum McpDecision {
  /// This call only.
  once,

  /// This call, and the next destructive ones of the same agent until it disconnects.
  forClient,

  deny,
}

/// Where the server asks the person; the app's window implements it (a card), a test passes a fake. A server given none refuses every
/// destructive call (there is nobody to ask).
abstract class McpApprover {
  Future<McpDecision> ask(McpApprovalRequest request);
}

/// A token bucket for each agent and kind of call, plus a server-wide global cap: [perMinute] / [globalPerMinute] calls at once,
/// filled again evenly over a minute. Per-client buckets are capped at [maxBuckets] (evicting the oldest) so rotating client names
/// cannot exhaust memory or bypass rate limits.
class McpRateLimiter {
  static const maxBuckets = 256;

  final DateTime Function() clock;
  final Map<McpKind, int> perMinute;
  final Map<McpKind, int> globalPerMinute;

  McpRateLimiter({
    DateTime Function()? clock,
    this.perMinute = const {McpKind.write: 30, McpKind.destructive: 5},
    this.globalPerMinute = const {McpKind.write: 120, McpKind.destructive: 15},
  }) : clock = clock ?? DateTime.now;

  final _buckets = <(String, McpKind), ({double tokens, DateTime at})>{};
  final _globalBuckets = <McpKind, ({double tokens, DateTime at})>{};

  static double _refill(({double tokens, DateTime at})? old, int capacity, DateTime now) {
    if (old == null) return capacity.toDouble();
    final minutes = now.difference(old.at).inMicroseconds / Duration.microsecondsPerMinute;
    return (old.tokens + (minutes < 0 ? 0 : minutes) * capacity).clamp(0, capacity.toDouble());
  }

  static Duration _waitFor(double tokens, int capacity) =>
      Duration(milliseconds: ((1 - tokens) / capacity * Duration.millisecondsPerMinute).ceil());

  void _putClientBucket((String, McpKind) key, double tokens, DateTime now) {
    _buckets.remove(key);
    _buckets[key] = (tokens: tokens, at: now);
    while (_buckets.length > maxBuckets) {
      _buckets.remove(_buckets.keys.first);
    }
  }

  /// Takes one call of [kind] for [client]; null when it is let through, else how long to wait for the next one.
  Duration? take(String client, McpKind kind) {
    final capacity = perMinute[kind];
    final globalCapacity = globalPerMinute[kind];
    if (capacity == null && globalCapacity == null) return null;
    final now = clock();
    final key = (client, kind);
    final clientTokens = capacity == null ? null : _refill(_buckets[key], capacity, now);
    final globalTokens = globalCapacity == null ? null : _refill(_globalBuckets[kind], globalCapacity, now);

    if (clientTokens != null && clientTokens < 1) {
      _putClientBucket(key, clientTokens, now);
      return _waitFor(clientTokens, capacity!);
    }
    if (globalTokens != null && globalTokens < 1) {
      _globalBuckets[kind] = (tokens: globalTokens, at: now);
      return _waitFor(globalTokens, globalCapacity!);
    }
    if (clientTokens != null) _putClientBucket(key, clientTokens - 1, now);
    if (globalTokens != null) _globalBuckets[kind] = (tokens: globalTokens - 1, at: now);
    return null;
  }

  /// Forgets an agent that is gone.
  void forget(String client) => _buckets.removeWhere((k, _) => k.$1 == client);

  void clear() {
    _buckets.clear();
    _globalBuckets.clear();
  }
}
