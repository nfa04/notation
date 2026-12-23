import 'dart:convert';
import 'dart:ui';

import 'package:crypto/crypto.dart';

import '../ai/flashcards.dart';
import '../data/card_repository.dart';
import '../l10n/language.dart' show tr, trCount;

/// Which blocks of a note look worth a card: what was written as `term: definition`, and formulas set on their own. Plain rules on the
/// text the reader (or the person) already made: no model is started for it.

enum WorthyKind { definition, formula }

/// What a block says that a card can be made of: a [term] and its [text] (the definition), or the left side of a formula ([term]) and the
/// formula as LaTeX ([text]).
class Worthy {
  final WorthyKind kind;
  final String term, text;
  const Worthy(this.kind, this.term, this.text);
}

/// Labels that are followed by a colon and are no term: addresses, times, notes to oneself, the parts of a letter (in the languages of
/// the app). Matched against the whole part before the colon, and against its first word when a number follows it ("Chapter 3").
const _labels = {
  // English
  'address', 'email', 'e-mail', 'mail', 'tel', 'phone', 'fax', 'web', 'website', 'url', 'link', 'date', 'time', 'when', 'where', 'who', 'room', 'location', 'venue', 'office hours',
  'note', 'notes', 'nb', 'ps', 'p.s', 'todo', 'to do', 'to-do', 'hint', 'tip', 'warning', 'important', 'remember', 'example', 'examples', 'e.g', 'eg', 'ex', 'exercise', 'homework', 'deadline', 'due',
  'question', 'answer', 'q', 'a', 'see', 'source', 'sources', 'reference', 'page', 'chapter', 'lecture', 'week', 'slide', 'section', 'part', 'agenda', 'summary', 'result', 'results', 'solution',
  'proof', 'from', 'to', 'subject', 're', 'cc', 'name', 'lecturer', 'professor', 'prof', 'author', 'title', 'topic', 'today', 'next', 'exam',
  // German
  'adresse', 'anschrift', 'datum', 'zeit', 'uhrzeit', 'wann', 'wo', 'wer', 'raum', 'zimmer', 'ort', 'telefon', 'notiz', 'notizen', 'anmerkung', 'hinweis', 'achtung', 'wichtig', 'merke', 'beispiel',
  'bsp', 'z.b', 'übung', 'aufgabe', 'hausaufgabe', 'hausaufgaben', 'abgabe', 'termin', 'frist', 'frage', 'antwort', 'siehe', 'quelle', 'quellen', 'seite', 'kapitel', 'vorlesung', 'woche', 'folie',
  'abschnitt', 'teil', 'zusammenfassung', 'ergebnis', 'lösung', 'beweis', 'von', 'an', 'betreff', 'dozent', 'dozentin', 'autor', 'titel', 'thema', 'heute', 'prüfung', 'klausur',
  // French
  'adresse e-mail', 'courriel', 'heure', 'quand', 'où', 'qui', 'salle', 'lieu', 'téléphone', 'remarque', 'attention', 'exemple', 'exercice', 'devoirs', 'échéance', 'réponse', 'voir', 'chapitre', 'cours', 'semaine', 'diapo',
  'partie', 'résumé', 'résultat', 'preuve', 'de', 'à', 'objet', 'professeur', 'auteur', 'titre', 'sujet', 'aujourd\'hui', 'examen',
  // Spanish
  'dirección', 'correo', 'fecha', 'hora', 'cuándo', 'dónde', 'quién', 'aula', 'sala', 'lugar', 'teléfono', 'nota', 'notas', 'ojo', 'atención', 'ejemplo', 'ejercicio', 'deberes', 'tarea', 'plazo', 'entrega', 'pregunta',
  'respuesta', 'ver', 'fuente', 'página', 'capítulo', 'clase', 'semana', 'diapositiva', 'parte', 'resumen', 'resultado', 'solución', 'prueba', 'para', 'asunto', 'profesor', 'profesora', 'título', 'tema', 'hoy',
  // Italian
  'indirizzo', 'data', 'ora', 'orario', 'quando', 'dove', 'chi', 'stanza', 'luogo', 'telefono', 'appunto', 'attenzione', 'esempio', 'esercizio', 'compiti', 'scadenza', 'consegna', 'domanda', 'risposta',
  'vedi', 'fonte', 'pagina', 'capitolo', 'lezione', 'settimana', 'riassunto', 'risultato', 'soluzione', 'dimostrazione', 'da', 'oggetto', 'docente', 'autore', 'titolo', 'argomento', 'oggi', 'esame',
};

