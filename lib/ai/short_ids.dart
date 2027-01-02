import 'ai_prompt.dart';

/// Short names for the ids of notes, tasks and the rest in what a model is given: "id3" for "myd2yu6u-a255fd0951f7456e". Small models copy
/// a long one wrongly (one letter is enough) or take that of the line beside it, and each costs room in every request. Only what goes to
/// the model and what comes back is changed; the app itself knows the real ids.
class ShortIds {
  final _short = <String, String>{}, _long = <String, String>{};

  /// As `newTimedId` makes them, and the UUIDs of older libraries.
  static final _id = RegExp(r'(?<![\w-])(?:[0-9a-z]{8}-[0-9a-f]{16}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})(?![\w-])');
  static final _name = RegExp(r'(?<![\w-])id[1-9]\d{0,4}(?![\w-])');

  /// What is text of the person or of a note, where "id3" means nothing.
  static const _texts = {'text', 'find', 'replacement', 'title', 'query', 'name', 'after', 'before', 'target', 'words', 'front', 'back'};

  String shorten(String text) => text.replaceAllMapped(_id, (m) => _short.putIfAbsent(m[0]!, () {
        final name = 'id${_short.length + 1}';
        _long[name] = m[0]!;
        return name;
      }));

  /// [text] of the model with the real ids.
  String restore(String text) => _long.isEmpty ? text : text.replaceAllMapped(_name, (m) => _long[m[0]] ?? m[0]!);

  /// [answer] without the ids a model wrote beside the names of things: they say nothing to the person.
  static String hide(String answer) => answer
      .replaceAll(RegExp('[ \\t]*[(\\[]\\s*(?:(?:id|ID)s?\\s*[:=]?\\s*)?[`"]?(?:${_id.pattern})[`"]?\\s*[)\\]]'), '')
      .replaceAll(RegExp('(?:,|;|[ \\t]+[-\u2013\u2014])?[ \\t]+(?:id|ID)\\s*[:=]?\\s*[`"]?(?:${_id.pattern})[`"]?'), '');

  AiPrompt prompt(AiPrompt p) => AiPrompt(
        system: shorten(p.system),
        history: [
          for (final t in p.history)
            AiTurn(t.fromUser, shorten(t.text), images: t.images, resultOf: t.resultOf, calls: [for (final c in t.calls) AiToolCall(c.id, c.name, _each(c.args, shorten), error: c.error, extra: c.extra)]),
        ],
        user: shorten(p.user),
        exact: p.exact,
        images: p.images,
      );

  /// The arguments of a call, with the real ids.
  Map<String, Object?> args(Map<String, Object?> args) => _long.isEmpty ? args : _each(args, (s) => _long[s.trim()] ?? s);

  Map<String, Object?> _each(Map<String, Object?> args, String Function(String) change) => {
        for (final e in args.entries) e.key: _texts.contains(e.key) ? e.value : _value(e.value, change),
      };

  Object? _value(Object? v, String Function(String) change) => switch (v) {
        String s => change(s),
        List l => [for (final x in l) _value(x, change)],
        _ => v,
      };
}
