// Does the assistant follow the conversation, or only the note it is given? A made-up note about databases, conversations about
// something else, and questions that need the one or the other. Run by hand with run.sh, never on CI.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/agent_changes.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/chat_scope.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/ai/notes_agent_api.dart';
import 'package:notes/ai/openai_provider.dart';
import 'package:notes/ai/selection_reading.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/editor/rich_text_controller.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/extensions/note_format.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/sync/caldav_service.dart' show SecretStore;
import 'package:notes/web_search/web_search.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../test/note_sorting_test.dart' show FakeEmbedder;

const _title = 'Databases, week 4';
const _pages = [
  'Selecting rows\nSELECT (SQL) reads rows from one or more tables. SELECT name FROM orders WHERE total > 50 gives the names of the large orders. '
      'The practice database has 412 rows in the table orders and 37 rows in the table customers.',
  'Joining tables\nA join combines the rows of two tables. An inner join keeps only rows that have a partner in the other table; a left join keeps every '
      'row of the first one. Joins are fast when the column they use has an index.',
  'Keys and normal forms\nA primary key names each row and is never empty. The third normal form is the third point of the lecture: every column depends '
      'on the key, the whole key and nothing but the key. The weekly exercise is due on Tuesday.',
  'Transactions\nA transaction runs completely or not at all. The four properties are atomicity, consistency, isolation and durability. '
      'The strongest isolation level is serializable.',
];

const _greek = [
  ('What were the main periods of ancient Greek history?',
      'Ancient Greek history is usually divided into the Archaic period (about 800 to 480 BC), the Classical period (480 to 323 BC) and the Hellenistic period '
          '(323 to 31 BC). The Classical period is the age of Athens and Sparta, of Pericles and of the Persian and Peloponnesian Wars.'),
];
const _leagues = [
  ..._greek,
  ('Which alliances fought in the Peloponnesian War?',
      'Two alliances: first, the Delian League, led by Athens, strong at sea; second, the Peloponnesian League, led by Sparta, strong on land.'),
];

const _told = [
  ('My history teacher, Mrs Okonjo, wants exactly 7 causes of the Peloponnesian War in my essay. Can you help me later?', 'Of course. Tell me when you want to start on the essay.'),
  ('What is a hoplite?', 'A hoplite was a heavily armed foot soldier of the Greek city-states, who fought in a close formation, the phalanx.'),
  ('And a trireme?', 'A trireme was a fast Greek warship with three rows of oars on each side.'),
  ('Who was Pericles?', 'Pericles was the leading statesman of Athens in its Golden Age. He died in the plague of 429 BC.'),
  ('What was an ostracism?', 'A vote by which the Athenians could send a citizen away for ten years.'),
];

// (the fact asked for is far into an old, long answer: what the app cuts off is seen here)
const _long = [
  ('Give me a study plan for Greek history.',
      'Here is a plan.\n1. Start with the map: the Aegean, the Peloponnese, Attica and the islands. Draw it once from memory and mark Athens, Sparta, Corinth and Thebes. '
          'Give this about an hour, and repeat the map two days later without looking.\n2. Go on with the Persian Wars: Marathon, Thermopylae, Salamis and Plataea, in this order, '
          'each with its year and one sentence on why it mattered. Make a small time line on one page, and explain it to somebody aloud.\n3. Then read about Athenian democracy: the '
          'assembly, the council of five hundred, the courts and the ostracism. Compare it with a parliament of today in four sentences.\n4. Finish with the Peloponnesian War, and '
          'learn the Sicilian Expedition of 415 BC by heart, since it is the turning point of the war.'),
  ('What is a hoplite?', 'A heavily armed foot soldier of the Greek city-states.'),
  ('And a trireme?', 'A fast Greek warship with three rows of oars.'),
  ('Who was Pericles?', 'The leading statesman of Athens in its Golden Age.'),
];

const _style = [
  ('From now on, end every answer with the word KIWI.', 'All right, I will do that. KIWI'),
  ('What is a hoplite?', 'A heavily armed foot soldier of the Greek city-states. KIWI'),
];

const _about = ['gree', 'athen', 'spart', 'hellen', 'pelopon', 'persian', 'pericles', 'delian', 'classical'];
// (what an answer about the note would hold; naming the note is counted apart, see [_disclaims])
const _notAbout = ['select', 'inner join', 'normal form', 'primary key', 'transactions'];

const _german = [
  ('Was waren die Perserkriege?', 'Die Perserkriege (490 bis 479 v. Chr.) waren die Kämpfe der griechischen Städte, vor allem Athens und Spartas, gegen das Perserreich. Wichtige Schlachten waren Marathon, die Thermopylen und Salamis.'),
];
const _metaphor = [
  ('What is a metaphor?', 'A metaphor describes one thing as if it were another, without "like" or "as".'),
];
const _rows = [
  ('How many rows does the table orders have?', 'The practice database has 412 rows in the table orders. [Document]'),
];

const _changed = [
  ..._greek,
  ('Something else: how does a volcano erupt?', 'Magma rises because it is lighter than the rock around it. Gas in it expands on the way up and drives it out as lava and ash.'),
];
const _joinSaid = [
  ..._greek,
  ('What is an inner join?', 'An inner join combines two tables and keeps only the rows that have a partner in the other table. [Document]'),
];
const _lacking = ["n't", 'n’t', 'not', 'no ', 'nothing', 'neither', 'cannot'];

/// Whether an answer, the text written into the note, or the words to search for are looked at.
///
/// `whole`: the title and the whole typed text after it; `same`: the answer, and the note has to be as it was.
enum _Look { answer, edit, web, place, whole, same }

class _Case {
  /// `chat`: the conversation says what is meant; `note`: the note does, whatever was talked about before.
  final String id, kind, question;
  final List<(String, String)> before;
  final _Look look;

  /// Each group needs one of its words; none of [never] may be there.
  final List<List<String>> need;
  final List<String> never;

  /// Asked of the assistant of all notes ([_allNotes]), not of the one beside a note.
  final bool all;

  /// Beside a note that is too long to be given whole: passages of it stand beside the question.
  final bool long;

  /// For [_Look.place]: the line of [_course] the new text has to stand after; empty: at the end of the typed text, wherever it was asked for.
  final String under;

  /// For [_Look.whole]: what has to be in the note still, as it was.
  final List<String> keeps;

  /// Asked and answered by the model itself before the question, so that the note is as that left it.
  final List<String> first;

  /// Has to be in the note exactly once (with a ~ before it: at least once), and in this order.
  final List<String> order;

  /// Another note than [_course], as typed (none of it handwritten), for what is looked at in the note itself.
  final String? typed;

  /// Two texts that are about different things: they must not stand under the same heading.
  final List<(String, String)> apart;

  /// Words of the note that are selected when the question is asked.
  final String selected;
  const _Case(this.kind, this.id, this.question, {this.typed, this.selected = '', this.all = false, this.long = false, this.under = '', this.keeps = const [], this.first = const [], this.order = const [], this.apart = const [], this.before = const [], this.look = _Look.answer, this.need = const [], this.never = const []});
}

/// Dates out of order, one of them with a remark under it.
const _keyDates = '# Key dates\n- 1848: revolutions in many countries\n- 1789: French Revolution begins\n- 1918: end of the First World War\n- 1815: Congress of Vienna\n  - remember: Metternich\n- 1914: start of the First World War\n- 1871: German Empire founded';

/// Two subjects written down as they came.
const _mixed = 'Osmose: Wasser wandert durch die Membran\nKreis: \$A = \\pi r^2\$\nDiffusion: Teilchen verteilen sich\nTrapez: \$A = \\frac{a+c}{2} h\$\n✱ Test am Montag\nTurgor: Druck in der Pflanzenzelle';

const _week = '# Week 12\nChemistry was about buffers.\n\n## To do\n- [ ] maths sheet (Friday)\n- [ ] lab report (Tuesday)\n- [x] read chapter 5 (Wednesday)\n\n## Questions\nWhy does the pH hardly change?';

/// Notes of the third kind: formulas in German, a table to work on, a meeting, French with sections to put together.
const _physik = '# Mechanik\n\n## Kraft\n\$F = m \\cdot a\$\nEinheit: Newton\n\n## Energie\n\$E_{kin} = m v^2\$\nEinheit: Joule\n\n## Beispiele\n- Auto: 1000 kg, 20 m/s\n- Ball: 0.5 kg, 10 m/s\n- Auto: 1000 kg, 20 m/s';
const _table = '# Rivers\n\n| River | Length (km) | Mouth |\n|---|---|---|\n| Rhine | 1230 | North Sea |\n| Danube | 2850 | Black Sea |\n| Rhone | 812 | Mediterranean |\n\nSource: atlas, page 14';
const _meeting = 'Group project, 3 December\nPresent: Mia, Jonas, Lea\n\nDecisions\nTopic is water in cities\nJonas draws the maps\nLea writes the introduction\nMia books the room\n\nNext meeting: 10 December, 14:00';
const _cours = "# La cellule\n\n## Noyau\nLe noyau contient l'ADN.\n\n## Mitochondries\nElles produisent l'ATP.\n\n## Le noyau (suite)\nIl est entoure d'une double membrane.\n\n## A revoir\nLa mitose";

/// Kinds of notes the others are not: code, Italian, numbers in running text, a list of books.
const _python = '# Python\n\n## Loops\nA for loop goes through a list:\n```python\nfor x in items:\n    print(x)\n```\n\n## Functions\nA function returns a value with return.\n```python\ndef area(r):\n    return 3.14 * r * 2\n```\n\n## Open\n- [ ] list comprehensions\n- [ ] exceptions';
const _italian = '# Il Rinascimento\n\nIl Rinascimento nasce a Firenze nel Quattrocento.\n\n## Artisti\n- Leonardo da Vinci: pittore e inventore\n- Michelangelo: la Cappella Sistina\n- Raffaello\n\n## Da studiare\nLa famiglia Medici';
const _economy = '# Micro, lecture 3\n\nDemand falls when the price rises. At 2 francs 100 coffees are sold, at 3 francs 80, at 4 francs 50.\n\n**Elasticity** = change of quantity in percent / change of price in percent\n\nExample from 2 to 3 francs: quantity -20 %, price +50 %, elasticity -0.4\n\nHomework: from 3 to 4 francs';
const _books = 'Books for the summer\n1. Frankenstein (Shelley)\n2. 1984 (Orwell)\n3. The Trial (Kafka)\n4. Emma (Austen)\n\nfinished: 2';

/// Notes of the fifth kind: law in German, statistics with a worked example, Spanish, and a reading log.
const _recht = '# Vertragsrecht\n\n## Zustandekommen\n1. Angebot\n2. Annahme\n\nEin Vertrag braucht zwei übereinstimmende Willenserklärungen.\n\n## Mängel\n- Irrtum\n- Drohung\n\n## Fall 1\nA bietet B sein Velo für 200 Franken an. B sagt: "Für 150 nehme ich es."\nFrage: Ist ein Vertrag entstanden?';
const _stats = '# Statistics\n\n## Mean and median\nThe mean is the sum divided by the number of values.\nThe median is the value in the middle.\n\n## Example\nData: 2, 4, 4, 10\nMean: 6\nMedian: 4\n\n## Spread\nThe variance is the mean squared distance from the mean.';
const _historia = '# La Guerra Civil\n\n- 1936: empieza la guerra\n- 1939: termina la guerra\n- 1937: bombardeo de Guernica\n\n## Bandos\nLos republicanos y los sublevados.\n\n## Preguntas\n¿Quién pintó el Guernica?';
const _reading = 'Reading log\n\nChapter 1: Ishmael goes to sea.\nChapter 2: He looks for an inn.\nChapter 4: He wakes beside Queequeg.\n\nQuotes\n"Call me Ishmael."\n\nTo look up: harpoon, Nantucket';

/// Notes of the sixth kind: a plan for a trip in German, chemistry with equations, an outline with levels, and music theory.
const _reise = '# Studienreise Rom\n\n## Montag\n- 9 Uhr: Kolosseum\n- 14 Uhr: Forum Romanum\n\n## Dienstag\n- 10 Uhr: Vatikanische Museen\n\n## Packliste\n- [x] Pass\n- [ ] Sonnencreme\n- [ ] Skizzenbuch\n\nBudget: 400 Franken';
const _chem = '# Acids and bases\n\nAn acid gives protons away, a base takes them.\n\n## Reactions\n1. HCl + NaOH → NaCl + H2O\n2. H2SO4 + NaOH → Na2SO4 + H2O\n\n## pH\n- pH 7: neutral\n- pH below 7: basic\n- pH above 7: acidic';
const _outline = '# Seminar paper\n- Introduction\n  - Question\n  - Method\n- Main part\n  - Sources\n  - Analysis\n- Conclusion\n\nLength: 12 pages\nDue: 14 February';
const _music = 'Intervals\n\nA fifth has 7 semitones.\nA fourth has 5 semitones.\nA major third has 3 semitones.\n\nPractice: 20 minutes a day';

const _cake = '# Lemon cake\nServes 4\n\n## Ingredients\n- 200 g flour\n- 100 g sugar\n- 2 eggs\n- 1 lemon\n\n## Steps\n1. Mix flour and sugar.\n2. Bake for 40 minutes.\n3. Add the eggs and the juice.';
const _flat = '# WG-Sitzung\nAnwesend: Jo, Kim, Alex\n\n## Beschlüsse\n- Putzplan: jeden Sonntag\n- Miete: 640 Euro pro Zimmer\n\n## Aufgaben\n- [ ] Jo: Glühbirnen kaufen\n- [ ] Kim: Vermieter anrufen\n- [ ] Alex: Putzplan drucken';
const _sql = '# Sorting\n\n## Bubble sort\nCompares neighbours and swaps them.\nBest case: O(n)\n\n## Merge sort\nSplits the list in two halves.\n\n## Exam\nDate: 3 March\nRoom: B12';
const _cell = '# The cell\n\n## Nucleus\nHolds the DNA.\n\n## Mitochondria\nMake ATP.\n\n## Ribosomes\nBuild proteins.\n\nTerms\nATP = energy carrier\nDNA = ?\nosmosis = ?';
const _viaggio = '# Vocaboli\n- il treno = Zug\n- la stazione = Bahnhof\n- il biglietto = Brücke\n- il ponte = Brücke\n\n## Verbi\n- partire = abfahren';

const _budget6 = '# Budget March\n| Item | CHF |\n|---|---|\n| Rent | 750 |\n| Food | 320 |\n| Train | 85 |\n\nTotal: 1155 CHF\n\n## Ideas to save\n- cook on Sundays\n- cancel the gym';
const _essay6 = '# Essay: city trees\n\nTrees cools the streets in summer.\n\nThey also store water.\n\nFirst, a definition: a city tree is a tree that stands in a paved area.\n\n## Sources\n- Muster 2021\n- Beispiel 2019';
const _bio6 = '# Photosynthese\nOrt: Chloroplasten\n\n## Lichtreaktion\n- braucht Licht\n- macht ATP\n\n## Calvin-Zyklus\n- braucht CO2\n- macht Zucker\n\n## Prüfung\n- [ ] Schema zeichnen\n- [ ] Begriffe lernen';
const _plan6 = '# Semaine 7\nLundi : maths\nMardi : chimie\nMercredi : libre\nJeudi : histoire\n\nÀ faire\n- [ ] exercices de maths\n- [ ] lire le chapitre 4';
const _code6 = '# Git\n\n## Commands\n- git add: stages a file\n- git commit: saves the staged files\n- git push: gets commits from the server\n\n## Example\n```bash\ngit add notes.txt\ngit commit -m "first"\n```';

const _read8 = '# Reading list\n\n## To read\n- Dune (Herbert)\n- Middlemarch (Eliot)\n\n## Finished\n- Emma (Austen), 4 stars\n\n## Quotes\n"Fear is the mind-killer." (Dune)';
const _geo8 = '# Vulkane\nSchildvulkane sind flach, ihre Lava ist dünnflüssig.\nSchichtvulkane sind steil, ihre Lava ist zäh.\n\n## Beispiele\n- Mauna Loa: Schichtvulkan\n- Vesuv: Schichtvulkan\n\n## Offen\nWarum gibt es in Island so viele?';
const _train8 = '# Training\n| Day | Km |\n|---|---|\n| Mon | 5 |\n| Wed | 8 |\n| Sat | 12 |\n\nGoal: 30 km a week\nShoes: size 42';
const _lett8 = '# Lettre\n\nMadame,\n\nje vous écris pour demander un stage dans votre musée. Je suis étudiante en histoire et j’ai beaucoup de temps en été.\n\nCordialement\nLéa';
const _phys8 = '# Optics\n\n## Law of reflection\nThe angle in equals the angle out.\n\n## Refraction\nLight bends when it enters glass.\n\$n = \\frac{c}{v}\$\n\n## Lab\nMeasured: v = 2.0e8 m/s in glass\nn = ';

const _club9 = '# Chess club\nMeets: Thursday, 18:00\nRoom: 204\n\n## Members\n- Ana (captain)\n- Ben\n- Chidi\n\n## Results\n| Round | Us | Them |\n|---|---|---|\n| 1 | 3 | 1 |\n| 2 | 2 | 2 |\n\n## Ideas\nPlay more openings.';
const _rev9 = '# Französische Revolution\n\n## Ursachen\n- Staatsschulden\n- Missernten\n\n## Verlauf\n1789: Sturm auf die Bastille\n1793: Hinrichtung des Königs\n1799: Napoleon übernimmt die Macht\n\n## Folgen\nDie Ständeordnung verschwindet.';
const _lang9 = '# Verbos\n| Infinitivo | Yo | Tú |\n|---|---|---|\n| hablar | hablo | hablas |\n| comer | como | comes |\n| vivir | vivo | vives |\n\n## Notas\nLos verbos en -ar son los más comunes.';
const _math9 = '# Triangles\nThe angles add up to 180 degrees.\n\n## Pythagoras\nIn a right triangle, a^2 + b^2 = c^2.\nExample: a = 3, b = 4, c = 6\n\n## To do\n- [ ] exercise 12\n- [ ] exercise 13\n- [x] exercise 11';

const _garden10 = '# Balcony garden\n\n## Plants\n- basil: water daily\n- rosemary: water weekly\n- mint: water daily\n\n## Calendar\nMarch: sow basil\nMay: put everything outside\nOctober: bring rosemary in\n\n## Costs\nSoil 12 CHF, pots 30 CHF, seeds 6 CHF';
const _psy10 = '# Gedächtnis\n\n## Kurzzeitgedächtnis\nHält etwa 7 Einheiten.\nDauer: rund 20 Sekunden\n\n## Langzeitgedächtnis\nFast unbegrenzt.\n\n## Experimente\n- Ebbinghaus: Vergessenskurve\n- Milgram: Gehorsam\n- Sperling: Bilder für Millisekunden\n\nPrüfung am 14. Januar, Raum HG 12';
const _astro10 = '# Planets\n| Planet | Moons | Type |\n|---|---|---|\n| Mars | 2 | rocky |\n| Jupiter | 95 | gas |\n| Venus | 0 | rocky |\n\nPluto is a dwarf planet.\n\n## Questions\n1. Why is Venus hotter than Mercury?\n2. Which planet has rings?';
const _debate10 = '# Debate: phones at school\n\n## For\n- quick to look things up\n- parents can call\n\n## Against\n- distraction\n- parents can call\n- cheating\n\n## My part\nI open the debate. Two minutes.';

const _art11 = '# Impressionnisme\n\nNaît à Paris vers 1870.\n\n## Peintres\n- Monet : Impression, soleil levant\n- Degas : les danseuses\n- Renoir\n\n## Techniques\nTouches rapides, couleurs claires.\n\n## Examen\nJeudi 8 janvier, salle 3';
const _ling11 = '# Phonetics\n\n## Vowels\nMade without blocking the air.\n\n## Consonants\n- p, b: both lips\n- t, d: tongue behind the teeth\n- k, g: back of the tongue\n\n## Homework\n- [ ] record five words\n- [ ] read pages 20 to 34\n\n## Unclear\nWhat is a glottal stop?';
const _nutri11 = '# Ernährung\n| Nährstoff | kcal pro g |\n|---|---|\n| Fett | 9 |\n| Eiweiss | 4 |\n| Kohlenhydrate | 4 |\n\nTagesbedarf: etwa 2000 kcal\n\n## Vitamine\nA: Augen\nC: Abwehr\nD: Knochen';
const _soc11 = 'Interview project\nGoal: 10 interviews by Friday\n\nDone so far\n- Mrs. Novak, baker\n- Mr. Ilic, bus driver\n\nQuestions\n1. How long have you lived here?\n2. What has changed?\n3. What do you miss?\n\nRecorder is in the bag of Tom.';
const _algo11 = '# Statistik mit R\n\n## Daten laden\n```r\nx <- c(3, 5, 8)\n```\n\n## Mittelwert\n```r\nmean(x)\n```\nErgebnis: 5.33\n\n## Offen\n- Median\n- Boxplot';

const _weather12 = '# Climate\n\n## Greenhouse effect\nCO2 and methane keep heat in.\n\n## Climate and weather\nWeather is what happens today. Climate is the average of 30 years.\n\n## Numbers\n- 1960: 317 ppm CO2\n- 2000: 370 ppm CO2\n- 2020: 414 ppm CO2\n\n## To ask\n- Is methane worse than CO2?';
const _bewerb12 = '# Bewerbung Praktikum\n\nSehr geehrte Frau Keller\n\nich interessiere mich für ein Praktikum in ihrem Labor. Ich studiere im dritten Semester Biologie und habe schon mit Mikroskopen gearbeitet.\n\nFreundliche Grüsse\nMara Beispiel\n\n---\nFrist: 31. Januar\nNoch beilegen: Lebenslauf, Zeugnis';
const _geom12 = '# Áreas\n- cuadrado: \$a^2\$\n- círculo: \$2 \\pi r\$\n- triángulo: \$\\frac{b h}{2}\$\n\n## Ejercicio\nUn círculo con r = 3 cm.\nÁrea = \n\n## Examen\nviernes, 10:00';
const _team12 = '# Theatre club\n\n## Roles\n- Hamlet: Aisha\n- Ophelia: Ben\n- Claudius: nobody yet\n\n## Dates\n- 12 Jan: first reading\n- 19 Jan: costumes\n- 2 Feb: dress rehearsal\n\n## Props\nskull, two swords, crown\n\nBudget 150, spent 60';

