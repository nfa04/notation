import '../ai/flashcards.dart';
import '../l10n/language.dart';
import '../markdown/markdown_table.dart';

/// Vocabulary lists: two columns, the word and what it means, written by hand or typed. Every row becomes two cards (the word asks for
/// the meaning, the meaning asks for the word), kept in the usual deck of the note and scheduled like any other card.

/// One row of a vocabulary list.
class VocabularyEntry {
  final String word;
  final String meaning;

  const VocabularyEntry(this.word, this.meaning);

  @override
  bool operator ==(Object other) => other is VocabularyEntry && other.word == word && other.meaning == meaning;

  @override
  int get hashCode => Object.hash(word, meaning);

  @override
  String toString() => 'VocabularyEntry($word, $meaning)';
}

/// The setting that says whether vocabulary cards are answered by typing (on unless set to `0`), and the one that says whether accents
/// count when what was typed is compared with the answer (they do not unless set to `1`).
const typedVocabularySetting = 'review_typed_vocabulary';
const typedAccentsSetting = 'review_typed_accents';

/// The mark a vocabulary card carries in its media: the way it asks (`f`: the word asks for the meaning, `r`: the other way).
const vocabularyMark = 'vocab';

/// Whether [row] is the head of a vocabulary table ("Word | Meaning" and the like, in any language the app has).
bool looksLikeVocabularyHead(List<String> row) {
  if (row.length < 2) return false;
  final heads = {
    for (final w in ['word', 'words', 'term', 'vocabulary', 'meaning', 'translation', 'definition', tr('Word'), tr('Meaning'), tr('Translation'), tr('Vocabulary')]) w.toLowerCase(),
  };
  return heads.contains(row[0].trim().toLowerCase()) && heads.contains(row[1].trim().toLowerCase());
}

/// The entries of the tables in [text] (Markdown): the first two columns of every row with a word and a meaning, not the head of a
/// table. Other text, and rows that miss a side, are left out.
List<VocabularyEntry> vocabularyEntries(String text) {
  final out = <VocabularyEntry>[];
  final block = <String>[];
  void flush() {
    if (block.length >= 2 && tableSeparator.hasMatch(block[1])) {
      for (var i = 0; i < block.length; i++) {
        if (i == 1 || i == 0) continue; // (the head and the line under it)
        final cells = [for (final s in cellSpans(block[i])) cellText(block[i], s)];
        if (cells.length >= 2 && cells[0].isNotEmpty && cells[1].isNotEmpty) out.add(VocabularyEntry(cells[0], cells[1]));
      }
    }
    block.clear();
  }

  for (final line in text.split('\n')) {
    if (isTableRow(line)) {
      block.add(line);
    } else {
      flush();
    }
  }
  flush();
  return out;
}

/// The entries of rows of cells read from a table that was written by hand: a row needs both sides, a head is left out.
List<VocabularyEntry> vocabularyFromRows(Iterable<List<String>> rows) => [
      for (final r in rows)
        if (r.length >= 2 && r[0].trim().isNotEmpty && r[1].trim().isNotEmpty && !looksLikeVocabularyHead(r)) VocabularyEntry(r[0].trim(), r[1].trim()),
    ];

/// Two cards for each entry, word to meaning and meaning to word. An entry that is there twice makes its cards once.
List<Flashcard> vocabularyCards(Iterable<VocabularyEntry> entries, {int? page}) {
  final seen = <String>{};
  final out = <Flashcard>[];
  for (final e in entries) {
    final word = e.word.trim(), meaning = e.meaning.trim();
    if (word.isEmpty || meaning.isEmpty) continue;
    if (seen.add('$word\u0000$meaning')) {
      out.add(Flashcard(word, meaning, page: page, media: {vocabularyMark: 'f'}));
      out.add(Flashcard(meaning, word, page: page, media: {vocabularyMark: 'r'}));
    }
  }
  return out;
}

/// Whether [card] is a vocabulary card (it is answered by typing when the person asked for that).
bool isVocabularyCard(Flashcard card) => card.kind == CardKind.basic && card.media?[vocabularyMark] != null;

/// What [text] is when only what is said counts: letters in lower case and spaces made one; with [accents] off the
/// accents too (é is e, ü is u, ß is ss).
String foldAnswer(String text, {bool accents = true}) {
  var t = text.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
  t = t.replaceAllMapped(RegExp(r'\s*([,;/])\s*'), (m) => m[1]!);
  if (!accents) {
    final b = StringBuffer();
    for (final r in t.runes) {
      final c = String.fromCharCode(r);
      b.write(_plain[c] ?? c);
    }
    t = b.toString();
  }
  return t;
}

/// Whether what was typed says what the answer says: the case, extra spaces and (with [accents] off) accents do not matter. An answer with
/// several ways to say it ("house, home" or "house / home" or "house; home") is right with any one of them, or with all of them.
bool answersMatch(String typed, String expected, {bool accents = true}) {
  final got = foldAnswer(typed, accents: accents);
  if (got.isEmpty) return false;
  final want = foldAnswer(expected, accents: accents);
  if (got == want) return true;
  final ways = want.split(RegExp(r'[,;/]')).map((w) => w.trim()).where((w) => w.isNotEmpty);
  if (ways.contains(got)) return true;
  // all of them, in any order
  final said = got.split(RegExp(r'[,;/]')).map((w) => w.trim()).where((w) => w.isNotEmpty).toSet();
  return said.length > 1 && said.length == ways.toSet().length && said.containsAll(ways);
}

const _plain = <String, String>{
  'á': 'a', 'à': 'a', 'â': 'a', 'ä': 'a', 'ã': 'a', 'å': 'a', 'ā': 'a', 'ă': 'a', 'ą': 'a',
  'ç': 'c', 'ć': 'c', 'č': 'c',
  'ď': 'd',
  'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ę': 'e', 'ě': 'e',
  'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i', 'ī': 'i', 'ı': 'i',
  'ł': 'l', 'ĺ': 'l',
  'ñ': 'n', 'ń': 'n', 'ň': 'n',
  'ó': 'o', 'ò': 'o', 'ô': 'o', 'ö': 'o', 'õ': 'o', 'ø': 'o', 'ō': 'o', 'ő': 'o',
  'ŕ': 'r', 'ř': 'r',
  'ś': 's', 'š': 's', 'ş': 's',
  'ť': 't', 'ţ': 't',
  'ú': 'u', 'ù': 'u', 'û': 'u', 'ü': 'u', 'ū': 'u', 'ů': 'u', 'ű': 'u',
  'ý': 'y', 'ÿ': 'y',
  'ź': 'z', 'ž': 'z', 'ż': 'z',
  'ß': 'ss', 'æ': 'ae', 'œ': 'oe',
};
