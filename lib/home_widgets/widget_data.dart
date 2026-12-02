import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/repo_changes.dart';
import '../data/task_repository.dart';

/// Writes what the home-screen widgets show (today's open to-dos) where the platform's widgets can read it: a small JSON text that the
/// Android side keeps in its preferences and the iOS side in the App Group's defaults. The widgets never open the database.
///
/// The text is `{"v":1,"day":"2026-12-02","tasks":[{"id","title","due":"2026-12-02"}],"more":0}`. It holds the open tasks that are due
/// today or earlier, or tomorrow (so that after midnight the widget still has the day's tasks without the app running: the widgets
/// show the ones due on or before their own today). Undated tasks are not "today's".
class WidgetData {
  /// The most tasks put in the text; the rest are only counted in `more`.
  static const maxTasks = 20;

  static const channel = MethodChannel('notation/widgets');

  final TaskRepository tasks;
  final Stream<RepoChange> changes;
  final DateTime Function() now;

  /// Hands the text to the platform.
  final Future<void> Function(String json) send;

  /// Whether this platform has home-screen widgets at all; elsewhere nothing is written.
  final bool supported;

  final Duration delay;

  WidgetData(
    this.tasks, {
    Stream<RepoChange>? changes,
    DateTime Function()? now,
    Future<void> Function(String json)? send,
    bool? supported,
    this.delay = const Duration(milliseconds: 600),
  })  : changes = changes ?? RepoChanges.shared.stream,
        now = now ?? DateTime.now,
        send = send ?? _platformSend,
        supported = supported ?? _onPhone();

  // (the system the app runs on, not the look it is drawn with: a phone layout on a desktop, as in the tests, has no home screen)
  static bool _onPhone() => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static Future<void> _platformSend(String json) async {
    try {
      await channel.invokeMethod<void>('publish', {'json': json});
    } on MissingPluginException {
      // (no widgets on this build)
    }
  }

  StreamSubscription<RepoChange>? _sub;
  Timer? _timer;
  bool _disposed = false;

  /// Writes the text now and again after every change of the tasks. Does nothing where [supported] is false.
  void start() {
    if (!supported || _sub != null || _disposed) return;
    _sub = changes.where((c) => c.kind == RepoKind.task).listen((_) => _schedule());
    _schedule(immediate: true);
  }

  void _schedule({bool immediate = false}) {
    _timer?.cancel();
    _timer = Timer(immediate ? Duration.zero : delay, () => unawaited(publish()));
  }

  /// Reads the tasks and hands the text over (once; [start] does it on every change).
  Future<void> publish() async {
    if (!supported || _disposed) return;
    try {
      final json = encode(await tasks.listTasks(), now());
      if (_disposed) return;
      await send(json);
    } catch (_) {
      // (the widgets keep what they had)
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _sub?.cancel();
    _sub = null;
  }

  /// The text for [all] at time [at]: open tasks due today or earlier or tomorrow, in the order the repository gives them.
  static String encode(List<Task> all, DateTime at) {
    final today = dayOf(at);
    final limit = DateTime(today.year, today.month, today.day + 1);
    final shown = <Task>[
      for (final t in all)
        if (!t.done && t.dueDate != null && !dayOf(t.dueDate!).isAfter(limit)) t,
    ];
    String key(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return jsonEncode({
      'v': 1,
      'day': key(today),
      'tasks': [
        for (final t in shown.take(maxTasks)) {'id': t.id, 'title': t.title, 'due': key(dayOf(t.dueDate!))},
      ],
      'more': shown.length > maxTasks ? shown.length - maxTasks : 0,
    });
  }
}