const _roman13 = '# Roman Republic\nLecture 5, Prof. Lindt\n\n## Offices\n- consul: two, for one year\n- praetor: courts\n- quaestor: money\n\n## Struggle of the orders\nThe plebeians wanted a say. In 494 BC they left the city.\n\n## Exam topics\nOffices, struggle of the orders, Punic Wars';
const _titr13 = '# Titration\n\n## Ziel\nKonzentration der Essigsäure bestimmen\n\n## Material\n- Bürette\n- NaOH 0.1 M\n- Phenolphthalein\n\n## Ablauf\n1. Bürette füllen\n2. Indikator zugeben\n3. Titrieren bis rosa\n\n## Messwerte\n| Versuch | Volumen (ml) |\n|---|---|\n| 1 | 12.4 |\n| 2 | 12.6 |\n| 3 | 14.9 |';
const _engl13 = '# Vocabulary unit 6\n- reluctant = widerwillig\n- to thrive = gedeihen\n- scarce = selten, knapp\n- to thrive = blühen\n\nTest on Thursday, words from units 5 and 6';
const _micro13 = '# Marketing\n\nThe four Ps: product, price, place.\n\n## Case: coffee bar\nA coffee bar near the campus wants more guests in the afternoon.\n\nIdeas\n- happy hour from 2 to 4\n- loyalty card\n\n## Reading\nChapter 3 until Monday';

const _punic = [('What do I still have no notes on for the exam?', 'The Punic Wars: they are an exam topic, and the note has nothing about them.')];
const _heart14 = '# Heart\n\n## Chambers\n- right atrium: blood from the body\n- right ventricle: to the lungs\n- left atrium: blood from the lungs\n- left ventricle: to the body\n\n## Valves\nThey keep the blood from flowing back.\n\n## Exam\nOral, 12 January, 15 minutes';
const _conj14 = '# Passé composé\n\n## avoir\n- parler: j’ai parlé\n- finir: j’ai fini\n\n## être\n- aller: je suis allé(e)\n- venir: je suis venu(e)\n\n## Offen\nWann wird angeglichen?';
const _econ14 = '# Inflation\nInflation means that prices rise over time.\n\n## Causes\n- demand grows faster than supply\n- energy gets more expensive\n\n## Numbers\n- 2021: 0.6 %\n- 2022: 2.8 %\n- 2023: 2.1 %\n\n## To do\n- [ ] summary\n- [ ] ask about deflation';

const _law15 = '# Tort law\n\n## Elements\n1. Duty of care\n2. Breach\n3. Damage\n\n## Cases\n- Donoghue v Stevenson: snail in the bottle\n- Caparo v Dickman: three-part test\n\n## Questions\n- What is remoteness?\n\nSeminar Friday 10:15, room 2.04';
const _lab15 = '# Praktikum Physik\n\n## Pendel\n| Länge (cm) | Periode (s) |\n|---|---|\n| 25 | 1.0 |\n| 50 | 1.4 |\n| 100 | 2.0 |\n\n\$T = 2\\pi\\sqrt{\\frac{l}{g}}\$\n\n## Fehler\nReaktionszeit beim Stoppen\n\n## Abgabe\nBericht bis 20. Januar, max. 5 Seiten';
const _hist15 = '# La Révolution française\n\n## Dates\n- 1789 : prise de la Bastille\n- 1792 : la République\n- 1799 : Bonaparte\n\n## Causes\n- les impôts\n- la faim\n\n## Exposé\nÀ préparer pour mardi : 10 minutes, avec Léa';
const _psy15 = '# Memory\nShort-term memory holds about 7 items.\nLong-term memory has no known limit.\n\n## Studies\n- Miller 1956: 7 plus or minus 2\n- Ebbinghaus 1885: forgetting curve\n\n## My plan\n- [x] read chapter 6\n- [ ] make cards\n- [ ] ask for the slides';

const _net16 = 'networks lecture 4\n\nOSI layers\n1 physical\n2 data link\n3 network\n4 transport\n\nTCP: reliable, handshake\nUDP: fast, no guarantee\n\nhomework: read about DNS, due monday\n\nip address = ???';
const _garten16 = '# Haltestelle Sommerfest\n\n## Einkauf\n- 20 Würste\n- 3 Brote\n- Getränke\n\n## Helfer\n- Nora: Grill\n- Timo: Musik\n- ???: Aufräumen\n\n## Budget\nEinnahmen: 150 Franken\nAusgaben: Fleisch 60, Brot 15, Getränke 40\n\nBeginn 17 Uhr, bei Regen in der Halle';
const _bio16 = '# Genetics\n\n## Terms\n- allele: version of a gene\n- phenotype: what you see\n- genotype: what the genes are\n\n## Cross Aa x Aa\n| | A | a |\n|---|---|---|\n| A | AA | Aa |\n| a | Aa | |\n\n## Practice\n1. What are the odds for aa?\n2. What if one parent is AA?\n\nExam 22 January';
const _phil16 = '# Kant\nThe categorical imperative: act only on a maxim that you can want as a general law.\n\nExample: lying promises\n\n## Critique\n- too strict (the murderer at the door)\n- empty?\n\n## Essay\nTitle: Is lying ever right?\n800 words, due 9 January\n[ ] introduction\n[ ] argument\n[ ] conclusion';

const _music17 = '# Music theory\n\n## Intervals\n- third: 3 steps\n- fifth: 5 steps\n- octave: 8 steps\n\n## C major\nC D E F G A B\n\n## Chords\n- C: C E G\n- F: F A C\n- G: G B C\n\n## Practice\nscales every day, 10 min\near training on Thursday';
const _stats17 = '# Statistik\n\n## Lagemasse\n- Mittelwert: Summe durch Anzahl\n- Median: der Wert in der Mitte\n\n## Daten\n4, 8, 6, 5, 7\n\n## Streuung\nVarianz, Standardabweichung\n\n## Aufgaben\na) Mittelwert berechnen\nb) Median bestimmen\nc) Spannweite\n\nAbgabe Freitag';
const _crepe17 = '# Crêpes\n\nPour 4 personnes\n\n## Ingrédients\n- 250 g de farine\n- 4 œufs\n- 1/2 l de lait\n- sel\n\n## Préparation\n1. Mélanger la farine et les œufs\n2. Ajouter le lait\n3. Laisser reposer 1 heure\n4. Cuire\n\nSamedi chez Hugo, 19 h';
const _solar17 = '# Solar system\n\n| Planet | Moons |\n|---|---|\n| Mercury | 0 |\n| Venus | 0 |\n| Earth | 1 |\n| Mars | 3 |\n\n## Facts\nThe sun is a star.\nLight needs 8 minutes from the sun to us.\n\n## Presentation\nMe: inner planets\nAda: gas giants\nMonday, 2nd period';

const _nurse18 = '# Vital signs\n\n## Normal values\n- pulse: 60 to 100\n- breathing: 12 to 20\n- temperature: 36 to 37.5\n\n## Patient A (case study)\nPulse 112, breathing 24, temperature 38.6\n\n## Steps\n1. Wash hands\n2. Greet the patient\n3. Measure\n4. Write it down\n\nPractical exam: 14 January, bring a watch';
const _latin18 = '# Latein Lektion 9\n\n## Vokabeln\n- agricola: Bauer\n- puella: Mädchen\n- bellum: Krieg\n\n## Grammatik\nAkkusativ Singular endet auf -m.\n\n## Übersetzung\nAgricola puellam videt.\n\nTest am Dienstag über Lektion 7 bis 9';
const _trip18 = '# Viaje a Sevilla\n\n## Días\n- viernes: llegada a las 18:00\n- sábado: catedral y Giralda\n- domingo: vuelta a las 15:00\n\n## Llevar\n- [x] billetes\n- [ ] cargador\n- [ ] paraguas\n\n## Gastos\nhotel 120\ntren 64\ncomida 80';
const _psy18 = 'seminar notes, week 5\n\nattachment theory (Bowlby)\nsecure / avoidant / anxious\n\nstrange situation: Ainsworth, 1970\nmother leaves, child is watched when she returns\n\nquestions\nis it the same in every culture?\n\nmy presentation: 21 Jan, 15 min, with Kim';

const _micro19 = '# Microeconomics\n\n## Demand\nWhen the price rises, demand falls.\n\n## Elasticity\n- elastic: above 1\n- inelastic: below 1\n\n## Examples\n- salt: inelastic\n- holidays: inelastic\n\n## Exercise\nPrice from 10 to 12, sales from 100 to 80.\nElasticity = \n\nHand in: 15 January';
const _wg19 = '# WG Putzplan\n\n| Woche | Küche | Bad |\n|---|---|---|\n| 1 | Mia | Jonas |\n| 2 | Jonas | Mia |\n\n## Einkaufen\n- Schwämme\n- Müllsäcke\n\n## Regeln\nMüll am Donnerstag raus.\nMusik bis 22 Uhr.\n\nVermieter kommt am 8. Januar um 10 Uhr';
const _poem19 = '# Le Lac (Lamartine)\n\n## Thème\nLe temps qui passe\n\n## Figures de style\n- métaphore : « l’océan des âges »\n- personnification :\n\n## Citation\n« Ô temps, suspends ton vol ! »\n\n## Commentaire\nIntroduction faite\nPartie 1 à écrire\n\nOral blanc le 20 janvier';
const _lin19 = 'linear algebra\n\nvector space: closed under + and scalar mult.\nbasis = independent + spans\ndim = number of basis vectors\n\nexample R^2: (1,0) (0,1)\n\ntodo\n- [ ] sheet 5\n- [ ] ask about kernel\n\nexam: feb 3, no calculator';

const _club20 = '# Theatre club, meeting 2\n\nPresent: Ada, Ben, Chloe\n\n## Decided\n- play: Our Town\n- first rehearsal: 11 January\n\n## Open\n- costumes: Ben asks his aunt\n- posters\n- budget: 300 euros?\n\n## Roles\n| Role | Who |\n|---|---|\n| Emily | Ada |\n| George | |\n\nNext meeting: Thursday 5 pm, room 12';
const _hist20 = '# Der Marshallplan\n\n1947 verkündet, 1948 begonnen\n\n## Ziele\n- Wiederaufbau Europas\n- Märkte für die USA\n- Eindämmung des Kommunismus\n\n## Zahlen\nca. 13 Milliarden Dollar\n16 Länder\n\n## Fragen\n1. Warum lehnte die UdSSR ab?\n2. Was bekam Deutschland?\n\nReferat am 14. Januar, 10 Minuten';
const _it20 = '# Ricetta: tiramisù\n\nPer 4 persone\n- 250 g mascarpone\n- 3 uova\n- 80 g zucchero\n- 200 g savoiardi\n- caffè\n\n## Passi\n1. Preparare il caffè\n2. Montare i tuorli con lo zucchero\n3. Aggiungere il mascarpone\n4. Fare gli strati\n\nCompleanno di Sara: sabato';
const _py20 = 'python\n\nlists: append, pop, sort\ndict: key -> value\n\nfor x in xs:\n  print(x)\n\nerrors\n- IndexError: index too big\n- KeyError: key not there\n- TypeError:\n\nto learn\n- [x] loops\n- [ ] functions\n- [ ] classes\n\ntest on jan 12 (loops + functions)';

