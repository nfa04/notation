/// Whether what the person typed asks for something to be changed or made (English, German, French, Spanish, Italian). It decides what
/// the assistant may do without asking first (see note_agent.dart), so only the person's own message is ever given to it: never a
/// quoted selection, the text of a note or what a tool said. When in doubt it says no: the assistant can still ask to edit, and then
/// every change needs leave.
library;

const _dayWords = r'\d+|tomorrow|tonight|today|later|next|every|(?:mon|tues|wednes|thurs|fri|satur|sun)day|morgen|heute|ubermorgen|uebermorgen|abend|nachher|jeden|montag|dienstag|mittwoch|donnerstag|freitag|samstag|sonntag|demain|ce soir|lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche|manana|hoy|lunes|martes|miercoles|jueves|viernes|sabado|domingo|domani|stasera|oggi|lunedi|martedi|mercoledi|giovedi|venerdi|sabato|domenica';
// ("an hour before": a time that hangs on something said before)
const _hoursBefore = r'(?:hours?|minutes?|days?|weeks?|stunden?|minuten?|tage?|wochen?|heures?|jours?|semaines?|horas?|minutos?|dias?|semanas?|ore|ora|minuti?|giorn[oi]|settiman[ae]) (?:before|earlier|ahead|vorher|zuvor|davor|avant|antes|prima)';
const _studyThings = r'(?:flash ?cards?|cards|quiz\w*|practice exam|mock exam|summary|study plan|karteikarten|lernkarten|karten|probeprufung|zusammenfassung|lernplan|fiches|cartes|resume|examen blanc|tarjetas|fichas|resumen|simulacro|schede|riassunto|simulazione)';

/// Whether [request] wants something of the app beside the text of the note: a reminder, an appointment, pages, folders, study material
/// ("Remind me tomorrow at 8 ...", "Bereite mich auf die Pr\u00fcfung vor"). "Remind me what osmosis is" is a question.
bool asksOfTheApp(String request) {
  // ("I missed the last sessions. Plan them again.": what is asked for may come after what happened)
  final parts = request.split(RegExp(r'(?<=[.!;])\s+(?=\S)|\n+')).where((p) => p.trim().isNotEmpty).toList();
  return parts.length < 2 || request.contains('?') ? _asksOfTheApp(request) : _asksOfTheApp(request) || parts.any(_asksOfTheApp);
}

bool _asksOfTheApp(String request) {
  final said = _words(_plain(request)).join(' ');
  final remind = RegExp(r'\b(?:remind me|erinner\w* mich|rappell?e moi|recuerdame|ricordami|avvisami|avisame|previens moi)\b(.*)|\bmich\b(.*)\berinnern\b').firstMatch(said);
  if (remind != null) {
    final rest = (remind[1] ?? remind[2] ?? '').trim();
    if (RegExp(r'^(?:(?:again|nochmals?|noch|mal|once more|encore|please|bitte|kurz) )*(?:what|how|who|why|when|which|where|whether|if|of(?! (?:it|this|that|them)\b)|was|wie|wer|warum|wann|wo|welche\w*|ob|ce qu\w*|comment|qui|pourquoi|quand|quel\w*|que es|como|quien|por que|cuando|cosa|come|chi|perche|quando|qual\w*)\b').hasMatch(rest)) return false;
    if (RegExp('\\b(?:$_dayWords|$_hoursBefore)\\b|^to \\w|\\b(?:evening|night|day|morning) before\\b|\\b(?:abend|tag|morgen) (?:vorher|davor|zuvor)\\b|\\bvorabend\\b|\\bla veille\\b').hasMatch(rest)) return true;
    // (what stands before it may be for the app all the same: "Push the report back a week and remind me of it.")
    if (remind.start < 12) return false;
  }
  if (request.contains('?')) return false;
  // ("I do not need the milk task any more, delete it.", "Look in my note for what to hand in and make a task of it.")
  if (RegExp(r'[,;:]\s*(?:(?:so|please|just|also|bitte|dann|alors|entonces|quindi) )?(?:delete|remove|cancel|l\u00f6sch\w*|entfern\w*|streich\w*|supprime|enl\u00e8ve|borra|elimina|cancella|annulla|togli)(?:-?(?:lo|la|le|les))?(?: (?:it|them|that|those|this|sie|ihn|es|das|die))?(?: (?:please|bitte))?\W*$', caseSensitive: false).hasMatch(request)) return true;
  if (!RegExp(r'^(?:how|when|why|wie|wann|warum|comment|pourquoi|como|come|perche)\b').hasMatch(said) && RegExp(r'\b(?:and|und|et|y|e) (?:then |dann )?(?:make|create|add|set|mach\w*|erstell\w*|cree|fais|ajoute|crea|anade|haz|aggiungi) (?:me |mir |daraus )?(?:an?|one|eine|einen|une|una|un|\d+) (?:\w+ )?(?:tasks?|reminders?|flash ?cards?|appointment|event|aufgaben?|erinnerung|karteikarten?|termin|tache|rappel|tarea|recordatorio|promemoria|attivita)\b').hasMatch(said)) return true;
  const start = r'^(?:(?:please|bitte|now|jetzt|ok|and|und|et|y|e) )*';
  return RegExp('$start(?:cancel|delete|remove|losch\\w*|streich\\w*|annule\\w*|supprime\\w*|cancela|borra|elimina|annulla|cancella) (?:\\w+ ){0,3}(?:reminders?|alarm|event|appointment|erinnerung|termin|rappel|evenement|recordatorio|cita|evento|promemoria|appuntamento)\\b').hasMatch(said) ||
      RegExp('$start(?:get me ready|prepare me|help me prepare|bereite mich|prepare moi|preparame|preparami) (?:\\w+ ){0,4}(?:exams?|tests?|finals?|midterms?|quiz|prufung\\w*|klausur\\w*|examens?|controle|examen\\w*|esami?|verifica)\\b').hasMatch(said) ||
      RegExp('$start(?:make me|give me|mach\\w* mir|erstell\\w* mir|gib mir|fais moi|fais nous|hazme|creame|fammi|creami) (?:(?!\\b(?:fur|for|about)\\b)\\w+ ){0,4}?$_studyThings\\b').hasMatch(said) && !RegExp(r'\bgive me|gib mir\b').hasMatch(said) ||
      RegExp('$start(?:plan|schedule|plane|planifie|planifica|pianifica) (?:my|the|mein\\w*|die|das|mon|ma|mes|mi|mis|il mio|la mia) (?:\\w+ ){0,2}?(?:learning|studying|study|studies|revision|week|lernen|woche|lernzeit|revisions?|semaine|estudio|semana|studio|settimana)\\b').hasMatch(said) ||
      RegExp('$start(?:plan|schedule|plane|planifie|planifica|pianifica) (?:\\w+ ){0,3}?(?:sessions?|lernzeiten|lerneinheiten|seances|sesiones|sessioni)\\b').hasMatch(said) ||
      RegExp('$start(?:accept|reject|discard|settle|keep|verwirf|verwerfe|nimm|akzeptier\\w*|ubernimm|uebernimm|behalte|lehne?|accepte\\w*|refuse|rejette|garde|acepta|rechaza|descarta|accetta|rifiuta|scarta) (?:(?:all|the|my|every|both|these|those|tracked|suggested|proposed|of|alle|die|diese|meine|samtliche|vorgeschlagenen|verfolgten|toutes|tous|les|ces|todos|los|estos|las|tutte|le|queste|i) )*(?:changes?|edits|suggestions?|insertions|anderungen|aenderungen|vorschlage|modifications?|changements|suggestions|cambios|sugerencias|modifiche|cambiamenti)\\b(?! in mind)').hasMatch(said) ||
      RegExp('$start(?:replan|reschedule|postpone|replanifie|reprogramma|reprograma|pospon|aplaza|reporte|rimanda|ripianifica) (?:the|my|this|that|it|them|le|la|les|mon|ma|mes|el|los|las|mi|mis|il|lo|i|gli|l) ?\\w*').hasMatch(said) ||
      RegExp('$start(?:plan|schedule|plane|planifie|planifica|pianifica) (?:\\w+ ){1,8}?(?:again|anew|neu|nochmals?|de nouveau|a nouveau|de nuevo|otra vez|di nuovo|da capo)\$').hasMatch(said) ||
      RegExp('$start(?:push|move|put) (?:\\w+ ){1,6}?(?:back|forward|out) (?:by|to|until|a|one|two|three|\\d+)\\b').hasMatch(said) ||
      RegExp('$start(?:(?:pin|unpin) (?:this|the|my|it)(?: (?:note|page))?\$|(?:give|gib) (?:the|this|my|der|dieser) (?:note|page|notiz|seite) (?:\\w+ ){0,3}?(?:paper|papier)\\b)').hasMatch(said) ||
      RegExp('$start(?:(?:a|an|one|eine|une|una) )?(?:empty|blank|leere|vide|vacia|vuota) (?:page|seite|pagina)\\b').hasMatch(said) ||
      RegExp('${start}block (?:\\w+ ){1,5}(?:$_dayWords)\\b').hasMatch(said) ||
      RegExp('$start(?:favorisiere?|bookmark|duplicate|duplizier\\w*|star|unstar) (?:this|the|my|diese?\\w*|die|meine) (?:note|page|notiz|seite)\\b').hasMatch(said) ||
      RegExp('$start(?:empty the trash|leere? den papierkorb|vide la corbeille|vacia la papelera|svuota il cestino)\\b').hasMatch(said) ||
      RegExp('$start(?:copy|kopier\\w*|copie|copia) (?:\\w+ ){1,8}(?:clipboard|zwischenablage|presse papiers|portapapeles|appunti)\\b').hasMatch(said) ||
      RegExp('${start}gib (?:der|dieser|meiner) notiz (?:den|die|das|einen|eine) \\w').hasMatch(said) ||
      RegExp('${start}hol\\w* (?:\\w+ ){1,5}(?:zuruck|zurueck|wieder her)\\b').hasMatch(said) ||
      RegExp('${start}mach\\w* seite \\d+ \\w').hasMatch(said) ||
      RegExp('$start(?:(?:a|an|one|eine|une|una) )?(?:new|neue|nouvelle|nueva|nuova) (?:page|seite|pagina)(?: (?:please|bitte|s il te plait|por favor|per favore))?\$').hasMatch(said) ||
      RegExp('${start}note to self\\b').hasMatch(said) ||
      RegExp(r'\b(?:put|add|set) (?:it|that|this|them) (?:on|to) (?:my|the) (?:to ?do|to do|shopping|task) ?list\b|\bsetz\w* (?:\w+ ){1,6}auf (?:meine|die) (?:\w+ ){0,2}liste\b').hasMatch(said) ||
      RegExp('$start(?:summari[sz]e|fasse?) (?:\\w+ ){1,5}(?:in|into) (?:a|einer) (?:new|neuen) (?:note|notiz)\\b').hasMatch(said);
}

/// The words of [request] in small letters without accents or marks, one space between them.
String plainWords(String request) => _words(_plain(request)).join(' ');

/// Whether [request] is the person asking to change or make something.
bool asksForChange(String request) {
  request = mended(request);
  // ("do it", "mach das": that goes on with something, and says nothing of its own)
  if (goesOn(request) || onlyHere(request)) return false;
  if (asksOfTheApp(request)) return true;
  // ("Noch ein Fehler: der Faden dehnt sich.": it goes on with a list of the note. A question, or something said about the chat, does not)
  if (!request.contains('?') &&
      RegExp(r'^\W*(?:(?:and|und|et|y|e|oh|ah|ok) )?(?:one more|another|noch eine?n?|encore une?|une? autre|otr[oa]|un.?altr[oa])\s+(?!(?:question|thing|idea|problem|request|frage|sache|idee|problem|bitte|chose|id\u00e9e|probl\u00e8me|pregunta|cosa|idea|problema|domanda|time|try|mal|versuch)\b)[\p{L}-]+(?: [\p{L}-]+)?\s*:\s*\S', caseSensitive: false, unicode: true).hasMatch(request)) {
    return true;
  }
  // ("Actually call the vacuole line "Vacuole: stores water and salts".")
  if (!request.contains('?') &&
      RegExp(r'^\W*(?:(?:actually|no|oh|ok|well|please|then|and|instead|rather|eigentlich|nein|doch|bitte|dann|und|en fait|non|en realidad|anzi)[, ]+)*(?:call|name|nenne?|appelle|llama|chiama) [^"“„«]{2,60}["“„«]', caseSensitive: false).hasMatch(request)) {
    return true;
  }
  // ("what is a kernel, one line under the dim line": a question whose answer is given a place)
  if (RegExp(r'[,:;]\s*(?:in |as |als |en )?(?:just |only |nur )?(?:one|a|two|1|2|einen?|eine[rm]?|zwei|une?|deux|una?|dos|due)\s+(?:short |kurze[rn]? |courte |breve )?(?:lines?|sentences?|zeilen?|satz|s\u00e4tze|lignes?|phrases?|l\u00edneas?|frases?|righe|riga|frasi?|frase)\s+(?:right |directly |direkt |juste )?(?:under|below|after|above|before|unter|nach|\u00fcber|vor|sous|apr\u00e8s|avant|debajo|despu\u00e9s|bajo|sotto|dopo)\b', caseSensitive: false, unicode: true).hasMatch(request)) {
    return true;
  }
  // ("Group the plants by how often they need water." The same as a question is about the words, and may be answered)
  if (!request.contains('?') && RegExp(r'^(?:(?:please|now|then) )*(?:re)?group (?:the|my|these|those|all) [\w ]{2,60} (?:by|into|under|according to)\b').hasMatch(_words(_plain(request)).join(' '))) return true;
  // ("Mach aus dem, was noch beiliegen muss, Aufgaben.")
  if (!request.contains('?') && RegExp(r'^(?:(?:bitte|jetzt|dann|und) )*(?:mach|mache|forme) (?:\w+ )?aus (?:[\w]+ ){1,20}(?:aufgaben|tabelle|liste|checkliste|unterpunkte|stichpunkte|uberschriften|ueberschriften)$').hasMatch(_words(_plain(request)).join(' '))) return true;
  // ("Answer what is unclear to me, in the note.": after a comma it is where the answer goes, not where the question is)
  if (RegExp(r'^\W*(?:please |bitte )?(?:answer|solve|explain|translate|summari[sz]e|beantworte|l\u00f6se|erkl\u00e4re|\u00fcbersetze|r\u00e9ponds|explique|traduis|responde|explica|traduce|rispondi|spiega|traduci)\b[^?]*,\s*(?:please |bitte )?(?:right |directly |direkt |gleich |directement |directamente |direttamente )?(?:in|into|dans|en|nella) (?:(?:the|my|this|der|die|meiner|meine|la|ma|mi|mia) )?(?:note|notiz|nota)(?:,? (?:please|bitte))?\W*$', caseSensitive: false).hasMatch(request)) return true;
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

/// Whether [request] is a short correction of what was just changed ("shorter please", "no, under Keys", "and the same for joins"). It is
/// only asked right after an answer that changed the note because the person wanted it.
bool correctsChange(String request) {
  if (request.contains('?')) return false;
  final said = _plain(request), words = _words(said);
  // ("sorry, I meant the second title": the change is wanted, elsewhere)
  if (words.isNotEmpty && words.length <= 30 && meansOther(request)) return true;
  if (words.isEmpty || words.length > 14) return false;
  if (rejectsChange(request)) return true;
  // ("those two as well", "die beiden auch")
  if (_asWell.hasMatch(words.join(' '))) return true;
  if (words.any((w) => _asking.contains(w) || _knowing.contains(w))) return false;
  // ("Sorry, B21.", "B21, not B22")
  if (const {'sorry', 'oops', 'ups', 'entschuldigung', 'pardon', 'perdon', 'scusa'}.contains(words.first) && words.length <= 6 && words.any((w) => !_pleasant.contains(w))) return true;
  if (words.length <= 6 && RegExp(r'^(?!(?:i|ich|je|yo|io|we|wir|it|that|this|das)\b)(?:\w+ ){1,3}(?:not|nicht|pas|no|non) \w+').hasMatch(words.join(' '))) return true;
  // ("Wait, Thursday.")
  if (RegExp('^(?:wait|warte|attends|espera|aspetta) (?:(?:at|on|um|am|a|le|el|il|de|lieber|rather|better) )*(?:$_dayWords)\\b').hasMatch(words.join(' '))) return true;
  final at = words.indexWhere((w) => !_pleasant.contains(w));
  return at >= 0 && _corrects.contains(words[at]);
}

final _asWell = RegExp(r'^(?:(?:and|now|und|jetzt|et|y|e) )?(?:(?:this|that|these|those|the) (?:\w+ ){0,3}?(?:as well|too)|(?:die|der|das|den|diese|dieser|dieses|diesen) (?:\w+ ){0,3}?(?:auch|ebenso|ebenfalls)|'
    r'(?:ces|ce|cette|celui|celle|ceux|celles|les) (?:\w+ ){0,3}?aussi|(?:esos|esas|estos|estas|ese|esa|este|esta|los|las) (?:\w+ ){0,3}?tambien|(?:quei|quelle|quello|quella|questi|queste|questo|questa) (?:\w+ ){0,3}?anche|anche (?:quei|quelle|quello|quella|questi|queste|questo|questa)(?: \w+){0,2})(?: please| bitte| stp| svp| por favor| per favore)?$');
const _pleasant = {'sorry', 'entschuldigung', 'pardon', 'desole', 'perdon', 'scusa', 'oh', 'hm', 'hmm', 'ok', 'okay', 'good', 'great', 'nice', 'please', 'a', 'bit', 'much', 'gut', 'schon', 'super', 'bitte', 'etwas', 'viel', 'bien', 'un', 'peu', 'poco', 'mucho', 'molto', 'bene', 'por', 'favor', 'per', 'favore', 'stp', 'svp'};
const _knowing = {'what', 'why', 'who', 'when', 'where', 'which', 'tell', 'mean', 'means', 'thanks', 'thank', 'danke', 'merci', 'gracias', 'grazie', 'pourquoi', 'quoi', 'quel', 'quelle', 'que', 'porque', 'cual', 'perche', 'cosa', 'quale'};
/// Whether [request] asks for lines of a note to be sorted, grouped or given a structure.
bool asksForOrder(String request) => _order.hasMatch(_words(_plain(request)).join(' '));
final _order = RegExp(r'\b(?:(?:in|into|some|more|better|a bit of) (?:\w+ ){0,4}?order(?! to\b)|(?<!\b(?:what|some|a|this|that) )sort(?! of\b)|sorted|reorder|rearrange|organi[sz]e|tidy|(?:group|structure) (?:the|this|these|it|them|my|all)|(?:more|better|some|a) structure|(?:with|add|adding|use) headings|alphabetical(?:ly)?|(?:newest|oldest|latest|earliest|shortest|longest|smallest|largest|biggest|highest|lowest|easiest|hardest) (?:\w+ ){0,2}?first|(?:neueste|alteste|aelteste|kurzeste|kuerzeste|langste|laengste|kleinste|grosste|groesste|hochste|hoechste)[nrs]? (?:\w+ ){0,2}?zuerst|'
    r'ordne|ordnen|ordnung|sortier\w*|gliedere|gliedern|gruppier\w*|strukturier\w*|struktur|aufraumen|aufraeumen|raum\w* .*\bauf|uberschriften|ueberschriften|reihenfolge|alphabetisch|'
    r'trie|triez|trier|ranger|range|rangez|ordonne|organise|structurer|regroupe|regrouper|ordre|'
    r'ordena|ordenar|organiza|agrupa|orden|ordina|ordinare|organizza|raggruppa|ordine)\b');

/// Whether [request] says that something else was meant than what was just done.
bool meansOther(String request) => _other.hasMatch(_words(_plain(request)).join(' '));
final _other = RegExp(r'^(?:no|nein|non)(?: not)? (?:the ones?|those|die (?:von|vom|am|im)|den (?:von|vom|am|im)|das (?:von|vom|am|im)|celles?|celui|ceux|(?:la|las|los|el) de(?:l)?|quell[aeio])\b|'
    r'\b(?:i meant|i mean|meant the|not (?:the|that|this) (?:\w+ )?one|wrong (?:one|line|row|section|paragraph|word|place|heading|title)|ich mein(?:t)?e|meinte ich|gemeint|falsche[nrs]?|je voulais dire|je parlais de|pas (?:le|la|celui|celle)|'
    r'me referia|queria decir|no (?:el|la) (?:primer|segund|otr)\w*|intendevo|volevo dire|non (?:il|la) (?:prim|second|altr)\w*)\b');

/// Whether [request] wants something kept that the last change took away ("No, keep the kilometres, just add the miles beside them").
bool keepsOld(String request) => RegExp(r'^(?:(?:oh|sorry|wait|stop|halt|warte|attends|espera|aspetta) )*(?:no|nein|non|nicht doch|sorry|wait|stop|halt|warte|attends|espera|aspetta) (?:(?:please|bitte|but|aber) )?'
        r'(?:keep|leave|behalte?|lass|lasse|garde|gardez|laisse|laissez|deja|manten|conserva|guarda|tieni|lascia|mantieni) '
        r'(?:the|my|die|den|das|der|meine?n?|les?|la|mes|mon|ma|los|las|el|mis?|il|lo|gli|i) (?!(?:new|neuen?|neues?|nouve\w+|nuev\w+|nuov\w+|rest|reste|resto)\b)\w')
    .hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] names the top of something as the place ("as the first point", "ganz oben").
