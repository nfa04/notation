import '../graph/concept_answer.dart' show ConceptApi;
import 'ai_texts.dart';
import 'change_request.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Color;

import '../editor/rich_text_controller.dart';
import '../extensions/extension_host.dart';
import '../extensions/extension_manifest.dart';
import '../extensions/draw_result.dart';
import '../extensions/draw_shapes.dart';
import '../extensions/note_format.dart';
import '../markdown/markdown_formatting.dart' show decideChanges;
import 'ai_prompt.dart';
import 'citations.dart' show handwritingMark;
import 'line_diff.dart';
import 'study_makers.dart';
import '../l10n/language.dart';

/// What the person is shown of a call before it happens: a line, and the text it would put in the note.
class AgentAction {
  final String summary;
  final String? detail;
  const AgentAction(this.summary, [this.detail]);
}

/// What a change would make of the note, for the person to look at before they allow it: the lines that would differ.
class AgentPreview {
  final List<DiffLine> lines;
  const AgentPreview(this.lines);
}

/// Tries a change on copies of the text of the note (which are given in the order the note has them) and says what became of them.
/// Fails with [ExtensionError] when the change cannot be done.
typedef AgentPreviewer = AgentPreview Function(List<RichInlineTextController> copies, Map<String, Object?> args);

AgentPreview _changed(List<RichInlineTextController> copies, void Function() change) {
  final before = [for (final c in copies) c.text];
  try {
    change();
  } on TextNotFound catch (e) {
    throw _whatIsThere(e);
  }
  return AgentPreview([for (var i = 0; i < copies.length; i++) ...lineDiff(before[i], copies[i].text)]);
}

/// Something the assistant can do with a note: a call of the API of the extensions ([ExtensionApi], under the same name and the same
/// [ExtensionPermission]). The difference is who decides: an extension is given its permissions in the Settings, the assistant asks
/// when it wants to do something.
class AgentTool {
  final String name;

  /// How the assistant is told to use it, as the app words it (see [usage]).
  final String standardUsage;

  /// What it needs from the person; null: it only reads what the assistant reads anyway, and needs no asking.
  final ExtensionPermission? permission;

  /// What a call with these arguments needs, where that depends on them (reading the PDF of another note is a different matter from
  /// reading the PDF that is open); null: [permission].
  final ExtensionPermission? Function(Map<String, Object?> args)? permissionOf;

  ExtensionPermission? permissionFor(Map<String, Object?> args) => permissionOf?.call(args) ?? permission;

  /// Checks the arguments ([ExtensionError] when they are not right) and puts the call in words.
  final AgentAction Function(Map<String, Object?> args) describe;

  /// Does it; the result is what the assistant is told.
  final Future<String> Function(ExtensionApi api, Map<String, Object?> args) run;

  /// A JSON schema of the arguments, for a service that takes tools with the request; null: none.
  final Map<String, Object?>? parameters;

  /// What it would do to the text, tried on copies; null for a tool that does not change the text of the note.
  final AgentPreviewer? preview;

  /// Whether it changes the text, the title or the pages of the note (a version of the note is kept before and after).
  bool get changesNote => permission == ExtensionPermission.noteWrite || permission == ExtensionPermission.pagesEdit || permission == ExtensionPermission.drawPage;

  /// What the person is asked, where the words for [permission] would not fit this tool; null: [agentQuestion].
  final String Function()? question;

  const AgentTool({required this.name, required String usage, this.parameters, this.preview, this.permission, this.permissionOf, this.question, required this.describe, required this.run}) : standardUsage = usage;

  /// What the model is told about the tool: the call as it is written, then what it does (which the person can change, see [AiText]).
  String get usage {
    final at = standardUsage.indexOf(' : ');
    final own = AiText.changed('tool.$name');
    return own == null || at < 0 ? standardUsage : '${standardUsage.substring(0, at + 3)}$own';
  }

  /// Whether it only reads: nothing is changed, wherever it looks. (A permission does not say it: one for the tasks covers looking at
  /// them and changing them.) A tool of an extension is taken to change something.
  bool get onlyReads => _readingTools.contains(name);

  /// The arguments as the services get them, with the person's wording of their descriptions.
  Map<String, Object?>? get describedParameters {
    final given = parameters;
    return given == null ? null : AiText.describe('tool.$name', given);
  }

  /// The name a service knows it by: they do not take a dot in the name of a function.
  String get wire => name.replaceAll('.', '_');

  AiToolSpec get spec => AiToolSpec(wire, usage.substring(usage.indexOf(' : ') + 3), describedParameters);
}

const _readingTools = {
  'work.check', 'note.get', 'note.pages', 'note.find', 'note.inspect', 'note.view', 'pdf.read', 'pdf.search', 'notes.search', 'notes.read', 'notes.list', //
  'notes.concept', 'folders.list', 'pages.list', 'textBoxes.list', 'images.list', 'tasks.list', 'study.list', 'study.weak', 'study.propose', 'calendar.events', 'reminders.list', 'tools.more',
  // (they change nothing: what they need is the person's tap on the card, see `_searchTool`)
  'web.search', 'web.read',
};

Map<String, Object?> _schema(Map<String, Map<String, Object?>> properties, {List<String> required = const []}) =>
    {'type': 'object', 'properties': properties, if (required.isNotEmpty) 'required': required};

Map<String, Object?> _string(String description, {List<String>? values}) => {'type': 'string', 'description': description, 'enum': ?values};
Map<String, Object?> _flag(String description) => {'type': 'boolean', 'description': description};

/// The text argument [key] of a call. A model gets the form wrong in small ways, so what is plain is taken as meant: with [lone] (a
/// tool that takes only this), a single text under another name; a list of texts (paragraphs) as lines. What cannot be taken says
/// what was sent, so that the model can write it right.
String _text(Map<String, Object?> args, String key, {int max = 100000, bool lone = false}) {
  Object? v = args[key];
  if (v == null && lone && args.length == 1) v = args.values.single;
  if (v is List && v.isNotEmpty && v.every((e) => e is String)) v = v.join('\n');
  if (v is! String || v.isEmpty) {
    final sent = args.isEmpty ? 'no arguments' : 'only: ${args.entries.map((e) => '${e.key} (${e.value is String ? 'text' : e.value.runtimeType})').join(', ')}';
    throw ExtensionError('"$key" has to be text, but the call had $sent. Write it as {"name":"...","args":{"$key":"..."}}.');
  }
  if (v.length > max) throw ExtensionError('"$key" is too long.');
  return _realBreaks(v);
}

/// [text] with real line breaks where a model wrote them as the two characters `\n`: only in a text without any, and only when one of them
/// is before the mark of a line (`\n- milk`), as they can be meant in code and begin the names of formulas (`\neq`).
String _realBreaks(String text) {
  // (two of them in a row are an empty line, also in a text that has real ones: no formula begins like that)
  if (!text.contains('```')) text = text.replaceAll(RegExp(r'(?<!["\x27])(?:\\n){2,}(?!["\x27])'), '\n\n');
  if (text.contains('\n') || !RegExp(r'\\n(?:\\n|#{1,6} |[-*+|] ?|```|\d+[.)] )').hasMatch(text)) return text;
  return text.replaceAll(RegExp(r'\\n(?!["\x27]|(?:abla|e|eq|eg|u|ot|otin|mid|leq|geq|ewline|onumber|less|gtr|subseteq|earrow|warrow|parallel|cong|sim)\b)'), '\n');
}

/// The whole number [key] of a call (a model may send it as text or with a decimal point), or null when it is not there.
int? _int(Map<String, Object?> args, String key) {
  final v = args[key];
  if (v == null) return null;
  final n = v is num ? v : num.tryParse('$v'.trim());
  if (n == null || n != n.roundToDouble()) throw ExtensionError('"$key" has to be a whole number.');
  return n.toInt();
}

int _page(Map<String, Object?> args, String key) {
  final n = _int(args, key);
  if (n == null || n < 1) throw ExtensionError('"$key" has to be a page number, from 1.');
  return n;
}

List<Map<String, String>> _cards(Map<String, Object?> args) {
  final cards = args['cards'];
  if (cards is! List || cards.isEmpty || cards.length > 30) throw ExtensionError('"cards" has to be a list of 1 to 30 cards, each {"front", "back"}.');
  return [
    for (final c in cards)
      if (c is Map && c['front'] is String && c['back'] is String && (c['front'] as String).trim().isNotEmpty && (c['back'] as String).trim().isNotEmpty)
        {'front': c['front'] as String, 'back': c['back'] as String}
      else
        throw ExtensionError('Each card needs a "front" and a "back" of text.'),
  ];
}

(String, String) _days(Map<String, Object?> args) {
  final from = args['from'], to = args['to'];
  final day = RegExp(r'^\d{4}-\d{2}-\d{2}$');
  if (from is! String || to is! String || !day.hasMatch(from) || !day.hasMatch(to)) throw ExtensionError('"from" and "to" have to be days like 2026-12-24.');
  if (to.compareTo(from) < 0 || DateTime.parse(to).difference(DateTime.parse(from)).inDays > 62) throw ExtensionError('"to" has to be on or after "from", and not more than 62 days later.');
  return (from, to);
}

double? _num(Map<String, Object?> args, String key) {
  final v = args[key];
  if (v == null) return null;
  final n = v is num ? v : num.tryParse('$v'.trim());
  if (n == null || !n.isFinite) throw ExtensionError('"$key" has to be a number.');
  return n.toDouble();
}

/// Where a move puts something, in words.
String? _placement(Map<String, Object?> args) {
  final parts = [
    if (args['page'] != null) tr('page {n}', {'n': '${_page(args, 'page')}'}),
    if (args['x'] != null || args['y'] != null) tr('at {x}, {y}', {'x': '${args['x'] ?? '-'}', 'y': '${args['y'] ?? '-'}'}),
    if (args['width'] != null) tr('{w} wide', {'w': '${args['width']}'}),
  ];
  return parts.isEmpty ? null : parts.join(', ');
}

List<Map<String, Object?>> _strokeList(Map<String, Object?> args) {
  final strokes = args['strokes'];
  parseDrawnStrokes(strokes, color: const Color(0xFF000000), width: 2); // (checks it)
  if (strokes is! List || strokes.isEmpty) throw ExtensionError('"strokes" has to be a list of lines.');
  return strokes.cast<Map<String, Object?>>();
}

String _shortened(String text, [int max = 60]) => text.length > max ? '${text.substring(0, max)}...' : text;

/// A refusal that tells the model more than the person is shown: the person sees [message].
class ToldError extends ExtensionError {
  final String forModel;
  ToldError(super.message, this.forModel);
}

/// [e], with what is in the note, so that the next try does not have to guess.
ExtensionError _whatIsThere(TextNotFound e, [String or = '']) => ToldError(e.message, e.lines.isEmpty
    ? '${e.message} Nothing was changed. The note has no typed text: what you read in it is handwriting or a PDF, which cannot be changed. Tell the user so.'
    : '${e.message} Nothing was changed. Copy it from one of these lines of the typed text (handwriting and PDF pages are not in it, and cannot be changed: if that is what was meant, tell the user so).$or\n${e.lines.map((l) => '- $l').join('\n')}');

bool _isInk(String line) => line.trimLeft().startsWith(handwritingMark.trim());

/// The typed lines of [quote], a passage of the note as the model read it, and whether handwritten ones stood among them: those are only
/// read as if they were in the text, and stay where they are when the text around them goes. A quote of handwriting alone stays as it is.
({String text, bool ink}) _typedOf(String quote) {
  final lines = quote.split('\n'), typed = [for (final l in lines) if (!_isInk(l)) l];
  return typed.length == lines.length || typed.every((l) => l.trim().isEmpty) ? (text: quote, ink: false) : (text: typed.join('\n').trimRight(), ink: true);
}

/// [text] without the mark of handwriting, which only says to the model what is handwritten.
String _unmarked(String text) => !text.contains(handwritingMark.trim()) ? text : [for (final l in text.split('\n')) _isInk(l) ? l.replaceFirst(RegExp('${handwritingMark.trim()}\\s*'), '') : l].join('\n');

/// What goes in the place of the text [args] name in note.replaceText.
String _replacementOf(Map<String, Object?> args) {
  final given = args['replacement'], to = given is String ? _realBreaks(given) : given;
  if (to is! String) throw ExtensionError('"replacement" has to be text.');
  // (the handwriting stays: a copy of it is not put beside it)
  return _typedOf(_text(args, 'find')).ink ? [for (final l in to.split('\n')) if (!_isInk(l)) l].join('\n').trimRight() : codeInLine(_ruled(pipedTables(_plainHeadings(_unmarked(to))), _text(args, 'find')), _text(args, 'find'));
}

/// Fails when [find] is nothing but the mark of a line ("- [ ]") that more than one line of [note] begins with: it would be the first one.
void _onlyAMark(String note, String find) {
  final mark = find.trim();
  if (!RegExp(r'^(?:[-*+]|#{1,6}|\d+[.)])?\s*(?:\[[ xX]?\])?$').hasMatch(mark) || mark.isEmpty) return;
  final lines = [for (final l in note.split('\n')) if (l.trimLeft().startsWith(mark)) l.trim()];
  if (lines.length < 2) return;
  throw ToldError(tr('This line is in the note more than once: "{text}"', {'text': mark}), 'Nothing was changed: "$mark" is only the mark of a line, and ${lines.length} lines begin with it. Call note.replaceText again with the whole line as "find", copied from here:\n${lines.take(12).join('\n')}');
}

/// [to] without the single space that slipped in before a line of code, when neither [find] nor the line above it has one.
String codeInLine(String to, String find) {
  if (!to.contains('```') && !find.contains('```')) return to;
  final lines = to.split('\n'), had = find.split('\n').toSet();
  var code = false;
  for (final (i, l) in lines.indexed) {
    if (l.trimLeft().startsWith('```')) {
      code = !code;
    } else if (code && i > 0 && RegExp(r'^ \S').hasMatch(l) && RegExp(r'^\S').hasMatch(lines[i - 1]) && !had.contains(l) && !lines.any((o) => o != l && RegExp(r'^ \S').hasMatch(o))) {
      lines[i] = l.substring(1);
    }
  }
  return lines.join('\n');
}

/// The table [to] with the line under its head, when [find] is a table that has one and it was left out: the rows would be no table any more.
String _ruled(String to, String find) {
  final rule = RegExp(r'^\s*\|[\s|:-]*-[\s|:-]*\|\s*$', multiLine: true);
  if (!rule.hasMatch(find) || rule.hasMatch(to)) return to;
  final lines = to.split('\n'), first = lines.indexWhere((l) => l.trimLeft().startsWith('|'));
  if (first < 0 || first + 1 >= lines.length || !lines[first + 1].trimLeft().startsWith('|')) return to;
  final cells = RegExp(r'(?<!\\)\|').allMatches(lines[first].trim()).length - 1;
  return cells < 1 ? to : (lines..insert(first + 1, '|${'---|' * cells}')).join('\n');
}

const _inkStays = ' Only the typed lines: the handwritten ones (✎) were not moved, changed or deleted, they stand where they stood. Tell the user in a few words that the handwriting stayed.';

Future<T> _told<T>(Future<T> Function() change) async {
  try {
    return await change();
  } on TextNotFound catch (e) {
    throw _whatIsThere(e);
  }
}

/// What can check the handwritten work of the open note ("Check my work").
abstract class WorkCheckApi {
  /// The lines of [page] (from 1; null: the one in view) and whether each is right, as text.
  Future<String> checkWork(int? page);
}

/// What can take back what the assistant changed in the open note ("undo that").
abstract class UndoApi {
  /// Takes back what the last request that changed something did, and says what came of it.
  Future<String> undoAssistant({bool all = false});
}

/// What can move text in the open note, and tell where a text stands.
abstract class PlacingApi {
  /// Moves the passage [text] names (see [moveNoteText]); false when it stands there already.
  Future<bool> moveText(String text, {String? after, String? before, bool atStart = false, bool atEnd = false});

  /// Puts lines of the note in the order of [text] (see [arrangeNoteText]).
  Future<({bool changed, List<String> apart})> arrangeText(String text);

  /// Where [text] stands, with the lines around it (see [placeOfNoteText]).
  Future<String> placeOfText(String text);

  /// The whole section of a heading (see [sectionOfNoteText]).
  Future<String?> sectionOf(String heading);
}

/// [done], and how the note reads where [text] is now: the model need not read the note again to see it.
Future<String> _withPlace(ExtensionApi api, String done, String text) async {
  if (api is! PlacingApi) return done;
  final place = await (api as PlacingApi).placeOfText(text);
  return place.isEmpty ? done : '$done The note reads there now:\n$place';
}

/// The heading of the section in which [told] (see [_withPlace]) shows [text]; null when that is only the title of the note, or none is seen.
String? _sectionIn(String told, String text) {
  final lines = told.split('\n'), own = text.trim().split('\n').first.trim();
  final at = lines.lastIndexWhere((l) => l.trim() == own);
  return at < 0 ? null : lines.take(at).where((l) => RegExp(r'^#{2,6} ').hasMatch(l)).lastOrNull;
}

/// A row of a table (or another line) without the bars around it and with single spaces, to compare it.
String _asRow(String line) => line.trim().replaceAll(RegExp(r'^\||\|$'), '').replaceAll(RegExp(r'\s+'), ' ').trim();

/// Fails when a line of [text] is in the note already: a text is moved, not added once more.
Future<void> _notThere(ExtensionApi api, String text) async {
  if (api is! PlacingApi) return;
  // (sentences of the note once more as the points of a list: the list takes their place)
  String bare(String l) => l.trim().replaceFirst(RegExp(r'^(?:[-*+] (?:\[[ xX]\] )?|\d+[.)] )'), '');
  final points = [for (final l in text.split('\n')) if (l.trim().isNotEmpty) l.trim()], lines = [for (final l in (await _noteText(api)).split('\n')) l.trim()];
  if (points.length > 1 && points.every((l) => bare(l) != l && bare(l).length >= 15 && lines.contains(bare(l)))) {
    throw ToldError(tr('This line is in the note already: "{text}"', {'text': _shortened(bare(points.first))}),
        'Nothing was added: these lines are in the note already, without the marks of a list, and would be there twice. Turn them into the list where they are: call note.replaceText with the lines as they are now as "find" and the list as "replacement". Or call this again with "twice": true if they are to stand there twice.');
  }
  // (the same row once more, with or without the bars around it)
  if (!text.trim().contains('\n') && RegExp(r'[^\s|:-][^|]*\|').hasMatch(text) && (await _noteText(api)).split('\n').any((l) => l.trim().startsWith('|') && _asRow(l) == _asRow(text))) {
    throw ToldError(tr('This line is in the note already: "{text}"', {'text': _shortened(text.trim())}), 'Nothing was added: the table has this row already: "${text.trim()}". If you added it just now, it is done. Only if the row is to stand there twice, call this again with "twice": true.');
  }
  for (final line in text.split('\n').map((l) => l.trim()).where((l) => l.length >= 25).take(30)) {
    final start = line.length > 90 ? line.substring(0, 90) : line;
    if (!(await (api as PlacingApi).placeOfText(line)).split('\n').any((l) => l.trim().startsWith(start))) continue;
    throw ToldError(
      tr('This line is in the note already: "{text}"', {'text': _shortened(line)}),
      'Nothing was added: the note has this line already: "$line". To move it, use note.moveText (a new heading is added by itself first, then the lines are moved under it). Otherwise add only what is new, or call this again with "twice": true if the line is to stand there twice.',
    );
  }
}

/// "### - Cells": a line of a list that was made a heading is no line of a list any more.
String _plainHeadings(String text) => text.contains('```') ? text : text.replaceAllMapped(RegExp(r'^(#{2,6}) +[-*+] +(?=\S)', multiLine: true), (m) => '${m[1]} ');

/// The words of a line, without the marks of a heading and what it ends with.
String _bareTitle(String line) => line.trim().replaceFirst(RegExp(r'^#{1,6}\s+'), '').replaceAll('**', '').replaceFirst(RegExp(r'[\s.:]+$'), '').toLowerCase();

/// Fails when a heading of [text] is a line of the note already, as plain text, or is the very heading it is to stand next to ([beside]):
/// the title would be there twice, once as a heading and once below it.
Future<void> _notATitle(ExtensionApi api, String text, List<Object?> beside) async {
  if (api is! PlacingApi || text.contains('```')) return;
  final lines = text.split('\n').where((l) => l.trim().isNotEmpty).toList();
  for (final line in lines.where((l) => RegExp(r'^#{1,6} ').hasMatch(l)).take(12)) {
    final title = _bareTitle(line);
    if (title.isEmpty) continue;
    final words = line.trim().replaceFirst(RegExp(r'^#{1,6}\s+'), '').replaceFirst(RegExp(r'[\s.:]+$'), '');
    final there = (await (api as PlacingApi).placeOfText(words)).split('\n').where((l) => _bareTitle(l) == title);
    final plain = there.where((l) => !l.trimLeft().startsWith('#')).firstOrNull;
    final next = lines.length == 1 && beside.any((b) => b is String && _bareTitle(b) == title);
    if (plain == null && !(next && there.isNotEmpty)) continue;
    throw ToldError(
      tr('This line is in the note already: "{text}"', {'text': _shortened(plain ?? there.first)}),
      plain != null
          ? 'Nothing was added: the note has this line already, as plain text: "${plain.trim()}". To make that line the heading, call note.replaceText with "find": "${plain.trim()}" and "replacement": "${line.trim()}".'
          : 'Nothing was added: the note has this heading already: "${there.first.trim()}".',
    );
  }
}

/// What to tell a model whose call of [name] with [args] found nothing, when a line it named was deleted by one of its own calls [before]
/// (several calls are often sent at once): it goes on without that line, and the line would be lost. Empty otherwise.
String deletedBefore(Iterable<(String, Map<String, Object?>)> before, String name, Map<String, Object?> args) {
  // (the lines became something else in this request: that is what stands there now)
  final sought = name == 'note.replaceText' ? args['find'] : (name == 'note.deleteText' ? args['text'] : null);
  if (sought is String) {
    final lines = {for (final l in sought.split('\n')) if (_wordsOf(l).length > 7) _wordsOf(l)};
    String? now;
    for (final (tool, sent) in before) {
      if (tool == 'note.undo') now = null;
      final to = sent['replacement'];
      if (tool != 'note.replaceText' || sent['find'] is! String || to is! String || to.trim().isEmpty) continue;
      final was = {for (final l in (sent['find'] as String).split('\n')) _wordsOf(l)};
      if (lines.any(was.contains) && !to.contains(sought.trim())) now = to.trim();
      // (and that may have been written anew since)
      if (now != null && '${sent['find']}'.trim() == now) now = to.trim();
    }
    if (now != null) return ' You replaced it in this request yourself, and it is gone. In its place stands now:\n$now\nTo change that, use it as "find", as it stands here. If it says all it has to, nothing is left to do.';
  }
  if (name != 'note.replaceText' || args['find'] is! String) return '';
  final wanted = {for (final l in (args['find'] as String).split('\n')) if (_wordsOf(l).length > 2) _wordsOf(l)};
  final gone = <String>[];
  for (final (tool, sent) in before) {
    if (tool == 'note.undo') gone.clear();
    final text = tool == 'note.deleteText' ? sent['text'] ?? sent.values.firstOrNull : (tool == 'note.replaceText' && sent['replacement'] == '' ? sent['find'] : null);
    if (text is String) gone.addAll([for (final l in text.split('\n')) if (wanted.contains(_wordsOf(l))) l.trim()]);
  }
  return gone.isEmpty ? '' : ' You deleted "${gone.join('", "')}" in this request yourself: it is not in the note any more. If it is to stay, it has to be in what you write now.';
}

/// What to tell a model that put only a heading into the note, after it had deleted text in the same request ([before]) and written none
/// of it again: the text was to go under that heading, and is gone. Empty otherwise.
String deletedForHeading(Iterable<(String, Map<String, Object?>)> before, String name, Map<String, Object?> args) {
  final text = args['text'];
  if (name != 'note.insertText' || text is! String || !RegExp(r'^#{1,6} [^\n]+$').hasMatch(text.trim())) return '';
  var gone = <String>[];
  for (final (tool, sent) in before) {
    if (tool == 'note.undo') gone = [];
    final deleted = tool == 'note.deleteText' ? sent['text'] ?? sent.values.firstOrNull : null;
    if (deleted is String && _wordsOf(deleted).split(' ').length > 3) gone.add(deleted.trim());
    if (tool == 'note.insertText' || tool == 'note.replaceText') gone = [for (final g in gone) if (!'${sent['text'] ?? sent['replacement']}'.contains(_wordsOf(g))) g];
  }
  return gone.isEmpty ? '' : '\nYou deleted "${_shortened(gone.last)}" in this request, and it is nowhere in the note now. Was it to stand under this heading? Then add it there now with note.insertText: the user must not lose it.';
}

