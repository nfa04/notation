/// What a message to the assistant wants of the app beside the text of the note (English, German, French, Spanish, Italian): which tools
/// it is about, so that they are at hand from the start, and what of it is still to be done. A model that has to look for a tool first
/// takes the nearest one it sees: a task for a reminder, a table in the note for a study plan. Only the person's own words are ever
/// given to it. Nothing here allows anything: every tool keeps its own leave.
library;

import 'change_request.dart' show mended, plainWords;

final _about = <(RegExp, List<String>)>[
  (
    RegExp(r'\b(?:remind\w*|alarm|erinner\w*|wecker|rappel\w*|recuerd\w*|recordatorio\w*|avis\w* me|avisame|ricorda\w*|promemoria|avvisami|weck\w* mich|wake me)\b'),
    ['reminders.add', 'reminders.list', 'reminders.update', 'reminders.remove', 'calendar.events'],
  ),
  (
    RegExp(r'\b(?:tasks?|to ?dos?|to do|aufgaben?|todo liste|taches?|tareas?|compit[oi]|attivita|tick\w* off|check\w* off|hak\w*|abhaken|due|fallig\w*|faellig\w*|(?:i m|i am|bin|j ai|he|ho) (?:\w+ ){0,3}?(?:done|finished|fertig|fini|terminado|finito)|i (?:have )?finished)\b'),
    ['tasks.list', 'tasks.complete', 'tasks.update', 'tasks.remove'],
  ),
  (
    RegExp(r'\b(?:calend\w*|appointments?|events?|meetings?|schedule|kalender\w*|termin\w*|agenda|rendez vous|evenements?|citas?|eventos?|appuntament\w*|eventi|evento|free (?:on|time)|time (?:on|for))\b'),
    ['calendar.events', 'calendar.addEvent'],
  ),
  (
    RegExp(r'\b(?:study (?:plans?|sessions?)|learning (?:plans?|sessions?)|sessions?|replan|exams?|tests?|lernplan\w*|lernsitzung\w*|lerneinheit\w*|lernzeit\w*|prufung\w*|pruefung\w*|klausur\w*|seances?|plan d etude|examens?|sesion\w*|plan de estudio|examen\w*|session[ei]|piano di studio|esam[ei])\b'),
    ['study.list', 'study.replan'],
  ),
  (RegExp(r'\b(?:push|postpone|put off|reschedule|deadline|due|verschieb\w*|frist|abgabe|reporte\w*|aplaza\w*|pospon\w*|rimanda\w*)\b'), ['tasks.list', 'tasks.update', 'reminders.list', 'reminders.update', 'study.list']),
  (RegExp(r'\b(?:flash ?cards?|cards?|karteikart\w*|lernkart\w*|karten?|fiches?|cartes?|tarjetas?|fichas?|schede|scheda|flashcard)\b'), ['cards.add', 'cards.make']),
  (RegExp(r'\b(?:quiz\w*|test (?:me|us)|teste? mich|frag mich|questions?|fragen|frage mich|interroge\w*|preguntas|domande)\b'), ['quiz.make']),
  (RegExp(r'\b(?:exams?|tests?|prufung\w*|pruefung\w*|probeprufung\w*|probepruefung\w*|klausur\w*|probeklausur\w*|examens?|examen\w*|simulacro\w*|esam[ei]|simulazion[ei])\b'), ['exam.make', 'study.propose', 'job.plan']),
  (RegExp(r'\b(?:summar\w*|study guide|guide|overview|zusammenfass\w*|fass\w*|lernhilfe\w*|leitfaden|ubersicht|uebersicht|resum\w*|guia|riassun\w*|guida)\b'), ['note.make']),
  (RegExp(r'\b(?:sessions?|plan\w*|lernplan\w*|lernsitzung\w*|lerneinheit\w*|lernzeit\w*|seances?|sesion\w*|session[ei]|pianifica\w*)\b'), ['study.propose']),
  (
    RegExp(r'\b(?:learn|learning|study|studying|revise|revision|prepare|get me ready|catch (?:me )?up|study set|study material|lernen|lernmaterial|lernset|lerne|bereite|vorbereit\w*|nachhol\w*|apprendre|etudier|reviser|prepar\w*|aprender|estudiar|repasar|imparare|studiare|ripassare|weak\w*|schwach\w*)\b'),
    ['cards.make', 'quiz.make', 'exam.make', 'note.make', 'study.weak', 'study.propose', 'job.plan'],
  ),
  (RegExp(r'\b(?:pdf\w*|slides?|folien?|script|skript\w*|diapos?|diapositiv\w*|deck|lecture|vorlesung\w*|cours|paper|article)\b'), ['pdf.read', 'pdf.search']),
  (
    RegExp(r'\b(?:bold|italic\w*|underlin\w*|strike\w*|crossed out|colou?r\w*|red|blue|green|yellow|orange|purple|pink|black|grey|gray|highlight\w*|font\w*|size|sizes|bigger|smaller|larger|headings?|headers?|subheading\w*|title|titles|cent(?:er|re)\w*|align\w*|justif\w*|indent\w*|spacing|format\w*|look|looks|style\w*|stand out|emphasi\w*|bullet\w*|numbered|checkbox\w*|superscript|subscript|'
        r'fett\w*|streich\w* .*durch|ruck\w* .*ein|rueck\w* .*ein|kursiv\w*|unterstr\w*|durchgestr\w*|durchstreich\w*|farb\w*|einfarb\w*|farbe\w*|rot\w*|blau\w*|grun\w*|gruen\w*|gelb\w*|schwarz|markier\w*|hervorheb\w*|hervorgehoben|hebe\w*|schrift\w*|grosse|groesse|grosser|groesser|kleiner|uberschrift\w*|ueberschrift\w*|titel|zentrier\w*|ausricht\w*|blocksatz|einruck\w*|einrueck\w*|zeilenabstand|abstand|aussehen|aussieht|stil|hochgestellt|tiefgestellt|aufzahlung\w*|aufzaehlung\w*|'
        r'gras|italique|soulign\w*|barr\w*|couleur\w*|rouge|bleu\w*|vert|jaune|surlign\w*|police|taille|titres?|centr\w*|aligner?|mise en forme|mets en|cross (?:out|off)|crossed off|'
        r'negrita|cursiva|subray\w*|tach\w*|color\w*|rojo|azul|verde|amarillo|resalt\w*|fuente|tamano|titulos?|alinea\w*|formato|'
        r'grassetto|corsivo|sottoline\w*|barrat\w*|rosso|blu|giallo|evidenzi\w*|carattere|dimensione|titol[oi]|allinea\w*|formatt\w*)\b'),
    ['note.format', 'note.inspect'],
  ),
  (RegExp(r'\b(?:clipboard|zwischenablage|presse papiers?|portapapeles|appunti)\b'), ['clipboard.write']),
  (
    RegExp(r'\b(?:(?:tracked |suggested |all |the |these |my )*changes|suggestions?|anderungen|aenderungen|vorschlage|vorschlaege|modifications?|cambios|sugerencias|modifiche)\b'),
    ['note.resolveChanges'],
  ),
  (
    RegExp(r'\b(?:pages?|paper|landscape|portrait|squared|lined|dotted|seiten?|papier|querformat|hochformat|kariert\w*|liniert\w*|paginas?|papel|pagin[ae]|carta)\b'),
    ['pages.list', 'pages.add', 'pages.delete', 'pages.move', 'pages.setup'],
  ),
  (RegExp(r'\b(?:text ?box\w*|textfeld\w*|zones? de texte|cuadros? de texto|casell[ae] di testo)\b'), ['textBoxes.list', 'textBoxes.add', 'textBoxes.move', 'textBoxes.delete']),
  (RegExp(r'\b(?:pictures?|images?|photos?|figures?|bild\w*|foto\w*|abbildung\w*|imagen\w*|immagin[ei])\b'), ['images.list', 'images.move', 'images.delete']),
  (RegExp(r'\b(?:draw\w*|sketch\w*|zeichne\w*|skizzier\w*|dessine\w*|dibuja\w*|disegna\w*)\b'), ['draw.shape', 'draw.strokes', 'pages.list']),
  (
    RegExp(r'\b(?:folders?|ordner\w*|dossiers?|carpetas?|cartell[ae])\b|\b(?:move|put|file|sort|verschieb\w*|leg\w*|deplace|range|mueve|pon|sposta|metti) (?:\w+ ){0,2}(?:notes?|notiz\w*|notas?) .*\b(?:into|in|to|under|nach|unter|dans|vers|en|a|nella?|sotto)\b'),
    ['folders.list', 'folders.create', 'folders.rename', 'notes.list', 'notes.move', 'note.moveToFolder'],
  ),
  (RegExp(r'\b(?:tag|tags|tagge\w*|schlagwort\w*|etiquet\w*)\b'), ['note.addTags', 'notes.tag', 'notes.list']),
  (RegExp(r'\b(?:star|unstar|favou?rit\w*|pin|unpin|favori\w*|preferit\w*)\b'), ['notes.favorite', 'notes.list']),
];
final _newNote = RegExp(r'\b(?:(?:new|another|separate) note|(?:duplicate|copy) (?:this|the|my) note|neue notiz|note called|notiz namens|nouvelle note|nueva nota|nuova nota)\b');
final _wholeNote = RegExp(r'\b(?:delet\w*|remov\w*|trash|restor\w*|bring\w*|back|losch\w*|loesch\w*|papierkorb|zuruck\w*|zurueck\w*|supprim\w*|corbeille|borr\w*|elimin\w*|papelera|cancell\w*|cestino)\b.*\b(?:notes?|notiz\w*|notas?)\b|\b(?:notes?|notiz\w*|notas?)\b.*\b(?:trash|papierkorb|corbeille|papelera|cestino|loschen|loeschen|zuruck|zurueck|wiederherstell\w*)\b');