bool wantsFirst(String request) => RegExp(r'\b(?:first|top|start|beginning|above|before|priority|erste[nrs]?|zuerst|oben|anfang|beginn|vor|premier|premiere|debut|haut|avant|primer|primero|primera|principio|arriba|antes|primo|prima|inizio|alto|sopra)\b').hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] wants what stands there turned into a table or a list ("Turn the first two sentences into a table").
bool turnsInto(String request) => RegExp(r'\b(?:(?:turn|convert|change|transform|make|put) (?:\w+ ){1,8}?(?:into|in) (?:an? )?(?:\w+ )?(?:table|list)|make (?:an? )?(?:\w+ )?(?:table|list) (?:out of|from)|'
        r'mach\w* aus (?:\w+ ){1,12}?(?:tabelle|liste|checkliste|aufgaben)|(?:turn|make|convert) (?:\w+ ){1,8}?(?:into|in to) (?:\w+ )?(?:tasks|checkboxes|to dos|todos)|(?:wandle|wandel|verwandle|forme?) (?:\w+ ){1,8}?in (?:eine )?(?:\w+ )?(?:tabelle|liste)|'
        r'(?:transforme|convertis|mets|change)\w* (?:\w+ ){1,8}?en (?:un |une )?(?:tableau|liste)|(?:convierte|transforma|pasa|pon) (?:\w+ ){1,8}?(?:en|a) (?:una )?(?:tabla|lista)|(?:trasforma|converti|metti) (?:\w+ ){1,8}?in (?:una |un )?(?:tabella|lista|elenco))\b')
    .hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] asks for a section to be deleted, and not only for its heading.
bool deletesSection(String request) {
  final said = _words(_plain(request)).join(' ');
  return RegExp(r'\b(?:delete|remove|get rid of|drop|erase|losch\w*|loesch\w*|entfern\w*|supprim\w*|enlev\w*|elimin\w*|borra\w*|quita\w*|cancell\w*|togli\w*)\b').hasMatch(said) &&
      RegExp(r'\b(?:section|chapter|abschnitt\w*|kapitel\w*|partie|chapitre|seccion|capitulo|sezione|capitolo)\b').hasMatch(said) &&
      !RegExp(r'\b(?:headings?|titles?|only|uberschrift\w*|ueberschrift\w*|titel|nur|titres?|seulement|titulos?|solo|titol[oi]|merge|together|zusammen\w*|ensemble)\b').hasMatch(said);
}

/// Whether [request] wants back what was there before the last change ("put the old title back").
bool wantsBack(String request) => !request.contains('?') && RegExp(r'^(?:(?:no|nein|nee|non|oh|hm|ok|sorry) )*(?:the|my|die|der|das|meine?|la|le|el|il|mi) (?:\w+ ){1,3}(?:was|were|war|waren|etait|etaient|era|eran|erano) (?:much |viel |doch |bien |mucho |molto )?(?:better|nicer|clearer|besser|schoner|klarer|mieux|mejor|meglio)(?: before| vorher| avant| antes| prima)?$').hasMatch(_words(_plain(request)).join(' ')) || RegExp(
        r'\b(?:(?:put|bring|get|want|give me) (?:\w+ ){0,5}?back\b|restore|revert|undo|as it was|like it was|how it was|(?:the|my) (?:old|previous|original) (?:\w+ ){0,2}?(?:back|again)|'
        r'ruckgangig|rueckgaengig|wiederherstell\w*|stell\w* (?:\w+ ){0,5}?wieder her|zuruck|zurueck|(?:den|die|das) alte[nr]? \w+|wie (?:es )?vorher|'
        r'remets|remettre|retablis|retablir|annule|comme avant|(?:l )?ancien(?:ne)? \w+|restaura|deshaz|como antes|(?:el|la) anterior|vuelve a poner|ripristina|annulla|rimetti|come prima)\b')
    .hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] is short and points back to what was just said ("write that down", "more about it").
bool pointsBack(String request) {
  final words = _words(_plain(request));
  return words.length <= 16 && words.any(const {'that', 'this', 'it', 'these', 'those', 'them', 'more', 'one', 'ones', 'second', 'third', 'last', 'das', 'dies', 'dieses', 'es', 'davon', 'daruber', 'darueber', 'dazu', 'mehr', 'ca', 'cela', 'ceci', 'en', 'plus', 'eso', 'esto', 'lo', 'mas', 'questo', 'quello', 'ne', 'piu'}.contains);
}

/// Whether [request] asks for the spelling or the grammar of what is there to be corrected.
bool asksForSpelling(String request) => RegExp(r'\b(?:spellings?|typos?|grammar|misspell\w*|rechtschreib\w*|tippfehler\w*|schreibfehler\w*|grammatik\w*|orthographe|fautes?|ortograf\w*|ortografic\w*|errori di (?:battitura|ortografia)|faltas)\b').hasMatch(_plain(request));

/// Whether [request] wants what was just written in another form: shorter, longer, simpler.
bool asksForOtherForm(String request) => _words(_plain(request)).length <= 16 && RegExp(r'\b(?:shorter|longer|simpler|clearer|friendlier|politer|(?:more|less) (?:friendly|polite|formal|casual|personal)|freundlicher|hoflicher|hoeflicher|formeller|lockerer|plus (?:amical|poli|formel)\w*|mas (?:amable|formal|cordial)|piu (?:gentile|cordiale|formale)|shorten|simplify|less detail|more detail|kurzer|kuerzer|langer|laenger|einfacher|ausfuhrlicher|ausfuehrlicher|plus (?:court|long|simple|clair)\w*|mas (?:cort|larg|breve|sencill|simple|clar)\w*|piu (?:cort|brev|lung|semplic|chiar)\w*)\b').hasMatch(_plain(request));

/// Whether [request] wants one more of what was just given ("Another one please"), and names nothing of the note.
bool wantsAnother(String request) {
  final said = _words(_plain(request));
  return said.length <= 9 &&
      RegExp(r'^(?:(?:and|now|ok|okay|please|und|bitte|et|y|e) )*(?:another|one more|a (?:second|different) one|noch (?:ein\w*|mal eins?)|ein(?:e|en|s)? (?:andere[srn]?|weitere[srn]?)|(?:un|une) autre|encore une?|otr[oa]|un[oa]? mas|un altr[oa]|ancora un[oa]?)\b').hasMatch(said.join(' ')) &&
      !RegExp(r'\b(?:note|notes|notiz\w*|nota|section|heading|title|row|column|line|list|table|page|task|point|bullet|box|abschnitt|titel|uberschrift|ueberschrift|zeile|spalte|liste|tabelle|seite|aufgabe|punkt|stichpunkt|titre|ligne|colonne|tableau|tache|seccion|titulo|fila|linea|lista|tabla|tarea|sezione|titolo|riga|tabella|below|under|after|unter|nach|sous|debajo|sotto)\b').hasMatch(said.join(' '));
}

/// Whether [request] names a place between two others ("a section about momentum between force and energy").
bool namesBetween(String request) => RegExp(r'\b(?:between (?:\w+ ){1,6}?and|zwischen (?:\w+ ){1,6}?und|entre (?:\w+ ){1,6}?(?:et|y)|tra (?:\w+ ){1,6}?e) \w').hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] wants something worked out, for which what the note says is used.
bool asksToCalculate(String request) => RegExp(r'\b(?:calculate|compute|work out|solve|rechne|berechne\w*|ausrechnen|lose|loese|calcule\w*|resous|calcula\w*|resuelve|calcola\w*|risolvi)\b').hasMatch(_plain(request));

/// Whether [request] asks whether something is right.
bool asksToCheck(String request) => RegExp(r'\b(?:check|verify|is (?:\w+ ){1,5}?(?:right|correct|wrong)|are (?:\w+ ){1,5}?(?:right|correct|wrong)|pruf\w*|pruef\w*|kontrollier\w*|stimm(?:t|en)|verifie\w*|revisa|comprueba|controlla|verifica)\b').hasMatch(_plain(request));

/// Whether [request] says that things are the wrong way round.
bool saysMixedUp(String request) => RegExp(r'\b(?:wrong way (?:a)?round|mixed up|swapped|the other way (?:a)?round|back to front|vertauscht|verwechselt|verkehrt herum|umgekehrt|invers\w*|a l envers|al reves|invertid\w*|scambiat\w*|invertit\w*|al contrario)\b').hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] leaves something out of what it asks for ("every line except the first one").
bool namesException(String request) => RegExp(r'\b(?:except|apart from|but not|but the (?:first|last)|ausser|bis auf|nur nicht|sauf|excepte|a part|excepto|salvo|menos (?:el|la)|tranne|eccetto)\b').hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] wants amounts for another number of people, or doubled or halved: all that depends on it changes too.
bool rescales(String request) => RegExp(
      // ("Siamo in 8.", "We are eight people now": that and nothing else)
      r'^(?:(?:ok|now|so|also|jetzt|nun|alors|entonces|allora|adesso) )*(?:we are|we re|there are|there will be|we will be|wir sind|wir werden|es kommen|on est|on sera|nous sommes|nous serons|somos|seremos|siamo|saremo) (?:(?:now|jetzt|nun|zu|in|en|maintenant|ahora|adesso) )*(?:\d{1,3}|two|three|four|five|six|eight|ten|twelve|zwei|drei|vier|funf|sechs|acht|zehn|zwolf|deux|trois|quatre|cinq|huit|dix|dos|tres|cuatro|cinco|seis|ocho|diez|due|tre|quattro|cinque|sei|otto|dieci)(?: (?:people|persons?|guests|of us|personen|leute|gaste|personnes|personas|persone))?(?: (?:now|jetzt|maintenant|ahora|adesso))?$').hasMatch(_words(_plain(request)).join(' ')) ||
    RegExp(
      r'\b(?:for (?:\d+|two|three|four|five|six|eight|ten|twelve) (?:people|persons?|servings|portions|guests)|double (?:the|my|this|it|all|everything)|halve|(?:twice|half) the (?:amounts?|recipe|quantit\w+)|triple (?:the|this|it)|'
      r'fur (?:\d+|zwei|drei|vier|funf|sechs|acht|zehn|zwolf) (?:personen|leute|portionen|gaste)|verdopp\w*|halbier\w*|verdreifach\w*|(?:doppelte|halbe) menge|'
      r'pour (?:\d+|deux|trois|quatre|cinq|six|huit|dix) (?:personnes|portions|gens)|doubl(?:e|er|ez) (?:les|la|le|tout)|divise\w* par deux|'
      r'para (?:\d+|dos|tres|cuatro|cinco|seis|ocho|diez) (?:personas|porciones|raciones)|duplica\w*|reduce a la mitad|'
      r'per (?:\d+|due|tre|quattro|cinque|sei|otto|dieci) (?:persone|porzioni)|raddoppia\w*|dimezza\w*)\b',
    ).hasMatch(_words(_plain(request)).join(' '));

/// Whether [said] begins with a question word or a word like "explain" that was typed in a hurry ("whats", "waht", "explane"), or speaks of
/// a difference between two things.
bool _asksMisspelt(String said) {
  if (RegExp(r'^(?:(?:and|so|ok|hey|und|et|y|e) )*(?:whats|whos|whys|hows|wheres|whens|wats?|wht|wut|expla[a-z]{1,4}|exp[a-z]?lain|pk|pq|xq|q es|kesako)\b|\b(?:diff?[a-z]{4,9}) betw?[a-z]{3,5}\b|\bunterschied\w* (?:zwischen|von)\b').hasMatch(said)) return true;
  final first = said.split(' ').first;
  return first.length > 3 && !const {'wheat', 'wham', 'whey', 'compared', 'comments', 'explains', 'explained'}.contains(first) && const ['what', 'which', 'where', 'when', 'explain', 'describe', 'translate', 'summarize', 'summarise', 'compare', 'warum', 'welche', 'welcher', 'welches', 'erklare', 'erklaere', 'ubersetze', 'pourquoi', 'explique', 'comment', 'explica', 'perche', 'spiega'].any((w) => w[0] == first[0] && _nearly(w, first));
}

const _appWords = ['make', 'create', 'delete', 'remove', 'task', 'tasks', 'remind', 'reminder', 'calendar', 'folder', 'aufgabe', 'aufgaben', 'erinnere', 'erinnerung', 'kalender', 'ordner', 'losche', 'rappelle', 'rappel', 'calendrier', 'dossier', 'tarea', 'recuerdame', 'calendario', 'carpeta', 'attivita', 'promemoria', 'cartella'];
const _ownWords = {'reminded', 'folded', 'remover', 'reminds', 'removes', 'creates', 'deletes', 'tears', 'calendars', 'remainder', 'remainders', 'erinnern', 'erinnert', 'attivata'};

/// [request] with the words for what the app does and has as they are written, where they were typed in a hurry ("mkae a taks"): two
/// letters that changed places, or in a longer word one that is wrong, missing or too many.
String mended(String request) => request.replaceAllMapped(RegExp(r'[A-Za-z\u00c0-\u024f]{4,}'), (m) {
      final word = _plain(m[0]!).trim();
      if (_appWords.contains(word) || _ownWords.contains(word)) return m[0]!;
      for (final right in _appWords) {
        if (word.startsWith(right) || right.startsWith(word) || !_nearly(word, right)) continue;
        final swapped = word.length == right.length && (word.split('')..sort()).join() == (right.split('')..sort()).join();
        if (swapped || right.length > 6 && word[0] == right[0]) return right;
      }
      return m[0]!;
    });

/// Whether [a] and [b] are the same but for one letter: another one, one too many or missing, or two that changed places.
bool _nearly(String a, String b) {
  if (a == b) return true;
  if ((a.length - b.length).abs() > 1) return false;
  var i = 0;
  while (i < a.length && i < b.length && a[i] == b[i]) {
    i++;
  }
  final x = a.substring(i), y = b.substring(i);
  if (x.length == y.length) return x.substring(1) == y.substring(1) || x.length > 1 && x[0] == y[1] && x[1] == y[0] && x.substring(2) == y.substring(2);
  return x.length > y.length ? x.substring(1) == y : y.substring(1) == x;
}

final _doneIsPast = RegExp(r'\bwas (?:done|finished|sent|called|bought|printed|paid)$');

/// Whether [request] is a statement ("Dana joined the club", "I also spent 45 on books") and neither a question nor an order, nor thanks or
/// an opinion: beside a note it is often meant for the note. It only makes the model look whether it is, so what is unclear counts.
bool tellsFact(String request) {
  if (disagrees(request)) return false;
  final said = _words(_plain(request));
  if (request.contains('?') || said.length < 3 || said.length > 25 || asksForChange(request) || meansOther(request) || rejectsChange(request) || asksForOtherForm(request) || wantsAnother(request) || goesOn(request)) return false;
  final all = said.join(' ');
  // ("Da ist ein Beispiel falsch zugeordnet")
  if (RegExp(r'^(?:da|hier|there|here|one|ein|eine|einer|eines|il y a|un|une|hay|una|c)\b.*\b(?:wrong|wrongly|incorrect|mistakes?|errors?|falsch\w*|fehler|faux|fausse|erreurs?|mal|errores|equivocad\w|sbagliat\w|errore|errori)\b').hasMatch(all)) return true;
  if (_asksMisspelt(all)) return false;
  // (what is asked without a question mark, and what is to be answered in the conversation)
  if (RegExp(r'^(?:(?:please|bitte|and|und|now|jetzt|ok|okay|so|then|also|dann|et|y|e) )*(?:'
          r'what|why|who|whose|whom|when|where|which|how|is|are|was|were|do|does|did|can|could|would|will|should|has|have|'
          r'tell|explain|give|show|describe|define|summari[sz]e|compare|list|name|quiz|ask|test|help|check|read|look|find|search|translate|suggest|recommend|let|imagine|calculate|compute|solve|work out|prove|thanks|thank|hello|hi|hey|'
          r'warum|wer|wessen|wem|wen|wann|wo|woher|wohin|wozu|welche[rsnm]?|wie|wieso|weshalb|ist|sind|kann|kannst|konntest|koenntest|hast|hat|gibt|sag|sage|erklar\w*|erklaer\w*|gib|zeig\w*|beschreib\w*|definier\w*|fass|vergleich\w*|nenn\w*|frag\w*|pruf\w*|pruef\w*|hilf|lies|schau|such\w*|ubersetz\w*|uebersetz\w*|rechne|berechne|beweis\w*|danke|hallo|'
          r'pourquoi|qui|quand|quel(?:le)?s?|comment|combien|est ce|peux|dis|explique|donne|montre|decris|resume|aide|cherche|traduis|calcule|merci|bonjour|'
          r'que|quien|cuando|donde|cual|como|cuanto|puedes|di|dime|explica|dame|muestra|describe|resumen?|ayuda|busca|traduce|gracias|hola|'
          r'che|chi|perche|quando|dove|quale|quanto|puoi|dimmi|spiega|dammi|mostra|descrivi|riassumi|aiuta|cerca|traduci|grazie|ciao)\b')
      .hasMatch(all)) {
    return false;
  }
  // ("After greeting you also have to explain what you do": anyone has to, and not the assistant)
  final anyone = RegExp(r'\byou (?:(?:also|then|first|still|always|only) )*(?:have to|need to|must|should)\b').hasMatch(all) && !RegExp(r'\b(?:me|us|answer|stop|assistant)\b').hasMatch(all) ? all.replaceAll(RegExp(r'\byour?\b'), '') : all;
  // (what the person thinks, wants to know or did not understand; and what is said about the assistant)
  return !RegExp(r'\b(?:understand|understood|know|think|guess|like|love|hate|feel|wonder|want to|wish|hope|confused|sure|curious|interested|great|nice|perfect|cool|thanks|thank|you|your|answer|'
          r'verstehe|verstanden|weiss|glaube|denke|mochte|moechte|ich will|will ich|finde|hoffe|sicher|toll|super|perfekt|danke|du|dir|dich|dein\w*|sie|antwort|'
          r'comprends|compris|sais|crois|pense|veux|voudrais|aime|merci|tu|te|ta|ton|vous|reponse|'
          r'entiendo|entendido|creo|quiero|gustaria|gracias|tu|usted|respuesta|capisco|capito|credo|voglio|vorrei|grazie|ti|tuo|tua|risposta)\b')
      .hasMatch(anyone);
}

