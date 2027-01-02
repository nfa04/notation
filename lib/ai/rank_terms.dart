/// The words a question and a passage are compared by when the notes are searched. Unlike `searchTerms` (cut to five letters, nothing under
/// three), short names and numbers count ("OS", "pH", "C++", "lecture 7"), accents do not, and only endings are taken off, so that
/// "contract" is not "contrast".
library;

const _stopWords = 'a an the and or but if of to in on at by as is are was were be been being am do does did done doing have has had having i you he she it we they me him her us '
    'them my your his its our their this that these those what which who whom whose how why when where can could would should will shall may might must not no nor so than then '
    'too very just with from about into over under for up down out there here any all some each other such only own same tell show give find explain describe say says said '
    // German
    'der die das den dem des ein eine einen einem einer eines und oder aber wenn weil dass ob ist sind war waren sein bin bist wird werden wurde hat haben hatte ich du er sie es wir '
    'ihr mich dich mir dir ihm ihn uns euch mein meine meinen meiner meinem dein deine unsere kein keine nicht auch auf aus bei bis durch fur gegen im in am an um mit nach ohne seit uber unter vom von vor zu zum zur als wie wer '
    'was wann wo warum wieso welche welcher welches welchen kann konnen soll muss mussen noch nur schon sehr so hier da dort alle alles etwas gibt mal erklare erklar zeig sag '
    // French
    'le la les un une des du de et ou mais si est sont etait etre a ont avoir je tu il elle on nous vous ils elles mon ma mes ton ta tes son sa ses ce cet cette ces que qui quoi dont '
    'quel quelle quels quelles comment pourquoi quand ne pas plus dans sur sous avec sans pour par en au aux se y '
    // Spanish and Italian
    'el los las una unos unas al del lo y o pero es son era ser esta estan ha han he yo ella ellos su sus mi mis tu que quien cual cuales como cuando donde por para con sin sobre muy '
    'gli uno di da nel nella nei della dei delle degli dello ed ma se sono ho hai abbiamo io lui lei noi voi loro mio suo che chi cosa quale quali quando dove perche non piu per tra fra '
    'questo questa quello quella ci ti si mi vi';

final _stop = _stopWords.split(' ').toSet();
final _token = RegExp(r'\p{L}[+#]+(?![\p{L}\p{N}])|[\p{L}\p{N}]+', unicode: true);

const _accents = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ç': 'c', 'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', //
  'ñ': 'n', 'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', 'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ý': 'y', 'ÿ': 'y', 'ß': 'ss', 'œ': 'oe', 'æ': 'ae',
};
final _accented = RegExp('[${_accents.keys.join()}]');

/// [text] in small letters and without accents, as words are compared.
String foldedText(String text) {
  final low = text.toLowerCase();
  return _accented.hasMatch(low) ? low.replaceAllMapped(_accented, (a) => _accents[a[0]]!) : low;
}

/// The words of [text] worth matching, in order: each folded, as it is written and without its ending.
Iterable<({String word, String stem})> _wordsOf(String text) sync* {
  for (final m in _token.allMatches(text)) {
    final raw = m[0]!;
    final w = foldedText(raw);
    final first = w.codeUnitAt(0);
    final number = first >= 0x30 && first <= 0x39;
    // (IT, OS, US: written in capitals it is a name, whatever the word means otherwise)
    final name = raw.length >= 2 && raw.length <= 4 && raw == raw.toUpperCase() && raw != raw.toLowerCase();
    if (!number && !name && (w.length < 2 || _stop.contains(w))) continue;
    yield (word: w, stem: number || name ? w : _stem(w));
  }
}

/// The words of [text] worth matching, in order, each without its ending.
List<String> rankTerms(String text) => [for (final w in _wordsOf(text)) w.stem];

const _endings = ['ing', 'ern', 'ed', 'en', 'er', 'es', 'e', 's'];

/// [w] without its ending (English and German ones, which do for most of the French and Spanish plurals), and a very long word only as far
/// as its ninth letter ("mitochondria", "mitochondrial").
String _stem(String w) {
  if (w.length > 5 && w.endsWith('ies')) w = '${w.substring(0, w.length - 3)}y';
  var again = true;
  while (again) {
    again = false;
    for (final e in _endings) {
      if (w.length - e.length < 4 || !w.endsWith(e) || (e == 's' && w.endsWith('ss'))) continue;
      w = w.substring(0, w.length - e.length);
      again = true;
      break;
    }
  }
  return w.length > 9 ? w.substring(0, 9) : w;
}

final _aboutNotes = {for (final w in 'note notes notiz notizen nota notas appunti'.split(' ')) _stem(w)};

/// The words of a question to look for: "my notes" says where, not what.
Set<String> questionTerms(String question) => rankTerms(question).toSet()..removeAll(_aboutNotes);

/// The same words, each once, also as they are written (folded): for a search that looks for them inside a text.
List<({String word, String stem})> questionWords(String question) {
  final seen = <String>{};
  return [for (final w in _wordsOf(question)) if (!_aboutNotes.contains(w.stem) && seen.add(w.stem)) w];
}