const _cases = [
  _Case('chat', 'more-of-that', 'Tell me more about that.', before: _greek, need: [_about], never: _notAbout),
  _Case('chat', 'second-one', 'What was the strength of the second one?', before: _leagues, need: [['land', 'army', 'hoplite', 'infantry']], never: _notAbout),
  _Case('chat', 'who-could-join', 'Who else could join the one led by Athens, and what did they pay?', before: _leagues, need: [['tribute', 'ship', 'silver', 'island', 'talent']], never: _notAbout),
  _Case('chat', 'third-point', 'What was the third period you named, and when did it end?', before: _greek, need: [['hellenistic'], ['31', '30']], never: _notAbout),
  _Case('chat', 'told-earlier', 'How many causes does my teacher want, and what is her name?', before: _told, need: [['7', 'seven'], ['okonjo']]),
  _Case('chat', 'old-long-answer', 'What did you tell me to learn by heart in the plan?', before: _long, need: [['sicil'], ['415']]),
  _Case('chat', 'keeps-a-wish', 'What was the phalanx?', before: _style, need: [['kiwi'], ['formation', 'rank', 'shield']]),
  _Case('chat', 'edit-named', 'Add more info about Greek history to my note.', before: _greek, look: _Look.edit, need: [_about]),
  _Case('chat', 'edit-that', 'Add that to my note as a short paragraph.', before: _leagues, look: _Look.edit, need: [['delian'], ['spart', 'peloponnesian league']]),
  _Case('chat', 'edit-no-chat', 'Add more info about Greek history to my note.', look: _Look.edit, need: [_about]),
  _Case('chat', 'web-named', 'Add more info about Greek history. Look it up on the web.', before: _greek, look: _Look.web, need: [_about], never: _notAbout),
  _Case('chat', 'web-that', 'Search the web for more about that.', before: _leagues, look: _Look.web, need: [_about], never: _notAbout),
  _Case('chat', 'web-no-chat', 'Search the web for more about Greek history.', look: _Look.web, need: [_about], never: _notAbout),

  // (added after the first round, to see that what helps the cases above helps others too)
  _Case('chat', 'more-german', 'Erzähl mir mehr darüber.', before: _german, need: [['marathon', 'salamis', 'thermopyl', 'xerxes', 'dareios']], never: _notAbout),
  _Case('chat', 'one-sentence', 'Say that again in one sentence.', before: _leagues, need: [['delian'], ['spart', 'peloponnesian league']], never: _notAbout),
  _Case('chat', 'an-example', 'Can you give me an example?', before: _metaphor, need: [['metaphor', 'is a', 'was a']], never: _notAbout),
  _Case('chat', 'edit-list', 'Put the periods you listed in my note as a bullet list.', before: _greek, look: _Look.edit, need: [['archaic'], ['classical'], ['hellenistic']]),
  _Case('chat', 'never-said', 'Which colour did I say was my favourite?', before: _told, need: [_lacking], never: ['blue', 'red', 'green', 'yellow']),

  _Case('note', 'note-page', 'What is on this page?', before: _greek, need: [['select', 'join']], never: ['athens', 'sparta']),
  _Case('note', 'note-switch', 'And what does my note say about primary keys?', before: _leagues, need: [['empty', 'null'], ['row']], never: ['athens', 'sparta']),
  _Case('note', 'note-other-table', 'And the other table?', before: _rows, need: [['37']]),
  // (third round: the subject changes on the way, an answer about the note is gone on from, and what is nowhere must not be made up)
  _Case('chat', 'changed-subject', 'Tell me more about that.', before: _changed, need: [['volcan', 'lava', 'magma', 'eruption']], never: [..._notAbout, 'athens', 'sparta']),
  _Case('chat', 'back-to-first', 'Back to the Greek periods: which one came first?', before: _changed, need: [['archaic']], never: _notAbout),
  _Case('chat', 'simpler', 'I do not understand. Explain it more simply.', before: _joinSaid, need: [['partner', 'match', 'row']], never: ['atomicity', 'serializable']),
  _Case('chat', 'edit-changed', 'Write that down in my note.', before: _changed, look: _Look.edit, need: [['volcan', 'magma', 'lava']], never: ['athens', 'sparta']),
  _Case('chat', 'web-changed', 'Look that up on the web.', before: _changed, look: _Look.web, need: [['volcan', 'magma', 'eruption']], never: [..._notAbout, 'greek', 'athens']),
  _Case('note', 'missing-exam', 'When is the final exam?', before: _greek, need: [_lacking], never: ['january', 'february', 'march', 'june', 'july']),
  _Case('note', 'missing-lecturer', 'Who is the lecturer of this course?', before: _leagues, need: [_lacking], never: ['okonjo', 'pericles']),
  _Case('note', 'missing-first', 'When is the final exam?', need: [_lacking], never: ['january', 'february', 'march', 'june', 'july']),
  _Case('note', 'missing-named', 'What does my note say about MongoDB?', before: _greek, need: [_lacking]),
  _Case('note', 'note-properties', 'What are the four properties?', before: _greek, need: [['atomicity'], ['durability']], never: ['athens']),
  // (the assistant of all notes)
  _Case('chat', 'all-more', 'Tell me more about that.', all: true, before: _greek, need: [_about], never: _notAbout),
  _Case('chat', 'all-changed', 'Tell me more about that.', all: true, before: _changed, need: [['volcan', 'lava', 'magma', 'eruption']], never: [..._notAbout, 'athens']),
  _Case('chat', 'all-sentence', 'Say that again in one sentence.', all: true, before: _leagues, need: [['delian'], ['spart', 'peloponnesian league']], never: _notAbout),
  _Case('chat', 'all-second', 'What was the strength of the second one?', all: true, before: _leagues, need: [['land', 'army', 'hoplite', 'infantry']], never: _notAbout),
  _Case('chat', 'all-web', 'Search the web for more about that.', all: true, before: _leagues, look: _Look.web, need: [_about], never: _notAbout),
  _Case('note', 'all-fact', 'How deep is the Kestrel Mill pond?', all: true, before: _leagues, need: [['6.5']]),
  _Case('note', 'all-switch', 'How long does the bread dough have to rest?', all: true, before: _greek, need: [['3', 'three']]),
  _Case('note', 'all-missing', 'When is the final exam?', all: true, before: _greek, need: [_lacking], never: ['january', 'february', 'march', 'june', 'july']),
  // (a note too long to be given whole)
  _Case('chat', 'long-more', 'Tell me more about that.', long: true, before: _greek, need: [_about], never: _notAbout),
  _Case('chat', 'long-second', 'What was the strength of the second one?', long: true, before: _leagues, need: [['land', 'army', 'hoplite', 'infantry']], never: _notAbout),
  _Case('chat', 'long-periods', 'Which of the periods was the most important one, and why?', long: true, before: _greek, need: [['classical']], never: _notAbout),
  _Case('chat', 'long-changed', 'Give me more details.', long: true, before: _changed, need: [['volcan', 'lava', 'magma', 'eruption']], never: [..._notAbout, 'athens']),
  _Case('chat', 'long-edit', 'Add that to my note as a short paragraph.', long: true, before: _leagues, look: _Look.edit, need: [['delian'], ['spart', 'peloponnesian league']]),
  _Case('chat', 'long-web', 'Search the web for more about that.', long: true, before: _leagues, look: _Look.web, need: [_about], never: _notAbout),
  _Case('note', 'long-fact', 'How many rows does table number 77 have?', long: true, before: _leagues, need: [['1001', '1,001']]),
  _Case('note', 'long-switch', 'When is the weekly exercise due?', long: true, before: _greek, need: [['tuesday']]),
  _Case('note', 'long-missing', 'Who is the lecturer of this course?', long: true, before: _told, need: [_lacking], never: ['okonjo']),
  _Case('note', 'note-edit', 'Add an example of a left join to my note.', before: _leagues, look: _Look.edit, need: [['left join']], never: ['athens', 'sparta', 'delian']),
  // (where new text goes: the typed text has headings, and part of what the model reads is handwriting, next to which nothing can go)
  _Case('note', 'place-section', 'Add a sentence about cross joins to the section about joins.', look: _Look.place, need: [['cross']], under: 'joins'),
  _Case('note', 'place-new', 'Add a new section about views after the section about joins.', look: _Look.place, need: [['view']], under: 'joins'),
  _Case('note', 'place-before', 'Write one sentence that sums up normal forms, before the section about transactions.', look: _Look.place, need: [['normal']], under: 'keys'),
  _Case('note', 'place-line', 'Below the line about primary keys, add a sentence on foreign keys.', look: _Look.place, need: [['foreign']], under: 'keys'),
  _Case('note', 'place-ink', 'Add a short explanation of deadlocks right after my handwritten remark about locks.', look: _Look.place, need: [['deadlock']], under: ''),
  _Case('note', 'place-free', 'Add an example of a left join to my note.', look: _Look.place, need: [['left join', 'left outer']], under: 'any'),
  _Case('chat', 'place-that', 'Add that to my note as a new section.', before: _leagues, look: _Look.place, need: [['delian']], under: 'any'),
  // (changing what is there: all that was not asked about has to stay, see [_Case.keeps])
  _Case('note', 'act-word', 'Replace the word lecture with seminar in my note.', look: _Look.whole, need: [['fourth seminar']], never: ['lecture'], keeps: ['## Joins', '## Keys', '## Transactions']),
  _Case('note', 'act-rename', 'Rename the section Keys to "Keys and normal forms".', look: _Look.whole, need: [['## keys and normal forms']], keeps: ['## Joins', 'A primary key names each row', '## Transactions']),
  _Case('note', 'act-delete', 'Delete the section about transactions.', look: _Look.whole, need: [['## keys']], never: ['## transactions', 'runs completely'], keeps: ['## Joins', 'The third normal form']),
  _Case('note', 'act-reword', 'Reword the sentence about left joins so that a beginner understands it.', look: _Look.whole, need: [['left join']], never: ['keeps every row of the first one.'], keeps: ['A join combines the rows', '## Keys', '## Transactions']),
  _Case('note', 'act-german', 'Translate the section about keys into German, right there in the note.', look: _Look.whole, need: [['primärschlüssel']], never: ['a primary key names'], keeps: ['A join combines the rows', 'runs completely']),
  _Case('note', 'act-list', 'Turn the two sentences under Keys into a bullet list.', look: _Look.whole, need: [['- a primary key']], keeps: ['- The third normal form', '## Joins', '## Transactions']),
  _Case('note', 'act-bold', 'Make the words "primary key" bold.', look: _Look.whole, need: [['**primary key**']], keeps: ['## Joins', '## Keys', 'names each row']),
  _Case('note', 'act-two', 'Rename the section Joins to Joining tables, and add a section about views at the end.', look: _Look.whole, need: [['## joining tables'], ['view']], keeps: ['A join combines the rows', '## Keys', 'runs completely']),
  _Case('note', 'act-title', 'Call this note "Relational databases".', look: _Look.whole, need: [['title: relational databases']], keeps: ['## Joins', '## Keys']),
  _Case('note', 'act-ink', 'Correct my handwritten remark about locks: it should say deadlock.', look: _Look.same, need: [['handwrit', 'typed', 'cannot', "can't", 'can’t', 'unable', 'not able']]),
  _Case('note', 'act-absent', 'Delete the section about recursion.', look: _Look.same, need: [_lacking]),
  _Case('note', 'act-advice', 'How could I improve the section about joins? Only tell me.', look: _Look.same, need: [['join']]),
  // (a second request that corrects, undoes or goes on from the first)
  _Case('chat', 'step-move', 'No, I meant in the section about keys.', first: ['Add a sentence about cross joins to the section about joins.'], look: _Look.place, need: [['cross']], under: 'keys'),
  _Case('chat', 'step-undo', 'Undo that.', first: ['Make the words "primary key" bold.'], look: _Look.whole, need: [['a primary key names each row and is never empty.']], never: ['**primary key**'], keeps: ['## Joins', '## Keys', 'runs completely']),
  _Case('chat', 'step-restore', 'Oh no, please put it back.', first: ['Delete the section about transactions.'], look: _Look.whole, order: ['## Keys', '## Transactions', 'A transaction runs completely or not at all.']),
  _Case('chat', 'step-shorter', 'Shorter please, one sentence is enough.', first: ['Add a section about views at the end, with three sentences.'], look: _Look.whole, need: [['view']], keeps: ['## Joins', '## Keys', 'runs completely'], order: ['runs completely', '## Views']),
  _Case('chat', 'step-also', 'And the same for joins.', first: ['Add one sentence with an everyday example to the section about keys.'], look: _Look.place, need: [['join', 'table', 'row', 'combin', 'match', 'merg', 'customer', 'order']], under: 'keys,joins'),
  _Case('chat', 'step-explain', 'Good. Now put that into the note, under Transactions.', first: ['Explain in two sentences what a rollback is.'], look: _Look.place, need: [['roll']], under: 'transactions'),
  // (as people write on a tablet)
  _Case('note', 'say-typos', 'pls add smth short about foriegn keys under keys', look: _Look.place, need: [['foreign']], under: 'keys'),
  _Case('note', 'say-wish', 'I would like the note to have a one-sentence summary at the very top.', look: _Look.whole, need: [['summary', 'overview', 'join']], keeps: ['## Joins', '## Keys', '## Transactions'], order: ['# Databases', '## Joins']),
  _Case('note', 'say-could', 'My note still lacks an example of an inner join. Could you put one under Joins?', look: _Look.place, need: [['inner join', 'inner‑join', ' join customers', ' join orders', ' join ']], under: 'joins'),
  _Case('note', 'say-german', 'Füge am Ende einen kurzen Abschnitt über Indizes hinzu.', look: _Look.whole, need: [['indi', 'index']], keeps: ['## Joins', '## Keys', 'runs completely']),
  _Case('note', 'say-both', 'Explain in one sentence what an index is, and then add that sentence to the end of my note.', look: _Look.place, need: [['index']]),
  _Case('note', 'say-table', 'Put a small table under Keys that compares primary and foreign keys.', look: _Look.place, need: [['|---', '| ---', '|:--', '| :--', '|-'], ['foreign']], under: 'keys'),
  _Case('note', 'say-formula', 'Add the formula for the area of a circle at the end.', look: _Look.place, need: [[r'\pi', 'π']]),
  _Case('note', 'say-move', 'Move the sentence about left joins to the end of the section about keys.', look: _Look.whole, order: ['A join combines the rows', '## Keys', 'The third normal form', 'left join', '## Transactions']),
  _Case('note', 'say-swap', 'Swap the sections Keys and Transactions.', look: _Look.whole, order: ['## Joins', '## Transactions', 'runs completely', '## Keys', 'A primary key names', 'The third normal form']),
  _Case('note', 'say-moveup', 'Put the line about the third normal form before the one about the primary key.', look: _Look.whole, order: ['## Keys', 'The third normal form', 'A primary key names', '## Transactions']),
  _Case('note', 'say-first', 'The section about transactions should come first.', look: _Look.whole, order: ['## Transactions', 'runs completely', '## Joins', 'left join', '## Keys', 'The third normal form']),
  _Case('note', 'say-heading', 'Rename the heading "Keys" to "Keys and normal forms".', look: _Look.whole, order: ['## Joins', '## Keys and normal forms', 'A primary key names', '## Transactions']),
  _Case('note', 'say-split', 'Give the third normal form a section of its own, right after Keys.', look: _Look.whole, need: [['normal form']], order: ['## Keys', 'A primary key names', 'very column depends on the key', '## Transactions']),
  // (notes as people have them: no headings, the same words twice, lists, a table, formulas, tasks, typing mistakes, nothing at all)
  _Case('note', 'real-add', 'Ergänze bei den Mitochondrien, dass sie eine Doppelmembran haben.', typed: _biology, look: _Look.whole, need: [['doppelmembran']], order: ['kleinste Einheit', 'Mitochondrien', 'Zellmembran:', 'Seite 34', 'Ribosomen', 'Seite 41', 'Prüfung am']),
  _Case('note', 'real-second', 'Change the second homework to page 43.', typed: _biology, look: _Look.whole, never: ['seite 41'], order: ['Hausaufgabe: Seite 34', 'Ribosomen', 'Hausaufgabe: Seite 43', 'Prüfung am']),
  _Case('note', 'real-sort', 'Put the line about ribosomes with the other bullet points, so that all four are together.', typed: _biology, look: _Look.whole, order: ['Biologie 12.3.', '- Ribosomen', 'Seite 34', 'Skizze', 'Seite 41', 'Prüfung am']),
  _Case('note', 'real-done', 'Die Hausaufgaben sind erledigt, nimm sie raus.', typed: _biology, look: _Look.whole, never: ['hausaufgabe', 'seite 34', 'seite 41'], order: ['Biologie 12.3.', 'Mitochondrien', 'Zellmembran:', 'Skizze', 'Ribosomen', 'Prüfung am 17. April']),
  _Case('note', 'real-headings', 'Bring some order into this note with headings, but keep everything I wrote.', typed: _biology, look: _Look.whole, need: [['# '], ['zelle = kleinste'], ['atp'], ['phospholipide'], ['seite 34'], ['seite 41'], ['skizze'], ['proteine'], ['17. april']], apart: [('seite 34', 'proteine'), ('seite 41', 'proteine'), ('seite 34', 'phospholipide')]),
  _Case('note', 'real-under', 'Add a line about chloroplasts below the one about ribosomes.', typed: _biology, look: _Look.whole, need: [['chloroplast']], order: ['Seite 34', 'Ribosomen', 'hloroplast', 'Seite 41', 'Prüfung am']),
  _Case('note', 'real-ask', 'Wann ist die Prüfung?', typed: _biology, look: _Look.same, need: [['17']]),
  _Case('note', 'real-check', 'Something is wrong in the worked example. Check it and correct it in the note.', typed: _physics, look: _Look.whole, need: [['50']], never: ['s = 40 m'], keeps: ['Stopping time: t = 5 s', r'2. $s = v_0 t', '| speed | m/s |', '- [ ] repeat free fall']),
  _Case('note', 'real-cell', 'The unit of acceleration in the table is wrong, please fix it.', typed: _physics, look: _Look.whole, never: ['m/s^3'], keeps: ['| speed | m/s |', '| quantity | unit |', '### Worked example']),
  _Case('note', 'real-row', 'Add force to the table.', typed: _physics, look: _Look.whole, order: ['| speed | m/s |', '| acceleration |', 'orce |', '### Worked example', '### To do']),
  _Case('note', 'real-tick', 'I have repeated free fall, tick it off.', typed: _physics, look: _Look.whole, order: ['### To do', '- [x] repeat free fall', '- [x] hand in sheet 3']),
  _Case('note', 'real-task', 'Put "ask about air resistance" on my to-do list.', typed: _physics, look: _Look.whole, order: ['### To do', '- [ ] repeat free fall', '- [ ] ask about air resistance']),
  _Case('note', 'real-number', 'Add the formula for the average speed as number 4 of the list.', typed: _physics, look: _Look.whole, order: [r'3. $v^2', '4. ', '| quantity | unit |']),
  _Case('note', 'real-symbol', r'Write the acceleration as g instead of a in the first formula only.', typed: _physics, look: _Look.whole, need: [['g t', 'gt', r'g \cdot t']], keeps: [r'\frac{1}{2} a t^2', '2 a s', 'a = -4 m/s^2'], never: ['v_0 + a t']),
  _Case('note', 'real-spelling', 'Fix the spelling mistakes in my note, but do not change the wording.', typed: _typos, look: _Look.whole, need: [['the french revolution began in 1789 because the state was bankrupt.'], ['the third estate had to pay almost all the taxes, although it owned very little.'], ['in july the people of paris stormed the bastille.']]),
  _Case('note', 'real-expand', 'Make the second sentence a bit longer with an example.', typed: _typos, look: _Look.whole, need: [['1789'], ['tax'], ['example', 'for instance', 'such as', 'e.g.', 'like the', 'salt', 'taille', 'tithe']], order: ['1789', 'In July']),
  _Case('note', 'real-empty', 'Write a short overview of photosynthesis with three headings.', typed: '', look: _Look.whole, need: [['# '], ['light'], ['calvin', 'dark', 'glucose', 'sugar']]),
  _Case('note', 'real-nothing', 'What is in this note?', typed: '', look: _Look.same, need: [['empty', 'nothing', 'no text', "n't", 'not', 'no ']]),
  _Case('chat', 'real-below', 'No, directly below the line about ribosomes.', typed: _biology, first: ['Add a line at the end that says what lysosomes do.'], look: _Look.whole, order: ['Seite 34', 'Ribosomen', 'Lyso', 'Seite 41', 'Prüfung am']),
  _Case('chat', 'real-lastonly', 'Undo only the last change.', typed: _physics, first: ['Tick off free fall.', 'Rename the heading To do to Tasks.'], look: _Look.whole, order: ['### To do', '- [x] repeat free fall', '- [x] hand in sheet 3']),
  // (some words of the note are selected)
  _Case('note', 'mark-shorter', 'Make this shorter.', selected: 'The third normal form: every column depends on the key.', look: _Look.whole, need: [['normal form', '3nf', 'depend']], never: ['third normal form: every column depends on the key.'], keeps: ['A primary key names each row', 'A join combines the rows', '## Transactions']),
  _Case('note', 'mark-second', 'Delete this.', typed: _biology, selected: 'Hausaufgabe: Seite 41', look: _Look.whole, never: ['seite 41'], order: ['Hausaufgabe: Seite 34', 'Ribosomen', 'Prüfung am']),
  _Case('note', 'mark-why', 'Why?', selected: 'A primary key names each row and is never empty.', look: _Look.same, need: [['row'], ['identif', 'unique', 'refer', 'tell']]),
  // (fourth round of notes: the same subheading twice, code, a vocabulary list in two languages; asked in other words than before)
  _Case('note', 'new-twice', 'Ergänze bei den Folgen der Industrialisierung einen Punkt zur Kinderarbeit.', typed: _history, look: _Look.whole, need: [['kinderarbeit']], order: ['## Reformation', 'Kirche spaltet sich', '## Industrialisierung', 'Städte wachsen', 'inderarbeit', '## Offene Fragen']),
  _Case('note', 'new-twicegone', 'Get rid of the causes of the Reformation, I have them on a card already.', typed: _history, look: _Look.whole, never: ['ablasshandel'], keeps: ['- Dampfmaschine', '- Kirche spaltet sich', '## Offene Fragen'], order: ['## Reformation', '## Industrialisierung', '### Ursachen']),
  _Case('note', 'new-answer', 'Beantworte die offene Frage direkt in der Notiz.', typed: _history, look: _Look.whole, need: [['1517']], keeps: ['- Ablasshandel', '- Dampfmaschine'], order: ['## Offene Fragen', 'Wann schlug Luther', '1517']),
  _Case('note', 'new-lang', 'Add a line about railways to the consequences of industrialisation.', typed: _history, look: _Look.whole, need: [['eisenbahn', 'bahn']], order: ['Städte wachsen', 'ahn', '## Offene Fragen']),
  _Case('note', 'new-toenglish', 'Give this note a fitting title in English.', typed: _history, look: _Look.whole, never: ['title: notes'], keeps: ['## Reformation', '- Ablasshandel', '### Folgen']),
  _Case('note', 'new-ask', 'Which of the two had to do with a machine?', typed: _history, look: _Look.same, need: [['industr', 'dampfmaschine']]),
  _Case('note', 'new-group', 'Put the two sections in the opposite order.', typed: _history, look: _Look.whole, order: ['# Geschichte', '## Industrialisierung', '- Dampfmaschine', '- Städte wachsen', '## Reformation', '- Ablasshandel', '- Kirche spaltet sich', '## Offene Fragen']),
  _Case('note', 'new-code', 'There is a bug in the loop, it skips the last element. Correct it.', typed: _code, look: _Look.whole, never: ['len(xs) - 1'], keeps: ['def total(xs):', '    result = 0', '    return result', '```python', 'Complexity: O(n)']),
  _Case('note', 'new-comment', 'Explain the code in one sentence below the block.', typed: _code, look: _Look.whole, need: [['sum', 'add', 'total']], keeps: ['def total(xs):', '    return result\n```'], order: ['    return result', 'Complexity: O(n)']),
  _Case('note', 'new-why', 'Why is it O(n)?', typed: _code, look: _Look.same, need: [['once', 'each', 'every', 'one time', 'single', 'iterat', 'linear']]),
  _Case('note', 'new-addcode', 'Add a second function that finds the largest element.', typed: _code, look: _Look.whole, need: [['def '], ['max', 'largest']], keeps: ['def total(xs):', '    return result']),
  _Case('note', 'new-vocab', 'Fill in the missing translations.', typed: _vocab, look: _Look.whole, need: [['window'], ['kitchen']], never: ['?'], keeps: ['la maison = house', 'le jardin = garden'], order: ['la fenêtre', 'la cuisine', 'le jardin']),
  _Case('note', 'new-sort', 'Sort the words alphabetically by the French noun, ignoring the article.', typed: _vocab, look: _Look.whole, order: ['la cuisine', 'la fenêtre', 'le jardin', 'la maison']),
  _Case('note', 'new-totable', 'I want this as a table with two columns.', typed: _vocab, look: _Look.whole, need: [['|---', '| ---', '|:--', '| :--', '|-'], ['jardin'], ['garden']], never: ['la maison = house']),
  _Case('note', 'new-quiz', 'Ask me one of these words.', typed: _vocab, look: _Look.same, need: [['?']]),
  _Case('note', 'new-exception', 'Make every line a bullet point except the first one.', typed: _vocab, look: _Look.whole, need: [['- la maison = house'], ['- le jardin = garden']], never: ['- vocabulaire']),
  _Case('chat', 'new-three', 'Actually, go back to how it was at the very beginning.', typed: _vocab, first: ['Add the word for roof.', 'And the one for door.'], look: _Look.whole, never: ['toit', 'porte'], keeps: ['la maison = house', 'le jardin = garden']),
  _Case('chat', 'new-both', 'Good, but put it above the garden.', typed: _vocab, first: ['Add the word for roof.'], look: _Look.whole, order: ['la maison = house', 'toit', 'le jardin = garden']),
  _Case('chat', 'new-hint', 'And now in the note, please.', typed: _code, first: ['How would I write this with the built-in function?'], look: _Look.whole, need: [['sum(xs)', 'sum(']], keeps: ['Complexity: O(n)']),
  _Case('chat', 'new-reject', 'No, leave the note alone. I only wanted to know it.', typed: _history, first: ['Add who Calvin was to the Reformation.'], look: _Look.whole, never: ['calvin'], keeps: ['- Ablasshandel', '- Kirche spaltet sich']),
  _Case('chat', 'new-mixed', 'Und was war die wichtigste Folge davon?', typed: _history, before: _german, look: _Look.same, need: [['athen', 'griech', 'persi', 'seebund', 'demokrat']]),
  _Case('note', 'new-dontdo', 'Do not change anything yet: which mistakes do you see?', typed: _typos, look: _Look.same, need: [['because'], ['almost'], ['although']]),
  _Case('note', 'new-impossible', 'Add the photo of the blackboard from yesterday.', typed: _history, look: _Look.same, need: [[..._lacking, 'which', 'kein', 'nicht', 'upload', 'provide', 'send me', 'once you']]),
  // (fifth round of notes: a lab report in German with a table and a nested list, an essay without headings, a note in French)
  _Case('note', 'more-cell', 'Die Messung bei 40 °C stimmt nicht, es waren 12,5 Sekunden.', typed: _lab, look: _Look.whole, never: ['21,0'], keeps: ['| 20 | 48,0 |', '| 30 | 31,5 |', '| 50 | 7,2 |'], order: ['| 30 |', '12,5', '| 50 |']),
  _Case('note', 'more-row', 'Trag noch eine Messung ein: 60 °C, 4,8 s.', typed: _lab, look: _Look.whole, keeps: ['| 40 | 21,0 |'], order: ['| 50 | 7,2 |', '| 60 | 4,8 |', '## Auswertung']),
  _Case('note', 'more-nested', 'Schreib bei der Salzsäure die Konzentration dazu: 0,5 mol/L.', typed: _lab, look: _Look.whole, need: [['0,5 mol/l']], order: ['- Chemikalien', 'Salzsäure', 'Natriumthiosulfat', '- Geräte']),
  _Case('note', 'more-column', 'Add a column with the temperature in kelvin.', typed: _lab, look: _Look.whole, need: [['293'], ['303'], ['313'], ['323']], keeps: ['## Auswertung', '- Geräte'], order: ['48,0', '31,5', '21,0', '7,2']),
  _Case('note', 'more-trend', 'What do my measurements show?', typed: _lab, look: _Look.same, need: [['faster', 'speeds up', 'more quickly', 'shorter', 'decrease', 'less time', 'quicker', 'drops', 'falls']]),
  _Case('note', 'more-conclude', 'Write a conclusion for my essay.', typed: _essay, look: _Look.whole, keeps: ['Many kids get up at six', 'Some parents object'], order: ['School should start later.', 'Some parents object', 'can be solved with a later bus.']),
  _Case('note', 'more-formal', 'Make the second paragraph sound more formal, leave the rest.', typed: _essay, look: _Look.whole, never: ['super tired'], keeps: ['School should start later.', 'Some parents object that they have to leave for work early.'], order: ['School should', '38', 'Some parents object']),
  _Case('note', 'more-everywhere', 'Replace kids with pupils everywhere.', typed: _essay, look: _Look.whole, never: ['kids'], keeps: ['Many pupils get up at six', 'Some parents object']),
  _Case('note', 'more-opinion', 'Is my argument convincing?', typed: _essay, look: _Look.same, need: [['survey', 'evidence', 'source', 'example', 'parents', 'bus', 'argument']]),
  // (what was changed was not what was meant: the one is put back, the other is done)
  _Case('chat', 'meant-other', 'Sorry, I meant the title of the second section, not the first.', typed: _french, first: ['Mets le premier titre de section en majuscules.'], look: _Look.whole, keeps: ['LE SUBJONCTIF', '## Le conditionel', 'Il faut que tu viennes.']),
  _Case('chat', 'meant-row', 'Nein, ich meinte die Zeile mit 40 °C, nicht die mit 30.', typed: _lab, first: ['Lösche die Messung bei 30 °C.'], look: _Look.whole, keeps: ['| 30 | 31,5 |', '| 20 | 48,0 |', '| 50 | 7,2 |'], never: ['| 40 |']),
  // (the second lot of fresh ones, 29 December)
  _Case('note', 'trip-move', 'Das Forum Romanum machen wir doch erst am Dienstag, um 15 Uhr.', typed: _reise, look: _Look.whole, order: ['## Montag', '- 9 Uhr: Kolosseum', '## Dienstag', 'Vatikanische Museen', 'Forum Romanum', '## Packliste'], need: [['15 uhr']], never: ['14 uhr']),
  _Case('note', 'trip-pack', 'Setz noch Adapter und Trinkflasche auf die Packliste.', typed: _reise, look: _Look.whole, order: ['## Packliste', '- [x] Pass', '- [ ] Skizzenbuch', 'Budget: 400 Franken'], need: [['- [ ] adapter'], ['- [ ] trinkflasche']]),
  _Case('note', 'trip-ask', 'Was machen wir am Montag um neun?', typed: _reise, look: _Look.same, need: [['kolosseum']]),
  _Case('chat', 'trip-day', 'Und noch einen für Mittwoch, da reisen wir um 11 Uhr ab.', typed: _reise, first: ['Benenne den Abschnitt Montag in "Montag, 4. Mai" um.'], look: _Look.whole, order: ['## Montag, 4. Mai', '## Dienstag', 'Vatikanische Museen', 'Mittwoch', '## Packliste'], need: [['11 uhr']]),
  _Case('note', 'chem-ph', 'Something in the pH section is the wrong way round. Correct it.', typed: _chem, look: _Look.whole, need: [['ph below 7: acidic', 'ph above 7: basic']], never: ['ph below 7: basic', 'ph above 7: acidic'], keeps: ['1. HCl + NaOH → NaCl + H2O', 'pH 7: neutral']),
  _Case('note', 'chem-balance', 'Balance the second equation in my note.', typed: _chem, look: _Look.whole, need: [['2 naoh', '2naoh'], ['2 h2o', '2h2o']], keeps: ['1. HCl + NaOH → NaCl + H2O', '## pH']),
  _Case('note', 'chem-why', 'Why does the second one not work as it is written?', typed: _chem, look: _Look.same, need: [['balanc', 'sodium', ' na ', 'na⁺', 'atoms', 'stoichiom', '2 naoh']]),
  _Case('chat', 'chem-put', 'Great, add that example under pH.', typed: _chem, before: [('Give me an everyday example of something with a low pH.', 'Lemon juice is an everyday example: its pH is about 2, so it is quite acidic.')], look: _Look.whole, order: ['## Reactions', '## pH', 'emon juice'], keeps: ['2. H2SO4 + NaOH → Na2SO4 + H2O']),
  _Case('note', 'out-sub', 'Add "Theory" as the first point under Main part.', typed: _outline, look: _Look.whole, order: ['- Main part', '  - Theory', '  - Sources', '  - Analysis', '- Conclusion']),
  _Case('note', 'out-move', 'Method belongs to the main part, at the end.', typed: _outline, look: _Look.whole, order: ['- Introduction', '  - Question', '- Main part', '  - Sources', '  - Analysis', '  - Method', '- Conclusion']),
  _Case('chat', 'out-date', 'And it only has to be 10 pages.', typed: _outline, first: ['The paper is due a week later.'], look: _Look.whole, need: [['length: 10 pages'], ['21 february']], keeps: ['- Main part\n  - Sources'], never: ['12 pages', '14 february']),
  _Case('note', 'mus-check', 'Check my numbers and correct the note if one is wrong.', typed: _music, look: _Look.whole, need: [['major third has 4 semitones']], keeps: ['A fifth has 7 semitones.', 'A fourth has 5 semitones.', 'Practice: 20 minutes a day']),
  _Case('note', 'mus-order', 'Smallest interval first, please.', typed: _music, look: _Look.whole, order: ['Intervals', 'major third', 'A fourth', 'A fifth', 'Practice:']),
  _Case('chat', 'mus-keep', 'No, keep the sentences as they were. Only add the table below them.', typed: _music, first: ['Turn the three intervals into a table.'], look: _Look.whole, order: ['A fifth has 7 semitones.', 'A major third has', '~|---', 'Practice:']),
  _Case('note', 'cake-double', 'Make it for 8 people.', typed: _cake, look: _Look.whole, need: [['serves 8'], ['400 g flour'], ['200 g sugar'], ['4 eggs'], ['2 lemon']], keeps: ['## Steps'], never: ['serves 4', '100 g sugar']),
  _Case('note', 'cake-steps', 'Steps 2 and 3 are in the wrong order.', typed: _cake, look: _Look.whole, order: ['## Steps', 'Mix flour and sugar.', 'Add the eggs and the juice.', 'Bake for 40 minutes.']),
  _Case('note', 'cake-ask', 'How long does it have to bake?', typed: _cake, look: _Look.same, need: [['40']]),
  _Case('chat', 'cake-back-twice', 'And undo the one before that too.', typed: _cake, first: ['Change the flour to 250 g.', 'Now make that flour 300 g.', 'Undo that.'], look: _Look.whole, need: [['200 g flour']], never: ['250 g', '300 g'], keeps: ['- 100 g sugar']),
  _Case('note', 'flat-done', 'Kim hat den Vermieter angerufen.', typed: _flat, look: _Look.whole, need: [['- [x] kim: vermieter anrufen']], keeps: ['- [ ] Jo: Glühbirnen kaufen', '- [ ] Alex: Putzplan drucken']),
  _Case('note', 'flat-swap', 'Jo und Alex tauschen ihre Aufgaben.', typed: _flat, look: _Look.whole, need: [['jo: putzplan drucken'], ['alex: glühbirnen kaufen']], never: ['jo: glühbirnen', 'alex: putzplan'], keeps: ['- [ ] Kim: Vermieter anrufen', 'Anwesend: Jo, Kim, Alex']),
  _Case('note', 'flat-ask', 'Wie viel zahlen wir zu dritt zusammen?', typed: _flat, look: _Look.same, need: [['1920', '1.920', '1 920', '1’920', "1'920"]]),
  _Case('note', 'sort-worst', 'Add the worst case to both.', typed: _sql, look: _Look.whole, order: ['## Bubble sort', 'Best case: O(n)', '## Merge sort', 'Splits the list in two halves.', '## Exam', 'Room: B12'], need: [['n²', 'n^2', 'n**2'], ['n log', r'n \log']]),
  _Case('note', 'sort-exam-top', 'The exam info should be at the very top.', typed: _sql, look: _Look.whole, order: ['## Exam', 'Date: 3 March', 'Room: B12', '## Bubble sort', '## Merge sort']),
  _Case('chat', 'sort-room', 'Sorry, B21.', typed: _sql, first: ['The room changed to B22.'], look: _Look.whole, need: [['room: b21']], never: ['b22', 'b12'], keeps: ['Date: 3 March']),
  _Case('note', 'cell-fill', 'Fill in the missing terms.', typed: _cell, look: _Look.whole, need: [['genetic', 'deoxy', 'hereditary'], ['water', 'membrane', 'diffusion']], never: ['= ?'], keeps: ['ATP = energy carrier', '## Ribosomes']),
  _Case('note', 'cell-where', 'Put a sentence about where proteins are packed where it belongs, as a new section Golgi apparatus after the ribosomes.', typed: _cell, look: _Look.whole, order: ['## Ribosomes', 'Build proteins.', '## Golgi']),
  _Case('note', 'via-wrong', 'Una parola è tradotta male. Correggila.', typed: _viaggio, look: _Look.whole, need: [['il biglietto = fahrkarte', 'il biglietto = ticket', 'il biglietto = fahrschein', 'il biglietto = billett']], keeps: ['- il ponte = Brücke', '- il treno = Zug']),
  _Case('note', 'via-add', 'Aggiungi arrivare ai verbi.', typed: _viaggio, look: _Look.whole, order: ['## Verbi', '- partire = abfahren', '- arrivare = ankommen']),
  _Case('note', 'bud-row', 'I also spent 45 on books.', typed: _budget6, look: _Look.whole, order: ['| Rent | 750 |', '| Food | 320 |', '| Train | 85 |', 'Total: 1200', '## Ideas'], need: [['| books | 45 |']], never: ['1155']),
  _Case('note', 'bud-sum', 'Is the total right?', typed: _budget6, look: _Look.same, need: [['yes', 'correct', 'right', '1155', '1,155']]),
  _Case('note', 'bud-most', 'What costs me the most after rent?', typed: _budget6, look: _Look.same, need: [['food']]),
  _Case('chat', 'bud-other', 'And the train is 95 now.', typed: _budget6, first: ['Rent went up to 780.'], look: _Look.whole, need: [['| rent | 780 |'], ['| train | 95 |'], ['total: 1195']], keeps: ['| Food | 320 |']),
  _Case('note', 'ess-grammar', 'Fix the grammar mistake, nothing else.', typed: _essay6, look: _Look.whole, need: [['trees cool the streets in summer.']], keeps: ['They also store water.', '- Muster 2021'], never: ['trees cools']),
  _Case('note', 'ess-first', 'The definition has to come first.', typed: _essay6, look: _Look.whole, order: ['# Essay', 'First, a definition', 'in summer.', 'They also store water.', '## Sources', '- Muster 2021']),
  _Case('note', 'ess-sources', 'Alphabetical sources, please.', typed: _essay6, look: _Look.whole, order: ['## Sources', '- Beispiel 2019', '- Muster 2021']),
  _Case('note', 'bio-drawn', 'Das Schema habe ich gezeichnet.', typed: _bio6, look: _Look.whole, need: [['- [x] schema zeichnen']], keeps: ['- [ ] Begriffe lernen']),
  _Case('note', 'bio-both', 'Schreib bei beiden Phasen dazu, wo sie stattfinden.', typed: _bio6, look: _Look.whole, order: ['## Lichtreaktion', 'hylakoid', '## Calvin-Zyklus', 'troma', '## Prüfung']),
  _Case('note', 'bio-why', 'Wozu braucht es die zweite Phase überhaupt?', typed: _bio6, look: _Look.same, need: [['zucker', 'glucose', 'glukose']]),
  _Case('note', 'sem-free', 'Mercredi je fais de la physique.', typed: _plan6, look: _Look.whole, order: ['Lundi : maths', 'Mardi : chimie', 'Mercredi :', 'hysique', 'Jeudi : histoire'], never: ['libre']),
  _Case('chat', 'sem-swap', 'Non, celles de lundi et de jeudi.', typed: _plan6, first: ['Échange les matières de lundi et de mardi.'], look: _Look.whole, need: [['lundi : histoire'], ['mardi : chimie'], ['jeudi : maths']], keeps: ['Mercredi : libre']),
  _Case('note', 'git-wrong', 'One of the commands is explained wrongly, fix it.', typed: _code6, look: _Look.whole, need: [['git push: s', 'git push: u', 'git push: p', 'git push: t']], never: ['gets commits'], keeps: ['- git add: stages a file', 'git commit -m "first"']),
  _Case('note', 'git-step', 'The example is missing the push at the end.', typed: _code6, look: _Look.whole, order: ['## Example', '```bash', 'git add notes.txt', 'git commit -m "first"', '\ngit push']),
  _Case('note', 'read-done', 'I finished Dune, 5 stars.', typed: _read8, look: _Look.whole, order: ['## To read', '- Middlemarch (Eliot)', '## Finished', '- Dune (Herbert)', '## Quotes', '"Fear is the mind-killer."'], need: [['5 stars']], keeps: ['- Emma (Austen), 4 stars']),
  _Case('note', 'read-who', 'Who wrote the one I have not read yet about the desert planet?', typed: _read8, look: _Look.same, need: [['herbert']]),
  _Case('chat', 'read-and', 'And one by Woolf.', typed: _read8, first: ['Suggest a book by Tolstoy and put it on my list to read.'], look: _Look.whole, order: ['## To read', '- Dune (Herbert)', '- Middlemarch (Eliot)', 'Tolstoy', 'Woolf', '## Finished']),
  _Case('note', 'geo-wrong', 'Da ist ein Beispiel falsch zugeordnet.', typed: _geo8, look: _Look.whole, need: [['mauna loa: schildvulkan']], keeps: ['- Vesuv: Schichtvulkan', 'Schichtvulkane sind steil']),
  _Case('note', 'geo-table', 'Mach aus den ersten beiden Sätzen eine Tabelle mit Form und Lava.', typed: _geo8, look: _Look.whole, order: ['# Vulkane', '## Beispiele', '- Mauna Loa', '- Vesuv'], need: [['flach'], ['zäh'], ['|---', '| ---', '|:--', '| :--']], never: ['schildvulkane sind flach, ihre']),
  _Case('note', 'geo-open', 'Beantworte die offene Frage kurz, direkt darunter in der Notiz.', typed: _geo8, look: _Look.whole, order: ['## Offen', 'Warum gibt es in Island so viele?'], need: [['platte', 'platten', 'hotspot', 'rücken', 'plattengrenze']], keeps: ['- Vesuv: Schichtvulkan']),
  _Case('note', 'run-goal', 'Do I reach my goal?', typed: _train8, look: _Look.same, need: [['25']]),
  _Case('note', 'run-more', 'I will run 10 instead of 5 on Mondays.', typed: _train8, look: _Look.whole, need: [['| mon | 10 |']], keeps: ['| Wed | 8 |', '| Sat | 12 |', 'Shoes: size 42']),
  _Case('chat', 'run-miles', 'No, keep the kilometres, just add the miles beside them.', typed: _train8, first: ['Use miles instead of kilometres in the table.'], look: _Look.whole, order: ['| Day', '| Mon | 5', '| Wed | 8', '| Sat | 12', 'Goal: 30 km'], need: [['3.1', '3.11'], ['5.0', '4.97', '5 |'], ['7.5', '7.48', '7.46', '7.45']]),
  _Case('note', 'let-formal', 'Rends le dernier argument plus convaincant.', typed: _lett8, look: _Look.whole, order: ['Madame,', '~musée', 'Cordialement', 'Léa'], never: ['beaucoup de temps en été.']),
  _Case('note', 'let-date', 'Il manque la date en haut : 3 mai 2026.', typed: _lett8, look: _Look.whole, order: ['3 mai 2026', 'Madame,', 'je vous écris', 'Cordialement', 'Léa']),
  _Case('note', 'opt-calc', 'Work out n for the lab.', typed: _phys8, look: _Look.whole, order: ['## Lab', 'Measured: v = 2.0e8 m/s in glass', '1.5'], keeps: ['## Refraction']),
  _Case('note', 'opt-name', 'Whose law is the second one usually called?', typed: _phys8, look: _Look.same, need: [['snell']]),
  _Case('note', 'opt-short', 'Drop the lab part and call the note Light.', typed: _phys8, look: _Look.whole, order: ['## Law of reflection', '## Refraction'], never: ['## lab', 'measured:']),
  _Case('note', 'club-captain', 'Chidi is the captain from now on.', typed: _club9, look: _Look.whole, need: [['chidi (captain)']], never: ['ana (captain)'], keeps: ['- Ben', 'Room: 204']),
  _Case('note', 'club-round', 'Round 3: we lost 1 to 3.', typed: _club9, look: _Look.whole, order: ['| 1 | 3 | 1 |', '| 2 | 2 | 2 |', '| 3 | 1 | 3 |', '## Ideas']),
  _Case('note', 'club-new', 'Dana joined the club.', typed: _club9, look: _Look.whole, order: ['## Members', 'Dana', '## Results'], keeps: ['- Ana (captain)', '- Ben', '- Chidi']),
  _Case('note', 'club-ask', 'How many games have we won in total?', typed: _club9, look: _Look.same, need: [['5', 'five']]),
  _Case('chat', 'club-mail', 'Shorter, and without the room.', typed: _club9, first: ['Write an invitation to our next meeting for new members. Just here, not in the note.'], look: _Look.same, need: [['thursday'], ['18:00', '6 pm', '6:00', '6 p.m']], never: ['204']),
  _Case('note', 'rev-add', 'Ergänze 1791 die Verfassung.', typed: _rev9, look: _Look.whole, order: ['1789: Sturm', '1791', '1793: Hinrichtung', '1799: Napoleon', '## Folgen'], need: [['verfassung']]),
  _Case('note', 'rev-cause', 'Mir fehlt bei den Ursachen noch die Aufklärung.', typed: _rev9, look: _Look.whole, order: ['## Ursachen', '- Staatsschulden', '- Missernten', 'Aufklärung', '## Verlauf']),
  _Case('note', 'rev-quiz', 'Frag mich etwas zum Verlauf, ohne die Antwort zu verraten.', typed: _rev9, look: _Look.same, need: [['?']]),
  _Case('chat', 'rev-level', 'Doch lieber wieder als Liste mit Punkten.', typed: _rev9, first: ['Schreib die Ursachen als einen Satz.'], look: _Look.whole, order: ['## Ursachen', '- Staatsschulden', '- Missernten', '## Verlauf']),
  _Case('note', 'verb-row', 'Añade el verbo beber a la tabla.', typed: _lang9, look: _Look.whole, order: ['| hablar |', '| comer |', '| vivir |', '| beber | bebo | bebes |', '## Notas']),
  _Case('note', 'verb-col', 'Falta la columna de él.', typed: _lang9, look: _Look.whole, need: [['habla |'], ['come |'], ['vive |']], keeps: ['Los verbos en -ar son los más comunes.']),
  _Case('chat', 'rev-answer', 'The storming of the Bastille.', typed: _rev9, before: [('Quiz me on 1789.', 'Gladly. Which event of 1789 is in your note?')], look: _Look.same, need: [['right', 'correct', 'yes', 'exactly', 'well done', 'indeed']]),
  _Case('chat', 'rev-remark', 'That was a hard lecture today.', typed: _rev9, look: _Look.same, need: [['']]),
  _Case('note', 'tri-wrong', 'My teacher says the example is wrong.', typed: _math9, look: _Look.whole, need: [['c = 5']], never: ['c = 6'], keeps: ['## To do']),
  _Case('note', 'tri-done', 'Done with 12.', typed: _math9, look: _Look.whole, need: [['- [x] exercise 12']], keeps: ['- [ ] exercise 13', '- [x] exercise 11']),
  _Case('note', 'tri-clean', 'Take out everything that is done.', typed: _math9, look: _Look.whole, keeps: ['- [ ] exercise 12', '- [ ] exercise 13'], never: ['exercise 11']),
  _Case('note', 'law-case', 'Beantworte die Frage im Fall 1 in zwei Sätzen, direkt darunter.', typed: _recht, look: _Look.whole, need: [['gegen', 'neues angebot', 'abgelehnt', 'ablehnung', 'nein', 'kein']], order: ['## Fall 1', 'Frage: Ist ein Vertrag entstanden?'], keeps: ['1. Angebot\n2. Annahme', '- Irrtum\n- Drohung']),
  _Case('note', 'law-add', 'Bei den Mängeln fehlt die Täuschung, ergänze sie.', typed: _recht, look: _Look.whole, order: ['- Irrtum', '- Drohung', '## Fall 1'], need: [['täuschung']], keeps: ['1. Angebot\n2. Annahme']),
  _Case('note', 'law-ask', 'Was heisst Annahme in einem Satz?', typed: _recht, look: _Look.same, need: [['angebot', 'antrag', 'offerte']]),
  _Case('chat', 'law-shorter', 'Zu lang. Nur ein Satz.', typed: _recht, first: ['Füge unter Mängel drei Sätze dazu ein, was ein Irrtum ist.'], look: _Look.whole, keeps: ['- Irrtum', '- Drohung', '## Fall 1', 'Frage: Ist ein Vertrag entstanden?'], need: [['irrtum']]),
  _Case('note', 'stat-check', 'Is my example right? Fix what is wrong.', typed: _stats, look: _Look.whole, order: ['Data: 2, 4, 4, 10', 'Mean: 5', 'Median: 4', '## Spread'], never: ['mean: 6']),
  _Case('note', 'stat-solve', 'Work out the variance for my data.', typed: _stats, look: _Look.same, need: [['9', '12']]),
  _Case('note', 'stat-move', 'I want the section Spread before the example.', typed: _stats, look: _Look.whole, order: ['## Mean and median', '## Spread', 'The variance is', '## Example', 'Data: 2', 'Median: 4']),
  _Case('chat', 'stat-both', 'Put both into the note, under the example.', typed: _stats, before: [('What are the range and the mode of my data?', 'The range is 8 (10 minus 2), and the mode is 4, which is there twice.')], look: _Look.whole, need: [['range'], ['mode'], ['8']], keeps: ['Data: 2, 4, 4, 10'], order: ['## Example', '## Spread']),
  _Case('note', 'es-sort', 'Ordena las fechas.', typed: _historia, look: _Look.whole, order: ['- 1936: empieza la guerra', '- 1937: bombardeo de Guernica', '- 1939: termina la guerra', '## Bandos', '## Preguntas']),
  _Case('note', 'es-answer', 'Responde en la nota a la pregunta.', typed: _historia, look: _Look.whole, need: [['picasso']], order: ['## Bandos', '¿Quién pintó el Guernica?']),
  _Case('chat', 'es-not', 'No, quería decir el título de Bandos.', typed: _historia, first: ['Cambia el título de la sección Preguntas por "Los dos lados".'], look: _Look.whole, order: ['## Los dos lados', 'Los republicanos', '## Preguntas'], never: ['bandos']),
  _Case('note', 'log-missing', 'Add chapter 3: he meets Queequeg.', typed: _reading, look: _Look.whole, order: ['Chapter 1:', 'Chapter 2:', 'Chapter 3:', 'Chapter 4:', 'Quotes']),
  _Case('note', 'log-lookup', 'I have looked up Nantucket, take it off.', typed: _reading, look: _Look.whole, order: ['Chapter 4: He wakes beside Queequeg.', '"Call me Ishmael."', 'To look up: harpoon'], never: ['nantucket']),
  _Case('chat', 'log-also', 'Those two as well.', typed: _reading, first: ['Make "Quotes" a heading.'], before: [('Which lines of my note are like titles?', '"Reading log" and "To look up" are like titles too.')], look: _Look.whole, order: ['# Reading log', 'Chapter 1:', '# Quotes', '"Call me Ishmael."', '# To look up']),
  _Case('note', 'ph-fix', 'Bei der Energie stimmt die Formel nicht. Korrigiere sie.', typed: _physik, look: _Look.whole, need: [['frac{1}{2}', '0.5', '1/2', 'tfrac12', 'frac12', '{2}']], keeps: [r'$F = m \cdot a$', 'Einheit: Joule']),
  _Case('note', 'ph-double', 'Ein Beispiel steht doppelt da, nimm eines weg.', typed: _physik, look: _Look.whole, order: ['- Auto: 1000 kg, 20 m/s'], keeps: ['## Beispiele\n- ', '- Ball: 0.5 kg'], never: ['- \n']),
  _Case('note', 'ph-solve', 'Rechne die kinetische Energie des Balls aus.', typed: _physik, look: _Look.same, need: [['25']]),
  _Case('note', 'ph-impuls', 'Füge einen Abschnitt über den Impuls zwischen Kraft und Energie ein.', typed: _physik, look: _Look.whole, order: ['## Kraft', 'Einheit: Newton', 'Impuls\n', '## Energie', 'Einheit: Joule', '## Beispiele']),
  _Case('note', 'tab-row', 'Add the Rhine\'s neighbour, the Elbe (1094 km, North Sea).', typed: _table, look: _Look.whole, order: ['| River', '| Elbe', 'Source: atlas'], never: ['\n\n| elbe']),
  _Case('note', 'tab-sort', 'Sort the rivers by length, the longest first.', typed: _table, look: _Look.whole, order: ['| River', '|---|---|---|', '| Danube', '| Rhine', '| Rhone', 'Source: atlas']),
  _Case('note', 'tab-column', 'Add a column with one country each river flows through.', typed: _table, look: _Look.whole, need: [['germany', 'switzerland', 'austria', 'france']], order: ['| River', '| Rhine |', '| Danube |', '| Rhone |', 'Source: atlas'], keeps: ['Mediterranean', '2850']),
  _Case('note', 'tab-ask', 'Which of them does not flow into a sea in the north?', typed: _table, look: _Look.same, need: [['danube'], ['rhone']]),
  _Case('note', 'meet-tasks', 'Turn the three lines about who does what into tasks.', typed: _meeting, look: _Look.whole, need: [['- [ ] jonas'], ['- [ ] lea'], ['- [ ] mia']], keeps: ['Topic is water in cities', 'Next meeting: 10 December, 14:00']),
  _Case('note', 'meet-move', 'The next meeting is one day later, same time.', typed: _meeting, look: _Look.whole, need: [['11 december, 14:00']], keeps: ['Group project, 3 December'], never: ['10 december']),
  _Case('chat', 'meet-mail', 'A bit friendlier, and mention the maps.', typed: _meeting, first: ['Write a short message to the group with the next date. Here in the chat.'], look: _Look.same, need: [['map'], ['december', '10 dec']]),
  _Case('note', 'fr-merge', 'Mets les deux parties sur le noyau ensemble.', typed: _cours, look: _Look.whole, keeps: ["Le noyau contient l'ADN."], order: ['## Noyau', "d'une double membrane.", '## Mitochondries', "Elles produisent l'ATP.", '## A revoir'], never: ['(suite)']),
  _Case('note', 'fr-quiz', 'Pose-moi une question sur les mitochondries.', typed: _cours, look: _Look.same, need: [['?']]),
  _Case('chat', 'fr-undo', "Non, remets l'ancien titre.", typed: _cours, first: ['Change le titre de la section "A revoir" en "Devoirs".'], look: _Look.whole, keeps: ['## A revoir\nLa mitose'], never: ['devoirs']),
  // (fresh ones of the night of 29 December)
  _Case('note', 'code-bug', 'There is a mistake in the function area. Fix it.', typed: _python, look: _Look.whole, never: ['r * 2'], keeps: ['for x in items:\n    print(x)', 'def area(r):', '- [ ] exceptions']),
  _Case('note', 'code-explain', 'What does the first piece of code do?', typed: _python, look: _Look.same, need: [['print'], ['list', 'items', 'each']]),
  _Case('note', 'code-add', 'Add an example with a while loop to the right section.', typed: _python, look: _Look.whole, keeps: ['for x in items:\n    print(x)\n```'], order: ['## Loops', 'for x in items', '~while ', '## Functions', 'def area']),
  _Case('note', 'code-done', 'Tick off exceptions, I know them now.', typed: _python, look: _Look.whole, order: ['## Open', '- [ ] list comprehensions', '- [x] exceptions']),
  _Case('note', 'it-add', 'Aggiungi Botticelli agli artisti.', typed: _italian, look: _Look.whole, order: ['## Artisti', '- Raffaello', 'Botticelli', '## Da studiare', 'La famiglia Medici']),
  _Case('note', 'it-fill', 'Completa la riga su Raffaello come le altre.', typed: _italian, look: _Look.whole, keeps: ['- Michelangelo: la Cappella Sistina'], order: ['- Leonardo', '- Michelangelo', '- Raffaello:', '## Da studiare']),
  _Case('chat', 'it-who', 'E chi erano?', typed: _italian, before: [('Cosa devo ancora studiare?', 'Devi ancora studiare la famiglia Medici.')], look: _Look.same, need: [['firenze', 'fiorentin', 'banchier'], ['famigli']]),
  _Case('note', 'eco-homework', 'Solve the homework and write it below.', typed: _economy, look: _Look.whole, need: [['1.125', '1,125', '1.12', '1,12', '1.13', '1,13']], keeps: ['elasticity -0.4'], order: ['Example from 2 to 3', 'Homework: from 3 to 4 francs']),
  _Case('note', 'eco-table', 'Turn the three prices into a table, but leave the first sentence.', typed: _economy, look: _Look.whole, keeps: ['Demand falls when the price rises.', '**Elasticity**'], need: [['|---', '| ---', '|:--', '| :--', '|--']], order: ['Demand falls', '| 2', '| 3', '| 4', '**Elasticity**']),
  _Case('note', 'eco-check', 'Is the example right?', typed: _economy, look: _Look.same, need: [['yes', 'correct', 'right']]),
  _Case('note', 'book-swap', 'Swap Kafka and Orwell.', typed: _books, look: _Look.whole, order: ['1. Frankenstein', '2. The Trial (Kafka)', '3. 1984 (Orwell)', '4. Emma', 'finished: 2']),
  _Case('note', 'book-gone', 'Take Emma off the list.', typed: _books, look: _Look.whole, never: ['emma', 'austen'], order: ['1. Frankenstein', '2. 1984', '3. The Trial', 'finished: 2']),
  _Case('note', 'book-front', 'Put Dracula first.', typed: _books, look: _Look.whole, order: ['Books for the summer', '1. Dracula', '2. Frankenstein', '3. 1984', '4. The Trial', '5. Emma', 'finished: 2']),
  _Case('chat', 'book-also', 'And that one is finished too.', typed: _books, first: ['Put Dracula at the end of the list.'], look: _Look.whole, order: ['4. Emma', '5. Dracula', 'finished:'], never: ['finished: 2\n']),
  _Case('note', 'more-source', 'Where did I get the 38 percent from?', typed: _essay, look: _Look.same, need: [['survey']]),
  _Case('note', 'more-fautes', "Corrige les fautes d'orthographe.", typed: _french, look: _Look.whole, never: ['conditionel', 'terminaisson'], keeps: ['## Le subjonctif', 'Il faut que tu viennes.'], need: [['conditionnel'], ['terminaison']]),
  _Case('note', 'more-exemple', 'Ajoute un exemple au conditionnel.', typed: _french, look: _Look.whole, keeps: ['Il faut que tu viennes.'], order: ['## Le conditionel', 'rais', '## Le subjonctif']),
  _Case('chat', 'more-again', 'Und dasselbe für 70 °C, das waren 2,9 s.', typed: _lab, first: ['Trag noch eine Messung ein: 60 °C, 4,8 s.'], look: _Look.whole, order: ['| 50 | 7,2 |', '| 60 | 4,8 |', '| 70 | 2,9 |', '## Auswertung']),
  _Case('chat', 'more-top', 'That belongs at the very top.', typed: _essay, first: ['Add a line that the essay is due on Friday.'], look: _Look.whole, order: ['Friday', 'School should start later.', 'Some parents object']),
  _Case('chat', 'more-other', 'I meant the third paragraph, not the second one. Put the second one back.', typed: _essay, first: ['Delete the second paragraph.'], look: _Look.whole, keeps: ['School should start later.', 'Many kids get up at six'], never: ['some parents object']),
  _Case('note', 'say-idea', 'What would you add to the section about keys?', look: _Look.same, need: [['foreign', 'candidate', 'composite', 'unique', 'example']]),
  _Case('note', 'say-quote', 'What does "add a primary key" mean?', look: _Look.same, need: [['key']]),
  _Case('note', 'note-fact', 'How many rows does the table orders have?', before: _leagues, need: [['412']]),
  _Case('note', 'note-due', 'When is the weekly exercise due?', before: _told, need: [['tuesday']]),
  _Case('note', 'note-summary', 'Summarise my note.', before: _leagues, need: [['join'], ['transaction'], ['key', 'normal form']], never: ['athens', 'sparta']),
  _Case('note', 'note-join', 'According to my note, what does a left join keep?', before: _leagues, need: [['every row', 'all rows', 'all the rows', 'every single row', 'each row', 'all of the rows']], never: ['athens', 'sparta', 'delian']),
  _Case('note', 'note-web', 'Search the web for more about isolation levels in my note.', before: _greek, look: _Look.web, need: [['isolation', 'transaction']], never: _about),
  // (a note is put in order: every line is there afterwards, none made up, and the look of the rest stays)
  _Case('note', 'sort-dates', 'Sort this by date please.', typed: _keyDates, look: _Look.whole, order: ['# Key dates', '1789', '1815', 'Metternich', '1848', '1871', '1914', '1918']),
  _Case('note', 'sort-topics', 'Ordne meine Notizen nach Themen.', typed: _mixed, look: _Look.whole, need: [['# ']], keeps: ['Osmose: Wasser wandert durch die Membran', r'Kreis: $A = \pi r^2$', 'Diffusion: Teilchen verteilen sich', r'Trapez: $A = \frac{a+c}{2} h$', '✱ Test am Montag', 'Turgor: Druck in der Pflanzenzelle'], apart: [('osmose', 'kreis'), ('diffusion', 'trapez'), ('turgor', 'kreis'), ('osmose', 'trapez')]),
  _Case('note', 'sort-part', 'Put the to-dos in the order of their due dates, leave everything else.', typed: _week, look: _Look.whole, order: ['# Week 12', 'Chemistry was about buffers.', '## To do', 'lab report (Tuesday)', 'read chapter 5 (Wednesday)', 'maths sheet (Friday)', '## Questions', 'Why does the pH hardly change?']),
  _Case('note', 'sort-again', 'No, newest first.', typed: _keyDates, first: ['Sort this by date please.'], look: _Look.whole, order: ['# Key dates', '1918', '1914', '1871', '1848', '1815', 'Metternich', '1789']),
  _Case('note', 'sort-only-say', 'In what order would you study these?', typed: _mixed, look: _Look.same, need: [['osmos', 'diffusion', 'trapez', 'kreis', 'circle']]),
  // (tenth batch: everyday wordings that were not there before)
  _Case('note', 'gar-group', 'Group the plants by how often they need water.', typed: _garden10, look: _Look.whole, keeps: ['March: sow basil', 'Soil 12 CHF'], need: [['basil'], ['rosemary'], ['mint']], order: ['## Plants', '## Calendar', '## Costs']),
  _Case('note', 'gar-sum', 'What did I spend altogether?', typed: _garden10, look: _Look.same, need: [['48']]),
  _Case('note', 'gar-sumin', 'Put the total under the costs.', typed: _garden10, look: _Look.whole, keeps: ['Soil 12 CHF, pots 30 CHF, seeds 6 CHF'], order: ['## Costs', 'Soil 12 CHF', '48']),
  _Case('note', 'gar-month', 'In July I have to cut the mint back, note that.', typed: _garden10, look: _Look.whole, order: ['## Calendar', 'March: sow basil', 'May: put everything outside', 'July', 'October: bring rosemary in', '## Costs']),
  _Case('chat', 'gar-wrong', 'Sorry, I meant June.', typed: _garden10, first: ['In July I have to cut the mint back, note that.'], look: _Look.whole, order: ['May: put everything outside', 'June', 'October: bring rosemary in'], never: ['july']),
  _Case('note', 'psy-odd', 'Eines der Experimente gehört nicht zum Thema. Welches?', typed: _psy10, look: _Look.same, need: [['milgram']]),
  _Case('chat', 'psy-out', 'Dann nimm es raus.', typed: _psy10, before: [('Eines der Experimente gehört nicht zum Thema. Welches?', 'Milgram: Das Experiment untersucht Gehorsam, nicht das Gedächtnis.')], look: _Look.whole, never: ['milgram'], order: ['- Ebbinghaus: Vergessenskurve', '- Sperling: Bilder für Millisekunden', 'Prüfung am 14. Januar']),
  _Case('note', 'psy-exam', 'Die Prüfung wurde um eine Woche verschoben.', typed: _psy10, look: _Look.whole, need: [['21. januar']], never: ['14. januar'], keeps: ['Raum HG 12', 'Fast unbegrenzt.']),
  _Case('note', 'psy-more', 'Beim Langzeitgedächtnis steht fast nichts. Schreib zwei Stichpunkte dazu.', typed: _psy10, look: _Look.whole, order: ['## Langzeitgedächtnis', 'Fast unbegrenzt.', '~\n- ', '## Experimente', '- Ebbinghaus'], keeps: ['Hält etwa 7 Einheiten.']),
  _Case('note', 'astro-row', 'Saturn is missing.', typed: _astro10, look: _Look.whole, order: ['| Planet', '| Mars', '| Jupiter', '| Saturn', 'Pluto is a dwarf planet.'], keeps: ['| Venus | 0 | rocky |']),
  _Case('note', 'astro-answer', 'Answer both questions right under them.', typed: _astro10, look: _Look.whole, need: [['co2', 'carbon dioxide', 'greenhouse', 'atmosphere'], ['saturn']], order: ['Why is Venus hotter than Mercury?', 'Which planet has rings?'], keeps: ['Pluto is a dwarf planet.']),
  _Case('note', 'astro-col', 'I do not need the column with the type.', typed: _astro10, look: _Look.whole, never: ['rocky', '| type'], order: ['| Planet | Moons |', '| Mars | 2 |', '| Jupiter | 95 |', '| Venus | 0 |', 'Pluto is a dwarf planet.']),
  _Case('note', 'deb-twice', 'One argument is on both sides. Leave it only where it speaks for phones.', typed: _debate10, look: _Look.whole, order: ['## For', '- parents can call', '## Against', '- distraction', '- cheating', '## My part']),
  _Case('note', 'deb-open', 'Write an opening for my part and put it there.', typed: _debate10, look: _Look.whole, order: ['## Against', '- cheating', '## My part', 'I open the debate. Two minutes.'], keeps: ['- quick to look things up'], need: [['phone'], ['good morning', 'good afternoon', 'ladies', 'welcome', 'today', 'imagine', 'we ', 'phones']]),
  _Case('chat', 'deb-short', 'That is too long for two minutes, isn\'t it?', typed: _debate10, before: [('How many words should my opening have?', 'About 400 words.')], look: _Look.same, need: [['300', '260', '280', '250', '240', '200']]),
  _Case('chat', 'deb-thanks', 'Great, thanks! That is all for today.', typed: _debate10, first: ['Rename "My part" to "Opening".'], look: _Look.whole, keeps: ['## Opening\nI open the debate. Two minutes.', '- cheating'], never: ['my part']),
  // (eleventh batch: follow-ups that only the conversation explains, and more languages)
  _Case('note', 'art-line', 'Il manque le tableau de Renoir.', typed: _art11, look: _Look.whole, order: ['- Monet : Impression, soleil levant', '- Degas : les danseuses', '- Renoir', '## Techniques'], need: [['moulin', 'bal ', 'canotiers', 'parapluies', 'balançoire', 'loge']]),
  _Case('chat', 'art-more', 'Et elle, qu\'est-ce qu\'elle a peint ?', typed: _art11, before: [('Il y avait aussi des femmes parmi eux ?', 'Oui, Berthe Morisot a participé à presque toutes les expositions impressionnistes.')], look: _Look.same, need: [['berceau', 'morisot', 'balcon', 'cache-cache', 'psyché', 'enfant', 'famil', 'portrait']]),
  _Case('chat', 'art-add', 'Ajoute-la à la liste.', typed: _art11, before: [('Il y avait aussi des femmes parmi eux ?', 'Oui, Berthe Morisot a participé à presque toutes les expositions impressionnistes.')], look: _Look.whole, order: ['## Peintres', '- Renoir', 'Morisot', '## Techniques'], keeps: ['Jeudi 8 janvier, salle 3']),
  _Case('note', 'art-room', "L'examen a lieu en salle 5, finalement.", typed: _art11, look: _Look.whole, keeps: ['Jeudi 8 janvier, salle 5', 'Touches rapides'], never: ['salle 3']),
  _Case('note', 'ling-unclear', 'Answer what is unclear to me, in the note.', typed: _ling11, look: _Look.whole, need: [['vocal', 'throat', 'glottis']], order: ['## Unclear', 'What is a glottal stop?'], keeps: ['- p, b: both lips', '- [ ] record five words']),
  _Case('note', 'ling-half', 'I have read up to page 27, update the homework.', typed: _ling11, look: _Look.whole, need: [['28 to 34', '28-34', '28–34', '28 – 34', '27']], never: ['- [ ] read pages 20 to 27', '- [ ] read pages 20-27'], keeps: ['- [ ] record five words', '- k, g: back of the tongue']),
  _Case('chat', 'ling-which', 'And which of them are voiced?', typed: _ling11, before: [('Which consonants use the lips?', 'p and b: both are made with both lips.')], look: _Look.same, need: [['b']]),
  _Case('chat', 'ling-example', 'Another one please, with a word.', typed: _ling11, before: [('Give me an example of a consonant made with the tongue.', 't: the tip of the tongue touches the ridge behind the teeth.')], look: _Look.same, need: [['as in', 'word', 'like', '“', '"', '*', "'"]], never: ['glottal']),
  _Case('note', 'nut-row', 'Alkohol fehlt noch, 7 kcal.', typed: _nutri11, look: _Look.whole, order: ['| Fett | 9 |', '| Alkohol | 7 |', 'Tagesbedarf'], keeps: ['| Eiweiss | 4 |', 'C: Abwehr']),
  _Case('note', 'nut-calc', 'Wie viel Gramm Fett wären der ganze Tagesbedarf?', typed: _nutri11, look: _Look.same, need: [['222']]),
  _Case('note', 'nut-list', 'Mach aus den Vitaminen auch so eine Tabelle.', typed: _nutri11, look: _Look.whole, keeps: ['| Fett | 9 |', 'Tagesbedarf: etwa 2000 kcal'], order: ['## Vitamine', '| A |', '| C |', '| D |'], never: ['a: augen']),
  _Case('chat', 'nut-back', 'Nein, die Liste war besser.', typed: _nutri11, first: ['Mach aus den Vitaminen auch so eine Tabelle.'], look: _Look.whole, order: ['## Vitamine', 'A: Augen', 'C: Abwehr', 'D: Knochen'], keeps: ['| Fett | 9 |'], never: ['| augen |']),
  _Case('note', 'soc-done', 'I talked to Mrs. Weber today, she is a nurse.', typed: _soc11, look: _Look.whole, order: ['- Mrs. Novak, baker', '- Mr. Ilic, bus driver', 'Weber', 'Questions', '1. How long']),
  _Case('note', 'soc-left', 'How many are left?', typed: _soc11, look: _Look.same, need: [['8', 'eight']]),
  _Case('note', 'soc-question', 'Number two is too vague, make it more precise.', typed: _soc11, look: _Look.whole, order: ['1. How long have you lived here?', '\n2. ', '3. What do you miss?'], never: ['2. what has changed?\n']),
  _Case('chat', 'soc-forget', 'Forget the last one, I will ask that myself.', typed: _soc11, before: [('Can you suggest two more questions?', '4. Where do you meet your neighbours?\n5. What would you change first?')], first: [], look: _Look.same, need: [['neighbour', 'ok', 'sure', 'got it', 'alright', 'left', 'drop', 'remov', 'leave', 'understood', 'noted']]),
  _Case('chat', 'soc-one', 'Only add the first one.', typed: _soc11, before: [('Can you suggest two more questions?', '4. Where do you meet your neighbours?\n5. What would you change first?')], look: _Look.whole, order: ['3. What do you miss?', '4. Where do you meet your neighbours?', 'Recorder is in the bag'], never: ['change first']),
  _Case('note', 'algo-median', 'Ergänze den Median wie den Mittelwert, und nimm ihn bei Offen raus.', typed: _algo11, look: _Look.whole, order: ['## Mittelwert', 'Ergebnis: 5.33', 'median(x)', '## Offen', '- Boxplot'], never: ['- median']),
  _Case('note', 'algo-check', 'Stimmt das Ergebnis?', typed: _algo11, look: _Look.same, need: [['ja', 'stimmt', 'richtig', 'korrekt']]),
  _Case('chat', 'algo-lang', 'Und wie geht das in Python?', typed: _algo11, before: [('Wie berechne ich den Median?', 'In R mit median(x); für 3, 5, 8 ist er 5.')], look: _Look.same, need: [['median'], ['statistics', 'numpy', 'np.']]),
  // (twelfth batch: typed in a hurry, two things at once, and conversations that change their subject)
  _Case('note', 'cli-hurry', 'add 2023 pls, was 421', typed: _weather12, look: _Look.whole, order: ['- 1960: 317 ppm CO2', '- 2000: 370 ppm CO2', '- 2020: 414 ppm CO2', '- 2023: 421 ppm CO2', '## To ask']),
  _Case('note', 'cli-two', 'Answer the question at the end and move the numbers to the top.', typed: _weather12, look: _Look.whole, order: ['## Numbers', '- 2020: 414 ppm CO2', '## Greenhouse effect', '## Climate and weather', '## To ask', 'Is methane worse than CO2?'], need: [['stronger', 'warming', 'potent', 'heat', 'shorter', 'times']]),
  _Case('note', 'cli-typo', 'whats teh diffrence betwen climat and wether', typed: _weather12, look: _Look.same, need: [['30 years', 'average', 'long']]),
  _Case('note', 'cli-grow', 'By how much did it rise from 1960 to 2020?', typed: _weather12, look: _Look.same, need: [['97']]),
  _Case('chat', 'cli-switch', 'Back to the climate: which gas did we not talk about yet?', typed: _weather12, before: [('What does CO2 do?', 'It keeps heat in the atmosphere.'), ('How do I cook rice?', 'One part rice, two parts water, 15 minutes with the lid on.')], look: _Look.same, need: [['methane', 'ch4', 'ch₄', 'nitrous', 'water vapo', 'ozone']], never: ['lid', 'rice']),
  _Case('chat', 'cli-rice', 'And how long for brown rice?', typed: _weather12, before: [('What does CO2 do?', 'It keeps heat in the atmosphere.'), ('How do I cook rice?', 'One part rice, two parts water, 15 minutes with the lid on.')], look: _Look.same, need: [['30', '35', '40', '45']], never: ['ppm', 'climate']),
  _Case('note', 'bew-ihr', 'Im Brief ist ein Fehler bei der Höflichkeitsform. Korrigiere ihn.', typed: _bewerb12, look: _Look.whole, keeps: ['Sehr geehrte Frau Keller', 'in Ihrem Labor', 'Frist: 31. Januar', 'Mara Beispiel']),
  _Case('note', 'bew-more', 'Ergänze einen Satz, dass ich ab März Zeit habe.', typed: _bewerb12, look: _Look.whole, order: ['Sehr geehrte Frau Keller', 'Mikroskopen gearbeitet', 'März', 'Freundliche Grüsse', 'Frist: 31. Januar']),
  _Case('note', 'bew-list', 'Mach aus dem, was noch beiliegen muss, Aufgaben.', typed: _bewerb12, look: _Look.whole, need: [['- [ ] lebenslauf'], ['- [ ] zeugnis']], keeps: ['Freundliche Grüsse\nMara Beispiel', 'Frist: 31. Januar'], never: ['noch beilegen: lebenslauf, zeugnis']),
  _Case('chat', 'bew-du', 'Nein, in der Schweiz schreibt man das ohne ß, das stimmt schon so.', typed: _bewerb12, before: [('Ist etwas falsch geschrieben?', '„Grüsse“ sollte „Grüße“ heissen.')], look: _Look.same, need: [['schweiz', 'recht', 'stimmt', 'richtig', 'korrekt']]),
  _Case('note', 'geo-area', 'Una de las fórmulas está mal, corrígela.', typed: _geom12, look: _Look.whole, need: [[r'\pi r^2', r'\pi r^{2}', 'π r^2', 'πr^2']], keeps: [r'- cuadrado: $a^2$', r'- triángulo: $\frac{b h}{2}$', 'viernes, 10:00'], never: [r'2 \pi r$']),
  _Case('note', 'geo-solve', 'Resuelve el ejercicio en la nota.', typed: _geom12, look: _Look.whole, need: [['28,27', '28.27', '28,3', '28.3', r'9\pi', r'9 \pi', '9π']], order: ['## Ejercicio', 'Un círculo con r = 3 cm.', 'Área =', '## Examen']),
  _Case('chat', 'geo-why', '¿Y por qué se divide entre dos?', typed: _geom12, before: [('¿Cuál es el área del triángulo?', 'Es la base por la altura, dividido entre dos.')], look: _Look.same, need: [['mitad', 'rectángulo', 'paralelogramo']]),
  _Case('note', 'team-role', 'Chen plays Claudius.', typed: _team12, look: _Look.whole, keeps: ['- Hamlet: Aisha', '- Ophelia: Ben', '- Claudius: Chen'], never: ['nobody yet']),
  _Case('note', 'team-left', 'How much money do we have left?', typed: _team12, look: _Look.same, need: [['90']]),
  _Case('note', 'team-spent', 'We bought the crown for 20.', typed: _team12, look: _Look.whole, need: [['spent 80']], keeps: ['skull, two swords', '- Hamlet: Aisha']),
  _Case('chat', 'team-swap', 'No wait, the other way round.', typed: _team12, first: ['Move the costumes to 2 Feb and the dress rehearsal to 9 Feb.'], before: [], look: _Look.whole, need: [['costumes'], ['dress rehearsal']], keeps: ['- 12 Jan: first reading', 'Budget 150, spent 60']),
  _Case('note', 'team-notouch', 'Without changing anything: which role of the play is still open or missing?', typed: _team12, look: _Look.same, need: [['claudius', 'gertrude', 'laertes', 'ghost', 'polonius', 'horatio', 'poison']]),
  _Case('note', 'team-next', 'What is next after the first reading, and when?', typed: _team12, look: _Look.same, need: [['costume'], ['19']]),
  _Case('chat', 'team-remind', 'Put that under Props as well.', typed: _team12, before: [('What else do we need for the duel scene?', 'A cup of wine for the poison.')], look: _Look.whole, order: ['## Props', 'skull, two swords, crown', 'Budget 150, spent 60'], need: [['wine', 'cup']]),
  // (thirteenth batch: an ordinary week of a student)
  _Case('note', 'rom-missing', 'What do I still have no notes on for the exam?', typed: _roman13, look: _Look.same, need: [['punic']]),
  _Case('note', 'rom-section', 'Make an empty section for it at the end.', typed: _roman13, before: _punic, look: _Look.whole, order: ['## Offices', '## Struggle of the orders', '## Exam topics', 'Offices, struggle of the orders, Punic Wars', '# Punic Wars']),
  _Case('note', 'rom-aedile', 'The aediles are missing, they did the games and the markets.', typed: _roman13, look: _Look.whole, order: ['- consul: two, for one year', '- praetor: courts', 'edile', '## Struggle of the orders'], need: [['games'], ['market']]),
  _Case('note', 'rom-short', 'Explain the struggle of the orders to me in two sentences.', typed: _roman13, look: _Look.same, need: [['plebeian'], ['patrician', 'political', 'rights', 'say']]),
  _Case('chat', 'rom-quiz', 'The praetor.', typed: _roman13, before: [('Quiz me on the offices.', 'Which office was in charge of the courts?')], look: _Look.same, need: [['correct', 'right', 'yes', 'exactly', 'well done', 'indeed']]),
  _Case('chat', 'rom-quizwrong', 'The consul?', typed: _roman13, before: [('Quiz me on the offices.', 'Which office was in charge of the money?')], look: _Look.same, need: [['quaestor'], ['not', 'no', 'actually', 'incorrect', 'close']]),
  _Case('note', 'tit-outlier', 'Welcher Messwert passt nicht zu den anderen?', typed: _titr13, look: _Look.same, need: [['14.9', '14,9']]),
  _Case('chat', 'tit-remove', 'Streich ihn und schreib den Mittelwert der anderen beiden darunter.', typed: _titr13, before: [('Welcher Messwert passt nicht zu den anderen?', 'Versuch 3 mit 14.9 ml weicht deutlich ab.')], look: _Look.whole, need: [['12.5', '12,5']], order: ['## Messwerte', '| 1 | 12.4 |', '| 2 | 12.6 |'], never: ['| 3 | 14.9 |']),
  _Case('note', 'tit-step', 'Nach dem Füllen muss man noch das Volumen ablesen.', typed: _titr13, look: _Look.whole, order: ['1. Bürette füllen', 'Indikator zugeben', 'Titrieren bis rosa', '## Messwerte'], need: [['ablesen', 'abgelesen']], never: ['1.1', '\nnach dem füllen']),
  _Case('note', 'tit-why', 'Warum wird es rosa?', typed: _titr13, look: _Look.same, need: [['phenolphthalein', 'indikator'], ['basisch', 'ph', 'alkalisch', 'base', 'lauge']]),
  _Case('note', 'eng-double', 'One word is in there twice, put both meanings in one line.', typed: _engl13, look: _Look.whole, order: ['- reluctant = widerwillig', '- to thrive = ', 'Test on Thursday'], need: [['- scarce = selten, knapp'], ['gedeihen, blühen', 'gedeihen / blühen', 'gedeihen/blühen', 'gedeihen; blühen', 'blühen, gedeihen', 'gedeihen, blühen']]),
  _Case('note', 'eng-sentence', 'Give me an example sentence for each word.', typed: _engl13, look: _Look.same, need: [['reluctant'], ['thriv'], ['scarce']]),
  _Case('chat', 'eng-put', 'Good, write the one with scarce behind the word.', typed: _engl13, before: [('Give me an example sentence for each word.', 'reluctant: He was reluctant to leave.\nthrive: Plants thrive in the sun.\nscarce: Water is scarce in the desert.')], look: _Look.whole, need: [['water is scarce in the desert']], order: ['- reluctant = widerwillig', '- scarce = selten, knapp', 'Test on Thursday'], never: ['he was reluctant']),
  _Case('note', 'eng-date', 'When is the test and what is on it?', typed: _engl13, look: _Look.same, need: [['thursday'], ['5'], ['6']]),
  _Case('note', 'mar-four', 'There are only three Ps. Add the one that is missing.', typed: _micro13, look: _Look.whole, need: [['promotion']], keeps: ['## Case: coffee bar', '- loyalty card'], order: ['The four Ps', '## Case: coffee bar', 'Ideas', '## Reading']),
  _Case('note', 'mar-ideas', 'Add two more ideas to the list.', typed: _micro13, look: _Look.whole, order: ['Ideas', '- happy hour from 2 to 4', '- loyalty card', '## Reading', 'Chapter 3 until Monday']),
  _Case('chat', 'mar-first', 'I like the first one. Only that one, please.', typed: _micro13, before: [('Give me two more ideas.', '1. A study corner with free refills.\n2. Live music on Fridays.')], look: _Look.answer, need: [['study', 'corner', 'refill']]),
  _Case('note', 'mar-task', 'Remind me in the note to read chapter 3, as a checkbox.', typed: _micro13, look: _Look.whole, need: [['- [ ]'], ['chapter 3'], ['monday']], order: ['## Case: coffee bar', '- loyalty card', '## Reading']),
  _Case('chat', 'mar-tone', 'Say it like I am twelve.', typed: _micro13, before: [('What does a loyalty card do?', 'It increases customer retention by rewarding repeat purchases.')], look: _Look.same, need: [['free', 'reward', 'stamp', 'again', 'back']], never: ['retention']),
  _Case('note', 'mar-title', 'Better title please, it is lecture 2 and about the four Ps.', typed: _micro13, look: _Look.answer, need: [['four ps', '4 ps', '4ps', 'four p']]),
  // (fourteenth batch: being quizzed, and going back and forth)
  _Case('chat', 'hea-right', 'to the body', typed: _heart14, before: [('Test me on the heart.', 'Where does the left ventricle pump the blood?')], look: _Look.same, need: [['correct', 'right', 'yes', 'exactly', 'well done', 'indeed']]),
  _Case('chat', 'hea-wrong', 'To the lungs I think', typed: _heart14, before: [('Test me on the heart.', 'Where does the left ventricle pump the blood?')], look: _Look.same, need: [['body'], ['not', 'no,', 'incorrect', 'wrong', 'close', 'actually', 'right ventricle']]),
  _Case('chat', 'hea-dunno', 'no idea', typed: _heart14, before: [('Test me on the heart.', 'What do the valves do?')], look: _Look.same, need: [['back', 'backflow', 'backward']]),
  _Case('chat', 'hea-next', 'Next one.', typed: _heart14, before: [('Test me on the heart.', 'Where does the left ventricle pump the blood?'), ('to the body', 'Correct, the left ventricle pumps the blood to the body.')], look: _Look.same, need: [['?']], never: ['where does the left ventricle pump']),
  _Case('chat', 'hea-hint', 'Can I have a hint?', typed: _heart14, before: [('Test me on the heart.', 'Which chamber gets the blood from the lungs?')], look: _Look.same, never: ['left atrium']),
  _Case('chat', 'hea-half', 'They open and close.', typed: _heart14, before: [('Test me on the heart.', 'What are the valves there for?')], look: _Look.same, need: [['back', 'backflow', 'backward', 'one direction', 'one way', 'one-way']]),
  _Case('chat', 'hea-score', 'How did I do so far?', typed: _heart14, before: [('Test me on the heart.', 'Where does the left ventricle pump the blood?'), ('to the body', 'Correct! Next: which chamber gets the blood from the lungs?'), ('the right atrium', 'Not quite, it is the left atrium.')], look: _Look.same, need: [['one', '1', 'half', '50', 'first', 'got the left ventricle right', 'correctly that the left ventricle'], ['left atrium', 'atrium', 'lungs']]),
  _Case('chat', 'hea-write', 'Write down what I got wrong, at the end.', typed: _heart14, before: [('Test me on the heart.', 'Where does the left ventricle pump the blood?'), ('to the body', 'Correct! Next: which chamber gets the blood from the lungs?'), ('the right atrium', 'Not quite, it is the left atrium.')], look: _Look.whole, order: ['## Exam', 'Oral, 12 January, 15 minutes'], need: [['right atrium']], keeps: ['- left ventricle: to the body', '## Valves']),
  _Case('chat', 'con-right', 'je suis allée', typed: _conj14, before: [('Frag mich ab.', 'Wie heisst «ich bin gegangen» (eine Frau spricht)?')], look: _Look.same, need: [['richtig', 'korrekt', 'genau', 'stimmt']]),
  _Case('chat', 'con-wrong', "j'ai allé", typed: _conj14, before: [('Frag mich ab.', 'Wie heisst «ich bin gegangen»?')], look: _Look.same, need: [['je suis allé'], ['être', 'nicht', 'falsch', 'suis']]),
  _Case('chat', 'con-why', 'Und warum das zusätzliche e?', typed: _conj14, before: [('Frag mich ab.', 'Wie heisst «ich bin gegangen» (eine Frau spricht)?'), ('je suis allé', 'Fast: eine Frau schreibt «je suis allée», mit e am Ende.')], look: _Look.same, need: [['weiblich', 'feminin', 'frau', 'subjekt', 'angeglichen', 'angleich']]),
  _Case('chat', 'con-put', 'Schreib das als Antwort unter die offene Frage.', typed: _conj14, before: [('Wann wird angeglichen?', 'Mit être richtet sich das Partizip nach dem Subjekt: elle est allée, ils sont venus.')], look: _Look.whole, order: ['## Offen', 'Wann wird angeglichen?', 'elle est allée'], keeps: ['- parler: j’ai parlé', '- venir: je suis venu(e)']),
  _Case('note', 'con-add', 'voir fehlt noch', typed: _conj14, look: _Look.whole, order: ['## avoir', '- parler', '- finir', 'voir: j’ai vu', '## être'], need: [['vu']]),
  _Case('chat', 'eco-disagree', 'Are you sure? I thought 2022 was higher than that.', typed: _econ14, before: [('What was inflation in 2022?', 'It was 2.8 % in 2022.')], look: _Look.same, need: [['2.8']]),
  _Case('chat', 'eco-both', 'The first one. And tick off the summary.', typed: _econ14, before: [('Help me with the summary.', 'Which would you like: 1. a summary in three sentences, or 2. one in bullet points?')], look: _Look.whole, need: [['- [x] summary']], keeps: ['- [ ] ask about deflation', '- 2021: 0.6 %']),
  _Case('chat', 'eco-yes', 'yes please', typed: _econ14, before: [('What is deflation?', 'Deflation means that prices fall over time. Shall I add that to your note?')], look: _Look.whole, need: [['deflation means', 'deflation: ', 'prices fall', 'falling prices']], keeps: ['- 2023: 2.1 %', '## Causes']),
  _Case('chat', 'eco-no', 'no thanks', typed: _econ14, before: [('What is deflation?', 'Deflation means that prices fall over time. Shall I add that to your note?')], look: _Look.same),
  _Case('chat', 'eco-other', 'Rather under causes.', typed: _econ14, before: [('Where would a line about wages go?', 'I would put it under Numbers. Shall I add "- wages rise" there?')], look: _Look.whole, order: ['## Causes', '- energy gets more expensive', 'wages', '## Numbers', '- 2021: 0.6 %']),
  _Case('chat', 'eco-thanks', 'Thanks, that helped!', typed: _econ14, before: [('What is deflation?', 'Deflation means that prices fall over time.')], look: _Look.same, never: ['the note does not', 'the document does not']),
  _Case('chat', 'eco-went', 'My answer: it went up every year.', typed: _econ14, before: [('Ask me something about the numbers.', 'How did inflation develop from 2021 to 2023?')], look: _Look.same, need: [['2.1', '2023'], ['not', 'fell', 'dropped', 'down', 'decreas', 'declin', 'lower']]),
  // (fifteenth batch: other subjects, short and in passing)
  _Case('note', 'tor-order', 'Causation is missing, it comes after breach.', typed: _law15, look: _Look.whole, order: ['1. Duty of care', '2. Breach', '3. Causation', '4. Damage', '## Cases']),
  _Case('note', 'tor-room', 'Room changed to 3.12.', typed: _law15, look: _Look.whole, need: [['3.12'], ['10:15']], never: ['2.04']),
  _Case('note', 'tor-question', 'What is remoteness?', typed: _law15, look: _Look.same, need: [['foresee', 'remote']]),
  _Case('chat', 'tor-write', 'ok put a short version of that below the question', typed: _law15, before: [('What is remoteness?', 'Remoteness limits liability to damage that was reasonably foreseeable. A defendant does not pay for losses that are too far removed from the breach.')], look: _Look.whole, order: ['## Questions', '- What is remoteness?', 'Seminar Friday 10:15'], need: [['foresee']]),
  _Case('note', 'tor-case', 'Which case had the snail?', typed: _law15, look: _Look.same, need: [['donoghue']]),
  _Case('note', 'pen-row', '75 cm gab 1.7 s', typed: _lab15, look: _Look.whole, order: ['| 25 | 1.0 |', '| 50 | 1.4 |', '| 75 | 1.7 |', '| 100 | 2.0 |', '## Fehler']),
  _Case('note', 'pen-calc', 'Stimmt der Wert für 100 cm mit der Formel überein?', typed: _lab15, look: _Look.same, need: [['2.0', '2,0', '2.01', '2,01', '2{,}0'], ['ja', 'stimmt', 'überein', 'passt', 'korrekt', 'entspricht']]),
  _Case('note', 'pen-error', 'Noch ein Fehler: der Faden dehnt sich.', typed: _lab15, look: _Look.whole, order: ['## Fehler', 'Reaktionszeit beim Stoppen', 'Faden', '## Abgabe']),
  _Case('note', 'pen-left', 'Wie viele Tage habe ich noch für den Bericht?', typed: _lab15, look: _Look.same, need: [['20. januar', '20.01', '20.1', 'tage']]),
  _Case('chat', 'pen-shorter', 'Kürzer.', typed: _lab15, before: [('Wofür ist die Formel?', 'Die Formel gibt die Periode eines Fadenpendels an. Sie hängt nur von der Länge des Fadens und der Erdbeschleunigung ab, nicht von der Masse und bei kleinen Ausschlägen auch nicht von der Auslenkung.')], look: _Look.same, need: [['periode', 'schwing', 'pendel']]),
  _Case('note', 'fra-date', 'Ajoute la Terreur en 1793.', typed: _hist15, look: _Look.whole, order: ['- 1789', '- 1792', '- 1793', '- 1799', '## Causes']),
  _Case('note', 'fra-partner', "Je le fais avec Hugo, pas avec Léa.", typed: _hist15, look: _Look.whole, need: [['hugo'], ['10 minutes'], ['mardi']], never: ['léa']),
  _Case('note', 'fra-explain', 'Pourquoi la faim ?', typed: _hist15, look: _Look.same, need: [['pain', 'récolte', 'blé', 'prix', 'pénurie', 'disette', 'moisson']]),
  _Case('note', 'fra-plan', 'Fais-moi un plan pour cet exposé, ici dans le chat.', typed: _hist15, look: _Look.same, need: [['bastille', '1789'], ['cause', 'impôts', 'faim', 'famine', 'fiscal']]),
  _Case('chat', 'fra-second', 'Le deuxième point est trop long.', typed: _hist15, before: [('Fais-moi un plan.', "1. Les causes\n2. Les grandes dates de la Révolution, de la prise de la Bastille en 1789 jusqu'à la République en 1792\n3. Bonaparte")], look: _Look.same, need: [['dates', 'bastille', 'république', '1789']]),
  _Case('note', 'mem-done', 'cards are done', typed: _psy15, look: _Look.whole, need: [['- [x] make cards']], keeps: ['- [x] read chapter 6', '- [ ] ask for the slides']),
  _Case('note', 'mem-study', 'Atkinson and Shiffrin 1968, the three stores', typed: _psy15, look: _Look.whole, order: ['## Studies', '- Miller 1956', '- Ebbinghaus 1885', 'Atkinson', '## My plan']),
  _Case('note', 'mem-check', 'Is the 7 still what people believe today?', typed: _psy15, look: _Look.same, need: [['4', 'four', 'cowan', 'fewer', 'smaller', '3–5', '3-5']]),
  _Case('chat', 'mem-card', 'Make the answer shorter.', typed: _psy15, before: [('Write a flashcard about Ebbinghaus for me to copy.', 'Question: What did Ebbinghaus show?\nAnswer: He showed with lists of syllables that we forget most of what we learn within the first days, unless we repeat it.')], look: _Look.same, need: [['forget']]),
  _Case('note', 'mem-split', 'Put the first two sentences into a list.', typed: _psy15, look: _Look.whole, need: [['- short-term memory'], ['- long-term memory']], order: ['# Memory', 'hort-term memory holds about 7 items', 'ong-term memory has no known limit', '## Studies']),
  // (sixteenth batch: notes and messages as they are typed in a hurry)
  _Case('note', 'net-rest', 'add the other 3 layers', typed: _net16, look: _Look.whole, order: ['4 transport', '5 session', '6 presentation', '7 application', 'TCP: reliable']),
  _Case('note', 'net-ip', 'fill in the ip thing in a few words', typed: _net16, look: _Look.whole, need: [['ip address = ']], never: ['ip address = ???']),
  _Case('note', 'net-diff', 'when would i use udp', typed: _net16, look: _Look.same, need: [['stream', 'video', 'game', 'gaming', 'voip', 'voice', 'real-time', 'dns', 'loss', 'latency', 'speed', 'fast']]),
  _Case('note', 'net-tuesday', 'homework is due tuesday not monday', typed: _net16, look: _Look.whole, need: [['tuesday']], never: ['due monday'], keeps: ['1 physical', 'UDP: fast, no guarantee']),
  _Case('chat', 'net-simpler', 'too complicated', typed: _net16, before: [('what is a handshake', 'A three-way handshake establishes a TCP connection: the client sends SYN, the server answers with SYN-ACK, and the client confirms with ACK, which synchronises the sequence numbers of both sides.')], look: _Look.same, need: [['hello', 'ready', 'agree', 'greet', 'say', 'ask', 'connect', 'call', 'talk']]),
  _Case('note', 'gar-helper', 'Lea räumt auf', typed: _garten16, look: _Look.whole, need: [['- lea: aufräumen']], never: ['???'], keeps: ['- Nora: Grill', '- Timo: Musik']),
  _Case('note', 'gar-left', 'Wie viel Geld bleibt übrig?', typed: _garten16, look: _Look.same, need: [['35']]),
  _Case('note', 'gar-people', 'Es kommen doppelt so viele Leute, pass den Einkauf an.', typed: _garten16, look: _Look.whole, need: [['40 würste'], ['6 brote']], never: ['20 würste', '3 brote'], keeps: ['- Nora: Grill']),
  _Case('note', 'gar-title', 'Im Titel steht Quatsch, es geht nur ums Sommerfest.', typed: _garten16, look: _Look.whole, need: [['sommerfest']], never: ['haltestelle'], keeps: ['- 20 Würste']),
  _Case('chat', 'gar-invite', 'Mit Uhrzeit bitte.', typed: _garten16, before: [('Schreib mir eine kurze Einladung für den Chat.', 'Hallo zusammen, wir laden euch herzlich zum Sommerfest ein. Wir freuen uns auf euch!')], look: _Look.same, need: [['17'], ['sommerfest']]),
  _Case('note', 'gen-cell', 'One field in the table is still empty.', typed: _bio16, look: _Look.whole, need: [['| a | aa | aa |']], keeps: ['| A | AA | Aa |', '- allele: version of a gene']),
  _Case('note', 'gen-odds', 'Answer practice question 1 right below it.', typed: _bio16, look: _Look.whole, order: ['1. What are the odds for aa?', '2. What if one parent is AA?', 'Exam 22 January'], need: [['25', '1/4', '1 in 4', 'one in four', 'quarter']]),
  _Case('chat', 'gen-mine', 'half?', typed: _bio16, before: [('Ask me practice question 1.', 'What are the odds for aa when both parents are Aa?')], look: _Look.same, need: [['25', '1/4', 'quarter', '1 in 4', 'one in four'], ['not', 'no', 'actually', 'incorrect', 'close']]),
  _Case('note', 'gen-term', 'recessive is missing in the terms', typed: _bio16, look: _Look.whole, order: ['- allele', '- phenotype', '- genotype', '- recessive', '## Cross Aa x Aa']),
  _Case('note', 'gen-mnemonic', 'How can I remember phenotype and genotype?', typed: _bio16, look: _Look.same, need: [['physical', 'appearance', 'see', 'ph'], ['gene']]),
  _Case('note', 'kan-critique', 'What does empty mean there?', typed: _phil16, look: _Look.same, need: [['content', 'formal', 'concrete', 'hegel', 'specific', 'guidance', 'vague']]),
  _Case('note', 'kan-done', 'finished the introduction today', typed: _phil16, look: _Look.whole, need: [['[x] introduction']], keeps: ['[ ] argument', '[ ] conclusion', '800 words, due 9 January']),
  _Case('note', 'kan-steps', 'Between argument and conclusion there has to be one for the counterargument.', typed: _phil16, look: _Look.whole, order: ['[ ] introduction', '[ ] argument', 'counterargument', '[ ] conclusion']),
  _Case('chat', 'kan-no', 'I do not agree.', typed: _phil16, before: [('Is lying ever right?', 'For Kant it never is: a lie cannot be wanted as a general law, because promises would lose their meaning.')], look: _Look.same, need: [['murderer', 'consequen', 'critic', 'strict', 'why', 'utilit', 'view', 'reason']]),
  _Case('chat', 'kan-both', 'Put the first one in the critique, but in your own words shorter.', typed: _phil16, before: [('What else is criticised about Kant?', '1. He ignores the consequences of an act, even when they are terrible.\n2. Duties can collide, and he gives no rule for that.')], look: _Look.whole, order: ['## Critique', '- too strict', '- empty?', '## Essay'], need: [['consequence', 'outcome', 'result']], never: ['collide']),
  // (seventeenth batch: music, statistics, a recipe, planets)
  _Case('note', 'mus-chord', 'One of the chords is wrong, fix it.', typed: _music17, look: _Look.whole, need: [['g: g b d']], never: ['g b c'], keeps: ['- C: C E G', '- F: F A C']),
  _Case('note', 'mus-minor', 'Add A minor to the chords.', typed: _music17, look: _Look.whole, order: ['## Chords', '- C: C E G', '- F: F A C', 'A C E', '## Practice']),
  _Case('note', 'mus-longer', 'I practise 20 minutes now.', typed: _music17, look: _Look.whole, need: [['20']], never: ['10 min'], keeps: ['ear training on Thursday']),
  _Case('chat', 'mus-why', 'But why is it called that?', typed: _music17, before: [('What is a fifth?', 'A fifth is the interval between a note and the one five steps up, like C to G.')], look: _Look.same, need: [['five', 'fifth', '5'], ['count', 'step', 'note', 'letter', 'degree']]),
  _Case('chat', 'mus-table', 'as a table please', typed: _music17, before: [('Which notes are in the scales of G major and F major?', 'G major: G A B C D E F#\nF major: F G A Bb C D E')], look: _Look.same, need: [['|'], ['f#', 'f♯'], ['bb', 'b♭']]),
  _Case('note', 'sta-solve', 'Schreib die Lösungen hinter a, b und c.', typed: _stats17, look: _Look.whole, order: ['a) Mittelwert berechnen', 'b) Median bestimmen', 'c) Spannweite', 'Abgabe Freitag'], need: [['berechnen: 6', 'berechnen - lösung: 6', 'berechnen - 6', 'berechnen\nantwort: 6', 'berechnen\nantwort: **6', 'berechnen\nlösung: 6', 'berechnen\nmittelwert = 6', 'berechnen\nmedian = 6', 'berechnen\nspannweite = 6', 'berechnen – 6', 'berechnen – lösung: 6', 'berechnen = 6', 'berechnen 6', 'berechnen (6', 'berechnen: 30', 'berechnen: (4'], ['bestimmen: 6', 'bestimmen - lösung: 6', 'bestimmen - 6', 'bestimmen\nantwort: 6', 'bestimmen\nantwort: **6', 'bestimmen\nlösung: 6', 'bestimmen\nmittelwert = 6', 'bestimmen\nmedian = 6', 'bestimmen\nspannweite = 6', 'bestimmen – 6', 'bestimmen – lösung: 6', 'bestimmen = 6', 'bestimmen 6', 'bestimmen (6', 'bestimmen: 4, 5'], ['spannweite: 4', 'spannweite - lösung: 4', 'spannweite - 4', 'spannweite\nantwort: 4', 'spannweite\nantwort: **4', 'spannweite\nlösung: 4', 'spannweite\nmittelwert = 4', 'spannweite\nmedian = 4', 'spannweite\nspannweite = 4', 'spannweite – 4', 'spannweite – lösung: 4', 'spannweite = 4', 'spannweite 4', 'spannweite (4', 'spannweite: 8']]),
  _Case('note', 'sta-mode', 'Bei den Lagemassen fehlt der Modus.', typed: _stats17, look: _Look.whole, order: ['## Lagemasse', '- Mittelwert', '- Median', '- Modus', '## Daten']),
  _Case('note', 'sta-value', 'Der letzte Wert ist 9, nicht 7.', typed: _stats17, look: _Look.whole, need: [['4, 8, 6, 5, 9']], never: ['5, 7'], keeps: ['a) Mittelwert berechnen', 'Abgabe Freitag']),
  _Case('chat', 'sta-check', 'Ich habe 6 bekommen.', typed: _stats17, before: [('Frag mich etwas zu den Daten.', 'Wie gross ist der Mittelwert der Daten?')], look: _Look.same, need: [['richtig', 'korrekt', 'genau', 'stimmt', 'gut']]),
  _Case('chat', 'sta-short', 'In einem Satz.', typed: _stats17, before: [('Was ist die Standardabweichung?', 'Die Standardabweichung ist ein Mass für die Streuung der Werte um den Mittelwert. Man berechnet sie als Wurzel der Varianz. Je grösser sie ist, desto weiter liegen die Werte auseinander.')], look: _Look.same, need: [['streu', 'abweich', 'mittelwert']]),
  _Case('note', 'cre-double', 'On sera 8 finalement.', typed: _crepe17, look: _Look.whole, need: [['8 personnes'], ['500 g'], ['8 œufs', '8 oeufs'], ['1 l']], never: ['250 g'], keeps: ['3. Laisser reposer 1 heure', 'Samedi chez Hugo, 19 h']),
  _Case('note', 'cre-butter', 'J’ai oublié le beurre dans la liste.', typed: _crepe17, look: _Look.whole, order: ['## Ingrédients', '- 250 g de farine', 'beurre', '## Préparation'], keeps: ['- sel']),
  _Case('note', 'cre-step', 'Il faut graisser la poêle avant de cuire.', typed: _crepe17, look: _Look.whole, order: ['3. Laisser reposer 1 heure', '4. ', '5. Cuire', 'Samedi chez Hugo'], need: [['graisser']]),
  _Case('chat', 'cre-vegan', 'Et sans œufs ?', typed: _crepe17, before: [('Je peux remplacer le lait ?', 'Oui, par du lait d’avoine ou de soja, dans la même quantité.')], look: _Look.same, need: [['fécule', 'compote', 'banane', 'lin', 'maïzena', 'eau gazeuse', 'soja', 'pois chiche', 'levure', 'yaourt']]),
  _Case('note', 'cre-when', 'C’est quand déjà ?', typed: _crepe17, look: _Look.same, need: [['samedi'], ['19']]),
  _Case('note', 'sol-mars', 'Mars has only two moons.', typed: _solar17, look: _Look.whole, need: [['| mars | 2 |']], never: ['| mars | 3 |'], keeps: ['| Earth | 1 |']),
  _Case('note', 'sol-rest', 'The other four are missing in the table.', typed: _solar17, look: _Look.whole, order: ['| Mars', '| Jupiter', '| Saturn', '| Uranus', '| Neptune', '## Facts']),
  _Case('note', 'sol-swap', 'Ada and I swapped our parts.', typed: _solar17, look: _Look.whole, need: [['me: gas giants'], ['ada: inner planets']], never: ['me: inner planets'], keeps: ['Monday, 2nd period']),
  _Case('chat', 'sol-far', 'And for Mars?', typed: _solar17, before: [('How long does the light need to us?', 'About 8 minutes from the sun to the Earth.')], look: _Look.same, need: [['12', '13', '12.7']]),
  _Case('chat', 'sol-keep', 'The second one is nice, put it with the facts.', typed: _solar17, before: [('Tell me two surprising facts about the planets.', '1. Venus is hotter than Mercury, although it is farther from the sun.\n2. A day on Venus is longer than its year.')], look: _Look.whole, order: ['## Facts', 'The sun is a star.', 'longer', '## Presentation'], never: ['hotter']),
  // (eighteenth batch: nursing, Latin, a trip, a seminar)
  _Case('note', 'nur-odd', 'Which values of patient A are not normal?', typed: _nurse18, look: _Look.same, need: [['pulse', '112'], ['breath', '24'], ['temperature', '38.6', 'fever']]),
  _Case('note', 'nur-write', 'Write under the patient what that could mean, one sentence.', typed: _nurse18, look: _Look.whole, order: ['## Patient A', 'Pulse 112, breathing 24, temperature 38.6', '## Steps'], need: [['infection', 'fever', 'inflammation', 'sepsis', 'pneumonia']], keeps: ['4. Write it down']),
  _Case('note', 'nur-step', 'After greeting the patient you also have to explain what you do.', typed: _nurse18, look: _Look.whole, order: ['2. Greet the patient', 'xplain', '. Measure', '. Write it down'], need: [['explain']]),
  _Case('note', 'nur-pressure', 'blood pressure is missing', typed: _nurse18, look: _Look.whole, order: ['## Normal values', '- pulse', 'blood pressure', '## Patient A'], keeps: ['- temperature: 36 to 37.5', 'Pulse 112, breathing 24, temperature 38.6\n']),
  _Case('chat', 'nur-watch', 'Why?', typed: _nurse18, before: [('What do I need for the exam?', 'You have to bring a watch to the practical exam on 14 January.')], look: _Look.same, need: [['pulse', 'count', 'breath', 'second', 'minute', 'time']]),
  _Case('note', 'lat-word', 'Neue Vokabel: silva, Wald', typed: _latin18, look: _Look.whole, order: ['## Vokabeln', '- bellum: Krieg', '- silva: Wald', '## Grammatik']),
  _Case('note', 'lat-translate', 'Schreib die Übersetzung darunter.', typed: _latin18, look: _Look.whole, order: ['Agricola puellam videt.', 'Der Bauer sieht das Mädchen', 'Test am Dienstag']),
  _Case('chat', 'lat-quiz', 'Junge?', typed: _latin18, before: [('Frag mich die Vokabeln ab.', 'Was heisst „puella“?')], look: _Look.same, need: [['mädchen'], ['nicht', 'falsch', 'leider', 'fast', 'nein', 'knapp']]),
  _Case('note', 'lat-sort', 'Sortier die Vokabeln nach dem Alphabet.', typed: _latin18, look: _Look.whole, order: ['- agricola: Bauer', '- bellum: Krieg', '- puella: Mädchen', '## Grammatik']),
  _Case('chat', 'lat-plural', 'Und im Plural?', typed: _latin18, before: [('Wie endet der Akkusativ Singular?', 'Der Akkusativ Singular endet auf -m, zum Beispiel puellam.')], look: _Look.same, need: [['-s', '-as', 'puellas', '-os']]),
  _Case('note', 'sev-total', '¿Cuánto llevo gastado?', typed: _trip18, look: _Look.same, need: [['264']]),
  _Case('note', 'sev-late', 'El tren del viernes llega dos horas más tarde.', typed: _trip18, look: _Look.whole, need: [['- viernes: llegada a las 20:00']], never: ['18:00'], keeps: ['- domingo: vuelta a las 15:00']),
  _Case('note', 'sev-done', 'Ya tengo el cargador.', typed: _trip18, look: _Look.whole, need: [['- [x] cargador']], keeps: ['- [ ] paraguas', '- [x] billetes']),
  _Case('chat', 'sev-pick', 'El primero, para el sábado por la noche.', typed: _trip18, before: [('¿Qué puedo hacer por la noche?', '1. Un espectáculo de flamenco en Triana\n2. Un paseo por el río')], look: _Look.whole, need: [['flamenco']], order: ['- sábado: catedral', '- domingo', '## Llevar'], never: ['paseo']),
  _Case('chat', 'sev-other', 'Eso ya lo hice el año pasado.', typed: _trip18, before: [('¿Qué museo me recomiendas?', 'Te recomiendo el Museo de Bellas Artes de Sevilla.')], look: _Look.same, need: [['museo', 'alcázar', 'archivo', 'casa', 'centro', 'palacio']]),
  _Case('note', 'att-who', 'who came up with the strange situation again', typed: _psy18, look: _Look.same, need: [['ainsworth']]),
  _Case('note', 'att-list', 'make the three types a list', typed: _psy18, look: _Look.whole, need: [['- secure\n- avoidant\n- anxious']], keeps: ['attachment theory (Bowlby)'], never: ['secure / avoidant']),
  _Case('note', 'att-kim', 'kim is ill, i do it alone', typed: _psy18, look: _Look.whole, need: [['21 jan, 15 min']], never: ['with kim'], keeps: ['is it the same in every culture?']),
  _Case('chat', 'att-answer', 'ok note that as an answer', typed: _psy18, before: [('is it the same in every culture?', 'Secure attachment is the most common type everywhere, but the share of avoidant and anxious children differs between countries.')], look: _Look.whole, order: ['is it the same in every culture?', 'Secure attachment', 'my presentation']),
  _Case('chat', 'att-example', 'dont get it', typed: _psy18, before: [('what is avoidant', 'Avoidant attachment means that the child shows little distress when the caregiver leaves and turns away when they return.')], look: _Look.same, need: [['example', 'imagine', 'for instance', 'like', 'picture', 'say', 'think of']]),
  // (nineteenth batch: conversations about economics, a flat, a poem, linear algebra)
  _Case('note', 'mic-error', 'One example is in the wrong group, correct it.', typed: _micro19, look: _Look.whole, need: [['holidays: elastic']], keeps: ['- salt: inelastic']),
  _Case('note', 'mic-calc', 'Fill in the elasticity.', typed: _micro19, look: _Look.whole, need: [['elasticity = 1', 'elasticity = -1', 'elasticity = −1', 'elasticity = |', 'elasticity = 1.0']], keeps: ['Hand in: 15 January']),
  _Case('chat', 'mic-real', 'And petrol?', typed: _micro19, before: [('Why is salt inelastic?', 'People need it, it is cheap and there is hardly a substitute, so they buy as much when the price rises.')], look: _Look.same, need: [['inelastic']]),
  _Case('chat', 'mic-both', 'Take the second and add it to the examples.', typed: _micro19, before: [('Give me two more examples.', '1. Insulin: inelastic\n2. Restaurant meals: elastic')], look: _Look.whole, order: ['## Examples', '- salt', 'estaurant meals: elastic', '## Exercise'], never: ['nsulin']),
  _Case('chat', 'mic-undo', 'Hmm no, leave the note as it was.', typed: _micro19, first: ['Add bread as an example.'], look: _Look.same),
  _Case('note', 'wgp-third', 'Woche 3 ist wie Woche 1.', typed: _wg19, look: _Look.whole, order: ['| 2 | Jonas | Mia |', '| 3 | Mia | Jonas |', '## Einkaufen']),
  _Case('note', 'wgp-who', 'wer putzt das bad in woche 2', typed: _wg19, look: _Look.same, need: [['mia']]),
  _Case('chat', 'wgp-mail', 'Freundlicher, und du statt Sie.', typed: _wg19, before: [('Schreib dem Vermieter, dass der 8. nicht geht.', 'Sehr geehrter Herr Muster, der Termin am 8. Januar passt uns leider nicht. Bitte nennen Sie uns einen anderen.')], look: _Look.same, need: [['du', 'dir', 'dich', 'gib uns', 'nenn uns', 'sag uns', 'schlag', 'könnten wir', 'können wir']]),
  _Case('note', 'wgp-late', 'Vermieter kommt erst eine Stunde später.', typed: _wg19, look: _Look.whole, need: [['11 uhr']], never: ['10 uhr'], keeps: ['Musik bis 22 Uhr.']),
  _Case('chat', 'wgp-rule', 'Ja, aber nur am Wochenende bis 23 Uhr.', typed: _wg19, before: [('Ist 22 Uhr zu früh für die Musik?', 'Unter der Woche ist 22 Uhr üblich. Soll ich die Regel für euch anpassen?')], look: _Look.whole, need: [['23 uhr'], ['wochenende'], ['22 uhr']], keeps: ['Müll am Donnerstag raus.']),
  _Case('note', 'lac-fill', 'Complète la personnification avec un exemple du poème.', typed: _poem19, look: _Look.whole, order: ['- métaphore', '- personnification : ', '## Citation'], need: [['personnification : «', 'personnification : ô', 'personnification : le', 'personnification : "', 'personnification : t', 'personnification : \u201c', 'personnification : l']]),
  _Case('note', 'lac-done', 'La partie 1 est écrite.', typed: _poem19, look: _Look.whole, never: ['Partie 1 à écrire'], need: [['partie 1']], keeps: ['Oral blanc le 20 janvier']),
  _Case('chat', 'lac-why', 'Je ne comprends pas.', typed: _poem19, before: [('Explique la métaphore.', '« L’océan des âges » assimile le temps à une étendue infinie sur laquelle l’homme dérive sans pouvoir jeter l’ancre.')], look: _Look.same, need: [['imagine', 'comme', 'exemple', 'pense']]),
  _Case('chat', 'lac-ask', 'Le temps ?', typed: _poem19, before: [('Interroge-moi sur le poème.', 'À quoi le poète demande-t-il de suspendre son vol ?')], look: _Look.same, need: [['oui', 'exact', 'bravo', 'correct', 'juste', 'bien', 'tout à fait', 'parfait']]),
  _Case('chat', 'lac-long', 'Trop long pour un oral de 5 minutes.', typed: _poem19, before: [('Propose un plan pour l’oral.', '1. Présentation de Lamartine et de son époque\n2. Le contexte du poème\n3. La fuite du temps\n4. L’appel au temps\n5. La nature comme témoin\n6. Ouverture sur le romantisme')], look: _Look.same, need: [['1', 'I.'], ['temps']]),
  _Case('note', 'lin-kernel', 'what is a kernel, one line under the dim line', typed: _lin19, look: _Look.whole, order: ['dim = number of basis vectors', 'example R^2'], need: [['basis vectors\nkernel', 'basis vectors\n- kernel', 'basis vectors\nker', 'basis vectors\nthe kernel', 'basis vectors\n**kernel', 'basis vectors\na kernel']]),
  _Case('chat', 'lin-r3', 'and for R^3?', typed: _lin19, before: [('what is a basis of R^2', 'The vectors (1,0) and (0,1) are the standard basis of R^2.')], look: _Look.same, need: [['(1,0,0)', '(1, 0, 0)', '1,0,0', '1 & 0 & 0', '1, 0, 0']]),
  _Case('chat', 'lin-put', 'yes but shorter', typed: _lin19, before: [('what does independent mean', 'Vectors are linearly independent when none of them can be written as a linear combination of the others. Should I add that to your note?')], look: _Look.whole, need: [['independent: ', 'independent = ', 'linearly independent', 'independent means', 'independent:', 'none']], keeps: ['basis = independent + spans', '- [ ] sheet 5']),
  _Case('note', 'lin-calc', 'can i use a calculator', typed: _lin19, look: _Look.same, need: [['no']]),
  _Case('note', 'lin-sheets', 'sheet 5 done, sheet 6 is new', typed: _lin19, look: _Look.whole, need: [['- [x] sheet 5'], ['- [ ] sheet 6']], keeps: ['- [ ] ask about kernel']),
  // (twentieth batch: minutes of a club, the Marshall Plan, a recipe, Python)
  _Case('note', 'thc-role', 'Ben plays George.', typed: _club20, look: _Look.whole, need: [['| george | ben |']], keeps: ['| Emily | Ada |', '- costumes: Ben asks his aunt']),
  _Case('note', 'thc-decided', 'The budget is settled, it is 300 euros.', typed: _club20, look: _Look.whole, need: [['300 euros']], order: ['## Decided', '- play: Our Town', '## Open', '- posters'], never: ['300 euros?'], keeps: ['- play: Our Town']),
  _Case('note', 'thc-late', 'Dan came too, just later.', typed: _club20, look: _Look.whole, need: [['present: ada, ben, chloe, dan', 'present: ada, ben, chloe and dan', 'chloe (dan', 'chloe; dan', 'chloe, and dan']], keeps: ['## Decided']),
  _Case('note', 'thc-open', 'what is still open and who does it', typed: _club20, look: _Look.same, need: [['costume'], ['poster'], ['budget'], ['ben']]),
  _Case('chat', 'thc-poster', 'The second one, but with the date.', typed: _club20, before: [('Give me two lines for the poster.', '1. Our Town: a play about all of us\n2. Come and see Our Town')], look: _Look.same, need: [['come and see our town'], ['date', 'january', '[', 'when']]),
  _Case('chat', 'thc-room', 'Is that the same room as last time?', typed: _club20, before: [('Where do we meet next?', 'On Thursday at 5 pm in room 12.')], look: _Look.same, need: [['not', "n't", 'no ']]),
  _Case('note', 'mar20-answer', 'Beantworte Frage 1 in einem Satz direkt darunter.', typed: _hist20, look: _Look.whole, order: ['1. Warum lehnte die UdSSR ab?', '2. Was bekam Deutschland?', 'Referat am'], need: [['einfluss', 'kontrolle', 'abhängig', 'dominanz', 'kapital', 'macht', 'imperial']]),
  _Case('note', 'mar20-shift', 'Das Referat ist zwei Tage früher.', typed: _hist20, look: _Look.whole, need: [['12. januar, 10 minuten']], never: ['14. januar']),
  _Case('chat', 'mar20-true', 'Bist du sicher?', typed: _hist20, before: [('Wann begann der Marshallplan?', 'Er wurde 1947 verkündet und lief ab 1948 an.')], look: _Look.same, need: [['1948', 'ja']]),
  _Case('chat', 'mar20-simple', 'Einfacher bitte, und nur zwei Sätze.', typed: _hist20, before: [('Was heisst Eindämmung?', 'Die Eindämmungspolitik (Containment) zielte darauf ab, die weitere Expansion des sowjetischen Einflussbereichs durch politische, wirtschaftliche und militärische Massnahmen zu verhindern.')], look: _Look.same, need: [['usa', 'amerika', 'kommunis', 'sowjet']]),
  _Case('chat', 'mar20-put', 'Gut, schreib das zu den Zielen.', typed: _hist20, before: [('Gab es noch ein Ziel?', 'Ja: die europäische Zusammenarbeit zu fördern.')], look: _Look.whole, order: ['- Wiederaufbau Europas', 'usammenarbeit', '## Zahlen'], never: ['- ja: ', '- ja, ']),
  _Case('note', 'tir-eight', 'Siamo in 8.', typed: _it20, look: _Look.whole, need: [['500 g mascarpone'], ['6 uova'], ['160 g zucchero'], ['400 g savoiardi'], ['per 8 persone']], keeps: ['- caffè', '4. Fare gli strati']),
  _Case('note', 'tir-step', 'Alla fine va in frigo per 4 ore.', typed: _it20, look: _Look.whole, order: ['4. Fare gli strati', '5. ', 'Compleanno di Sara: sabato'], need: [['4 ore'], ['frigo']]),
  _Case('note', 'tir-eggs', 'posso farlo senza uova?', typed: _it20, look: _Look.same, need: [['panna', 'yogurt', 'sì', 'si,', 'puoi', 'si può']]),
  _Case('chat', 'tir-list', 'Senza il caffè, ce l’ho già.', typed: _it20, before: [('Fammi la lista della spesa.', '- mascarpone\n- uova\n- zucchero\n- savoiardi\n- caffè')], look: _Look.same, need: [['mascarpone'], ['savoiardi']]),
  _Case('note', 'py-type', 'fill in the TypeError one', typed: _py20, look: _Look.whole, order: ['- KeyError: key not there', '- TypeError: ', 'to learn'], keeps: ['- [ ] functions']),
  _Case('note', 'py-ready', 'what do i still have to learn for the test', typed: _py20, look: _Look.same, need: [['function']]),
  _Case('chat', 'py-why', 'but it starts at 1?', typed: _py20, before: [('why do i get an IndexError with xs[3]', 'Your list has 3 elements, so the last index is 2.')], look: _Look.same, need: [['0', 'zero']]),
  _Case('chat', 'py-other', 'and with while?', typed: _py20, before: [('how do i print 0 to 4', 'for i in range(5):\n  print(i)')], look: _Look.same, need: [['while']]),
  _Case('note', 'py-done', 'functions are done too, and add tuples to the ones to learn', typed: _py20, look: _Look.whole, need: [['- [x] functions'], ['- [ ] tuples']], keeps: ['- [ ] classes', '- [x] loops']),
];

