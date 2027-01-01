import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../core/app_version.dart';

/// Set with `--dart-define=STORE_BUILD=true` for the builds that go to a store (Play, App Store, Flathub, F-Droid): the stores bring
/// updates themselves, so such a build has no update check at all (no setting, no request). See docs/releasing.md.
const storeBuild = bool.fromEnvironment('STORE_BUILD');

/// Where the newest release (not a pre-release, not a draft) of the app is told.
final latestReleaseUrl = Uri.parse('https://api.github.com/repos/nfa04/notation/releases/latest');

/// Whether the update check exists in this build: not in a store build (the store updates the app) and not in the browser (the web
/// version is always the newest). Both are passed in so a test can try them.
bool updateCheckExists({bool store = storeBuild, bool web = kIsWeb}) => !store && !web;

/// The numbers of a version such as `0.10.2` or `v0.2.0+5` (a leading `v`, a build number after `+` and a pre-release tag after `-` are
/// left out), or null when it is not made of numbers.
List<int>? parseSemver(String version) {
  var v = version.trim();
  if (v.startsWith('v') || v.startsWith('V')) v = v.substring(1);
  v = v.split('+').first.split('-').first;
  final parts = v.split('.');
  if (parts.length > 4) return null;
  final numbers = <int>[];
  for (final p in parts) {
    final n = int.tryParse(p);
    if (n == null || n < 0) return null;
    numbers.add(n);
  }
  return numbers;
}

/// Negative when [a] is the older version, zero when they are the same, positive when [a] is newer; null when one is not a version.
/// Build numbers do not count (`0.2.0+5` is `0.2.0`), a missing number is zero (`1.2` is `1.2.0`).
int? compareVersions(String a, String b) {
  final x = parseSemver(a), y = parseSemver(b);
  if (x == null || y == null) return null;
  final n = x.length > y.length ? x.length : y.length;
  for (var i = 0; i < n; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d;
  }
  return 0;
}

/// Whether [latest] is a newer version than [current]. False when either is no version (an unknown own version never nags).
bool isNewerVersion(String latest, String current) => (compareVersions(latest, current) ?? 0) > 0;

/// Whether a day has passed since the last check ([last] null: never checked). A last check in the future (the clock was changed) is due.
bool updateCheckDue(DateTime? last, DateTime now) => last == null || last.isAfter(now) || now.difference(last) >= const Duration(days: 1);

/// What a release says: its version (without a leading `v`) and the page to read about it.
typedef ReleaseInfo = ({String version, Uri url});

/// What the answer of GitHub says (the body of `releases/latest`, as text or already decoded), or null when it is no JSON, has no version
/// as `tag_name`, or its `html_url` is not a web page.
ReleaseInfo? parseLatestRelease(Object? body) {
  try {
    final json = body is String ? jsonDecode(body) : body;
    if (json is! Map) return null;
    final tag = json['tag_name'];
    final page = json['html_url'];
    if (tag is! String || page is! String || parseSemver(tag) == null) return null;
    final url = Uri.tryParse(page);
    if (url == null || url.scheme != 'https' || url.host.isEmpty) return null;
    return (version: tag.trim().replaceFirst(RegExp('^[vV]'), ''), url: url);
  } catch (_) {
    return null;
  }
}

/// Asks GitHub for the newest release and gives the body of the answer; throws when it cannot (offline, a limit, a status that is no 200).
typedef ReleaseFetcher = Future<Object?> Function();

/// The one request of the update check. Only a generic `User-Agent` goes with it (GitHub wants one): no id, no version, no cookies.
Future<Object?> fetchLatestRelease() async {
  final r = await Dio(BaseOptions(connectTimeout: const Duration(seconds: 15), receiveTimeout: const Duration(seconds: 15), responseType: ResponseType.plain))
      .getUri<String>(latestReleaseUrl, options: Options(headers: const {'User-Agent': 'Notation-update-check', 'Accept': 'application/vnd.github+json'}));
  if (r.statusCode != 200) throw StateError('GitHub answered ${r.statusCode}');
  return r.data;
}

