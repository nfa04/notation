/// Whether a message to the assistant needs the notes read at all, and how much of them. Retrieval used to run for every message,
/// so "thanks" or "translate that" pulled in a dozen notes. The rules are words only (no model call), in English, German and French.
library;

import 'document_index.dart';
import 'rank_terms.dart';

/// How much of the notes a message needs.
enum RetrievalNeed {
  /// Nothing: a greeting, thanks, or work on the answer just given ("shorter", "translate that").
  none,

  /// Something in particular: a few passages that fit it.
  focused,

  /// A broad question (a summary, an overview, "all my notes on ..."): more notes and passages.
  broad,
}

final _greeting = RegExp(
    r'^\s*(?:hi|hello|hey|thanks?|thank you|thx|ok(?:ay)?|cool|great|nice|good|perfect|got it|i see|yes|no|yep|nope|bye|'
    r'hallo|hoi|servus|danke(?: schön)?|dank dir|okay|gut|super|toll|alles klar|verstanden|ja|nein|tschüss|'
    r'salut|bonjour|merci|d.accord|parfait|oui|non)\b[\s!.,:;)(-]*$',
    caseSensitive: false,
    unicode: true);

/// Work on the answer just given: nothing in the notes is asked for.
final _onAnswer = RegExp(
    r'^\s*(?:please\s+|bitte\s+|can you\s+|could you\s+|kannst du\s+)?'
    r'(?:translate|shorten|shorter|rephrase|reword|rewrite|simplify|summari[sz]e (?:that|this|it|your answer)|continue|go on|'
    r'make (?:it|that|this) (?:shorter|longer|simpler|clearer|more \w+)|say (?:it|that) again|repeat|explain (?:that|it|this) (?:again|simpler|more)|'
    r'übersetze|übersetz|kürzer|kurz fassen|formuliere|schreib (?:es|das) (?:um|neu)|vereinfache|weiter|mach (?:es|das) (?:kürzer|länger|einfacher)|wiederhole|'
    r'traduis|raccourcis|reformule|simplifie|continue|répète)\b'
    r'(?:\s+(?:that|this|it|that one|das|es|dies|ça|cela|please|bitte|again|noch einmal|to \w+|into \w+|ins? \w+|en \w+))*[\s!.?]*$',
    caseSensitive: false,
    unicode: true);

/// A question about the assistant itself ("what can you do?"): nothing in the notes answers it.
final _about = RegExp(
    r'^\s*(?:what (?:can|could) you (?:do|help (?:me )?with)|what are you|who are you|how do(?:es)? (?:you|this) work|what do you do|how can you help(?: me)?|help|'
    r'was kannst du(?: (?:alles|tun|machen))?|wer bist du|wie funktionierst du|wobei kannst du (?:mir )?helfen|'
    r'que peux-tu faire|qu.est-ce que tu peux faire|qui es-tu)\b[\s!.?]*$',
    caseSensitive: false,
    unicode: true);

final _broad = RegExp(
    r'\b(?:summar\w*|overview|everything|all (?:of )?my|all notes|every note|across (?:all|my)|compare|list (?:all|every)|'
    r'key points|main points|zusammenfass\w*|übersicht|alle (?:meine|notizen)|vergleich\w*|'
    r'résum\w*|tous mes|toutes mes|vue d.ensemble)\b',
    caseSensitive: false,
    unicode: true);

/// What [question] needs of the notes. [hasAnswer]: there is an answer from the assistant it can refer to. [hasMentions]: the person
/// named notes with @, which are given anyway.
RetrievalNeed retrievalNeed(String question, {required bool hasAnswer, bool hasMentions = false}) {
  final q = question.trim();
  if (_greeting.hasMatch(q) || _about.hasMatch(q)) return RetrievalNeed.none;
  if (hasAnswer && _onAnswer.hasMatch(q)) return RetrievalNeed.none;
  if (_broad.hasMatch(q)) return RetrievalNeed.broad;
  // with notes named by the person, and nothing in the words that asks to look further, what they named is enough
  if (hasMentions && searchTerms(q).length <= 2) return RetrievalNeed.none;
  return RetrievalNeed.focused;
}

/// Words that say a question leans on the one before it ("and the second one?", "what about ...", "und dort?", "et pour ...").
final _followUp = RegExp(
    r'(?:^\s*(?:and|und|et|y|also|aber|mais|what about|how about|was ist mit|et pour)\b)|'
    // ("is there", "gibt es" and "das Gesetz" point at nothing before)
    r'\b(?:it|its|this|that|those|these|they|them|(?<!is |are |was |were )there|he|she|the same|the other|er|sie|(?<!gibt )es|das(?=[\s?!.]*$)|dies|dieser|diese|dieses|dort|davon|dazu|darin|'
    r'il|elle|ça|cela|ceux)\b',
    caseSensitive: false,
    unicode: true);

/// The query to search the notes with for [question]. A follow-up that says little on its own (one that is short and leans on "it" /
/// "and" / "what about", or that has no content word) gets the content words of [lastQuestion] added, so "and the deadline?" still finds the
/// subject. No model call. The notes the last answer drew on are not part of the words: see the `prefer` of `NoteKnowledge.retrieve`.
String rewriteQuery(String question, String lastQuestion) {
  final q = question.trim();
  if (lastQuestion.trim().isEmpty) return q;
  final own = rankTerms(q);
  final words = q.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
  final leans = own.isEmpty || (words < 9 && _followUp.hasMatch(q));
  if (!leans) return q;
  final have = own.toSet();
  final extra = <String>[];
  for (final m in RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(lastQuestion)) {
    final w = m[0]!;
    final t = rankTerms(w);
    if (t.isEmpty || !have.add(t.first)) continue;
    extra.add(w);
  }
  return extra.isEmpty ? q : '$q ${extra.join(' ')}';
}