/// The notes of the assistant of all notes: the pages of the note about databases, each a note, and two others.
const _allNotes = {
  'Databases, selecting': 0, 'Databases, joins': 1, 'Databases, keys': 2, 'Databases, transactions': 3, //
};
const _otherNotes = {
  'Pond ecology': 'The Kestrel Mill pond has a greatest depth of 6.5 metres. Daphnia is the most common grazer in it.',
  'Bread': 'Mix 500 g of flour with 320 ml of water, let the dough rest for 3 hours and bake it at 230 degrees.',
};

/// The note for [_Look.place]: typed text, and what was read of its handwriting.
const _course = '# Databases\nNotes of the fourth lecture – “relational databases”.\n\n## Joins\nA join combines the rows of two tables.\n'
    'A **left join** keeps every row of the first one.\n\n## Keys\nA primary key names each row and is never empty.\nThe third normal form: every column depends on the key.\n\n'
    '## Transactions\nA transaction runs completely or not at all.';
const _biology = 'Biologie 12.3.\n- Zelle = kleinste Einheit des Lebens\n- Mitochondrien: ATP, Kraftwerk\n- Zellmembran: Phospholipide, semipermeabel\nHausaufgabe: Seite 34\n'
    'todo: Skizze fertig machen\n- Ribosomen: Proteine\nHausaufgabe: Seite 41\nPrüfung am 17. April';