/// Whether [request] says that something was done, and asks nothing: worth a look at the tasks of the note ([taskReported]).
bool mayReportTask(String request) {
  final said = _words(_plain(request));
  if (request.contains('?') || said.length < 2 || said.length > 25) return false;
  // (something was done, and is not still to do)
  if (!said.any(const {'has', 'have', 'did', 'done', 'is', 'was', 'were', 'finished', 've', 's', 'hat', 'haben', 'habe', 'ist', 'sind', 'erledigt', 'fertig', 'wurde', 'a', 'ai', 'ont', 'est', 'fait', 'ha', 'he', 'han', 'hecho', 'esta', 'ho', 'hanno', 'fatto', 'e'}.contains)) return false;
  if (said.any(const {'still', 'not', 'must', 'need', 'needs', 'should', 'yet', 'never', 'to', 'add', 'why', 'what', 'who', 'when', 'how', 'if', 'noch', 'nicht', 'muss', 'mussen', 'soll', 'warum', 'was', 'wer', 'wann', 'wie', 'wenn', 'pas', 'encore', 'doit', 'todavia', 'aun', 'no', 'debe', 'tiene', 'ancora', 'non', 'deve'}.contains) && !_doneIsPast.hasMatch(said.join(' '))) return false;
  return true;
}

/// The open task of [note] ("- [ ] Kim: call the landlord") that [request], which asks nothing, may say is done; null when there is none.
String? taskReported(String request, String note) {
  if (!mayReportTask(request)) return null;
  final said = _words(_plain(request));
  const small = {'the', 'and', 'for', 'with', 'der', 'die', 'das', 'den', 'dem', 'und', 'mit', 'fur', 'les', 'des', 'une', 'pour', 'los', 'las', 'una', 'por', 'para', 'gli', 'per', 'has', 'hat', 'ist', 'have', 'haben', 'habe'};
  final number = RegExp(r'^\d+$');
  Set<String> of(Iterable<String> words) => {for (final w in words) if ((w.length > 2 || number.hasMatch(w)) && !small.contains(w)) w};
  // ("gekauft" and "kaufen", "printed" and "print")
  bool same(String a, String b) {
    if (a == b) return true;
    final x = a.replaceFirst(RegExp(r'^ge(?=.{4})'), ''), y = b.replaceFirst(RegExp(r'^ge(?=.{4})'), '');
    final least = x.length < y.length ? x.length : y.length;
    var n = 0;
    while (n < least && x[n] == y[n]) {
      n++;
    }
    return n >= 4 && n >= least - 2;
  }

  final words = of(said);
  final open = [for (final m in RegExp(r'^\s*[-*+] \[ \] (.+)$', multiLine: true).allMatches(note)) (line: m[0]!.trim(), words: of(_words(_plain(m[1]!))))];
  // ("Done with 12", when one task has that number)
  final numbered = [for (final t in open) if (words.any((w) => number.hasMatch(w) && t.words.contains(w))) t.line];
  if (numbered.length == 1 && words.length <= 4) return numbered.single;
  ({String task, double share})? best;
  for (final m in RegExp(r'^\s*[-*+] \[ \] (.+)$', multiLine: true).allMatches(note)) {
    final task = of(_words(_plain(m[1]!)));
    final shared = task.where((t) => words.any((w) => same(t, w))).length;
    if (shared == 0 || shared < 2 && task.length > 1 || shared * 2 < task.length) continue;
    final share = shared / task.length;
    if (best == null || share > best.share) best = (task: m[0]!.trim(), share: share);
  }
  return best?.task;
}

/// The line of [note] that was left open for a result ("n = ") which [request] asks to be worked out ("Work out n for the lab"); null: none.
String? openResult(String request, String note) {
  if (!mayFillResult(request)) return null;
  final said = _words(_plain(request)).toSet();
  for (final m in RegExp(r'^[ \t]*(?:[-*+] )?([^\n=:]{1,40}?)[ \t]*[=:][ \t]*(?:\?|\.{3}|\u2026|_{2,})?[ \t]*$', multiLine: true).allMatches(note)) {
    final name = _words(_plain(m[1]!));
    if (name.isNotEmpty && name.every(said.contains) && (m[0]!.contains('=') || name.length > 1 || name.first.length > 3)) return m[0]!.trim();
  }
  return null;
}

/// Whether [request] asks for something to be worked out, so that a look for an open line is worth it ([openResult]).
bool mayFillResult(String request) =>
    request.length < 200 && RegExp(r'^(?:please |bitte |now |jetzt )?(?:work out|calculate|compute|find|determine|berechne|rechne|bestimme|calcule|calculez|determine|calcula|determina|calcola)\b').hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] leaves it to the assistant to find the section ("to the right section", "wo es hingehört").
bool leavesSection(String request) => RegExp(
      r'\b(?:(?:right|correct|fitting|matching|appropriate|proper|suitable|best) (?:section|part|place|heading|spot)|where (?:it|this|that|they) (?:belongs?|fits?)'
      r'|(?:richtigen?|passenden?|passender) (?:abschnitt|stelle|teil|kapitel|uberschrift|ueberschrift)|wo (?:es|das|er|sie) (?:hin)?(?:gehort|gehoert|passt)'
      r'|(?:bonne|section|partie) (?:section|partie|place|appropriee|correspondante)|(?:bon|meilleur) endroit'
      r'|(?:seccion|parte|lugar) (?:correcta|correcto|adecuada|adecuado|apropiada|apropiado)|donde corresponda'
      r'|(?:sezione|parte|posto) (?:giusta|giusto|adatta|adatto|corretta))\b',
    ).hasMatch(_words(_plain(request)).join(' '));

/// The line of [note] that [request] leaves out when it says that all but the first line, or the title, are to be changed; null otherwise.
String? exceptedLine(String request, String note) {
  final said = _words(_plain(request)).join(' ');
  if (!namesException(request) || !RegExp(r'\b(?:lines?|zeilen?|lignes?|lineas?|righe|riga)\b').hasMatch(said)) return null;
  if (!RegExp(r'\b(?:first|title|erste[nrs]?|titel|premiere?|titre|primera?|titulo|prim[ao]|titolo)\b').hasMatch(said)) return null;
  return note.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty && !RegExp(r'^\[[^\]]*\]$|^Title: ').hasMatch(l)).firstOrNull;
}

/// Whether [answer] says that the note was changed ("Note updated.", "I've added the line to the note").
bool saysItChanged(String answer) => RegExp(
        // ("Yes, that is right. I will add “- wages rise” under Causes.")
        r"[.!\n]\s*(?:i['\u2019]ll|i will) (?:now )?(?:add|insert|put|move|delete|remove|replace|correct|change|update) [^?\n]*$|"
        // ("He corregido la fórmula", "La fórmula se ha corregido", "È stato aggiunto alla lista", "La ligne a été ajoutée")
        r"(?:^|[.!:\n]\s*)[^.!:\n]{0,80}(?:^|\s)(?:(?:he|hemos|se ha|se han|ha sido|han sido) (?:corregido|cambiado|añadido|agregado|actualizado|movido|eliminado|borrado|reemplazado|sustituido)[as]?s?|se (?:corrigió|añadió|agregó|actualizó|eliminó|reemplazó)|(?:ho|è stat[oa]|sono stat[ie]) (?:aggiunt|corrett|modificat|spostat|eliminat|cambiat|sostituit)[oaie]|(?:a|ont) été (?:ajout|corrig|modifi|supprim|remplac|déplac)ée?s?)(?![\p{L}])|"
        // ("Die Zeile „...“ wurde durch „...“ ersetzt.")
        r"\b(?:zeile|eintrag|regel|punkt|datum|termin|satz|tabelle|liste)\b[^?]{0,200}\b(?:wurde|ist jetzt|ist nun)\b[^?]{0,200}\b(?:ersetzt|geändert|gelöscht|entfernt|verschoben|hinzugefügt|eingefügt)\b|"
        // ("The list of numbers has been moved to the top of the note.")
        r"\b(?:note|section|list|table|headings?|titles?|lines?|rows?|bullets?|tasks?|sentence|paragraph)\b[^.\n]{0,80}\b(?:has|have) been (?:moved|added|deleted|removed|updated|changed|replaced|corrected|renamed|inserted)\b|"
        // ("Ich f\u00fcge die fehlende Zeile hinzu: ...", "Added to the note: ...")
        r"^\W*ich f\u00fcge [^.\n]{0,120}\b(?:hinzu|ein)\b|^\W*(?:added|written|inserted|put|moved|updated|changed|deleted|removed)\b[^.\n]{0,100}\b(?:in|into|to|from) (?:the|your) (?:note|list|table|section)\b|"
        // ("Homework updated.")
        r"^\W*(?:(?:the|your) )?(?:[\w-]+ ){1,3}(?:updated|corrected|adjusted|aktualisiert|angepasst|korrigiert|ergänzt)[.:!](?:\s|$)|"
        // ("Got it: ...", "Room updated to B21.")
        r"^\W*(?:(?:got it|okay|ok|sure|alright|all right|of course|gerne|klar|alles klar|d['\u2019]accord|bien s\u00fbr|claro|va bene|certo)\W+)?(?:(?:the )?(?:[\w-]+ ){1,4}(?:has been |was |is now )?(?:updated|changed|set|corrected|renamed) to [^.\n]{1,40}\.?$|done\W*$|(?:understood|ok|okay|sure|all right|alright|verstanden|compris|entendido|capito)\W+(?:initiating|starting|making|proceeding|editing|adding|applying)\b|(?:the |your )?note (?:was |is |has been )?(?:now )?(?:updated|changed)|(?:i|i['\u2019]ve|i have)(?: just| now)? (?:added|updated|changed|inserted|put|moved|deleted|removed|replaced|corrected|written|turned|renamed|sorted|swapped|ticked|marked)\b[^.\n]{0,160}\b(?:note|section|list|table|headings?|titles?|lines?|rows?|bullets?|tasks?|entry|entries|calendar|items?|dates?)\b|"
        // (or that it will be: "Ich werde das doppelte Beispiel entfernen.")
        r"(?:i['\u2019]ll|i will|i am going to) (?:now )?(?:add|update|change|insert|put|move|delete|remove|replace|correct|write|edit|rearrange|reorder|swap|sort)\b|(?:ich werde|je vais) [^.\n]{0,120}\b(?:hinzufügen|einfügen|entfernen|löschen|ändern|ergänzen|verschieben|ersetzen|ajouter|supprimer|modifier|déplacer|changer)\b|"
        r"(?:die |deine )?(?:notiz|note) (?:wurde |ist )?(?:jetzt )?(?:aktualisiert|geandert|geändert|ergänzt)|ich habe [^.\n]{0,160}\b(?:notiz|abschnitt|liste|tabelle)\b[^.\n]{0,80}(?:hinzugefügt|eingefügt|geändert|ergänzt|gelöscht|geschrieben)|ich habe [^.\n]{0,160}\b(?:hinzugefügt|eingefügt|ergänzt|gelöscht|entfernt|verschoben|umbenannt|angepasst|eingetragen)\b|j['\u2019]ai (?:ajouté|modifié|changé|supprimé|mis|inséré)\b[^.\n]{0,160}\b(?:note|section|liste|tableau)\b)",
        caseSensitive: false, unicode: true)
    .hasMatch(answer.trim());

/// Whether [request] asks for text to be written or added, and not for what is there to become something else.
bool asksToAdd(String request) {
  final said = _words(_plain(request)).join(' ');
  return RegExp(r'\b(?:write|add|insert|schreib\w*|erganz\w*|ergaenz\w*|fug\w*|ecris|ecrivez|ajoute\w*|escribe|anade|agrega|scrivi|aggiungi)\b').hasMatch(said) &&
      !RegExp(r'\b(?:rewrite|re write|instead|replace\w*|translat\w*|reword\w*|rephras\w*|better|shorter|longer|simpler|clearer|change|correct|fix|again|new version|out|as|anew|differently|statt|stattdessen|ersetz\w*|ubersetz\w*|uebersetz\w*|um|neu|anders|besser|kurzer|kuerzer|als|remplace\w*|traduis\w*|reecris|mieux|comme|reemplaza|traduce|mejor|como|sostituisci|traduci|riscrivi|meglio|come)\b').hasMatch(said);
}

/// Whether putting [to] in the place of the line [from] loses a good part of what it said.
bool wipesLine(String from, String to) {
  Set<String> of(String s) => {for (final w in _words(_plain(s))) if (w.length > 3) w};
  final was = of(from);
  if (from.trim().contains('\n') || was.length < 2 || _words(from).length < 4 || to.trim().isEmpty || RegExp(r'(?:[:=?]|\.\.\.|\u2026)\W*$|\b(?:todo|tbd|xxx)\b', caseSensitive: false).hasMatch(from.trim())) return false;
  return was.intersection(of(to)).length * 3 <= was.length * 2;
}

/// Whether [request] wants for something else what was just done ("and the same for joins").
bool wantsSameFor(String request) => RegExp(r'\b(?:(?:the )?same (?:for|with|to|under|in)|(?:das ?selbe|das gleiche|genauso) (?:fur|fuer|bei|mit|unter|in)|(?:la )?(?:meme chose|pareil) (?:pour|avec|dans)|lo mismo (?:para|con|en)|lo stesso (?:per|con|in))\b').hasMatch(_words(_plain(request)).join(' '));

/// What to say when [request] tells how far one is ("read up to page 27") and the pages that are left to do ([from]: "20 to 34") became
/// those that are done ([to]: "20 to 27").
String restOfRange(String request, String from, String to) {
  final range = RegExp(r'(\d+)\s*(?:-|\u2013|to|bis|a|à|al|until)\s*(\d+)', caseSensitive: false);
  final was = range.firstMatch(from), now = range.firstMatch(to), far = RegExp(r'\b(?:up to|until|till|as far as|bis|jusqu a|hasta|fino a)\b\D{0,16}(\d+)').firstMatch(_words(_plain(request)).join(' '));
  if (was == null || now == null || far == null || !RegExp(r'\b(?:read|done|did|finished|got|solved|gelesen|gemacht|fertig|gelost|geloest|lu|fait|fini|leido|hecho|letto|fatto|finito)\b').hasMatch(_words(_plain(request)).join(' '))) return '';
  final end = int.parse(was[2]!), done = int.parse(far[1]!);
  if (now[2] != far[1] || was[1] != now[1] || done >= end || done < int.parse(was[1]!)) return '';
  return '\n${now[1]} to $done is what the user has done already. What is left to do is ${done + 1} to $end: write that into the line now, before you answer.';
}

/// The lines of [answer] that are not in [note], when the answer is the note written out ("this is how it is now"). Empty when it is not.
List<String> onlyInAnswer(String answer, String note) {
  String bare(String l) => l.toLowerCase().replaceAll(RegExp(r'[^\p{L}\d]+', unicode: true), ' ').trim();
  final heading = RegExp(r'^#{1,6} ');
  final there = {for (final l in note.split('\n')) if (bare(l).isNotEmpty) bare(l)}, titles = {for (final l in note.split('\n')) if (heading.hasMatch(l)) bare(l)};
  final lines = [for (final l in answer.split('\n')) if (bare(l).isNotEmpty && !l.trimLeft().startsWith('```')) l.trim()];
  final from = lines.indexWhere((l) => heading.hasMatch(l) && titles.contains(bare(l)));
  if (from < 0 || lines.where((l) => heading.hasMatch(l) && titles.contains(bare(l))).length < 2) return const [];
  final said = lines.sublist(from), kept = said.where((l) => there.contains(bare(l))).length;
  final other = [for (final l in said) if (!there.contains(bare(l)) && !there.any((t) => t.length > 6 && _nearly(t, bare(l)))) l];
  return kept * 2 < said.length || other.length > 8 ? const [] : other;
}

/// What day it has to be when [request] moves something by weeks ("due a week later") and the line [from] with its day becomes [to]: day and
/// month, when [to] has another one. Null when that is right or cannot be told.
({String was, String now})? wrongShift(String request, String from, String to) {
  final said = _words(_plain(request)).join(' ');
  final by = RegExp(r'\b(a|one|two|three|eine|einer|zwei|drei|une|deux|trois|una|dos|tres|due|tre) (?:week|weeks|woche|wochen|semaines?|semanas?|settimana|settimane)\b').firstMatch(said);
  if (by == null || !RegExp(r'\b(?:later|earlier|spater|spaeter|fruher|frueher|verschoben|plus tard|plus tot|mas tarde|despues|antes|dopo|prima|piu tardi|moved|postponed|pushed|delayed|repousse\w*|avance\w*|aplaza\w*|adelanta\w*|rinviat\w|anticipat\w)\b').hasMatch(said)) return null;
  final back = RegExp(r'\b(?:earlier|fruher|frueher|plus tot|antes|prima|vorverlegt|vorverschoben|avance\w*|adelanta\w*|anticipat\w|brought forward|moved forward)\b').hasMatch(said);
  final weeks = switch (by[1]) { 'two' || 'zwei' || 'deux' || 'dos' || 'due' => 2, 'three' || 'drei' || 'trois' || 'tres' || 'tre' => 3, _ => 1 };
  final a = _dayIn(from), b = _dayIn(to);
  if (a == null || b == null) return null;
  final now = DateTime.utc(a.year, a.month, a.day + (back ? -7 : 7) * weeks);
  return now.day == b.day && now.month == b.month ? null : (was: '${a.day}.${a.month}.', now: '${now.day}.${now.month}.');
}

