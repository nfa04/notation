// Takes out the files of lib/ that only export another: every import of one names the real file, and the file goes.
//
//   dart run tool/no_reexports.dart                 do it; run again, it changes nothing
//   dart run tool/no_reexports.dart --write-table   write tool/no_reexports_table.txt again from the tree as it is
//
// The table says where each of them leads, so that the script also works on a branch where the files are gone already (see
// docs/development.md). Only the quoted address of a directive is replaced; the rest of the line stays. Also changed: the paths named
// as strings in test/core_imports_test.dart, test/pure_parts_test.dart and docs/. Conditional exports (web, ffi) are not in the table
// and stay. What docs/ and comments say about these files in words is in tool/no_reexports_words.patch.
import 'dart:io';

import 'package:path/path.dart' as p;

const tablePath = 'tool/no_reexports_table.txt';
const _roots = ['lib', 'test', 'tool', 'integration_test'];
const _content = 'package:notation_content/';

/// Where a file that only exports leads: [to] is `lib/...` or `package:...`, [show] the names of it that were passed on (empty: all).
typedef Target = ({String to, List<String> show});

final _directive = RegExp(r'^[ \t]*(import|export)[ \t\r\n]+[^;]*;[^\n]*\n?', multiLine: true);
final _quoted = RegExp('''(['"])([^'"\\n]+\\.dart)\\1''');

String _slashes(String path) => path.replaceAll(r'\', '/');

/// What the address [uri] written in [file] leads to: `lib/...` for a file of the app, else the address itself.
String resolve(String file, String uri) {
  if (uri.startsWith('package:notes/')) return 'lib/${uri.substring('package:notes/'.length)}';
  if (uri.contains(':')) return uri;
  return p.posix.normalize(p.posix.join(p.posix.dirname(file), uri));
}

/// The targets of [file] if it does nothing but export, without a condition; else null.
List<Target>? exportsOnly(String file) {
  final source = File(file).readAsStringSync();
  final out = <Target>[];
  for (final m in _directive.allMatches(source)) {
    final text = m.group(0)!;
    if (m.group(1) != 'export' || text.contains(RegExp(r'\bif\b\s*\('))) return null;
    final uri = _quoted.firstMatch(text)!.group(2)!;
    final show = RegExp(r'\bshow\s+([^;]*);').firstMatch(text)?.group(1);
    if (text.contains(RegExp(r'\bhide\b'))) return null;
    out.add((to: resolve(file, uri), show: [for (final n in show?.split(',') ?? const <String>[]) n.trim()]));
  }
  final rest = source.replaceAll(_directive, '').split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty && !l.startsWith('//') && !l.startsWith('library'));
  return out.isEmpty || rest.isNotEmpty ? null : out;
}

Iterable<String> _dartFiles(String root) => !Directory(root).existsSync()
    ? const []
    : [for (final e in Directory(root).listSync(recursive: true)) if (e is File && e.path.endsWith('.dart')) _slashes(e.path)]..sort();

Map<String, List<Target>> tableFromTree() {
  final found = <String, List<Target>>{for (final f in _dartFiles('lib')) f: ?exportsOnly(f)};
  // (one that leads to another of them leads to where that one leads)
  List<Target> follow(Target t) {
    final next = found[t.to];
    if (next == null) return [t];
    return [for (final n in next) for (final r in follow(n)) (to: r.to, show: t.show.isEmpty ? r.show : t.show)];
  }

  return {for (final e in found.entries) e.key: [for (final t in e.value) ...follow(t)]};
}

void writeTable(Map<String, List<Target>> table) => File(tablePath).writeAsStringSync([
      '# <file that only exports> <where it leads> [names passed on]. Written by `dart run tool/no_reexports.dart --write-table`.',
      for (final e in table.entries)
        for (final t in e.value) '${e.key} ${t.to}${t.show.isEmpty ? '' : ' ${t.show.join(',')}'}',
      '',
    ].join('\n'));

Map<String, List<Target>> readTable() {
  final out = <String, List<Target>>{};
  for (final line in File(tablePath).readAsLinesSync()) {
    if (line.isEmpty || line.startsWith('#')) continue;
    final parts = line.split(' ');
    (out[parts[0]] ??= []).add((to: parts[1], show: parts.length > 2 ? parts[2].split(',') : const []));
  }
  return out;
}

/// The address of [to] as [file] writes it, in the style of [old].
String _address(String file, String old, String to) {
  if (to.startsWith('package:')) return to;
  if (old.startsWith('package:')) return 'package:notes/${to.substring('lib/'.length)}';
  return p.posix.relative(to, from: p.posix.dirname(file));
}

