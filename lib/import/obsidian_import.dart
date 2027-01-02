import 'dart:convert';

import 'package:notation_content/properties/note_property.dart';
import 'markdown_convert.dart';

/// What was read from one page.
class ConvertedPage {
  /// The text of the written document, pictures still as [pictureMark]s.
  final String text;
  final Set<String> tags;

  /// The properties of the page (a note's frontmatter, a database row's columns) as typed properties of the note.
  final List<NoteProperty> properties;
  const ConvertedPage(this.text, this.tags, [this.properties = const []]);
}

/// The properties at the top of an Obsidian note (between two lines of `---`), each with its values, and the text under them.
({Map<String, List<String>> properties, String body}) splitFrontmatter(String text) {
  final t = text.replaceAll('\r\n', '\n').replaceAll('﻿', '');
  if (!t.startsWith('---\n')) return (properties: const {}, body: t);
  final lines = t.split('\n');
  var end = -1;
  for (var i = 1; i < lines.length && i < 400; i++) {
    if (lines[i].trimRight() == '---' || lines[i].trimRight() == '...') {
      end = i;
      break;
    }
  }
  if (end < 0) return (properties: const {}, body: t);
  final props = <String, List<String>>{};
  String? key;
  String clean(String v) {
    v = v.trim();
    if (v.length >= 2 && v.startsWith('"') && v.endsWith('"')) {
      try {
        final decoded = jsonDecode(v);
        if (decoded is String) return decoded;
      } on FormatException {
        // invalid JSON escape sequence: fall back to stripping outer quotes
      }
      return v.substring(1, v.length - 1);
    }
    if (v.length >= 2 && v.startsWith("'") && v.endsWith("'")) {
      return v.substring(1, v.length - 1).replaceAll("''", "'");
    }
    return v;
  }

  (String, String)? parseKeyValue(String line) {
    if (line.isEmpty) return null;
    final first = line[0];
    if (first == '"' || first == "'") {
      var i = 1;
      while (i < line.length) {
        final ch = line[i];
        if (first == '"' && ch == '\\') {
          i += 2;
          continue;
        }
        if (ch == first) {
          if (first == "'" && i + 1 < line.length && line[i + 1] == "'") {
            i += 2;
            continue;
          }
          break;
        }
        i++;
      }
      if (i >= line.length || line[i] != first) return null;
      final rest = line.substring(i + 1).trimLeft();
      if (!rest.startsWith(':')) return null;
      final decodedKey = clean(line.substring(0, i + 1)).trim();
      if (decodedKey.isEmpty) return null;
      return (decodedKey, rest.substring(1).trim());
    }
    final kv = RegExp(r'^([^\s:#][^:]*?):\s*(.*)$').firstMatch(line);
    if (kv == null) return null;
    return (kv.group(1)!.trim(), kv.group(2)!.trim());
  }

  List<String> splitInlineList(String inner) {
    final items = <String>[];
    final buf = StringBuffer();
    String? quote;
    for (var i = 0; i < inner.length; i++) {
      final ch = inner[i];
      if (quote != null) {
        buf.write(ch);
        if (quote == '"' && ch == '\\' && i + 1 < inner.length) {
          buf.write(inner[++i]);
        } else if (ch == quote) {
          if (quote == "'" && i + 1 < inner.length && inner[i + 1] == "'") {
            buf.write(inner[++i]);
          } else {
            quote = null;
          }
        }
        continue;
      }
      if (ch == '"' || ch == "'") {
        quote = ch;
        buf.write(ch);
      } else if (ch == ',') {
        items.add(buf.toString());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    items.add(buf.toString());
    return items;
  }

  for (var i = 1; i < end; i++) {
    final line = lines[i];
    final item = RegExp(r'^\s+-\s+(.*)$').firstMatch(line) ?? (key != null ? RegExp(r'^-\s+(.*)$').firstMatch(line) : null);
    if (item != null && key != null) {
      props[key]!.add(clean(item.group(1)!));
      continue;
    }
    final kv = parseKeyValue(line);
    if (kv == null) continue;
    key = kv.$1;
    final v = kv.$2;
    final values = props.putIfAbsent(key, () => []);
    if (v.startsWith('[') && v.endsWith(']')) {
      values.addAll(splitInlineList(v.substring(1, v.length - 1)).map(clean).where((s) => s.isNotEmpty));
    } else if (v.isNotEmpty) {
      values.add(clean(v));
    }
  }
  return (properties: props, body: lines.sublist(end + 1).join('\n').replaceFirst(RegExp(r'^\n+'), ''));
}

const _tagKeys = {'tags', 'tag'};
const _quietKeys = {'aliases', 'alias', 'cssclass', 'cssclasses', 'publish', 'permalink', 'banner', 'banner_icon', 'kanban-plugin'};

/// An Obsidian note read into the written document: a heading with its title, the properties as a list (tags and technical ones
/// left out; tags become tags), then the text with its links, pictures and callouts converted.
ConvertedPage convertObsidianPage(String text, ConvertEnv env, {required String title}) {
  final split = splitFrontmatter(text);
  final tags = <String>{};
  for (final k in _tagKeys) {
    for (final v in split.properties[k] ?? const <String>[]) {
      tags.addAll(v.split(RegExp(r'[,\s]+')).map((t) => t.replaceFirst(RegExp(r'^#+'), '')).where((t) => t.isNotEmpty));
    }
  }
  final props = <String>[
    for (final e in split.properties.entries)
      if (!_tagKeys.contains(e.key.toLowerCase()) && !_quietKeys.contains(e.key.toLowerCase()) && e.value.isNotEmpty)
        '- **${e.key}:** ${convertMarkdown(e.value.join(', '), env, wiki: true)}',
  ];
  final body = convertMarkdown(split.body, env, wiki: true).trim();
  env.tags.addAll(tags);
  final startsWithTitle = RegExp(r'^#\s+(.*)$', multiLine: false).firstMatch(body.split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => ''))?.group(1)?.trim().toLowerCase() == title.trim().toLowerCase();
  final out = StringBuffer();
  if (!startsWithTitle) out.write('# $title\n\n');
  if (props.isNotEmpty && !startsWithTitle) out.write('${props.join('\n')}\n\n');
  out.write(body);
  if (props.isNotEmpty && startsWithTitle) {
    // the note has its own heading: the properties go under the whole text, where they cannot push it away
    out.write('\n\n---\n\n${props.join('\n')}');
  }
  final typed = <NoteProperty>[
    for (final e in split.properties.entries)
      if (!_tagKeys.contains(e.key.toLowerCase()) && !_quietKeys.contains(e.key.toLowerCase()) && e.value.isNotEmpty)
        ?propertyFromLoose(e.key, e.value),
  ];
  return ConvertedPage('${out.toString().trimRight()}\n', env.tags, typed);
}

/// A property made from what a text note or an imported database says of [key]: several values make a multi-select, one value is typed by
/// what it looks like (a day, a number, true/false, else text). Null when the key or the value is none.
NoteProperty? propertyFromLoose(String key, List<String> values) {
  final k = normalizePropertyKey(key);
  if (k == null) return null;
  final list = [for (final v in values) if (v.trim().isNotEmpty) v.trim()];
  if (list.isEmpty) return null;
  final type = guessPropertyType(list.first, isList: list.length > 1);
  final value = cleanPropertyValue(type, type == PropertyType.multiSelect ? encodePropertyList(list) : list.first);
  return value == null ? null : NoteProperty(k, type, value);
}
