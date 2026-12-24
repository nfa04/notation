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

// (\b and \w know no accents: "Übersicht" would have no beginning)
final _broad = RegExp(
    r'(?<!\p{L})(?:summar\p{L}*|overview|everything|all (?:of )?my|all notes|every note|across (?:all|my)|compare|comparison (?:of|between)|differences? between|list (?:all|every)|'
    r'key points|main points|zusammenfass\p{L}*|fass\p{L}*(?!\p{L}).{1,80}(?<!\p{L})zusammen|übersicht|überblick|alle (?:meine|notizen)|vergleich\p{L}*|unterschiede? zwischen|'
    r'résum\p{L}*|tous mes|toutes mes|vue d.ensemble|compare[rz]?|différences? entre|'
    r'resumen|resúme\p{L}*|resumir|resume (?:este|esta|estos|estas|el|la|los|las|mis|todo|todos|todas)|tod[oa]s mis|compara\p{L}*|diferencias? entre|'
    r'riassu\p{L}*|panoramica|tutti i miei|tutte le mie|confronta\p{L}*|differenz[ae] tra)(?!\p{L})',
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

/// The words of a broad question that say what to do and with which notes, not what about.
final _overviewWords = {
  for (final w in rankTerms('summary summaries summarise summarize summarised summarized summarising summarizing sum overview outline brief briefly short shortly long detailed detail please everything '
      'every across list notes note key main point points idea ideas topic topics important course class folder subject semester whole entire complete far learned learnt learn wrote written mention mentions mentioning contain contains '
      'zusammenfassung zusammenfassungen zusammenfassen zusammen fasse fass uberblick ubersicht kurz ausfuhrlich bitte notizen notiz wichtig wichtige wichtigste wichtigsten punkte punkt hauptpunkte '
      'make write create need want like prepare generate provide draft quick quickly simple good '
      'gib mach mache erstell erstelle schreib schreibe brauch brauche mochte dies diese dieser dieses diesen diesem '
      'fais faire ecris cree besoin veux donne donner '
      'resumen resumir haz hazme hacer escribe crea necesito quiero dame este esta curso carpeta apuntes todo todos todas clase breve '
      'riassumi riassunto riassumere fammi scrivi bisogno voglio dammi corso cartella appunti tutto tutti tutte panoramica '
      'kurs vorlesung ordner fach semester ganze ganzen gesamt gesamte gelernt geschrieben thema themen '
      'resume resumer resumez resumes vue ensemble tous toutes tout bref cours dossier matiere points cles idees principales principaux notes'))
    w,
};

/// What the broad question [question] is about: "Summarise my notes on contract law" is about contract law, and "Summarise this
/// course" about nothing in particular (empty): then it is all of the notes looked in.
String overviewSubject(String question) {
  final words = [for (final m in RegExp(r'[\p{L}\p{N}+#]+', unicode: true).allMatches(question)) m[0]!];
  return [
    for (final (i, w) in words.indexed)
      if (rankTerms(w).any((t) => !_overviewWords.contains(t)) || (_numbered.hasMatch(w) && i + 1 < words.length && RegExp(r'^\d').hasMatch(words[i + 1]))) w,
  ].join(' ');
}

/// With a number after it, it is a name ("Vorlesung 7", "topic 3").
final _numbered = RegExp(r'^(?:course|class|semester|topic|kurs|vorlesung|thema|cours|clase|curso|corso)$', caseSensitive: false);

final _comparison = RegExp(r'(?<!\p{L})(?:compare[rz]?|comparison (?:of|between)|vergleich\p{L}*|differences? between|unterschiede? zwischen|différences? entre|compara\p{L}*|diferencias? entre|confronta\p{L}*|differenz[ae] tra)(?!\p{L})(.*)$', caseSensitive: false, unicode: true, dotAll: true);

final _pointsBack = RegExp(r'(?<!\p{L})(?:it|that|them|those|these|davon|darüber|dazu|cela|ça)(?!\p{L})', caseSensitive: false, unicode: true);

/// The query for a broad question: the question itself ("summarise this course" is about the course, not about what was asked before),
/// with the words of [lastQuestion] only when it names nothing and points back ("give me an overview of that").
String broadQuery(String question, String lastQuestion) => overviewSubject(question).isEmpty && _pointsBack.hasMatch(question) ? rewriteQuery(question, lastQuestion) : question.trim();

/// The two sides of a question that compares them ("Compare mitosis with meiosis"), or null: each is searched by itself, or the one
/// the notes say more about takes all the room.
(String, String)? comparedSides(String question) {
  final rest = _comparison.firstMatch(question)?[1];
  if (rest == null) return null;
  final sides = rest.split(RegExp(r'\s+(?:and|with|to|vs\.?|versus|und|mit|et|avec|à|y|con|e)\s+', caseSensitive: false));
  if (sides.length != 2 || sides.any((s) => questionTerms(s).difference(_overviewWords).isEmpty)) return null;
  return (sides[0].trim(), sides[1].trim());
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