/// The tools [request] is about by its words, to be at hand without being asked for. [before]: the tools the last answer used; a short
/// follow-up ("make that Friday") is about the same things.
Set<String> toolsNamedIn(String request, {Iterable<String> before = const []}) {
  request = mended(request);
  final said = plainWords(request);
  String family(String tool) => tool.substring(0, tool.indexOf('.') + 1);
  final last = {for (final b in before) if (b.contains('.')) family(b)};
  return {
    for (final (words, tools) in _about) if (words.hasMatch(said)) ...tools,
    // (what it is told to look with is there to be called: a service may refuse the whole answer over a tool it was not given)
    ...?toLookUp(request, const {})?.tools,
    if (_newNote.hasMatch(said)) 'notes.create',
    if (asksOtherNotes(request) || meansAllNotes(request)) 'notes.list',
    if (writesIntoOther(request)) ...['notes.addText', 'notes.replaceText'],
    if (_wholeNote.hasMatch(said)) ...['notes.list', 'notes.trash', 'notes.restore'],
    // (a task that was added is changed by the id its list gives)
    for (final (_, tools) in _about) if (tools.any((t) => !const {'note.', 'notes.'}.contains(family(t)) && last.contains(family(t)))) ...tools,
    if (before.contains('note.format')) ...['note.format', 'note.inspect'],
    if (before.contains('notes.trash')) ...['notes.list', 'notes.restore'],
  };
}