/// What to tell a model that worked on [request] when its call of [name] with [args], which worked, leaves the request undone after the
/// calls [before] it: it took out what it had put in itself, deleted only the heading of a section, or took back a change that was
/// meant for something else and stopped there. Empty otherwise.
String stillToDo(String request, Iterable<(String, Map<String, Object?>)> before, String name, Map<String, Object?> args) {
  if (name == 'note.undo') return meansOther(request) ? '\nThis only took your change back. The user meant another text or another place: do the same there now, before you answer.' : '';
  // (what was taken back, all of it, and is put in again)
  if (name == 'note.insertText' && wantsBack(request) && !meansOther(request) && before.any((b) => b.$1 == 'note.undo')) {
    return '\nThe user only wanted back what was there before, and this put something into the note again. Take it out now with note.deleteText.';
  }
  if (name == 'note.replaceText') {
    final left = restOfRange(request, '${args['find'] ?? ''}', '${args['replacement'] ?? ''}');
    if (left.isNotEmpty) return left;
  }
  if (const {'note.replaceText', 'note.deleteText', 'note.format'}.contains(name) && wantsBoth(request) && !before.any((b) => b.$1 == name) && '${args['find'] ?? args['text']}'.trim().split('\n').length < 2) {
    return '\nThat was one of the two the user speaks of. Do the same with the other one now, before you answer.';
  }
  // (two that are the wrong way round: many put one of them right, and then both say the same)
  if (name == 'note.replaceText' && saysMixedUp(request) && !before.any((b) => const {'note.replaceText', 'note.arrange'}.contains(b.$1)) && '${args['find']}'.trim().split('\n').length < 2) {
    return '\nThat is one of the two that are the wrong way round. The other one has to be put right too: change it now, before you answer.';
  }
  // (lines that were taken out, and are put in again as a table)
  if (name == 'note.insertText' && args['text'] is String) {
    final written = args['text'] as String;
    // (what was to become a table stands there twice when nothing was taken out)
    if (turnsInto(request) && RegExp(r'^\s*(?:\|.*\||[-*+] |\d+[.)] )', multiLine: true).hasMatch(written) && !before.any((b) => const {'note.deleteText', 'note.replaceText'}.contains(b.$1))) {
      return '\nThe user wanted those lines turned into this, not both. The lines it was made of still stand in the note: delete them now with note.deleteText.';
    }
    final gone = [for (final (tool, sent) in before) if (tool == 'note.deleteText' && sent['text'] is String) sent['text'] as String];
    if (_lostOnTheWay(gone, written) case final lost when lost.isNotEmpty) return lost;
    return _lostInTable([for (final (tool, sent) in before) if (tool == 'note.deleteText' && sent['text'] is String) sent['text']].join('\n'), written);
  }
  if (name != 'note.deleteText') return '';
  final text = args['text'] ?? args.values.firstOrNull;
  if (text is! String) return '';
  if (args['section'] == false && RegExp(r'^#{1,6} [^\n]+$').hasMatch(text.trim()) && deletesSection(request)) {
    return '\nThe user asked for the section to be deleted, not only its heading. Delete the lines that stood under this heading now, each with note.deleteText.';
  }
  final own = <String>[];
  for (final (tool, sent) in before) {
    if (tool == 'note.undo') own.clear();
    if (tool == 'note.insertText' && sent['text'] is String) own.add((sent['text'] as String).trim());
  }
  // (it was there twice, and one of the two is gone)
  final row = _asRow(text);
  if (own.where((t) => _asRow(t) == row).length - before.where((b) => b.$1 == 'note.deleteText' && b.$2['text'] is String && _asRow(b.$2['text'] as String) == row).length > 1) {
    return '\nIt is still in the note once, as it should be: do not add it again.';
  }
  return own.contains(text.trim()) ? '\nThat was the text you added in this request yourself: it is not in the note any more. Was it at the wrong place? Then add it at the right one now with note.insertText. Do not say that it was added while it is not there.' : '';
}

/// Whether the call of tool [name] with [args] would delete a text that one of the calls [before] it (those that worked, in this request)
/// moved: a model that takes a move for a copy "cleans up" the old place, and the only copy would be gone.
bool deletesMoved(Iterable<(String, Map<String, Object?>)> before, String name, Map<String, Object?> args) {
  final deletes = name == 'note.deleteText' || name == 'note.replaceText' && args['replacement'] == '';
  if (!deletes) return false;
  String plain(Object? v) => v is! String ? '' : _typedOf(v).text.replaceAll(RegExp(r'[\s*#>-]+'), ' ').trim().toLowerCase();
  final gone = plain(name == 'note.deleteText' ? args['text'] ?? args.values.firstOrNull : args['find']);
  final moved = <String>[];
  for (final (tool, sent) in before) {
    if (tool == 'note.undo') moved.clear();
    if (tool == 'note.moveText') moved.add(plain(sent['text']));
  }
  return moved.any((m) => m.isNotEmpty && gone.contains(m));
}

/// Whether a call of [name] with [args] adds a text that the calls [before] it moved, which stands at its new place already.
bool addsMoved(Iterable<(String, Map<String, Object?>)> before, String name, Map<String, Object?> args) {
  if (name != 'note.insertText' || args['twice'] == true || args['text'] is! String) return false;
  var moved = <String>{};
  for (final (tool, sent) in before) {
    if (tool == 'note.undo' || tool == 'note.deleteText') moved = {};
    if (tool == 'note.moveText' && sent['text'] is String) moved.add(_wordsOf(sent['text'] as String));
  }
  final own = _wordsOf(args['text'] as String);
  return own.isNotEmpty && moved.contains(own);
}

/// Whether the last of the calls [now] put back by hand what one of the calls [last] of the answer before had replaced.
bool putBackByHand(List<(String, Map<String, Object?>)> last, List<(String, Map<String, Object?>)> now) {
  if (now.isEmpty || now.last.$1 != 'note.replaceText') return false;
  final (_, back) = now.last;
  return last.any((l) => l.$1 == 'note.replaceText' && '${l.$2['find']}'.trim() == '${back['replacement']}'.trim() && '${l.$2['replacement']}'.trim() == '${back['find']}'.trim());
}

/// What to say when [request] wants all the amounts of [note] changed: the lines of its lists with an amount that none of the texts
/// [written] has.
String amountsLeft(String request, String note, List<String> written) {
  if (!rescales(request)) return '';
  final amount = RegExp(r'^\s*[-*+] \d'), done = written.join('\n');
  final left = [for (final l in note.split('\n')) if (amount.hasMatch(l) && !done.contains(l.trim())) l.trim()];
  return left.isEmpty || left.length > 20 ? '' : '\nStill as they were: ${left.map((l) => '"$l"').join(', ')}. Work these out too and change them, before you answer.';
}

/// What to say when the line [put] of [note] was changed where it stands, and [request] names another section, as the place it is to be at.
String namedElsewhere(String request, String note, String put) {
  final line = put.trim();
  if (line.isEmpty || line.contains('\n') || line.startsWith('#')) return '';
  String words(String s) => ' ${s.toLowerCase().split(RegExp(r'[^\p{L}\d]+', unicode: true)).where((w) => w.isNotEmpty).join(' ')} ';
  final said = words(request);
  var under = '';
  String? at;
  final named = <String>{};
  for (final l in note.split('\n')) {
    if (RegExp(r'^#{2,6} ').hasMatch(l)) {
      under = l.trim();
      if (words(under).trim().length > 3 && said.contains(words(under))) named.add(under);
    } else if (at == null && l.contains(line)) {
      at = under;
    }
  }
  if (at == null || at.isEmpty || named.length != 1 || named.single == at) return '';
  return '\nThis line stands under "$at", and the user named "${named.single}". Is it to be there? Then move it there now with note.moveText, before you answer.';
}

/// What to say when the new line [put] ("- to thrive = gedeihen, bl\u00fchen") says all that another line of [note] says of the same thing, and
/// [request] was to make one of them.
String leftTwice(String request, String note, String put) {
  final entry = RegExp(r'^\s*(?:[-*+] |\d+[.)] )?(.{2,60}?)\s*(?:=|:|\u2013|\u2014| - )\s*(\S.*)$');
  if (put.trim().contains('\n') || !RegExp(r'\b(?:twice|double|doubled|duplicates?|merge|combine|one line|doppelt|zweimal|zusammen\w*|eine[rn]? zeile|deux fois|double|doublon|une seule ligne|fusionne\w*|dos veces|duplicad[oa]s?|una (?:sola )?linea|due volte|doppi[oa]|una (?:sola )?riga|unisci)\b', caseSensitive: false).hasMatch(request.replaceAll('\u00ed', 'i'))) return '';
  final now = entry.firstMatch(put.trim());
  if (now == null) return '';
  List<String> bare(String t) => _wordsOf(t).split(RegExp(r'[^\p{L}\d]+', unicode: true)).where((w) => w.isNotEmpty).toList();
  final words = bare(now[2]!).toSet();
  for (final l in note.split('\n')) {
    final m = entry.firstMatch(l);
    if (m == null || l.trim() == put.trim() || _wordsOf(m[1]!) != _wordsOf(now[1]!) || bare(m[2]!).isEmpty || !bare(m[2]!).every(words.contains)) continue;
    return '\nThe line "${l.trim()}" still stands in the note beside this one, which says all of it. Delete it now with note.deleteText, before you answer.';
  }
  return '';
}

/// [text] as the next step of a list of steps when it was numbered as part of one ("1.1 ..." below "1. ...") and the list has no such parts.
String asNextStep(String note, String text, Object? after) {
  final part = RegExp(r'^\s*\d+\.\d+[.)]?\s+(?=\S)').firstMatch(text);
  if (part == null || after is! String || after.trim().isEmpty || text.trim().contains('\n') || RegExp(r'^\s*\d+\.\d+[.)]?\s', multiLine: true).hasMatch(note)) return text;
  final step = note.split('\n').where((l) => l.contains(after.trim())).map(RegExp(r'^\s*(\d+)([.)]) ').firstMatch).firstOrNull;
  return step == null ? text : '${int.parse(step[1]!) + 1}${step[2]} ${text.substring(part.end)}';
}

/// Why only the head of a table is not to be replaced: [to] has fewer columns than the rows below it in [note], which stay as they
/// are (a column more is written row by row, and that is fine); or it says another unit than the numbers below it are in. Null when it is fine.
String? headAlone(String note, String find, String to) {
  List<String> cells(String l) => [for (final c in l.trim().replaceAll(RegExp(r'^\||\|$'), '').split('|')) c.trim()];
  final head = find.trim(), now = to.trim();
  if (!head.startsWith('|') || !now.startsWith('|') || head.contains('\n') || now.contains('\n')) return null;
  final lines = note.split('\n'), at = lines.indexWhere((l) => l.trim() == head);
  if (at < 0 || at + 2 >= lines.length || !RegExp(r'^\s*\|?[\s|:-]*-[\s|:-]*$').hasMatch(lines[at + 1])) return null;
  final rows = lines.skip(at + 2).takeWhile((l) => l.trim().startsWith('|')).toList(), old = cells(head), next = cells(now);
  if (rows.isEmpty) return null;
  final whole = 'Call note.replaceText with the whole table as "find" (the head, the line under it and all ${rows.length} rows) and the whole new table as "replacement"';
  if (next.length < old.length && rows.any((r) => cells(r).length > next.length)) return 'Nothing was changed: the new head has ${next.length} columns, and the rows below it would keep ${old.length}. $whole.';
  if (next.length != old.length) return null;
  final unit = RegExp(r'\b(?:km|kilometers?|kilometres?|kilometer|mi|miles|meilen|m|metres?|meters?|meter|ft|feet|cm|inch|inches|kg|lbs?|pounds?|pfund|g|gramm|grams?|oz|ounces?|celsius|fahrenheit|kelvin|chf|eur|euro|usd|dollars?|minutes?|minuten|hours?|stunden)\b', caseSensitive: false);
  for (var i = 0; i < old.length; i++) {
    final a = unit.firstMatch(old[i])?[0]?.toLowerCase(), b = unit.firstMatch(next[i])?[0]?.toLowerCase();
    if (a == null || b == null || a == b || a.substring(0, 1) == b.substring(0, 1) && (a.length < 3 || b.length < 3) && a != 'm' && b != 'm') continue;
    if (rows.every((r) => i < cells(r).length && RegExp(r'^[\d.,\s]+$').hasMatch(cells(r)[i]))) return 'Nothing was changed: the numbers below "${old[i]}" are in that unit, and would be wrong below "${next[i]}". Work out every one of them. $whole. Only if the numbers were right and the head was wrong, call this again with "twice": true.';
  }
  return null;
}

/// Where in [note] the new line [text] belongs that is to go to the end, or to the very top ([top]): the last line of the list it goes on
/// with, null when nothing says so. ("- 2023: 421 ppm" below "- 2020: 414 ppm", and not below the questions at the end.)
String? listOfItsKind(String note, String text, {bool top = false}) {
  if (text.trim().contains('\n') || text.trim().isEmpty) return null;
  final lines = [for (final l in note.split('\n')) if (l.trim().isNotEmpty) l.trim()];
  if (top) {
    // (a few words above the title of a numbered list are its first point; with their number they find the list by themselves)
    final at = lines.indexWhere((l) => RegExp(r'^1[.)] ').hasMatch(l));
    return at < 1 || at > 2 || RegExp(r'^#|^\d+[.)] |[.!?:]$').hasMatch(text.trim()) || text.trim().split(RegExp(r'\s+')).length > 6 || lines.length < at + 2 || !RegExp(r'^2[.)] ').hasMatch(lines[at + 1]) ? null : lines[at];
  }
  String shape(String l) => l.trim().toLowerCase().replaceAll(RegExp(r'\d+(?:[.,]\d+)?'), '0');
  final own = shape(text);
  if (!RegExp(r'^[-*+] .*0.*0').hasMatch(own) || lines.isEmpty || shape(lines.last) == own) return null;
  final alike = [for (final l in lines) if (shape(l) == own) l];
  return alike.length < 2 ? null : alike.last;
}

/// The last line of the list of [note] that [text] is like ("- voir: j'ai vu" goes on with "- finir: j'ai fini"), when it is to go under
/// another heading than that list. Null when it is fine where it goes, or nothing says so.
String? listItIsLike(String note, String text, Object? after) {
  final point = RegExp(r"^(?:[-*+] )?([^:\n]{1,40}):\s+([\p{L}]+['\u2019]?[\p{L}]*)\s+\S", unicode: true);
  final own = point.firstMatch(text.trim())?[2]?.toLowerCase();
  if (own == null || after is! String || after.trim().isEmpty || text.trim().contains('\n')) return null;
  final lines = [for (final l in note.split('\n')) if (l.trim().isNotEmpty) l.trim()], at = lines.indexWhere((l) => l.contains(after.trim()));
  int section(int i) => lines.sublist(0, i + 1).lastIndexWhere((l) => l.startsWith('#'));
  final alike = [for (final (i, l) in lines.indexed) if (RegExp(r'^[-*+] ').hasMatch(l) && point.firstMatch(l)?[2]?.toLowerCase() == own) i];
  if (at < 0 || alike.length < 2 || alike.map(section).toSet().length != 1 || section(at) == section(alike.last)) return null;
  // (the place has a list of its own that is as much like it)
  return lines[alike.last];
}

/// Whether the plain line [text] would stand between two numbered steps of [note] when it goes after [after].
bool betweenSteps(String note, String text, Object? after) {
  if (after is! String || after.trim().isEmpty || text.trim().contains('\n') || RegExp(r'^\s*(?:\d+[.)]|[-*+>#|]|\$)').hasMatch(text)) return false;
  final lines = [for (final l in note.split('\n')) if (l.trim().isNotEmpty) l], at = lines.indexWhere((l) => l.contains(after.trim()));
  int? step(int i) => i < 0 || i >= lines.length ? null : int.tryParse(RegExp(r'^\s*(\d+)[.)] ').firstMatch(lines[i])?[1] ?? '');
  // (an answer goes below its question, and is no question itself)
  if (at >= 0 && (lines[at].trimRight().endsWith('?') || RegExp(r'^\W*(?:answer|solution|antwort|l\u00f6sung|r\u00e9ponse|respuesta|risposta)\b', caseSensitive: false).hasMatch(text))) return false;
  return step(at) != null && step(at + 1) == step(at)! + 1;
}

/// What to say when the day [value] of a new task is more than a month ago: a model that reads "31 January" in December takes the year it
/// is, and not the next one. Empty when it is not.
String longPast(Object? value) {
  final day = value is String && value.length >= 10 ? DateTime.tryParse(value.substring(0, 10)) : null, now = DateTime.now();
  if (day == null || now.difference(day).inDays <= 31) return '';
  String two(int n) => '$n'.padLeft(2, '0');
  var next = DateTime(now.year, day.month, day.day);
  if (next.isBefore(DateTime(now.year, now.month, now.day))) next = DateTime(now.year + 1, day.month, day.day);
  return 'That day is long past: today is ${now.year}-${two(now.month)}-${two(now.day)}. The next such day is ${next.year}-${two(next.month)}-${two(next.day)}. Call this again with the right day.';
}

/// What to say when the table [to] has a column that [from] did not have and that has nothing in it.
String emptyColumn(String from, String to) {
  List<List<String>> table(String s) => [for (final l in s.split('\n')) if (l.trim().startsWith('|') && !RegExp(r'^[\s|:-]+$').hasMatch(l.replaceAll(RegExp(r'\|\s*\|'), '|x|')) ) [for (final c in l.trim().replaceAll(RegExp(r'^\||\|$'), '').split('|')) c.trim()]];
  final rows = table(to), old = table(from);
  if (rows.length < 3 || old.isEmpty) return '';
  for (var i = 0; i < rows.first.length; i++) {
    if (rows.first[i].isEmpty || old.first.contains(rows.first[i]) || rows.skip(1).any((r) => i < r.length && r[i].isNotEmpty)) continue;
    return '\nThe new column "${rows.first[i]}" is empty. If its values are known or can be worked out from the other columns, fill them in now, before you answer. If only the user has them, say that the column is empty.';
  }
  return '';
}

/// [text] with the number of the point [before] in [note] when it is a few plain words that go before it: a list goes on with its marks.
String asPointBefore(String note, String text, Object? before) {
  final own = text.trim();
  if (before is! String || before.trim().isEmpty || own.contains('\n') || own.isEmpty || RegExp(r'^(?:\d+[.)] |[-*+>#|$])|[.!?:]$').hasMatch(own) || own.split(RegExp(r'\s+')).length > 8) return text;
  final line = note.split('\n').where((l) => l.contains(before.trim())).firstOrNull;
  final number = line == null ? null : RegExp(r'^\s*(\d+[.)]) ').firstMatch(line);
  return number == null ? text : '${number[1]} $own';
}

/// [to] with the language after the marks of its code that the code [find] has in [note] and the model left out ("```python").
String withLanguage(String note, String find, String to) {
  if (!RegExp(r'^\s*```\s*\n').hasMatch(to) || !RegExp(r'^\s*```\w*\s*\n').hasMatch(find)) return to;
  final first = find.trimLeft().split('\n').skip(1).where((l) => l.trim().isNotEmpty).firstOrNull;
  if (first == null) return to;
  final named = RegExp('^```(\\w+)[ \\t]*\\n(?:[ \\t]*\\n)*${RegExp.escape(first)}', multiLine: true).firstMatch(note);
  return named == null ? to : to.replaceFirst('```', '```${named[1]}');
}

/// The line of [note] that has [find] in its middle when [to] is a whole line of its own ("- [ ] read chapter 3"): put there it would be a
/// line within a line. Null when it is fine.
String? withinLine(String note, String find, String to) {
  final own = find.trim();
  if (own.isEmpty || own.contains('\n') || !RegExp(r'^\s*(?:[-*+] |#{1,6} |\d+[.)] )\S').hasMatch(to) || RegExp(r'^(?:[-*+] |#{1,6} |\d+[.)] )').hasMatch(own)) return null;
  final line = note.split('\n').where((l) => l.contains(own)).firstOrNull;
  if (line == null) return null;
  final before = line.substring(0, line.indexOf(own)).replaceFirst(RegExp(r'^\s*(?:[-*+] (?:\[[ xX]\] )?|#{1,6} |\d+[.)] |\*\*|>\s?)*'), '');
  return RegExp(r'[\p{L}\d]', unicode: true).hasMatch(before) ? line.trim() : null;
}

/// [to] without its last word when that word follows [find] in [note] already ("stormed" to "stormed the", before "the Bastille").
String withoutDoubled(String note, String find, String to) {
  final own = find.trim(), at = own.isEmpty ? -1 : note.indexOf(own);
  if (at < 0) return to;
  final next = RegExp(r'^[ \t]+(\p{L}+)', unicode: true).firstMatch(note.substring(at + own.length))?[1];
  final last = RegExp(r'[^\s,;:.]([ \t]+(\p{L}+))$', unicode: true).firstMatch(to);
  if (next == null || last == null || last[2]!.toLowerCase() != next.toLowerCase() || own.toLowerCase().endsWith(next.toLowerCase())) return to;
  return to.substring(0, to.length - last[1]!.length);
}

/// The line of [note] with the same name and another number as [text] ("finished: 2" for "finished: 5"), when it is to go right beside that one.
String? otherValue(String note, String text, List<Object?> beside) {
  final value = RegExp(r'^\W*([\p{L}][\p{L} ]{1,30}):\s*\d+(?:[.,]\d+)?\s*\S{0,6}$', unicode: true), own = value.firstMatch(text.trim())?[1]?.trim().toLowerCase();
  if (own == null || text.trim().contains('\n')) return null;
  for (final l in note.split('\n')) {
    if (value.firstMatch(l.trim())?[1]?.trim().toLowerCase() == own && l.trim() != text.trim() && beside.any((b) => b is String && b.trim().isNotEmpty && l.contains(b.trim()))) return l.trim();
  }
  return null;
}

/// What to say when [request] names a number of people and [note] still says another one ("Serves 4").
String peopleLeft(String request, String note) {
  const who = r'(?:people|persons?|servings?|portions?|guests?|personen|leute|portionen|g\u00e4ste|personnes?|parts|personas|raciones|persone|porzioni)';
  final now = RegExp('(\\d+)\\s+$who\\b', caseSensitive: false).allMatches(request).toList();
  if (now.length != 1) return '';
  final line = RegExp('^\\W*(?:(?:serves|makes|yields|for|f\u00fcr|pour|para|per|ergibt|reicht f\u00fcr)\\s+(\\d+)|(\\d+)\\s+$who)\\b[^\\n]{0,20}\$', caseSensitive: false);
  for (final l in note.split('\n')) {
    final m = line.firstMatch(l.trim());
    if (m != null && (m[1] ?? m[2]) != now.single[1]) return '\nThe note still says "${l.trim()}". If that is the number the user wants to be another, change that line too, before you answer.';
  }
  return '';
}

/// What to say when a section was deleted for [request], which is to move it, and its heading is not in [note] any more.
String headingLost(String request, String note, Iterable<(String, Map<String, Object?>)> before) {
  if (!RegExp(r'\b(?:mov(?:e|ed|ing)|verschieb\w*|versetz\w*|d\u00e9plac\w*|muev\w*|mover|spost\w*)\b', caseSensitive: false).hasMatch(request)) return '';
  final undone = before.toList().lastIndexWhere((b) => b.$1 == 'note.undo');
  for (final (tool, sent) in before.skip(undone + 1)) {
    final gone = tool == 'note.deleteText' && sent['section'] == true ? '${sent['text'] ?? ''}'.trim().split('\n').first : '';
    if (!gone.startsWith('#') || _bareTitle(gone).isEmpty || note.split('\n').any((l) => _bareTitle(l) == _bareTitle(gone))) continue;
    return '\nThe heading "$gone" was deleted with its section and is not in the note now. The section was to be moved, not to lose its heading: add it above its lines now, before you answer.';
  }
  return '';
}

/// What to say when [text], the answer to one of the questions [asked] in the chat, stands apart from that question, which is in [note].
String answerApart(String request, Iterable<String> asked, String note, Object? text) {
  if (text is! String || text.trim().isEmpty || !RegExp(r'\b(?:answer|antwort|r\u00e9ponse|respuesta|risposta)\b', caseSensitive: false).hasMatch(request) || namesEnd(request)) return '';
  final lines = [for (final l in note.split('\n')) if (l.trim().isNotEmpty) l.trim()];
  final own = _wordsOf(text.trim().split('\n').first);
  for (final q in asked) {
    if (!q.contains('?') || _wordsOf(q).split(' ').length < 3) continue;
    final at = lines.indexWhere((l) => _wordsOf(l) == _wordsOf(q));
    if (at < 0) continue;
    if (own.isEmpty || lines.skip(at).take(2).any((l) => _wordsOf(l).contains(own))) return '';
    return '\nThe question it answers is in the note: "${lines[at]}". The answer belongs right below it. Move it there now, before you answer: note.moveText with the text you added and "after": "${lines[at]}".';
  }
  return '';
}

/// What to say when the point [text] stands alone at the end of [note], below something that is no list, while [note] has lists it can belong to.
String pointAtEnd(String request, String note, Object? text) {
  if (text is! String || text.trim().contains('\n') || !RegExp(r'^[-*+] (?!\[)\S').hasMatch(text.trim())) return '';
  final lines = [for (final l in note.split('\n')) if (l.trim().isNotEmpty) l.trim()];
  bool point(String l) => RegExp(r'^[-*+] (?!\[)\S').hasMatch(l);
  if (lines.length < 4 || lines.last != text.trim() || point(lines[lines.length - 2]) || lines[lines.length - 2].startsWith('#')) return '';
  final lists = <({String heading, String last})>[];
  var heading = '';
  for (var i = 0; i < lines.length - 1; i++) {
    if (lines[i].startsWith('#')) heading = lines[i];
    if (point(lines[i]) && !point(lines[i + 1])) lists.add((heading: heading, last: lines[i]));
  }
  if (lists.isEmpty) return '';
  // (the message names one of them: "Vokabel" for "## Vokabeln")
  Set<String> stems(String s) => {for (final w in _wordsOf(s).split(' ')) if (w.length > 3) w.substring(0, w.length > 5 ? 5 : w.length)};
  final named = [for (final l in lists) if (stems(l.heading).intersection(stems(request)).isNotEmpty) l];
  final fit = named.length == 1 ? named : lists;
  return '\nIt stands alone at the very end now, below "${_shortened(lines[lines.length - 2])}", and that is no list. ${fit.length == 1 ? 'Move it to the list it belongs to' : 'If it belongs to one of these lists, move it there'}, before you answer: note.moveText with "text": "${text.trim()}" and "after": ${fit.take(5).map((l) => '"${l.last}"${l.heading.isEmpty ? '' : ' (under "${l.heading}")'}').join(' or ')}.';
}

/// [text] as [note] has it: with the number the step has now, and without a full stop it does not have.
String _asInNote(String note, String text) => withItsNumber(note, withoutAddedStop(note, text));

/// [to] without the sign at its end that [asked] had and [find], which is what the note has, does not.
String _sameEnd(String asked, String find, String to) {
  final own = asked.trim(), end = to.trimRight(), number = RegExp(r'^\d{1,3}[.)] ');
  // (the step has another number by now: so does what is put there)
  if ((number.firstMatch(own)?[0], number.firstMatch(find.trim())?[0]) case (final was?, final now?) when was != now) {
    return to.trimLeft().startsWith(was) ? '$now${to.trimLeft().substring(was.length)}' : to;
  }
  return find.trim() != own && own.isNotEmpty && end.endsWith(own[own.length - 1]) ? end.substring(0, end.length - 1) : to;
}