final _listMark = RegExp(r'^(?:(?:[-*+•–·>]|\d{1,2}[.)]|\[[ xX]?\])\s+)+');
final _anchor = RegExp(r'\s\^[A-Za-z0-9-]+$');
final _letter = RegExp(r'\p{L}', unicode: true);
final _word = RegExp(r'\p{L}{2,}', unicode: true);
// (the colon is followed by a space: the colon of a time, a ratio or an address of the web is not; a full-width one needs none)
final _colon = RegExp(r'^([^:：]{2,60}?)\s*(?::(?=\s)|：)\s*(.*)$');

/// The line without what only lays it out: list marks, stars of bold text, the id of a block.
String _plain(String line) => line.trim().replaceFirst(_listMark, '').replaceAll('**', '').replaceAll('__', '').replaceFirst(_anchor, '').trim();

bool _isLabel(String term) {
  final t = term.toLowerCase().replaceAll(RegExp(r'[.\s]+$'), '').replaceAll('’', '\'').trim();
  if (_labels.contains(t)) return true;
  final numbered = RegExp(r'^(.+?)\s*(?:nr\.?|no\.?|#)?\s*\d+(?:\.\d+)*$').firstMatch(t);
  return numbered != null && _labels.contains(numbered[1]!.trim());
}

/// `term: definition` on one line; null when [line] is not: a heading, a label, a time, an address, a ratio, or nothing after the colon.
({String term, String rest})? _definitionLine(String line) {
  if (line.trimLeft().startsWith('#')) return null;
  final m = _colon.firstMatch(_plain(line));
  if (m == null) return null;
  final term = m[1]!.trim(), rest = m[2]!.trim();
  if (rest.isEmpty || !_letter.hasMatch(term) || term.split(RegExp(r'\s+')).length > 6) return null;
  // (a sentence or a time before the colon is no term; neither is an address of the web)
  if (RegExp(r'[!?;=|]|\.\s|\d\s*[.h]\s*\d\d|@|//').hasMatch(term) || _isLabel(term)) return null;
  return (term: term, rest: rest);
}

/// Whether [text] reads as an explanation: words, not a number, a ratio, a time, an address or a link.
bool _explains(String text) {
  if (_word.allMatches(text).length < 3) return false;
  if (RegExp(r'https?://|www\.|[\w.+-]+@[\w-]+\.\w|\b\d{1,2}:\d{2}\b|\b\d{4,5}\s+\p{Lu}\p{Ll}+', unicode: true).hasMatch(text)) return false;
  final marks = text.replaceAll(RegExp(r'\s'), '');
  return RegExp(r'\d').allMatches(marks).length * 3 < marks.length;
}

final _relation = RegExp(r'=|<|>|≤|≥|≈|≡|∝|→|⇒|\\(?:approx|le|leq|ge|geq|equiv|propto|sim|simeq|to|rightarrow|Rightarrow|Leftrightarrow|iff|ne|neq|subset|subseteq)(?![A-Za-z])');

/// The letters that stand for something in [latex]: single letters, Greek ones and the signs of sums, integrals and derivatives. The words
/// of `\text{}` and of the commands count for nothing.
int _symbols(String latex) {
  var rest = latex.replaceAll(RegExp(r'\\(?:text|textrm|mathrm|operatorname|begin|end)\s*\{[^{}]*\}'), ' ');
  final greek = RegExp(r'\\(?:alpha|beta|gamma|delta|epsilon|varepsilon|zeta|eta|theta|vartheta|iota|kappa|lambda|mu|nu|xi|pi|rho|sigma|tau|upsilon|phi|varphi|chi|psi|omega|'
          r'Gamma|Delta|Theta|Lambda|Xi|Pi|Sigma|Phi|Psi|Omega|sum|prod|int|oint|lim|nabla|partial)(?![A-Za-z])')
      .allMatches(rest)
      .length;
  rest = rest.replaceAll(RegExp(r'\\[A-Za-z]+'), ' ');
  return greek + RegExp(r'[A-Za-z]').allMatches(rest).length;
}

