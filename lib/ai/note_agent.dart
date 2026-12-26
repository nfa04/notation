import 'ai_texts.dart';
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
  change();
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
  'folders.list', 'pages.list', 'textBoxes.list', 'images.list', 'tasks.list', 'study.list', 'study.weak', 'study.propose', 'calendar.events', 'reminders.list', 'tools.more',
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
  return v;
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

/// What can check the handwritten work of the open note ("Check my work").
abstract class WorkCheckApi {
  /// The lines of [page] (from 1; null: the one in view) and whether each is right, as text.
  Future<String> checkWork(int? page);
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
    usage: 'note.insertText {"text", "after"?, "before"?, "at"?} : adds text to the note, by default at the end. "after" / "before" is text copied from the note: '
        'the new text goes on a line of its own after / before the line that has it. "at": "start" puts it at the start. Markdown works (see the document syntax).',
    parameters: _schema({
      'text': _string('The text to add. Markdown works: # headings, **bold**, - lists. Real line breaks are fine.'),
      'after': _string('Text copied from the note: the new text goes on a line of its own after the line that has it.'),
      'before': _string('Text copied from the note: the new text goes on a line of its own before the line that has it.'),
      'at': _string('Where else: the start of the note (the end is the default).', values: ['start', 'end']),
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
      final text = _text(args, 'text', lone: true);
      final after = args['after'], before = args['before'], at = args['at'];
      if ((after is String && after.isNotEmpty) || (before is String && before.isNotEmpty) || at == 'start') {
        await api.insertTextAt(text, after: after is String && after.isNotEmpty ? after : null, before: before is String && before.isNotEmpty ? before : null, atStart: at == 'start');
      } else {
        await api.insertText(text);
      }
      return 'Done: the text was added.';
    },
  ),
  AgentTool(
    name: 'note.replaceText',
    usage: 'note.replaceText {"find", "replacement", "all"?} : replaces text of the note. "find" is copied exactly from the note; "all": true replaces it everywhere.',
    parameters: _schema({
      'find': _string('The text to replace, copied exactly from the note.'),
      'replacement': _string('What to put there instead (empty: delete it).'),
      'all': _flag('Replace it everywhere, not only the first place.'),
    }, required: ['find', 'replacement']),
    preview: (copies, args) => _changed(copies, () => replaceNoteText(copies, _text(args, 'find'), args['replacement'] as String, all: args['all'] == true)),
    permission: ExtensionPermission.noteWrite,
    describe: (args) {
      final find = _text(args, 'find');
      final to = args['replacement'];
      if (to is! String) throw ExtensionError('"replacement" has to be text.');
      return AgentAction(
        to.isEmpty ? tr('Delete "{text}"', {'text': _shortened(find)}) : tr('Replace "{text}"', {'text': _shortened(find)}),
        to.isEmpty ? null : to,
      );
    },
    run: (api, args) async {
      final n = await api.replaceText(_text(args, 'find'), args['replacement'] as String, all: args['all'] == true);
      return 'Done: replaced in $n ${n == 1 ? 'place' : 'places'}.';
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
    run: (api, args) => api.formatText(args),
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
      final found = await api.searchNotes(_text(args, 'query', max: 200, lone: true), limit: limit is num ? limit.toInt().clamp(1, 20) : 6);
      if (found.isEmpty) return 'Nothing in the notes fits this. Try other words, or answer without the notes.';
      // (each passage under its mark, as the answer is to cite it)
      // (a search by the words alone has no pages: the notes, as it always gave them)
      if (found.first['label'] == null) return found.map((n) => '- id ${n['id']}: "${n['title']}" ... ${n['snippet']}').join('\n');
      return found.map((n) => '[${n['name'] ?? n['title']} - ${n['label']}]\n${n['snippet']}\n(note id ${n['id']}, score ${n['score']})').join('\n\n');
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
    usage: 'note.setTitle {"title"} : changes the title of the note.',
    parameters: _schema({'title': _string('The new title.')}, required: ['title']),
    permission: ExtensionPermission.noteWrite,
    describe: (args) => AgentAction(tr('Change the title to "{title}"', {'title': _text(args, 'title', max: 200, lone: true)})),
    run: (api, args) async {
      await api.setTitle(_text(args, 'title', max: 200, lone: true));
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
      return notes.map((n) => '- id ${n['id']}: "${n['title']}"${n['folder'] == null ? '' : ' in "${n['folder']}"'}, ${n['updated']}').join('\n');
    },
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
    usage: 'study.replan {"id"} : plans the sessions of a study plan again from what is done and the calendar, and updates its calendar events and to-dos; the id is from study.list.',
    parameters: _schema({'id': _string('The id of the study plan.')}, required: ['id']),
    permission: ExtensionPermission.tasksManage,
    describe: (args) => AgentAction(tr('Plan the sessions of a study plan again, and update its calendar events and to-dos')),
    run: (api, args) async => await api.replanStudyPlan(_text(args, 'id', max: 200, lone: true)),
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
  'note.insertText', 'note.replaceText', 'note.format', 'note.setTitle', 'note.resolveChanges', //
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

enum AgentChoice { once, always, deny }

/// Study material an answer made, kept with the conversation, and whether it was taken back.
class ChatMade {
  final Made made;
  bool undone;

  /// Why "Undo" did not take it all back.
  String undoRefused = '';

  ChatMade(this.made, {this.undone = false});

  Map<String, Object?> toJson() => {'m': made.toJson(), if (undone) 'u': true};

  static ChatMade? fromJson(Object? j) {
    if (j is! Map) return null;
    final made = Made.fromJson(j['m']);
    return made == null ? null : ChatMade(made, undone: j['u'] == true);
  }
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
  'work.check', 'note.get', 'note.pages', 'note.find', 'note.inspect', 'note.insertText', 'note.replaceText', 'note.format', 'note.setTitle', //
  'pdf.read', 'pdf.search', 'notes.search', 'notes.read', 'tasks.add',
};

/// The other tools, by group: what the group is for, and the names in it.
const agentToolGroups = <String, (String, List<String>)>{
  'library': ('the user\'s notes and folders: list, create, move, tag, favorite, trash, restore', [
    'notes.list', 'notes.create', 'notes.move', 'notes.tag', 'notes.favorite', 'notes.trash', 'notes.restore', 'note.addTags', 'note.moveToFolder', //
    'folders.list', 'folders.create', 'folders.rename',
  ]),
  'layout': ('the pages of this note and what is on them: pages, paper, text boxes, pictures, drawn shapes and strokes, tracked changes', [
    'pages.list', 'pages.add', 'pages.delete', 'pages.move', 'pages.setup', 'textBoxes.list', 'textBoxes.add', 'textBoxes.move', 'textBoxes.delete', //
    'images.list', 'images.move', 'images.delete', 'draw.shape', 'draw.strokes', 'note.resolveChanges',
  ]),
  'planner': ('the user\'s tasks, reminders, calendar and flashcards, and the clipboard', [
    'tasks.list', 'tasks.complete', 'tasks.update', 'tasks.remove', 'study.list', 'study.replan', 'reminders.add', 'reminders.list', 'reminders.remove', //
    'calendar.events', 'calendar.addEvent', 'cards.add', 'clipboard.write',
  ]),
};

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
String askSystem(String system, {List<AgentTool>? textTools, bool allNotes = false, bool prefilled = true, bool canViewImages = false}) => [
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
  'notes.search', 'notes.read', 'notes.list', 'notes.create', 'pdf.read', 'pdf.search', 'tasks.add', //
  'notes.move', 'notes.tag', 'notes.favorite', 'notes.trash', 'notes.restore', 'folders.list', 'folders.create', 'folders.rename',
  'tasks.list', 'tasks.complete', 'tasks.update', 'tasks.remove', 'study.list', 'study.replan', 'reminders.add', 'reminders.list', 'reminders.remove',
  'calendar.events', 'calendar.addEvent', 'clipboard.write',
};

/// Of those, the ones at hand from the start; the others come in their groups (see [agentToolGroups]).
const notesAgentCore = {'notes.search', 'notes.read', 'notes.list', 'notes.create', 'pdf.read', 'pdf.search', 'tasks.add'};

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