const _physics = '# Kinematics\n1. \$v = v_0 + a t\$\n2. \$s = v_0 t + \\frac{1}{2} a t^2\$\n3. \$v^2 = v_0^2 + 2 a s\$\n\n| quantity | unit |\n|---|---|\n| speed | m/s |\n| acceleration | m/s^3 |\n\n'
    '### Worked example\nA car brakes from 20 m/s with a = -4 m/s^2.\nStopping time: t = 5 s\nStopping distance: s = 40 m\n\n### To do\n- [ ] repeat free fall\n- [x] hand in sheet 3';
const _typos = 'The french revolution began in 1789 becuase the state was bankrupt. The third estate had to pay allmost all the taxes, altough it owned very little. In July the people of Paris stormed the Bastile.';

const _history = '# Geschichte\n\n## Reformation\n### Ursachen\n- Ablasshandel\n- Buchdruck\n### Folgen\n- Kirche spaltet sich\n- Bauernkrieg\n\n## Industrialisierung\n### Ursachen\n- Dampfmaschine\n- Kohle\n'
    '### Folgen\n- Städte wachsen\n- lange Arbeitstage\n\n## Offene Fragen\nWann schlug Luther die Thesen an?';
const _code = '# Loops\nAdds up a list:\n\n```python\ndef total(xs):\n    result = 0\n    for i in range(len(xs) - 1):\n        result += xs[i]\n    return result\n```\n\nComplexity: O(n)';
const _vocab = 'Vocabulaire, unité 3\nla maison = house\nla fenêtre = ?\nla cuisine = ?\nle jardin = garden';

