/// The little words (and the words of requests) that tell a language, for messages of a few words. A word two of them share is in both.
const _tell = {
  'English': 'the and of to is are was were that with for as by on which from this these their they had has have be or it its not at an my me you your i do does did can could would should what why how when who where '
      'add put make write change delete remove move rename explain tell give show please fix correct translate summarise summarize more again shorter longer all about into below above after before under undo '
      'in if only every each one two three first last same other opposite there here no yes but so than any some missing fill sort order ignoring use take leave keep words word line lines sentence sentences heading headings title list need want help start me example summary bring thanks',
  'German': 'am um bis vom beim kommt der die das und ist sind war waren nicht mit von zu den dem des ein eine einen einer eines im auf für als auch sich bei oder wird werden dass aus nach zum zur sie es ich du mir mich mein meine meiner '
      'meinen einheit beispiel beispiele aufgabe aufgaben hausaufgabe hausaufgaben was warum wieso wie wann wer wo welche welcher kann kannst könntest soll bitte füge schreib schreibe mach mache lösche ändere entferne verschiebe erkläre erklär erzähl gib zeig nimm ergänze ersetze '
      'übersetze fasse zusammen mehr nochmal kürzer länger darüber davon noch hier alle rückgängig unter über nur machen fertig seite '
      'in wenn jede jeden jedes jeder zwei drei erste ersten letzte letzten alles kein keine hat habe haben wurde ja nein aber so dann da dort abschnitt absatz satz zeile überschrift liste sortiere beantworte bring stelle',
  'French': 'le la les et de des du est sont un une que qui dans pour avec sur pas par au aux ce cette ses son sa en il elle je tu moi mon ma mes me quoi pourquoi comment quand où quel quelle peux pourrais '
      'ajoute mets écris change supprime enlève déplace explique donne montre corrige traduis résume plus encore ça cela '
      'si chaque deux trois première premier dernière dernier même mais non oui phrase ligne titre liste trie première tâche cellule',
  'Spanish': 'el la los las y de del es son un una que en para con por su sus se no al lo yo tú me mi mis qué cómo cuándo dónde quién cuál puedes podrías añade agrega pon escribe cambia borra elimina quita mueve '
      'explica explícame dame muestra corrige traduce resume más otra vez esto eso sobre '
      'si cada dos tres primera primero última último mismo pero sí frase línea título lista ordena nota esta este dame dale da ejemplo tarea primera definición está',
  'Italian': 'il lo la i gli le e di del della è sono un una che in per con su non al alla io tu mi mio mia miei cosa perché come quando dove chi quale puoi potresti aggiungi metti scrivi cambia cancella elimina '
      'togli sposta spiega spiegami dammi mostra correggi traduci riassumi più ancora questo quello nel nella '
      'se ogni due tre prima primo ultima ultimo stesso ma no sì frase riga titolo lista ordina nota questa due dai dammi esempio primo definizione',
};

/// More of them that messages have and notes need not be told by: a word that another language has too would make a note less clear.
const _talk = {
  'English': 'now today tomorrow yesterday minutes hours week weeks practise practice study learn work am im ive think know due too much many really just also still already finally we our us he she him her will won don didn doesn got finished done agree without next monday tuesday wednesday thursday friday saturday sunday',
  'German': 'einem jetzt heute morgen gestern schon doch mal zu viel viele wir uns unser unsere ohne nächste nächsten sehr fehlt fehlen steht falsch montag dienstag mittwoch donnerstag freitag samstag sonntag',
  'French': 'on nous vous sera serons sommes était déjà sans très trop aussi ne finalement maintenant aujourd hui demain hier manque lundi mardi mercredi jeudi vendredi samedi dimanche',
  'Spanish': 'él ella nosotros somos ya ahora hoy mañana ayer sin muy también falta faltan demasiado lunes martes miércoles jueves viernes sábado domingo',
  'Italian': 'noi siamo erano era già ora adesso oggi domani ieri senza molto troppo anche manca mancano lunedì martedì mercoledì giovedì venerdì sabato domenica',
};
final _talked = {for (final e in _talk.entries) e.key: e.value.split(' ').toSet()};
final _words = {for (final e in _tell.entries) e.key: e.value.split(' ').toSet()};

/// The language of what a person asks, by its English name: that of the first of [messages] (the newest first) that shows one. Words
/// in quotation marks are not counted, since they are often the note's. Null when none of them is clear.
String? requestLanguage(Iterable<String> messages) => _languageOf(messages, surely: false);

/// The language a note is written in, by its English name. Formulas, code and single letters say nothing about it, and it is only named
/// when it is clear: a note taken for one in another language is gone on with in that language. Null otherwise.
String? noteLanguage(String note) => _languageOf([
      note.replaceAll(RegExp(r'^\s*(```|~~~)[\s\S]*?^\s*\1', multiLine: true), ' ').replaceAll(RegExp(r'\$\$[^$]*\$\$|\$[^$\n]*\$|`[^`\n]*`|\\[a-zA-Z]+|https?://\S+'), ' ').replaceAll(RegExp(r'(?<!\p{L})\p{L}(?!\p{L})', unicode: true), ' '),
    ], surely: true);

String? _languageOf(Iterable<String> messages, {required bool surely}) {
  for (final message in messages) {
    final text = message.toLowerCase().replaceAll(RegExp('"[^"]*"|“[^”]*”|„[^“”]*[“”]|«[^»]*»'), ' ');
    final count = {for (final l in _words.keys) l: 0}, seen = {for (final l in _words.keys) l: <String>{}};
    for (final m in RegExp(r'\p{L}+', unicode: true).allMatches(text)) {
      for (final e in _words.entries) {
        if (e.value.contains(m[0]) || !surely && _talked[e.key]!.contains(m[0])) {
          count[e.key] = count[e.key]! + 1;
          seen[e.key]!.add(m[0]!);
        }
      }
    }
    final ranked = count.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final most = ranked[0].value, next = ranked[1].value;
    // (one word, however often it is there, says nothing: Mia in a plan of who cleans is a name, and "mia" Italian)
    if (surely) return seen[ranked[0].key]!.length >= 2 && (most >= 2 && most >= next * 2 || most >= 6 && most >= next + 3) ? ranked[0].key : null;
    if (most >= 1 && next == 0 || most >= next + 2 || most >= 3 && most > next) return ranked[0].key;
  }
  return null;
}