/// The whole row of a table of [note] that [given] is without the sign at one of its ends: deleted without it, a "| " would be left over.
String _rowIn(String note, String given) {
  final text = _asInNote(note, given), row = asRow(note, text);
  return row != text && note.split('\n').any((l) => l.trim() == row) ? row : text;
}

/// What to say when something that is no heading was put above the title at the top of [note].
String aboveTitle(String note) {
  final lines = [for (final l in note.split('\n')) if (l.trim().isNotEmpty) l.trim()];
  if (lines.length < 2 || lines[0].startsWith('#') || !RegExp(r'^# \S').hasMatch(lines[1])) return '';
  return '\nIt stands above the title "${lines[1]}" now. Unless the user wants it there, move it below: note.moveText with the text and "after": "${lines[1]}".';
}

/// What to say when [find] was to be replaced everywhere and [note] still has it with other capitals.
String otherCapitals(Object? find, Object? to, String note) {
  if (find is! String || to is! String || to.toLowerCase().contains(find.toLowerCase()) || !RegExp(r"^\p{L}[\p{L} '-]{2,}$", unicode: true).hasMatch(find)) return '';
  final left = {for (final m in RegExp(RegExp.escape(find), caseSensitive: false, unicode: true).allMatches(note)) m[0]!}..remove(find);
  return left.isEmpty ? '' : '\nThe note still has it written ${left.map((l) => '"$l"').join(' and ')}. If that is meant too, replace it as well, with capitals as they stand there, before you answer.';
}

/// What to say when [to] has another number of people than [from] had ("for 4 people") and [note] still has its amounts.
String portionsChanged(Object? from, Object? to, String note) {
  final people = RegExp(r'(\d+)\s+(?:people|persons?|servings?|portions?|guests?|personen|leute|portionen|g\u00e4ste|personnes?|parts|personas|raciones|persone|porzioni)\b', caseSensitive: false);
  if (from is! String || to is! String) return '';
  final was = people.firstMatch(from)?[1], now = people.firstMatch(to)?[1];
  if (was == null || now == null || was == now) return '';
  final amount = RegExp(r'^\s*(?:[-*+] )?(?:\d+(?:[.,/]\d+)?|[\u00bd\u00bc\u00be])\s*(?:g|kg|mg|ml|cl|dl|l|tsp|tbsp|cups?|EL|TL|el|tl|c\.|x)?\s+\p{L}', unicode: true);
  final left = [for (final l in note.split('\n')) if (amount.hasMatch(l) && !people.hasMatch(l) && !to.contains(l.trim())) l.trim()];
  if (left.length < 2) return '';
  return '\nIt was for $was and is for $now now. These amounts are in the note: ${left.take(12).map((l) => '"$l"').join(', ')}. Change those that are still for $was before you answer, and leave them only if the user wants that. Those you changed already are right.';
}

/// What to say when the new title [title] is what the heading at the top of [note] says already, and [request] is about the title.
String sameAsHeading(String request, String note, Object? title) {
  final top = note.split('\n').where((l) => l.trim().isNotEmpty).firstOrNull ?? '';
  if (title is! String || !top.startsWith('#') || !RegExp(r'\b(?:title|heading|titel|\u00fcberschrift|titre|t\u00edtulo|titolo)\b', caseSensitive: false).hasMatch(request)) return '';
  // (the title was put right, the heading that says nearly the same was not)
  if (_bareTitle(top) != _bareTitle(title)) {
    Set<String> words(String s) => {for (final w in RegExp(r'[\p{L}\d]{4,}', unicode: true).allMatches(s.toLowerCase())) w[0]!};
    if (words(top).intersection(words(title)).isEmpty) return '';
    return '\nThe heading at the top of the note still reads "${top.trim()}". That is the title the user sees in the note, so nothing has changed for them yet: call note.replaceText now with "${top.trim()}" as "find", and answer only after that.';
  }
  return '\nThat is the very text of the heading at the top of the note, "${top.trim()}". If the user says that something in it is wrong, the heading still has it: put it right there with note.replaceText, and give the note the same title without it, before you answer.';
}

/// The words of the line [text] that is to be deleted which the table among the texts [written] does not have. Empty when there is none.
List<String> wordsNotInTable(String text, List<String> written) {
  final table = written.where((w) => RegExp(r'^\s*\|.*\n\s*\|', multiLine: true).hasMatch(w)).lastOrNull?.toLowerCase();
  if (table == null || text.contains('|') || text.trim().contains('\n')) return const [];
  return [
    for (final m in RegExp(r'\p{L}{4,}', unicode: true).allMatches(text))
      if (m[0]!.toLowerCase() case final w when !_smallWords.contains(w) && !table.contains(w.length > 6 ? w.substring(0, w.length - 2) : w)) m[0]!,
  ];
}

/// What the model is told came of [UndoApi.undoAssistant].
String toldUndone(({int undone, int stay, int mixed}) r, {bool all = false}) {
  const byHand = 'Change it back yourself with the other tools: what was done is in the conversation, what is there now note.get tells.';
  if (r.undone == 0 && r.stay == 0 && r.mixed == 0) return 'Nothing was taken back: the app has no open change of that request any more (the user kept it or took it back). $byHand';
  final left = r.stay + r.mixed;
  if (left == 0 && all) return 'Done: everything you changed in the note is as it was before you began (except what the user has kept).';
  if (r.mixed > 0 && r.undone == 0 && r.stay == 0) return 'Nothing was taken back yet: an earlier request of the user had a part in the same place. If the user wants the note as it was before all of your changes, call note.undo with "all": true. If only the last change is meant, take it back yourself with the other tools: what was done is in the conversation, what is there now note.get tells.';
  if (left == 0) return 'Done: everything the last request changed in the note is as it was before. What it had taken out is there again, what it had added is gone.';
  return '${r.undone > 0 ? 'Done in part: ${r.undone} ${r.undone == 1 ? 'place is' : 'places are'} as before, but' : 'Nothing was taken back:'} $left ${left == 1 ? 'place was' : 'places were'} changed again since. $byHand';
}

/// The typed lines note.arrange is given, in their new order.
({String text, bool ink}) _orderOf(Map<String, Object?> args) {
  final (:text, :ink) = _typedOf(_text(args, 'text', lone: true));
  return (text: _plainHeadings(text), ink: ink);
}

/// The lines of the order [text] that the note has with other marks ("300 euros?" for "300 euros"), as they stand in [note]: an order
/// moves lines, it does not write them anew, and a model that settled a question with it takes that for done.
List<String> _keptAsWas(String text, String note) {
  String bare(String l) => l.trim().replaceFirst(RegExp(r'^(?:[-*+] (?:\[[ xX]\] )?|\d+[.)] |#{1,6} |> )'), '').replaceAll(RegExp(r'[*_~=`\\|]|\s+'), ' ').replaceAll(RegExp(r' +'), ' ').trim();
  String letters(String l) => bare(l).replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '').toLowerCase();
  final there = [for (final l in note.split('\n')) if (letters(l).isNotEmpty) l.trim()];
  final same = {for (final l in there) bare(l)};
  return [
    for (final l in text.split('\n'))
      if (letters(l).isNotEmpty && !same.contains(bare(l)))
        if (there.where((t) => letters(t) == letters(l)).toList() case [final one]) one,
  ];
}

/// The headings that the order [text] leaves out, when nothing else is wrong with it ([e]): two sections that are put together need one
/// heading less. Null when more is missing, or when such a heading cannot be told from other text of the [note].
List<String>? _headingsLeftOut(String note, ArrangeError e) {
  if (e.added.isNotEmpty || e.missing.isEmpty || e.missing.length > 2 || !e.missing.every((l) => RegExp(r'^#{2,6} ').hasMatch(l))) return null;
  final lines = [for (final l in note.split('\n')) l.trim()];
  return e.missing.every((l) => l.allMatches(note).length == 1 && lines.contains(l)) ? e.missing : null;
}

/// When the order [text] has all the lines of the note and up to three new ones ([e]): the order without those, and where each of them
/// goes. Null when that is not what is wrong with it.
({String text, List<({String line, String? after, String? before})> added})? _newIn(String text, ArrangeError e) {
  if (e.missing.isNotEmpty || e.added.isEmpty || e.added.length > 3 || text.contains('```')) return null;
  final lines = [for (final l in text.split('\n')) if (l.trim().isNotEmpty) l.trim()];
  // (a line of the note written twice is no new line)
  if (e.added.any((a) => lines.where((l) => _wordsOf(l) == _wordsOf(a)).length > 1) || lines.every(e.added.contains)) return null;
  final first = lines.firstWhere((l) => !e.added.contains(l)), start = lines.indexOf(first);
  return (
    text: [for (final l in text.split('\n')) if (!e.added.contains(l.trim())) l].join('\n'),
    added: [
      for (final (i, l) in lines.indexed)
        if (e.added.contains(l)) i < start ? (line: l, after: null, before: first) : (line: l, after: lines[i - 1], before: null),
    ],
  );
}

/// The text of the open note as the model reads it; empty where text cannot be placed (then nothing depends on it).
Future<String> _noteText(ExtensionApi api) async => api is PlacingApi ? '${(await api.note())['text']}' : '';

/// The words of a line: without the marks of a heading or a list, and what it ends with.
String _wordsOf(String line) => _bareTitle(line).replaceFirst(RegExp(r'^(?:\d+[.)]|[-*+](?: \[[ xX]\])?) '), '');

/// The line of [note] named by [place] that [text] says again with more to it ("Raffaello" and "Raffaello: a painter"): it is to be
/// completed, not to stand there twice.
String? _completes(String note, String text, List<Object?> place) {
  final said = _wordsOf(text);
  if (text.trim().contains('\n') || RegExp(r'^#{1,6} ').hasMatch(text.trim())) return null;
  for (final p in place.whereType<String>()) {
    final words = _wordsOf(p);
    if (words.length < 3 || p.trim().contains('\n') || !said.startsWith(words) || said == words || !RegExp(r'[=:]$').hasMatch(words) && !RegExp(r'^\s*[:=(,\u2013\u2014-]').hasMatch(said.substring(words.length))) continue;
    final line = note.split('\n').where((l) => _wordsOf(l) == words && !RegExp(r'^#{1,6} ').hasMatch(l.trim())).firstOrNull;
    if (line != null) return line.trim();
  }
  return null;
}

/// The lines that stand elsewhere in [after] than in [before], beside the lines that kept their order: what a new order moved.
List<String> _movedLines(String before, String after) {
  List<String> lines(String t) => [for (final l in t.split('\n')) if (l.trim().isNotEmpty) l.trim()];
  final a = lines(before), b = lines(after);
  if (a.length > 300 || b.length > 300) return const [];
  final longest = [for (var i = 0; i <= a.length; i++) List.filled(b.length + 1, 0)];
  for (var i = a.length - 1; i >= 0; i--) {
    for (var j = b.length - 1; j >= 0; j--) {
      longest[i][j] = a[i] == b[j] ? longest[i + 1][j + 1] + 1 : (longest[i + 1][j] >= longest[i][j + 1] ? longest[i + 1][j] : longest[i][j + 1]);
    }
  }
  final moved = <String>[];
  var i = 0, j = 0;
  while (i < a.length) {
    if (j < b.length && a[i] == b[j]) {
      i++;
      j++;
    } else if (j < b.length && longest[i][j + 1] > longest[i + 1][j]) {
      j++;
    } else {
      moved.add(a[i++]);
    }
  }
  return moved;
}

/// Fails when the first or the last line of [to] stands in [note] right beside [find] already: it was put there before, and the lines around it
/// were then written anew with it.
void _notOnceMore(String note, String find, String to) {
  final from = find.trim(), lines = [for (final l in to.split('\n')) if (l.trim().isNotEmpty) l.trim()], at = note.indexOf(from);
  if (lines.length < 2 || at < 0) return;
  final above = note.substring(0, at).trimRight().split('\n').last.trim(), below = note.substring(at + from.length).trimLeft().split('\n').first.trim();
  final own = {for (final l in from.split('\n')) _wordsOf(l)};
  for (final (there, line) in [(above, lines.first), (below, lines.last)]) {
    if (_wordsOf(line).length < 4 || line.startsWith('|') || line.startsWith('```') || _wordsOf(there) != _wordsOf(line) || own.contains(_wordsOf(line))) continue;
    throw ToldError(tr('This line is in the note already: "{text}"', {'text': _shortened(line)}), 'Nothing was changed: "${_shortened(there)}" is in the note already, right beside the lines you replace, and would stand there twice. Leave it out of "replacement", or take it into "find" too. Lists are numbered anew by themselves. If it is to stand there twice, call this again with "twice": true.');
  }
}

/// Fails when [text] has the mark of a picture that is not in [note]: a model that has none writes one that shows nothing, and says it is there.
void _noPicture(String text, String note) {
  for (final m in RegExp(r'!\[[^\]\n]*\]\(([^)\n]*)\)|\[[^\]\n]*\]\(((?:file:|(?!https?:)[^)\n]*\.(?:jpe?g|png|gif|webp|heic|svg)\b)[^)\n]*)\)', caseSensitive: false).allMatches(text)) {
    if (note.contains(m[0]!) || RegExp(r'^\s*https?://').hasMatch(m[1] ?? m[2]!)) continue;
    throw ToldError(tr('A picture cannot be added like this'), 'Nothing was changed: "${m[0]}" shows no picture. You cannot add a picture that you were not given: tell the user so, and that they can put it into the note themselves.');
  }
}

/// Fails when the whole line [find] of [note] would become a line that stands somewhere else in it already: who swaps two lines like that
/// has one of them twice and has lost the other.
void _notInPlaceOf(String note, String find, String to) {
  final from = find.trim(), line = to.trim(), words = _wordsOf(line);
  if (line.length < 5 || words.length < 3 || from.contains('\n') || line.contains('\n') || line.startsWith('|') || _wordsOf(from) == words) return;
  final lines = [for (final l in note.split('\n')) l.trim()];
  if (!lines.any((l) => _wordsOf(l) == _wordsOf(from)) || !lines.any((l) => _wordsOf(l) == words)) return;
  throw ToldError(tr('This line is in the note already: "{text}"', {'text': _shortened(line)}), 'Nothing was changed: "${_shortened(line)}" is in the note already. It would stand there twice, and "${_shortened(from)}" would be lost. '
      'To swap or move lines, call note.arrange with all the lines in the new order. If the other place is a change of yours that was not meant, call note.undo first. If the line is to stand there twice, call this again with "twice": true.');
}

/// What to say when a table that has a line of [put] has rows of different lengths now: the head was given a column, the rows were not.
String _unevenRows(String note, String put) {
  final mine = {for (final l in put.split('\n')) if (l.trim().startsWith('|')) l.trim()};
  if (mine.isEmpty) return '';
  int cells(String row) => row.replaceAll(r'\|', '').split('|').length;
  var table = <String>[];
  for (final l in [...note.split('\n'), '']) {
    if (l.trim().startsWith('|')) {
      table.add(l.trim());
      continue;
    }
    if (table.any(mine.contains) && table.map(cells).toSet().length > 1) {
      return '\nThe rows of this table do not have the same number of cells now. It is:\n${table.join('\n')}\nPut the others right too before you answer: replace all these lines in one call, copied from here.';
    }
    table = [];
  }
  return '';
}

/// What to say when a number of a list or table was changed to [to] (from [from]; null: it was added) in a [note] that has a line with a total.
String _totalStays(String note, String? from, String to) {
  List<String> numbers(String s) => [for (final m in RegExp(r'\d+(?:[.,]\d+)?').allMatches(s)) m[0]!];
  final short = to.trim().split('\n').length <= 3 && to.length < 120 && numbers(to).isNotEmpty && !RegExp(r'^\s*#').hasMatch(to);
  if (from == null ? !short : numbers(from).join(' ') == numbers(to).join(' ')) return '';
  final total = RegExp(r'^\W*(?:(?:the |das |la |il )?(?:sub)?total\w*|sum|summe|gesamt\w*|somme|suma)\b[^\n]*\d', caseSensitive: false);
  final line = [for (final l in note.split('\n')) if (total.hasMatch(l)) l.trim()].lastOrNull;
  if (line == null || to.contains(line) || total.hasMatch(to.trim())) return '';
  final lines = [for (final l in note.split('\n')) if (l.trim().isNotEmpty) l.trim()], at = lines.lastIndexOf(line);
  if (from == null && at + 1 < lines.length && lines[at + 1] == to.trim().split('\n').first.trim()) {
    return '\nIt stands below the total "$line" now. If it is one more item: take it out, add it to the table or list that is added up, above the total, in the form of its other lines, and correct the total.';
  }
  return '\nThe note has a line with a total: "$line". Does it add up what you changed? Then work it out again from the numbers in the note now, and correct that line too before you answer.';
}

/// What to say when the line [text], which begins with a time of day, stands among lines of [note] that were in the order of their times
/// and are not with it.
String _outOfTime(String note, String text) {
  final time = RegExp(r'^\W*(?:\[[ xX]\] )?(\d{1,2})(?:[:.h](\d{2}))?\s*(?:uhr|h\b|[ap]m\b|:|\u2013|-)', caseSensitive: false);
  int? at(String l) {
    final m = time.firstMatch(l);
    if (m == null || m[2] == null && !RegExp(r'uhr|h\b|[ap]m\b', caseSensitive: false).hasMatch(m[0]!)) return null;
    final pm = m[0]!.toLowerCase().contains('pm') && m[1] != '12';
    return (int.parse(m[1]!) + (pm ? 12 : 0)) * 60 + int.parse(m[2] ?? '0');
  }

  final own = text.trim();
  if (own.contains('\n') || at(own) == null) return '';
  final lines = note.split('\n').map((l) => l.trim()).toList(), here = lines.lastIndexOf(own);
  if (here < 0) return '';
  var from = here, to = here;
  while (from > 0 && at(lines[from - 1]) != null) {
    from--;
  }
  while (to + 1 < lines.length && at(lines[to + 1]) != null) {
    to++;
  }
  bool sorted(List<String> l) => [for (var i = 1; i < l.length; i++) at(l[i - 1])! <= at(l[i])!].every((x) => x);
  final all = lines.sublist(from, to + 1), others = [...all]..removeAt(here - from);
  if (others.isEmpty || sorted(all) || !sorted(others)) return '';
  final before = others.where((l) => at(l)! <= at(own)!).lastOrNull;
  return '\nThe lines there are in the order of their times, and this one is not at its place. Move it there now with note.moveText, ${before == null ? '"before": "${others.first}"' : '"after": "$before"'}, unless the user wanted it where it is.';
}

/// What to say when a line "name: value" was changed from [from] to [to], and [note] has the new value at another name too and the old one
/// nowhere any more: two values were to be swapped, and one of them would be lost.
String _valueTwice(String note, String from, String to) {
  final pair = RegExp(r'^\W*(.+?)\s*(?::|=|\u2192)\s+(\S.*)$');
  final old = pair.firstMatch(from.trim()), now = pair.firstMatch(to.trim());
  if (old == null || now == null || from.trim().contains('\n') || to.trim().contains('\n') || old[1] != now[1] || old[2] == now[2]) return '';
  final others = [for (final l in note.split('\n')) if (pair.firstMatch(l.trim()) case final m? when m[1] != now[1]) (line: l.trim(), name: m[1]!, value: m[2]!)];
  if (others.any((o) => o.value == old[2])) return '';
  final twice = others.where((o) => o.value == now[2]).toList();
  if (twice.length != 1) return '';
  return '\n"${now[2]}" is in the note twice now ("${twice.single.line}"), and "${old[2]}" is not there any more. If the two are to be swapped, "${twice.single.name}" gets "${old[2]}": change that line now, before you answer.';
}

/// What to say when a line that was taken out ("- Dune (Herbert)") is put in again elsewhere with less in it ("- Dune, 5 stars").
String _lostOnTheWay(List<String> gone, String text) {
  final word = RegExp(r'[\p{L}\d][\p{L}\d-]*', unicode: true);
  List<String> of(String s) => [for (final m in word.allMatches(s)) m[0]!];
  if (text.trim().contains('\n') || text.contains('|')) return '';
  final now = of(text);
  if (now.isEmpty || now.first.length < 3) return '';
  final there = {for (final w in now) w.toLowerCase()};
  for (final line in gone) {
    final old = of(line);
    if (line.trim().contains('\n') || old.length > 12 || old.isEmpty || old.first.toLowerCase() != now.first.toLowerCase()) continue;
    final lost = [for (final w in old) if (w.length > 2 && !there.contains(w.toLowerCase())) w];
    if (lost.isNotEmpty) return '\nThe line you took out was "${line.trim()}": what it said besides (${lost.join(', ')}) is not in the note any more. Unless the user wanted that gone, put it into the new line now with note.replaceText.';
  }
  return '';
}

/// Words that say nothing by themselves, which a table made of sentences leaves out.
const _smallWords = {'sind', 'ihre', 'ihr', 'sein', 'seine', 'eine', 'einen', 'einer', 'haben', 'wird', 'werden', 'auch', 'aber', 'oder', 'they', 'their', 'have', 'with', 'that', 'this', 'which', 'from', 'were', 'does', 'also', 'sont', 'leur', 'leurs', 'avec', 'dans', 'elle', 'elles', 'tienen', 'para', 'sono', 'hanno', 'della', 'loro', 'are', 'nicht', 'noch', 'dann', 'when', 'than', 'then', 'dieser', 'diese', 'dieses', 'jeder', 'jede', 'gibt', 'hatte', 'cette', 'esta', 'este', 'estan', 'questo', 'questa'};

/// What to say when lines [from] were made into a table [to] and words of them are not in it: a column may be missing.
String _lostInTable(String from, String to) {
  if (from.contains('|') || !RegExp(r'^\s*\|', multiLine: true).hasMatch(to)) return '';
  final there = to.toLowerCase();
  final lost = <String>{
    for (final m in RegExp(r'[\p{L}\d][\p{L}\d-]{3,}', unicode: true).allMatches(from))
      if (!_smallWords.contains(m[0]!.toLowerCase()) && !there.contains(m[0]!.toLowerCase().substring(0, m[0]!.length > 6 ? m[0]!.length - 2 : m[0]!.length))) m[0]!,
  };
  if (lost.isEmpty || lost.length > 12) return '';
  return '\nWords of the lines you replaced that are not in the table: ${lost.join(', ')}. If one of them says something the lines were about, it is lost now: put it into the table (a column more, if it needs one) before you answer. The lines are gone, so "find" is the table now, all its rows as they are in the note.';
}

/// The headings of [note] under which the line [text] stands ('' above the first heading), when that is more than one.
List<String> headingsOver(String note, String text) {
  final words = _wordsOf(text), found = <String>{};
  if (text.trim().contains('\n') || words.length < 3) return const [];
  var under = '';
  for (final l in note.split('\n')) {
    if (RegExp(r'^#{1,6} ').hasMatch(l)) under = l.trim();
    if (_wordsOf(l) == words) found.add(under);
  }
  return found.length > 1 ? found.toList() : const [];
}

/// The line [text] under the heading [under] of [note], with as many lines before it as make it the only place, and those lines alone.
/// Null when it is not there.
({String find, String keep})? lineUnder(String note, String text, String under) {
  final lines = note.split('\n'), words = _wordsOf(text), title = _wordsOf(under);
  var here = false;
  for (final (i, l) in lines.indexed) {
    if (RegExp(r'^#{1,6} ').hasMatch(l)) here = _wordsOf(l) == title;
    if (!here || _wordsOf(l) != words) continue;
    for (var from = i - 1; from >= 0; from--) {
      final find = lines.sublist(from, i + 1).join('\n');
      if (lines[from].trim().isNotEmpty && note.indexOf(find) == note.lastIndexOf(find)) return (find: find, keep: lines.sublist(from, i).join('\n'));
    }
  }
  return null;
}

/// What to say when [text] was added to [note] and only says that something is on another day now ("The exam was moved by a week"), and
/// the line above it has the day it was on.
String oldDateStays(String note, String text) {
  final own = text.trim();
  if (own.contains('\n') || !_shifted.hasMatch(own)) return '';
  final lines = [for (final l in note.split('\n')) if (l.trim().isNotEmpty) l.trim()], at = lines.lastIndexOf(own);
  if (at < 1) return '';
  if (!_day.hasMatch(lines[at - 1])) return '';
  return '\nThe line above it, "${lines[at - 1]}", still has the old day. If that is what was moved: work out the new day, write it into that line with note.replaceText, and delete the line you added, before you answer.';
}

/// What to say when the day in [from] was not changed but dropped in [to] ("The exam was moved by a week").
String dayDropped(String from, String to) {
  if (from.trim().contains('\n') || !_shifted.hasMatch(to) || !_day.hasMatch(from) || _day.hasMatch(to)) return '';
  return '\nThe day is gone from this line now: it was "${from.trim()}". Work out the new day from it and write the line again with that day in place of the old one, before you answer.';
}

/// The day in the line [from] when that line goes and [written], which says the same as a task to tick off, does not have it
/// ("Chapter 3 until Monday" that became "- [ ] read chapter 3"). Null when nothing is lost, or when [request] speaks of the day itself.
String? dayOfTaskLost(String request, String from, List<String> written) {
  if (from.trim().contains('\n') || RegExp(r'\b(?:dates?|days?|deadlines?|datum|tag|termin|frist|dates? limites?|jour|fecha|d[i\u00ed]a|plazo|data|giorno|scadenza)\b', caseSensitive: false).hasMatch(request)) return null;
  final day = _weekday.firstMatch(from)?[0] ?? _day.firstMatch(from)?[0];
  if (day == null) return null;
  Set<String> words(String t) => {for (final m in RegExp(r'[\p{L}\d]+', unicode: true).allMatches(t.toLowerCase())) if (m[0]!.length > 3 || RegExp(r'\d').hasMatch(m[0]!)) m[0]!};
  final had = words(from.replaceFirst(day, ''));
  final tasks = [for (final w in written) for (final l in w.split('\n')) if (RegExp(r'^\s*[-*+] \[ \] ').hasMatch(l)) l].where((l) => had.isNotEmpty && had.intersection(words(l)).length * 2 >= had.length).toList();
  return tasks.isEmpty || tasks.any((l) => l.toLowerCase().contains(day.toLowerCase())) || written.any((w) => w.toLowerCase().contains(day.toLowerCase())) ? null : day;
}

