/// Finds the keys of the `settings` table that the code of the app reads and writes (see test/core/setting_registry_test.dart). Plain Dart
/// that reads the sources, so it goes by how the code is written: a call on something named `...settings`, on a function that was handed
/// the settings' `get` or `set`, or raw SQL on the table.
library;

import 'dart:io';

/// A key as the code writes it: [key] with `*` where a part is made when the app runs, at [where] (`file:line`).
typedef FoundKey = ({String key, String where});

/// A call whose key could not be told from the source, as `file: expression`.
typedef UnclearKey = ({String call, String where});

class SettingKeyScan {
  final found = <FoundKey>[];
  final unclear = <UnclearKey>[];

  /// name -> expression of the constants, getters and one-line functions that give a key, per file.
  final _named = <String, Map<String, List<String>>>{};

  /// The file each class is in.
  final _classes = <String?, String>{};

  static final _definition = RegExp(
      r"""\b(\w+)(?:\([^()\n]*\))?\s*(?:=>|=)\s*((?:\w+\s*\?\s*)?'(?:[^'\\\n]|\\.)*'(?:\s*:\s*'(?:[^'\\\n]|\\.)*')?)""");
  static final _alias = RegExp(r'\bconst\s+(?:String\s+)?(\w+)\s*=\s*((?:\w+\.)?\w+)\s*;');

  static final _methods = r'(?:get|set|remove|setFromSync|withPrefix|watchPrefix|announceChanged)';
  static final _wrappers = RegExp(r'Function\(String(?: key)?(?:, String value)?\)\??\s+_?(?:read|write|get|set|readSetting|writeSetting)\b|this\._read, this\._write|DeviceBook\(this\._read');
  static final _wrapperCall = RegExp(r'(?<![\w.])(_read|_write|_get|_set|_readSetting|_writeSetting|get)(?:\?\.call)?\(');