/// Whether [request] is a question about what the person has in the app: their tasks, reminders, calendar or study plan, not about the
/// text of the note. Answering it takes the tools that read them.
bool asksOwnPlans(String request) {
  final said = plainWords(request);
  if (RegExp(r'\b(?:in|on|from|of|according to|laut|aus|dans|selon|en|segun|nella?|in dieser|in der) (?:(?:this|the|my|dieser|der|meiner|cette|la|ma|esta|mi|questa|mia) )*(?:notes?|page|pdf|slides?|notiz|seite|folien?|diapos?|nota|pagina)\b').hasMatch(said)) return false;
  const own = r'(?:my|mine|i|me|mein\w*|ich|mir|mon|ma|mes|je|j|mis?|tengo|yo|mi[ao]|miei|mie|ho|devo)';
  const things = r'(?:tasks?|to ?dos?|to do list|reminders?|calendar|appointments?|schedule|study plans?|study sessions?|aufgaben|to do liste|erinnerungen|kalender|termine?|lernplan\w*|lernsitzungen|taches|rappels|calendrier|agenda|rendez vous|plan d etude|tareas|recordatorios|calendario|citas|plan de estudio|compiti|attivita|promemoria|appuntamenti|piano di studio)';
  if (RegExp('\\b$own\\b.*\\b$things\\b|\\b$things\\b.*\\b$own\\b').hasMatch(said) && (request.contains('?') || RegExp(r'^(?:(?:please|bitte) )?(?:what|which|when|how many|show|list|tell|was|welche\w*|wann|wie viele|zeig\w*|quel\w*|quand|combien|montre|que|cuales|cuando|cuantas|muestra|quali|quando|quant[ei]|mostra)\b').hasMatch(said))) return true;
  if (!request.contains('?')) return false;
  return RegExp(r'^(?:when|wann|quand|cuando|quando) (?:is|are|ist|sind|habe? ich|schreibe ich|est|son|es|e|ho) (?:\w+ ){0,3}?(?:exams?|tests?|prufung\w*|pruefung\w*|klausur\w*|examens?|examen\w*|esam[ei])\b').hasMatch(said) ||
      RegExp('^(?:do i have|am i|have i got|habe ich|hab ich|bin ich) (?:\\w+ ){0,4}?(?:time|anything|something|free|busy|zeit|etwas|was|frei|vor)\\b').hasMatch(said) ||
      // ("and do I have time at 2 pm?", and what is in a calendar by its nature)
      RegExp(r'\b(?:do i have|have i got|habe ich|hab ich|ai je|est ce que j ai|tengo|ho) (?:\w+ ){0,2}?(?:time|zeit|le temps|du temps|tiempo|tempo) (?:at|on|for|to|in|tomorrow|today|um|am|fur|fuer|morgen|heute|a|le|pour|demain|el|para|manana|il|per|domani)\b|\b(?:am i|are we|bin ich|suis je|estoy|sono) (?:\w+ ){0,2}?(?:free|busy|frei|libre|liber[oa]|occupe\w*|ocupad[oa]|occupat[oa])\b').hasMatch(said) ||
      RegExp(r'\b(?:when|what time|wann|um wie viel uhr|quand|a quelle heure|cuando|a que hora|quando|a che ora) (?:\w+ ){1,4}?(?:dentist|doctor|hairdresser|physio\w*|lab course|lecture|class|seminar|tutorial|training|zahnarzt\w*|arzt\w*|arzttermin|friseur\w*|coiffeur|vorlesung|ubung|praktikum|dentiste|medecin|cours|dentista|medico|clase|lezione)\b').hasMatch(said) ||
      RegExp(r'^(?:what|was) (?:s|is|do i have|have i|steht|habe ich|muss ich)\b.*\b(?:due|today|tomorrow|this week|next week|an|heute|morgen|diese woche|nachste woche|naechste woche|fallig|faellig)$').hasMatch(said);
}

/// Whether [request] is about other notes than the one that is open: which of them say something, or what a note with a name says.
bool asksOtherNotes(String request) {
  final said = plainWords(request);
  const note = r'(?:notes?|notebooks?|notiz(?:en)?|notas?|appunt[oi])';
  return RegExp('\\b(?:which|what|how many|in which|in what|welche\\w*|wie viele|quel\\w*|combien de|que|cual\\w*|en que|cuantas|qual\\w*|in quale|quante|quanti) (?:(?:of|one of|von|de|di) )?(?:(?:all|my|meine[nr]?|mes|mis|mie|miei|the|den|les|las|le|i) )*$note\\b').hasMatch(said) ||
      RegExp('\\b(?:other|all (?:of )?(?:my|the)|across (?:all )?(?:my|the)|any of my|one of my|another|andere[nr]?|alle[nr]?(?: meine[nr]?)?|einer meiner|autres?|toutes (?:mes|les)|otras?|todas (?:mis|las)|altr[ei]|tutt[ei] (?:le mie|i miei|le|gli)) $note\\b').hasMatch(said) ||
      RegExp('\\b(?:my|meine[rm]?|ma|mi|mia|miei) (?:\\w+ )?$note (?:about|on|called|named|with the title|uber|ueber|zu|zum|zur|namens|sur|appelee|sobre|llamada|su|sull\\w*|chiamata)\\b').hasMatch(said) ||
      // ("my note Old draft", "meine Notiz «Zellen»": its title stands there as it is written)
      RegExp(r'''\b(?:[Mm]y|[Mm]eine[rm]?|[Mm]a|[Mm]i|[Mm]ia) (?:notes?|[Nn]otiz|nota) ["'\u201c\u201e\u00ab]?[A-Z\u00c0-\u00de]''').hasMatch(request) ||
      // ("according to my Biology exercises note")
      RegExp('\\b(?:my|meiner|meine|ma|mi|mia) (?!(?:open|current|whole|own|new|last|first|next|offene\\w*|aktuelle\\w*|ganze\\w*|neue\\w*|letzte\\w*) )(?:\\w+ ){1,4}?note\\b').hasMatch(said);
}

/// Whether something is to be written into a note that [request] names, not into the open one ("add a line to my note Biology").
bool writesIntoOther(String request) {
  if (RegExp(r'\b(?:this|the open|the current|dieser|diese|der offenen|cette|esta|questa) (?:note|notiz|nota)\b').hasMatch(plainWords(request))) return false;
  return RegExp(r'''(?:^|\s)(?:to|into|in|under|zu|ins?|unter|\u00e0|dans|a|en|nella|alla) (?:the end of |the top of )?(?:my|meine[rnm]?|ma|mi|mia) (?:(?:notes?|[Nn]otiz|nota) ["'\u201c\u201e\u00ab]?[A-Z\u00c0-\u00de]|(?:notes?|notiz|nota) (?:about|on|called|named|\u00fcber|zu|zum|zur|namens|sur|appel\u00e9e|sobre|llamada|su|sull\w*|chiamata)\b|(?!(?:open|current|whole|own|new|last|first|next) )(?:\w+ ){1,4}?note\b)''').hasMatch(request);
}