/// The one day that [line] names, null when there is none or more than one.
DateTime? _dayIn(String line) {
  const months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
  const other = {'mrz': 3, 'mae': 3, 'mai': 5, 'mag': 5, 'okt': 10, 'dez': 12, 'fev': 2, 'avr': 4, 'aou': 8, 'ene': 1, 'abr': 4, 'ago': 8, 'dic': 12, 'gen': 1, 'giu': 6, 'lug': 7, 'set': 9, 'ott': 10};
  final text = _plain(line), found = <DateTime>[];
  final year = int.tryParse(RegExp(r'\b(20\d\d)\b').firstMatch(text)?[1] ?? '') ?? DateTime.now().year;
  void add(String day, String month) {
    final name = month.startsWith('juil') ? 'jul' : month.startsWith('juin') ? 'jun' : month.substring(0, 3);
    final m = months.contains(name) ? months.indexOf(name) + 1 : other[name], d = int.parse(day);
    if (m != null && d >= 1 && d <= 31) found.add(DateTime.utc(year, m, d));
  }

  for (final m in RegExp(r'\b(\d{1,2})(?:st|nd|rd|th)?\.? (?:de |of )?([a-z]{3,10})\b').allMatches(text)) {
    add(m[1]!, m[2]!);
  }
  if (found.isEmpty) {
    for (final m in RegExp(r'\b([a-z]{3,10})\.? (\d{1,2})(?:st|nd|rd|th)?\b').allMatches(text)) {
      add(m[2]!, m[1]!);
    }
  }
  if (found.isEmpty) {
    for (final m in RegExp(r'\b(\d{1,2})\.(\d{1,2})\.').allMatches(text)) {
      if (int.parse(m[2]!) case final month when month >= 1 && month <= 12) found.add(DateTime.utc(year, month, int.parse(m[1]!)));
    }
  }
  return found.length == 1 ? found.single : null;
}

/// The marks of sources in [answer] as the app reads them: "\u3010[Document]\u3011" and `<source: [Page 2]>` are "[Document]" and "[Page 2]".
String plainMarks(String answer) => answer
    .replaceAllMapped(RegExp(r'\u3010\s*\[?([^\[\]\u3010\u3011\n]{1,120}?)\]?\s*\u3011'), (m) => '[${m[1]}]')
    .replaceAllMapped(RegExp(r'<source:?\s*\[([^\[\]\n]{1,120})\]\s*/?>', caseSensitive: false), (m) => '[${m[1]}]');

/// Whether [request] is about the text of [last], the latest answer, which stands in the conversation only: "Make the answer shorter",
/// "The second point is too long". Not when it names the note or a part that only a note has.
bool aboutLastAnswer(String request, String last) {
  final said = _words(_plain(request)).join(' ');
  if (request.contains('?') || said.split(' ').length > 12) return false;
  // ("Too complicated", "With the time, please": nothing else is there to be meant)
  if (RegExp(r'^(?:(?:hm|ok|but|und|aber|mais|pero|ma|that|this|it|das|es|c|ca) )*(?:(?:is|s|ist|war|est|es|e|was) )?(?:(?:still|way|much|noch|immer|viel|encore|bien) )*(?:too|zu|trop|demasiado|troppo) \w+(?: (?:for|fur|pour|para|per) (?:\w+ ){0,6}?\w+)?$').hasMatch(said)) return true;
  // ("As a table please": of what was just said)
  if (RegExp(r'^(?:(?:and|und|et|y|e|please|bitte|now|jetzt|ok|the same|dasselbe|das|that) )*(?:as|in|als|en|sous forme de|come|como|in form) (?:(?:a|an|one|eine[rnm]?|un|une|una|der|the) )?(?:short |small |kurze |kleine )?(?:table|list|bullets?|bullet points?|keywords|sentence|tabelle|liste|stichpunkte\w*|stichworte\w*|satz|tableau|liste|points|phrase|tabla|lista|puntos|frase|tabella|punti)(?: (?:please|bitte|s il te plait|s il vous plait|por favor|per favore))?$').hasMatch(said)) return true;
  if (RegExp(r'^(?:(?:and|und|et|y|e|please|bitte|now|jetzt) )*(?:with|without|mit|ohne|avec|sans|con|sin|senza) (?:\w+ ){0,2}?\w+(?: (?:please|bitte|s il te plait|por favor|per favore))?$').hasMatch(said) && said.split(' ').length <= 5) return true;
  final list = RegExp(r'^\s*(?:[-*+\u2022]|\d+[.)]) ', multiLine: true).allMatches(last).length, ofNote = RegExp(r'\b(?:note|notes|notiz\w*|nota|section|heading|page|abschnitt|seite|titre|seccion|sezione|pagina|recipe|rezept|recette|receta|ricetta)\b').hasMatch(said);
  // ("Senza il caff\u00e8, ce l'ho gi\u00e0": without one of the points of the list that was just given)
  if (RegExp(r'^(?:(?:ok|but|aber|mais|pero|ma|please|bitte) )*(?:without|ohne|sans|sin|senza) (?:(?:the|den|die|das|le|la|les|l|el|los|las|il|lo|gli|i) )?(\w{3,})').firstMatch(said)?[1] case final left? when list > 1 && !ofNote && _words(_plain(last)).contains(left)) return true;
  // ("The second one, but with the date")
  if (RegExp(r'^(?:(?:ok|the|der|die|das|den|le|la|el|il|lo) )*(first|second|third|fourth|last|erste[nrs]?|zweite[nrs]?|dritte[nrs]?|letzte[nrs]?|premiere?|deuxieme|seconde?|troisieme|derniere?|primer[oa]?|segund[oa]|tercer[oa]?|ultim[oa]|prim[oa]|second[oa]|terz[oa]) (?:one |version |option |line |variante |zeile |ligne |frase )?(?:but|with|without|only|aber|mit|ohne|nur|mais|avec|sans|pero|con|sin|ma|senza) \w').hasMatch(said) && list > 1 && !ofNote) return true;
  final form = asksForOtherForm(request) || RegExp(r'\b(?:too (?:long|short|complicated|difficult|formal|vague)|zu (?:lang|kurz|kompliziert|schwierig|formell|vage)|trop (?:long|court|complique|difficile|vague)\w*|demasiado (?:larg|cort|complicad|dificil)\w*|troppo (?:lung|cort|brev|complicat|difficil)\w*|raccourcis\w*|acorta\w*|accorcia\w*|kurz\w*)\b').hasMatch(said);
  if (!form || RegExp(r'\b(?:note|notes|notiz\w*|nota|section|heading|paragraph|page|abschnitt|uberschrift|ueberschrift|absatz|seite|paragraphe|titre|seccion|parrafo|sezione|paragrafo|pagina)\b').hasMatch(said)) return false;
  if (RegExp(r'\b(?:(?:the|your|that) (?:answer|reply|explanation|flashcard|question)|(?:die|deine) (?:antwort|erklarung|erklaerung|karte|frage)|(?:la|ta) (?:reponse|question|carte)|l explication|(?:la|tu) (?:respuesta|pregunta|explicacion|tarjeta)|(?:la|tua) (?:risposta|domanda|spiegazione|scheda))\b').hasMatch(said)) return true;
  // (a point by its number: of the list the answer gave)
  final points = RegExp(r'^\s*(?:[-*+\u2022]|\d+[.)]) ', multiLine: true).allMatches(last).length;
  final nth = const {'first': 1, 'second': 2, 'third': 3, 'fourth': 4, 'last': 1, 'erste': 1, 'ersten': 1, 'zweite': 2, 'zweiten': 2, 'dritte': 3, 'dritten': 3, 'vierte': 4, 'letzte': 1, 'letzten': 1, 'premier': 1, 'premiere': 1, 'deuxieme': 2, 'troisieme': 3, 'dernier': 1, 'derniere': 1, 'primer': 1, 'primero': 1, 'segundo': 2, 'segunda': 2, 'tercer': 3, 'tercero': 3, 'primo': 1, 'prima': 1, 'secondo': 2, 'seconda': 2, 'terzo': 3, 'ultimo': 1, 'ultima': 1};
  final named = said.split(' ').map((w) => nth[w]).nonNulls.firstOrNull;
  return named != null && points >= 2 && points >= named && RegExp(r'\b(?:point|one|item|idea|step|punkt|idee|schritt|point|etape|punto|paso|passo|idea)\b').hasMatch(said);
}

/// Whether [request] asks whether something still holds today, or really does: that is asked of what is known, not of the note.
bool asksIfStillTrue(String request) {
  final said = _words(_plain(request)).join(' ');
  return request.contains('?') &&
      RegExp(r'\b(?:still|today|nowadays|these days|outdated|out of date|up to date|heute|noch|veraltet|aktuell|encore|aujourd hui|depasse|actuel\w*|todavia|hoy|aun|actual\w*|ancora|oggi|attual\w*)\b').hasMatch(said) &&
      RegExp(r'\b(?:true|valid|correct|right|believe\w*|think|accepted|used|current|holds?|outdated|out of date|up to date|gultig|gueltig|richtig|glaubt|denkt|stand|verwendet|veraltet|aktuell|stimmt|vrai\w*|valable|valide|croit|pense|depasse|actuel\w*|verdad\w*|valid\w*|cree|piensa|usa|vero|valid[oa]|crede|pensa)\b').hasMatch(said);
}

/// The step of [note] that is meant by [text], which has the number it had before the numbers moved on ("4. Cuire" when it is "5. Cuire"
/// now): without this the words alone were looked for, and found in the middle of another line. [text] itself otherwise.
String withItsNumber(String note, String text) {
  final item = RegExp(r'^(\d{1,3})([.)]) +(\S.*)$'), own = item.firstMatch(text.trim());
  if (own == null || note.split('\n').any((l) => l.trim() == text.trim())) return text;
  final same = [for (final l in note.split('\n')) if (item.firstMatch(l.trim()) case final m? when m[3]!.toLowerCase() == own[3]!.toLowerCase()) l.trim()];
  return same.length == 1 ? same.single : text;
}

/// [text] without the "Yes:" it has from the answer [last] it was taken from: that was said to the user, and is no text for the note.
/// Null when there is none.
String? withoutYes(String last, Object? text) {
  final yes = RegExp(r'^(\s*(?:[-*+] |\d+[.)] )?)(?:yes|yeah|ja|oui|s\u00ed|s\u00ec|si)[:,.!] +(?=\S)', caseSensitive: false), put = '${text ?? ''}';
  final m = yes.firstMatch(put);
  return m == null || !yes.hasMatch(last.trimLeft()) ? null : '${m[1]}${put.substring(m.end)}';
}

/// [text] without the full stop (or other sign) at its end, when the only line of [note] it can be has none there: models put one
/// where they copy a line, and it was not found then. [text] itself otherwise.
String withoutAddedStop(String note, String text) {
  final own = text.trim();
  if (own.length < 6 || own.contains('\n') || !RegExp(r'[^.;,:!\s][.;,:!]$').hasMatch(own) || note.contains(own)) return text;
  final bare = own.substring(0, own.length - 1), mark = RegExp(r'^(?:[-*+] (?:\[[ xX]\] )?|\d+[.)] )');
  return note.split('\n').where((l) => l.trim() == bare || l.trim().replaceFirst(mark, '') == bare).length == 1 ? bare : text;
}

/// What to say when [text], just written, quotes something [note] quotes too, in other words ("Le temps qui s'enfuit, suspend son vol"
/// for "\u00d4 temps, suspends ton vol !"): a quotation is copied letter for letter.
String misquoted(String note, Object? text) {
  final quote = RegExp('\u00ab\\s*([^\u00ab\u00bb\\n]{8,200}?)\\s*\u00bb|\u201c([^\u201c\u201d\\n]{8,200})\u201d|\u201e([^\u201e\u201c\\n]{8,200})\u201c|"([^"\\n]{8,200})"');
  List<String> all(String t) => [for (final m in quote.allMatches(t)) (m[1] ?? m[2] ?? m[3] ?? m[4])!.trim()];
  // (a word counts by its beginning: "suspend" and "suspends")
  Set<String> parts(String t) => {for (final w in _words(_plain(t))) if (w.length > 2) w.length > 4 ? w.substring(0, 4) : w};
  final own = all('${text ?? ''}'), has = all(note).where((q) => !own.contains(q)).toList();
  for (final q in own) {
    final said = parts(q);
    if (said.length < 3) continue;
    for (final h in has) {
      final real = parts(h), both = real.intersection(said).length;
      if (real.length < 3 || both < 3 || both * 3 < real.length * 2 || _words(_plain(h)).join(' ').contains(_words(_plain(q)).join(' ')) || _words(_plain(q)).join(' ').contains(_words(_plain(h)).join(' '))) continue;
      return '\nThe note quotes this differently: "$h". A quotation is copied letter for letter: put it right now with note.replaceText, before you answer.';
    }
  }
  return '';
}

/// Whether writing [to] in the place of the step [from] swallows it: "Graisser la po\u00eale avant de cuire" for "4. Cuire". What comes
/// before a step is one of its own.
bool swallowsStep(String request, String from, String to) {
  final step = _words(_plain(from.trim().replaceFirst(RegExp(r'^(?:[-*+]|\d+[.)])\s+'), ''))).join(' '), put = _words(_plain(to)).join(' ');
  if (step.isEmpty || from.trim().contains('\n') || to.trim().contains('\n')) return false;
  final before = RegExp('\\b(?:before|avant (?:de |d |la |le |les )?|bevor|vor (?:dem |der |den )?|antes de(?:l)?|prima di|prima del(?:la)?) ?(?:you |du |man |the |on )?${RegExp.escape(step)}\\b');
  return before.hasMatch(put) && before.hasMatch(_words(_plain(request)).join(' '));
}

/// Whether [to] loses the number of the rule [from] though [request] changes it for one case only ("Yes, but only at the weekend until 11").
bool losesRule(String request, String from, String to) {
  if (!yesBut(request) || !RegExp(r'\b(?:only|just|nur|seulement|uniquement|que|solo|solamente|soltanto)\b').hasMatch(_words(_plain(request)).join(' '))) return false;
  final number = RegExp(r'\d+'), was = {for (final m in number.allMatches(from)) m[0]!}, now = {for (final m in number.allMatches(to)) m[0]!};
  return was.isNotEmpty && now.isNotEmpty && was.intersection(now).isEmpty;
}

/// The one of the texts [added] in this request that says already what [to] adds to the line [from] ("Mitochondrien haben eine
/// Doppelmembran." and then ", Doppelmembran"). Null when there is none.
String? saidAlready(List<String> added, String from, String to) {
  Set<String> of(String s) => {for (final w in _words(_plain(s))) if (w.length > 3) w};
  final more = of(to).difference(of(from));
  if (more.isEmpty || !of(to).containsAll(of(from)) || to.trim().contains('\n')) return null;
  return added.where((t) => !from.contains(t.trim()) && !t.trim().contains('\n') && of(t).containsAll(more) && of(t).intersection(of(from)).isNotEmpty).firstOrNull;
}

/// What to say when [put] was added below a point of [note] that was only to be filled in: "- personnification :" is still empty, while
/// the points beside it have what they say behind the colon.
String stillEmpty(String request, String note, Object? put) {
  if (!RegExp(r'\b(?:fill\w*|complet\w*|finish|erganz\w*|ergaenz\w*|vervollstandig\w*|full\w* (?:\w+ ){0,6}aus|ausfull\w*|rempli\w*|rellen\w*|riempi\w*)\b').hasMatch(_words(_plain(request)).join(' '))) return '';
  final first = '${put ?? ''}'.trim().split('\n').first.trim(), lines = [for (final l in note.split('\n')) l.trim()];
  if (first.isEmpty) return '';
  final at = lines.indexWhere((l) => l == first || l.endsWith(' $first'));
  if (at < 1 || !RegExp(r'^[-*+] [^:]{2,60}:$').hasMatch(lines[at - 1])) return '';
  if (!lines.any((l) => RegExp(r'^[-*+] [^:]{2,60}: ?\S').hasMatch(l) && l != lines[at])) return '';
  return '\nThat stands on a line of its own now, and "${lines[at - 1]}" is still empty. Take your line out with note.deleteText, and write the text behind the colon with note.replaceText: "${lines[at - 1]} ...", like the points beside it.';
}

/// Whether [text], which is to be put into the note, is only the question [request] begins with ("what is a kernel" out of "what is a
/// kernel, one line under the dim line"): its answer was wanted there.
bool isTheQuestion(String request, Object? text) {
  final put = _words(_plain('${text ?? ''}')).join(' '), said = _words(_plain(request)).join(' ');
  return put.split(' ').length > 2 &&
      // ("Add a line to my notes: which temperature is best, according to the slides?")
      ('$said '.startsWith('$put ') || request.contains(':') && '${_words(_plain(request.substring(request.indexOf(':') + 1))).join(' ')} '.startsWith('$put ')) &&
      RegExp(r'^(?:what|why|how|who|when|where|which|was|warum|wieso|wie|wer|wann|wo|welche[rs]?|qu est ce|que|quoi|pourquoi|comment|qui|quand|quel(?:le)?s?|cual|como|quien|cuando|por que|che cos|cosa|cos|perche|come|chi|quando|quale) ').hasMatch(put);
}

/// What to say when [request] tells of something new ("sheet 5 done, sheet 6 is new") that is not in [note] yet.
String newNotIn(String request, String note) {
  final m = RegExp(r'(?:^|[,;.]\s*|\b(?:and|und|et|y|e)\s+)([\p{L}]{3,20} \d{1,4}) (?:is|ist|est|es|\u00e8) (?:new|neu|nouveau|nouvelle|nuev[oa]|nuov[oa])(?![\p{L}])', caseSensitive: false, unicode: true).firstMatch(request);
  final what = m?[1];
  if (what == null || RegExp('(?<![\\p{L}\\d])${RegExp.escape(what)}(?!\\d)', caseSensitive: false, unicode: true).hasMatch(note)) return '';
  return '\nThe user also says that "$what" is new, and it is not in the note yet. Add it now, the way the lines like it are written, before you answer.';
}

/// [text] as a whole row ("| 75 | 1.7 |") when it is one of a table of [note] without the sign at one of its ends ("75 | 1.7 |").
String asRow(String note, String text) {
  final own = text.trim();
  if (own.contains('\n') || !own.contains('|') || own.startsWith('|') && own.endsWith('|') || own.contains(r'$')) return text;
  final row = '| ${own.replaceAll(RegExp(r'^\|\s*|\s*\|$'), '')} |', cells = '|'.allMatches(row).length;
  final lines = [for (final l in note.split('\n')) l.trim()];
  return lines.any((l) => l.startsWith('|') && RegExp(r'^[|:\s-]+$').hasMatch(l) && l.contains('-') && '|'.allMatches(l).length == cells) ? row : text;
}

/// Where the row [text] belongs in the table of [note] when it is to go after the row [after]: the row before it by the numbers of the
/// first column, which go up. Null when it is right there, or the table has no such order.
String? rowBefore(String note, String text, Object? after) {
  List<String> cells(String l) => [for (final c in l.trim().replaceAll(RegExp(r'^\||\|$'), '').split('|')) c.trim()];
  double? key(String l) => double.tryParse(cells(l).first.replaceAll(',', '.'));
  // (some leave out the signs at both ends)
  final own = asRow(note, text).trim();
  if (own.contains('\n') || !own.startsWith('|') || key(own) == null) return null;
  final lines = note.split('\n');
  for (var i = 0; i < lines.length; i++) {
    if (!lines[i].trim().startsWith('|')) continue;
    final table = lines.skip(i).takeWhile((l) => l.trim().startsWith('|')).toList();
    i += table.length;
    if (table.length < 5 || cells(table.first).length != cells(own).length) continue;
    final rows = table.skip(2).toList(), keys = rows.map(key).toList();
    if (keys.contains(null) || [for (var k = 1; k < keys.length; k++) keys[k]! > keys[k - 1]!].contains(false)) continue;
    if (after is String && after.trim().isNotEmpty && !table.any((l) => l.contains(after.trim()))) continue;
    final at = keys.lastIndexWhere((k) => k! < key(own)!);
    // (before the first of them, or after the last: nothing to say; or it is named already)
    if (at < 0 || at == keys.length - 1 || after is String && after.trim().isNotEmpty && rows[at].contains(after.trim())) return null;
    return rows[at].trim();
  }
  return null;
}