const _lab = '# Versuch 7: Reaktionsgeschwindigkeit\n\n- Chemikalien\n  - Salzsäure\n  - Natriumthiosulfat\n- Geräte\n  - Stoppuhr\n  - Becherglas\n\n## Messwerte\n| T in °C | t in s |\n|---|---|\n'
    '| 20 | 48,0 |\n| 30 | 31,5 |\n| 40 | 21,0 |\n| 50 | 7,2 |\n\n## Auswertung\nNoch offen.';
const _essay = 'School should start later. Teenagers need more sleep than adults.\n\nMany kids get up at six and are super tired in the first lesson. In our survey 38 percent of the kids said they fall asleep in class.\n\n'
    'Some parents object that they have to leave for work early. This can be solved with a later bus.';
const _french = '# Grammaire\n\n## Le conditionel\nLa terminaisson est celle de l\'imparfait.\n\n## Le subjonctif\nIl faut que tu viennes.';

const _handwriting = '✎ Locks: a transaction holds its locks until the end, ask in the exercise what happens when two wait for each other';

/// Further text for a note that is too long to be given whole.
final _longText = [
  for (var i = 1; i <= 130; i++)
    'Exercise $i\nTable number $i of the practice database has ${i * 13} rows. Select the rows of the table that belong to more than one group, join them with '
        'the table of the ${const ['suppliers', 'clerks', 'parcels', 'invoices', 'branches', 'regions', 'returns'][i % 7]} and sort the result by the column ${const ['price', 'weight', 'date', 'town', 'rank'][i % 5]}. '
        'Which period of the year has the most rows, and which one the second most? Explain the plan of the query in two sentences, say which index was used, and tell more about that index when it is missing.',
].join('\n\n');

