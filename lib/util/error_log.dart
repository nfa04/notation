import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File, FileMode, Platform;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/app_version.dart';

/// A small log of the errors the app ran into, kept on the device and nowhere else, unless the person turned it off ([enabled],
/// on by default: a switch in the settings, kept as a marker file beside the log so that it is known before anything else starts): two
/// files of at most [maxBytes] each (the current one and the one before), in the app's support folder. Only the text of the error and its stack are written, never what a note says.
/// Nothing is sent: after a run that ended with errors the person may look at the report, edit it and send it themselves (see
/// widgets/crash_banner.dart). On the web the entries stay in memory.
///
/// A marker file is written when the app starts and removed when it is closed in the proper way; one that is still there at the next
/// start means the app did not end the way it should, and [pendingReport] then says what was logged since.
class ErrorLog {
  /// Where the files go; defaults to the app's support folder.
  final Future<Directory> Function() _directory;
  final DateTime Function() _clock;
  final bool _memoryOnly;
  final String Function() _platform;
  final int maxBytes;

  /// Most lines of an error's text and stack that an entry keeps.
  static const maxEntryLines = 20;

  /// Whether errors are kept; null until [start] looked at the marker file (on unless the file that says it was turned off is there).
  bool? _enabled;

  /// Whether errors are kept (on by default).
  bool get enabled => _enabled ?? true;

  ErrorLog({Future<Directory> Function()? directory, DateTime Function()? clock, bool? memoryOnly, String Function()? platform, this.maxBytes = 256 * 1024, bool? enabled})
      : _enabled = enabled,
        _directory = directory ?? getApplicationSupportDirectory,
        _clock = clock ?? DateTime.now,
        _memoryOnly = memoryOnly ?? kIsWeb,
        _platform = platform ?? _thisPlatform;

  /// The log the app uses.
  static ErrorLog instance = ErrorLog();

  static String _thisPlatform() => kIsWeb ? 'web' : '${Platform.operatingSystem} ${Platform.operatingSystemVersion}'.replaceAll('\n', ' ');

  /// What an entry's first line starts with.
  static const entryMark = '## ';

  final List<String> _memory = [];
  Future<void> _queue = Future.value();
  Directory? _dir;

  /// The report of the run before, if it ended without being closed properly and logged errors (null otherwise, and once dismissed).
  String? pendingReport;

  String get _versionText => appVersion.name.isEmpty ? 'unknown' : (appVersion.build.isEmpty ? appVersion.name : '${appVersion.name}+${appVersion.build}');

  Future<File?> _file(String name) async {
    if (_memoryOnly) return null;
    try {
      final dir = _dir ??= await _directory();
      if (!await dir.exists()) await dir.create(recursive: true);
      return File(p.join(dir.path, name));
    } catch (_) {
      return null;
    }
  }

  Future<File?> get currentFile => _file('error_log.txt');
  Future<File?> get previousFile => _file('error_log.1.txt');
  Future<File?> get _marker => _file('running.marker');
  Future<File?> get _enabledFile => _file('error_log.disabled');

  /// Turns the log on or off, for good (the choice is kept as a file). Turning it off also empties it.
  Future<void> setEnabled(bool on) async {
    _enabled = on;
    if (!on) await clear();
    final f = await _enabledFile;
    if (f == null) return;
    try {
      if (on) {
        if (await f.exists()) await f.delete();
        if (_markerPath == null) await start();
      } else {
        await f.writeAsString('off', flush: true);
        cleanExit();
      }
    } catch (e) {
      debugPrint('The choice of the error log could not be kept: $e');
    }
  }

  /// Whether [start] saw that the run before was closed in the proper way, or ended out of sight ([setAway]). False when it was not, and when that cannot be told (the
  /// log is off, or there is no file to look at).
  bool get lastRunClosedProperly => _closedProperly;
  bool _closedProperly = false;

  /// Looks at the marker of the run before and writes this run's marker. Never throws.
  Future<void> start() => _serial(() async {
        try {
          if (_enabled == null) {
            final f = await _enabledFile;
            _enabled = !(f != null && await f.exists());
          }
          if (!enabled) return;
          final marker = await _marker;
          if (marker == null) return;
          DateTime? since;
          final left = await marker.exists();
          // (the time the run started, and on a second line that it was out of sight when it was last heard of, see [setAway])
          final lines = left ? (await marker.readAsString()).trim().split('\n') : const <String>[];
          if (_markerPath == null) _closedProperly = !left || (lines.length > 1 && lines[1] == _away); // (not the marker this run wrote itself)
          if (left) {
            since = DateTime.tryParse(lines.first) ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
          }
          if (since != null) {
            final entries = [
              for (final e in await _entries())
                if (!_timeOf(e)!.isBefore(since)) e
            ];
            if (entries.isNotEmpty) pendingReport = _report(entries);
          }
          _started = _clock().toUtc().toIso8601String();
          await marker.writeAsString(_started, flush: true);
          _markerPath = marker.path;
        } catch (e) {
          debugPrint('The error log could not be started: $e');
        }
      });

