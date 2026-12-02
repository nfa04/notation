import 'dart:async' show StreamSubscription;
import 'dart:io' show File;
import 'dart:math' as math;

import '../data/repo_changes.dart';

/// `![[Note]]`, `![[Note#Heading]]`, `![[Note#^id]]` on a line of its own: a live, read-only view of that note, of the section under
/// one of its headings, or of one block of it (a paragraph or list item that ends with the anchor ` ^id`).
class EmbedRef {
  /// A title, or `note:<id>`.
  final String target;

  /// The heading whose section is shown, or null.
  final String? heading;

  /// The anchor (without the `^`) of the block that is shown, or null.
  final String? block;

  /// What follows a `|`, the text a link shows.
  final String? alias;

  const EmbedRef(this.target, {this.heading, this.block, this.alias});

  /// The note's id when [target] says it (`note:<id>`), else null.
  String? get id => target.startsWith('note:') ? target.substring(5) : null;

  /// Written the way it is typed, without the `!`.
  String get inside => '$target${heading != null ? '#$heading' : block != null ? '#^$block' : ''}${alias != null ? '|$alias' : ''}';

  @override
  String toString() => '![[$inside]]';

  @override
  bool operator ==(Object other) => other is EmbedRef && other.target == target && other.heading == heading && other.block == block && other.alias == alias;

  @override
  int get hashCode => Object.hash(target, heading, block, alias);

  /// What is inside `[[...]]` (a link) or `![[...]]` (an embed): `Note`, `Note#Heading`, `Note#^id`, each with `|alias`; null when empty.
  static EmbedRef? parse(String inside) {
    var s = inside.trim();
    String? alias;
    final bar = s.indexOf('|');
    if (bar >= 0) {
      alias = s.substring(bar + 1).trim();
      s = s.substring(0, bar).trim();
      if (alias.isEmpty) alias = null;
    }
    String? heading, block;
    final hash = s.indexOf('#');
    if (hash >= 0) {
      final frag = s.substring(hash + 1).trim();
      s = s.substring(0, hash).trim();
      if (frag.startsWith('^')) {
        if (frag.length > 1) block = frag.substring(1);
      } else if (frag.isNotEmpty) {
        heading = frag;
      }
    }
    if (s.isEmpty) return null;
    return EmbedRef(s, heading: heading, block: block, alias: alias);
  }
}

/// A line that is only an embed: `![[...]]`.
final RegExp embedLine = RegExp(r'^[ \t]*!\[\[([^\]\n]+)\]\][ \t]*$');

/// The embed that [line] is, or null.
EmbedRef? embedOfLine(String line) {
  final m = embedLine.firstMatch(line);
  return m == null ? null : EmbedRef.parse(m.group(1)!);
}

/// A piece of a text: lines of text, or one embed.
class EmbedSegment {
  final String text;
  final EmbedRef? embed;
  const EmbedSegment(this.text, [this.embed]);
}

/// [text] cut into the lines of text between its embeds (those inside fenced code are text).
List<EmbedSegment> splitEmbeds(String text) {
  if (!text.contains('![[')) return [EmbedSegment(text)];
  final out = <EmbedSegment>[];
  final run = StringBuffer();
  var fenced = false, any = false;
  void flush() {
    if (!any) return;
    out.add(EmbedSegment(run.toString()));
    run.clear();
    any = false;
  }

  for (final line in text.split('\n')) {
    if (line.trimLeft().startsWith('```')) fenced = !fenced;
    final e = fenced ? null : embedOfLine(line);
    if (e != null) {
      flush();
      out.add(EmbedSegment(line, e));
    } else {
      if (any) run.write('\n');
      run.write(line);
      any = true;
    }
  }
  flush();
  return out;
}

final RegExp _headingLine = RegExp(r'^(#{1,6})[ \t]+(.*?)[ \t]*#*[ \t]*$');

String _plainHeading(String s) => s.replaceAll(RegExp(r'[*_`~=]'), '').replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();

/// The section of [text] under the heading [heading] (compared without case and marks): the heading line and everything up to the next
/// heading as high or higher. Null when there is no such heading.
String? extractSection(String text, String heading) {
  final want = _plainHeading(heading);
  final lines = text.split('\n');
  var fenced = false, level = 0, from = -1;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.trimLeft().startsWith('```')) {
      fenced = !fenced;
      continue;
    }
    if (fenced) continue;
    final m = _headingLine.firstMatch(line);
    if (m == null) continue;
    final l = m.group(1)!.length;
    if (from < 0) {
      if (_plainHeading(m.group(2)!) == want) {
        from = i;
        level = l;
      }
    } else if (l <= level) {
      return _trimEnd(lines.sublist(from, i).join('\n'));
    }
  }
  return from < 0 ? null : _trimEnd(lines.sublist(from).join('\n'));
}