/// Whether [request] may cost the note a section: something is to go, to be put elsewhere or together, or to be written anew.
bool letsGo(String request) => RegExp(r'\b(?:delet\w*|remov\w*|drop\w*|eras\w*|cut|rid|without|out|away|clear\w*|empty|merg\w*|combin\w*|join\w*|together|replac\w*|instead|mov\w*|put|reorder\w*|rearrang\w*|sort\w*|order\w*|swap\w*|clean\w*|tidy|short\w*|summar\w*|rewrit\w*|redo|restructur\w*|turn|convert|not need\w*|don t need|no longer|losch\w*|loesch\w*|entfern\w*|streich\w*|weg|raus|ohne|leer\w*|zusammen\w*|ersetz\w*|statt\w*|verschieb\w*|stell\w*|sortier\w*|ordne\w*|tausch\w*|aufraum\w*|raum\w*|kurz\w*|kuerz\w*|umschreib\w*|brauch\w*|supprim\w*|enlev\w*|retir\w*|sans|fusionn\w*|regroup\w*|remplac\w*|deplac\w*|mets|tri\w*|range\w*|nettoi\w*|raccourc\w*|resum\w*|borr\w*|elimin\w*|quit\w*|sin|junt\w*|combina\w*|reemplaz\w*|muev\w*|pon|orden\w*|limpi\w*|acort\w*|cancell\w*|togli\w*|senza|unisc\w*|sostitu\w*|spost\w*|metti|riordin\w*|pulisc\w*|accorci\w*)\b')
    .hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] only wants something put into the note ("Put the first one in the critique, but shorter"): no line of it has to go for that.
bool onlyPutsIn(String request) {
  final said = _words(_plain(request)).join(' ');
  return RegExp(r'^(?:(?:please|bitte|ok|okay|and|und|et|y|e|now|jetzt|can you|could you|kannst du|also|then|dann) )*(?:add|put|write|insert|note|include|append|fuge?|fueg\w*|erganz\w*|ergaenz\w*|schreib\w*|setz\w*|notier\w*|ajout\w*|mets|ecris|insere\w*|anad\w*|agreg\w*|pon|escrib\w*|aggiung\w*|metti|scrivi|inserisc\w*)\b').hasMatch(said) &&
      !RegExp(r'\b(?:delet\w*|remov\w*|drop\w*|eras\w*|rid|out|away|replac\w*|instead|mov\w*|swap\w*|rewrit\w*|only|merg\w*|combin\w*|together|losch\w*|loesch\w*|entfern\w*|streich\w*|weg|raus|ersetz\w*|statt\w*|verschieb\w*|tausch\w*|nur|zusammen\w*|um|supprim\w*|enlev\w*|remplac\w*|deplac\w*|seulement|place|lieu|borr\w*|elimin\w*|quit\w*|reemplaz\w*|muev\w*|solo|lugar|cancell\w*|togli\w*|sostitu\w*|spost\w*|posto)\b').hasMatch(said);
}

/// Whether [request] only says that the last answer was not understood ("dont get it", "Das verstehe ich nicht").
bool notUnderstood(String request) => _words(request).length <= 9 && RegExp(r'^(?:(?:sorry|hm|hmm|ok|but|aber|mais|pero|ma|no|nein|non|still|leider) )*(?:(?:i )?(?:still )?(?:do not|don t|dont|didn t|didnt|did not|can t|cant) (?:really |quite )?(?:get|understand|follow)(?: (?:it|that|this|you))?|(?:i m |i am )?(?:lost|confused)|huh|what does that mean|(?:das )?(?:verstehe?|versteh|kapiere?|check) ich (?:das )?(?:nicht|immer noch nicht)(?: ganz)?|ich (?:verstehe?|versteh|kapiere?|check) (?:das |es )?(?:nicht|immer noch nicht)(?: ganz)?|je (?:ne )?comprends (?:toujours )?pas(?: bien)?|j ai pas compris|je n ai pas compris|no (?:lo )?entiendo(?: nada)?|no lo he entendido|non (?:ho capito|capisco|l ho capito))(?: (?:sorry|yet|at all|really))?$')
    .hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] says that the user has done or knows what was just suggested ("Eso ya lo hice el a\u00f1o pasado"): something else is wanted.
bool hadThat(String request) => !request.contains('?') && _words(request).length <= 12 && RegExp(r'^(?:(?:hm|no|sorry|but|nein|aber|non|mais|pero|ma) )*(?:i (?:ve |have )?already (?:did|done|know|knew|saw|seen|read|tried|been|had|visited) (?:that|it|this|there|those|them)\b|(?:that|this) (?:one )?i (?:ve |have )?already\b|(?:i ve|i have) (?:done|seen|read|tried) (?:that|it|this|those) (?:one )?already|(?:das|den|die|dort|da|es) (?:hab|habe|kenne|kenn|war|weiss) ich (?:schon|bereits)\b|ich (?:hab|habe|kenne|kenn|war|weiss) (?:das|den|die|dort|da|es) (?:schon|bereits)\b|(?:ca )?je l ai deja\b|(?:ca )?j ai deja (?:fait|vu|lu) (?:ca|cela)|je (?:le |la |les )?connais deja|(?:eso |ese |esa )?ya (?:lo|la|los|las) (?:hice|he|vi|conozco|lei|se)\b|(?:quello |questo )?l ho gia\b|(?:lo |la )conosco gia)')
    .hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] is a short question that goes on with the last one ("Und im Plural?", "And for Mars?").
bool goesFurther(String request) => request.contains('?') && _words(request).length <= 7 && RegExp(r'^(?:and|und|et|y|e|what about|how about|was ist mit|que tal|or|oder|ou|o)\b').hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] says that something is missing or was forgotten ("voir fehlt noch"): it is to be put in, and nothing has to go for it.
bool saysMissing(String request) => !request.contains('?') && !letsGo(request) &&
    RegExp(r'\b(?:missing|forgot|forgotten|left out|fehlt|fehlen|vergessen|manque\w*|oublie\w*|falta|faltan|olvid\w*|manca|mancano|dimenticat\w*)\b').hasMatch(_words(_plain(request)).join(' '));

/// The name of what one of the texts [added] put in ("blood pressure" of "- blood pressure: 120/80") when [to] has it more than [from] had: it
/// would be there in a second place. Null otherwise.
String? addedOnceMore(Iterable<String> added, String from, String to) {
  Set<String> words(String t) => _words(_plain(t)).toSet();
  final more = words(to).difference(words(from));
  for (final a in added) {
    final name = a.trim().split('\n').first.replaceFirst(RegExp(r'^(?:[-*+] (?:\[[ xX]\] )?|\d+[.)] )'), '').split(':').first.trim();
    final own = words(name).where((w) => w.length > 2 && !RegExp(r'\d').hasMatch(w)).toSet();
    if (own.isNotEmpty && own.length <= 4 && more.containsAll(own)) return name;
  }
  return null;
}

/// Whether [request] says that the answer is for the conversation and not for the note ("Just here, not in the note").
bool onlyHere(String request) {
  final said = _words(_plain(request)).join(' ');
  return RegExp(r'\b(?:not|don t (?:write|put|add) (?:it|this|that|anything)) (?:in|into|to) (?:the|my) notes?$|\bnot (?:in|into) (?:the|my) notes?(?: please| yet)?$|^not (?:in|into) (?:the|my) notes? (?:just|only)\b|\b(?:just|only) (?:here|in (?:the|this) chat)(?: please)?$|\b(?:just|only) (?:here|in (?:the|this) chat) not\b|\bhere in (?:the|this) chat\b|'
          r'\bnicht in (?:die|der|meine|meiner) notiz(?: bitte)?$|\b(?:nur|bloss) (?:hier|im chat)(?: bitte)?$|\b(?:nur|bloss) (?:hier|im chat) nicht\b|\bhier im chat\b|'
          r'\bpas dans (?:la|ma) note$|\b(?:juste|seulement) (?:ici|dans le chat)\b|\bici dans (?:le|ce) chat\b|'
          r'\bno en (?:la|mi) nota$|\b(?:solo|solamente) (?:aqui|en el chat)\b|\baqui en el chat\b|\bnon n?ella (?:mia )?nota$|\bsolo (?:qui|nella chat)\b|\bqui (?:nella|in) chat\b')
      .hasMatch(said);
}

/// Whether [request] wants something looked up on the web.
bool asksWeb(String request) => RegExp(r'\b(?:look (?:it|that|this|them) up (?:on|in)|search|check|find|google|from|on|im|aus dem|auf|sur|en|in|su)\b(?: \w+){0,4} (?:web|internet|online|netz|wikipedia|google)\b|\b(?:google|recherchier\w*) (?:it|that|das|es|online|im)\b|\blook (?:it|that|this) up online\b|\ben (?:ligne|linea)\b').hasMatch(_words(_plain(request)).join(' '));

/// What [request] says does not hold any more, when it names what holds instead ("avec Hugo, pas avec L\u00e9a"), and [to] has it all the same.
String? deniedIn(String request, String from, String to) {
  String flat(String t) => t.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  for (final m in RegExp(r"[,;]\s*(?:et |und |and |y |e )?((?:not|nicht|pas|non|no)\s+[\p{L}\d'\u2019]+(?:\s+[\p{L}\d]+)?)", caseSensitive: false, unicode: true).allMatches(request)) {
    if (flat(to).contains(flat(m[1]!)) && !flat(from).contains(flat(m[1]!))) return m[1];
  }
  return null;
}

const _weekdays = [
  ['monday', 'montag', 'lundi', 'lunes', 'lunedi'], ['tuesday', 'dienstag', 'mardi', 'martes', 'martedi'], ['wednesday', 'mittwoch', 'mercredi', 'miercoles', 'mercoledi'],
  ['thursday', 'donnerstag', 'jeudi', 'jueves', 'giovedi'], ['friday', 'freitag', 'vendredi', 'viernes', 'venerdi'], ['saturday', 'samstag', 'samedi', 'sabado', 'sabato'], ['sunday', 'sonntag', 'dimanche', 'domingo', 'domenica'],
];

/// What to say when [request] wants lines in the order of their days and the list in [text], as it was arranged, is not.
String daysOutOfOrder(String request, Object? text) {
  if (text is! String || !RegExp(r'\b(?:due|dates?|days?|deadlines?|weekdays?|datum|daten|tag|tagen?|termin\w*|fallig\w*|faellig\w*|jours?|echeances?|fechas?|dias?|scadenz\w*|giorn\w*)\b').hasMatch(_words(_plain(request)).join(' ')) || !RegExp(r'\b(?:order\w*|sort\w*|arrang\w*|ordn\w*|reihenfolge|tri\w*|ordre|rang\w*|orden\w*|ordin\w*)\b').hasMatch(_words(_plain(request)).join(' '))) return '';
  var last = -1;
  String? before;
  for (final l in text.split('\n')) {
    if (!RegExp(r'^\s*(?:[-*+]|\d+[.)]) ').hasMatch(l)) {
      last = -1;
      continue;
    }
    final has = [for (final (i, names) in _weekdays.indexed) if (_words(_plain(l)).any(names.contains)) i];
    if (has.length != 1) return '';
    if (has.single < last) return '\nThat is not the order of the days yet: "${l.trim()}" comes before "$before". Arrange the lines again now, ticked ones too, before you answer.';
    last = has.single;
    before = l.trim();
  }
  return '';
}

/// Whether the line [text] says about the same as one of the texts [written]: half of its words are in it.
bool resemblesOne(String text, Iterable<String> written) {
  final own = _words(_plain(text)).where((w) => w.length > 2).toSet();
  if (own.isEmpty) return true;
  return written.any((w) => own.intersection(_words(_plain(w)).toSet()).length * 2 >= own.length);
}

/// Whether [request] names the end of the note as the place.
bool namesEnd(String request) => RegExp(r'\b(?:end|bottom|last|below|ende|schluss|unten|zuletzt|fin|bas|final|abajo|fine|fondo|basso)\b').hasMatch(_words(_plain(request)).join(' '));

/// ("That belongs at the very top.")
bool _belongsElsewhere(String request) => _words(request).length <= 12 && RegExp(r'^(?:(?:no|but|nein|aber|non|mais|pero|ma) )*(?:that|this|it|das|es|ca|cela|eso|esto|questo|quello) (?:line |one )?(?:belongs|goes|should (?:go|be|stand)|has to (?:go|be|stand)|gehort|gehoert|kommt|soll|sollte|muss|va|doit (?:aller|etre)|debe ir|deberia ir|deve andare) (?:\w+ ){0,3}?(?:top|bottom|beginning|start|end|under|below|above|after|before|unter|unterhalb|uber|ueber|nach|vor|oben|unten|anfang|ende|schluss|debut|fin|haut|bas|sous|apres|avant|principio|final|debajo|encima|despues|antes|inizio|fine|sotto|sopra|dopo|prima)\b')
    .hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] only names another place for what was just added ("No, directly below the line about ribosomes", "Rather under causes").
bool namesOtherPlace(String request) => !request.contains('?') && _belongsElsewhere(request) || !request.contains('?') && RegExp(r'^(?:(?:no|nope|nein|non|sorry|actually|rather|better|instead|lieber|besser|eher|doch|plutot|mejor|mas bien|meglio|piuttosto|please|bitte) )+(?:(?:put|move|setz|stell|schieb|mets|ponlo|mettilo) )?(?:(?:it|that|es|das|le|la) )?(?:(?:directly|right|just|direkt|gleich|juste|directement|directamente|subito|direttamente) )?'
        r'(?:below|beneath|under|underneath|above|after|before|at the (?:top|end|bottom|start|beginning)|on top|unter|unterhalb|uber|ueber|oberhalb|nach|vor|hinter|ganz (?:oben|unten|am)|oben|unten|am (?:anfang|ende|schluss)|ans ende|an den (?:anfang|schluss)|sous|au dessous|au dessus|en dessous|apres|avant|tout en (?:haut|bas)|en (?:haut|bas)|a la fin|au debut|debajo|bajo|encima|despues|antes|al (?:final|principio)|arriba|abajo|sotto|sopra|dopo|prima|alla fine|all inizio|in (?:alto|fondo|cima))\b')
    .hasMatch(_words(_plain(request)).join(' ')) && _words(request).length <= 14;

/// Whether [request] is about something that is there more than once, of which one is to stay ("One argument is on both sides", "steht doppelt da").
bool speaksOfDouble(String request) => RegExp(r'\b(?:twice|double|doubled|duplicates?|duplicated|repeated|on both sides|in both|two times|doppelt\w*|zweimal|zwei mal|auf beiden|in beiden|deux fois|en double|doublons?|des deux cotes|dos veces|duplicad[oa]s?|repetid[oa]s?|due volte|doppi[oae]|duplicat[oaie])\b').hasMatch(_words(_plain(request)).join(' ')) &&
    !RegExp(r'\b(?:both of them|delete both|remove both|all of them|every|beide (?:weg|loschen|loeschen|entfernen)|alle|les deux lignes|toutes|ambos|todas|entramb[ie]|tutte)\b').hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] asks when or where something of the user's own is (an exam, a lecture, a deadline): nobody but the note can know that.
bool asksOwnDate(String request) {
  final said = _words(_plain(request)).join(' ');
  return RegExp(r'^(?:\w+ ){0,3}?(?:when|where|what (?:time|date|day|room)|which (?:day|date|room)|how (?:long|many days|many weeks)|until when|wann|wo|bis wann|um wie viel uhr|welche[rsmn]? (?:tag|datum|raum|zimmer)|quand|ou|quel jour|quelle (?:date|heure|salle)|cuando|donde|que dia|a que hora|quando|dove|che giorno|a che ora)\b').hasMatch(said) &&
      RegExp(r'\b(?:exams?|finals?|midterms?|tests?|quiz|deadlines?|due|lectures?|seminars?|class|presentation|hand in|submit|prufung\w*|pruefung\w*|klausur\w*|abgabe\w*|vorlesung\w*|vortrag\w*|seminar\w*|examens?|controle|rendre|cours|expose|examen\w*|entrega\w*|clase|esami?|consegna\w*|lezion[ei])\b').hasMatch(said);
}

/// Whether [request] is a short question about the reason of something ("Pourquoi la faim ?").
bool asksWhy(String request) => request.contains('?') && _words(request).length <= 14 && RegExp(r'^(?:(?:and|but|und|aber|et|mais|y|pero|e|ma) )?(?:why|how come|warum|wieso|weshalb|pourquoi|por que|perche)\b').hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] only says that the user sees it another way ("I do not agree.").
bool disagrees(String request) => !request.contains('?') && _words(request).length <= 9 && RegExp(r'^(?:(?:no|nein|non|sorry|but|aber|mais|pero|ma|hm|well) )*(?:i (?:do not|don t|dont|can t|cannot) (?:really )?(?:agree|think so|believe (?:that|it|this)|see it that way)|i disagree|i see (?:it|that) differently|(?:da |das )?(?:bin ich|ich bin) (?:da )?(?:nicht einverstanden|anderer meinung)|das (?:sehe|finde) ich (?:nicht|anders)\w*|das glaube ich nicht|ich (?:sehe|finde) das (?:nicht|anders)\w*|je ne suis pas d accord|je ne (?:crois|pense) pas|no estoy de acuerdo|no lo creo|non sono d accordo|non credo)')
    .hasMatch(_words(_plain(request)).join(' '));

/// Whether [said] is a yes that wants it a little different ("Yes, but shorter").
bool yesBut(String said) => RegExp(r'^(?:yes|yeah|yep|sure|ok|okay|ja|gerne|klar|oui|d accord|si|claro|vale|certo)(?: (?:please|bitte|gerne))? (?:but|aber|mais|pero|ma) \w').hasMatch(_words(_plain(said)).join(' '));

/// Whether [said] says yes to [question], in which the assistant offered to change something ("Shall I add that to your note?").
bool acceptsChange(String said, String question) {
  final words = _words(_plain(said));
  // ("Yes, but shorter", "Ja, aber nur am Wochenende": yes, in another way)
  if (yesBut(said)) words.removeWhere(const {'but', 'aber', 'mais', 'pero', 'ma'}.contains);
  if (said.contains('?') || words.isEmpty || words.length > (yesBut(said) ? 12 : 8) || words.any(const {'not', 'no', 'but', 'later', 'nicht', 'nein', 'kein', 'aber', 'spater', 'pas', 'non', 'mais', 'pero', 'ma', 'dopo'}.contains)) return false;
  if (!goesOn(said) && !const {'yes', 'yeah', 'yep', 'sure', 'ok', 'okay', 'please', 'ja', 'gerne', 'klar', 'bitte', 'oui', 'volontiers', 'si', 'claro', 'vale', 'certo', 'volentieri'}.contains(words.first)) return false;
  return RegExp(r'\b(?:(?:shall|should|can|may) i|(?:do you )?want me to|would you like me to|soll ich|mochtest du dass ich|willst du dass ich|dois je|veux tu que|voulez vous que|souhaites tu que|quieres que|debo|vuoi che|devo) (?:\w+ ){0,12}?(?:add|insert|put|write|move|delete|remove|change|correct|fix|update|tick|erganze?n?|ergaenze?n?|hinzufuge?n?|hinzufuegen|einfugen|einfuegen|eintragen|schreibe?n?|losche?n?|loeschen|entfernen|andern|aendern|korrigieren|verschieben|abhaken|anpassen|anpasse|umschreiben|adapt\w*|adjust|shorten|modifi\w*|ajoute\w*|mette|ecri\w*|supprime\w*|corrige\w*|deplace\w*|anad\w*|agreg\w*|escrib\w*|borr\w*|corrij\w*|corregir|aggiung\w*|scriv\w*|cancell\w*|corregg\w*|spost\w*)\b').hasMatch(_words(_plain(question)).join(' '));
}