  /// Scans the Dart files under [root] (`lib`).
  static SettingKeyScan of(String root) {
    final scan = SettingKeyScan();
    final sources = <String, String>{
      for (final f in Directory(root).listSync(recursive: true))
        if (f is File && f.path.endsWith('.dart') && !f.path.replaceAll(r'\', '/').contains('/l10n/'))
          f.path.replaceAll(r'\', '/').substring(root.length + 1): _withoutComments(f.readAsStringSync()),
    };
    for (final MapEntry(key: file, value: source) in sources.entries) {
      final names = scan._named[file] = {};
      for (final m in RegExp(r'^(?:abstract )?(?:final )?(?:class|mixin|enum) (\w+)', multiLine: true).allMatches(source)) {
        scan._classes[m.group(1)!] = file;
      }
      for (final m in _definition.allMatches(source)) {
        (names[m.group(1)!] ??= []).add(m.group(2)!);
      }
      for (final m in _alias.allMatches(source)) {
        (names[m.group(1)!] ??= []).add(m.group(2)!);
      }
    }
    for (final MapEntry(key: file, value: source) in sources.entries) {
      scan._file(file, source);
    }
    return scan;
  }

  void _file(String file, String source) {
    // (the repository itself and the collection over it take the key from their caller)
    if (file == 'data/settings_repository.dart' || file == 'data/synced_collection.dart') {
      if (file == 'data/settings_repository.dart') {
        for (final m in RegExp(r"whereArgs: \['(\w+)'\]|\bset\(\s*'(\w+)'").allMatches(source)) {
          _add(file, source, m.start, "'${m.group(1) ?? m.group(2)}'");
        }
      }
      return;
    }
    final aliases = {for (final m in RegExp(r'\b(?:final|var)\s+(\w+)\s*=\s*[\w.!?]*[sS]ettings\s*;').allMatches(source)) m.group(1)!};
    final receivers = ['[\\w.]*[sS]ettings[!?]?', for (final a in aliases) '(?<![\\w.])$a'].join('|');
    for (final m in RegExp('(?:$receivers)\\s*\\.\\s*$_methods\\(\\s*').allMatches(source)) {
      _add(file, source, m.start, _argument(source, m.end));
    }
    if (_wrappers.hasMatch(source)) {
      for (final m in _wrapperCall.allMatches(source)) {
        final argument = _argument(source, m.end);
        // (a declaration of the function itself, or a call without a key)
        if (argument.isEmpty || argument.startsWith('String ')) continue;
        _add(file, source, m.start, argument);
      }
    }
    for (final m in RegExp(r'\bUploadLedger\(\s*[\w.]+,\s*').allMatches(source)) {
      _add(file, source, m.start, _argument(source, m.end));
    }
    // raw SQL on the table
    for (final m in RegExp(r"""\b(?:query|insert|delete|update)\(\s*'settings'""").allMatches(source)) {
      final call = _argument(source, source.indexOf('(', m.start) + 1, whole: true);
      for (final k in RegExp(r"""'key':\s*|whereArgs:\s*\[""").allMatches(call)) {
        var at = k.end;
        while (at < call.length) {
          final argument = _argument(call, at);
          if (argument.isEmpty) break;
          // (the length that a `substr` takes is not a key)
          if (!argument.endsWith('.length')) _add(file, source, m.start, argument);
          if (k.group(0)!.startsWith("'key'")) break;
          at += argument.length + 1;
          while (at < call.length && (call[at] == ' ' || call[at] == '\n' || call[at] == ',')) {
            at++;
          }
        }
      }
    }
  }

  void _add(String file, String source, int at, String expression) {
    if (expression.trim().isEmpty) return;
    final where = '$file:${'\n'.allMatches(source.substring(0, at)).length + 1}';
    final keys = _resolve(file, expression.trim(), 0);
    if (keys == null || keys.any((k) => k.replaceAll('*', '').isEmpty)) {
      unclear.add((call: '$file: ${expression.trim()}', where: where));
      return;
    }
    for (final k in keys) {
      found.add((key: k, where: where));
    }
  }

  /// The keys [expression] of [file] can stand for, or null when it cannot be told.
  List<String>? _resolve(String file, String expression, int depth) {
    if (depth > 4) return null;
    final either = RegExp(r"""^[\w.]+\s*\?\s*('(?:[^'\\]|\\.)*')\s*:\s*('(?:[^'\\]|\\.)*')$""").firstMatch(expression);
    if (either != null) return [..._resolve(file, either.group(1)!, depth + 1)!, ..._resolve(file, either.group(2)!, depth + 1)!];
    if (expression.startsWith("'") && expression.endsWith("'") && expression.length >= 2) {
      var keys = [''];
      var at = 1;
      final end = expression.length - 1;
      for (final m in RegExp(r'\$(?:\{([^{}]*(?:\{[^{}]*\})?[^{}]*)\}|([A-Za-z_]\w*))').allMatches(expression)) {
        final literal = expression.substring(at, m.start);
        final inner = (m.group(1) ?? m.group(2))!;
        // (a part that names a constant is put in; anything else is made when the app runs)
        final values = RegExp(r'^[\w.]+$').hasMatch(inner) ? _resolve(file, inner, depth + 1) : null;
        keys = [for (final k in keys) for (final v in values ?? ['*']) '$k$literal$v'];
        at = m.end;
      }
      // (`\uffff` closes the range of a search by prefix: it is no part of a key)
      return [for (final k in keys) '$k${expression.substring(at, end)}'.replaceAll(r'\uffff', '')];
    }
    final m = RegExp(r'^(?:(\w+)\.)?(\w+)(?:\(.*\))?$', dotAll: true).firstMatch(expression);
    if (m == null) return null;
    final owner = m.group(1), name = m.group(2)!;
    // (a parameter or a loop variable: what it stands for is not said here)
    if (owner == null && (name == 'key' || name == 'k')) return null;
    // (a member of a class is looked up where the class is; else the file's own definition, else every definition of a key's name)
    final definitions = _named[_classes[owner] ?? file]?[name] ??
        (RegExp(r'Key|Setting|Prefix|^_?k[A-Z]').hasMatch(name) ? [for (final names in _named.values) ...?names[name]] : const <String>[]);
    if (definitions.isEmpty) return null;
    final out = <String>{};
    for (final d in definitions) {
      final keys = _resolve(file, d, depth + 1);
      if (keys == null) return null;
      out.addAll(keys);
    }
    return out.toList();
  }

  /// The expression that starts at [at]: up to the comma or bracket that ends it ([whole]: up to the bracket only).
  static String _argument(String s, int at, {bool whole = false}) {
    var depth = 0, i = at;
    String? quote;
    for (; i < s.length; i++) {
      final c = s[i];
      if (quote != null) {
        if (c == r'\') {
          i++;
        } else if (c == quote) {
          quote = null;
        }
      } else if (c == "'" || c == '"') {
        quote = c;
      } else if (c == '(' || c == '[' || c == '{') {
        depth++;
      } else if (c == ')' || c == ']' || c == '}') {
        if (depth == 0) break;
        depth--;
      } else if (c == ',' && depth == 0 && !whole) {
        break;
      }
    }
    return s.substring(at, i).trim();
  }

  /// [source] with its comments blanked (the lines stay where they are).
  static String _withoutComments(String source) => source.replaceAllMapped(
        RegExp(r"""('(?:[^'\\\n]|\\.)*'|"(?:[^"\\\n]|\\.)*")|//[^\n]*|/\*[\s\S]*?\*/"""),
        (m) => m.group(1) ?? '\n' * '\n'.allMatches(m.group(0)!).length,
      );
}
