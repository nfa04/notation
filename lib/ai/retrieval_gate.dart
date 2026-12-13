/// Whether a message to the assistant needs the notes read at all, and how much of them. Retrieval used to run for every message,
/// so "thanks" or "translate that" pulled in a dozen notes. The rules are words only (no model call), in English, German and French.
library;

import 'document_index.dart';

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
  if (_greeting.hasMatch(q)) return RetrievalNeed.none;
  if (hasAnswer && _onAnswer.hasMatch(q)) return RetrievalNeed.none;
  if (_broad.hasMatch(q)) return RetrievalNeed.broad;
  // with notes named by the person, and nothing in the words that asks to look further, what they named is enough
  if (hasMentions && searchTerms(q).length <= 2) return RetrievalNeed.none;
  return RetrievalNeed.focused;
}