/// Whether [request] wants the next question of a quiz, and nothing else.
bool wantsNext(String request) => RegExp(r'^(?:(?:ok|okay|and|und|et|y|e|now|jetzt|please|bitte|the|die|das|la|le) )*(?:next(?: (?:one|question|please))*|another (?:one|question)|one more|nachste(?: frage)?|naechste(?: frage)?|weiter|noch eine(?: frage)?|suivante?|(?:question )?suivante|encore une(?: question)?|siguiente(?: pregunta)?|otra(?: pregunta)?|prossima(?: domanda)?|un altra(?: domanda)?)(?: (?:please|bitte|s il (?:te|vous) plait|por favor|per favore))?$')
    .hasMatch(_words(_plain(request)).join(' '));

/// Whether [request] asks for a hint.
bool wantsHint(String request) => RegExp(r'\b(?:hints?|clue|tipp|hinweis|indice|pista|suggerimento|aiuto|help me|hilf mir)\b').hasMatch(_words(_plain(request)).join(' ')) && _words(request).length <= 10 && !asksForChange(request);

/// Whether [said] can be the answer to [question], which the assistant asked: also one that is not sure of itself ("The consul?").
bool answersIt(String said, String question) {
  if (asksForChange(said)) return false;
  if (!said.contains('?')) return true;
  // (after an offer, "The consul?" is a question of its own)
  if (RegExp(r'\b(?:would you|do you want|shall i|should i|can i|mochtest|willst du|wollen sie|soll ich|veux tu|voulez vous|souhaites|quieres|quiere|vuoi|vorresti|devo)\b').hasMatch(_words(_plain(question)).join(' '))) return false;
  final words = _words(_plain(said));
  return words.isNotEmpty && words.length <= 5 && !_asksMisspelt(words.join(' ')) &&
      !const {'and', 'or', 'but', 'what', 'which', 'who', 'why', 'when', 'where', 'how', 'is', 'are', 'does', 'do', 'did', 'can', 'could', 'should', 'really', 'huh', 'hint', 'help', 'und', 'oder', 'was', 'wer', 'wie', 'wo', 'wann', 'warum', 'welche', 'welcher', 'welches', 'ist', 'sind', 'kannst', 'et', 'ou', 'quoi', 'qui', 'quel', 'quelle', 'pourquoi', 'comment', 'quand', 'y', 'que', 'quien', 'cual', 'como', 'donde', 'cuando', 'por', 'e', 'o', 'che', 'chi', 'quale', 'come', 'dove', 'quando', 'perche'}.contains(words.first);
}

/// Whether [request] is a few words about two things at once that were named before ("those two as well").
bool wantsBoth(String request) {
  final said = _words(_plain(request));
  return said.length <= 7 && !request.contains('?') && RegExp(r'\b(?:(?:those|these|the other|the) two|both|(?:die|diese|den|die anderen) (?:beiden|zwei)|beide|(?:les|ces) deux|(?:los|las|esos|esas|estos|estas) dos|amb[oa]s|(?:i|le|quei|quelle|questi|queste) due|entramb[ie])\b').hasMatch(said.join(' '));
}

/// Whether [text] has a line in it that the app tells a model about the note ("The note is called ...", "Today is ..., 2026-12-30").
bool copiesContext(String text) => RegExp(r'^\W*The note is called "|\bToday is (?:Mon|Tues|Wednes|Thurs|Fri|Satur|Sun)day, \d{4}.\d{2}.\d{2}', multiLine: true).hasMatch(text);

/// Whether [request] speaks of handwriting.
bool namesHandwriting(String request) => RegExp(r'\b(?:hand ?writ\w*|handschrift\w*|manuscrit\w*|manuscrit[oa]s?|a mano|scritt\w* a mano|calligrafia)\b').hasMatch(_plain(request));

final _notWanted = RegExp(r'^(?:(?:no|but|nein|aber|non|mais) )?(?:i (?:did not|didn t|never) (?:want|ask for|mean) (?:that|this|it|you to)\b|(?:that|this|it) (?:was not|wasn t|is not|isn t) (?:what i (?:wanted|asked|meant)|supposed to)|das (?:wollte ich|sollte) (?:\w+ )?nicht\b|ich wollte (?:das |es )?(?:\w+ )?nicht\b)');

/// Whether [request] says that the note was not to be changed ("leave the note alone, I only wanted to know"). Only asked right after an
/// answer that changed it.
bool rejectsChange(String request) {
  final said = _words(_plain(request)).join(' ');
  return _notWanted.hasMatch(said) || _leaveIt.hasMatch(said);
}

final _leaveIt = RegExp(r'\b(?:leave (?:the|my|this) (?:note|text|page) (?:alone|as it (?:is|was)|unchanged)|(?:do not|don t|not to|without) (?:change|changing|touch|touching|edit|editing) (?:the|my) note(?! (?:title|heading))|i (?:only|just) (?:wanted|want) to (?:know|ask|understand)|(?:only|just) (?:a question|asking|for me to know)|'
    r'lass (?:die|meine) notiz (?:in ruhe|wie sie (?:ist|war)|so)|(?:die|meine) notiz nicht (?:andern|aendern|verandern|veraendern)|(?:wollte|will) (?:es |das )?(?:nur|bloss) wissen|nur eine frage|'
    r'laisse (?:la|ma) note|je voulais (?:juste|seulement) savoir|ne (?:change|modifie|touche) pas (?:a )?(?:la|ma) note|deja (?:la|mi) nota|solo queria saber|no (?:cambies|toques) (?:la|mi) nota|lascia (?:stare )?(?:la|la mia) nota|volevo solo sapere|non (?:cambiare|toccare) la (?:mia )?nota)\b');
const _corrects = {
  'no', 'nope', 'not', 'shorter', 'longer', 'simpler', 'smaller', 'bigger', 'larger', 'clearer', 'instead', 'rather', 'actually', 'but', 'and', 'also', 'same', 'too', 'only', 'without', 'with', //
  'under', 'below', 'above', 'after', 'before', 'at', 'in', 'further', 'higher', 'lower', //
  'nein', 'nicht', 'doch', 'kurzer', 'kuerzer', 'langer', 'laenger', 'einfacher', 'kleiner', 'grosser', 'groesser', 'lieber', 'stattdessen', 'aber', 'und', 'auch', 'ohne', 'mit', 'unter', 'uber', 'ueber', 'nach', 'vor', 'am', 'im', 'weiter', //
  'non', 'pas', 'plus', 'moins', 'plutot', 'finalement', 'mais', 'et', 'aussi', 'sans', 'avec', 'sous', 'apres', 'avant', 'dans', 'au', //
  'mas', 'menos', 'mejor', 'pero', 'y', 'tambien', 'sin', 'con', 'bajo', 'debajo', 'despues', 'antes', 'en', 'al', //
  'piu', 'meno', 'meglio', 'invece', 'anzi', 'ma', 'anche', 'senza', 'sotto', 'sopra', 'dopo', 'prima', 'nel', 'nella', 'alla',
};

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
  for (final m in RegExp(r'((?:[^.!?;:\n]|(?<=\d)[.:](?=\d)|(?<=\d)\.(?= (?:jan|feb|mar|apr|mai|jun|jul|aug|sep|okt|nov|dez)))+)([.!?;:\n]*)').allMatches(plain)) {
    final parts = m[1]!.split(RegExp(
        // ("and then", ", then", and "and <verb> it/them/this/the ..." - a bare "and" also joins two things that are only spoken about)
        r',?\s+(?:and then|then|and also|und dann|dann|et puis|puis|y luego|luego|e poi|poi)\s+|,\s*(?=please\s|bitte\s)|\s+(?:and|und|et|y|e)\s+(?=[a-z]+(?:\s+|-)(?:it|them|this|that|these|es|ihn|sie|le|la|les|them)\b)|\s+(?:and|und|et|y|e)\s+(?=\S+(?:lo|la|los|las)\b)'));
    // ("Below the line about keys, add ...": the place comes first)
    if (_placeFirst.firstMatch(m[1]!) case final at? when !m[2]!.contains('?')) {
      final words = _words(m[1]!.substring(at.end));
      if (words.length > 1 && (_verbs.contains(words.first) || _withObject.contains(words.first)) && (_objects.contains(words[1]) || _counts.contains(words[1]))) yield (words: words, question: false);
    }
    for (var i = 0; i < parts.length; i++) {
      final words = _words(parts[i]);
      if (words.isNotEmpty) yield (words: words, question: m[2]!.contains('?'));
      // ("Explain the first line and delete the second.": the second half is a request of its own)
      if (!m[2]!.contains('?') && !_asksFirst.hasMatch(parts[i].trim())) {
        for (final also in _alsoDo.allMatches(parts[i])) {
          yield (words: _words(parts[i].substring(also.start).replaceFirst(RegExp(r'^\W*(?:and|und|et|y|e)\s+'), '')), question: false);
        }
      }
      // ("The homework is done, take it out.": what is the matter, and then the request)
      if (m[2]!.contains('?') || !_matter.hasMatch(parts[i].trim())) continue;
      for (final later in parts[i].split(',').skip(1)) {
        final words = _words(later);
        if (words.isNotEmpty) yield (words: words, question: false);
      }
    }
  }
}

/// A verb of change with what it is about, after an "and".
final _alsoDo = RegExp(r'(?:,\s*|\s)(?:and|und|et|y|e)\s+(?:move|delete|remove|add|insert|put|replace|rename|correct|fix|verschiebe?|losche?|loesche?|entferne?|erganze?|ergaenze?|fuge?|ersetze?|korrigiere?|deplace|supprime|ajoute|remplace|corrige|renomme|mueve|borra|elimina|anade|agrega|reemplaza|sposta|cancella|aggiungi|sostituisci|correggi)\s+(?:the|a|an|my|this|these|those|die|den|das|der|eine?n?|meine?n?|le|la|les|une?|ma|mes|el|los|las|una|mi|mis|il|lo|i|gli)\s');

/// What is asked about doing something, which is no request to do it ("how do I select a line and delete the ...").
final _asksFirst = RegExp(r'^(?:how|what|why|when|where|which|who|can i|should i|wie|was|warum|wann|wo|comment|pourquoi|como|por que|come|perche)\b|\b(?:how (?:to|do|does|can|you)|ways? to|wie (?:man|ich)|comment|como|come (?:si|posso)|what it means|difference|steps to)\b');

/// A message that says of something of the note what is the matter with it, before the first comma.
final _matter = RegExp(r'^(?:(?:the|this|that|these|those|my|one|two|an|a|ein|eine|zwei|un|une|una|uno|unas|unos|alguna|deux|die|der|das|diese|dieser|dieses|meine|mein|le|la|les|ce|cette|ma|mon|el|los|las|esta|este|il|lo|i|gli|questo|questa) (?:\w+ ){0,4}?|that |it |das |es |c )'
    r'(?:is|are|was|were|has|s|ist|sind|war|hat|steht|stehen|fehlt|est|sont|son|e|mal)\b[^,]*,|^esta mal,|^e sbagliat[oa],|^(?:(?:mir|uns|es) (?:fehlt|fehlen)|il manque|manca|falta|faltan|mancano)\b[^,]*,|^(?:in (?:der|dem)|im|bei|unter)\b[^,]*\b(?:fehlt|fehlen|ist|sind|steht)\b[^,]*,|'
    // ("I have read up to page 27, update the homework.")
    r'^(?:i (?:have|ve|had|just|already|did|finished|read|got)|ich (?:habe|hab|bin|hatte)|j ai|je suis|he|ya he|ho|sono)\b[^,]*,');

/// A message that starts with a place, up to the comma after it.
final _placeFirst = RegExp(r'^\s*(?:(?:and|then|please|now|also|und|bitte|et|puis|y|luego|e|poi) )?'
    r'(?:below|under|underneath|beneath|above|over|after|before|behind|next to|beside|between|at|in|on|to(?= (?:the|this|that|my)\b)|'
    r'unter|unterhalb|uber|ueber|oberhalb|nach|vor|hinter|neben|zwischen|am|im|bei|an|zu|'
    r'sous|dessous|au|aux|apres|avant|entre|dans|a|en|sur|debajo|bajo|encima|despues|antes|al|tras|sotto|sopra|dopo|prima|tra|nel|nella|alla)\b[^,]*,\s*(?:(?:please|bitte|s il te plait|por favor|per favore)\s+)?');
const _counts = {'one', 'two', 'three', 'another', 'more', 'einen', 'zwei', 'drei', 'noch', 'deux', 'trois', 'dos', 'tres', 'due', 'tre', 'un', 'text', 'new'};

/// "Call this note ...": a name for the note, a section or a page. ("Name the three joins" is a question.)
final _naming = RegExp(r'^title (?:it|this) \w+|^(?:call|name|title) (?:this|the|my) (?:\w+ )?(?:note|section|heading|page|document|chapter)\b|'
    r'^(?:nenne?|betitle) (?:diese|die|meine|den|das|diesen) (?:\w+ )?(?:notiz|seite|abschnitt|uberschrift|ueberschrift|dokument|kapitel)\b|'
    r'^(?:appelle|nomme|intitule)z? (?:cette|la|ma|ce|le) (?:\w+ )?(?:note|page|section|titre|document|chapitre)\b|'
    r'^(?:llama|nombra|titula) (?:a )?(?:esta|la|mi|este|el) (?:\w+ )?(?:nota|pagina|seccion|titulo|documento|capitulo)\b|'
    r'^(?:chiama|nomina|intitola) (?:questa|la|mia|questo|il) (?:\w+ )?(?:nota|pagina|sezione|titolo|documento|capitolo)\b');

/// What is asked to be done with the text of the note where it stands ("translate that section, right there in the note"). Without
/// such a place these are questions, answered in the conversation.
final _inPlace = RegExp(r'\b(?:in place|(?:right|directly|straight) (?:there |here )?(?:in|into) (?:the|my|this) (?:note|text|document)|'
    r'direkt (?:dort |hier )?(?:in der|in die|in meiner|in meine|im) (?:notiz|text|dokument)|'
    r'directement dans (?:la|ma|le|mon) (?:note|texte|document)|directamente en (?:la|mi|el) (?:nota|texto|documento)|'
    r'direttamente (?:nella|nel) (?:mia |mio )?(?:nota|testo|documento))\b');
const _onText = {
  'translate', 'summarise', 'summarize', 'explain', 'expand', 'answer', 'solve', 'list', 'define', 'complete', 'ubersetze', 'uebersetze', 'ubersetz', //
  'fasse', 'erklare', 'erklaere', 'beantworte', 'lose', 'loese', 'traduis', 'traduisez', 'resume', 'explique', 'reponds', 'traduce', 'explica', 'responde', //
  'resuelve', 'traduci', 'riassumi', 'spiega', 'rispondi', 'risolvi',
};

/// The parts of a note, as requests name them (without accents; the plural and other endings are allowed by what follows them).
const _part = r'(?:note|section|introduction|conclusion|paragraph|sentence|line|list|heading|title|bullet|point|row|column|word|page|text|task|to do|todo|item|example|definition|abbreviation|entry|entries|box|topic|chapter|caption|'
    r'notiz|abschnitt|absatz|absatze|satz|satze|zeile|liste|uberschrift|ueberschrift|titel|punkt|stichpunkt|spalte|wort|worter|seite|aufgabe|beispiel|kapitel|definition|'
    r'phrase|paragraphe|ligne|titre|puce|colonne|mot|tache|exemple|definition|chapitre|'
    r'nota|seccion|parrafo|frase|linea|lista|titulo|punto|columna|palabra|pagina|tarea|casilla|ejemplo|definicion|texto|'
    r'sezione|paragrafo|riga|titolo|colonna|parola|compito|compiti|casella|esempio|definizione|testo)(?:s|es|n|en|e|i)?';
const _than = r'(?:shorter|longer|simpler|clearer|bigger|smaller)';