  /// Where this run's marker was written (known once [start] has written it), and what [start] wrote into it.
  String? _markerPath;
  String _started = '';
  static const _away = 'away';

  /// Notes in the marker that the app went out of sight ([away]) or is back in front. A phone stops apps that are out of sight without
  /// a word, so a run that ended there counts as closed properly ([lastRunClosedProperly]); [pendingReport] is the same either way.
  /// Never throws; written at once, as there may be no later moment.
  void setAway(bool away) {
    final path = _markerPath;
    if (path == null) return;
    try {
      final f = File(path);
      if (f.existsSync()) f.writeAsStringSync(away ? '$_started\n$_away' : _started, flush: true);
    } catch (e) {
      debugPrint('The error log could not be noted: $e');
    }
  }

  /// The app is closed in the proper way: the marker goes. Never throws. Done at once and without waiting (one small file): closing the
  /// window must not wait on the queue of writes, and the process may end right after.
  void cleanExit() {
    final path = _markerPath;
    if (path == null) return;
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  /// Forgets the report of the run before.
  void dismiss() => pendingReport = null;

  static final _authHeader = RegExp(r'(Authorization\s*[:=]\s*(?:(?:Bearer|Basic|Token)\s+)?)[^\s,;"\x27<>]+', caseSensitive: false);
  static final _bearerToken = RegExp(r'\b(Bearer\s+)[^\s,;"\x27<>]+', caseSensitive: false);
  static final _basicToken = RegExp(r'\b(Basic\s+)[A-Za-z0-9+/]{8,}={0,2}\b');
  static final _notationPayload = RegExp(r'(notation://[^\s?#"\x27<>]*?)([?#])[^\s"\x27<>]+', caseSensitive: false);
  static final _sensitiveQueryParam = RegExp(
    r'([?&#](?:token|code|key|secret|password|access_token|refresh_token|sig|x-amz-signature)=)[^&\s#"\x27<>]+',
    caseSensitive: false,
  );
  static final _unixHomePath = RegExp(r'(/(?:Users|home)/)[^/\s:)"\x27<>]+');
  static final _windowsHomePath = RegExp(r'([A-Za-z]:[/\\]Users[/\\])[^/\\\s:)"\x27<>]+', caseSensitive: false);

  /// Scrubs credentials, `notation://` payloads, sensitive HTTP(S) query parameters, and OS home-directory usernames from [input].
  static String redact(String input) {
    if (input.isEmpty) return input;
    var out = input;
    out = out.replaceAllMapped(_authHeader, (m) => '${m.group(1)}[redacted]');
    out = out.replaceAllMapped(_bearerToken, (m) => '${m.group(1)}[redacted]');
    out = out.replaceAllMapped(_basicToken, (m) => '${m.group(1)}[redacted]');
    out = out.replaceAllMapped(_notationPayload, (m) => '${m.group(1)}${m.group(2)}[redacted]');
    out = out.replaceAllMapped(_sensitiveQueryParam, (m) => '${m.group(1)}[redacted]');
    out = out.replaceAllMapped(_unixHomePath, (m) => '${m.group(1)}[redacted]');
    out = out.replaceAllMapped(_windowsHomePath, (m) => '${m.group(1)}[redacted]');
    return out;
  }

  /// Notes an error. Returns at once; the write happens in turn after the ones before. Never throws.
  Future<void> record(Object error, StackTrace? stack, {String? context}) {
    if (_enabled == false) return Future.value();
    String text;
    try {
      final at = _clock().toUtc().toIso8601String();
      var lines = redact('$error\n${stack ?? ''}').trimRight().split('\n');
      var cutLines = false;
      if (lines.length > maxEntryLines) {
        lines = lines.sublist(0, maxEntryLines);
        cutLines = true;
      }
      var body = lines.join('\n') + (cutLines ? '\n[cut]' : '');
      if (body.length > maxBytes ~/ 4) body = '${body.substring(0, maxBytes ~/ 4)}\n[cut]';
      final safeContext = context == null ? null : redact(context);
      text = '$entryMark$at v$_versionText ${_platform()}${safeContext == null ? '' : ' [$safeContext]'}\n$body\n';
    } catch (_) {
      return Future.value();
    }
    return _serial(() async {
      try {
        if (!enabled) return; // (not looked at yet, or turned off while this waited)
        if (_memoryOnly) {
          _memory.add(text);
          var size = _memory.fold<int>(0, (a, b) => a + b.length);
          while (_memory.length > 1 && size > maxBytes) {
            size -= _memory.removeAt(0).length;
          }
          return;
        }
        final file = await currentFile;
        if (file == null) return;
        final bytes = utf8.encode(text);
        if (await file.exists() && await file.length() + bytes.length > maxBytes) {
          final previous = await previousFile;
          if (previous != null) await file.rename(previous.path); // (replaces the one before it)
        }
        await file.writeAsBytes(bytes, mode: FileMode.append, flush: true);
      } catch (e) {
        debugPrint('The error log could not be written: $e');
      }
    });
  }

  /// Runs [job] after everything before it; a failure of it is not passed on.
  Future<void> _serial(Future<void> Function() job) {
    final next = _queue.then((_) => job()).catchError((Object _) {});
    _queue = next;
    return next;
  }

  /// Waits until everything noted so far is written.
  Future<void> flush() => _serial(() async {});

  /// The entries, oldest first (the file before, then the current one).
  Future<List<String>> _entries() async {
    final text = StringBuffer();
    if (_memoryOnly) {
      for (final e in _memory) {
        text.write(e);
      }
    } else {
      for (final f in [await previousFile, await currentFile]) {
        try {
          if (f != null && await f.exists()) text.write(utf8.decode(await f.readAsBytes(), allowMalformed: true));
        } catch (_) {}
      }
    }
    final out = <String>[];
    StringBuffer? one;
    for (final line in const LineSplitter().convert(text.toString())) {
      if (_timeOf(line) != null) {
        if (one != null) out.add(one.toString());
        one = StringBuffer();
      }
      one?.writeln(line);
    }
    if (one != null) out.add(one.toString());
    return out;
  }

  /// The time an entry starts with (null for any other line).
  static DateTime? _timeOf(String entry) {
    if (!entry.startsWith(entryMark)) return null;
    final end = entry.indexOf(' ', entryMark.length);
    return DateTime.tryParse(entry.substring(entryMark.length, end < 0 ? entry.length : end));
  }

  String _header() => 'Notation $_versionText, ${_platform()}\n';

  String _report(List<String> entries) => '${_header()}\n${entries.join('\n')}';

  /// The text for "Copy diagnostics": the version, the platform and the last [lines] lines of the log.
  Future<String> diagnostics({int lines = 200}) async {
    await flush();
    final all = [for (final e in await _entries()) ...const LineSplitter().convert(e)];
    final last = all.length > lines ? all.sublist(all.length - lines) : all;
    return '${_header()}\n${last.join('\n')}\n';
  }

  /// Empties the log (the marker stays).
  Future<void> clear() => _serial(() async {
        _memory.clear();
        try {
          for (final f in [await previousFile, await currentFile]) {
            if (f != null && await f.exists()) await f.delete();
          }
        } catch (_) {}
      });

  /// The address that opens a new issue on GitHub with [title] and [body] filled in, the body cut so that the whole address stays within
  /// [maxLength] (browsers and servers refuse longer ones).
  static Uri issueUrl(String title, String body, {int maxLength = 7000}) {
    final safeTitle = redact(title);
    final safeBody = redact(body);
    Uri make(String b) => Uri.parse('https://github.com/nfa04/notation/issues/new?title=${Uri.encodeQueryComponent(safeTitle)}&body=${Uri.encodeQueryComponent(b)}');
    var url = make(safeBody);
    if (url.toString().length <= maxLength) return url;
    const note = '\n[cut: the report was too long for the address]';
    var cut = safeBody.length;
    while (cut > 0) {
      cut = (cut - ((url.toString().length - maxLength) ~/ 9 + 1)).clamp(0, safeBody.length);
      var piece = safeBody.substring(0, cut);
      // (not in the middle of a character that takes two units)
      if (piece.isNotEmpty && piece.codeUnitAt(piece.length - 1) >= 0xD800 && piece.codeUnitAt(piece.length - 1) <= 0xDBFF) piece = piece.substring(0, piece.length - 1);
      url = make('$piece$note');
      if (url.toString().length <= maxLength) break;
    }
    return url;
  }
}