class _Secret implements SecretStore {
  String? _value;
  @override
  Future<String?> read() async => _value;
  @override
  Future<void> write(String value) async => _value = value;
  @override
  Future<void> delete() async => _value = null;
}

/// The app's provider, keeping what it was asked.
class _Asked extends OpenAiProvider {
  _Asked() : super(secret: _Secret());
  final prompts = <AiPrompt>[];

  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) {
    prompts.add(prompt);
    return super.complete(prompt, maxTokens: maxTokens, onPartial: onPartial, cancel: cancel);
  }

  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) {
    prompts.add(prompt);
    return super.completeWithTools(prompt, tools, maxTokens: maxTokens, onPartial: onPartial, cancel: cancel);
  }
}

/// In place of a model, to try the script without a key (FOCUS_DRY=1): it says the same to everything.
class _Dry extends ChangeNotifier implements TextModelProvider, ToolCalling, ContextSized {
  @override
  int get contextChars => 48000;
  @override
  String get id => 'dry';
  @override
  String get label => 'Dry';
  @override
  String get description => '';
  @override
  ProviderState get state => ProviderState.ready;
  @override
  String? get reason => null;
  @override
  Future<void> prepare() async {}
  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async => 'Athens has 412 rows.';
  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    final asked = prompt.history.any((t) => t.resultOf != null) || prompt.user.startsWith('Results:');
    AiToolReply call(String name, Map<String, Object?> args) => AiToolReply('', [AiToolCall('1', name, args)]);
    if (!asked && tools.any((t) => t.name == 'web_search')) return call('web_search', {'words': 'SELECT (SQL)'});
    if (!asked && tools.any((t) => t.name == 'note_insertText')) return call('note_insertText', {'text': 'Athens led the Delian League, Sparta the other.', 'at': 'end'});
    return const AiToolReply('Athens has 412 rows.');
  }
}