String _trimEnd(String s) => s.replaceFirst(RegExp(r'\s+$'), '');

final RegExp _anchorEnd = RegExp(r'(^|[ \t])\^([A-Za-z0-9-]+)[ \t]*$');
final RegExp _listLine = RegExp(r'^\s*(?:[-*+]|\d+[.)])\s');

/// The anchor a line ends with (` ^id`), or null.
String? anchorOf(String line) => _anchorEnd.firstMatch(line)?.group(2);

/// Where the anchor ` ^id` at the end of `text[from, to)` starts (the space before it), or -1: the cheap look the editor makes at each block.
int anchorStart(String text, int from, int to) {
  var i = to;
  while (i > from && text.codeUnitAt(i - 1) <= 32) {
    i--;
  }
  final end = i;
  while (i > from && _idChar(text.codeUnitAt(i - 1))) {
    i--;
  }
  if (i == end || i <= from || text.codeUnitAt(i - 1) != 0x5e) return -1;
  final caret = i - 1;
  if (caret > from && text.codeUnitAt(caret - 1) > 32) return -1;
  return caret > from ? caret - 1 : caret;
}

bool _idChar(int c) => (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a) || c == 0x2d;

/// The lines `[first, last]` of the block that line [at] of [lines] is in: a list item is its line, anything else the lines around it
/// up to blank lines.
(int, int) _blockLines(List<String> lines, int at) {
  if (_listLine.hasMatch(lines[at])) return (at, at);
  var a = at, b = at;
  while (a > 0 && lines[a - 1].trim().isNotEmpty && !_listLine.hasMatch(lines[a - 1])) {
    a--;
  }
  while (b + 1 < lines.length && lines[b + 1].trim().isNotEmpty && !_listLine.hasMatch(lines[b + 1])) {
    b++;
  }
  return (a, b);
}

/// The block of [text] that ends with the anchor `^id` (the anchor not shown), or null. An anchor on a line of its own belongs to the
/// block before it.
String? extractBlock(String text, String id) {
  final lines = text.split('\n');
  for (var i = 0; i < lines.length; i++) {
    if (anchorOf(lines[i]) != id) continue;
    var at = i;
    if (lines[i].trim() == '^$id') {
      at = i - 1;
      while (at >= 0 && lines[at].trim().isEmpty) {
        at--;
      }
      if (at < 0) return null;
    }
    final (a, b) = _blockLines(lines, at);
    final out = lines.sublist(a, b + 1);
    if (at == i) {
      out[out.length - 1] = out.last.replaceFirst(_anchorEnd, '');
    }
    return out.join('\n');
  }
  return null;
}

/// All the anchors of [text].
Set<String> anchorsOf(String text) => {for (final line in text.split('\n')) ?anchorOf(line)};

/// [text] with the block at [offset] given an anchor (when it has none) and the anchor's id. [random] makes the id (tests pass a seeded one).
({String text, String id})? withAnchorAt(String text, int offset, {math.Random? random}) {
  final at = offset.clamp(0, text.length);
  final lines = text.split('\n');
  var line = 0, start = 0;
  while (line + 1 < lines.length && start + lines[line].length < at) {
    start += lines[line].length + 1;
    line++;
  }
  if (lines[line].trim().isEmpty) return null;
  final (a, b) = _blockLines(lines, line);
  final existing = anchorOf(lines[b]);
  if (existing != null) return (text: text, id: existing);
  final taken = anchorsOf(text);
  final r = random ?? math.Random();
  const letters = 'abcdefghijklmnopqrstuvwxyz0123456789';
  var id = '';
  do {
    id = String.fromCharCodes([for (var i = 0; i < 6; i++) letters.codeUnitAt(r.nextInt(letters.length))]);
  } while (taken.contains(id));
  var lineEnd = 0;
  for (var k = 0; k <= b; k++) {
    lineEnd += lines[k].length + (k == b ? 0 : 1);
  }
  final trimmed = lines[b].replaceFirst(RegExp(r'[ \t]+$'), '');
  lineEnd -= lines[b].length - trimmed.length;
  return (text: text.replaceRange(lineEnd, lineEnd + (lines[b].length - trimmed.length), ' ^$id'), id: id);
}

/// What an embed or a link points at: a note with its written document.
class EmbedNote {
  final String id, title;