final _weekday = RegExp(r'\b(?:(?:mon|tues|wednes|thurs|fri|satur|sun)day|montag|dienstag|mittwoch|donnerstag|freitag|samstag|sonntag|lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche|lunes|martes|mi[e\u00e9]rcoles|jueves|viernes|s[a\u00e1]bado|domingo|luned[i\u00ec]|marted[i\u00ec]|mercoled[i\u00ec]|gioved[i\u00ec]|venerd[i\u00ec]|sabato|domenica|tomorrow|morgen|demain|ma\u00f1ana|domani)(?![\p{L}])', caseSensitive: false, unicode: true);

final _day = RegExp(r'\b\d{1,2}[.:/]\s?(?:\d{1,2}|\p{L}{3,})|\b\d{1,2}(?:st|nd|rd|th)?\s(?:de\s)?\p{L}{3,}|\b\p{L}{3,}\s\d{1,2}\b', unicode: true);
final _shifted = RegExp(r'\b(?:verschoben|verlegt|vorverlegt|postponed|rescheduled|(?:moved|pushed|put) (?:back|forward|by|to)|delayed|brought forward|report[ée]e?s?|repouss[ée]e?s?|avanc[ée]e?s?|aplazad[oa]s?|pospuest[oa]s?|adelantad[oa]s?|rinviat[oa]|spostat[oa]|posticipat[oa]|anticipat[oa])\b', caseSensitive: false);

/// What to say when the table [put] has a row for the line of [note] right below it too: only the line above was replaced by it.
String leftBesideTable(String note, String put) {
  final rows = [for (final l in put.split('\n')) if (l.trim().startsWith('|')) l.trim()];
  if (rows.length < 3) return '';
  final lines = [for (final l in note.split('\n')) if (l.trim().isNotEmpty) l.trim()], at = lines.lastIndexOf(rows.last);
  if (at < 0) return '';
  String bare(String t) => t.toLowerCase().split(RegExp(r'[^\p{L}\d]+', unicode: true)).where((w) => w.isNotEmpty).join(' ');
  final left = <String>[];
  for (final line in lines.skip(at + 1)) {
    if (line.startsWith('|') || line.startsWith('#')) break;
    final said = ' ${bare(line)} ';
    final there = rows.skip(2).any((row) {
      final cells = [for (final c in row.split('|')) if (bare(c).isNotEmpty) bare(c)];
      // (a word may have an ending in the line that it does not have in the table; a number is the same or another one)
      return cells.length > 1 && cells.every((c) => said.contains(RegExp(r'\d$').hasMatch(c) || c.length < 4 ? ' $c ' : ' $c'));
    });
    if (!there) break;
    left.add(line);
  }
  if (left.isEmpty) return '';
  return '\nThe table has a row for what stands right below it too, which is in the note twice like that: "${left.join('" and "')}". If the table takes its place, delete ${left.length == 1 ? 'that line' : 'those lines'} now with note.deleteText, before you answer.';
}

/// What to say when a column of numbers in the table [to] is a copy of another one, and was not in [from]: the values were to be worked out.
String sameColumns(String from, String to) {
  List<List<String>> table(String s) => [for (final l in s.split('\n')) if (l.trim().startsWith('|') && !RegExp(r'^[\s|:-]+$').hasMatch(l)) [for (final c in l.trim().replaceAll(RegExp(r'^\||\|$'), '').split('|')) c.trim()]];
  final rows = table(to), old = table(from);
  if (rows.length < 3 || rows.any((r) => r.length != rows.first.length)) return '';
  String column(int i) => [for (final r in rows.skip(1)) r[i]].join('\n');
  for (var b = 1; b < rows.first.length; b++) {
    if (old.isNotEmpty && old.first.contains(rows.first[b]) || !rows.skip(1).every((r) => RegExp(r'\d').hasMatch(r[b]))) continue;
    for (var a = 0; a < rows.first.length; a++) {
      if (a == b || rows.first[a] == rows.first[b] || column(a) != column(b)) continue;
      return '\nThe column "${rows.first[b]}" has the very same numbers as "${rows.first[a]}". If they are to be worked out from them (another unit, a sum), do that now and correct the column before you answer.';
    }
  }
  return '';
}

/// How the table [to] reads in the note, when the app wrote it a little otherwise (the line under its head was missing).
Future<String> _tableNow(ExtensionApi api, String to) async {
  if (!RegExp(r'^\s*\|.*\n\s*\|', multiLine: true).hasMatch(to)) return '';
  final note = await _noteText(api);
  if (note.contains(to.trim())) return '';
  final head = to.split('\n').firstWhere((l) => l.trim().startsWith('|')).trim(), lines = note.split('\n'), at = lines.lastIndexWhere((l) => l.trim() == head);
  return at < 0 ? '' : '\nThe table reads there now:\n${lines.skip(at).takeWhile((l) => l.trim().startsWith('|')).take(30).join('\n')}';
}

/// What to say when the item [text] that was added begins like another line of [note]: it may have been moved from there.
String _alsoThere(String note, String text) {
  final item = RegExp(r'^\s*(?:[-*+] (?:\[[ xX]\] )?|\d+[.)] )'), own = text.trim();
  if (own.contains('\n') || !item.hasMatch(own)) return '';
  final words = _wordsOf(own.replaceFirst(item, ''));
  for (final l in note.split('\n')) {
    if (!item.hasMatch(l) || l.trim() == own) continue;
    final other = _wordsOf(l.replaceFirst(item, ''));
    if (other.length >= 6 && words.startsWith(other) && words != other) return '\nThe note has the line "${l.trim()}" too. Did it move from there (from what is open to what is done)? Then delete that line now with note.deleteText, before you answer.';
  }
  return '';
}

const _rows = [
  ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'],
  ['montag', 'dienstag', 'mittwoch', 'donnerstag', 'freitag', 'samstag', 'sonntag'],
  ['lundi', 'mardi', 'mercredi', 'jeudi', 'vendredi', 'samedi', 'dimanche'],
  ['lunes', 'martes', 'miércoles', 'jueves', 'viernes', 'sábado', 'domingo'],
  ['lunedì', 'martedì', 'mercoledì', 'giovedì', 'venerdì', 'sabato', 'domenica'],
];

/// What to say when the section [text] is a day (or has a number: "Week 3") that follows another section of [note], and stands elsewhere.
String _outOfRow(String note, String text) {
  final heading = RegExp(r'^(#{1,6}) +(.+?)\s*$'), own = heading.firstMatch(text.trim().split('\n').first);
  if (own == null) return '';
  (String, int)? placeOf(String title) {
    final words = title.toLowerCase().split(RegExp(r'[^\p{L}\d]+', unicode: true)).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return null;
    for (final (i, row) in _rows.indexed) {
      if (row.contains(words.first)) return ('day $i', row.indexOf(words.first));
    }
    final n = words.length > 1 ? int.tryParse(words[1]) : null;
    return n == null ? null : (words.first, n);
  }

  final mine = placeOf(own[2]!);
  if (mine == null) return '';
  final all = [for (final l in note.split('\n')) if (heading.firstMatch(l.trim()) case final m? when m[1]!.length <= own[1]!.length) (line: l.trim(), level: m[1]!.length, at: placeOf(m[2]!))];
  final at = all.lastIndexWhere((h) => h.line == text.trim().split('\n').first.trim());
  final row = [for (final (i, h) in all.indexed) if (i != at && h.level == own[1]!.length && h.at?.$1 == mine.$1) (i: i, line: h.line, n: h.at!.$2)];
  if (at < 0 || row.isEmpty || [for (var i = 1; i < row.length; i++) row[i - 1].n < row[i].n].contains(false)) return '';
  final before = row.where((r) => r.n < mine.$2).lastOrNull, next = row.where((r) => r.n > mine.$2).firstOrNull;
  if (before != null ? before.i == at - 1 : next!.i == at + 1) return '';
  return '\nThis section goes on with ${before != null ? '"${before.line}"' : 'the ones before "${next!.line}"'}, and stands apart from it now. Unless the user wanted it here, move it now, before you answer: note.moveText with "text": "${all[at].line}", ${before != null ? '"after": "${before.line}"' : '"before": "${next!.line}"'}.';
}

/// Fails when only the number of an item of a list is to be another: the lines are to change places, and the numbers follow by themselves.
void _notItsNumber(String note, String find, String to) {
  final item = RegExp(r'^(\d{1,3})[.)] +(\S.*)$'), a = item.firstMatch(find.trim()), b = item.firstMatch(to.trim());
  if (a == null || b == null || a[1] == b[1] || a[2] != b[2]) return;
  if (note.split('\n').any((l) => l.trim() == to.trim())) {
    throw ToldError(tr('This line is in the note already: "{text}"', {'text': _shortened(to.trim())}), 'Nothing was changed, and nothing has to be: the line reads "${to.trim()}" in the note now, since the numbers of a list follow by themselves. You are done with it.');
  }
  throw ToldError(tr('This line is in the note already: "{text}"', {'text': _shortened(find.trim())}),
      'Nothing was changed: only the number would be another, and the line would stay where it is. The numbers of a list follow by themselves. To put the line at another place, call note.moveText with it, or note.arrange with all the lines in their new order.');
}

/// Fails when a sentence is to go after the regards of a letter ([after]), where the name stands: it belongs into the letter.
void _notAfterRegards(String note, String after, String text) {
  final regards = RegExp(r'^\W*(?:(?:mit )?(?:freundliche[nr]?|beste[nr]?|liebe[nr]?|viele[nr]?|herzliche[nr]?) gr(?:\u00fc|ue)(?:\u00df|ss)en?|hochachtungsvoll|(?:kind|best|warm) (?:regards|wishes)|regards|(?:yours )?sincerely|yours (?:truly|faithfully)|cordialement|bien \u00e0 vous|sinc\u00e8res salutations|atentamente|un cordial saludo|saludos(?: cordiales)?|cordiali saluti|distinti saluti)\W*$', caseSensitive: false);
  final lines = [for (final l in note.split('\n')) if (l.trim().isNotEmpty) l.trim()];
  var line = after;
  if (after.trim().isEmpty) {
    // (what the writer says of themselves, below everything: it belongs into the letter too)
    if (!lines.any((l) => RegExp(r'^(?:sehr geehrte|liebe[rs]?\b|guten tag|hallo\b|dear\b|cher\b|ch\u00e8re\b|madame|monsieur|estimad[oa]|querid[oa]|gentile|egregio|car[oa]\b)', caseSensitive: false).hasMatch(l)) || !RegExp(r'\b(?:I|ich|je|mein|meine|my|mon|ma|mi|mis|tengo|puedo|ho|posso|sono)\b', caseSensitive: false).hasMatch(text)) return;
    line = lines.where(regards.hasMatch).firstOrNull ?? '';
  }
  if (!regards.hasMatch(line.trim())) return;
  if (text.trim().contains('\n') || !RegExp(r'[.!?]\W*$').hasMatch(text.trim()) || RegExp(r'^\W*p\.?\s?s\b', caseSensitive: false).hasMatch(text)) return;
  final at = lines.indexWhere((l) => _wordsOf(l) == _wordsOf(line));
  if (at < 1) return;
  throw ToldError(tr('This text does not go there: "{text}"', {'text': _shortened(line)}), 'Nothing was added: "${line.trim()}" are the regards at the end of a letter, and the name stands below them. A sentence of the letter goes above: call note.insertText with "after": "${_shortened(lines[at - 1].split(RegExp(r'(?<=[.!?]) ')).last)}". If it is not for the letter, call this again with "twice": true.');
}

/// A line of [note] that was left open ("la cuisine = ?") and that a line of [text] fills in, with that line: it is to take its place.
({String open, String filled})? _fillsIn(String note, String text) {
  for (final l in note.split('\n')) {
    final m = RegExp(r'^(.*\S)\s*(?:\?|\.\.\.|\u2026|_{2,})$').firstMatch(_wordsOf(l));
    // (what is left open stands after a sign: a question that is answered is no such line)
    if (m == null || !RegExp(r'[=:\u2192\u2013-]$').hasMatch(m[1]!)) continue;
    final filled = text.split('\n').where((t) => _wordsOf(t).startsWith(m[1]!) && _wordsOf(t) != _wordsOf(l) && _wordsOf(t).length > m[1]!.length).firstOrNull;
    if (filled != null) return (open: l.trim(), filled: filled.trim());
  }
  return null;
}

/// The headings of [note] that have nothing under them.
Set<String> _emptyHeadings(String note) {
  final lines = [for (final l in note.split('\n')) if (l.trim().isNotEmpty) l.trim()];
  final heading = RegExp(r'^(#{1,6}) ');
  return {
    for (final (i, l) in lines.indexed)
      if (heading.firstMatch(l) case final m? when i + 1 >= lines.length || (heading.firstMatch(lines[i + 1])?[1]!.length ?? 9) <= m[1]!.length) l,
  };
}

/// Fails when lines of [to] stand in [note] outside of [find] already, while [to] is several lines: more was written anew than is
/// replaced (the whole table for its first row), and the rest would be there twice.
void _notBeside(String note, String find, String to) {
  final lines = [for (final l in to.split('\n')) if (l.trim().length >= 12 && !RegExp(r'^[\s|:\-]+$').hasMatch(l)) l.trim()], from = note.indexOf(find.trim());
  if (from < 0 || lines.length < 2) return;
  final rest = [for (final l in '${note.substring(0, from)}\n${note.substring(from + find.trim().length)}'.split('\n')) l.trim()];
  String cell(String l) => l.split('|')[1].trim().toLowerCase();
  bool row(String l) => l.startsWith('|') && l.endsWith('|') && l.length > 2 && cell(l).length > 1;
  final again = [for (final l in lines) if (rest.contains(l) || row(l) && !find.contains(l) && row(find.trim().split('\n').first) && rest.any((r) => row(r) && cell(r) == cell(l))) l];
  if (again.isEmpty) return;
  throw ToldError(
    tr('This line is in the note already: "{text}"', {'text': _shortened(again.first)}),
    'Nothing was replaced: "${_shortened(again.first)}" is in the note below or above the text you named, and would be there twice. "find" has to be all the lines that the new text takes the place of (for a table: all of its rows), or "replacement" only what takes the place of "find".',
  );
}

/// How many lines of [note] say in plain text what a row of the table [text] says.
int _linesAsRows(String note, String text) {
  String plain(String l) => RegExp(r'[\p{L}\p{N}?]+', unicode: true).allMatches(l.toLowerCase()).map((m) => m[0]).join(' ');
  final rows = {for (final l in text.split('\n')) if (l.trim().startsWith('|') && plain(l).contains(' ')) plain(l)};
  return rows.isEmpty ? 0 : note.split('\n').where((l) => !l.trim().startsWith('|') && rows.contains(plain(l))).length;
}

/// The line of [note] that the numbered lines of [text] go on from ("5. Dracula" from "4. Emma"), when that is not where the note ends.
String? _numberBefore(String note, String text) {
  final number = RegExp(r'^(\d{1,3})[.)] ');
  final to = number.firstMatch(text), n = to == null ? 0 : int.parse(to[1]!);
  if (n < 2 || text.split('\n').any((l) => !number.hasMatch(l))) return null;
  final lines = [for (final l in note.split('\n')) if (l.trim().isNotEmpty) l];
  final ends = [
    for (final (i, l) in lines.indexed)
      if (number.firstMatch(l)?[1] == '${n - 1}' && i + 1 < lines.length && !number.hasMatch(lines[i + 1].trimLeft()) && lines[i + 1] == lines[i + 1].trimLeft()) l,
  ];
  return ends.length == 1 ? ends.single : null;
}

/// Whether [text] is one line with a total ("Total: 48 CHF").
bool isTotal(String text) => !text.trim().contains('\n') && RegExp(r'^\W*(?:(?:the |das |la |il |le |el )?(?:grand |sub)?(?:total\w*|totale)|sum|summe|gesamt\w*|insgesamt|somme|suma|somma)\b[^\n]*\d', caseSensitive: false).hasMatch(text.trim());

/// The heading [after] with the list that stands right under it, when [text] is a point for that list: what comes after it is the end of
/// the list. Null when it is no such point, or no list is there.
String? _endOfList(String note, String after, String text) {
  // (a total goes below all the lines it adds up)
  final point = isTotal(text) ? RegExp(r'^(?!\s*#)\s*\S') : RegExp(r'^\s*[-*+] '), lines = note.split('\n');
  if (text.split('\n').any((l) => l.trim().isNotEmpty && !point.hasMatch(l))) return null;
  // (the heading may be named without its mark, when no other line says just that)
  final at = [for (final (i, l) in lines.indexed) if (after.trim().startsWith('#') ? l.trim() == after.trim() : _wordsOf(l) == _wordsOf(after)) i];
  if (at.length != 1 || !RegExp(r'^#{1,6} ').hasMatch(lines[at.single])) return null;
  var first = at.single + 1;
  while (first < lines.length && lines[first].trim().isEmpty) {
    first++;
  }
  var end = first;
  // (a sentence stands there and no list: the points go below it, not between the heading and what it says)
  final goes = first < lines.length && point.hasMatch(lines[first]) ? point : RegExp(r'^(?!\s*(?:#|\||```))\s*\S');
  while (end < lines.length && goes.hasMatch(lines[end])) {
    end++;
  }
  return end == first ? null : lines.sublist(at.single, end).join('\n');
}

/// The first line of the only numbered list of [note], when [text] is one line that is to be the first of it ("1. Dracula", at the start)
/// and other lines stand above that list.
String? _headOfList(String note, String text) {
  final number = RegExp(r'^(\d{1,3})[.)] ');
  if (text.contains('\n') || !const {'0', '1'}.contains(number.firstMatch(text)?[1])) return null;
  final lines = [for (final l in note.split('\n')) if (l.trim().isNotEmpty) l];
  final heads = [for (final l in lines) if (number.firstMatch(l)?[1] == '1') l];
  return heads.length == 1 && heads.single != lines.first ? heads.single : null;
}

/// Whether all that the calls [done] changed in the note was taken out again by them: text that they added and deleted, or all of it by a
/// note.undo at the end.
bool onlyAddedAndDeleted(Iterable<(String, Map<String, Object?>)> done) {
  if (done.length > 1 && done.last.$1 == 'note.undo' && done.first.$1 != 'note.undo') return true;
  final own = <String>[];
  var took = false;
  for (final (tool, sent) in done) {
    final text = '${sent['text'] ?? ''}'.trim();
    if (tool == 'note.insertText') {
      own.add(text);
    } else if (tool == 'note.deleteText' && own.remove(text)) {
      took = true;
    } else {
      return false;
    }
  }
  return took && own.isEmpty;
}

/// Whether the place [quote] is the name over the written text as the model reads it ("[Document]"), which is no line of the note: its top is meant.
bool _isTop(String? quote) => quote != null && RegExp(r'^\[document\]$', caseSensitive: false).hasMatch(quote.trim());

/// Whether handwriting stands in the section of the line [heading] in [note], as the model reads it.
bool _hasInk(String note, String heading) {
  final lines = note.split('\n'), at = lines.indexWhere((l) => l.trim() == heading.trim()), level = heading.trim().indexOf(' ');
  return at >= 0 && lines.skip(at + 1).takeWhile((l) => !(RegExp(r'^#{1,6} ').hasMatch(l) && l.indexOf(' ') <= level)).any(_isInk);
}

/// The typed text note.deleteText is to delete.
({String text, bool ink}) _toDelete(Map<String, Object?> args) => _typedOf(_text(args, 'text', lone: args.keys.every((k) => k != 'section' && k != 'all' && k != 'under')));

/// Where note.moveText is to put the text: exactly one place.
({String? after, String? before, bool start, bool end}) _moveTo(Map<String, Object?> args) {
  String? named(String key) => args[key] is String && (args[key] as String).trim().isNotEmpty ? args[key] as String : null;
  final after = named('after'), before = after == null ? named('before') : null;
  if (_isTop(after ?? before)) return (after: null, before: null, start: true, end: false);
  final at = after == null && before == null ? args['at'] : null;
  if (after == null && before == null && at != 'start' && at != 'end') throw ExtensionError('Say where the text goes: "after", "before", or "at": "start" or "end".');
  return (after: after, before: before, start: at == 'start', end: at == 'end');
}

/// Does the work of [tool], one for the open note, in the note of the "id" of [args]. What it says of other tools for the open note is
/// left out or said with those for other notes.
Future<String> _inOtherNote(ExtensionApi api, Map<String, Object?> args, String tool) async {
  final id = _text(args, 'id', max: 200, lone: true);
  String said(String s) => s
      .split('\n')
      .where((l) => !RegExp(r'note\.(?:moveText|arrange|deleteText|format|undo|get)\b').hasMatch(l))
      .join('\n')
      .replaceAll('note.insertText', 'notes.addText')
      .replaceAll('note.replaceText', 'notes.replaceText');
  Object? open;
  try {
    open = (await api.note())['id'];
  } on ExtensionError {
    // (none is open)
  }
  if (open == id) throw ToldError(tr('That is the open note'), 'Nothing was changed: that is the OPEN note. Call $tool for it, without an id.');
  try {
    final title = await api.noteName(id);
    final out = await api.changeOtherNote(id, tool == 'note.insertText' ? tr('Add text to the note') : tr('Change text'), (note) => agentTools.firstWhere((t) => t.name == tool).run(note, {...args}..remove('id')));
    return 'In the note "${title ?? id}". ${said(out)}';
  } on ToldError catch (e) {
    throw ToldError(e.message, said(e.forModel));
  }
}

