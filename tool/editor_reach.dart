// How much of the note editor's private state is shared: test/editor_reach.txt, checked by test/editor_reach_test.dart. It may only get
// smaller. The editor is one state class (lib/screens/fixed_page_note_editor.dart) whose private members its part files and its *Host
// adapters reach at will; this lists
//
//   field    an instance field declared in the state class itself
//   part     a private member of the state class that a part file names
//   host     a private member of the state that a *Host adapter reaches
//
//   dart run tool/editor_reach.dart           take out what is gone; adds nothing
//   dart run tool/editor_reach.dart --allow   also add what is new (say why in the commit)
//
// It reads the text and does not resolve names: a local variable called like a member of the state counts as reaching it.
import 'dart:io';

const reachBaseline = 'test/editor_reach.txt';
const _dir = 'lib/screens';
const _main = '$_dir/fixed_page_note_editor.dart';
const _state = 'class _FixedPageNoteEditorState ';

/// [source] with comments and the contents of strings blanked (what is put into a string with `$` is kept).
String code(String source) {
  final out = StringBuffer();
  var i = 0;
  // the quotes of the strings the reader is inside of, and for each how many braces of an interpolation are open
  final strings = <({String quote, bool raw})>[];
  final braces = <int>[];
  bool at(String s) => source.startsWith(s, i);
  while (i < source.length) {
    final inString = strings.isNotEmpty && braces.length < strings.length;
    if (inString) {
      final s = strings.last;
      if (at(s.quote)) {
        i += s.quote.length;
        strings.removeLast();
        out.write("'");
      } else if (!s.raw && at(r'\')) {
        i += 2;
      } else if (!s.raw && at(r'${')) {
        braces.add(0);
        out.write(' ');
        i += 2;
      } else if (!s.raw && at(r'$')) {
        final name = RegExp(r'[A-Za-z_]\w*').matchAsPrefix(source, i + 1);
        if (name != null) out.write(' ${name[0]} ');
        i += 1 + (name?[0]!.length ?? 0);
      } else {
        if (at('\n')) out.write('\n');
        i++;
      }
      continue;
    }
    if (at('//')) {
      final end = source.indexOf('\n', i);
      i = end < 0 ? source.length : end;
    } else if (at('/*')) {
      final end = source.indexOf('*/', i + 2);
      i = end < 0 ? source.length : end + 2;
    } else if (at("'") || at('"')) {
      final c = source[i];
      final quote = source.startsWith(c * 3, i) ? c * 3 : c;
      final raw = i > 0 && source[i - 1] == 'r' && (i < 2 || !RegExp(r'\w').hasMatch(source[i - 2]));
      strings.add((quote: quote, raw: raw));
      i += quote.length;
      out.write("'");
    } else {
      final c = source[i];
      if (braces.isNotEmpty) {
        if (c == '{') braces.last++;
        if (c == '}') {
          if (braces.last == 0) {
            braces.removeLast();
            out.write(' ');
            i++;
            continue;
          }
          braces.last--;
        }
      }
      out.write(c);
      i++;
    }
  }
  return out.toString();
}

/// The members of the class that begins at [from] in [text] (which has been through [code]), one string each.
List<String> _members(String text, int from) {
  final out = <String>[];
  var i = text.indexOf('{', from) + 1, start = i, depth = 0;
  var assigned = false;
  for (; i < text.length; i++) {
    final c = text[i];
    if (c == '{' || c == '(' || c == '[') {
      depth++;
    } else if (c == '}' || c == ')' || c == ']') {
      depth--;
      if (depth < 0) break;
      // (a method or a block body ends the member; the braces of a value that is assigned or of an arrow do not)
      if (depth == 0 && c == '}' && !assigned) {
        out.add(text.substring(start, i + 1));
        start = i + 1;
      }
    } else if (depth == 0 && c == '=') {
      assigned = true;
    } else if (depth == 0 && c == ';') {
      out.add(text.substring(start, i + 1));
      start = i + 1;
      assigned = false;
    }
  }
  return out;
}

/// The private names [member] declares, and whether they are instance fields.
({List<String> names, bool field}) _declared(String member) {
  final m = member.replaceAll(RegExp(r'@\w+(\([^)]*\))?'), ' ').trim();
  final accessor = RegExp(r'\b(get|set)\s+(\w+)').firstMatch(m);
  var depth = 0, angle = 0;
  final names = <String>[];
  var field = false, value = false;
  final token = RegExp(r'\w+|=>|==|<=|>=|.', dotAll: true);
  final tokens = [for (final t in token.allMatches(m)) t[0]!].where((t) => t.trim().isNotEmpty).toList();
  if (accessor != null && m.indexOf(accessor[0]!) < (m.contains('=') ? m.indexOf('=') : m.length) && !m.substring(0, accessor.start).contains('(')) {
    return (names: [if (accessor[2]!.startsWith('_')) accessor[2]!], field: false);
  }
  for (var k = 0; k < tokens.length; k++) {
    final t = tokens[k], next = k + 1 < tokens.length ? tokens[k + 1] : ';';
    if (t == '(' || t == '[' || t == '{') depth++;
    if (t == ')' || t == ']' || t == '}') depth--;
    if (!value && t == '<') angle++;
    if (!value && t == '>') angle--;
    if (depth == 0 && angle <= 0 && t == '=') value = true;
    if (depth == 0 && value && t == ',') value = false;
    if (depth != 0 || angle > 0 || value) continue;
    final isName = RegExp(r'^[A-Za-z_]\w*$').hasMatch(t);
    if (!isName) continue;
    if (next == '(' || next == '<' && t.startsWith('_') && m.contains(RegExp('$t<[^;=]*>\\s*\\('))) {
      // (a method: its name is the word before the list of what it is given; `Function(` is part of a type)
      if (t == 'Function') continue;
      if (t.startsWith('_')) names.add(t);
      break;
    }
    if (next == '=' || next == ';' || next == ',') {
      field = true;
      if (t.startsWith('_')) names.add(t);
    }
  }
  return (names: names, field: field && !RegExp(r'^\s*(static|const)\b').hasMatch(m));
}

/// The three lists, each sorted.
Map<String, List<String>> editorReach() {
  final main = code(File(_main).readAsStringSync());
  final from = main.indexOf(_state);
  if (from < 0) throw StateError('$_state is not in $_main');
  final declared = <String>{}, fields = <String>{};
  for (final member in _members(main, from)) {
    final d = _declared(member);
    declared.addAll(d.names);
    if (d.field) fields.addAll(d.names);
  }
  bool names(String text, String name) => RegExp('(?<![\\w\$])${RegExp.escape(name)}(?![\\w\$])').hasMatch(text);
  final parts = [for (final m in RegExp(r"^part '([^']*)';", multiLine: true).allMatches(File(_main).readAsStringSync())) code(File('$_dir/${m[1]}').readAsStringSync())];
  final inParts = parts.join('\n');
  // (the adapters are the classes after the state that hold it as `_s`)
  final hosts = <String>{for (final m in RegExp(r'\b_s\.(_\w+)').allMatches(main)) m[1]!};
  return {
    'field': fields.toList()..sort(),
    'part': [for (final n in declared) if (names(inParts, n)) n]..sort(),
    'host': hosts.toList()..sort(),
  };
}

Map<String, Set<String>> readReach() {
  final out = <String, Set<String>>{'field': {}, 'part': {}, 'host': {}};
  for (final line in File(reachBaseline).readAsLinesSync()) {
    if (line.startsWith('#') || line.trim().isEmpty) continue;
    final [kind, name] = line.split(' ');
    out[kind]!.add(name);
  }
  return out;
}

String reachText(Map<String, List<String>> reach) => [
      '# What the note editor\'s state shares with its parts and adapters, checked by test/editor_reach_test.dart. The list may only get',
      '# shorter. Written by `dart run tool/editor_reach.dart`.',
      '# ${[for (final e in reach.entries) '${e.key}: ${e.value.length}'].join(', ')}',
      for (final e in reach.entries)
        for (final n in e.value) '${e.key} $n',
      '',
    ].join('\n');

void main(List<String> args) {
  if (args.any((a) => a != '--allow')) {
    stderr.writeln('unknown argument: ${args.join(' ')}');
    exit(64);
  }
  final found = editorReach();
  final first = !File(reachBaseline).existsSync();
  final old = first ? {for (final e in found.entries) e.key: e.value.toSet()} : readReach();
  var refused = false;
  final out = <String, List<String>>{};
  for (final e in found.entries) {
    final added = [for (final n in e.value) if (!old[e.key]!.contains(n)) n];
    if (added.isNotEmpty && !args.contains('--allow')) {
      stderr.writeln('Not added (${e.key}; keep it in a class of its own, or pass --allow): ${added.join(', ')}');
      refused = true;
    }
    out[e.key] = args.contains('--allow') ? e.value : [for (final n in e.value) if (old[e.key]!.contains(n)) n];
  }
  File(reachBaseline).writeAsStringSync(reachText(out));
  stdout.writeln([for (final e in out.entries) '${e.key}: ${e.value.length}'].join(', '));
  if (refused) exit(1);
}