/// The titles of the notes that [request] may mean when a model takes the note [id] for it: more than one when the words it names that note
/// by are in the title of another one as well ("my biology note", with "Cell biology" and "Biology exercises"). [titles] by id. Empty when
/// the request says more than one, or nothing of a title.
List<String> notesThatFit(String request, String id, Map<String, String> titles) {
  final said = plainWords(request), own = titles[id];
  if (own == null || meansAllNotes(request) || RegExp(r'\b(?:both|all|notes|notebooks|notizen|beide\w*|alle\w*|toutes|tous|deux|todas|ambas|tutt[ei]|entrambe)\b').hasMatch(said)) return const [];
  const empty = {'note', 'notes', 'notiz', 'notizen', 'nota', 'the', 'and', 'for', 'with', 'about', 'from', 'der', 'die', 'das', 'und', 'mit', 'von', 'aus', 'les', 'des', 'las', 'los', 'del', 'old', 'new', 'my'};
  final words = said.split(' ').where((w) => (w.length > 2 || int.tryParse(w) != null) && !empty.contains(w)).toSet();
  Set<String> named(String title) => plainWords(title).split(' ').toSet().intersection(words);
  final mine = named(own);
  if (mine.isEmpty) return const [];
  bool whole(String title) => ' $said '.contains(' ${plainWords(title)} ');
  return [own, for (final e in titles.entries) if (e.key != id && named(e.value).containsAll(mine) && (whole(e.value) || !whole(own))) e.value];
}

final _textBox = RegExp(r'\b(?:text ?box(?:es)?|textfeld\w*|textfelder\w*|zones? de texte|cuadros? de texto|casell[ae] di testo)\b');

/// What [request] asks about that the app knows and the text at hand does not, with the tools that look it up; null when there is
/// nothing of the kind, or one of them was used already ([used]).
({String what, List<String> tools})? toLookUp(String request, Set<String> used) {
  if (asksOtherNotes(request) && !used.any((u) => u.startsWith('notes.'))) return (what: 'other notes of the user', tools: const ['notes.search', 'notes.list', 'notes.read']);
  // (a note of text boxes is given as its text: that there is a box does not show)
  if (_textBox.hasMatch(plainWords(request)) && !used.contains('textBoxes.list')) return (what: 'the text boxes of the note', tools: const ['textBoxes.list']);
  if ((replans(request) || RegExp(r'\b(?:my|mein\w*|mon|mi|mio) (?:\w+ )?(?:study plan|lernplan|plan d etude|plan de estudio|piano di studio)\b').hasMatch(plainWords(request))) && !used.contains('study.list')) return (what: 'a study plan the user has already, with its exam date', tools: const ['study.list']);
  const plans = ['study.list', 'tasks.list', 'reminders.list', 'calendar.events'];
  if (aboutTaskThere(request) && !used.contains('tasks.list')) return (what: 'a task on their task list', tools: const ['tasks.list']);
  if (asksOwnPlans(request) && !used.any(plans.contains)) return (what: 'what the user has planned (exams, study plans, tasks, reminders, calendar)', tools: plans);
  return null;
}

/// Whether [request] asks for learning sessions to be planned ("Plan learning sessions for this note until Friday, 30 minutes a day").
bool plansSessions(String request) {
  final said = plainWords(request);
  return RegExp(r'\b(?:plan|schedule|plane|planifie|planifica|pianifica)\b').hasMatch(said) &&
      RegExp(r'\b(?:(?:learning|study|revision) (?:sessions?|times?)|lernsitzung\w*|lerneinheit\w*|lernzeit\w*|seances?|sesion\w*|session[ei])\b').hasMatch(said);
}

/// Whether [request] wants a reminder gone ("cancel the reminder about the plants"), not only at another time.
bool endsReminder(String request) => RegExp(r"\b(?:cancel\w*|delet\w*|remov\w*|rid of|clear\w*|stop\w*|drop\w*|eras\w*|turn off|switch off|no longer|don t (?:need|want)|do not (?:need|want)|"
        r'losch\w*|loesch\w*|entfern\w*|streich\w*|abbrech\w*|absag\w*|weg|nicht mehr|kein\w*|supprim\w*|annul\w*|enleve\w*|retire\w*|plus besoin|borra\w*|elimin\w*|quita\w*|cancel\w*|ya no|togli\w*|rimuov\w*|non (?:mi )?serve|duplicates?|twice|doppelt\w*)\b')
    .hasMatch(plainWords(request));

/// Whether [request] wants a task made and [answer] asks which day it is due, which a task does not need.
bool asksForDue(String request, String answer) =>
    answer.trim().endsWith('?') &&
    RegExp(r'\b(?:tasks?|to ?dos?|aufgaben?|taches?|tareas?|attivita)\b').hasMatch(plainWords(request)) &&
    RegExp(r'\b(?:due|when|what day|which day|deadline|wann|fallig\w*|frist|bis wann|quand|echeance|cuando|fecha|quando|scadenza)\b').hasMatch(plainWords(answer));

final _dayNamed = RegExp('\\b(?:${_weekdays.join('|')}|today|tonight|tomorrow|next week|heute|morgen|ubermorgen|uebermorgen|aujourd hui|demain|hoy|manana|oggi|domani|dopodomani)\\b');

/// Whether [text] says anything of when: a day, a date, or a stretch of time ("in 3 days", "next week").
bool saysWhen(String text) => mayMeanToday(text) || _dayNamed.hasMatch(plainWords(text)) || RegExp(r'\b(?:days?|weeks?|months?|weekend|tag\w*|wochen?\w*|monat\w*|jours?|semaines?|mois|dias?|semanas?|mes(?:es)?|giorn\w|settiman\w|mes[ei]|due|deadline|until|bis|later|spater|spaeter)\b').hasMatch(plainWords(text));

/// Whether [request] puts something off that is there already ("Push the lab report back by a week").
bool putsOff(String request) => RegExp(r'\b(?:postpone|put off|(?:push|move|put) (?:\w+ ){1,6}?back|verschieb\w*|reporte\w*|aplaza\w*|pospon\w*|rimanda\w*)\b').hasMatch(plainWords(request));

/// Whether [request] is only about how something looks ("Make page 1 look nicer"): its words are to stay.
bool onlyLooks(String request) => RegExp(r'\b(?:look|looks) (?:\w+ )?(?:nicer|better|good|nice|prettier|cleaner|tidier|neater)\b|\b(?:make|mach\w*) (?:\w+ ){1,5}?(?:prettier|nicer|pretty|neater|schoner|schoener|hubscher|huebscher|ubersichtlicher|uebersichtlicher)\b|\bplus (?:joli\w*|lisible)\b|\bmas (?:bonit\w*|legible)\b|\bpiu (?:bell\w*|leggibile)\b')
    .hasMatch(plainWords(request));

