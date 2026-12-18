/// One reply under a comment: who wrote it, when, and what it says.
class CommentReply {
  /// Unique within the comment (made from the time, so two people replying at once do not clash).
  final String id;

  /// Who wrote it, as written with other things of the note (see `Author`); null if not known.
  final String? author;
  final DateTime at;
  final String text;

  const CommentReply({required this.id, required this.at, required this.text, this.author});

  @override
  bool operator ==(Object other) => other is CommentReply && other.id == id && other.author == author && other.at == at && other.text == text;

  @override
  int get hashCode => Object.hash(id, author, at, text);

  Map<String, Object> toJson() => {'i': id, 't': at.millisecondsSinceEpoch, 'x': text, 'a': ?author};

  static CommentReply? fromJson(Object? json) {
    if (json is! Map || json['x'] is! String || json['t'] is! num) return null;
    final at = DateTime.fromMillisecondsSinceEpoch((json['t'] as num).toInt());
    return CommentReply(id: json['i'] is String ? json['i'] as String : '${at.microsecondsSinceEpoch}', at: at, text: json['x'] as String, author: json['a'] as String?);
  }
}

/// What came of a comment after it was written: the replies under it, and whether it was settled (resolved).
///
/// Kept with the text box of the comment (inside its look, under the key `th`), so that it is saved, synced, shared, put in the
/// history and taken back with the box itself; a note written before this, or by an older version, has none and reads as a comment
/// with no replies that is open. An older version that opens a note with threads shows the comment as it was and drops the thread when
/// it saves.
class CommentThread {
  final List<CommentReply> replies;

  /// Whether the comment is settled; [resolvedBy] and [resolvedAt] say who did it and when.
  final bool resolved;
  final String? resolvedBy;
  final DateTime? resolvedAt;

  const CommentThread({this.replies = const [], this.resolved = false, this.resolvedBy, this.resolvedAt});

  /// A thread that says nothing is no thread (it is not saved).
  bool get isEmpty => replies.isEmpty && !resolved;

  CommentThread withReply(CommentReply reply) => CommentThread(replies: [...replies, reply], resolved: resolved, resolvedBy: resolvedBy, resolvedAt: resolvedAt);

  CommentThread withoutReply(String id) => CommentThread(replies: [for (final r in replies) if (r.id != id) r], resolved: resolved, resolvedBy: resolvedBy, resolvedAt: resolvedAt);

  /// The thread settled by [by] at [at], or open again.
  CommentThread withResolved(bool value, {String? by, DateTime? at}) =>
      CommentThread(replies: replies, resolved: value, resolvedBy: value ? by : null, resolvedAt: value ? at : null);

  @override
  bool operator ==(Object other) {
    if (other is! CommentThread || other.resolved != resolved || other.resolvedBy != resolvedBy || other.resolvedAt != resolvedAt || other.replies.length != replies.length) return false;
    for (var i = 0; i < replies.length; i++) {
      if (other.replies[i] != replies[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(resolved, resolvedBy, resolvedAt, Object.hashAll(replies));

  Map<String, Object> toJson() => {
        if (replies.isNotEmpty) 'rp': [for (final r in replies) r.toJson()],
        if (resolved) 'rs': {'t': resolvedAt?.millisecondsSinceEpoch ?? 0, 'a': ?resolvedBy},
      };

  /// What was saved; null when there is nothing in it (or it cannot be read).
  static CommentThread? fromJson(Object? json) {
    if (json is! Map) return null;
    final replies = <CommentReply>[
      if (json['rp'] is List)
        for (final r in json['rp'] as List)
          ?CommentReply.fromJson(r),
    ];
    final rs = json['rs'];
    final resolved = rs is Map;
    final t = resolved && rs['t'] is num ? (rs['t'] as num).toInt() : 0;
    final thread = CommentThread(
      replies: replies,
      resolved: resolved,
      resolvedBy: resolved ? rs['a'] as String? : null,
      resolvedAt: resolved && t > 0 ? DateTime.fromMillisecondsSinceEpoch(t) : null,
    );
    return thread.isEmpty ? null : thread;
  }
}
