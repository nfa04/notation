/// Whether what the person typed asks for something to be changed or made (English, German, French, Spanish, Italian). It decides what
/// the assistant may do without asking first (see note_agent.dart), so only the person's own message is ever given to it: never a
/// quoted selection, the text of a note or what a tool said. When in doubt it says no: the assistant can still ask to edit, and then
/// every change needs leave.
library;

/// Whether [request] is the person asking to change or make something.
bool asksForChange(String request) {
  // ("do it", "mach das": that goes on with something, and says nothing of its own)
  if (goesOn(request)) return false;
  for (final clause in _clauses(request)) {
    if (_asks(clause)) return true;
  }
  return false;
}

/// Whether [request] only tells the assistant to go on with what it was at ("yes", "go on", "do it").
bool goesOn(String request) {
  final words = _words(_plain(request));
  if (words.isEmpty || words.length > 5) return false;
  return words.every(_goWords.contains) && words.any(_goStarts.contains);
}

const _goStarts = {
  'yes', 'ok', 'okay', 'sure', 'go', 'continue', 'do', 'proceed', 'carry', 'please', 'ja', 'weiter', 'mach', 'tu', 'genau', 'oui', 'continuez', //
  'vas', 'allez', 'fais', 'si', 'continua', 'sigue', 'adelante', 'hazlo', 'vai', 'fallo',
};
const _goWords = {
  ..._goStarts, 'on', 'ahead', 'it', 'that', 'this', 'with', 'the', 'rest', 'then', 'thanks', 'bitte', 'das', 'so', 'gerne', 'mit', 'dem', //
  'merci', 'le', 'y', 'avec', 'suite', 'por', 'favor', 'con', 'el', 'resto', 'grazie', 'avanti', 'per', 'il', 'all', 'them',
};

/// The message without what it quotes, in small letters without accents.
String _plain(String text) {
  var t = text.toLowerCase();
  t = t.replaceAll(RegExp('“[^”]*”|„[^“”]*[“”]|«[^»]*»|"[^"]*"|`[^`]*`'), ' x ');
  const from = 'äàáâãéèêëíìîïóòôöõúùûüñç';
  const to = 'aaaaaeeeeiiiiooooouuuunc';
  for (var i = 0; i < from.length; i++) {
    t = t.replaceAll(from[i], to[i]);
  }
  return t.replaceAll('ß', 'ss').replaceAll(RegExp('[’\']'), ' ').replaceAll(RegExp('[¿¡]'), ' ');
}

List<String> _words(String text) => [for (final m in RegExp('[a-z0-9]+').allMatches(text)) m[0]!];

/// The parts of the message that can each be a request: its sentences, and what follows "and then", "and add it..." and the like.
Iterable<({List<String> words, bool question})> _clauses(String text) sync* {
  final plain = _plain(text);
  for (final m in RegExp(r'([^.!?;:\n]+)([.!?;:\n]*)').allMatches(plain)) {
    final parts = m[1]!.split(RegExp(
        // ("and then", ", then", and "and <verb> it/them/this/the ..." - a bare "and" also joins two things that are only spoken about)
        r',?\s+(?:and then|then|and also|und dann|dann|et puis|puis|y luego|luego|e poi|poi)\s+|,\s*(?=please\s|bitte\s)|\s+(?:and|und|et|y|e)\s+(?=[a-z]+(?:\s+|-)(?:it|them|this|that|these|es|ihn|sie|le|la|les|them)\b)|\s+(?:and|und|et|y|e)\s+(?=\S+(?:lo|la|los|las)\b)'));
    for (var i = 0; i < parts.length; i++) {
      final words = _words(parts[i]);
      if (words.isNotEmpty) yield (words: words, question: m[2]!.contains('?'));
    }
  }
}

/// What may stand before the verb of a request: politeness and the small words that join sentences.
const _before = [
  'can you', 'could you', 'would you', 'will you', 'can u', 'i want you to', 'i would like you to', 'i d like you to', 'i need you to', 'let s', 'lets', //
  'please', 'pls', 'plz', 'kindly', 'just', 'now', 'then', 'and', 'also', 'ok', 'okay', 'so', 'great', 'thanks', 'thank you', 'hey', 'hi', 'yes', 'no', //
  'kannst du', 'konntest du', 'koenntest du', 'wurdest du', 'wuerdest du', 'konnen sie', 'koennen sie', 'konnten sie', 'wurden sie', 'kannst', //
  'bitte', 'mir', 'mal', 'jetzt', 'nun', 'dann', 'und', 'noch', 'auch', 'ja', 'doch', //
  'peux tu', 'pouvez vous', 'pourrais tu', 'pourriez vous', 'tu peux', 's il te plait', 's il vous plait', 'stp', 'svp', 'maintenant', 'ensuite', 'et', 'puis', 'merci', 'oui', //
  'puedes', 'podrias', 'puede', 'podria', 'por favor', 'porfa', 'ahora', 'luego', 'y', 'tambien', 'si', 'me', //
  'puoi', 'potresti', 'puo', 'per favore', 'per piacere', 'ora', 'adesso', 'poi', 'e', 'anche',
];