/// Requests that take more than their first word to tell: "get rid of the last paragraph", "bring some order into this", "give this note
/// a title", "I'd like a heading above the list". Not for questions.
final _phrases = [
  // English
  r'^(?:get rid of|leave out|take out|cross out|strike out|spell out|check off|tick off|jot (?:it |that |this |them )?down|note (?:it |that |this |them )?down|write down) \w+|^(?:jot|note|write) (?:it|this|that|them) down\b',
  '^(?:cut|drop|combine|copy|switch|separate|fill|group(?! (?:theory|theoretic|actions?|homomorphisms?)\\b)|structure) (?:\\w+ ){0,4}?$_part\\b(?! (?:for me|in your)\\b)',
  '^(?:take|leave) (?:\\w+ ){0,4}?$_part out\\b|^include (?:a|an|another) (?:\\w+ ){0,2}?$_part (?:under|below|above|after|before|at)\\b',
  r'^break (?:the|this|that|it|each|every) (?:\w+ ){0,3}?(?:up )?into\b(?!.*\bfor me\b)|^flip the (?:order|list|rows|lines|columns)\b|^structure (?:it|this)$',
  '^join (?:\\w+ ){0,4}?$_part\\b',
  r'^(?:cut|break) (?:this|that|it) (?:up|down) (?:in|to)(?:to)? ',
  r'^(?:fill (?:in|out)|complete) (?:the|my|all|every|these) (?!blank\b)',
  r'^fill (?:the|this|my) (?:\w+ ){0,3}(?:table|gap|blanks|definition)s?\b',
  r'^(?:check|uncheck|tick|untick) (?:the|this|that) (?:\w+ ){0,2}(?:box|to do|todo|task)\b',
  r'^(?:start|begin) (?:a|another) new (?:section|paragraph|page|list|line|heading|table)\b',
  r'^(?:bring|get|put) (?:some |more |a bit of )?(?:order|structure) (?:in|into|to)\b|^bring (?:the|this|these|my|both|all) .*\b(?:together|into|in|to|under|above|below)\b',
  r'^give (?:it|this|that|the|my|each|every) (?:\w+ ){0,3}?(?:a|an|some|better|new) (?:\w+ ){0,2}(?:title|name|heading|structure|caption)s?\b',
  r'^(?:use|clarify|summari[sz]e|include) .*\bin (?:this|my) note$',
  r'^i (?:d like|would like|want|need) (?:a|an|another|some) (?:\w+ ){0,2}(?:heading|title|table|list|line|section|sentence|example|paragraph|box)s? (?:\w+ ){0,6}?(?:above|below|under|before|after|at the (?:end|start|top|bottom)|in (?:the|my|this) note)\b',
  r'^i (?:d like|would like|want|need) (?:the|my|this|these|it) (?:\w+ ){0,5}?(?:to be )?(?:sorted|shorter|longer|simpler|clearer|deleted|removed|gone|moved|bold|numbered|underlined|corrected|fixed)$',
  // ("I want this as a table"; "I need a table of this for tomorrow" is none)
  r'^i (?:d like|would like|want) (?:this|that|it|these|them|everything|all (?:of )?(?:this|that|it)|the (?:note|words|lines|text|list)) as (?:a|an|one) (?:\w+ ){0,2}(?:table|list|paragraph|text|checklist)\b',
  r'^ich (?:will|mochte|moechte|hatte|haette) (?:das|es|alles|dies|die (?:notiz|liste|zeilen|worter|woerter)) (?:hier )?(?:gern |gerne |lieber )?als (?:\w+ )?(?:tabelle|liste|stichpunkte|text|absatz|checkliste)\b',
  // ("the section about transactions should come first")
  '^(?:the|this|that|my) (?:\\w+ ){0,3}?$_part (?:\\w+ ){0,5}?(?:should|must|has to|needs to|ought to|belongs) (?:come |go |be |stand |sit |move )?(?:first|last|before|after|above|below|under|at the (?:very )?(?:top|end|start|bottom|beginning))\\b',
  '^(?:der|die|das|dieser|diese|dieses) (?:\\w+ ){0,3}?$_part (?:\\w+ ){0,5}?(?:soll|sollte|muss|gehort|gehoert) (?:\\w+ ){0,3}?(?:zuerst|zuletzt|nach oben|nach unten|an den anfang|ans ende|vor|nach|uber|ueber|unter)\\b',
  r'^take (?:one|two|both|either|it|that|this|them|the) (?:\w+ ){0,4}?away$',
  // ("and now in the note, please")
  r'^(?:(?:and|but|now|then|also|please|put|write) )*(?:in|into|to) (?:the|my|this) (?:note|notes|document)(?: (?:please|now|too|as well|then|instead))*$',
  r'^(?:(?:und|aber|jetzt|nun|dann|auch|bitte) )*(?:in|zu) (?:die|der|meine|meiner|diese|dieser) notiz(?: (?:bitte|jetzt|auch|dann))*$',
  r'^(?:(?:et|mais|maintenant|aussi) )*dans (?:la|ma|cette) note(?: (?:maintenant|aussi|s il te plait|stp|svp))*$|^(?:(?:y|pero|ahora|tambien) )*en (?:la|mi|esta) nota(?: (?:ahora|tambien|por favor))*$|^(?:(?:e|ma|ora|anche) )*(?:nella|in) (?:mia |questa )?nota(?: (?:ora|adesso|anche|per favore))*$',
  // ("the next meeting is one day later", "das Treffen ist um eine Stunde verschoben")
  r'^(?:the|our|my) (?:\w+ ){1,4}?(?:is|was|has been|got|will be) (?:now )?(?:(?:moved|postponed|cancelled|canceled|rescheduled|brought forward|pushed back)\b|(?:\w+ ){1,2}(?:minutes?|hours?|days?|weeks?) (?:later|earlier)\b)',
  r'^(?:der|die|das|unser|unsere|mein|meine) (?:\w+ ){1,4}?(?:ist|wird|wurde|findet) (?:\w+ ){0,5}?(?:verschoben|abgesagt|vorverlegt|(?:minuten?|stunden?|tage?|wochen?) (?:spater|spaeter|fruher|frueher))(?: \w+)?$',
  r'^there should be (?:a|an|another) (?:\w+ ){0,2}(?:heading|title|table|list|line|section|sentence|example|paragraph)\b',
  '^(?:the|this|my) (?:\\w+ ){0,3}?$_part (?:should|must|needs to|has to|ought to) be (?:called|named|renamed|deleted|removed|moved|$_than)\\b|^the title (?:should|must) be ',
  '^(?:the|this|my) (?:\\w+ ){0,3}?$_part needs? (?:a |an |some |more |better )*(?:heading|title|structure|order|table|example)s?\\b',
  r'^(?:log|record|enter|register) (?:another|a|an|one more|the|that|this|[0-9]\w*) (?:\w+ )*?(?:for|in|into|under|measurement|value|entry|row|result|date)\b|^record that ',
  '^give me (?:one more|another|an extra|a new) (?:\\w+ ){0,2}?$_part (?:\\w+ ){0,3}?(?:in|under|below|above|at|for) ',
  r'^(?:stick|slot|tack|squeeze|pop|drop) (?:a|an|another|the|this|that|it|in|on|onto) (?:\w+ ){0,5}?(?:on|onto|in|into|at|under|below|above|after|before|about)\b|^(?:slot|tack|squeeze) (?:in|on) ',
  '^(?:throw|chuck|cut) (?:out|away) (?:the|this|that|all|every|my) (?:\\w+ ){0,3}?$_part\\b',
  '^(?:pull|push|bump) (?:the|this|that|it|my) (?:\\w+ ){0,5}?(?:up|down|to the (?:top|end|bottom|start)|above|below|under)\\b',
  '^(?:tighten|flesh|beef|spruce|smarten) (?:up |out )?(?:the|this|that|it|my) ?(?:\\w+ ){0,4}?(?:$_part)?(?: up| out)?\$',
  r'^double the (?:space|spacing|gap)\b',
  // (back to how it was; "go back to the previous question" is none)
  r'^(?:take|put|bring|change|turn|switch|set) (?:that|it|this|everything|all of it|all that) back\b|^bring back (?:the|my) (?:\w+ )?(?:version|text|table|section|paragraph|list|line|heading|note)\b',
  r'^(?:go|get|return|switch|roll) back to (?:the|my|that) (?:\w+ )?(?:version|state|text)\b|^(?:(?:actually|ok|okay|no|please|sorry|hmm) )*(?:go|get|return|switch|change|take|put|bring|set) (?:it |this |that |everything |all of it |the note |all )?back to (?:how|the way) (?:it|this|that|the note|everything|things) (?:was|were|looked|stood)\b|^roll (?:that|it|this|everything) back\b',
  r'^(?:geh |zuruck |zurueck |wieder ){1,2}(?:zur|zum|zu der) (?:\w+ )?(?:version|fassung|stand)\b',
  r'^(?:(?:bitte|nein|ok|doch) )*(?:mach|mache|stell|stelle|setz|setze|andere|aendere|bring) (?:\w+ ){0,3}?(?:wieder|zuruck|zurueck)?\s?(?:so )?wie (?:es |das |die notiz |sie |alles )?(?:am anfang|vorher|zuvor|zu beginn|es war|es vorher war|es am anfang war|ganz am anfang|ursprunglich|urspruenglich)\b',
  r'^remets? (?:tout |le |la |les |ca )?(?:\w+ )?comme avant\b|^revien[st] a la version\b|^(?:vuelve|volver) a la version\b|^torna alla versione\b',
  r'^reverse (?:the|this|that|my) (?:order|list|rows|columns|lines|steps|words)\b',
  // ("Use g instead of a", "it should say g, not a")
  r'^use \w+(?: \w+)? instead of \w+|^(?:it|this|that|there) should (?:say|read|be|have been) \w+(?: \w+){0,3} (?:not|instead of) \w+|^(?:statt|anstatt|anstelle von) \w+(?: \w+)? (?:soll|sollte|muss) .*\b(?:stehen|heissen|sein)$',
  r'^don t forget to (?:add|write|put|mention|include|insert|note)\b|^(?:(?:would|do) you )?mind (?:adding|writing|fixing|correcting|changing|removing|deleting|moving|putting|making (?:it|this|the|that)|renaming|sorting|shortening)\b',
  r'^i (?:d like|would like|want) (?:the|my|a|an) (?:\w+ ){1,4}(?:at|on|to) the (?:very )?(?:top|bottom|start|end|beginning)$',
  r'^(?:everything|all of it|the (?:whole )?note|the whole thing) in(?:to)? (?:english|german|french|spanish|italian)\b',
  // (a whole note is translated where it stands)
  '^translate (?:the|my|this) (?:whole |entire |complete )?(?:note|document)\\b(?!.*\\bfor me\\b)|^(?:ubersetz|uebersetz)e? (?:die|meine|diese) (?:ganze )?notiz\\b|^traduis (?:toute )?(?:la|ma|cette) note\\b|^traduce (?:toda )?(?:la|mi|esta) nota\\b|^traduci (?:tutta )?(?:la|questa) nota\\b',
  // (what is written about the note, with a place in it to write it to)
  r'^(?:summari[sz]e|explain|define|translate|answer|list) .*\b(?:below|under|underneath|above|next to|beside) (?:it|that|this|them|the \w+)$',
  // ("Beantworte die Frage, direkt darunter"; "responde en la nota a la pregunta". "Answer the question in the note" may be a question that is in the note)
  r'^(?:answer|solve|translate|explain|summari[sz]e|define) .*\b(?:right|directly|just|straight) (?:below|under|underneath|beneath)(?: it)?(?: in (?:the|my|this) note)?$|^answer in (?:the|my|this) note\b',
  r'^(?:beantworte|lose|loese) .*\b(?:darunter|drunter|dahinter|daneben)(?: in (?:der|die|meiner|meine) notiz)?$|^(?:erklare|erklaere|ubersetze|uebersetze|fasse|definiere) .*\b(?:direkt|gleich|unmittelbar) (?:darunter|drunter|dahinter|daneben)$|^(?:beantworte|antworte) in (?:der|meiner|dieser) notiz\b',
  r'^(?:reponds|repondez|resous|traduis|explique|resume) .*\b(?:juste|directement) (?:en |au )?dessous$|^(?:reponds|repondez) dans (?:la|ma|cette) note\b',
  r'^(?:responde|contesta|resuelve|traduce|explica|resume) .*\b(?:justo|directamente) (?:debajo|abajo)$|^(?:responde|contesta) en (?:la|mi|esta) nota\b',
  r'^(?:rispondi|risolvi|traduci|spiega|riassumi) .*\b(?:subito|direttamente|proprio) sotto$|^rispondi (?:nella|in questa) (?:mia )?nota\b',
  // (without a verb of change: "the last line can go", "all headings bold", "a title, please", "one more example under Joins")
  '^(?:the|this|that|my) (?:\\w+ ){0,3}?$_part (?:can|should|must|has to|may) (?:go|come out|disappear)\$|^you (?:can|may|should) (?:delete|remove|take out|cut|drop) (?:the|this|that|my) ',
  '^(?:der|die|das|diese|dieser|dieses) (?:\\w+ ){0,3}?$_part (?:kann|soll|sollte|muss|darf) (?:weg|raus|\\w+ heissen|x heissen|\\w+ lauten)\$',
  '^(?:la|le|les|cette|ce) (?:\\w+ ){0,3}?$_part (?:\\w+ )?(?:peut|peuvent|doit) (?:partir|disparaitre|sauter)\$',
  '^(?:all|every|both|the|alle|die|das|der|beide) (?:\\w+ ){0,3}?$_part (?:\\w+ )?(?:in )?(?:bold|italic|italics|underlined|bigger|smaller|fett|kursiv|unterstrichen|grosser|groesser|kleiner|please bold|bitte fett)\$|^bold $_part\\b',
  r'^(?:a|an|einen|eine|un|une|una) (?:\w+ )?(?:title|heading|titel|uberschrift|ueberschrift|titre|titulo|titolo)(?: please| bitte| s il te plait| por favor| per favore)?$',
  r'^(?:one more|another|ein|eine|einen|encore un|encore une|otro|otra|un altro|un altra) (?:\w+ ){1,3}(?:under|below|above|after|unter|uber|ueber|nach|sous|apres|debajo|despues|sotto|dopo) \w+',
  '^(?:termine|finis|complete|termina|finisci|completa) (?:la|le|les|el|il|cette|ce|esta|este|questa|questo) (?:\\w+ )?$_part\\b',
  r'^(?:weave|work|build|fit|blend) (?:this|that|it|them|these) (?:\w+ )?in(?:to)? ',
  r'^(?:andere|aendere) \w+(?: \w+)? (?:auf|in|zu) \w+|^mach(?:e)? aus (?:\w+ ){1,4}(?:ein|eine|einen) \w+|^gib (?:den|allen|jedem|jeder) (?:\w+ ){1,3}(?:titel|namen|uberschrift|ueberschrift|uberschriften|ueberschriften|nummern)\b',
  // (into the note, by whatever verb: "save that to my note", "salva questo nella nota")
  r'^(?!(?:look|search|find|check|see|read|is|are|was|stay|believe|trust|refer|quote|show|tell|explain|what|which|where|how|why|who|when|do|does|did)\b)[a-z]+ (?:this|that|it|them|these|those|your answer|the answer|the result) (?:\w+ ){0,3}?(?:in|into|to|onto) (?:the|my|this) notes?\b',
  r'^(?:das|es|dies|die antwort|deine antwort|das ergebnis) (?:soll|sollte|muss|gehort|gehoert|kommt|kann|darf) (?:\w+ ){0,3}?(?:in|zu) (?:die|meine|der|meiner|diese) notiz(?:en)?\b',
  r'^(?:pasa|guarda|copia|salva|porta|sauvegarde|copie|garde) (?:esto|eso|questo|quello|ca|cela|ceci) (?:a|en|nella|nelle|nei|dans) (?:la|mi|mis|mia|mie|ma|mes|miei)? ?(?:note|nota|notas|appunti)\b',
  // ("That belongs under Joins")
  r'^(?:this|that|it|these|those) (?:belongs?|should go|goes|must go|has to go|needs to go) (?:\w+ ){0,2}?(?:under|below|above|in|into|to|at|after|before|on|next)\b',
  r'^(?:das|es|dies|der satz|die zeile|der punkt) (?:gehort|gehoert|kommt|soll|sollte|muss) (?:\w+ ){0,2}?(?:unter|uber|ueber|nach|vor|ans|an den|an das|ganz|zu|zum|zur) (?!pruf|vor\b)',
  r'^(?:ca|cela|ceci) (?:va|doit aller) (?:sous|dans|apres|avant|au|a la)\b|^(?:esto|eso) (?:va|debe ir) (?:debajo|en|al|despues|antes|bajo)\b|^(?:questo|quello) va (?:sotto|in|nella|nel|dopo|prima|alla)\b',
  // ("The exam info should be at the very top", "Steps 2 and 3 are in the wrong order", "Jo und Alex tauschen ihre Aufgaben")
  r'^(?!(?:who|what|which|where|why|how|when|does|do|is|are|if)\b)(?:\w+ ){1,8}?(?:should|must|has to|have to|needs? to|ought to) (?:be|go|come|stand|move) (?:right |up |down )?(?:at the (?:very )?(?:top|end|bottom|start|beginning)|first|last)$',
  r'^(?!(?:wer|was|wo|warum|wie|wann|welche[rsn]?|ob)\b)(?:\w+ ){1,8}?(?:soll|sollte|sollen|sollten|muss|mussen|muessen|gehort|gehoren|gehoert|gehoeren) (?:ganz |noch )?(?:nach oben|nach unten|oben|unten|an den anfang|ans ende|zuoberst|zuunterst)(?: hin| stehen)?$',
  r'^(?!(?:who|what|which|where|why|how|when|do|are|if)\b)(?:\w+ ){1,8}?(?:is|are) in the wrong (?:order|place)$',
  r'^(?!(?:wer|was|wo|warum|wie|wann|welche[rsn]?|ob)\b)(?:\w+ ){1,8}?(?:ist|sind|steht|stehen) (?:in der falschen reihenfolge|am falschen ort|an der falschen stelle)$',
  r'^(?!(?:qui|que|quoi|pourquoi|comment|quand|ou)\b)(?:\w+ ){1,8}?(?:est|sont) (?:dans le mauvais ordre|au mauvais endroit)$',
  r'^(?!(?:quien|que|por|como|cuando|donde)\b)(?:\w+ ){1,8}?(?:esta|estan) en (?:el orden equivocado|el lugar equivocado|orden equivocado)$',
  r"^(?!(?:chi|che|perche|come|quando|dove)\b)(?:\w+ ){1,8}?(?:e|sono) (?:nell ordine sbagliato|nel posto sbagliato)$",
  r'^\w+ (?:and|und|et|y|e) \w+ (?:swap|switch|trade|tauschen|echangent|intercambian|scambiano) (?:their|ihre|leurs|sus|i loro) \w+$',
  // ("I want the section Spread before the example")
  '^i (?:want|would like|d like|need) (?:the|my|this|these) (?:\\w+ ){0,3}?$_part (?:\\w+ ){0,4}?(?:to (?:come|be|go|stand) )?(?:before|after|above|below|under|between|next to|first|last|at the)\\b',
  // ("Check my numbers and correct the note if one is wrong")
  r'^(?:check|verify|proofread|review|reread|read|go through|look through) .*\band (?:correct|fix|change|update|adjust|repair) (?!me\b)',
  r'^(?:prufe?|pruefe?|kontrolliere?|lies|geh|uberprufe?|ueberpruefe?) .*\bund (?:korrigiere?|verbessere?|berichtige?|andere|aendere) (?!mich\b)',
  r'^(?:verifie|verifiez|relis|relisez|controle|controlez) .*\bet (?:corrige|corrigez|change|changez|modifie|modifiez) |^(?:revisa|comprueba|verifica|repasa) .*\by (?:corrige|cambia|arregla) |^(?:controlla|verifica|rivedi|rileggi) .*\be (?:correggi|cambia|sistema) ',
  // ("Das Forum machen wir doch erst am Dienstag", "we are doing the museum on Tuesday instead": a plan that changed)
  r'^(?!(?:was|wann|wo|wer|wie|warum|wieso|welche|welcher|welches)\b)(?:\w+ ){1,6}?(?:wir|ich) (?:\w+ ){0,3}?(?:doch|lieber|stattdessen|erst|schon) (?:\w+ ){0,3}?(?:am|um|an|im|nachsten?|naechsten?|morgen|ubermorgen)\b',
  r'^(?:we|i) (?:are|re|will|ll|m|am) (?:\w+ ){1,8}?(?:on|at|in|next) (?:\w+ ){1,4}?instead$',
  // ("The room changed to B22", "Der Termin ist jetzt am Freitag": something the note has is another now)
  r'^(?:the|my|our) (?:\w+ ){1,4}?(?:has |have |was |were |got |is |are )?(?:been )?(?:changed|moved|postponed|rescheduled|renamed) (?:to|by|until|from) \w+',
  r'^(?:the|my|our) (?:deadline|exam|test|room|date|time|meeting|lecture|class|appointment|address|price|due date) (?:is|are) now \w+',
  r'^(?:der|die|das|mein|meine|unser|unsere) (?:\w+ ){1,4}?(?:wurde|wurden) (?:auf|nach|in|um) (?:\w+ ){1,5}?(?:verschoben|verlegt|geandert|geaendert)$',
  r'^(?:der|die|das|mein|meine|unser|unsere) (?:termin|prufung|pruefung|raum|zimmer|datum|abgabe|sitzung|vorlesung|test|adresse|preis) (?:ist|findet) (?:jetzt|neu|nun) \w+',
  r'^(?:le|la|les|l|mon|ma|notre) (?:\w+ ){1,4}?(?:a ete|est) (?:deplacee?|reportee?|changee?|repoussee?) (?:a|au|en|pour|dans) \w+',
  r'^(?:el|la|los|las|mi|nuestr[oa]) (?:\w+ ){1,4}?(?:se ha (?:cambiado|movido|aplazado)|ha cambiado|cambio|se cambio) (?:a|al|para) \w+',
  r'^(?:il|lo|la|l|il mio|la mia) (?:\w+ ){1,4}?(?:e stat[oa]|e) (?:spostat[oa]|cambiat[oa]|rinviat[oa]) (?:a|al|alla|in) \w+',
  // ("Échange lundi et mardi", "Alphabetical sources, please", "The example is missing the push at the end")
  r'^(?:echange|echangez|inverse|inversez|intervertis|intercambia|scambia|inverti) (?:\w+ ){1,4}?(?:et|y|e) \w+',
  r'^alphabetical(?:ly)? (?:\w+ ){0,3}\w+$',
  r'^(?!(?:who|what|which|where|why|how|when|if)\b)(?:the|my|this) (?:\w+ ){0,3}?(?:example|list|table|section|note|summary|paragraph|definition|formula) (?:is|are) (?:still )?missing (?:the|a|an|its) \w+',
  // ("Rends le dernier argument plus convaincant", "Mach den Schluss überzeugender")
  r'^(?:rends|rendez) (?:le|la|les|l|mon|ma|mes|ce|cette) (?:\w+ ){1,6}?(?:plus|moins) \w+',
  r'^(?:mach|mache|macht) (?:den|die|das|meinen|meine|mein|diesen|diese|dieses) (?:\w+ ){1,6}?(?:\w{3,}er|weniger \w+|mehr \w+)$',
  r'^(?:haz|hazlo|haga) (?:el|la|los|las|mi|mis|este|esta) (?:\w+ ){1,6}?(?:mas|menos) \w+',
  r'^(?:rendi|renda|fai) (?:il|la|lo|l|i|gli|le|mio|questo|questa) (?:\w+ ){1,6}?(?:piu|meno) \w+',
  // ("Smallest interval first, please")
  r'^(?:the )?(?:newest|oldest|latest|earliest|shortest|longest|smallest|largest|biggest|highest|lowest|easiest|hardest) (?:\w+ ){0,2}?first(?: please)?$',
  r'^(?:der |die |das )?(?:neueste|alteste|aelteste|kurzeste|kuerzeste|langste|laengste|kleinste|grosste|groesste|hochste|hoechste)[nrs]? (?:\w+ ){0,2}?zuerst(?: bitte)?$',
  r'^(?:le|la|les) plus (?:recente?|ancienne?|court|courte|long|longue|petit|petite|grand|grande)s? (?:\w+ ){0,2}?(?:d abord|en premier)(?: \w+){0,4}$',
  r'^i (?:d like|would like|want) (?:the|my|this) (?:note|text|page|document) to (?:have|be|start|end|begin|include|contain|use)\b',
  r'^balance .*\bin (?:the|my|this) note$',
  // ("Method belongs to the main part, at the end": a line of the note that is named, and where it is to be)
  '^(?!(?:who|what|which|where|why|how|when|does|do|is|are|i|you|we|say|tell|explain)\\b)(?:\\w+ ){1,6}?(?:belongs?|should go|has to go|must go|needs to go) (?:to|in|into|under|below|above|at|after|before|with|on) (?:\\w+ ){0,5}?(?:$_part|parts?|end|top|bottom|start|beginning)\$',
  r'^(?!(?:wer|was|welche|welcher|welches|wo|warum|wieso|wie|wann|ich|du|wir|sag|erklare)\b)(?:\w+ ){1,6}?(?:gehort|gehoert|gehoren|gehoeren) (?:\w+ ){0,2}?(?:in|zu|zum|zur|unter|uber|ueber|nach|vor|ans|an|hinter) (?:\w+ ){0,5}?(?:abschnitt|absatz|teil|hauptteil|einleitung|schluss|liste|punkt|kapitel|ende|anfang|oben|unten|zeile|uberschrift|ueberschrift)$',
  r'^(?!(?:qui|que|quoi|quel|quelle|ou|pourquoi|comment|quand)\b)(?:\w+ ){1,6}?(?:doit aller|devrait aller|va) (?:dans|sous|apres|avant|a la|au) (?:\w+ ){0,5}?(?:section|partie|liste|introduction|conclusion|fin|debut|titre|paragraphe)(?: \w+)?$',
  r'^(?!(?:quien|que|cual|donde|por|como|cuando)\b)(?:\w+ ){1,6}?(?:va|debe ir|deberia ir) (?:en|bajo|debajo|despues|antes|al) (?:\w+ ){0,5}?(?:seccion|parte|lista|introduccion|conclusion|final|principio|parrafo)(?: \w+)?$',
  r'^(?!(?:chi|che|quale|dove|perche|come|quando)\b)(?:\w+ ){1,6}?(?:va|deve andare|dovrebbe andare) (?:in|nella|nel|sotto|dopo|prima|alla) (?:\w+ ){0,5}?(?:sezione|parte|lista|introduzione|conclusione|fine|inizio|paragrafo)(?: \w+)?$',
  // ("Start the note with a definition", "keep only the headings", "clear the page")
  '^(?:start|begin|end|finish|close|open|wrap up|round off) (?:the|my|this|each|every) (?:\\w+ ){0,2}?$_part (?:\\w+ )?with\\b',
  r'^(?:keep|leave) (?:only|just|nothing but) (?:the|this|that|my) (?!note\b)\w+(?: \w+){0,3}$',
  '^(?:empty|clear|wipe|halve|spellcheck|spell check|colou?r|declutter) (?:the|this|my|all|every|both) (?:\\w+ ){0,3}?(?:$_part|notes|everything)\\b|^(?:spellcheck|spell check|halve) (?:this|it|that)\\b',
  r'^fill (?:in )?(?:the|all|every|those) (?:\w+ ){0,2}(?:cells?|fields?|gaps?|holes?|rows?|columns?|blanks)\b',
  r'^(?:i|we) (?:need|want) (?:a|an|another|one more) (?:\w+ ){0,2}?(?:column|row|heading|title|bullet|subheading)\b',
  r'^(?:change|switch) (?!to\b|of\b|in\b|over\b)\w+(?: \w+){0,3} (?:to|into|for) \w+|^(?:\w+ ){1,4}(?:should|must) (?:be|become|read|say) (?:\w+ ){1,4}everywhere$',
  // ("Note que l'examen est vendredi")
  r'^(?:note|notez|anota|apunta|annota|segna) (?:que|che) ',
  // ("The date is wrong, it should be 18 April": what the note says is to be put right. Not what the assistant said)
  r'^(?:the|this|that|my) (?!(?:\w+ )?(?:answer|reply|response|explanation)\b)(?:\w+ ){1,8}?(?:is|was|are|were) (?:wrong|incorrect|not right|not correct|false) (?:it|that|they|the|should|must|make)\b',
  r'^(?:die|der|das|diese|dieser|dieses|mein|meine) (?!(?:\w+ )?(?:antwort|erklarung|erklaerung)\b)(?:\w+ ){1,8}?(?:ist falsch|sind falsch|war falsch|stimmt nicht|stimmen nicht|ist nicht richtig) (?:es|er|sie|das|die|der|richtig|korrekt|sondern)\b',
  r'^(?:le|la|les|ce|cette|mon|ma) (?!(?:\w+ )?(?:reponse|explication)\b)(?:\w+ ){1,8}?(?:est|sont) (?:faux|fausse|fausses|incorrect|incorrecte) (?:c|ce|il|elle|le|la)\b',
  r'^(?:el|la|los|las|mi|este|esta) (?!(?:\w+ )?(?:respuesta|explicacion)\b)(?:\w+ ){1,8}?(?:esta mal|es incorrect[oa]) (?:es|era|son|eran|debe|el|la)\b',
  r'^(?:il|lo|la|i|le|questo|questa) (?!(?:\w+ )?(?:risposta|spiegazione)\b)(?:\w+ ){1,8}?e (?:sbagliat[oa]|errat[oa]) (?:e|era|sono|erano|il|la|deve)\b',
  // German
  // ("Trag noch eine Messung ein", "häng unten einen Satz an": the verb is in two parts)
  r'^(?:trag|trage|bau|baue|hang|hange|haeng|haenge|fug|setz|setze|schreib|ruck|rucke) (?!mir\b|dich\b|uns\b)(?:\w+ ){1,12}(?:ein|an|dazu|hinzu|dahinter|davor|darunter|daruber|drunter|druber)$',
  '^(?:mach|mache|setz|setze) (?:noch )?(?:ein|eine|einen) (?:\\w+ ){0,3}?$_part (?:dazu|hinzu|dahinter|darunter|dahin|davor)\$',
  r'^(?:nimm|nehm) (?:\w+ ){1,8}(?:mit auf|auf)$|^formuliere? (?!mir\b)(?:\w+ ){1,8}(?:um|neu)$|^fass(?:e)? (?:den|die|das|diesen|diese|dieses|es) (?:\w+ ){0,4}?(?:kurzer|kuerzer|knapper)\b',
  '^tausche? (?:\\w+ ){0,3}?$_part\\b',
  '^bring(?:e)? (?:das|es|die|den|sie|ihn) .*\\bin (?:eine|einen|ein) (?:\\w+ )?(?:$_part|tabelle|form)',
  r'^dreh(?:e)? (?:die|das|den) (?:\w+ ){0,3}um$|^fass(?:e)? (?:die )?(?:beiden|beide|zwei|drei|alle) (?:\w+ ){1,3}(?:zusammen|zu einer|zu einem|in eine)\b|^trenn(?:e)? (?:die|den|das|diese|diesen|dieses) \w+|^nummeriere? (?:die|den|das|alle|diese) \w+',
  r'^(?:trag|trage) .*\bein$|^(?:hang|hange|haeng|haenge) .*\b(?:ans|an den|an die|an das|unten|dran)\b|^(?:mach|mache) (?:\w+ ){1,5}(?:draus|daraus)$',
  r'^(?:ich|wir) (?:brauche|brauchen|will|wollen|mochte|moechte) (?:noch )?(?:eine|einen|ein) (?:\w+ ){0,2}?(?:spalte|zeile|uberschrift|ueberschrift|stichpunkt)\b',
  r'^(?:alles|die (?:ganze )?notiz|den text) (?:auf|ins|in) (?:deutsch|englisch|franzosisch|franzoesisch|deutsche|englische|franzosische|franzoesische)\b',
  r'^stelle? (?:den|die|das|diesen|diese|dieses|es|ihn|sie) (?:\w+ ){0,5}?(?:an den|ans|an das|nach|vor|unter|uber|ueber|hinter) ',
  r'^bring(?:e)? (?:\w+ )?(?:ordnung|struktur)\b|^bring(?:e)? (?:die|den|das|diese|diesen|dieses|meine) .*\b(?:reihenfolge|ordnung|form)\b|^schaffe? (?:\w+ )?(?:ordnung|struktur)\b',
  r'^teile? (?:die|den|das|diese|diesen|dieses) .*\b(?:in|auf)\b',
  r'^pack(?:e)? (?:die|den|das|diese|diesen|dieses|es|sie|ihn) .*\b(?:unter|uber|ueber|nach|vor|in|ans|an das)\b',
  r'^(?:nimm|streich|streiche|lass) (?:\w+ ){1,8}(?:raus|heraus|weg|hinein|rein|auf|durch)$',
  r'^notiere? (?:dass|die|den|das|dir)\b',
  r'^gib (?:der|dem|dieser|diesem|meiner|meinem|ihr|ihm|jedem|jeder) .*\b(?:titel|namen|uberschrift|ueberschrift|struktur|uberschriften|ueberschriften)\b',
  r'^ich (?:mochte|moechte|hatte gern|haette gern|will|brauche) (?:noch )?(?:einen|eine|ein) (?:\w+ ){0,2}(?:uberschrift|ueberschrift|tabelle|liste|titel|zeile|abschnitt|satz|beispiel) (?:\w+ ){0,5}?(?:uber|ueber|unter|vor|nach|am|in der notiz)\b',
  r'^der titel (?:soll|sollte|muss) .*\b(?:heissen|lauten|sein)$',
  // French, Spanish, Italian
  r'^donne(?:z)? (?:\w+ ){1,4}(?:titre|nom|structure) (?:\w+ )?a (?:cette|ma|la|ce|cet|chaque)\b',
  '^(?:divise|separe|combine|copie|coupe|marca|separa|divide|combina|copia|dividi|dai a) (?:\\w+ ){0,4}?$_part\\b',
  r'^(?:da|dale|ponle) (?:\w+ ){0,3}titulo\b|^(?:dai|dagli|dalle|da) (?:\w+ ){0,3}(?:titolo|nome) (?:\w+ )?a (?:questa|questo|mia|la)\b',
].map(RegExp.new).toList();