/// What the assistant can do with a note. Writing to the network, keeping data and drawing are left out on purpose: the text of a note
/// is what the model reads, and text that was put in a note (a PDF, a page copied from somewhere) must not be able to send it elsewhere.
final agentTools = <AgentTool>[
  AgentTool(
    name: 'work.check',
    usage: 'work.check {"page"?} : checks the handwritten work on a page of the open note (the one in view by default), line by line, and marks the lines beside the page. '
        'Use it when the user asks to check their work. A verdict "checked by the app" is certain: never contradict it.',
    parameters: _schema({'page': {'type': 'integer', 'description': 'The page, from 1.'}}),
    describe: (args) => AgentAction(tr('Check the work on the page')),
    run: (api, args) async {
      final page = _int(args, 'page');
      if (api is! WorkCheckApi) throw ExtensionError('No note is open whose work could be checked.');
      return (api as WorkCheckApi).checkWork(page);
    },
  ),
  AgentTool(
    name: 'note.get',
    usage: 'note.get {} : the title and the text of the note (the start of it, for a long one: for the pages of a PDF use pdf.read). Use it when the passages are not enough.',
    describe: (args) => AgentAction(tr('Read the note')),
    run: (api, args) async {
      final note = await api.note();
      return 'Title: ${note['title']}\n\n${note['text']}';
    },
  ),
  AgentTool(
    name: 'note.insertText',
    usage: 'note.insertText {"text", "after"?, "before"?, "at"?} : adds text to the note, by default at the end: leave "after" and "before" out unless a certain place is asked for or clearly fits better. '
        'They are a few words copied from one line of the typed text of the note (a heading is best), never from handwriting, a PDF, another note or the conversation: '
        'the new text goes on a line of its own after / before that line; a new section goes after the whole section of a heading. To put headings over lines that are in the note already, use note.arrange, not this. "at": "start" puts it at the start. Markdown works (see the document syntax).',
    parameters: _schema({
      'text': _string('The text to add. Markdown works: # headings, **bold**, - lists. Real line breaks are fine.'),
      'after': _string('A few words copied from one line of the typed text of the note: the new text goes after that line. Leave it out to add at the end.'),
      'before': _string('A few words copied from one line of the typed text of the note: the new text goes before that line. Leave it out to add at the end.'),
      'at': _string('Where else: the start of the note (the end is the default).', values: ['start', 'end']),
      'twice': _flag('Only when a line of the text is in the note already and is to stand there twice.'),
    }, required: ['text']),
    permission: ExtensionPermission.noteWrite,
    describe: (args) {
      final after = args['after'], before = args['before'];
      final where = after is String && after.isNotEmpty
          ? tr('Add text after "{text}"', {'text': _shortened(after)})
          : (before is String && before.isNotEmpty ? tr('Add text before "{text}"', {'text': _shortened(before)}) : (args['at'] == 'start' ? tr('Add text at the start of the note') : tr('Add text to the note')));
      return AgentAction(where, _text(args, 'text', lone: true));
    },
    run: (api, args) async {
      final plain = asPointBefore(await _noteText(api), asNextStep(await _noteText(api), asOwnLines(_plainHeadings(_unmarked(_text(args, 'text', lone: true)))), args['after']), args['before']), text = asRow(await _noteText(api), plain);
      _noPicture(text, await _noteText(api));
      final top = [args['after'], args['before']].any((v) => v is String && _isTop(v));
      final before = top ? null : args['before'], at = top ? 'start' : args['at'];
      // (a point for the list under a heading that was named: at the end of that list, unless it is to be the first)
      final after = top ? null : (args['at'] == 'end' && args['after'] is String ? _endOfList(await _noteText(api), args['after'] as String, text) : null) ?? args['after'];
      if (args['twice'] != true) {
        await _notThere(api, text);
        await _notATitle(api, text, [after, before]);
        if (_completes(await _noteText(api), text, [after, before]) case final line?) {
          throw ToldError(tr('This line is in the note already: "{text}"', {'text': _shortened(line)}), 'Nothing was added: the line "$line" would be there twice, once as it was and once with more to it. To complete it, call note.replaceText with that line as "find" and the whole new line as "replacement". If it is to stand there twice, call this again with "twice": true.');
        }
      }
      if (args['twice'] != true) {
        if (otherValue(await _noteText(api), text, [after, before]) case final line?) {
          throw ToldError(tr('This line is in the note already: "{text}"', {'text': _shortened(line)}), 'Nothing was added: "$line" is in the note already, and "${text.trim()}" would stand beside it with another value. If the value is to be another, call note.replaceText with "$line" as "find". If both are to stand there, call this again with "twice": true.');
        }
        if (_fillsIn(await _noteText(api), text) case final line?) {
          throw ToldError(tr('This line is in the note already: "{text}"', {'text': _shortened(line.open)}), 'Nothing was added: the line "${line.open}" is open in the note, and would stand there beside the one that fills it in. Fill in the open lines where they are: call note.replaceText with "${line.open}" as "find" and "${line.filled}" as "replacement", and the same for each other one. If it is to stand there twice, call this again with "twice": true.');
        }
      }
      final named = after is String && after.isNotEmpty || before is String && before.isNotEmpty;
      if (args['twice'] != true && !named) {
        final beside = listOfItsKind(await _noteText(api), text, top: at == 'start');
        if (beside != null) {
          throw ToldError(tr('This text does not go there: "{text}"', {'text': _shortened(text.trim())}), 'Nothing was added: this looks like a point of the list with "$beside". Call note.insertText again with ${at == 'start' ? '"before"' : '"after"'}: "$beside"${at == 'start' ? ' and the text as "1. ..."; the others are numbered anew by themselves' : ''}. Only if it is not for that list, call it as before with "twice": true.');
        }
      }
      if (args['twice'] != true) {
        if (rowBefore(await _noteText(api), text, after) case final row? when before is! String || before.isEmpty) {
          throw ToldError(tr('This text does not go there: "{text}"', {'text': _shortened(text.trim())}), 'Nothing was added: the rows of this table are in order of their first column, and this one comes right after "$row". Call note.insertText again with "after": "$row". Only if it is to stand elsewhere, call it as before with "twice": true.');
        }
      }
      if (args['twice'] != true) {
        if (listItIsLike(await _noteText(api), text, after) case final like?) {
          throw ToldError(tr('This text does not go there: "{text}"', {'text': _shortened(text.trim())}), 'Nothing was added: this is like the points of another list, the one with "$like". Call note.insertText again with "after": "$like". Only if it is to stand where you said, call it as before with "twice": true.');
        }
      }
      if (args['twice'] != true && betweenSteps(await _noteText(api), text, after)) {
        throw ToldError(tr('This text does not go there: "{text}"', {'text': _shortened(text.trim())}), 'Nothing was added: the lines before and after this place are numbered steps. If it is a step too, write it like them, short and with its number ("2. ..."); the others are numbered anew by themselves. If it only explains the step above, call this again with "twice": true.');
      }
      if (args['twice'] != true && (after is String || !named && at != 'start')) _notAfterRegards(await _noteText(api), after is String ? after : '', text);
      // ("5. Dracula" goes on with the list that ends with 4, whatever stands below that list)
      final head = !named && at == 'start' ? _headOfList(await _noteText(api), text) : null;
      final goesOn = named || at == 'start' ? null : _numberBefore(await _noteText(api), text);
      if (named || at == 'start' || goesOn != null) {
        try {
          // (a line that is named says more than "start")
          await api.insertTextAt(text, after: goesOn ?? (after is String && after.isNotEmpty ? after : null), before: before is String && before.isNotEmpty ? before : head, atStart: !named && head == null && at == 'start');
        } on TextNotFound catch (e) {
          if (e.quote.trimLeft().startsWith(handwritingMark.trim())) {
            await api.insertText(text);
            return 'Done: the text is in the note now, at the end of the typed text (nothing can go next to handwriting). Do not add it again. Tell the user that it was added, and that it is there.';
          }
          if (e.lines.isNotEmpty && goesOn == null) throw _whatIsThere(e, ' Or leave "after" and "before" out: the text then goes at the end.');
          // (handwriting or a PDF only: there is no line to go next to, so the text goes where text goes)
          await api.insertText(text);
          if (goesOn != null) return 'Done: the text was added at the end of the note.';
          return 'Done: the text is in the note now, but not at the place you named: that is not typed text (it is handwriting or a PDF), and nothing can go next to it. Do not add it again. Tell the user that it was added, and that it is not at that place.';
        }
      } else {
        await api.insertText(text);
      }
      final told = '${await _withPlace(api, 'Done: the text was added.', text)}${_totalStays(await _noteText(api), null, text)}${_outOfTime(await _noteText(api), text)}${_alsoThere(await _noteText(api), text)}${oldDateStays(await _noteText(api), text)}';
      if (_outOfRow(await _noteText(api), text) case final row when row.isNotEmpty) return '$told$row';
      // (a few words put under a line of a list, which were to complete it)
      if (after is String && !text.contains('\n') && text.length < 60 && RegExp(r'^\p{Ll}', unicode: true).hasMatch(text) && RegExp(r'^\s*(?:[-*+]|\d+[.)]) ', multiLine: true).hasMatch((await _noteText(api)).split('\n').where((l) => _wordsOf(l) == _wordsOf(after)).firstOrNull ?? '')) {
        return '$told\nIt is a line of its own below "${_shortened(after)}" now, and not in that line. Was it to complete that line? Then call note.undo or delete it, and write the whole line with note.replaceText.';
      }
      // (a sentence right under the last point of a list, without the mark of a point)
      if (after is String && !text.trim().contains('\n') && RegExp(r'^[\p{L}\d"„“]', unicode: true).hasMatch(text.trim()) && !RegExp(r'^\d+[.)] ').hasMatch(text.trim())) {
        final lines = (await _noteText(api)).split('\n'), at = lines.indexWhere((l) => l.trim() == text.trim());
        if (at > 0 && RegExp(r'^\s*[-*+] \S').hasMatch(lines[at - 1])) {
          return '$told\nIt stands right below a list, but not as a point of it. If it is to be one, call note.replaceText now with "${_shortened(text.trim())}" as "find" and the same text with "- " before it as "replacement".';
        }
      }
      if (_linesAsRows(await _noteText(api), text) case final n when n > 1) {
        return '$told\n$n lines of the note say the same as this table, in plain text, and are still there. Is the table to be in their place? Then delete those lines now with note.deleteText.';
      }
      // (a section put at the end for want of a place, in a note that has others like it further up)
      if (!named && at != 'start' && RegExp(r'^#{2,6} [^\n]+\n').hasMatch(text.trim())) {
        final level = RegExp(r'^#+ ').firstMatch(text.trim())![0]!;
        final sections = [for (final l in (await _noteText(api)).split('\n')) if (l.startsWith(level)) _shortened(l.trim())];
        if (sections.length > 3 && sections.length < 30) return '$told\nIt is the last section now. The sections stand in this order: ${sections.join(', ')}. Does it go on with one further up (the next day, the next step)? Then move it there now with note.moveText, unless the user wanted it at the end.';
      }
      if (!RegExp(r'^#{1,6} [^\n]+$').hasMatch(text.trim()) || !told.contains('${text.trim()}\n')) {
        // (put at the end for want of a place: a model that meant one of the sections does not see that by itself)
        final placed = after is String && after.isNotEmpty || before is String && before.isNotEmpty || at == 'start';
        final section = placed || RegExp(r'^#{1,6} ', multiLine: true).hasMatch(text) ? null : _sectionIn(told, text);
        return section == null ? told : '$told\nIt stands at the end of the note, in the section "$section". Was it meant for another section? Then move it there now with note.moveText.';
      }
      final next = told.split('${text.trim()}\n').last.split('\n').first;
      // (a heading put after another one goes below the lines that one has: a model that wanted it over them does not see that by itself)
      if (next == '(end)' || next.startsWith('#')) {
        return after is String && after.isNotEmpty ? '$told\nThis heading has no lines under it: it stands below the lines that were there. Is it meant to be over some of them? Then move it with note.moveText, "before" the first of them. Lines that belong under it and stand elsewhere: move them "after" it.' : told;
      }
      // (a heading put into a note catches all the lines down to the next one)
      return '$told\nAll the lines from this heading to the next are its section now. Is one of them about something else? Then move it to where it belongs with note.moveText, or write the lines in the right order with note.arrange.';
    },
  ),
  AgentTool(
    name: 'note.arrange',
    usage: 'note.arrange {"text"} : puts the note, or a part of it, in order in one step: to sort a list or its tasks, group what belongs together under headings, or give a note a structure. '
        '"text" is all the lines of that part in their new order, each copied as it is, with the headings (## ...) you add between them. '
        'Only headings can be new, and no line may be missing: the app checks that, and keeps the formatting. Use it instead of many calls of note.moveText and note.insertText.',
    parameters: _schema({'text': _string('All the lines in their new order, each copied from the note, with new headings between them.')}, required: ['text']),
    permission: ExtensionPermission.noteWrite,
    preview: (copies, args) => _changed(copies, () {
      final text = _orderOf(args).text;
      try {
        arrangeNoteText(copies, text);
      } on ArrangeError catch (e) {
        if (_headingsLeftOut(copies.map((c) => c.text).join('\n'), e) case final headings?) {
          for (final h in headings) {
            replaceNoteText(copies, h, '');
          }
          arrangeNoteText(copies, text);
          return;
        }
        final split = _newIn(text, e);
        if (split == null) rethrow;
        arrangeNoteText(copies, split.text);
        for (final a in split.added) {
          insertNoteText(copies, a.line, after: a.after, before: a.before);
        }
      }
    }),
    describe: (args) {
      _text(args, 'text', lone: true);
      return AgentAction(tr('Put the lines of the note in a new order'));
    },
    run: (api, args) async {
      if (api is! PlacingApi) throw ExtensionError('No note is open in which text could be moved.');
      final (:text, :ink) = _orderOf(args);
      try {
        final was = await _noteText(api);
        final (:changed, :apart) = await (api as PlacingApi).arrangeText(text);
        final now = await _noteText(api);
        final moved = changed ? _movedLines(was, now) : const <String>[];
        final kept = _keptAsWas(text, now);
        final words = kept.isEmpty ? '' : ' Only the order was changed, not the words: ${kept.take(5).map((l) => '"${_shortened(l)}"').join(', ')} still ${kept.length == 1 ? 'reads' : 'read'} like this. If it is to read as you wrote it, change it with note.replaceText.';
        // (a line that was moved along, which nobody asked for: a model sees it when it is named)
        final along = moved.length == 2 || moved.length == 3 ? ' ${moved.length} lines changed their place: ${moved.map((l) => '"${_shortened(l)}"').join(', ')}. If the user named only one of them, the others were to stay: put them back with note.moveText.' : '';
        final rest = apart.isEmpty ? '' : ' These lines were not in your text and stand where they stood, above or below it:\n${apart.take(15).map((l) => '- ${_shortened(l)}').join('\n')}${apart.length > 15 ? '\n- ...' : ''}\n';
        return '${changed ? 'Done: the lines stand in the new order, none is lost.' : 'Nothing changed: the lines stand in this order already.'}$along$words$rest${ink ? _inkStays : ''}';
      } on ArrangeError catch (e) {
        // (a line or two that are new, and all the others are there: the order is made, and the new ones are put in)
        if (_newIn(text, e) case final split?) {
          await (api as PlacingApi).arrangeText(split.text);
          for (final a in split.added) {
            await _told(() => api.insertTextAt(a.line, after: a.after, before: a.before));
          }
          // (a heading written without its mark is a line like the others)
          final plain = [for (final a in split.added) if (a.line.length < 50 && !RegExp(r'^(?:#{1,6} |[-*+|>] ?|\d+[.)] )|[.!?;,]$').hasMatch(a.line)) a.line];
          final marks = plain.isEmpty ? '' : ' ${plain.map((l) => '"$l"').join(' and ')} ${plain.length == 1 ? 'is a line' : 'are lines'} of plain text now, not ${plain.length == 1 ? 'a heading' : 'headings'}. Meant as ${plain.length == 1 ? 'a heading' : 'headings'}? Then write "## " before ${plain.length == 1 ? 'it' : 'each'} with note.replaceText.';
          return 'Done: the lines stand in the new order, none is lost, and what was not in the note was added: ${split.added.map((a) => '"${_shortened(a.line)}"').join(', ')}. Were the lines only to be put in order? Then delete what was added.$marks${ink ? _inkStays : ''}';
        }
        // (two sections put together: the heading that is not needed any more goes)
        if (_headingsLeftOut(await _noteText(api), e) case final headings?) {
          for (final h in headings) {
            await _told(() => api.replaceText(h, ''));
          }
          await (api as PlacingApi).arrangeText(text);
          return 'Done: the lines stand in the new order. ${headings.map((h) => '"$h"').join(' and ')} was not in your text and was taken out; every other line is there. Was the heading to stay? Then put it back over its lines now.${ink ? _inkStays : ''}';
        }
        String list(List<String> lines) => '${lines.take(20).map((l) => '- $l').join('\n')}${lines.length > 20 ? '\n- ... (${lines.length - 20} more)' : ''}';
        throw ToldError(e.message, [
          'Nothing was changed.',
          if (e.missing.isNotEmpty) 'These lines of the note are missing in your text:\n${list(e.missing)}',
          if (e.added.isNotEmpty) 'These lines are not in the typed text of the note (only headings can be new, and every line is copied as it is):\n${list(e.added)}',
          // (the same call again would fail again: something new is to be written)
          if (e.missing.isEmpty && e.added.isNotEmpty) 'note.arrange cannot add text. New lines are added with note.insertText: do that instead, or first.' else 'Call note.arrange again with all the lines.',
        ].join('\n'));
      }
    },
  ),
  AgentTool(
    name: 'note.moveText',
    usage: 'note.moveText {"text", "after"? or "before"? or "at"?} : moves text of the note to another place, with its formatting. "text" is copied exactly from the typed text of the note; '
        'a heading moves its whole section. "after" / "before" are a few words copied from the line it goes next to (after a heading: to the start of that section); "at" is "start" or "end" of the note. '
        'Use this to move one passage or to swap two, never adding and deleting. When several lines get a new order (a list to be sorted, a note to be put in order), use note.arrange.',
    parameters: _schema({
      'text': _string('The text to move, copied exactly from the note. A heading moves its whole section.'),
      'after': _string('A few words copied from the line it goes after.'),
      'before': _string('A few words copied from the line it goes before.'),
      'at': _string('Or the start or the end of the note.', values: ['start', 'end']),
    }, required: ['text']),
    preview: (copies, args) => _changed(copies, () {
      final to = _moveTo(args);
      moveNoteText(copies, _typedOf(_text(args, 'text')).text, after: to.after, before: to.before, atStart: to.start, atEnd: to.end);
    }),
    permission: ExtensionPermission.noteWrite,
    describe: (args) {
      _moveTo(args);
      return AgentAction(tr('Move "{text}"', {'text': _shortened(_typedOf(_text(args, 'text')).text)}));
    },
    run: (api, args) async {
      if (api is! PlacingApi) throw ExtensionError('No note is open in which text could be moved.');
      final (:text, :ink) = _typedOf(_text(args, 'text'));
      final to = _moveTo(args);
      final bare = _emptyHeadings(await _noteText(api));
      final moved = await _told(() => (api as PlacingApi).moveText(text, after: to.after, before: to.before, atStart: to.start, atEnd: to.end));
      final left = _emptyHeadings(await _noteText(api)).difference(bare);
      final told = await _withPlace(api, moved ? 'Done: the text was moved: it stands at the new place only, nothing is left to delete at the old one.${left.isEmpty ? '' : ' The heading "${left.first}" has no lines under it any more: if it is not needed now, delete it with note.deleteText.'}${ink ? _inkStays : ''}' : 'Nothing changed: the text stands there already.', text);
      return '$told${_outOfTime(await _noteText(api), text)}';
    },
  ),
  AgentTool(
    name: 'note.replaceText',
    usage: 'note.replaceText {"find", "replacement", "all"?} : replaces text of the note. "find" is copied exactly from the note; "all": true replaces it everywhere.',
    parameters: _schema({
      'find': _string('The text to replace, copied exactly from the note.'),
      'replacement': _string('What to put there instead.'),
      'all': _flag('Replace it everywhere, not only the first place.'),
      'twice': _flag('Only when the new line is in the note already and is to stand there twice.'),
    }, required: ['find', 'replacement']),
    preview: (copies, args) => _changed(copies, () {
      final asked = _typedOf(_text(args, 'find')).text, find = _asInNote(copies.map((c) => c.text).join('\n\n'), asked);
      replaceNoteText(copies, find, _sameEnd(asked, find, _replacementOf(args)), all: args['all'] == true, keepNumbers: true);
    }),
    permission: ExtensionPermission.noteWrite,
    describe: (args) {
      final find = _typedOf(_text(args, 'find')).text;
      final to = _replacementOf(args);
      return AgentAction(
        to.isEmpty ? tr('Delete "{text}"', {'text': _shortened(find)}) : tr('Replace "{text}"', {'text': _shortened(find)}),
        to.isEmpty ? null : to,
      );
    },
    run: (api, args) async {
      final asked = _typedOf(_text(args, 'find')), find = (text: _asInNote(await _noteText(api), asked.text), ink: asked.ink), to = withoutDoubled(await _noteText(api), find.text, withLanguage(await _noteText(api), find.text, _sameEnd(asked.text, find.text, _replacementOf(args))));
      _noPicture(to, await _noteText(api));
      if (args['twice'] != true) {
        if (withinLine(await _noteText(api), find.text, to) case final line?) {
          throw ToldError(tr('This line is in the note already: "{text}"', {'text': _shortened(line)}), 'Nothing was changed: "${_shortened(find.text.trim())}" is only a part of the line "$line", and the replacement is a whole line. Is that line right already? Then you are done. Otherwise take the whole line as "find".');
        }
      }
      if (args['all'] != true) _onlyAMark(await _noteText(api), find.text);
      if (args['all'] != true) _notBeside(await _noteText(api), find.text, to);
      if (args['all'] != true && args['twice'] != true) _notInPlaceOf(await _noteText(api), find.text, to);
      _notItsNumber(await _noteText(api), find.text, to);
      // (a point that gets the mark of a list once more: "- - Short-term memory")
      if (RegExp(r'^[-*+] ').firstMatch(to.trimLeft())?[0] case final mark? when to.trim() == '$mark${find.text.trim()}') {
        final has = [for (final l in (await _noteText(api)).split('\n')) if (l.contains(find.text.trim())) l.trim()];
        if (has.isNotEmpty && (args['all'] == true ? has.any((l) => l.startsWith('$mark${find.text.trim()}')) : has.first.startsWith('$mark${find.text.trim()}'))) {
          throw ToldError(tr('This line is in the note already: "{text}"', {'text': _shortened(find.text.trim())}), 'Nothing was changed: "$mark${_shortened(find.text.trim())}" is a point of a list already${args['all'] == true && has.length > 1 ? ', at one of ${has.length} places. If the line is there twice now, delete the one that is too many' : ' and would get the mark twice'}.');
        }
      }
      if (args['twice'] != true) {
        if (headAlone(await _noteText(api), find.text, to) case final why?) throw ToldError(tr('Only the head of a table: "{text}"', {'text': _shortened(find.text)}), why);
      }
      if (args['twice'] != true) _notOnceMore(await _noteText(api), find.text, to);
      final n = await _told(() => api.replaceText(find.text, to, all: args['all'] == true));
      // (who swaps two lines by replacing one with the other has one of them twice and has lost the other)
      final line = to.trim(), twice = n == 1 && line.length >= 5 && !line.contains('\n') && (await _noteText(api)).split('\n').where((l) => l.trim() == line).length > 1;
      return '${to.isEmpty ? 'Done: deleted' : 'Done: replaced'} in $n ${n == 1 ? 'place' : 'places'}.${twice ? ' The line "${_shortened(line)}" is in the note twice now, and "${_shortened(find.text)}" is gone from this place. Were two lines to be swapped? Then call note.undo, and move one of them with note.moveText.' : ''}${find.ink ? _inkStays : ''}${_unevenRows(await _noteText(api), to)}${_totalStays(await _noteText(api), find.text, to)}${_valueTwice(await _noteText(api), find.text, to)}${_lostInTable(find.text, to)}${leftBesideTable(await _noteText(api), to)}${sameColumns(find.text, to)}${emptyColumn(find.text, to)}${dayDropped(find.text, to)}${await _tableNow(api, to)}';
    },
  ),
  AgentTool(
    name: 'note.deleteText',
    usage: 'note.deleteText {"text", "section"?, "under"?, "all"?} : deletes text of the note: words, a line, or a whole section. "text" is copied '
        'exactly from the note; for a section it is the heading, with "section": true, which takes all the lines under it too; "all": true deletes it everywhere.',
    parameters: _schema({
      'text': _string('The text to delete, copied exactly from the note. For a section: its heading, with "section": true.'),
      'section': _flag('With a heading as the text: true deletes the heading and all the lines under it, false the heading alone.'),
      'under': _string('Only when the same line is in the note more than once: the heading under which it is to be deleted.'),
      'all': _flag('Delete it everywhere, not only the first place.'),
    }, required: ['text']),
    preview: (copies, args) => _changed(copies, () {
      final place = args['under'] is String && args['all'] != true ? lineUnder(copies.map((c) => c.text).join('\n\n'), _toDelete(args).text, args['under'] as String) : null;
      place != null ? replaceNoteText(copies, place.find, place.keep, keepNumbers: true) : replaceNoteText(copies, (args['section'] == true ? sectionOfNoteText(copies, _toDelete(args).text) : null) ?? _rowIn(copies.map((c) => c.text).join('\n\n'), _toDelete(args).text), '', all: args['all'] == true, keepNumbers: true);
    }),
    permission: ExtensionPermission.noteWrite,
    describe: (args) => AgentAction(tr('Delete "{text}"', {'text': _shortened(_toDelete(args).text)})),
    run: (api, args) async {
      final (text: given, :ink) = _toDelete(args);
      final text = _rowIn(await _noteText(api), given);
      final section = api is PlacingApi ? await (api as PlacingApi).sectionOf(text) : null;
      // (a model that wants a section gone names its heading, and one that wants the heading gone does too: it has to say which)
      if (section != null && args['section'] is! bool) {
        final under = section.split('\n').skip(1).where((l) => l.trim().isNotEmpty).toList();
        throw ToldError(tr('This heading has lines under it: "{text}"', {'text': _shortened(text)}), 'Nothing was deleted yet: this heading has ${under.length} ${under.length == 1 ? 'line' : 'lines'} under it (${under.length > 1 ? 'the last one' : 'it'} is "${_shortened(under.last)}"). '
            'To delete the whole section, call note.deleteText again with the same text and "section": true. To delete the heading alone, with "section": false.');
      }
      final all = args['all'] == true, whole = args['section'] == true ? section : null, written = whole != null && _hasInk(await _noteText(api), whole.split('\n').first);
      final lines = text.trim().split('\n'), was = await _noteText(api);
      final place = !all && whole == null && args['under'] is String ? lineUnder(was, text, args['under'] as String) : null;
      // (the same line at two places: the wrong one would go, or both one after the other)
      if (!all && whole == null && place == null) {
        final over = headingsOver(was, text);
        // (it stands under another heading only: that one was not meant)
        if (over.isEmpty && args['under'] is String && !text.trim().contains('\n') && RegExp(r'^#{1,6} ', multiLine: true).hasMatch(was)) {
          final under = _wordsOf(args['under'] as String), title = was.split('\n').where((l) => RegExp(r'^#{1,6} ').hasMatch(l) && _wordsOf(l) == under).firstOrNull;
          var last = '';
          String? stands;
          for (final l in was.split('\n')) {
            if (RegExp(r'^#{1,6} ').hasMatch(l)) last = l.trim();
            if (_wordsOf(l) == _wordsOf(text)) stands = last;
          }
          if (title != null && stands != null && stands != title.trim()) {
            throw ToldError(tr('This text is not under "{heading}"', {'heading': _shortened(title.trim())}), 'Nothing was deleted: "${_shortened(text)}" is not under "${title.trim()}" (any more). It stands once in the note, ${stands.isEmpty ? 'above the first heading' : 'under "$stands"'}. If that is how it is to be, you are done.');
          }
        }
        if (over.isNotEmpty) {
          throw ToldError(tr('This line is in the note more than once: "{text}"', {'text': _shortened(text)}), 'Nothing was deleted yet: "${_shortened(text)}" is in the note ${over.length} times, ${[for (final h in over) h.isEmpty ? 'above the first heading' : 'under "$h"'].join(' and ')}. '
              'Which one is to go? Call note.deleteText again with "under": the heading of the one to delete. The others stay.');
        }
      }
      final n = await _told(() async {
        try {
          if (place != null) return await api.replaceText(place.find, place.keep);
          return await api.replaceText(whole ?? text, '', all: all);
        } on TextNotFound {
          // (a section whose heading was deleted before: the rest of it is what is left to delete)
          if (lines.length < 2 || !RegExp(r'^#{1,6} ').hasMatch(lines.first)) rethrow;
          return api.replaceText(lines.skip(1).join('\n').trim(), '', all: all);
        }
      });
      return 'Done: ${whole != null ? 'the whole section was deleted, the heading and all the lines under it' : 'deleted in $n ${n == 1 ? 'place' : 'places'}'}.${section != null && whole == null ? ' That was the heading alone: the lines under it are still there.' : ''}${place == null ? '' : ' It was the one under "${args['under']}"; the same line elsewhere is still there, as it was.'}${ink || written ? _inkStays : ''}';
    },
  ),
  AgentTool(
    name: 'note.undo',
    usage: 'note.undo {"all"?} : takes back everything your last request that changed the open note did, exactly. Use it when the user wants that undone or back as it was; '
        'with "all": true it takes back what all of your requests did, for the note as it was at the beginning; '
        'to take back only a part of it, or to move it, change the text yourself.',
    permission: ExtensionPermission.noteWrite,
    parameters: _schema({'all': _flag('True to take back everything you changed in the note, not only what the last request did.')}),
    describe: (args) => AgentAction(args['all'] == true ? tr('Take back all changes') : tr('Take back the last change')),
    run: (api, args) async {
      if (api is! UndoApi) throw ExtensionError('No note is open in which something could be taken back.');
      final told = await (api as UndoApi).undoAssistant(all: args['all'] == true);
      // (what the model was given of the note is from before: without this it takes what came back for missing)
      final now = '${(await api.note())['text'] ?? ''}'.trim();
      // ("reject the changes in this note": they are marked in its text, by whoever made them)
      if (!told.startsWith('Done') && RegExp(r'\{(?:\+\+|--|~~)').hasMatch(now)) return '$told The note holds marked suggestions ({++added++}, {--deleted--}): when those are meant, accept or reject them with note.resolveChanges.';
      return !told.startsWith('Done') || now.isEmpty ? told : now.length > 6000 ? '$told The note is not as you were given it any more: read it with note.get before you change something else.' : '$told The whole note reads now:\n$now';
    },
  ),
  AgentTool(
    name: 'note.format',
    usage: 'note.format {"target", ...} : changes how text looks. "target" is "all", "selection" or text copied from the note (a line is enough for a whole '
        'paragraph). "like" is other text of the note whose formatting is copied first (font, size, colour, highlight, underline, bold and the rest, the kind of line, '
        'the layout of the paragraph); what else is given then changes that. Any of: bold, italic, strikethrough, code, underline, superscript, subscript (true or false); '
        'block ("paragraph", "heading1" to "heading6", "bullet", "numbered", "task", "quote"); align ("left", "center", "right", "justify"); indent (0-8); '
        'spacing (0.5-4); color and highlight ("#RRGGBB" or "red", "none" takes it off); font ("Sans", "Serif", "Mono"); size (points); clear (true takes the formatting off).',
    parameters: _schema({
      'target': _string('"all", "selection", or text copied from the note (a line is enough for a whole paragraph).'),
      'like': _string('Text copied from the note whose formatting is copied onto the target first (use note_inspect to see it).'),
      for (final k in ['bold', 'italic', 'strikethrough', 'code', 'underline', 'superscript', 'subscript']) k: _flag('true puts it on, false takes it off.'),
      'block': _string('What each line becomes.', values: ['paragraph', 'heading1', 'heading2', 'heading3', 'heading4', 'heading5', 'heading6', 'bullet', 'numbered', 'task', 'quote']),
      'align': _string('Alignment of the paragraph.', values: ['left', 'center', 'right', 'justify']),
      'indent': {'type': 'integer', 'description': 'Steps in from the left, 0 to 8.'},
      'spacing': {'type': 'number', 'description': 'Line height as a multiple of the usual, 0.5 to 4.'},
      'color': _string('Text colour: "#RRGGBB" or a name such as red; "none" takes it off.'),
      'highlight': _string('Highlight colour: "yellow", "#RRGGBB" or a name; "none" takes it off.'),
      'font': _string('The font.', values: ['Sans', 'Serif', 'Mono', 'DejaVu Sans']),
      'size': {'type': 'number', 'description': 'Size in points, 6 to 96.'},
      'clear': _flag('Take the formatting off first.'),
    }, required: ['target']),
    preview: (copies, args) => _changed(copies, () => formatNoteText(copies, NoteFormat.fromJson(args))),
    permission: ExtensionPermission.noteWrite,
    describe: (args) {
      final f = NoteFormat.fromJson(args);
      final where = switch (f.target.toLowerCase()) {
        'all' => tr('Format the whole note'),
        'selection' => tr('Format the selection'),
        _ => tr('Format "{text}"', {'text': _shortened(f.target)}),
      };
      return AgentAction('$where: ${f.describe()}');
    },
    run: (api, args) => _told(() => api.formatText(args)),
  ),
  AgentTool(
    name: 'pdf.read',
    usage: 'pdf.read {"from"?, "to"?, "id"?} : the text of the pages "from" to "to" (numbers from 1) of the PDF of this note, each under "Page N:"; about 12 000 characters at a time, '
        'and it says where to go on. With "id" (from notes.search) it is the PDF of another note. Use it to read, quote or summarise a PDF: the passages you were given are only the best matches.',
    parameters: _schema({
      'from': {'type': 'integer', 'description': 'The first page, from 1 (default 1).'},
      'to': {'type': 'integer', 'description': 'The last page (default: as far as fits).'},
      'id': _string('The id of another note whose PDF to read. Default: this note.'),
    }),
    permissionOf: (args) => args['id'] is String && (args['id'] as String).isNotEmpty ? ExtensionPermission.notesReadAll : null,
    describe: (args) {
      final from = _int(args, 'from'), to = _int(args, 'to');
      if (from != null && from < 1 || to != null && to < 1) throw ExtensionError('Page numbers start at 1.');
      final pages = from == null && to == null ? '' : (to == null || to == from ? tr(' (page {n})', {'n': from ?? to!}) : tr(' (pages {a} to {b})', {'a': from ?? 1, 'b': to}));
      return AgentAction(args['id'] is String && (args['id'] as String).isNotEmpty ? tr('Read the PDF of the note {id}{pages}', {'id': args['id'] as String, 'pages': pages}) : tr('Read the PDF{pages}', {'pages': pages}));
    },
    run: (api, args) => api.readPdf(id: args['id'] is String && (args['id'] as String).isNotEmpty ? args['id'] as String : null, from: _int(args, 'from'), to: _int(args, 'to')),
  ),
  AgentTool(
    name: 'pdf.search',
    usage: 'pdf.search {"query", "id"?} : the pages of the PDF of this note (or of the note with that "id") that have all the words of "query", with a snippet of each. Then read them with pdf.read.',
    parameters: _schema({'query': _string('The words to look for.'), 'id': _string('The id of another note whose PDF to search. Default: this note.')}, required: ['query']),
    permissionOf: (args) => args['id'] is String && (args['id'] as String).isNotEmpty ? ExtensionPermission.notesReadAll : null,
    describe: (args) => AgentAction(tr('Search the PDF for "{text}"', {'text': _shortened(_text(args, 'query', max: 200, lone: true))})),
    run: (api, args) async {
      final found = await api.searchPdf(_text(args, 'query', max: 200, lone: true), id: args['id'] is String && (args['id'] as String).isNotEmpty ? args['id'] as String : null);
      if (found.isEmpty) return 'No page has all of these words.';
      return found.map((f) => '- page ${f['page']}: ... ${f['snippet']}').join('\n');
    },
  ),
  AgentTool(
    name: 'note.inspect',
    usage: 'note.inspect {"target"?} : how text of the note is formatted: each line as written (with its Markdown and layout) and the looks Markdown cannot say '
        '(font, size, colour, highlight, underline). "target" is "all" (the default), "selection" or text copied from the note. Use it before you copy or change a formatting.',
    parameters: _schema({'target': _string('"all", "selection" or text copied from the note.')}),
    describe: (args) => AgentAction(tr('Look at the formatting')),
    run: (api, args) => api.inspectText(args['target'] is String && (args['target'] as String).trim().isNotEmpty ? (args['target'] as String).trim() : 'all'),
  ),
  AgentTool(
    name: 'notes.search',
    usage: 'notes.search {"query", "limit"?} : the passages of the user\'s notes that fit "query" best (words or what they mean), each with its note, page, a snippet and the id of the note. '
        'Write the query yourself, with the words the notes would use; search again with other words when the passages do not fit.',
    parameters: _schema({'query': _string('What to look for: the words or the topic, written for a search.'), 'limit': {'type': 'integer', 'description': 'How many passages at most (1-20, default 6).'}}, required: ['query']),
    permission: ExtensionPermission.notesReadAll,
    describe: (args) => AgentAction(tr('Search your notes for "{text}"', {'text': _shortened(_text(args, 'query', max: 200, lone: true))})),
    run: (api, args) async {
      final limit = args['limit'];
      final query = _text(args, 'query', max: 200, lone: true);
      final found = await api.searchNotes(query, limit: limit is num ? limit.toInt().clamp(1, 20) : 6);
      if (found.isEmpty) return 'Nothing in the notes fits this. ${await _otherWords(api)}';
      final missing = _notIn(query, found);
      final hint = missing.isEmpty ? '' : '\n\n(None of these has: ${missing.join(', ')}. If they do not answer the question: ${await _otherWords(api)})';
      // (each passage under its mark, as the answer is to cite it)
      // (a search by the words alone has no pages: the notes, as it always gave them)
      if (found.first['label'] == null) return '${found.map((n) => '- id ${n['id']}: "${n['title']}" ... ${n['snippet']}').join('\n')}$hint';
      return '${found.map((n) => '[${n['name'] ?? n['title']} - ${n['label']}]\n${n['snippet']}\n(note id ${n['id']}, score ${n['score']})').join('\n\n')}$hint';
    },
  ),
  AgentTool(
    name: 'notes.read',
    usage: 'notes.read {"id", "page"?} : the title and text of another note, by the id notes.search gave, page by page ("Page N:"); with "page" (from 1) only that page. '
        'A long note is cut off: read the rest page by page.',
    parameters: _schema({'id': _string('The id of the note.'), 'page': {'type': 'integer', 'description': 'The page to read, from 1 (default: the note from its start).'}}, required: ['id']),
    permission: ExtensionPermission.notesReadAll,
    describe: (args) => AgentAction(_int(args, 'page') == null ? tr('Read another note') : tr('Read page {n} of another note', {'n': _int(args, 'page')!})),
    run: (api, args) async {
      final note = await api.readNote(_text(args, 'id', max: 200, lone: true), page: _int(args, 'page'));
      final pages = note['pages'];
      return 'Title: ${note['name'] ?? note['title']}${pages is int && pages > 0 ? ' (${pages == 1 ? '1 page' : '$pages pages'})' : ''}\n\n${note['text']}';
    },
  ),
  AgentTool(
    name: 'notes.concept',
    usage: 'notes.concept {"name", "to"?} : a concept as the notes have it, by any of its names: its definition, other names, how it stands to other concepts and where it is mentioned. '
        'With "to", the chains of relations between the two, each step with the words and page that state it.',
    parameters: _schema({'name': _string('The name of the concept.'), 'to': _string('Another concept: how the two are connected.')}, required: ['name']),
    permission: ExtensionPermission.notesReadAll,
    describe: (args) {
      final name = _shortened(_text(args, 'name', max: 200, lone: true));
      final to = args['to'];
      return AgentAction(to is String && to.trim().isNotEmpty ? tr('Look up how "{a}" and "{b}" are connected', {'a': name, 'b': _shortened(to.trim())}) : tr('Look up "{name}" in the concepts of your notes', {'name': name}));
    },
    run: (api, args) async {
      final name = _text(args, 'name', max: 200, lone: true);
      final to = args['to'];
      if (api case final ConceptApi concepts) return concepts.concept(name, to: to is String && to.trim().isNotEmpty ? to.trim() : null);
      throw ExtensionError('Concepts cannot be looked up here.');
    },
  ),
  AgentTool(
    name: 'notes.create',
    usage: 'notes.create {"title", "text", "folder"?} : makes a new note with a title and a text (Markdown), in the folder of that name if given.',
    parameters: _schema({
      'title': _string('The title of the new note.'),
      'text': _string('Its text. Markdown works.'),
      'folder': _string('The name of a folder to put it in.'),
    }, required: ['title', 'text']),
    permission: ExtensionPermission.notesManage,
    describe: (args) => AgentAction(tr('Create the note "{title}"', {'title': _text(args, 'title', max: 200)}), args['text'] is String && (args['text'] as String).isNotEmpty ? args['text'] as String : null),
    run: (api, args) async {
      final folder = args['folder'];
      final id = await api.createNote(_text(args, 'title', max: 200), args['text'] is String ? args['text'] as String : '', folder: folder is String && folder.trim().isNotEmpty ? folder.trim() : null);
      return 'Done: the note was created (id $id).';
    },
  ),
  AgentTool(
    name: 'note.addTags',
    usage: 'note.addTags {"tags"} : gives this note tags (the ones it has stay); a list of short names.',
    parameters: _schema({'tags': {'type': 'array', 'items': {'type': 'string'}, 'description': 'The tags to add.'}}, required: ['tags']),
    permission: ExtensionPermission.notesManage,
    describe: (args) {
      final tags = args['tags'];
      if (tags is! List || tags.isEmpty || tags.any((t) => t is! String)) throw ExtensionError('"tags" has to be a list of names.');
      return AgentAction(tr('Add the tags {tags} to this note', {'tags': tags.join(', ')}));
    },
    run: (api, args) async {
      await api.addTags((args['tags'] as List).cast<String>());
      return 'Done: the tags were added.';
    },
  ),
  AgentTool(
    name: 'note.moveToFolder',
    usage: 'note.moveToFolder {"folder"} : moves this note into the folder of that name; an empty name takes it out of all folders.',
    parameters: _schema({'folder': _string('The name of the folder.')}, required: ['folder']),
    permission: ExtensionPermission.notesManage,
    describe: (args) {
      final folder = args['folder'];
      if (folder is! String) throw ExtensionError('"folder" has to be the name of a folder.');
      return AgentAction(folder.trim().isEmpty ? tr('Take this note out of its folder') : tr('Move this note to the folder "{name}"', {'name': folder.trim()}));
    },
    run: (api, args) async {
      final folder = (args['folder'] as String).trim();
      await api.moveToFolder(folder.isEmpty ? null : folder);
      return 'Done: the note was moved.';
    },
  ),
  AgentTool(
    name: 'note.setTitle',
    usage: 'note.setTitle {"title"} : changes the title of the note. A title says in a few words what the note is about (its subject, not "Notes").',
    parameters: _schema({'title': _string('The new title: what the note is about, in a few words.')}, required: ['title']),
    permission: ExtensionPermission.noteWrite,
    describe: (args) => AgentAction(tr('Change the title to "{title}"', {'title': _text(args, 'title', max: 200, lone: true)})),
    run: (api, args) async {
      final title = _text(args, 'title', max: 200, lone: true);
      if (api is PlacingApi && '${(await api.note())['title']}'.trim() == title.trim()) return 'Nothing changed: the note has this title already. Say nothing about the title unless the user asked for it.';
      await api.setTitle(title);
      return 'Done: the title was changed.';
    },
  ),
  AgentTool(
    name: 'tasks.add',
    usage: 'tasks.add {"title", "due"?} : adds a task to the calendar; "due" is a day like 2026-12-24.',
    parameters: _schema({'title': _string('What is to be done.'), 'due': _string('The day it is due, like 2026-12-24.')}, required: ['title']),
    permission: ExtensionPermission.tasks,
    describe: (args) {
      final due = args['due'];
      if (due != null && (due is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(due))) throw ExtensionError('"due" has to be a day like 2026-12-24.');
      final title = _text(args, 'title', max: 300);
      return AgentAction(due == null ? tr('Add the task "{title}"', {'title': title}) : tr('Add the task "{title}" for {due}', {'title': title, 'due': due}));
    },
    run: (api, args) async {
      await api.addTask(_text(args, 'title', max: 300), due: args['due'] as String?);
      return 'Done: the task was added.';
    },
  ),
  AgentTool(
    name: 'note.resolveChanges',
    usage: 'note.resolveChanges {"accept"} : settles all tracked changes ({++put in++} and {--taken out--}) of the note: "accept": true keeps the insertions and drops the deletions, false does the opposite.',
    parameters: _schema({'accept': _flag('true: accept the changes, false: reject them.')}, required: ['accept']),
    permission: ExtensionPermission.noteWrite,
    describe: (args) {
      if (args['accept'] is! bool) throw ExtensionError('"accept" has to be true (accept the changes) or false (reject them).');
      return AgentAction(args['accept'] == true ? tr('Accept all tracked changes') : tr('Reject all tracked changes'));
    },
    preview: (copies, args) => _changed(copies, () {
      var settled = 0;
      for (final c in copies) {
        final edits = decideChanges(c.text, accept: args['accept'] == true);
        if (edits.isNotEmpty) c.replaceRanges(edits);
        settled += edits.length;
      }
      if (settled == 0) throw ExtensionError('The note has no tracked changes ({++put in++} or {--taken out--}).');
    }),
    run: (api, args) async => 'Done: ${await api.resolveChanges(accept: args['accept'] == true)} changes were settled.',
  ),
  AgentTool(
    name: 'notes.favorite',
    usage: 'notes.favorite {"id", "on"?} : stars another note (by id), or with "on": false takes the star away.',
    parameters: _schema({'id': _string('The id of the note.'), 'on': _flag('false takes the star away. Default: true.')}, required: ['id']),
    permission: ExtensionPermission.notesManage,
    describe: (args) => AgentAction(args['on'] == false ? tr('Take the star off the note {id}', {'id': _text(args, 'id', max: 200, lone: true)}) : tr('Star the note {id}', {'id': _text(args, 'id', max: 200, lone: true)})),
    run: (api, args) async {
      if (args['on'] == false) {
        // (a model that takes the id of the line beside the right one)
        final all = await api.listNotes(limit: 50), own = all.where((n) => n['id'] == args['id']).firstOrNull;
        if (own != null && own['starred'] == false) {
          final starred = [for (final n in all) if (n['starred'] == true) '"${n['title']}" (id ${n['id']})'];
          throw ToldError(tr('"{text}" has no star', {'text': own['title']}), 'Nothing was changed: "${own['title']}" has no star. ${starred.isEmpty ? 'None of the last notes has one.' : 'With a star: ${starred.join(', ')}.'}');
        }
      }
      await api.favoriteNote(_text(args, 'id', max: 200), args['on'] != false);
      return 'Done: the note was changed.';
    },
  ),
  AgentTool(
    name: 'folders.list',
    usage: 'folders.list {} : the user\'s folders (name, the folder it is in, how many notes).',
    permission: ExtensionPermission.notesReadAll,
    describe: (args) => AgentAction(tr('Look at your folders')),
    run: (api, args) async {
      final folders = await api.listFolders();
      if (folders.isEmpty) return 'There are no folders.';
      return folders.map((f) => '- "${f['name']}"${f['parent'] == null ? '' : ' in "${f['parent']}"'}: ${f['notes']} notes').join('\n');
    },
  ),
  AgentTool(
    name: 'folders.create',
    usage: 'folders.create {"name", "parent"?} : makes a folder, inside the folder called "parent" if given.',
    parameters: _schema({'name': _string('The name of the new folder.'), 'parent': _string('The name of the folder it goes in (default: top level).')}, required: ['name']),
    permission: ExtensionPermission.notesManage,
    describe: (args) => AgentAction(tr('Make the folder "{name}"', {'name': _text(args, 'name', max: 100, lone: true)})),
    run: (api, args) async {
      final parent = args['parent'];
      await api.createFolder(_text(args, 'name', max: 100, lone: true), parent: parent is String && parent.trim().isNotEmpty ? parent : null);
      return 'Done: the folder was made.';
    },
  ),
  AgentTool(
    name: 'folders.rename',
    usage: 'folders.rename {"name", "newName"} : renames the folder called "name".',
    parameters: _schema({'name': _string('The folder as it is called now.'), 'newName': _string('Its new name.')}, required: ['name', 'newName']),
    permission: ExtensionPermission.notesManage,
    describe: (args) => AgentAction(tr('Rename the folder "{name}" to "{to}"', {'name': _text(args, 'name', max: 100), 'to': _text(args, 'newName', max: 100)})),
    run: (api, args) async {
      await api.renameFolder(_text(args, 'name', max: 100), _text(args, 'newName', max: 100));
      return 'Done: the folder was renamed.';
    },
  ),
  AgentTool(
    name: 'notes.list',
    usage: 'notes.list {"folder"?, "limit"?} : the user\'s notes, the last changed first (id, title, folder, day); only those in the folder called "folder" if given.',
    parameters: _schema({'folder': _string('Only the notes in the folder of this name.'), 'limit': {'type': 'integer', 'description': 'How many at most (1-50, default 20).'}}),
    permission: ExtensionPermission.notesReadAll,
    describe: (args) => AgentAction(args['folder'] is String && (args['folder'] as String).trim().isNotEmpty ? tr('List your notes in "{name}"', {'name': (args['folder'] as String).trim()}) : tr('List your notes')),
    run: (api, args) async {
      final folder = args['folder'], limit = _int(args, 'limit');
      final notes = await api.listNotes(folder: folder is String && folder.trim().isNotEmpty ? folder : null, limit: (limit ?? 20).clamp(1, 50));
      if (notes.isEmpty) return 'There are no such notes.';
      return notes.map((n) => '- id ${n['id']}: "${n['title']}"${n['folder'] == null ? '' : ' in "${n['folder']}"'}, ${n['updated']}${n['starred'] == true ? ', starred' : ''}').join('\n');
    },
  ),
  AgentTool(
    name: 'notes.addText',
    usage: 'notes.addText {"id", "text", "after"?, "before"?, "at"?} : adds text to a note that is NOT open (by the id notes.search or notes.list gave), by default at its end. '
        '"after" and "before" are a few words copied from a line of that note (read it with notes.read first); "at": "start" puts it at the start. For the open note use note.insertText. Markdown works.',
    parameters: _schema({
      'id': _string('The id of the note.'),
      'text': _string('The text to add.'),
      'after': _string('A few words of the line it goes after, copied from that note.'),
      'before': _string('A few words of the line it goes before, copied from that note.'),
      'at': _string('Where else: the start of the note (the end is the default).', values: ['start', 'end']),
    }, required: ['id', 'text']),
    permission: ExtensionPermission.notesManage,
    describe: (args) => AgentAction(tr('Add text to the note {id}', {'id': _text(args, 'id', max: 200, lone: true)}), _text(args, 'text')),
    run: (api, args) => _inOtherNote(api, args, 'note.insertText'),
  ),
  AgentTool(
    name: 'notes.replaceText',
    usage: 'notes.replaceText {"id", "find", "replacement", "all"?} : replaces text of a note that is NOT open (by its id). "find" is copied exactly from that note (read it with notes.read first); "all": true replaces it everywhere. For the open note use note.replaceText.',
    parameters: _schema({
      'id': _string('The id of the note.'),
      'find': _string('The text to replace, copied exactly from that note.'),
      'replacement': _string('What to put there instead.'),
      'all': _flag('Replace it everywhere, not only the first place.'),
    }, required: ['id', 'find', 'replacement']),
    permission: ExtensionPermission.notesManage,
    describe: (args) => AgentAction(tr('Change text in the note {id}', {'id': _text(args, 'id', max: 200, lone: true)}), '- ${_typedOf(_text(args, 'find')).text}\n+ ${_replacementOf(args)}'),
    run: (api, args) => _inOtherNote(api, args, 'note.replaceText'),
  ),
  AgentTool(
    name: 'notes.move',
    usage: 'notes.move {"id", "folder"} : moves another note (by the id notes.search or notes.list gave) into the folder of that name; an empty name takes it out of all folders.',
    parameters: _schema({'id': _string('The id of the note.'), 'folder': _string('The name of the folder.')}, required: ['id', 'folder']),
    permission: ExtensionPermission.notesManage,
    describe: (args) {
      final folder = args['folder'];
      if (folder is! String) throw ExtensionError('"folder" has to be the name of a folder.');
      final id = _text(args, 'id', max: 200);
      return AgentAction(folder.trim().isEmpty ? tr('Take the note {id} out of its folder', {'id': id}) : tr('Move the note {id} to the folder "{name}"', {'id': id, 'name': folder.trim()}));
    },
    run: (api, args) async {
      final folder = (args['folder'] as String).trim();
      await api.moveNoteTo(_text(args, 'id', max: 200), folder.isEmpty ? null : folder);
      return 'Done: the note was moved.';
    },
  ),
  AgentTool(
    name: 'notes.tag',
    usage: 'notes.tag {"id", "tags"} : gives another note (by id) tags; the ones it has stay.',
    parameters: _schema({'id': _string('The id of the note.'), 'tags': {'type': 'array', 'items': {'type': 'string'}, 'description': 'The tags to add.'}}, required: ['id', 'tags']),
    permission: ExtensionPermission.notesManage,
    describe: (args) {
      final tags = args['tags'];
      if (tags is! List || tags.isEmpty || tags.any((t) => t is! String)) throw ExtensionError('"tags" has to be a list of names.');
      return AgentAction(tr('Add the tags {tags} to the note {id}', {'tags': tags.join(', '), 'id': _text(args, 'id', max: 200)}));
    },
    run: (api, args) async {
      await api.tagNote(_text(args, 'id', max: 200), (args['tags'] as List).cast<String>());
      return 'Done: the tags were added.';
    },
  ),
  AgentTool(
    name: 'notes.trash',
    usage: 'notes.trash {"id"} : puts another note in the trash (it can be brought back with notes.restore). Never the note that is open.',
    parameters: _schema({'id': _string('The id of the note.')}, required: ['id']),
    permission: ExtensionPermission.notesDelete,
    describe: (args) => AgentAction(tr('Put the note {id} in the trash', {'id': _text(args, 'id', max: 200, lone: true)})),
    run: (api, args) async {
      await api.trashNote(_text(args, 'id', max: 200, lone: true));
      return 'Done: the note is in the trash.';
    },
  ),
  AgentTool(
    name: 'notes.restore',
    usage: 'notes.restore {"id"} : brings a note back from the trash.',
    parameters: _schema({'id': _string('The id of the note.')}, required: ['id']),
    permission: ExtensionPermission.notesDelete,
    describe: (args) => AgentAction(tr('Bring the note {id} back from the trash', {'id': _text(args, 'id', max: 200, lone: true)})),
    run: (api, args) async {
      await api.restoreNote(_text(args, 'id', max: 200, lone: true));
      return 'Done: the note is back.';
    },
  ),
  AgentTool(
    name: 'calendar.events',
    usage: 'calendar.events {"from", "to"} : the events of the user\'s calendars from day "from" to day "to" (like 2026-12-24; at most 62 days).',
    parameters: _schema({'from': _string('The first day, like 2026-12-24.'), 'to': _string('The last day, like 2026-12-31.')}, required: ['from', 'to']),
    permission: ExtensionPermission.calendarManage,
    describe: (args) {
      final (from, to) = _days(args);
      return AgentAction(tr('Look at your calendar from {from} to {to}', {'from': from, 'to': to}));
    },
    run: (api, args) async {
      final (from, to) = _days(args);
      final events = await api.listEvents(from, to);
      if (events.isEmpty) return 'There are no events on these days.';
      return events.map((e) => '- ${e['start']}${e['end'] == null ? '' : ' to ${e['end']}'}: "${e['title']}" (${e['calendar']})').join('\n');
    },
  ),
  AgentTool(
    name: 'calendar.addEvent',
    usage: 'calendar.addEvent {"title", "start", "end"?, "allDay"?, "calendar"?, "description"?} : adds an event to the user\'s calendar. "start" / "end" are times like 2026-12-24T09:30 '
        '(no end: one hour); with "allDay": true they are days like 2026-12-24 ("end" is then the last day). "calendar" is a calendar name (default: the first one that takes events).',
    parameters: _schema({
      'title': _string('The name of the event.'),
      'start': _string('When it starts: 2026-12-24T09:30, or the day 2026-12-24 when allDay.'),
      'end': _string('When it ends, same form. Optional.'),
      'allDay': _flag('true: a whole-day event; start / end are days.'),
      'calendar': _string('The name of the calendar to put it in.'),
      'description': _string('More about the event.'),
    }, required: ['title', 'start']),
    permission: ExtensionPermission.calendarManage,
    describe: (args) {
      final allDay = args['allDay'] == true;
      final shape = allDay ? RegExp(r'^\d{4}-\d{2}-\d{2}$') : RegExp(r'^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}$');
      final start = args['start'], end = args['end'];
      if (start is! String || !shape.hasMatch(start) || end != null && (end is! String || !shape.hasMatch(end))) {
        throw ExtensionError(allDay ? '"start" and "end" have to be days like 2026-12-24.' : '"start" and "end" have to be times like 2026-12-24T09:30.');
      }
      // (all of it is shown: the event goes to the calendar, and from there to the calendar server)
      final calendar = args['calendar'], description = args['description'];
      final detail = [
        if (end != null) tr('Until {end}', {'end': end as String}),
        if (allDay) tr('All day'),
        if (calendar is String && calendar.trim().isNotEmpty) tr('Calendar: {name}', {'name': calendar.trim()}),
        if (description is String && description.isNotEmpty) description,
      ].join('\n');
      return AgentAction(tr('Add the event "{title}" on {start}', {'title': _text(args, 'title', max: 300), 'start': start}), detail.isEmpty ? null : detail);
    },
    run: (api, args) async {
      final end = args['end'], calendar = args['calendar'], description = args['description'];
      await api.addEvent(_text(args, 'title', max: 300), (args['start'] as String).replaceFirst(' ', 'T'),
          end: end is String ? end.replaceFirst(' ', 'T') : null,
          allDay: args['allDay'] == true,
          calendar: calendar is String && calendar.trim().isNotEmpty ? calendar : null,
          description: description is String ? description : null);
      return 'Done: the event was added.';
    },
  ),
  AgentTool(
    name: 'reminders.add',
    usage: 'reminders.add {"text", "at", "repeat"?, "aboutNote"?} : sets a reminder that shows "text" at the time "at" (like 2026-12-24T09:30, local time); '
        '"repeat" is once (default), daily, weekly, monthly or yearly; "aboutNote": true makes it open this note when tapped.',
    parameters: _schema({
      'text': _string('What the reminder says.'),
      'at': _string('When, like 2026-12-24T09:30 (the time of the user).'),
      'repeat': _string('How often.', values: ['once', 'daily', 'weekly', 'monthly', 'yearly']),
      'aboutNote': _flag('true: tapping the reminder opens this note.'),
    }, required: ['text', 'at']),
    permission: ExtensionPermission.remindersManage,
    describe: (args) {
      final at = args['at'];
      if (at is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}$').hasMatch(at)) throw ExtensionError('"at" has to be a time like 2026-12-24T09:30.');
      final repeat = args['repeat'] ?? 'once';
      if (!const ['once', 'daily', 'weekly', 'monthly', 'yearly'].contains(repeat)) throw ExtensionError('"repeat" has to be once, daily, weekly, monthly or yearly.');
      return AgentAction(repeat == 'once' ? tr('Set a reminder for {at}', {'at': at}) : tr('Set a reminder for {at}, repeating {repeat}', {'at': at, 'repeat': repeat as String}), _text(args, 'text', max: 300));
    },
    run: (api, args) async {
      await api.addReminder(_text(args, 'text', max: 300), (args['at'] as String).replaceFirst(' ', 'T'), repeat: (args['repeat'] ?? 'once') as String, aboutNote: args['aboutNote'] == true);
      return 'Done: the reminder is set.';
    },
  ),
  AgentTool(
    name: 'reminders.list',
    usage: 'reminders.list {} : the reminders the user set (id, text, time, repeat).',
    permission: ExtensionPermission.remindersManage,
    describe: (args) => AgentAction(tr('Look at your reminders')),
    run: (api, args) async {
      final all = await api.listReminders();
      if (all.isEmpty) return 'There are no reminders.';
      return all.map((r) => '- id ${r['id']}: "${r['text']}" at ${r['at']}${r['repeat'] == 'once' ? '' : ', ${r['repeat']}'}').join('\n');
    },
  ),
  AgentTool(
    name: 'reminders.update',
    usage: 'reminders.update {"id", "at"?, "text"?, "repeat"?} : changes a reminder that is there, by the id reminders.list gave: moves it to another time, words it anew, or has it repeat. '
        'What is not given stays. Use this to move a reminder, never reminders.remove.',
    parameters: _schema({
      'id': _string('The id of the reminder.'),
      'at': _string('The new day and time, like 2026-12-24T09:30. When only the hour changes, keep the day it has.'),
      'text': _string('What it is to say.'),
      'repeat': _string('How often.', values: ['once', 'daily', 'weekly', 'monthly', 'yearly']),
    }, required: ['id']),
    permission: ExtensionPermission.remindersManage,
    describe: (args) {
      final at = args['at'], repeat = args['repeat'], text = args['text'];
      if (at != null && (at is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}$').hasMatch(at))) throw ExtensionError('"at" has to be a time like 2026-12-24T09:30.');
      if (repeat != null && !const ['once', 'daily', 'weekly', 'monthly', 'yearly'].contains(repeat)) throw ExtensionError('"repeat" has to be once, daily, weekly, monthly or yearly.');
      if (at == null && repeat == null && (text is! String || text.trim().isEmpty)) throw ExtensionError('Give what is to change: "at", "text" or "repeat".');
      return AgentAction(tr('Change the reminder {id}', {'id': _text(args, 'id', max: 200, lone: true)}), [?at, ?repeat, ?text].join(', '));
    },
    run: (api, args) async {
      final text = args['text'];
      await api.updateReminder(_text(args, 'id', max: 200, lone: true), at: (args['at'] as String?)?.replaceFirst(' ', 'T'), repeat: args['repeat'] as String?, text: text is String && text.trim().isNotEmpty ? text : null);
      return 'Done: the reminder is changed.';
    },
  ),
  AgentTool(
    name: 'reminders.remove',
    usage: 'reminders.remove {"id"} : removes a reminder by the id reminders.list gave.',
    parameters: _schema({'id': _string('The id of the reminder.')}, required: ['id']),
    permission: ExtensionPermission.remindersManage,
    describe: (args) => AgentAction(tr('Remove the reminder {id}', {'id': _text(args, 'id', max: 200, lone: true)})),
    run: (api, args) async {
      await api.removeReminder(_text(args, 'id', max: 200, lone: true));
      return 'Done: the reminder was removed.';
    },
  ),
  AgentTool(
    name: 'cards.add',
    usage: 'cards.add {"cards"} : keeps flashcards of this note for spaced-repetition review; "cards" is a list of {"front": question, "back": answer}.',
    parameters: _schema({
      'cards': {
        'type': 'array',
        'description': 'The flashcards.',
        'items': _schema({'front': _string('The question.'), 'back': _string('The answer.')}, required: ['front', 'back']),
      },
    }, required: ['cards']),
    permission: ExtensionPermission.cardsAdd,
    describe: (args) {
      final cards = _cards(args);
      return AgentAction(tr('Make {n} flashcards from this note', {'n': cards.length}), cards.map((c) => '${c['front']} -> ${c['back']}').join('\n'));
    },
    run: (api, args) async {
      final added = await api.addCards(_cards(args));
      return 'Done: $added new flashcards were kept for review.';
    },
  ),
  AgentTool(
    name: 'pages.list',
    usage: 'pages.list {} : the pages of the note: number, kind (written = the page with the written document, notebook, pdf), size in page units (positions are measured from the top left of a page) and how many strokes, text boxes and pictures are on each.',
    describe: (args) => AgentAction(tr('Look at the pages')),
    run: (api, args) async {
      final pages = await api.pages();
      return pages.map((p) => 'Page ${p['page']} (${p['kind']}${p['width'] == null ? '' : ', ${p['width']} x ${p['height']}'}): ${p['strokes']} strokes, ${p['textBoxes']} text boxes, ${p['images']} pictures').join('\n');
    },
  ),
  AgentTool(
    name: 'pages.add',
    usage: 'pages.add {"at"?} : puts a blank page in the note at page number "at" (from 1; what was there moves down), by default at the end.',
    parameters: _schema({'at': {'type': 'integer', 'description': 'The number the new page gets, from 1. Default: at the end.'}}),
    permission: ExtensionPermission.pagesEdit,
    describe: (args) {
      final at = _int(args, 'at');
      if (at != null && at < 1) throw ExtensionError('"at" has to be a page number, from 1.');
      return AgentAction(at == null ? tr('Add a blank page at the end') : tr('Add a blank page as page {n}', {'n': at}));
    },
    run: (api, args) async => 'Done: the new page is page ${await api.addPage(at: _int(args, 'at'))}.',
  ),
  AgentTool(
    name: 'pages.delete',
    usage: 'pages.delete {"page"} : deletes page number "page" (from 1) with everything on it. The page with the written document cannot be deleted.',
    parameters: _schema({'page': {'type': 'integer', 'description': 'The number of the page, from 1.'}}, required: ['page']),
    permission: ExtensionPermission.pagesEdit,
    describe: (args) => AgentAction(tr('Delete page {n} with everything on it', {'n': _page(args, 'page')})),
    run: (api, args) async {
      await api.deletePage(_page(args, 'page'));
      return 'Done: the page was deleted.';
    },
  ),
  AgentTool(
    name: 'pages.move',
    usage: 'pages.move {"page", "to"} : moves page number "page" to number "to" (both from 1); the pages in between move over by one.',
    parameters: _schema({
      'page': {'type': 'integer', 'description': 'The number of the page to move, from 1.'},
      'to': {'type': 'integer', 'description': 'The number it is to get, from 1.'},
    }, required: ['page', 'to']),
    permission: ExtensionPermission.pagesEdit,
    describe: (args) => AgentAction(tr('Move page {from} to page {to}', {'from': _page(args, 'page'), 'to': _page(args, 'to')})),
    run: (api, args) async {
      await api.movePage(_page(args, 'page'), _page(args, 'to'));
      return 'Done: the page was moved.';
    },
  ),
  AgentTool(
    name: 'pages.setup',
    usage: 'pages.setup {"paper"?, "orientation"?, "background"?, "margins"?} : sets up the paper of the notebook: "paper" (a4, a5, a3, b5, letter, legal, square), '
        '"orientation" (portrait, landscape), "background" (blank, grid, lines, dots, isometric, staff, tab) and "margins" {"left","right","top","bottom"} in millimetres.',
    parameters: _schema({
      'paper': _string('The size of the paper.', values: ['a4', 'a5', 'a3', 'b5', 'letter', 'legal', 'square']),
      'orientation': _string('Upright or on its side.', values: ['portrait', 'landscape']),
      'background': _string('The ruling of the paper.', values: ['blank', 'grid', 'lines', 'dots', 'isometric', 'staff', 'tab']),
      'margins': _schema({
        'left': {'type': 'number', 'description': 'Millimetres (0-80).'},
        'right': {'type': 'number', 'description': 'Millimetres (0-80).'},
        'top': {'type': 'number', 'description': 'Millimetres (0-80).'},
        'bottom': {'type': 'number', 'description': 'Millimetres (0-80).'},
      }),
    }),
    permission: ExtensionPermission.pagesEdit,
    describe: (args) {
      final parts = [
        for (final k in ['paper', 'orientation', 'background']) if (args[k] != null) '${args[k]}',
        if (args['margins'] is Map) tr('margins {m}', {'m': jsonEncode(args['margins'])}),
      ];
      if (parts.isEmpty) throw ExtensionError('Say at least one of "paper", "orientation", "background" and "margins".');
      return AgentAction(tr('Set up the paper: {what}', {'what': parts.join(', ')}));
    },
    run: (api, args) async => 'Done: ${await api.setupPage(args)}.',
  ),
  AgentTool(
    name: 'textBoxes.list',
    usage: 'textBoxes.list {} : the text boxes placed on the pages (id, page, position x / y and width in page units, and the start of the text).',
    describe: (args) => AgentAction(tr('Look at the text boxes')),
    run: (api, args) async {
      final boxes = await api.textBoxes();
      if (boxes.isEmpty) return 'There are no text boxes.';
      return boxes.map((b) => '- id ${b['id']}: page ${b['page']} at ${b['x']}, ${b['y']}, ${b['width']} wide: "${b['text']}"').join('\n');
    },
  ),
  AgentTool(
    name: 'textBoxes.add',
    usage: 'textBoxes.add {"text", "page"?, "x"?, "y"?, "width"?} : places a text box on a page (default: the page in view); x / y are measured from the top left of the page (see pages.list for its size).',
    parameters: _schema({
      'text': _string('What the box says. Markdown works.'),
      'page': {'type': 'integer', 'description': 'The page number, from 1.'},
      'x': {'type': 'number', 'description': 'Distance from the left edge of the page.'},
      'y': {'type': 'number', 'description': 'Distance from the top edge of the page.'},
      'width': {'type': 'number', 'description': 'Width of the box (default 260).'},
    }, required: ['text']),
    permission: ExtensionPermission.noteWrite,
    describe: (args) => AgentAction(args['page'] == null ? tr('Place a text box') : tr('Place a text box on page {n}', {'n': _page(args, 'page')}), _text(args, 'text', max: 20000, lone: true)),
    run: (api, args) async {
      final id = await api.addTextBox(_text(args, 'text', max: 20000, lone: true), page: _int(args, 'page'), x: _num(args, 'x'), y: _num(args, 'y'), width: _num(args, 'width'));
      return 'Done: the text box has the id $id.';
    },
  ),
  AgentTool(
    name: 'textBoxes.move',
    usage: 'textBoxes.move {"id", "page"?, "x"?, "y"?, "width"?} : moves a text box (by the id textBoxes.list gave) to another place or page, or gives it another width.',
    parameters: _schema({
      'id': _string('The id of the text box.'),
      'page': {'type': 'integer', 'description': 'The page number, from 1.'},
      'x': {'type': 'number', 'description': 'Distance from the left edge of the page.'},
      'y': {'type': 'number', 'description': 'Distance from the top edge of the page.'},
      'width': {'type': 'number', 'description': 'Width of the box.'},
    }, required: ['id']),
    permission: ExtensionPermission.noteWrite,
    describe: (args) => AgentAction(tr('Move the text box {id}', {'id': _text(args, 'id', max: 200)}), _placement(args)),
    run: (api, args) async {
      await api.moveTextBox(_text(args, 'id', max: 200), page: _int(args, 'page'), x: _num(args, 'x'), y: _num(args, 'y'), width: _num(args, 'width'));
      return 'Done: the text box was moved.';
    },
  ),
  AgentTool(
    name: 'textBoxes.delete',
    usage: 'textBoxes.delete {"id"} : removes a text box (by the id textBoxes.list gave) with its text.',
    parameters: _schema({'id': _string('The id of the text box.')}, required: ['id']),
    permission: ExtensionPermission.noteWrite,
    describe: (args) => AgentAction(tr('Delete the text box {id}', {'id': _text(args, 'id', max: 200, lone: true)})),
    run: (api, args) async {
      await api.deleteTextBox(_text(args, 'id', max: 200, lone: true));
      return 'Done: the text box was deleted.';
    },
  ),
  AgentTool(
    name: 'images.list',
    usage: 'images.list {} : the pictures on the pages (id, page, position and size in page units).',
    describe: (args) => AgentAction(tr('Look at the pictures')),
    run: (api, args) async {
      final images = await api.images();
      if (images.isEmpty) return 'There are no pictures.';
      return images.map((m) => '- id ${m['id']}: page ${m['page']} at ${m['x']}, ${m['y']}, ${m['width']} x ${m['height']}').join('\n');
    },
  ),
  AgentTool(
    name: 'images.move',
    usage: 'images.move {"id", "page"?, "x"?, "y"?, "width"?} : moves a picture (by the id images.list gave) to another place or page, or resizes it ("width"; the height follows).',
    parameters: _schema({
      'id': _string('The id of the picture.'),
      'page': {'type': 'integer', 'description': 'The page number, from 1.'},
      'x': {'type': 'number', 'description': 'Distance from the left edge of the page.'},
      'y': {'type': 'number', 'description': 'Distance from the top edge of the page.'},
      'width': {'type': 'number', 'description': 'New width; the height follows.'},
    }, required: ['id']),
    permission: ExtensionPermission.noteWrite,
    describe: (args) => AgentAction(tr('Move the picture {id}', {'id': _text(args, 'id', max: 200)}), _placement(args)),
    run: (api, args) async {
      await api.moveImage(_text(args, 'id', max: 200), page: _int(args, 'page'), x: _num(args, 'x'), y: _num(args, 'y'), width: _num(args, 'width'));
      return 'Done: the picture was moved.';
    },
  ),
  AgentTool(
    name: 'images.delete',
    usage: 'images.delete {"id"} : removes a picture from the page (by the id images.list gave).',
    parameters: _schema({'id': _string('The id of the picture.')}, required: ['id']),
    permission: ExtensionPermission.noteWrite,
    describe: (args) => AgentAction(tr('Delete the picture {id}', {'id': _text(args, 'id', max: 200, lone: true)})),
    run: (api, args) async {
      await api.deleteImage(_text(args, 'id', max: 200, lone: true));
      return 'Done: the picture was deleted.';
    },
  ),
  AgentTool(
    name: 'draw.shape',
    usage: 'draw.shape {"type", "x", "y", "width", "height", "x2", "y2", "page"?, "color"?, "lineWidth"?, "fill"?, "dash"?} : draws a shape on a page. "type": rectangle, ellipse, triangle, diamond '
        '(box at x, y with width, height) or line, arrow (from x, y to x2, y2). Positions are measured from the top left of the page (see pages.list for its size). "color" / "fill" like #1a2b3c, "dash" solid, dashed or dotted.',
    parameters: _schema({
      'type': _string('The shape.', values: shapeTypes),
      'x': {'type': 'number', 'description': 'Left of the box, or where a line starts.'},
      'y': {'type': 'number', 'description': 'Top of the box, or where a line starts.'},
      'width': {'type': 'number', 'description': 'Width of the box (not for line and arrow).'},
      'height': {'type': 'number', 'description': 'Height of the box (not for line and arrow).'},
      'x2': {'type': 'number', 'description': 'Where a line or arrow ends.'},
      'y2': {'type': 'number', 'description': 'Where a line or arrow ends.'},
      'page': {'type': 'integer', 'description': 'The page number, from 1 (default: the page in view).'},
      'color': _string('The colour of the line, like #1a2b3c.'),
      'lineWidth': {'type': 'number', 'description': 'Thickness of the line.'},
      'fill': _string('Fill colour of a closed shape, like #ffeb3b.'),
      'dash': _string('Line style.', values: ['solid', 'dashed', 'dotted']),
    }, required: ['type', 'x', 'y']),
    permission: ExtensionPermission.drawPage,
    describe: (args) {
      final lines = shapeStrokes(args); // (checks it)
      parseDrawnStrokes(lines, color: const Color(0xFF000000), width: 2);
      return AgentAction(args['page'] == null ? tr('Draw a {shape}', {'shape': '${args['type']}'}) : tr('Draw a {shape} on page {n}', {'shape': '${args['type']}', 'n': _page(args, 'page')}));
    },
    run: (api, args) async {
      await api.drawStrokes(shapeStrokes(args), page: _int(args, 'page'));
      return 'Done: the ${args['type']} was drawn.';
    },
  ),
  AgentTool(
    name: 'draw.strokes',
    usage: 'draw.strokes {"strokes", "page"?} : draws lines on a page: "strokes" is a list of {"points": [[x, y], ...], "color"?, "width"?, "fill"?, "dash"?}. Use draw.shape for plain shapes; this is for anything else (graphs, curves, drawings).',
    parameters: _schema({
      'strokes': {
        'type': 'array',
        'description': 'The lines.',
        'items': _schema({
          'points': {'type': 'array', 'items': {'type': 'array', 'items': {'type': 'number'}}, 'description': 'Points as [x, y] pairs, at least two.'},
          'color': _string('Like #1a2b3c.'),
          'width': {'type': 'number', 'description': 'Thickness.'},
          'fill': _string('Fill colour, like #ffeb3b.'),
          'dash': _string('Line style.', values: ['solid', 'dashed', 'dotted']),
        }, required: ['points']),
      },
      'page': {'type': 'integer', 'description': 'The page number, from 1 (default: the page in view).'},
    }, required: ['strokes']),
    permission: ExtensionPermission.drawPage,
    describe: (args) {
      final lines = _strokeList(args);
      return AgentAction(args['page'] == null ? tr('Draw {n} lines', {'n': lines.length}) : tr('Draw {n} lines on page {page}', {'n': lines.length, 'page': _page(args, 'page')}));
    },
    run: (api, args) async {
      final n = await api.drawStrokes(_strokeList(args), page: _int(args, 'page'));
      return 'Done: $n lines were drawn.';
    },
  ),
  AgentTool(
    name: 'tasks.list',
    usage: 'tasks.list {"done"?} : the user\'s tasks (id, title, due day, done); "done": false gives only the open ones, true only the finished ones.',
    parameters: _schema({'done': _flag('false: only open tasks, true: only finished ones. Default: all.')}),
    permission: ExtensionPermission.tasksManage,
    describe: (args) => AgentAction(tr('Look at your tasks')),
    run: (api, args) async {
      final tasks = await api.listTasks(done: args['done'] is bool ? args['done'] as bool : null);
      if (tasks.isEmpty) return 'There are no such tasks.';
      return tasks.map((t) => '- id ${t['id']}: "${t['title']}"${t['due'] == null ? '' : ', due ${t['due']}'}${t['done'] == true ? ' (done)' : ''}').join('\n');
    },
  ),
  AgentTool(
    name: 'study.list',
    usage: 'study.list {} : the user\'s study plans for exams (id, name, exam day, how much is learned, the next sessions, whether the plan needs a look).',
    parameters: _schema({}),
    permission: ExtensionPermission.tasksManage,
    describe: (args) => AgentAction(tr('Look at your study plans')),
    run: (api, args) async {
      final plans = await api.listStudyPlans();
      if (plans.isEmpty) return 'There are no study plans.';
      return plans.map((p) => '- id ${p['id']}: "${p['name']}", exam ${p['exam']}, ${p['learned']}% learned${(p['next'] as List).isEmpty ? '' : ', next: ${(p['next'] as List).join('; ')}'}${p['needsALook'] == true ? ' (needs a look)' : ''}').join('\n');
    },
  ),
  AgentTool(
    name: 'study.replan',
    usage: 'study.replan {"id", "exam"?} : plans the sessions of a study plan again from what is done and the calendar, and updates its calendar events and to-dos; the id is from study.list. "exam" is the day of the exam when it is another one now (like 2026-12-24).',
    parameters: _schema({'id': _string('The id of the study plan.'), 'exam': _string('The new day of the exam, like 2026-12-24. Only when it changed.')}, required: ['id']),
    permission: ExtensionPermission.tasksManage,
    describe: (args) => AgentAction(tr('Plan the sessions of a study plan again, and update its calendar events and to-dos')),
    run: (api, args) async => await api.replanStudyPlan(_text(args, 'id', max: 200), exam: '${args['exam'] ?? ''}'.trim().isEmpty ? null : '${args['exam']}'.trim()),
  ),
  AgentTool(
    name: 'tasks.complete',
    usage: 'tasks.complete {"id", "done"?} : ticks a task off by the id tasks.list gave; "done": false opens it again.',
    parameters: _schema({'id': _string('The id of the task.'), 'done': _flag('false opens the task again. Default: true.')}, required: ['id']),
    permission: ExtensionPermission.tasksManage,
    describe: (args) => AgentAction(args['done'] == false ? tr('Open the task {id} again', {'id': _text(args, 'id', max: 200, lone: true)}) : tr('Tick off the task {id}', {'id': _text(args, 'id', max: 200, lone: true)})),
    run: (api, args) async {
      await api.completeTask(_text(args, 'id', max: 200, lone: true), done: args['done'] != false);
      return 'Done: the task was changed.';
    },
  ),
  AgentTool(
    name: 'tasks.update',
    usage: 'tasks.update {"id", "title"?, "due"?} : changes a task: its title and / or its day (like 2026-12-24; an empty "due" takes the day away).',
    parameters: _schema({'id': _string('The id of the task.'), 'title': _string('The new title.'), 'due': _string('The new day, like 2026-12-24; empty: no day.')}, required: ['id']),
    permission: ExtensionPermission.tasksManage,
    describe: (args) {
      final due = args['due'];
      if (due != null && (due is! String || due.isNotEmpty && !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(due))) throw ExtensionError('"due" has to be a day like 2026-12-24.');
      final title = args['title'];
      if (title == null && due == null) throw ExtensionError('Say a "title" or a "due" day.');
      if (title != null && (title is! String || title.trim().isEmpty)) throw ExtensionError('"title" has to be text.');
      return AgentAction(tr('Change the task {id}', {'id': _text(args, 'id', max: 200, lone: true)}), [if (title != null) tr('Title: {t}', {'t': title as String}), if (due != null) due == '' ? tr('No day') : tr('Due: {d}', {'d': due as String})].join('\n'));
    },
    run: (api, args) async {
      final due = args['due'];
      await api.updateTask(_text(args, 'id', max: 200), title: args['title'] as String?, due: due == '' ? null : due as String?, setDue: due != null);
      return 'Done: the task was changed.';
    },
  ),
  AgentTool(
    name: 'tasks.remove',
    usage: 'tasks.remove {"id"} : deletes a task by the id tasks.list gave.',
    parameters: _schema({'id': _string('The id of the task.')}, required: ['id']),
    permission: ExtensionPermission.tasksManage,
    describe: (args) => AgentAction(tr('Delete the task {id}', {'id': _text(args, 'id', max: 200, lone: true)})),
    run: (api, args) async {
      await api.removeTask(_text(args, 'id', max: 200, lone: true));
      return 'Done: the task was deleted.';
    },
  ),
  AgentTool(
    name: 'clipboard.write',
    usage: 'clipboard.write {"text"} : puts text on the clipboard.',
    parameters: _schema({'text': _string('The text.')}, required: ['text']),
    permission: ExtensionPermission.clipboard,
    describe: (args) => AgentAction(tr('Put text on the clipboard'), _text(args, 'text', lone: true)),
    run: (api, args) async {
      await api.copy(_text(args, 'text', lone: true));
      return 'Done: the text is on the clipboard.';
    },
  ),
];

/// What the assistant beside a note may do without asking when the person's own message asked for a change (see asksForChange): change
/// the open note, where the note's undo takes it back, keep flashcards and make a new note. Everything else asks: the trash, other notes,
/// folders and tags, tasks, reminders, the calendar, the clipboard and the tools of extensions. When the model asked to edit of its own
/// accord ([startEditing]), everything that changes asks. This is for the assistant only: extensions and agents from outside have their
/// own rules.
const agentFreeInNote = {
  'note.insertText', 'note.arrange', 'note.moveText', 'note.replaceText', 'note.deleteText', 'note.undo', 'note.format', 'note.setTitle', 'note.resolveChanges', //
  'pages.add', 'pages.delete', 'pages.move', 'pages.setup', 'textBoxes.add', 'textBoxes.move', 'textBoxes.delete', //
  'images.move', 'images.delete', 'draw.shape', 'draw.strokes', ...agentFreeAnywhere,
};

/// Those of them that need no open note: all there is in a conversation about all notes.
const agentFreeAnywhere = {'cards.add', 'notes.create'};

/// What the model calls, while it only answers, to be given the tools that change something: the turn starts again with them, and
/// every change is asked about.
final startEditing = AgentTool(
  name: 'note.startEditing',
  usage: 'note.startEditing {} : $startEditingDoes',
  parameters: const {'type': 'object', 'properties': <String, Object?>{}},
  describe: (args) => AgentAction(tr('Look at more tools')),
  run: (api, args) async => '',
);

/// What a step changed in the open note, in a word and the words it is about.
enum StepChangeKind { reworded, added, removed, formatted, moved }

class StepChange {
  final StepChangeKind kind;
  final String words;
  const StepChange(this.kind, this.words);
}

/// What the call of tool [name] with [args] changes in the open note; null for one that changes nothing there.
StepChange? stepChange(String name, Map<String, Object?> args) {
  String said(Object? v) => v is List ? v.join(' ') : (v is String ? v : '');
  String words(Object? v) {
    final line = said(v).replaceAll(RegExp(r'\s+'), ' ').trim();
    return line.length > 80 ? '${line.substring(0, 80)}...' : line;
  }

  // (a model may give the one text of a call under another name, see [_text])
  Object? text(String key) => args[key] ?? (args.length == 1 ? args.values.single : null);
  String page() => tr('page {n}', {'n': '${args['page'] ?? args['at'] ?? ''}'});
  return switch (name) {
    'note.insertText' => StepChange(StepChangeKind.added, words(text('text'))),
    'note.deleteText' => StepChange(StepChangeKind.removed, words(text('text'))),
    'note.arrange' || 'note.moveText' => StepChange(StepChangeKind.moved, words(text('text'))),
    'note.replaceText' => said(args['replacement']).isEmpty ? StepChange(StepChangeKind.removed, words(args['find'])) : StepChange(StepChangeKind.reworded, words(args['replacement'])),
    'note.format' => StepChange(StepChangeKind.formatted, switch (said(args['target']).toLowerCase()) { 'all' => tr('The whole note'), 'selection' => tr('The selection'), _ => words(args['target']) }),
    'note.setTitle' => StepChange(StepChangeKind.reworded, words(text('title'))),
    'note.resolveChanges' => StepChange(StepChangeKind.reworded, tr('Tracked changes')),
    'pages.add' => StepChange(StepChangeKind.added, args['at'] == null ? tr('A page') : page()),
    'pages.delete' => StepChange(StepChangeKind.removed, page()),
    'pages.move' => StepChange(StepChangeKind.moved, page()),
    'pages.setup' => StepChange(StepChangeKind.formatted, tr('The paper')),
    'textBoxes.add' => StepChange(StepChangeKind.added, words(text('text'))),
    'textBoxes.move' => StepChange(StepChangeKind.moved, tr('A text box')),
    'textBoxes.delete' => StepChange(StepChangeKind.removed, tr('A text box')),
    'images.move' => StepChange(StepChangeKind.moved, tr('A picture')),
    'images.delete' => StepChange(StepChangeKind.removed, tr('A picture')),
    'draw.shape' || 'draw.strokes' => StepChange(StepChangeKind.added, tr('A drawing')),
    _ => null,
  };
}

/// What the person is asked for a permission.
String agentQuestion(ExtensionPermission permission) => switch (permission) {
      ExtensionPermission.noteWrite => tr('The assistant asks to change this note.'),
      ExtensionPermission.tasks => tr('The assistant asks to add to your calendar.'),
      ExtensionPermission.clipboard => tr('The assistant asks to use your clipboard.'),
      ExtensionPermission.notesReadAll => tr('The assistant asks to look through your other notes.'),
      ExtensionPermission.notesManage => tr('The assistant asks to create notes or file notes (folders, tags).'),
      ExtensionPermission.calendarManage => tr('The assistant asks to look at your calendar or add events to it.'),
      ExtensionPermission.remindersManage => tr('The assistant asks to set, look at or remove reminders.'),
      ExtensionPermission.cardsAdd => tr('The assistant asks to make flashcards from this note.'),
      ExtensionPermission.notesDelete => tr('The assistant asks to move notes to the trash or bring them back.'),
      ExtensionPermission.drawPage => tr('The assistant asks to draw on a page of this note.'),
      ExtensionPermission.pagesEdit => tr('The assistant asks to add, delete or move pages of this note.'),
      ExtensionPermission.assistantTool => tr('The assistant asks to run a tool that an extension offers it.'),
      ExtensionPermission.tasksManage => tr('The assistant asks to look at or change your tasks.'),
      _ => tr('The assistant asks for: {what}', {'what': permission.description}),
    };

/// What the assistant works on: the API of the place it is in.
class NoteAgent {
  final ExtensionApi api;
  final List<AgentTool> tools;

  /// Tools that come and go while the app runs (the ones extensions offer); asked for each time they are needed.
  final List<AgentTool> Function()? more;

  /// The tools of the assistant and the ones extensions bring now.
  List<AgentTool> get allTools => [...tools, ...?more?.call()];

  /// The text selected right now, if any.
  final String? Function()? selected;

  /// Copies of the text of the note that a change can be tried on; null: changes cannot be shown beforehand.
  final List<RichInlineTextController> Function()? copies;

  /// Called with what it is about to do before the assistant changes the note, and with what it did after it did, also when that failed (to keep versions).
  final Future<void> Function(String summary)? beforeChange, afterChange;

  NoteAgent({required this.api, List<AgentTool>? tools, this.more, this.selected, this.copies, this.beforeChange, this.afterChange}) : tools = tools ?? agentTools;
}

/// The words of [query] that none of the passages [found] has, the first few: what a search by meaning, or by the other words, leaves open.
List<String> _notIn(String query, List<Map<String, Object?>> found) {
  final all = [for (final n in found) '${n['title']} ${n['name']} ${n['snippet']}'].join(' ').toLowerCase();
  return {
    for (final m in RegExp(r'\p{L}{4,}', unicode: true).allMatches(query.toLowerCase()))
      // (a word may have another ending there)
      if (!all.contains(m[0]!.length > 5 ? m[0]!.substring(0, m[0]!.length - 2) : m[0]!.substring(0, m[0]!.length - 1))) m[0]!,
  }.take(5).toList();
}

/// What to do when a search found nothing that fits. A note in another language shares no word with the question: some titles show which
/// languages there are.
Future<String> _otherWords(ExtensionApi api) async {
  var titles = '';
  try {
    final some = [for (final n in await api.listNotes(limit: 12)) if ('${n['name'] ?? n['title'] ?? ''}'.trim() case final t when t.isNotEmpty) '"${_shortened(t)}"'];
    if (some.isNotEmpty) titles = ' Some of the notes: ${some.join(', ')}.';
  } on ExtensionError {
    // (they cannot be listed there)
  }
  return 'Search once more with the words translated into the other languages the notes are in, then say what you did not find.$titles';
}

enum AgentChoice { once, always, deny }

/// Study material an answer made, kept with the conversation, and whether it was taken back.
class ChatMade {
  final Made made;
  bool undone;

  /// Whether the study sessions it proposed were approved by the person: they are in the plan then, and are not proposed again.
  bool approved;

  /// Why "Undo" did not take it all back.
  String undoRefused = '';

  ChatMade(this.made, {this.undone = false, this.approved = false});

  Map<String, Object?> toJson() => {'m': made.toJson(), if (undone) 'u': true, if (approved) 'a': true};

  static ChatMade? fromJson(Object? j) {
    if (j is! Map) return null;
    final made = Made.fromJson(j['m']);
    return made == null ? null : ChatMade(made, undone: j['u'] == true, approved: j['a'] == true);
  }
}

/// [action] with the name of the thing it is about in place of its id: nobody can say yes to "Delete the task 8f3c...". As it is when the
/// name cannot be found.
Future<AgentAction> namedAction(ExtensionApi api, String tool, Map<String, Object?> args, AgentAction action) async {
  final id = args['id'];
  if (id is! String || id.trim().isEmpty) return action;
  String? of(List<Map<String, Object?>> all, String key) => switch (all.where((e) => e['id'] == id).firstOrNull?[key]) { final v? => '$v', _ => null };
  String? name;
  try {
    switch (tool.split('.').first) {
      case 'notes' || 'pdf':
        name = await api.noteName(id);
      case 'tasks':
        name = of(await api.listTasks(), 'title');
      case 'reminders':
        name = of(await api.listReminders(), 'text');
      case 'study':
        name = of(await api.listStudyPlans(), 'name');
      case 'textBoxes':
        name = of(await api.textBoxes(), 'text');
      case 'images':
        final page = of(await api.images(), 'page');
        return page == null ? action : AgentAction(action.summary.replaceFirst(' $id', tr(' (page {n})', {'n': page})), action.detail);
    }
  } catch (_) {
    // (what it would do is still said)
  }
  final said = name?.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
  if (said.isEmpty) return action;
  final title = '"${_shortened(said)}"';
  return AgentAction(action.summary.contains(id) ? action.summary.replaceFirst(id, title) : '${action.summary}: $title', action.detail);
}

enum AgentStepState { asking, running, done, refused, failed }

/// One thing the assistant does or wants to do, as the conversation shows it.
class AgentStep {
  /// Null for a call that named no tool that exists, or that could not be read.
  final AgentTool? tool;
  final AgentAction action;
  AgentStepState state;

  /// What it would change, to look at while the person is asked.
  AgentPreview? preview;

  /// What came of it, when it did not work out.
  String result = '';

  /// What it needs the person to allow (the tool's permission, or what these arguments need); null: nothing.
  ExtensionPermission? permission;

  /// A line the assistant wrote on the way, next to its calls: part of the work, not of the answer.
  final bool isNote;

  /// Set when the tool is run (it was allowed, or needed no leave).
  bool tried = false;

  /// The arguments of the call.
  Map<String, Object?> args = const {};

  /// What this changes (or would change) in the open note; null for a step that changes nothing there.
  StepChange? get change => tool == null ? null : stepChange(tool!.name, args);

  /// What this step made (see `MakerTool`), with what came of "Undo".
  ChatMade? made;

  /// Asked about because web text was in the conversation: the card offers to allow it once, or not.
  bool afterWeb = false;

  /// Why it asks, when foreign text is the reason (see `foreignTextReason`); empty: it is not.
  String foreign = '';

  /// Steps that are asked about on one card share this.
  Object? together;

  /// For a note the step made: its id, what it was like then (to tell whether it was changed since), and what came of "Undo".
  String? madeNote;
  Object? madeStamp;
  bool undone = false;
  String undoRefused = '';

  /// Whether this step only reads or says something: nothing is changed by it.
  bool get reads => isNote || (tool?.onlyReads ?? false);

  AgentStep(this.tool, this.action, this.state, [this.permission]) : isNote = false;

  AgentStep.note(String words)
      : tool = null,
        action = AgentAction(words),
        state = AgentStepState.done,
        isNote = true;
}

/// A call the assistant wrote in its answer; [error] when it could not be read.
class AgentCall {
  final String name;
  final Map<String, Object?> args;
  final String? error;

  /// For a call a service sent: the id its answer goes back under.
  final String id;
  const AgentCall(this.name, this.args, {this.id = '', this.error});
  const AgentCall.broken(String this.error)
      : name = '',
        args = const {},
        id = '';
}

/// The JSON object that starts at [from] in [text], without what follows it; null when it does not end.
String? _objectAt(String text, int from) {
  var depth = 0;
  var quoted = false;
  for (var i = from; i < text.length; i++) {
    final c = text[i];
    if (quoted) {
      if (c == '\\') {
        i++;
      } else if (c == '"') {
        quoted = false;
      }
    } else if (c == '"') {
      quoted = true;
    } else if (c == '{') {
      depth++;
    } else if (c == '}' && --depth == 0) {
      return text.substring(from, i + 1);
    }
  }
  return null;
}

/// [json] with the line breaks and tabs that sit inside its strings written as escapes: models write a long text with real line
/// breaks in it, which JSON does not allow.
String _escapedControls(String json) {
  final out = StringBuffer();
  var quoted = false;
  for (var i = 0; i < json.length; i++) {
    final c = json[i];
    if (quoted && c == '\\' && i + 1 < json.length) {
      out..write(c)..write(json[++i]);
      continue;
    }
    if (c == '"') quoted = !quoted;
    if (quoted && c == '\n') {
      out.write('\\n');
    } else if (quoted && c == '\r') {
      out.write('\\r');
    } else if (quoted && c == '\t') {
      out.write('\\t');
    } else {
      out.write(c);
    }
  }
  return out.toString();
}

AgentCall? _callIn(String json) {
  Object? value;
  try {
    value = jsonDecode(json);
  } catch (_) {
    try {
      value = jsonDecode(_escapedControls(json));
    } catch (_) {
      return null;
    }
  }
  if (value is! Map || value['name'] is! String) return null;
  // (the arguments are sometimes written beside the name instead of inside "args")
  final args = value['args'] ?? value['arguments'] ?? value['parameters'] ?? {for (final e in value.entries) if (e.key != 'name') e.key: e.value};
  if (args is! Map) return null;
  return AgentCall(value['name'] as String, args.cast<String, Object?>());
}

final _toolTag = RegExp(r'<tool(?:_call)?>');

/// The calls in what the model wrote: in `<tool>` tags (models often write `<tool_call>` by habit), or, for one that forgets them, a
/// reply that is nothing but such a call, in a code block or not.
List<AgentCall> parseToolCalls(String reply) {
  final calls = <AgentCall>[];
  for (final tag in _toolTag.allMatches(reply)) {
    final from = reply.indexOf('{', tag.end);
    final json = from < 0 ? null : _objectAt(reply, from);
    final call = json == null ? null : _callIn(json);
    calls.add(call ?? const AgentCall.broken('The tool call could not be read: write one JSON object with "name" and "args".'));
  }
  if (calls.isNotEmpty) return calls;
  final plain = reply.trim().replaceFirst(RegExp(r'^```\w*\s*'), '').replaceFirst(RegExp(r'\s*```$'), '');
  if (!plain.startsWith('{')) return const [];
  final call = _objectAt(plain, 0) == plain ? _callIn(plain) : null;
  return call == null ? const [] : [call];
}

/// What the person sees of what the model is writing: not the calls.
String visibleAnswer(String reply) {
  final at = reply.indexOf('<tool');
  return (at < 0 ? reply : reply.substring(0, at)).trim();
}

/// What the written document understands: what a person types (or the bar writes) and the assistant may write too.
const documentSyntax = 'What the written document understands (Markdown): # headings (## to ######); **bold**, *italic*, ~~strike~~, ==highlight==, `code`, ^raised^, ~lowered~; '
    '- bullets (nest by two spaces), 1. numbers, - [ ] tasks, > quotes; --- a rule; tables written | a | b | with a |---|---| line under the header; '
    r'$x^2$ and $$display$$ formulas; [text](https://...) links, [text](note:ID) links to a note; footnotes [^1] with a line [^1]: the text; '
    r'[toc] a table of contents; \pagebreak on a line of its own; a paragraph may start with {align=center indent=1 spacing=1.5}. '
    'Lines of their own set up the document: [header]: text and [footer]: Page {page} of {pages} (also {title} and {date}) for the top and bottom of every page; '
    '[columns]: 2; [style-body]: font=Serif size=12 color=#222222 and [style-h1] to [style-h6] (the same) for how a kind of paragraph looks. '
    'Captions: "Figure: what it shows {#fig:cat}" or "Table: ..." (numbered), and {@fig:cat} anywhere refers to one (or to a heading marked {#id}). '
    'Comments: {==the text==}{>>what the comment says<<}. Suggested changes, to be accepted or rejected by the user: {--text to take out--}{++text to put in++}; '
    'use them instead of replacing when the user wants suggestions. Citations: [@smith2020, p. 42] and [bibliography] where the list goes. '
    'Font, size, colour and underline are not Markdown: use note.format.';

/// The tools the assistant has at hand from the start; the others come in [agentToolGroups], told about only by name until the model
/// asks for a group (a small model reads a long list of tools slowly and picks worse from it; a service is paid by the token).
const agentCoreTools = {
  'work.check', 'note.get', 'note.pages', 'note.find', 'note.insertText', 'note.arrange', 'note.moveText', 'note.replaceText', 'note.deleteText', 'note.undo', 'note.setTitle', //
  'notes.search', 'notes.read', 'notes.concept', 'tasks.add',
};

/// The other tools, by group: what the group is for, and the names in it.
const agentToolGroups = <String, (String, List<String>)>{
  'format': ('how text of the note looks: bold, colour, highlight, font, size, headings, alignment, spacing, copying a formatting', ['note.format', 'note.inspect']),
  'study': ('study material and learning: flashcards, quizzes, practice exams, summaries and study guides as notes of their own, weak places, study sessions, whole jobs of several steps', [
    'cards.make', 'quiz.make', 'exam.make', 'note.make', 'study.weak', 'study.propose', 'job.plan', //
  ]),
  'pdf': ('the PDF or slides of a note, page by page', ['pdf.read', 'pdf.search']),
  'library': ('the user\'s notes and folders: list, create, write into a note that is not open, move, tag, favorite, trash, restore', [
    'notes.list', 'notes.create', 'notes.addText', 'notes.replaceText', 'notes.move', 'notes.tag', 'notes.favorite', 'notes.trash', 'notes.restore', 'note.addTags', 'note.moveToFolder', //
    'folders.list', 'folders.create', 'folders.rename',
  ]),
  'layout': ('the pages of this note and what is on them: pages, paper, text boxes, pictures, drawn shapes and strokes, tracked changes', [
    'pages.list', 'pages.add', 'pages.delete', 'pages.move', 'pages.setup', 'textBoxes.list', 'textBoxes.add', 'textBoxes.move', 'textBoxes.delete', //
    'images.list', 'images.move', 'images.delete', 'draw.shape', 'draw.strokes', 'note.resolveChanges',
  ]),
  'planner': ('the user\'s tasks, reminders, calendar and flashcards, and the clipboard', [
    'tasks.list', 'tasks.complete', 'tasks.update', 'tasks.remove', 'study.list', 'study.replan', 'reminders.add', 'reminders.list', 'reminders.update', 'reminders.remove', //
    'calendar.events', 'calendar.addEvent', 'cards.add', 'clipboard.write',
  ]),
};

/// Groups whose tools are few or short in a turn that only answers: there they are at hand.
const agentGroupsWhenReading = {'format', 'study', 'pdf'};

/// The group tool [name] is in; null for one of [agentCoreTools] (or one that is in no group: it is always at hand).
String? agentGroupOf(String name) => agentToolGroups.entries.where((e) => e.value.$2.contains(name)).firstOrNull?.key;

/// What the model is told about the groups it has not asked for yet.
String agentMoreTools(Set<String> open, {Set<String>? only}) {
  final closed = [
    for (final e in agentToolGroups.entries)
      if (!open.contains(e.key))
        if ([for (final n in e.value.$2) if (only == null || only.contains(n)) n] case final names when names.isNotEmpty) '- ${e.key}: ${AiText.changed('group.${e.key}') ?? e.value.$1} (${names.join(', ')})',
  ];
  if (closed.isEmpty) return '';
  return '${AiTexts.moreTools.fill()}\n${closed.join('\n')}';
}

/// The standing instructions of the assistant when it may act. [more] is [agentMoreTools].
String agentSystem(List<AgentTool> tools, {String more = '', bool canViewImages = false}) => [
      AiTexts.agentRole.fill(),
      AiTexts.agentCall.fill(),
      AiTexts.documentSyntaxText.text,
      AiTexts.agentHowTo.fill({'view': canViewImages ? ' ${AiTexts.agentView.fill()}' : ''}),
      AiTexts.agentRules.fill(),
      'Tools:\n${tools.map((t) => '- ${t.usage}').join('\n')}',
      if (more.isNotEmpty) more,
    ].join('\n\n');

/// The standing instructions when the service takes the tools with the request: nothing about how to write a call.
String agentSystemNative({String more = '', bool canViewImages = false}) => [
      AiTexts.agentRoleNative.fill(),
      AiTexts.agentAnswer.fill(),
      AiTexts.documentSyntaxText.text,
      AiTexts.agentHowTo.fill({'view': canViewImages ? ' ${AiTexts.agentView.fill()}' : ''}),
      AiTexts.agentRules.fill(),
      if (more.isNotEmpty) more,
    ].join('\n\n');

/// The standing instructions when the assistant only answers but may read more of the note than it was given: [system] is what the
/// assistant is told anyway (the user's prompt). [textTools] lists the tools when the calls are written as text. With [allNotes] it
/// answers from all of the user's notes, not from one.
String askSystem(String system, {List<AgentTool>? textTools, bool allNotes = false, bool prefilled = true, bool canViewImages = false, bool mayStart = false}) => [
      system,
      if (allNotes && !prefilled)
        AiTexts.askAllSearch.fill({'advice': AiTexts.searchAdvice.fill()})
      else if (allNotes)
        AiTexts.askAll.fill({'advice': AiTexts.searchAdvice.fill()})
      else
        AiTexts.askNote.fill({
          'pdf': textTools == null || textTools.any((t) => t.name == 'pdf.read') ? ', ${AiTexts.askNotePdf.fill()}' : '',
          'view': canViewImages ? ', ${AiTexts.askNoteView.fill()}' : '',
        }),
      mayStart ? AiTexts.askMayStart.fill() : AiTexts.askReadOnly.fill(),
      if (textTools != null)
        '${AiTexts.askCall.fill({'example': allNotes ? '{"name":"notes.search","args":{"query":"exam"}}' : '{"name":"note.pages","args":{"from":3}}'})}'
            '\n\nTools:\n${textTools.map((t) => '- ${t.usage}').join('\n')}',
    ].join('\n\n');

/// The first request of a round of work: the passages, what is selected, and what the person said.
String agentRequest(String passages, String request, String? selected) => [
      'Passages of the note:\n${passages.isEmpty ? '(The note has no text.)' : passages}',
      if (selected != null && selected.isNotEmpty) 'Selected by the user:\n$selected',
      'Request: $request',
    ].join('\n\n');

/// What the assistant is told after its calls: what came of each.
String agentResults(List<String> results) => 'Results:\n${results.join('\n')}\n\n${AiTexts.agentNext.fill()}';

/// The tools of the assistant of all notes ("Ask your notes"): no note is open, so none of those that work inside one.
const notesAgentTools = {
  'notes.search', 'notes.read', 'notes.concept', 'notes.list', 'notes.create', 'notes.addText', 'notes.replaceText', 'pdf.read', 'pdf.search', 'tasks.add', //
  'notes.move', 'notes.tag', 'notes.favorite', 'notes.trash', 'notes.restore', 'folders.list', 'folders.create', 'folders.rename',
  'tasks.list', 'tasks.complete', 'tasks.update', 'tasks.remove', 'study.list', 'study.replan', 'reminders.add', 'reminders.list', 'reminders.update', 'reminders.remove',
  'calendar.events', 'calendar.addEvent', 'clipboard.write',
};

/// Of those, the ones at hand from the start; the others come in their groups (see [agentToolGroups]).
const notesAgentCore = {'notes.search', 'notes.read', 'notes.concept', 'notes.list', 'notes.create', 'notes.addText', 'pdf.read', 'pdf.search', 'tasks.add'};

/// The standing instructions of the assistant of all notes when it may act ([tools] when the calls are written as text, [more] is
/// [agentMoreTools]). [hidden]: a note is open beside the conversation that is locked or not one of its sources.
String notesAgentSystem({List<AgentTool>? tools, String more = '', bool prefilled = true, bool hidden = false}) => [
      (hidden ? AiTexts.notesRoleHidden : AiTexts.notesRole).fill({'found': prefilled ? AiTexts.notesGiven.fill() : AiTexts.notesNotGiven.fill({'advice': AiTexts.searchAdvice.fill()})}),
      if (tools != null) AiTexts.notesCall.fill() else AiTexts.agentAnswer.fill(),
      AiTexts.notesRules.fill(),
      if (tools != null) 'Tools:\n${tools.map((t) => '- ${t.usage}').join('\n')}',
      if (more.isNotEmpty) more,
    ].join('\n\n');

/// The first request of a round of work of the assistant of all notes: the passages found, and what the person said.
String notesAgentRequest(String passages, String request) => 'Passages of the notes:\n${passages.isEmpty ? '(No note has anything about this.)' : passages}\n\nRequest: $request';