const _askingPolitely = {'puedes', 'podrias', 'puede', 'podria', 'puoi', 'potresti', 'puo'};

/// Politeness that makes what follows a request, in the languages that put the verb at the end.
final _polite = RegExp(r'^(?:\w+ )?(?:kannst|konntest|koenntest|wurdest|wuerdest|konnen|koennen|konnten|wurden|bitte)\b|\bbitte\b');

/// Verbs that ask for a change wherever a request starts with them.
const _verbs = {
  // English
  'add', 'append', 'insert', 'write', 'create', 'make', 'fix', 'correct', 'tidy', 'clean', 'rewrite', 'reword', 'rephrase', 'improve', //
  'shorten', 'lengthen', 'delete', 'remove', 'erase', 'replace', 'rename', 'retitle', 'turn', 'convert', 'put', 'move', 'reorder', 'rearrange', //
  'organise', 'organize', 'reorganise', 'reorganize', 'restructure', 'format', 'reformat', 'underline', 'capitalise', 'capitalize', 'italicise', 'italicize', 'indent', //
  'proofread', 'trash', 'schedule', 'simplify', 'condense', 'extend', 'paste', 'highlight', 'bold',
  // German
  'fuge', 'fuege', 'erganze', 'ergaenze', 'schreib', 'schreibe', 'erstelle', 'erstell', 'erzeuge', 'losche', 'loesche', 'entferne', 'ersetze', //
  'korrigiere', 'korrigier', 'verbessere', 'formatiere', 'gliedere', 'sortiere', 'benenne', 'verschiebe', 'zeichne', 'markiere', 'unterstreiche', //
  'wandle', 'uberarbeite', 'ueberarbeite', 'aufraumen', 'aufraeumen', 'raum', 'raume', 'ubernimm', 'uebernimm', 'vereinfache',
  // French
  'ajoute', 'ajoutez', 'corrige', 'corrigez', 'ameliore', 'ameliorez', 'reformule', 'reformulez', 'reecris', 'reecrivez', 'supprime', 'supprimez', //
  'efface', 'enleve', 'enlevez', 'remplace', 'remplacez', 'mets', 'mettez', 'cree', 'creez', 'ecris', 'ecrivez', 'range', 'rangez', 'trie', 'triez', //
  'deplace', 'deplacez', 'renomme', 'renommez', 'raccourcis', 'dessine', 'dessinez', 'transforme', 'transformez', 'convertis', 'modifie', 'modifiez', //
  'insere', 'inserez', 'souligne', 'surligne', 'nettoie', 'nettoyez', 'fais', 'faites', 'organisez', 'changez',
  // Spanish
  'anade', 'agrega', 'arregla', 'mejora', 'reescribe', 'borra', 'elimina', 'quita', 'reemplaza', 'sustituye', 'pon', 'haz', 'crea', //
  'escribe', 'ordena', 'organiza', 'mueve', 'renombra', 'acorta', 'dibuja', 'convierte', 'cambia', 'modifica', 'inserta', 'subraya', 'resalta', //
  'formatea', 'limpia',
  // Italian
  'aggiungi', 'correggi', 'migliora', 'riscrivi', 'cancella', 'rimuovi', 'togli', 'sostituisci', 'metti', 'fai', 'scrivi', 'riordina', 'sposta', //
  'rinomina', 'accorcia', 'disegna', 'trasforma', 'converti', 'inserisci', 'sottolinea', 'evidenzia', 'formatta', 'pulisci',
};

/// Words that are a verb of change only when an object follows ("number the headings"; not "number theory", "a short question").
const _withObject = {
  'change', 'edit', 'update', 'set', 'number', 'sort', 'file', 'tag', 'mark', 'order', 'split', 'merge', 'draw', 'star', //
  'complete', 'finish', 'adjust', 'expand', 'tick', 'andere', 'aendere', 'kurze', 'kuerze', 'ordne', 'lege', 'leg', 'setz', 'setze', 'trage', 'hake', //
  'mach', 'mache', 'fa', 'sistema',
};
const _objects = {
  'the', 'a', 'an', 'this', 'that', 'these', 'those', 'it', 'them', 'all', 'my', 'each', 'every', 'up', 'some', //
  'die', 'den', 'das', 'diese', 'diesen', 'dieses', 'es', 'ihn', 'sie', 'alle', 'meine', 'meinen', 'mein', 'meiner', 'der', 'dem', 'ein', 'eine', 'einen', //
  'daraus', 'hier', //
  'le', 'la', 'les', 'ce', 'cette', 'ces', 'un', 'une', 'mon', 'mes', 'el', 'los', 'las', 'este', 'esta', 'estos', 'estas', 'una', 'mi', 'mis', //
  'il', 'lo', 'i', 'gli', 'questo', 'questa', 'questi', 'queste', 'uno', 'mio', 'mia',
};