/// The first relation of [latex] that is not inside braces (the "=" under a sum sign is not the one the formula states).
RegExpMatch? _statement(String latex) {
  var depth = 0, at = 0;
  for (final m in _relation.allMatches(latex)) {
    for (; at < m.start; at++) {
      if (at > 0 && latex[at - 1] == '\\') continue;
      if (latex[at] == '{') depth++;
      if (latex[at] == '}') depth--;
    }
    if (depth <= 0) return m;
  }
  return null;
}

/// A formula worth a card: something on the left of a relation, and at least two letters in all ("x = 3" is an answer, "2 + 3 = 5" is
/// arithmetic). The term is the left side.
Worthy? worthyFormula(String latex) {
  final t = latex.trim();
  final rel = _statement(t);
  if (rel == null || _symbols(t) < 2) return null;
  final lhs = t.substring(0, rel.start).replaceAll(RegExp(r'\\(?:begin|end)\s*\{[^{}]*\}|&|\\\\'), ' ').trim();
  if (lhs.isEmpty || lhs.length > 80) return null;
  return Worthy(WorthyKind.formula, lhs, t);
}

final _dollars = RegExp(r'\$\$([^$]+)\$\$|\$([^$]+)\$');

/// What the block that says [text] is worth a card for; null: nothing. A block that is nothing but formulas in dollar signs is display
/// maths; a formula inside a sentence is not. Of several lines each "term: definition" counts, a line with no colon goes on the
/// definition before it.
Worthy? worthyText(String text) {
  final t = text.trim();
  if (t.isEmpty) return null;
  if (t.startsWith(r'$') && !t.replaceAll(_dollars, '').contains(RegExp(r'[\p{L}\p{N}$]', unicode: true))) {
    for (final m in _dollars.allMatches(t)) {
      final w = worthyFormula(m[1] ?? m[2]!);
      if (w != null) return w;
    }
    return null;
  }
  final found = <({String term, String rest})>[];
  for (final line in t.split('\n')) {
    if (line.trim().isEmpty) continue;
    final d = _definitionLine(line);
    if (d != null) {
      found.add(d);
    } else if (found.isEmpty) {
      return null; // (it does not begin as a definition: a heading, or running text)
    } else {
      found.last = (term: found.last.term, rest: '${found.last.rest} ${_plain(line)}');
    }
  }
  final explained = [for (final d in found) if (_explains(d.rest)) d];
  if (explained.isEmpty) return null;
  return Worthy(WorthyKind.definition, explained.map((d) => d.term).join(', '), explained.map((d) => d.rest).join('\n'));
}

final _displayLines = RegExp(r'^[ \t]*\$\$([^$]+)\$\$[ \t]*$', multiLine: true);

/// What typed [text] (a text box, a block of the written document) is worth cards for: each line on its own, and each formula set on lines
/// of its own.
List<Worthy> worthyTyped(String text) {
  final out = <Worthy>[];
  final rest = text.replaceAllMapped(_displayLines, (m) {
    final w = worthyFormula(m[1]!);
    if (w != null) out.add(w);
    return '';
  });
  for (final line in rest.split('\n')) {
    final w = worthyText(line);
    if (w != null) out.add(w);
  }
  return out;
}

/// A block of the note that could become a card: where it is, and what it says.
class CardCandidate {
  final Worthy worthy;
  final int page;

  /// For handwriting: where its ink lies and its strokes (the card is a picture of it). Typed blocks have neither.
  final Rect? bounds;
  final List<String> strokeIds;