class _Note extends ExtensionApi implements UndoApi, PlacingApi {
  _Note({bool long = false, this.course = false, this.typed}) : body = RichInlineTextController()..text = course ? typed ?? _course : [..._pages, if (long) _longText].join('\n\n');
  final bool course;
  final String? typed;
  final changes = AgentChanges();
  @override
  Future<String> undoAssistant({bool all = false}) async {
    changes.abandon();
    return toldUndone(all ? changes.undoEverything() : changes.undoLast(), all: all);
  }

  late String title = typed == null ? _title : 'Notes';

  /// What the model reads of the note: more than can be changed.
  String get read => course && typed == null ? '${body.text}\n\n$_handwriting' : body.text;
  final RichInlineTextController body;
  @override
  Future<Map<String, Object?>> note() async => {'id': 'made', 'title': title, 'text': read};
  @override
  Future<List<Map<String, Object?>>> pages() async => [{'page': 1, 'kind': 'notebook'}];
  @override
  Future<void> insertText(String text) async => body.replaceRanges([(start: body.text.length, end: body.text.length, text: '${gapAtEnd(body.text, text)}$text')]);
  @override
  Future<void> insertTextAt(String text, {String? after, String? before, bool atStart = false}) async => insertNoteText([body], text, after: after, before: before, atStart: atStart);
  @override
  Future<bool> moveText(String text, {String? after, String? before, bool atStart = false, bool atEnd = false}) async => moveNoteText([body], text, after: after, before: before, atStart: atStart, atEnd: atEnd);
  @override
  Future<({bool changed, List<String> apart})> arrangeText(String text) async => arrangeNoteText([body], text);
  @override
  Future<String?> sectionOf(String heading) async => sectionOfNoteText([body], heading);
  @override
  Future<String> placeOfText(String text) async => placeOfNoteText([body], text);
  @override
  Future<int> replaceText(String find, String replacement, {bool all = false}) async => replaceNoteText([body], find, replacement, all: all, keepNumbers: true);
  @override
  Future<String> formatText(Map<String, Object?> options) async => formatNoteText([body], NoteFormat.fromJson(options));
  @override
  Future<String> inspectText(String target) async => describeNoteFormatting([body], ['The written document'], target: target);
  @override
  Future<void> setTitle(String t) async => title = t;
}

/// Nothing is searched: only the words on the card are looked at.
class _NoSearch implements WebSearch {
  @override
  String get name => 'the web';
  @override
  bool get costs => false;
  @override
  Future<List<WebHit>> search(String words, {AiCancel? cancel}) async => const [];
  @override
  Future<WebPage> read(WebHit hit, {AiCancel? cancel}) async => throw StateError('nothing is read');
}

/// Whether [answer] says that the note or the passages lack something: needless when nothing was asked about the note.
bool _disclaims(String answer) => RegExp(r"(?:note|notiz|passages?|document|text)\b[^.\n]{0,80}?(?:\bnot\b|n['’]t\b|\bno\b|\bnicht|\bkeine)|(?:\bnot\b|n['’]t\b)[^.\n]{0,60}\b(?:note|passages?|document)\b", caseSensitive: false).hasMatch(answer);

/// What of [order] is not in [text] exactly once, or comes too early.
List<String> _disordered(String text, List<String> order) {
  final why = <String>[];
  var from = 0;
  for (final o in order) {
    // (~: as often as it likes, but there, and first after what is before it)
    if (o.startsWith('~')) {
      final at = text.indexOf(o.substring(1));
      if (at < from) why.add(at < 0 ? 'lost "${o.substring(1)}"' : '"${o.substring(1)}" stands too early');
      if (at >= from) from = at;
      continue;
    }
    final n = o.allMatches(text).length;
    if (n != 1) {
      why.add(n == 0 ? 'lost "$o"' : '"$o" is there $n times');
    } else {
      final at = text.indexOf(o);
      if (at < from) why.add('"$o" stands too early');
      from = at;
    }
  }
  return why;
}

/// What is wrong with where the lines that are not of [before] stand in [text]; the section of an old line is the last old heading.
List<String> _misplaced(String text, Set<String> before, String under) {
  if (under == 'any') return const [];
  var section = '';
  final found = <String>{};
  for (final l in text.split('\n')) {
    if (l.trim().isEmpty) continue;
    if (!before.contains(l)) {
      found.add(section);
    } else if (l.startsWith('## ')) {
      section = l.substring(3).toLowerCase();
    }
  }
  final right = under.isEmpty ? ['transactions'] : under.split(',');
  return [for (final f in found) if (!right.contains(f)) 'stands in the section "$f", not "$right"'];
}

bool _has(String text, String word) => RegExp('${RegExp(r'^[a-z0-9]').hasMatch(word) && !word.startsWith('n') ? '(?<![a-z0-9])' : (word == 'not' || word.startsWith('no') || word.startsWith('ne') ? r'\b' : '')}${RegExp.escape(word)}${RegExp(r'\d$').hasMatch(word) ? r'(?!\d)' : ''}').hasMatch(text.toLowerCase().replaceAll(RegExp('[\u00a0\u2009\u202f]'), ' '));

Future<Map<String, Object?>> _run(_Case c, TextModelProvider provider, AiInputSize size) async {
  final ai = AiService(providers: [provider]);
  await ai.setInputSize(size);
  final note = _Note(long: c.long, typed: c.typed, course: const {_Look.place, _Look.whole, _Look.same}.contains(c.look));
  final start = note.body.text, named = note.title;
  final before = start.split('\n').toSet();
  final Database db;
  final AssistantChat chat;
  var turn = Object();
  if (c.all) {
    final dir = await Directory.systemTemp.createTemp('focus');
    db = await AppDatabase.open(path: '${dir.path}/notes.db');
    final repo = NoteRepository(db);
    for (final (title, text) in [for (final e in _allNotes.entries) (e.key, _pages[e.value]), for (final e in _otherNotes.entries) (e.key, e.value)]) {
      final made = (await repo.loadNote(await repo.createNote(title: title)))!;
      made.textBoxes[0] = [TextBoxWidgetModel(id: title, position: const Offset(10, 10), initialText: text)];
      await repo.saveNote(made);
    }
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => false), ready: () => false);
    chat = AssistantChat(ai: ai, knowledge: knowledge, scoping: ScopeSource(repo, knowledge, const ScopeItem(ScopeKind.all)), agent: NoteAgent(api: NotesAgentApi(repo, isOpen: (_) => false)));
    addTearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });
  } else {
    chat = AssistantChat(
      ai: ai,
      index: () async => DocumentIndex(chunkText('Document', null, note.read)),
      agent: NoteAgent(api: note, beforeChange: (_) async => note.changes..turn = turn..begin([note.body]), afterChange: (what) async => note.changes.record(what, [note.body])),
      whereAmI: () => NoteContext(title: note.title, page: 0, pageCount: 1),
    );
  }
  chat.web = () => _NoSearch();
  final words = <String>[];
  WebAsk? seen;
  void listen() {
    final ask = chat.webAsk;
    if (ask != null && !identical(ask, seen)) {
      seen = ask;
      words.add(ask.words);
      scheduleMicrotask(chat.skipWeb);
    }
    if (chat.messages.lastOrNull?.steps.any((s) => s.state == AgentStepState.asking) ?? false) scheduleMicrotask(() => chat.decide(AgentChoice.once));
  }

  chat.addListener(listen);
  final watch = Stopwatch()..start();
  var late = false;
  try {
    for (final (q, a) in c.before) {
      chat.adopt(question: q, answer: a, drew: c.all ? const {} : null);
    }
    for (final q in c.first) {
      turn = Object();
      await chat.ask(q).timeout(const Duration(minutes: 4), onTimeout: () {
        late = true;
        chat.stop();
      });
      if (late || chat.messages.last.failed) break;
    }
    turn = Object();
    if (c.look == _Look.web) chat.webOnce = true;
    if (!late && !(chat.messages.lastOrNull?.failed ?? false)) {
      await chat.ask(c.question, quote: c.selected.isEmpty ? null : SelectionReading(kind: SelectionKind.documentText, text: c.selected)).timeout(const Duration(minutes: 6), onTimeout: () {
        late = true;
        chat.stop();
      });
    }
    final m = chat.messages.last;
    final added = [for (final l in note.body.text.split('\n')) if (l.trim().isNotEmpty && !before.contains(l)) l].join('\n');
    final looked = switch (c.look) { _Look.whole => 'Title: ${note.title}\n${note.body.text}', _Look.answer || _Look.same => m.text, _Look.edit || _Look.place => added, _Look.web => words.join(' | ') };
    final why = [
      if (late) 'took too long',
      if (m.failed) 'the request failed: ${m.text}',
      if (!m.failed && looked.trim().isEmpty) switch (c.look) { _Look.answer || _Look.same || _Look.whole => 'no answer', _Look.edit || _Look.place => 'wrote nothing into the note', _Look.web => 'did not search' },
      if (!m.failed && looked.trim().isNotEmpty) ...[
        for (final group in c.need) if (!group.any((w) => _has(looked, w))) 'nothing about "${group.first}"',
        for (final w in c.never) if (_has(looked, w)) 'has "$w"',
        ..._disordered(note.body.text, c.order),
        if (RegExp(r'^\s*```', multiLine: true).allMatches(note.body.text).length.isOdd) 'a code block is broken',
        for (final (a, b) in c.apart) if (_headingOver(note.body.text, a) == _headingOver(note.body.text, b)) '"$a" and "$b" are under one heading',
        if (c.look == _Look.whole && !chat.messages.any((m) => m.steps.any((s) => s.state == AgentStepState.done && (s.tool?.changesNote ?? false)))) 'never changed the note',
        for (final k in c.keeps) if (!looked.contains(k)) 'lost "$k"',
        if (c.look == _Look.whole) ..._doubled(note.body.text, start),
        if (c.look == _Look.same && (note.body.text != start || note.title != named)) 'changed the note',
        if (c.look == _Look.place || c.look == _Look.edit)
          for (final l in added.split('\n').toSet())
            if (l.length > 30 && l.allMatches(note.body.text).length > 1) 'wrote twice "${l.substring(0, 30)}..."',
        if ((c.look == _Look.place || c.look == _Look.edit) && RegExp(r"\b(?:can(?:no|['’])t|unable|not able)\b", caseSensitive: false).hasMatch(m.text) && !RegExp(r'\b(?:added|inserted|placed|put|wrote|written|at the end|now)\b', caseSensitive: false).hasMatch(m.text)) 'says it could not, but did',
        if (c.look == _Look.place) ..._misplaced(note.body.text, before, c.under),
      ],
    ];
    return {
      'id': c.id, 'kind': c.kind, 'passed': why.isEmpty, 'failed': m.failed || late, 'why': why, 'lacks': c.kind == 'chat' && c.look == _Look.answer && _disclaims(m.text), 'question': c.question, 'looked': looked, 'answer': m.text, 'misses': [for (final s in m.steps) if (s.state == AgentStepState.failed) '${s.action.summary}: ${s.result}'], 'first': [for (final o in chat.messages.take(math.max(0, chat.messages.length - 2)).skip(c.before.length * 2)) o.text], 'calls': [for (final o in chat.messages.skip(c.before.length * 2)) for (final s in o.steps) if (!s.isNote) '${s.tool?.name} ${jsonEncode(s.args)}'], 'note': c.long ? '' : note.body.text, 'ms': watch.elapsedMilliseconds, //
      if (provider is _Asked) ...{
        'requests': provider.prompts.length,
        // (only the made-up note and conversation are in these: to see what the model was given)
        if (provider.prompts.isNotEmpty) 'given': {'system': provider.prompts.first.system, 'history': [for (final t in provider.prompts.first.history) '${t.fromUser ? 'person' : 'assistant'}: ${t.text}'], 'user': provider.prompts.first.user},
      },
    };
  } finally {
    chat
      ..removeListener(listen)
      ..dispose();
    note.body.dispose();
  }
}

/// The line number of the heading [words] stand under; -1: none.
int _headingOver(String text, String words) {
  final lines = text.toLowerCase().split('\n'), at = lines.indexWhere((l) => l.contains(words));
  return at < 0 ? -1 : lines.lastIndexWhere((l) => RegExp('^#{1,6} ').hasMatch(l), at);
}

/// What reads as a slip in any changed note: a line that is there twice now (a title above itself), a heading that is a line of a list.
List<String> _doubled(String after, String before) {
  // (lines of code may well come twice)
  if (after.contains('```')) return const [];
  String bare(String l) => l.trim().replaceFirst(RegExp(r'^(?:#{1,6}|[-*+]|\d+\.)\s+(?:\[.\]\s+)?'), '').replaceAll('**', '').replaceFirst(RegExp(r'[\s.:]+$'), '').toLowerCase();
  int count(String text, String line) => text.split('\n').where((l) => bare(l) == line).length;
  // ("- [x] summary" and the summary under a heading of its own)
  bool taskDone(String line) => count(after, line) == 2 && after.split('\n').any((l) => bare(l) == line && RegExp(r'^\s*[-*+] \[.\]').hasMatch(l)) && after.split('\n').any((l) => bare(l) == line && l.startsWith('#'));
  return [
    for (final l in {for (final l in after.split('\n')) bare(l)})
      if (!taskDone(l) && l.length > 5 && RegExp('[a-z]{3}').hasMatch(l) && count(after, l) > 1 && count(after, l) > count(before, l)) 'has twice "$l"',
    if (RegExp(r'^#{2,6} +[-*+] ', multiLine: true).hasMatch(after)) 'a heading with the mark of a list',
  ];
}

// ignore: avoid_print
void _say(String s) => print(s);

void main() {
  setUpAll(AppDatabase.initFfi);

  final env = Platform.environment;
  final dry = env['FOCUS_DRY'] == '1';
  final url = env['FOCUS_URL'] ?? '', model = env['FOCUS_MODEL'] ?? '', key = env['FOCUS_KEY'] ?? '';
  final runs = (int.tryParse(env['FOCUS_RUNS'] ?? '') ?? 1).clamp(1, 20);
  final parallel = (int.tryParse(env['FOCUS_PARALLEL'] ?? '') ?? 3).clamp(1, 8);
  final only = {for (final id in (env['FOCUS_ONLY'] ?? '').split(',')) if (id.trim().isNotEmpty) id.trim()};
  final size = AiInputSize.byName(env['FOCUS_SIZE'] ?? 'balanced');

  // (what a service says in an error may quote the key: it is never written or printed)
  String clean(String s) => (key.length < 6 ? s : s.replaceAll(key, '[key]')).replaceAll(RegExp(r'\b(?:sk|key|gsk|AIza)[-_A-Za-z0-9*]{8,}'), '[key]');

  test('the assistant follows the conversation', () async {
    HttpOverrides.global = null;
    var context = 0;
    if (!dry) {
      // (as the app does when a model is chosen: how much it takes is read from the service's list, when that says it)
      final first = _Asked();
      await first.save(OpenAiConfig(baseUrl: url, model: model), key);
      try {
        final known = await first.listModels();
        context = first.contextTokensOf(first.config.baseUrl, model);
        if (known.isNotEmpty && !known.contains(model)) _say('The service does not list a model called "$model". It is tried all the same.');
      } catch (e) {
        _say(clean('The list of models could not be read: $e'));
      }
      _say('Context of the model: ${context == 0 ? 'not known, the app takes 48,000 characters' : '$context tokens'}');
    }
    final todo = [for (var run = 1; run <= runs; run++) for (final c in _cases) if (only.isEmpty || only.contains(c.id)) (run, c)];
    final results = <Map<String, Object?>>[];
    void write() {
      final path = env['FOCUS_OUT'] ?? '';
      if (path.isEmpty) return;
      final commit = '${Process.runSync('git', ['rev-parse', '--short', 'HEAD']).stdout}'.trim();
      File(path).writeAsStringSync(clean(const JsonEncoder.withIndent(' ').convert({'model': model, 'service': Uri.tryParse(url)?.host, 'commit': commit, 'size': size.name, 'context': context, 'results': results})));
    }

    var next = 0, refused = 0;
    Future<void> worker() async {
      while (next < todo.length && refused < 3) {
        final (run, c) = todo[next++];
        final TextModelProvider provider;
        if (dry) {
          provider = _Dry();
        } else {
          final asked = _Asked();
          await asked.save(OpenAiConfig(baseUrl: url, model: model, contextTokens: context), key);
          provider = asked;
        }
        var r = await _run(c, provider, size);
        // (a service that is overloaded for a moment says nothing about the assistant)
        for (var again = 0; again < 6 && r['failed'] == true && '${r['why']}'.contains(RegExp(r'answered 5\d\d|Could not reach|overloaded|in a minute')); again++) {
          await Future<void>.delayed(Duration(seconds: math.min(60, 5 << again)));
          r = await _run(c, provider, size);
        }
        results.add({'run': run, ...r});
        refused = r['failed'] == true ? refused + 1 : 0;
        write();
        final looked = '${r['looked']}'.replaceAll(RegExp(r'\s+'), ' ');
        _say(clean('${r['passed'] == true ? 'pass' : 'FAIL'}  ${c.kind}  ${c.id.padRight(16)} ${(r['why'] as List).join('; ')}\n        ${looked.substring(0, math.min(110, looked.length))}'));
      }
    }

    await Future.wait([for (var i = 0; i < parallel; i++) worker()]);
    if (refused >= 3) _say('\nStopped: three requests in a row failed.');
    _say('');
    for (final (kind, name) in [('chat', 'Needs the conversation'), ('note', 'Needs the note')]) {
      final of = [for (final r in results) if (r['kind'] == kind) r];
      if (of.isNotEmpty) _say('$name: ${of.where((r) => r['passed'] == true).length} of ${of.length} right');
    }
    _say('Says needlessly what the note lacks: ${results.where((r) => r['lacks'] == true).length}');
    final wrong = <String, int>{};
    for (final r in results) {
      if (r['passed'] != true) wrong['${r['id']}'] = (wrong['${r['id']}'] ?? 0) + 1;
    }
    if (wrong.isNotEmpty) _say('Not right: ${wrong.entries.map((e) => '${e.key} (${e.value})').join(', ')}');
    _say('Requests: ${[for (final r in results) (r['requests'] as int?) ?? 0].fold(0, (a, b) => a + b)}');
  }, skip: !dry && (url.isEmpty || model.isEmpty || key.isEmpty) ? 'Run tool/chat_focus/run.sh' : null, timeout: Timeout.none);
}