  /// The written document ('' for a note of fixed pages).
  final String text;
  final DateTime updatedAt;
  const EmbedNote({required this.id, required this.title, required this.text, required this.updatedAt});

  bool get isDocument => text.trim().isNotEmpty;
}

/// What the embeds and links of the written document ask of the app: which note a title is, how to open a note at a place in it, the
/// picture of its first page, which note is being written in. The app has one (`AppServices.embeds`); tests make their own and put
/// it in an [EmbedScope]. What was found is kept here (not in a global) until the library changes.
class EmbedResolver {
  /// Finds a note by its title (without case) or `note:<id>`; null when there is none (or it is locked or in the trash).
  final Future<EmbedNote?> Function(String target)? lookup;

  /// Opens the note [id], at [fragment] (`^id` of a block or a heading's words) when there is one.
  final void Function(String id, String? fragment)? open;

  /// The picture of the first page of a note, when the app can make one.
  final Future<File?> Function(String id, DateTime changed)? preview;

  /// The note that is being written in (its id and title), for the link to a block and the loop rule.
  final ({String id, String title})? Function()? active;

  /// The library's changes, which a shown embed reads again on.
  final RepoChanges hub;

  EmbedResolver({this.lookup, this.open, this.preview, this.active, RepoChanges? hub}) : hub = hub ?? RepoChanges.shared {
    _sub = this.hub.stream.listen((c) {
      if (c.kind == RepoKind.note) _found.clear();
    });
  }

  StreamSubscription<RepoChange>? _sub;
  final Map<String, EmbedNote?> _found = {};

  void dispose() {
    _sub?.cancel();
    _sub = null;
  }

  ({String id, String title})? get activeNote => active?.call();

  /// What was last found for [target], and whether anything was (shown at once when an embed is built again, then read again).
  (bool, EmbedNote?) known(String target) {
    final k = target.toLowerCase();
    return (_found.containsKey(k), _found[k]);
  }

  /// Finds [target] (see [lookup]) and remembers it.
  Future<EmbedNote?> find(String target) async {
    final found = await lookup?.call(target);
    if (lookup != null) _found[target.toLowerCase()] = found;
    return found;
  }
}

/// Why an embed is not shown: [loop] it is already being shown above it (A shows B shows A), [deep] it is nested too far.
enum EmbedVerdict { ok, loop, deep }

/// How many embeds may be inside each other.
const embedDepthLimit = 3;

/// Whether the note [id] may be shown inside the notes of [chain] (the ones being shown around it, the written note first).
EmbedVerdict embedVerdict(List<String> chain, String id) {
  if (chain.contains(id)) return EmbedVerdict.loop;
  // (the written note is the first of the chain, and not an embed)
  if (chain.length > embedDepthLimit) return EmbedVerdict.deep;
  return EmbedVerdict.ok;
}

/// What to show of [note] for [ref]: the whole text, a section, or a block; null when the heading or block is not there.
String? embedText(EmbedNote note, EmbedRef ref) {
  if (ref.block != null) return extractBlock(note.text, ref.block!);
  if (ref.heading != null) return extractSection(note.text, ref.heading!);
  return note.text;
}

/// Where in [text] the heading or block named by [fragment] (`^id` or a heading's words) starts, or null.
int? offsetOfFragment(String text, String fragment) {
  var at = 0, fenced = false;
  final want = fragment.startsWith('^') ? null : _plainHeading(fragment);
  for (final line in text.split('\n')) {
    if (line.trimLeft().startsWith('```')) fenced = !fenced;
    if (!fenced) {
      if (want == null) {
        if (anchorOf(line) == fragment.substring(1)) return at;
      } else {
        final m = _headingLine.firstMatch(line);
        if (m != null && _plainHeading(m.group(2)!) == want) return at;
      }
    }
    at += line.length + 1;
  }
  return null;
}

/// Follows a tapped link that is not a plain note link: `wiki:Note#Heading` (a `[[...]]` link) or `note:<id>#fragment`. True when it did.
Future<bool> followNoteLink(EmbedResolver? resolver, String target) async {
  final open = resolver?.open;
  if (open == null) return false;
  if (target.startsWith('note:') && target.contains('#')) {
    final hash = target.indexOf('#');
    open(target.substring(5, hash), target.substring(hash + 1));
    return true;
  }
  if (!target.startsWith('wiki:')) return false;
  final ref = EmbedRef.parse(target.substring(5));
  if (ref == null) return true;
  final note = await resolver!.find(ref.target);
  if (note != null) open(note.id, ref.block != null ? '^${ref.block}' : ref.heading);
  return true;
}
