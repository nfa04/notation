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

/// A token bucket for each agent and kind of call: [perMinute] calls at once, filled again evenly over a minute.
class McpRateLimiter {
  final DateTime Function() clock;
  final Map<McpKind, int> perMinute;

  McpRateLimiter({DateTime Function()? clock, this.perMinute = const {McpKind.write: 30, McpKind.destructive: 5}}) : clock = clock ?? DateTime.now;

  final _buckets = <(String, McpKind), ({double tokens, DateTime at})>{};

  /// Takes one call of [kind] for [client]; null when it is let through, else how long to wait for the next one.
  Duration? take(String client, McpKind kind) {
    final capacity = perMinute[kind];
    if (capacity == null) return null;
    final now = clock();
    final key = (client, kind);
    final old = _buckets[key];
    var tokens = capacity.toDouble();
    if (old != null) {
      final minutes = now.difference(old.at).inMicroseconds / Duration.microsecondsPerMinute;
      tokens = (old.tokens + (minutes < 0 ? 0 : minutes) * capacity).clamp(0, capacity.toDouble());
    }
    if (tokens < 1) {
      _buckets[key] = (tokens: tokens, at: now);
      return Duration(milliseconds: ((1 - tokens) / capacity * Duration.millisecondsPerMinute).ceil());
    }
    _buckets[key] = (tokens: tokens - 1, at: now);
    return null;
  }

  /// Forgets an agent that is gone.
  void forget(String client) => _buckets.removeWhere((k, _) => k.$1 == client);

  void clear() => _buckets.clear();
}
