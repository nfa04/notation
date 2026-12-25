/// What the coach says about one page, and how the model is asked for it. The reply is plain lines, which small models manage too.
library;

import '../ai/ai_texts.dart';
import '../ai/ai_prompt.dart';

/// A small question after the page: three or so [options], [answer] the index of the right one, [why] a line about it.
class CoachCheck {
  final String question, why;
  final List<String> options;
  final int answer;
  const CoachCheck(this.question, this.options, this.answer, [this.why = '']);

  Map<String, Object?> toJson() => {'q': question, 'o': options, 'a': answer, 'w': why};

  static CoachCheck? fromJson(Object? j) {
    if (j is! Map) return null;
    final q = j['q'], o = j['o'], a = j['a'];
    if (q is! String || o is! List || a is! int || a < 0 || a >= o.length || o.length < 2) return null;
    return CoachCheck(q, [for (final s in o) '$s'], a, '${j['w'] ?? ''}');
  }
}

/// What the coach has to say about a page.
class CoachLesson {
  final String explanation;

  /// The one thing to remember (empty: none named).
  final String remember;

  /// Words of the page to light up, as the model copied them.
  final List<String> quotes;
  final CoachCheck? check;
  const CoachLesson({required this.explanation, this.remember = '', this.quotes = const [], this.check});

  Map<String, Object?> toJson() => {'e': explanation, if (remember.isNotEmpty) 'r': remember, 'h': quotes, 'c': ?check?.toJson()};

  static CoachLesson? fromJson(Object? j) {
    if (j is! Map || j['e'] is! String) return null;
    final h = j['h'];
    return CoachLesson(
      explanation: j['e'] as String,
      remember: '${j['r'] ?? ''}',
      quotes: [if (h is List) for (final s in h) '$s'],
      check: CoachCheck.fromJson(j['c']),
    );
  }
}

/// How the explanation is asked for again.
enum CoachRetelling { simpler, example }

/// How detailed the coach's explanation of each page should be.
enum CoachDepth { quick, standard, deep }

const _pageChars = 3500, _maxQuotes = 4;

String _cut(String s, int max) => s.length <= max ? s : '${s.substring(0, max)}…';

/// A line for each page that has text, so that the model knows where in the deck it is.
String outlineOf(List<String> pages, {int max = 1200}) {
  final lines = <String>[];
  for (final (i, text) in pages.indexed) {
    final first = text.split('\n').map((l) => l.trim()).firstWhere((l) => l.isNotEmpty, orElse: () => '');
    if (first.isNotEmpty) lines.add('${i + 1}. ${_cut(first, 60)}');
  }
  return _cut(lines.join('\n'), max);
}

/// Whether a page says too little to be taught (a title, a divider, an empty page).
bool isThinPage(String text) => RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(text).length < 8;

AiPrompt lessonPrompt({
  required String pageText,
  required int page,
  String outline = '',
  String previous = '',
  String focusTopic = '',
  CoachDepth depth = CoachDepth.standard,
  List<(int, String)> group = const [],
}) {
  final explain = switch (depth) {
    CoachDepth.quick => AiTexts.coachQuick,
    CoachDepth.standard => AiTexts.coachStandard,
    CoachDepth.deep => AiTexts.coachDeep,
  };
  final focus = focusTopic.trim();
  final role = AiTexts.coachLesson.fill();
  final form = AiTexts.coachLessonFormat.fill({'explain': explain.fill(), 'quotes': '$_maxQuotes'});
  final focusLine = focus.isEmpty ? '' : ' ${AiTexts.coachFocus.fill({'topic': focus})}';
  final system = '$role\n$form$focusLine';
  return AiPrompt(
    system: system,
    user: '${outline.isEmpty ? '' : 'The pages of the deck:\n$outline\n\n'}${previous.isEmpty ? '' : 'The page before taught: $previous\n\n'}'
        // (a group of sparse pages: taught as one, each page told apart)
        '${group.length > 1 ? 'Pages ${group.first.$1 + 1}-${group.last.$1 + 1}:\n${_cut([for (final (p, t) in group) '[Page ${p + 1}]\n$t'].join('\n\n'), _pageChars)}' : 'Page ${page + 1}:\n${_cut(pageText, _pageChars)}'}',
    exact: true,
  );
}

AiPrompt retellPrompt(CoachRetelling how, {required String pageText, required String explanation, String focusTopic = ''}) {
  final focus = focusTopic.trim();
  return AiPrompt(
    system: AiTexts.coachRetell.fill(),
    user: 'The page:\n${_cut(pageText, _pageChars)}\n\nYou explained it so: $explanation\n\n'
        '${(how == CoachRetelling.simpler ? AiTexts.coachSimpler : AiTexts.coachExample).fill()}'
        '${focus.isEmpty ? '' : ' ${AiTexts.coachRetellFocus.fill({'topic': focus})}'}',
  );
}

final _label = RegExp(r'^\s*[*_#>\-\s]*(EXPLAIN|REMEMBER|QUOTE|QUESTION|ANSWER|WHY|[A-D])\s*[*_]*\s*[:)]\s*[*_]*\s*(.*)$', caseSensitive: false);

String _unquoted(String s) {
  var t = s.trim();
  while (t.length >= 2 && '"“„\''.contains(t[0]) && '"”“\''.contains(t[t.length - 1])) {
    t = t.substring(1, t.length - 1).trim();
  }
  return t;
}

/// The lesson in [reply], or null when there is no explanation in it. A check that is not whole is left out; a reply without any
/// label is taken as the explanation.
CoachLesson? parseLesson(String reply) {
  final text = reply.replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').replaceAll(RegExp(r'<think>[\s\S]*$'), '').trim();
  if (text.isEmpty) return null;
  final fields = <String, List<String>>{};
  String? open;
  var labelled = false;
  for (final line in text.split('\n')) {
    final m = _label.firstMatch(line);
    if (m != null) {
      labelled = true;
      open = m[1]!.toUpperCase();
      (fields[open] ??= []).add(m[2]!.trim());
      continue;
    }
    final rest = line.trim();
    if (rest.isEmpty || open == null || rest.startsWith('```')) continue;
    final list = fields[open]!;
    if (open == 'QUOTE') continue;
    list[list.length - 1] = '${list.last} $rest'.trim();
  }
  if (!labelled) return CoachLesson(explanation: text);
  String one(String key) => (fields[key]?.firstOrNull ?? '').trim();
  final explanation = one('EXPLAIN');
  if (explanation.isEmpty) return null;
  final options = <String>[for (final k in const ['A', 'B', 'C', 'D']) if (one(k).isNotEmpty) one(k)];
  final letter = RegExp(r'[A-D]', caseSensitive: false).firstMatch(one('ANSWER'))?[0]?.toUpperCase();
  final answer = letter == null ? -1 : [for (final k in const ['A', 'B', 'C', 'D']) if (one(k).isNotEmpty) k].indexOf(letter);
  final question = one('QUESTION');
  return CoachLesson(
    explanation: explanation,
    remember: one('REMEMBER'),
    quotes: [for (final q in fields['QUOTE'] ?? const <String>[]) if (_unquoted(q).isNotEmpty) _unquoted(q)].take(_maxQuotes).toList(),
    check: question.isEmpty || options.length < 2 || answer < 0 ? null : CoachCheck(question, options, answer, one('WHY')),
  );
}