/// Infinitives, as German and French requests use them ("kannst du ... korrigieren", "peux-tu corriger").
const _infinitives = {
  'machen', 'hinzufugen', 'hinzufuegen', 'einfugen', 'einfuegen', 'erganzen', 'ergaenzen', 'schreiben', 'erstellen', 'loschen', 'loeschen', //
  'entfernen', 'andern', 'aendern', 'ersetzen', 'korrigieren', 'verbessern', 'formatieren', 'gliedern', 'sortieren', 'ordnen', 'umbenennen', //
  'verschieben', 'kurzen', 'kuerzen', 'zeichnen', 'markieren', 'unterstreichen', 'setzen', 'umwandeln', 'uberarbeiten', 'ueberarbeiten', //
  'aufraumen', 'aufraeumen', 'anlegen', 'eintragen', 'vereinfachen',
  'ajouter', 'corriger', 'ameliorer', 'reformuler', 'reecrire', 'supprimer', 'effacer', 'enlever', 'remplacer', 'mettre', 'creer', 'ecrire', //
  'ranger', 'organiser', 'trier', 'deplacer', 'renommer', 'raccourcir', 'dessiner', 'transformer', 'convertir', 'changer', 'modifier', 'inserer', //
  'souligner', 'surligner', 'formater', 'nettoyer', 'rendre', 'faire', //
  'anadir', 'agregar', 'corregir', 'arreglar', 'mejorar', 'reescribir', 'borrar', 'eliminar', 'quitar', 'reemplazar', 'poner', 'hacer', 'crear', //
  'escribir', 'ordenar', 'organizar', 'mover', 'renombrar', 'acortar', 'dibujar', 'cambiar', 'insertar', 'subrayar', 'resaltar', 'formatear', //
  'aggiungere', 'correggere', 'migliorare', 'riscrivere', 'cancellare', 'rimuovere', 'togliere', 'sostituire', 'mettere', 'fare', 'creare', //
  'scrivere', 'ordinare', 'organizzare', 'spostare', 'rinominare', 'accorciare', 'disegnare', 'trasformare', 'convertire', 'cambiare', //
  'modificare', 'inserire', 'sottolineare', 'evidenziare', 'formattare',
};

/// What a German clause that ends in an infinitive asks about instead of asking for.
const _asking = {
  'wie', 'was', 'warum', 'wieso', 'weshalb', 'wann', 'wo', 'wer', 'welche', 'welcher', 'welches', 'muss', 'soll', 'sollte', 'darf', 'kann', 'ist', 'sind', //
  'erklare', 'erklaren', 'erklaer', 'erklaeren', 'sag', 'sagen', 'zeig', 'zeigen', 'how', 'comment', 'como', 'come', 'explain', 'explique', 'expliquer',
};

bool _asks(({List<String> words, bool question}) clause) {
  var words = clause.words;
  final whole = words.join(' ');
  final polite = _polite.hasMatch(whole);
  var requested = false;
  for (var again = true; again;) {
    again = false;
    for (final b in _before) {
      final n = ' '.allMatches(b).length + 1;
      if (words.length > n && words.take(n).join(' ') == b) {
        words = words.sublist(n);
        again = true;
        requested = requested || n > 1 || _askingPolitely.contains(b);
        break;
      }
    }
  }
  var verb = words.first;
  final next = words.length > 1 ? words[1] : '';
  // ("correct me if I am wrong", "change of basis", "make sense of this", "expand on that", "move on", "put simply", "sort of")
  if (next == 'of' || next == 'sense' || next == 'simply' || next == 'differently' || next == 'me' && verb == 'correct' || next == 'on' && (verb == 'expand' || verb == 'move')) return false;
  if (_verbs.contains(verb)) return true;
  // ("remind me to ..."; "remind me what it was" is a question)
  if (verb == 'remind' && next == 'me' && words.length > 2 && const {'to', 'about'}.contains(words[2])) return true;
  if (_withObject.contains(verb) && _objects.contains(next)) return true;
  // ("añádelo", "correggilo", "hazlo", "ajoute-le")
  final stem = verb.replaceFirst(RegExp(r'(?:melo|selo|los|las|lo|la|li)$'), '');
  if (stem != verb && (_verbs.contains(stem) || const {'haz', 'pon', 'fal', 'met'}.contains(stem))) return true;
  if ((requested || polite) && (_infinitives.contains(verb) || _withObject.contains(verb))) return true;
  // ("Corriger les fautes": French, Spanish and Italian give an order with the infinitive too. A German one ends in n, and is below)
  if (!clause.question && !verb.endsWith('n') && _infinitives.contains(verb) && _objects.contains(next)) return true;
  // German puts the verb last: "die Überschriften fett machen", "kannst du das korrigieren?"
  if (_infinitives.contains(words.last) && !words.any(_asking.contains)) {
    if (requested || polite) return true;
    if (!clause.question && _objects.contains(words.first)) return true;
  }
  return false;
}