/// [source] (the text of [file]) with every directive that names a file of [table] naming the real one.
String rewrite(String file, String source, Map<String, List<Target>> table) {
  final code = source.replaceAll(_directive, '');
  // what each directive becomes: one, or one for each of the targets
  final becomes = source.replaceAllMapped(_directive, (m) {
    final text = m.group(0)!;
    // (a conditional import names its files behind the condition: all of them are looked at)
    final hits = [for (final q in _quoted.allMatches(text)) if (table.containsKey(resolve(file, q.group(2)!))) q];
    if (hits.isEmpty) return text;
    String put(RegExpMatch q, String to, String directive) => directive.replaceFirst(q.group(0)!, '${q.group(1)}${_address(file, q.group(2)!, to)}${q.group(1)}');
    final targets = table[resolve(file, hits.first.group(2)!)]!;
    if (targets.length == 1) {
      return hits.fold(text, (line, q) => put(q, table[resolve(file, q.group(2)!)]!.single.to, line));
    }
    // several targets: one directive for each whose names the file uses, showing those (a file that narrows or prefixes them is left
    // with its own words on every line, and the analyzer says what is too much)
    final narrowed = text.contains(RegExp(r'\b(show|hide|as)\b'));
    final lines = <String>[];
    for (final t in targets) {
      final used = m.group(1) == 'export' ? t.show : [for (final n in t.show) if (RegExp('\\b$n\\b').hasMatch(code)) n];
      if (used.isNotEmpty) lines.add(put(hits.first, t.to, narrowed ? text : text.replaceFirst(';', ' show ${used.join(', ')};')));
    }
    return lines.join();
  });
  if (becomes == source) return source;
  // two directives that are now the same are one, and a line with `show` of what is imported whole already goes
  final whole = {for (final m in _directive.allMatches(becomes)) if (RegExp('''^import\\s+['"][^'"]+['"];''').hasMatch(m.group(0)!.trim())) _quoted.firstMatch(m.group(0)!)?.group(2)};
  final had = [for (final m in _directive.allMatches(source)) m.group(0)!.trim()];
  final seen = <String>{};
  return becomes.replaceAllMapped(_directive, (m) {
    final text = m.group(0)!.trim();
    if (!had.contains(text) && text.startsWith('import') && text.contains(' show ') && whole.contains(_quoted.firstMatch(text)?.group(2) ?? text)) return '';
    return seen.add(text) || had.where((h) => h == text).length > 1 ? m.group(0)! : '';
  });
}

/// The paths named as strings (`lib/...`) in [source], replaced where the table has one target.
String _rename(String source, Map<String, List<Target>> table) {
  var out = source;
  for (final e in table.entries) {
    if (e.value.length != 1) continue;
    final to = e.value.single.to;
    final path = to.startsWith(_content) ? 'packages/notation_content/lib/${to.substring(_content.length)}' : to;
    out = out.replaceAll(RegExp('(?<![A-Za-z0-9_]/)${RegExp.escape(e.key)}'), path);
  }
  return out;
}

void main(List<String> args) {
  if (args.contains('--write-table')) {
    final table = tableFromTree();
    writeTable(table);
    stdout.writeln('${table.length} files in $tablePath');
    return;
  }
  final table = readTable();
  // a file that has code of its own by now, or leads elsewhere, is left alone, with everything that imports it
  final now = tableFromTree();
  String text(List<Target> t) => t.map((e) => '${e.to} ${e.show.join(',')}').join(';');
  for (final file in [...table.keys]) {
    if (File(file).existsSync() && (now[file] == null || text(now[file]!) != text(table[file]!))) {
      stderr.writeln('LEFT: $file is not what the table says');
      table.remove(file);
    }
  }
  for (final file in now.keys.where((f) => !table.containsKey(f))) {
    stderr.writeln('NOT IN THE TABLE: $file only exports');
  }

  var changed = 0;
  void put(String path, String Function(String) change) {
    final before = File(path).readAsStringSync(), after = change(before);
    if (after == before) return;
    File(path).writeAsStringSync(after);
    changed++;
  }

  for (final root in _roots) {
    for (final file in _dartFiles(root)) {
      if (!table.containsKey(file)) put(file, (s) => rewrite(file, s, table));
    }
  }
  if (File('test/core_imports_test.dart').existsSync()) put('test/core_imports_test.dart', (s) => _rename(s, table));
  // (that list is of the files of lib/ that are plain themselves: one that is gone is taken off it, the package has checks of its own)
  if (File('test/pure_parts_test.dart').existsSync()) {
    put('test/pure_parts_test.dart', (s) => [for (final line in s.split('\n')) if (!table.keys.any((k) => line == "  '$k',")) line].join('\n'));
  }
  for (final e in Directory('docs').listSync(recursive: true)) {
    if (e is File && e.path.endsWith('.md')) put(e.path, (s) => _rename(s, table));
  }
  var gone = 0;
  for (final file in table.keys) {
    if (!File(file).existsSync()) continue;
    File(file).deleteSync();
    gone++;
  }
  stdout.writeln('$changed files changed, $gone removed.');
}