/// How many tasks or reminders [request] says that it wants ("Add three tasks: ...") and the tool that makes one; null when it names no number.
({int count, String tool})? countAsked(String request) {
  const numbers = {'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'zwei': 2, 'drei': 3, 'vier': 4, 'funf': 5, 'sechs': 6, 'deux': 2, 'trois': 3, 'quatre': 4, 'cinq': 5, 'dos': 2, 'tres': 3, 'cuatro': 4, 'cinco': 5, 'due': 2, 'tre': 3, 'quattro': 4, 'cinque': 5};
  final m = RegExp(r'\b(?:add|make|create|set|put in|erstell\w*|mach\w*|leg\w*|ajoute\w*|cree\w*|anade\w*|crea\w*|aggiung\w*) (?:me |mir |moi |up )?(?:these |those |diese )?(\d|[a-z]+) (?:new |neue |other |more )?(?:(tasks|to ?dos|aufgaben|taches|tareas|attivita)|(reminders|erinnerungen|rappels|recordatorios|promemoria))\b').firstMatch(plainWords(request));
  final count = m == null ? null : int.tryParse(m[1]!) ?? numbers[m[1]!];
  return count == null || count < 2 ? null : (count: count, tool: m![2] != null ? 'tasks.add' : 'reminders.add');
}

/// The one of [titles] (by id) that [request] speaks of: the only one with the most words of it, and at least two of them or all it has;
/// null when none stands out.
String? titleMeant(String request, Map<String, String> titles) {
  // (small words are in every title: they tell nothing)
  Set<String> words(String text) => plainWords(text).split(' ').where((w) => w.length > 2 && !const {'the', 'and', 'for', 'with', 'about', 'from', 'der', 'die', 'das', 'und', 'mit', 'von', 'les', 'des', 'las', 'los', 'del', 'task', 'aufgabe'}.contains(w)).toSet();
  final said = words(request);
  String? best;
  var most = 0, twice = false;
  for (final e in titles.entries) {
    final own = words(e.value), same = own.intersection(said).length;
    if (same == 0 || same < 2 && same < own.length) continue;
    if (same == most) twice = true;
    if (same > most) (best, most, twice) = (e.key, same, false);
  }
  return twice ? null : best;
}

/// The events of [listed] (what calendar.events gives) that run at the time of day [request] asks about ("do I have time at 2 pm?"), to be
/// told: a small model overlooks that 14:00 lies between 13:00 and 17:00. Empty when no time is asked about, or nothing runs then.
String busyThen(String request, String listed) {
  final said = plainWords(request);
  if (!request.contains('?') || !RegExp(r'\b(?:time|free|busy|available|zeit|frei|temps|libre|tiempo|tempo|libero|libera)\b').hasMatch(said)) return '';
  final m = RegExp(r'\b(?:at|um|a|alle|a las|gegen|around) (\d{1,2})(?:[:.h](\d{2}))? ?(am|pm|a\.m\.|p\.m\.|uhr)?', caseSensitive: false).firstMatch(request.replaceAll('\u00e0', 'a'));
  if (m == null) return '';
  final half = (m[3] ?? '').toLowerCase().replaceAll('.', ''), named = int.parse(m[1]!);
  if (named > 23) return '';
  final at = (half == 'pm' && named < 12 ? named + 12 : half == 'am' && named == 12 ? 0 : named) * 60 + int.parse(m[2] ?? '0');
  int minutes(String time) => int.parse(time.substring(0, 2)) * 60 + int.parse(time.substring(3, 5));
  final busy = [
    for (final e in RegExp(r'^- (\d{4}-\d{2}-\d{2})T(\d{2}:\d{2})\S* to \1T(\d{2}:\d{2})\S*: "(.*)" \(', multiLine: true).allMatches(listed))
      if (minutes(e[2]!) <= at && at < minutes(e[3]!)) '"${e[4]}" on ${e[1]} from ${e[2]} to ${e[3]}',
  ];
  return busy.isEmpty ? '' : '(At the time the user asks about, they are NOT free on these days: ${busy.join('; ')}.)';
}

/// What to say after an event called [title] was added at [start] although [listed] (what calendar.events gave) has one of that name at
/// another time: the app cannot move or delete events, so the old one is still there. Empty when there is none.
String oldEventStands(String listed, String title, String start) {
  final name = plainWords(title);
  for (final e in RegExp(r'^- (\d{4}-\d{2}-\d{2}\S*) to \S+: "(.*)" \(', multiLine: true).allMatches(listed)) {
    final at = e[1]!.length > 16 ? e[1]!.substring(0, 16) : e[1]!;
    if (name.isNotEmpty && plainWords(e[2]!) == name && !start.startsWith(at)) {
      return '(The one from before, "${e[2]}" on $at, is STILL in the calendar: this app can add events, but not move or delete them. Nothing was moved. Tell the user that the new one is there, and that they have to delete the old one in their calendar.)';
    }
  }
  return '';
}

/// Whether [request] asks how something is done in this app, and not for it to be done.
bool asksHowInApp(String request) => RegExp(r'\b(?:how (?:do|can|could|would) (?:i|you|we)|where (?:do|can) i|wie (?:kann|konnte|koennte|muss) (?:ich|man)|wie (?:\w+ )?(?:ich|man)|comment (?:puis je|je peux|faire|on)|como (?:puedo|se)|come (?:posso|si))\b(?: \w+)*? (?:this app|the app|notation|(?:dieser|der|die) app|(?:cette|l) ?(?:app|appli|application)|(?:esta|la) (?:app|aplicacion)|(?:questa|l) ?app)\b')
    .hasMatch(plainWords(request));

/// Whether the text of a reminder is the request for it ("Remind me every Monday to ...") and not what to do.
bool isReminderRequest(String text) => RegExp(r'^(?:please |bitte )?(?:remind me|erinner\w* mich|rappelle moi|recuerdame|ricordami)\b').hasMatch(plainWords(text));

/// The last day to look at in the calendar when a model looks at [from] to [to] for [request]: a month on when it takes a single day that
/// nobody named ("When is the dentist?" and today), [to] otherwise.
String daysToLook(String request, String from, String to) {
  final first = DateTime.tryParse(from);
  if (first == null || from != to || mayMeanToday(request) || _dayNamed.hasMatch(plainWords(request))) return to;
  return _isoDay(DateTime(first.year, first.month, first.day + 30));
}

/// Whether the day in [request] belongs to a task named before that of [title] ("read chapter 4 by tomorrow, print the lab sheet, and ...").
bool dayOfAnother(String request, String title) {
  final words = plainWords(title).split(' ').where((w) => w.length > 2).toSet();
  if (words.isEmpty) return false;
  final parts = [for (final p in request.split(RegExp(r'[,;\n]|\.\s'))) if (p.trim().isNotEmpty) plainWords(p)];
  final own = parts.indexWhere((p) => words.every(p.split(' ').contains));
  if (own <= 0 || _dayNamed.hasMatch(parts[own])) return false;
  return _endsWithDay(parts[own - 1]);
}

bool _endsWithDay(String part) => _dayNamed.allMatches(part).lastOrNull?.end == part.length && part.split(' ').length > 2;

/// Whether [request] means every note of some kind ("tag all my biology notes").
bool meansAllNotes(String request) => RegExp(
        r'\b(?:all|every|each|both|alle[nr]?|jede[nrs]?|samtliche\w*|saemtliche\w*|beide\w*|toutes|chaque|todas|cada|tutt[ei]|ogni) (?:(?:of|my|the|meine[nr]?|mes|les|mis|las|le|mie|miei|gli|i) )*(?:\w+ ){0,2}?(?:notes?|notebooks?|notiz(?:en)?|notas?|appunt[oi])\b')
    .hasMatch(plainWords(request));

/// Whether [request] asks if something could be done in another way than the note has it ("can I make it without eggs?"): no note says
/// that, and a model leaves it at saying so.
bool asksOtherWay(String request) {
  if (!request.contains('?')) return false;
  final said = plainWords(request);
  return RegExp(r'\b(?:can|could|may) (?:i|we|you|one|it)\b|\b(?:is it|would it be) possible\b|\b(?:kann|konnte|koennte|darf) (?:ich|man|wir)\b|\bgeht (?:es|das|er|sie)\b|\b(?:puis je|peut on|on peut|je peux|est ce que je peux)\b|\b(?:puedo|se puede|podria)\b|\b(?:posso|si puo|potrei)\b').hasMatch(said) &&
      RegExp(r'\b(?:without|instead|replace|swap|substitute|leave out|skip|ohne|statt|anstatt|stattdessen|ersetzen|weglassen|sans|remplacer|a la place|sin|sustituir|en vez|senza|sostituire|invece|al posto)\b').hasMatch(said);
}

/// Whether [answer] says that something is not there or cannot be seen (any denial counts: it only decides whether a look is asked for).
/// In one that cites a passage "no pencil" may be what the note says: there it has to be said of the notes ("I could not find it").
bool saysNotThere(String answer) {
  final said = plainWords(answer);
  if (RegExp(r'\[[^\]\n]{2,} - [^\]\n]*\d\]').hasMatch(answer)) return _foundNothing.hasMatch(said);
  return RegExp(
          r"\b(?:not|no|none|nothing|cannot|can t|\w+n t|unable|without|nicht|kein\w*|nichts|leider|pas|aucun\w*|rien|ningun\w*|nada|non|nessun\w*|niente|nulla)\b")
      .hasMatch(said);
}

final _foundNothing = RegExp(r'\b(?:(?:not|cannot|can t|couldn t|don t|didn t|doesn t|unable to) (?:\w+ ){0,2}?(?:find|found|see|say|says|mention|mentions|mentioned|contain|contains|tell|state|include)|(?:say|says|found|find|contain|contains|mention|mentions) nothing|nothing (?:about|on)|no (?:mention|information|notes?|passage)|'
    r'(?:nicht|nichts|keine?n?) (?:\w+ ){0,3}?(?:finden|gefunden|erwahnt|steht|enthalten|angaben|informationen?|notiz(?:en)?)|(?:finde|steht|stehen|enthalt|enthalten|sagen) (?:\w+ ){0,3}?(?:nicht|nichts|keine?n?)|'
    r'(?:trouve|mentionne|contiennent|contient|disent|dit) (?:pas|rien|aucun\w*)|pas trouve|no (?:\w+ )?(?:encuentro|encontre|dicen?|mencionan?|contienen?)|non (?:\w+ )?(?:trovo|trovato|dicono|dice|menzionano?|contengono|contiene))\b');

/// Whether [request] is only about a task there is already (to tick it off, to take it away): none is to be added for it.
bool aboutTaskThere(String request) {
  final said = plainWords(request);
  return RegExp(r'\b(?:tick|untick|check) (?:\w+ )*?off\b|\bmark (?:\w+ )*(?:done|finished|complete\w*)\b|\bhak\w* (?:\w+ )*ab\b|\babhaken\b|\b(?:coche|marca|spunta|segna)\b|\b(?:delete|remove|losch\w*|loesch\w*|supprime|borra|elimina|cancella) (?:\w+ )*(?:task|to ?do|aufgabe|tache|tarea|attivita)\b|\b(?:task|to ?do|aufgabe|tache|tarea|attivita)\b (?:\w+ )*(?:delete|remove|losch\w*|loesch\w*|entfern\w*|streich\w*|supprime|borra|elimina|cancella) (?:it|that|this|sie|diese|la|le|l)\b').hasMatch(said) &&
      !RegExp(r'\b(?:add|adds|create|new|another|instead|make|neue\w*|erstell\w*|hinzu\w*|stattdessen|dafur|ajoute|cree|nouvelle|anade|crea|nueva|aggiungi|nuova)\b').hasMatch(said);
}

const _weekdays = [
  r'mondays?|montag\w*|lundis?|lunes|lunedi', r'tuesdays?|dienstag\w*|mardis?|martes|martedi', r'wednesdays?|mittwoch\w*|mercredis?|miercoles|mercoledi', //
  r'thursdays?|donnerstag\w*|jeudis?|jueves|giovedi', r'fridays?|freitag\w*|vendredis?|viernes|venerdi', r'saturdays?|samstag\w*|sonnabend\w*|samedis?|sabados?|sabato', r'sundays?|sonntag\w*|dimanches?|domingos?|domenica',
];

String _isoDay(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// The seven days after [now] with their dates, when [request] names a day by a word ("tomorrow", "every Monday"): many models count
/// days wrongly. Empty when it names none.
String daysAhead(String request, DateTime now) {
  final said = plainWords(request);
  final named = RegExp('\\b(?:${_weekdays.join('|')}|tomorrow|day after|next week|in (?:a|one|two|three|\\d+) (?:days?|weeks?)|days? later|morgen|ubermorgen|uebermorgen|nachste\\w* woche|naechste\\w* woche|in (?:einer?|zwei|drei|\\d+) (?:tag\\w*|woche\\w*)|'
          'demain|apres demain|dans (?:un|une|deux|trois|\\d+) (?:jours?|semaines?)|manana|pasado manana|en (?:un|una|dos|tres|\\d+) (?:dias?|semanas?)|domani|dopodomani|tra (?:un|una|due|tre|\\d+) (?:giorn\\w*|settiman\\w*))\\b')
      .hasMatch(said);
  if (!named) return '';
  const names = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
  final days = [for (var i = 1; i <= 7; i++) DateTime(now.year, now.month, now.day + i)];
  return 'The next days: ${[for (final (i, d) in days.indexed) '${names[d.weekday - 1]} ${_isoDay(d)}${const {0: ' (tomorrow)', 1: ' (the day after tomorrow)', 6: ' (in a week)'}[i] ?? ''}'].join(', ')}.';
}

/// What time it is, when [request] depends on it ("remind me at 6", "am I free now?"), and which time "in 20 minutes" is: a model knows
/// neither. Empty when it does not.
String clockFor(String request, DateTime now) {
  final said = plainWords(request);
  const counts = {'a': 1, 'an': 1, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'ten': 10, 'fifteen': 15, 'twenty': 20, 'thirty': 30, 'ein': 1, 'eine': 1, 'einer': 1, 'einem': 1, 'zwei': 2, 'drei': 3, 'vier': 4, 'funf': 5, 'fuenf': 5, 'zehn': 10, 'funfzehn': 15, 'zwanzig': 20, 'dreissig': 30, //
    'un': 1, 'une': 1, 'deux': 2, 'trois': 3, 'quatre': 4, 'cinq': 5, 'dix': 10, 'quinze': 15, 'vingt': 20, 'trente': 30, 'una': 1, 'dos': 2, 'tres': 3, 'cuatro': 4, 'cinco': 5, 'diez': 10, 'quince': 15, 'veinte': 20, 'due': 2, 'tre': 3, 'quattro': 4, 'cinque': 5, 'dieci': 10, 'quindici': 15, 'venti': 20, 'trenta': 30};
  const inOf = r'\b(?:in|dans|en|dentro de|tra|fra)';
  const hour = r'(?:hours?|hrs?|h|stunden?|std|heures?|horas?|or[ae])', minute = r'(?:minutes?|mins?|minuten?|minutos?|minut[oi])';
  Duration? ahead;
  String? words;
  if (RegExp('$inOf (?:half an hour|einer halben stunde|ner halben stunde|une demi heure|media hora|mezz ?ora)\\b').firstMatch(said) case final m?) {
    (ahead, words) = (const Duration(minutes: 30), m[0]);
  } else if (RegExp('$inOf (\\d{1,3}|${counts.keys.join('|')}) ($hour|$minute)\\b(?! (?:and|und|et|y|e) )').firstMatch(said) case final m?) {
    final n = int.tryParse(m[1]!) ?? counts[m[1]]!;
    (ahead, words) = (RegExp('^$minute\$').hasMatch(m[2]!) ? Duration(minutes: n) : Duration(hours: n), m[0]);
  }
  if (ahead == null && !wantsReminder(request) && !RegExp(r'\b(?:now|right now|later|soon|tonight|today|this (?:morning|afternoon|evening)|jetzt|gerade|spater|spaeter|nachher|bald|heute|maintenant|tout a l heure|aujourd|ce soir|ahora|luego|hoy|esta (?:tarde|noche)|adesso|ora|dopo|oggi|stasera|what time|wie spat|wie spaet|quelle heure|que hora|che ora)\b|\b(?:in|dans|en|tra|fra) (?:\w+ ){1,5}(?:hours?|minutes?|stunden?|minuten|heures?|horas?|minutos|ore|minuti)\b').hasMatch(said)) return '';
  String clock(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  return 'It is ${clock(now)} now.${ahead == null ? '' : ' "$words" is ${_isoDay(now.add(ahead))}T${clock(now.add(ahead))}.'}';
}

/// What is wrong with a reminder for [text] at [at] that stands for one that was there, when [request] names no day: only the time was to
/// be another. [listed] is what reminders.list gave, [removed] the ids of those taken away. Empty when nothing is.
String movedToOtherDay(String request, Object? text, Object? at, String listed, Set<String> removed, DateTime now) {
  if (at is! String || at.length < 10 || mayMeanToday(request) || daysAhead(request, now).isNotEmpty) return '';
  for (final m in RegExp(r'^- id (\S+): "(.*)" at (\d{4}-\d{2}-\d{2})', multiLine: true).allMatches(listed)) {
    if (!removed.contains(m[1]) && m[2]!.trim().toLowerCase() != '${text ?? ''}'.trim().toLowerCase()) continue;
    return at.startsWith(m[3]!) ? '' : 'That reminder was for ${m[3]}, and the user named no other day: only the time changes.';
  }
  return '';
}

/// What is wrong with [at] (a day or a time a tool is given) when [request] names one day of the week and no other day, and this is
/// another one; empty when nothing is.
String wrongWeekday(String request, Object? at, DateTime now) {
  final date = at is String ? DateTime.tryParse(at) : null;
  if (date == null) return '';
  final said = plainWords(request);
  final named = [for (final (i, w) in _weekdays.indexed) if (RegExp('\\b(?:$w)\\b').hasMatch(said)) i + 1];
  if (named.length != 1 || date.weekday == named.single) return '';
  // (a day counted from that one, or one more day)
  if (RegExp(r'\b(?:before|after|later|earlier|until|till|by|from|today|tomorrow|vor|nach|bis|ab|vorher|spater|spaeter|heute|morgen|ubermorgen|uebermorgen|avant|apres|jusqu|demain|antes|despues|hasta|manana|prima|dopo|entro|fino|domani)\b').hasMatch(said) ||
      RegExp(r'\d{1,4}[./-]\d{1,2}|\b\d{1,2}(?:st|nd|rd|th)\b').hasMatch(request)) {
    return '';
  }
  const names = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
  final next = DateTime(now.year, now.month, now.day + ((named.single - now.weekday) % 7 == 0 ? 7 : (named.single - now.weekday) % 7));
  return '${_isoDay(date)} is a ${names[date.weekday - 1]}, and the user said ${names[named.single - 1]}: the next one is ${_isoDay(next)}.';
}

/// Whether [request] names a day for something to be done on that may be today.
bool mayMeanToday(String request) {
  final said = plainWords(request);
  return RegExp(r'\b(?:today|tonight|now|this (?:morning|afternoon|evening)|asap|right away|immediately|heute|jetzt|sofort|aujourd|ce soir|maintenant|hoy|ahora|esta (?:tarde|noche)|oggi|stasera|adesso|'
              r'mon|tue|wed|thu|fri|sat|sun|(?:mon|tues|wednes|thurs|fri|satur|sun)days?|montag\w*|dienstag\w*|mittwoch\w*|donnerstag\w*|freitag\w*|samstag\w*|sonntag\w*|lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche|'
              r'lunes|martes|miercoles|jueves|viernes|sabado|domingo|lunedi|martedi|mercoledi|giovedi|venerdi|sabato|domenica|'
              r'jan\w*|feb\w*|mar(?:ch|s|zo)|marz|apr\w*|may|mai|jun\w*|jul\w*|aug\w*|sep\w*|okt\w*|oct\w*|nov\w*|de[cz]\w*)\b')
          .hasMatch(said) ||
      RegExp(r'\d{1,4}[./-]\d{1,2}|\b\d{1,2}(?:st|nd|rd|th)\b').hasMatch(request);
}

/// Whether [request] asks what the person remembers badly (which the app knows from their cards and quizzes, and no text says).
bool asksOwnWeakness(String request) {
  final said = plainWords(request);
  return RegExp(r'\b(?:am i|do i|i m|i am|my|ich|mein\w*|je|mes|mon|soy|mis?|sono|miei|mie|estoy|se me)\b').hasMatch(said) &&
      RegExp(r'\b(?:worst|weak\w*|struggl\w*|bad at|forget\w*|forgot\w*|schwach\w*|schwaech\w*|schlechtest\w*|schlecht|vergess\w*|faible\w*|points? faibles?|oubli\w*|debil\w*|peor|olvid\w*|debol\w*|peggio|dimentic\w*)\b').hasMatch(said);
}

/// Whether [request] wants the person's own (handwritten) work checked.
bool asksToCheckWork(String request) => RegExp(
        r'\b(?:check|correct|mark|verify|look (?:over|at)|go over|pruf\w*|pruef\w*|korrigier\w*|kontrollier\w*|schau\w*|verifie\w*|corrige\w*|revisa|comprueba|controlla|verifica|correggi) (?:\w+ ){0,3}?(?:work|solutions?|calculations?|workings?|homework|steps|losung\w*|loesung\w*|rechnung\w*|rechenweg|hausaufgabe\w*|travail|calculs?|devoirs?|trabajo|solucion|calculos?|deberes|lavoro|soluzione|calcol[oi]|compiti)\b')
    .hasMatch(plainWords(request));

/// Whether [request] wants to be reminded at some time: that is a reminder, not a task.
bool wantsReminder(String request) => !request.contains(RegExp(r'\?\s*$')) && RegExp(r'\b(?:remind me|set (?:me )?a reminder|erinner\w* mich|rappelle moi|recuerdame|ricordami)\b').hasMatch(plainWords(request));

/// Whether [request] wants the sessions of a study plan there is planned once more.
bool replans(String request) => RegExp(r'^(?:.* )?(?:replan\w*|reprogram\w*|ripianific\w*)\b|\b(?:plan|schedule|plane|planifie|planifica|pianifica) (?:the|my|these|those|them|it|all|die|meine?|alle|sie|les|mes|las|mis|le|i|l)\b.*\b(?:again|anew|neu|nochmals?|de nouveau|de nuevo|otra vez|di nuovo)$').hasMatch(plainWords(request)) && RegExp(r'\b(?:sessions?|plan\w*|lernsitzung\w*|lerneinheit\w*|seances|sesiones|sessioni)\b').hasMatch(plainWords(request));

/// Whether [request] names the note as the place.
bool namesNote(String request) => RegExp(r'\b(?:notes?|notiz|nota|list|liste|lista|page|seite|pagina|here|hier|ici|aqui|qui|under|unter|sous|bajo|sotto|below)\b').hasMatch(plainWords(request));

/// Whether what [request] asks for is to stand in the note itself ("plan my sessions and write them into the note").
bool wantsItInNote(String request) => RegExp(r'\b(?:in|into|to|under|below|ins?|unter|dans|sous|en|bajo|nella|sotto) (?:(?:this|the|my|die|diese|meine|cette|la|ma|esta|mi|questa) )?(?:notes?|notiz|nota|page|seite|pagina|table|tabelle|tableau|tabla|tabella)\b').hasMatch(plainWords(request));

/// What [request] asks of the app and none of the tools in [used] was used for, each in a few words with its tool. For a request of
/// more than one thing, of which a model may do the first and stop.
List<String> stillAsked(String request, Set<String> used) {
  if (request.contains('?')) return const [];
  final said = plainWords(request);
  bool did(List<String> names) => used.any((u) => names.any(u.startsWith));
  return [
    if (wantsReminder(request) && !did(['reminders.', 'calendar.add'])) 'the reminder (reminders.add)',
    if (RegExp(r'\b(?:tag (?:it|this|that|them|these|the|my|all)|(?:add|give) (?:\w+ ){0,3}tags?|tagge)\b').hasMatch(said) && !did(['note.addTags', 'notes.tag'])) 'the tag (note.addTags for this note, notes.tag for others)',
    if (RegExp(r'\b(?:and|und|et|y|e) (?:star|favorisiere|bookmark) (?:it|this|them|sie|diese)\b|^(?:star) (?:it|this|my|the)\b').hasMatch(said) && !did(['notes.favorite', 'pages.'])) 'the star (notes.favorite)',
    if (RegExp(r'(?<!\bto )\b(?:make|create|write|mach\w*|erstell\w*|fais|cree|haz|crea) (?:me |mir |moi )?(?:(?:some|a few|\d+|two|three|four|five|six|ten|ein paar|zwei|drei|vier|funf|zehn) )?(?:flash ?cards|karteikarten|lernkarten)\b').hasMatch(said) && !did(['cards.', 'job.', 'study.'])) 'the flashcards (cards.make or cards.add)',
  ];
}