  /// What the block is told by when its offer is put away: the key of its strokes, or a hash of the typed text.
  final String key;

  CardCandidate(this.worthy, this.page, {this.bounds, this.strokeIds = const [], String? inkKey})
      : key = inkKey != null ? 'ink:$inkKey' : 'text:${_hash('${worthy.term}\n${worthy.text}')}';

  bool get ink => bounds != null && strokeIds.isNotEmpty;

  /// (the term is what stays when the writing of a definition is changed a little: a card put away stays away)
  String? get termKey => worthy.kind == WorthyKind.definition ? 'term:${_hash(worthy.term.toLowerCase())}' : null;

  // (hashes only: nothing of what the note says is kept in the settings)
  static String _hash(String s) => sha1.convert(utf8.encode(s)).toString();

  /// The question of the card.
  String get question => worthy.kind == WorthyKind.definition ? worthy.term : '\$${worthy.term} = \\,?\$';

  /// The card of a typed block: the term (or the left side) asks, the definition (or the formula) answers.
  Flashcard textCard() => Flashcard(question, worthy.kind == WorthyKind.definition ? worthy.text : '\$\$${worthy.text}\$\$', page: page);

  /// The card of handwriting: [picture] of the person's own ink is the answer to the typed question.
  Flashcard inkCard({required String picture, required int width, required int height, required String note, required Rect area}) =>
      RegionCard(picture: picture, width: width, height: height, note: note, page: page, area: [area.left, area.top, area.width, area.height], reverse: true).card(question: question);
}

/// Whether one of [cards] (the cards of the note) is about the block [c] already: a picture of the part of the page it lies in, a card that
/// asks for its term, or a card that answers with its formula. [anchored]: the strokes cards were made from.
bool hasCard(CardCandidate c, List<ReviewCard> cards, {Set<String> anchored = const {}}) {
  if (c.strokeIds.isNotEmpty && c.strokeIds.every(anchored.contains)) return true;
  final term = c.worthy.term.toLowerCase(), formula = '\$\$${c.worthy.text}\$\$';
  for (final card in cards) {
    final front = card.card.front.trim().toLowerCase();
    if (c.worthy.kind == WorthyKind.definition && front == term) return true;
    if (c.worthy.kind == WorthyKind.formula && card.card.back.trim() == formula) return true;
    final b = c.bounds;
    if (b == null) continue;
    final region = RegionCard.of(card.card);
    final a = region?.area;
    if (a == null || a.length < 4 || (region!.page ?? card.card.page) != c.page) continue;
    final shared = Rect.fromLTWH(a[0], a[1], a[2], a[3]).intersect(b.inflate(1));
    final size = b.inflate(1);
    if (shared.width > 0 && shared.height > 0 && shared.width * shared.height >= 0.6 * size.width * size.height) return true;
  }
  return false;
}

/// Those of [candidates] that are offered: without a card, not put away ([away]), and each term once.
List<CardCandidate> worthOffering(Iterable<CardCandidate> candidates, List<ReviewCard> cards, {Set<String> away = const {}, Set<String> anchored = const {}}) {
  final seen = <String>{};
  return [
    for (final c in candidates)
      if (!away.contains(c.key) && !away.contains(c.termKey) && !hasCard(c, cards, anchored: anchored) && seen.add(c.termKey ?? '${c.worthy.term}\n${c.worthy.text}')) c,
  ];
}

/// "4 definitions and 2 formulas look worth a card".
String worthySentence(Iterable<CardCandidate> candidates) {
  final definitions = candidates.where((c) => c.worthy.kind == WorthyKind.definition).length, formulas = candidates.length - definitions;
  final d = trCount(definitions, '1 definition', '{n} definitions'), f = trCount(formulas, '1 formula', '{n} formulas');
  if (definitions > 0 && formulas > 0) return tr('{a} and {b} look worth a card', {'a': d, 'b': f});
  final one = definitions > 0 ? d : f;
  return candidates.length == 1 ? tr('{a} looks worth a card', {'a': one}) : tr('{a} look worth a card', {'a': one});
}