/// The opt-in check for a newer version of a sideloaded build (a download from the release page, not from a store).
///
/// Off until the person turns it on. When on, it asks GitHub at most once a day (the time of the last try is kept, a failed try counts
/// too, so nothing is ever retried in a loop) and remembers the newest version it was told. Every failure is silent.
class UpdateCheck extends ChangeNotifier {
  static const kOn = 'update_check_on';
  static const kLast = 'update_check_last';
  static const kFound = 'update_check_found';
  static const kDismissed = 'update_check_dismissed';

  /// The check the app uses (set in `main`; null where there is none: a store build, the browser, tests that do not need it).
  static UpdateCheck? instance;

  final Future<String?> Function(String key) _get;
  final Future<void> Function(String key, String value) _set;
  final ReleaseFetcher _fetch;
  final DateTime Function() _clock;

  /// Whether this build has the check at all; a store build has not, and shows no setting.
  final bool exists;

  UpdateCheck(this._get, this._set, {ReleaseFetcher? fetch, DateTime Function()? clock, bool? exists, String Function()? currentVersion})
      : _fetch = fetch ?? fetchLatestRelease,
        _clock = clock ?? DateTime.now,
        exists = exists ?? updateCheckExists(),
        _current = currentVersion ?? (() => appVersion.name);

  final String Function() _current;

  bool _on = false;
  ReleaseInfo? _found;
  String? _dismissed;
  bool _checking = false;

  /// Whether the person turned the check on.
  bool get on => exists && _on;

  /// The newest version that is newer than this app, or null (none known, or the app is up to date).
  ReleaseInfo? get newer {
    final f = _found;
    if (!exists || !_on || f == null) return null;
    return isNewerVersion(f.version, _current()) ? f : null;
  }

  /// Whether the notice on the dashboard shows: a newer version the person did not dismiss yet.
  bool get noticeVisible => newer != null && newer!.version != _dismissed;

  /// Reads what was kept. Never throws.
  Future<void> load() async {
    try {
      _on = await _get(kOn) == '1';
      _dismissed = await _get(kDismissed);
      final found = await _get(kFound);
      if (found != null && found.contains(' ')) {
        final i = found.indexOf(' ');
        final url = Uri.tryParse(found.substring(i + 1));
        if (url != null && url.scheme == 'https') _found = (version: found.substring(0, i), url: url);
      }
    } catch (e) {
      debugPrint('The update check could not read its settings: $e');
    }
    notifyListeners();
  }

  /// Turns the check on or off. Turning it on asks at once (if a day has passed); turning it off forgets what was found.
  Future<void> setOn(bool value) async {
    if (!exists) return;
    _on = value;
    notifyListeners();
    await _set(kOn, value ? '1' : '0');
    if (value) await checkIfDue();
  }

  /// Asks GitHub when the check is on and a day has passed since the last try. Never throws, never asks twice at the same time.
  Future<void> checkIfDue() async {
    if (!on || _checking) return;
    _checking = true;
    try {
      final now = _clock();
      final lastMs = int.tryParse(await _get(kLast) ?? '');
      final last = lastMs == null ? null : DateTime.fromMillisecondsSinceEpoch(lastMs);
      if (!updateCheckDue(last, now)) return;
      // (written before the request: a try that fails is a try, it is not made again before tomorrow)
      await _set(kLast, now.millisecondsSinceEpoch.toString());
      final release = parseLatestRelease(await _fetch());
      if (release == null) throw const FormatException('the answer is no release');
      _found = release;
      await _set(kFound, '${release.version} ${release.url}');
      notifyListeners();
    } catch (e) {
      // (quietly: a line in the log of the device and nothing on screen)
      debugPrint('The update check failed: $e');
    } finally {
      _checking = false;
    }
  }

  /// Hides the notice on the dashboard for this version (a newer one shows it again).
  Future<void> dismissNotice() async {
    final f = newer;
    if (f == null) return;
    _dismissed = f.version;
    notifyListeners();
    await _set(kDismissed, f.version);
  }
}
