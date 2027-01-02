part of 'assistant_chat.dart';

/// How much a model has to take for the assistant to do more with it: more rounds with tools, the note first in the conversation,
/// questions to ask next.
const _roomyChars = 20000;

const _nextOpen = '<next>', _nextClose = '</next>';

/// [raw] without the line of questions to ask next at its end (also while only the start of it has come), those questions, and
/// whether anything was taken off.
({String text, List<String> next, bool cut}) _splitNext(String raw) {
  // (some models write the mark of a source in signs of their own)
  raw = plainMarks(raw);
  // (or put each question into tags of its own)
  raw = raw.replaceAll(RegExp(r'</next>\s*\|?\s*<next>'), ' | ');
  var at = raw.lastIndexOf(_nextOpen);
  var close = -1;
  if (at >= 0) {
    close = raw.indexOf(_nextClose, at);
    final rest = raw.substring(at + _nextOpen.length);
    // (an answer that is about such a tag goes on after it, or has it as code)
    final about = close >= 0
        ? raw.substring(close + _nextClose.length).replaceAll(RegExp(r'[`*|.\s]'), '').isNotEmpty
        : (at > 0 && raw[at - 1] == '`' && rest.startsWith('`')) || rest.length > 400 || rest.trim().contains('\n');
    if (about) at = -1;
  }
  if (at < 0) {
    final end = raw.trimRight();
    for (var n = _nextOpen.length - 1; n > 0; n--) {
      if (end.endsWith(_nextOpen.substring(0, n))) return (text: end.substring(0, end.length - n).trimRight(), next: const [], cut: true);
    }
    return (text: raw, next: const [], cut: false);
  }
  var body = raw.substring(at + _nextOpen.length, close < 0 ? raw.length : close);
  if (close < 0) body = body.replaceFirst(RegExp(r'</?n?e?x?t?>?\s*$'), '');
  final next = <String>{
    for (final q in body.split('|'))
      if (q.trim().isNotEmpty && q.trim().length <= 90) q.trim(),
  };
  // (a line that only opened code or bold around the tag goes with it)
  return (text: raw.substring(0, at).replaceFirst(RegExp(r'(\n|^)[`*]+[a-z]*\s*$'), '').trimRight(), next: next.take(3).toList(), cut: true);
}

/// [prompt] with the wish for questions to ask next, among the standing instructions (which stay the same from question to question).
AiPrompt _askingNext(AiPrompt prompt) {
  final system = [prompt.system, AiTexts.nextQuestions.fill()].join('\n\n');
  return AiPrompt(system: system, user: prompt.user, history: prompt.history, exact: prompt.exact, noThinking: prompt.noThinking, images: prompt.images);
}
