/// The version of the app. It is written in one place only, `version:` in pubspec.yaml (`0.1.0+4`: the name, then the build number):
/// the native builds take it from there, so do the release workflows, the Windows installer and the AltStore source, and the app reads
/// the same file, which is one of its assets, when it starts ([main] sets [appVersion] with [parseAppVersion]).
library;

/// What the app is, e.g. `0.1.0`, and its build number, e.g. `4` (empty until the pubspec was read, and in tests that do not read it).
({String name, String build}) appVersion = (name: '', build: '');

/// The version that [pubspec] (the text of pubspec.yaml) gives, or empty strings when it has none.
({String name, String build}) parseAppVersion(String pubspec) {
  final m = RegExp(r'^version:\s*([0-9A-Za-z.\-]+)(?:\+(\d+))?\s*$', multiLine: true).firstMatch(pubspec);
  return (name: m?.group(1) ?? '', build: m?.group(2) ?? '');
}