/// "Can the second paragraph be shorter?"
final _couldBe = RegExp('^(?:can|could) (?:the|this|that|my) (?:\\w+ ){0,3}?$_part (?:\\w+ ){0,2}?be (?:\\w+ )?$_than\\b');

/// What may stand before the verb of a request: politeness and the small words that join sentences.
const _before = [
  'maybe', 'perhaps', 'possibly', 'vielleicht', 'peut etre', 'quizas', 'tal vez', 'forse', 'can you', 'could you', 'would you', 'will you', 'can u', 'i want you to', 'i would like you to', 'i d like you to', 'i need you to', 'let s', 'lets', //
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
  'prepend', 'alphabetise', 'alphabetize', 'untick', 'uncheck', 'undo', 'revert', 'restore', 'swap', 'proofread', 'trash', 'schedule', 'simplify', 'condense', 'extend', 'paste', 'highlight', 'bold',
  // German
  'strukturiere', 'streich', 'streiche', 'fuge', 'fuege', 'erganze', 'ergaenze', 'schreib', 'schreibe', 'erstelle', 'erstell', 'erzeuge', 'losche', 'loesche', 'entferne', 'ersetze', //
  'korrigiere', 'korrigier', 'verbessere', 'formatiere', 'gliedere', 'sortiere', 'benenne', 'verschiebe', 'zeichne', 'markiere', 'unterstreiche', //
  'wandle', 'fug', 'losch', 'loesch', 'erganz', 'ergaenz', 'ersetz', 'entfern', 'verschieb', 'verbesser', 'formatier', 'sortier', 'benenn', 'markier', 'unterstreich', //
  'vereinfach', 'uberarbeit', 'ueberarbeit', 'uberarbeite', 'ueberarbeite', 'aufraumen', 'aufraeumen', 'raum', 'raume', 'ubernimm', 'uebernimm', 'vereinfache', 'vertausche',
  // French
  'annule', 'annulez', 'rajoute', 'rajoutez', 'ajoute', 'ajoutez', 'corrige', 'corrigez', 'ameliore', 'ameliorez', 'reformule', 'reformulez', 'reecris', 'reecrivez', 'supprime', 'supprimez', //
  'efface', 'enleve', 'enlevez', 'remplace', 'remplacez', 'mets', 'mettez', 'cree', 'creez', 'ecris', 'ecrivez', 'range', 'rangez', 'trie', 'triez', //
  'deplace', 'deplacez', 'renomme', 'renommez', 'raccourcis', 'dessine', 'dessinez', 'transforme', 'transformez', 'convertis', 'modifie', 'modifiez', //
  'insere', 'inserez', 'souligne', 'surligne', 'nettoie', 'nettoyez', 'fais', 'faites', 'organisez', 'changez',
  // Spanish
  'deshaz', 'deshace', 'anade', 'agrega', 'arregla', 'mejora', 'reescribe', 'borra', 'elimina', 'quita', 'reemplaza', 'sustituye', 'pon', 'haz', 'crea', //
  'escribe', 'ordena', 'organiza', 'mueve', 'renombra', 'acorta', 'dibuja', 'convierte', 'cambia', 'modifica', 'inserta', 'subraya', 'resalta', //
  'formatea', 'limpia',
  // Italian
  'annulla', 'ripristina', 'aggiungi', 'correggi', 'migliora', 'riscrivi', 'cancella', 'rimuovi', 'togli', 'sostituisci', 'metti', 'fai', 'scrivi', 'riordina', 'sposta', //
  'rinomina', 'accorcia', 'disegna', 'trasforma', 'converti', 'inserisci', 'sottolinea', 'evidenzia', 'formatta', 'pulisci',
};

/// Words that are a verb of change only when an object follows ("number the headings"; not "number theory", "a short question").
const _withObject = {
  'change', 'edit', 'update', 'set', 'number', 'sort', 'file', 'tag', 'mark', 'order', 'split', 'merge', 'polish', 'exchange', 'draw', 'star', //
  'complete', 'finish', 'adjust', 'expand', 'tick', 'andere', 'aendere', 'kurze', 'kuerze', 'ordne', 'lege', 'leg', 'setz', 'setze', 'trage', 'hake', //
  'mach', 'mache', 'hak', 'stelle', 'kurz', 'kuerz', 'tausch', 'tausche', 'schieb', 'schiebe', 'formulier', 'formuliere', 'ruck', 'rucke', 'rueck', 'ruecke', //
  'trim', 'shift', 'lowercase', 'uppercase', 'echange', 'echangez', 'intercambia', 'completa', 'scambia', 'numera', 'numerote', 'numerotez', 'fa', 'sistema', //
  'barre', 'coche', 'regroupe', 'fusionne', 'estructura', 'tacha', 'junta', 'struttura', 'unisci', 'spunta',
};
const _objects = {
  'the', 'a', 'an', 'both', 'beide', 'this', 'that', 'these', 'those', 'it', 'them', 'all', 'my', 'each', 'every', 'up', 'some', //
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
  'reinschreiben', 'hineinschreiben', 'dazuschreiben', 'aufschreiben', 'notieren', 'nummerieren', 'ruckgangig', 'rueckgaengig', 'aufraumen', 'aufraeumen', 'anlegen', 'eintragen', 'vereinfachen',
  'ajouter', 'corriger', 'ameliorer', 'reformuler', 'reecrire', 'supprimer', 'effacer', 'enlever', 'remplacer', 'mettre', 'creer', 'ecrire', //
  'numeroter', 'ranger', 'organiser', 'trier', 'deplacer', 'renommer', 'raccourcir', 'dessiner', 'transformer', 'convertir', 'changer', 'modifier', 'inserer', //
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
  // ("Mach es mir einfacher": what is said is to be easier, not the note)
  if (verb.startsWith('mach') && words.length > 2 && words[2] == 'mir') return false;
  if (_verbs.contains(verb)) return true;
  if (_couldBe.hasMatch(whole)) return true;
  if (!clause.question || requested) {
    final asked = words.join(' ');
    if (_phrases.any((p) => p.hasMatch(asked))) return true;
    if (_naming.hasMatch(asked) || _onText.contains(verb) && _inPlace.hasMatch(asked)) return true;
  }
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
  // ("noch was dazu schreiben": something, not what)
  if (_infinitives.contains(words.last) && !whole.replaceAll(RegExp(r'\b(?:noch|so) was\b'), 'etwas').split(' ').any(_asking.contains)) {
    if (requested || polite) return true;
    if (!clause.question && _objects.contains(words.first)) return true;
  }
  return false;
}
