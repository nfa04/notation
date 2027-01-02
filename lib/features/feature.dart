import 'package:material_symbols_icons/symbols.dart';
import 'dart:convert';

import 'package:flutter/widgets.dart';

/// The groups the tools are listed in.
enum FeatureGroup {
  writing('Writing and drawing'),
  creative('Creative tools'),
  maths('Maths'),
  reading('Reading and looking things up'),
  note('Note buttons'),
  ai('Assistant'),
  organising('Organising and sharing');

  final String title;
  const FeatureGroup(this.title);
}

/// A tool of the app that can be switched on or off. What is not listed here is always there: the pen, the eraser,
/// text boxes, the written document, folders, the dashboard and the settings.
enum Feature {
  highlighter(FeatureGroup.writing, 'Highlighter', 'A see-through marker for the drawing bar.', Symbols.border_color),
  roller(FeatureGroup.writing, 'Roller pen', 'A paint roller for the drawing bar: a wide band with streaks.', Symbols.format_paint),
  shapes(FeatureGroup.writing, 'Shapes', 'Lines, arrows, rectangles and ellipses drawn with the pen. Lines drawn nearly straight are straightened, and drawings very close to a rectangle, ellipse, triangle or diamond become that shape (straightening has its own switch in the drawing bar and the settings).', Symbols.crop_square),
  lasso(FeatureGroup.writing, 'Lasso', 'Select, move, copy and delete drawings, text boxes and pictures by drawing around them.', Symbols.gesture),
  images(FeatureGroup.writing, 'Pictures', 'Put pictures on a page.', Symbols.add_photo_alternate),
  themeImages(FeatureGroup.writing, 'Theme images', 'A picture at the top of a note, a folder or a day of the calendar.', Symbols.wallpaper),
  spelling(FeatureGroup.writing, 'Spell checking', 'Underlines misspelled words in text boxes, the written document and (once read) handwriting, with suggestions. Needs a dictionary from the settings.', Symbols.spellcheck),
  tables(FeatureGroup.writing, 'Tables', 'Tables in text boxes and in the written document.', Symbols.table_chart),
  diagrams(FeatureGroup.writing, 'Mind maps and diagrams', 'Turn an outline into a mind map, lines like "Start -> Check -> Done" into a flowchart, or (advanced) a state diagram, a tree or a graph, on the page.', Symbols.account_tree),

  brushes(FeatureGroup.creative, 'More brushes', 'Pencil, fountain pen, calligraphy nib, marker, charcoal, airbrush and watercolour for the drawing bar.', Symbols.brush),
  guides(FeatureGroup.creative, 'Guides and rulers', 'Overlays for composition (thirds, golden ratio, grid) and perspective, and a ruler or set square that the lines you draw along it follow.', Symbols.straighten),
    ideas(FeatureGroup.creative, 'Ideas from the assistant', 'Ask the assistant for a colour palette for a mood or subject, or for ideas to start from: a drawing, a character, a story, a song, a design. Needs the assistant.', Symbols.lightbulb_outline),
  pathText(FeatureGroup.creative, 'Text on lines and shapes', 'Write words along a line, a curve or round a shape, or inside a shape. The text belongs to the drawing and goes where it goes.', Symbols.text_rotation_angleup),
  exportImages(FeatureGroup.creative, 'Export as pictures', 'Save the pages of a note as pictures (PNG) in a size for the web, a screen, print, a post, a slide or a story, with the background left out if you like.', Symbols.image),
  stamps(FeatureGroup.creative, 'Stamp library', 'Keep drawings (a symbol, a logo, a flourish) as stamps and put them on any page again.', Symbols.approval),
  arrange(FeatureGroup.creative, 'Align, distribute and group', 'Line up several selected drawings, text boxes and pictures along an edge or their middle, space them evenly, or group them so that they are selected, moved and copied together. Lines show where what you move lines up with the others on the page (hold Alt to move freely).', Symbols.align_horizontal_left),
  pictureEdit(FeatureGroup.creative, 'Picture editing', 'Crop, turn, adjust the colours of, filter, and take the background out of a picture on a page.', Symbols.tune),
  layers(FeatureGroup.creative, 'Layers', 'Draw on layers that can be hidden, locked, reordered and made see-through, and move drawings between them.', Symbols.layers),
  symmetry(FeatureGroup.creative, 'Symmetry drawing', 'Draw with a mirror or around a centre: what you draw is repeated on the other side or in turns (mandalas, patterns).', Symbols.flip),
  colorPicker(FeatureGroup.creative, 'Eyedropper', 'Pick a colour from anything on the page (a drawing, a picture, a PDF) for the pen: tap the button or press I, then touch the colour.', Symbols.colorize),
  freeTransform(FeatureGroup.creative, 'Free transform', 'Bend selected drawings: distort them by the corners, give them perspective, skew them, turn them by any angle or warp them with a net. The whole change is one step to take back.', Symbols.transform),
  fillBucket(FeatureGroup.creative, 'Fill bucket', 'Fill a closed area of a drawing with the pen colour by touching it: the area is found from the lines round it, and small gaps in them can be closed. The fill is a shape under the lines, so it can be recolored or moved later.', Symbols.format_color_fill),
  neaten(FeatureGroup.writing, 'Neaten handwriting', 'Select handwriting and neaten it: the lines are turned level, the words put on one baseline and their size and spacing evened out. The change is one step to take back.', Symbols.format_align_center),
  studyTape(FeatureGroup.writing, 'Study tape', 'Cover an answer with a strip of tape (drag it on the page, or tape over the selection) and tap the tape to peel it back and read it. Hide or show all the tape of a page, and make cards of the taped parts. The tape stays out of exports unless you include it.', Symbols.layers_clear),
  vocabulary(FeatureGroup.writing, 'Vocabulary lists', 'A page with two columns, the word and its meaning, and one action that makes two-way flashcards of the rows. Cards of a list can be answered by typing.', Symbols.translate),
  insertSpace(FeatureGroup.writing, 'Insert space', 'Press on a page at a height and drag down to push everything below it down, or up to take the space out again. Drawings, text boxes, pictures and shapes below the line move together, live, and letting go is one step to take back.', Symbols.expand),
  stabiliser(FeatureGroup.creative, 'Line stabiliser', 'Smooths a shaky hand: the line follows the pen with a little delay, for clean lettering and line art.', Symbols.timeline),

  solve(FeatureGroup.maths, 'Calculate and solve', 'Calculate, solve, differentiate and integrate in text.', Symbols.functions),
  plots(FeatureGroup.maths, 'Plots', 'Graphs of functions, and empty plots to draw into.', Symbols.auto_graph),
  checkMaths(FeatureGroup.maths, 'Handwritten maths', 'Marks the maths you write as right or wrong, line by line, a moment after you wrote it, gives the result of a line that ends with =, and turns a handwritten formula into LaTeX. Needs the formula model from the settings.', Symbols.rule),

  pdf(FeatureGroup.reading, 'PDF', 'Import a PDF to write on, and export a note as a PDF.', Symbols.picture_as_pdf),
  citations(FeatureGroup.reading, 'Citations', 'Keep the papers and books you read, quote them in a note with [@key] and have the sources listed in the style you need (APA, MLA, Chicago, Harvard, IEEE).', Symbols.format_quote),
  lookup(FeatureGroup.reading, 'Look things up', 'Search the web, Wikipedia and translate from selected text, with the page beside the note.', Symbols.travel_explore),

  favorites(FeatureGroup.note, 'Favourites', 'A star on a note, to find it again quickly.', Symbols.star_outline_rounded),
  lock(FeatureGroup.note, 'Lock', 'Lock a note, so that it asks for the code before it opens.', Symbols.lock_outline),
  reminders(FeatureGroup.note, 'Reminders', 'Be reminded about a note at a time you choose.', Symbols.add_alert),
  echoes(FeatureGroup.note, 'Notes that say the same', 'While you write, a small note names the other notes that have facts about the same things (from the facts of the graph view), to open them.', Symbols.hub),
  outline(FeatureGroup.note, 'Outline and bookmarks', 'The outline of a note, bookmarks on its pages and the links to other notes.', Symbols.format_list_bulleted),
  present(FeatureGroup.note, 'Play pages', 'Show the pages of a note full screen, like slides, or play them round and round like an animation, at a speed you choose; while drawing, the pages before and after can show through faintly (onion skin).', Symbols.slideshow),
  audio(FeatureGroup.note, 'Sound', 'Keep sounds with a note and play them, record while you write, write down what is said (dictation needs the speech model from the settings) and have a note read aloud (needs a voice from the settings).', Symbols.headphones),
  translate(FeatureGroup.note, 'Translate a note', 'Translate the whole note into another language with the assistant.', Symbols.translate),

  handwriting(FeatureGroup.ai, 'Handwriting to text', 'Turn handwriting into text (needs the model from the settings).', Symbols.text_snippet),
  assistant(FeatureGroup.ai, 'Assistant', 'Ask questions about a document and have it summarised.', Symbols.auto_awesome),
  coach(FeatureGroup.ai, 'Coach mode', 'A teacher beside your pages: it lights up what matters, explains it, answers your questions, checks that you understood and quizzes you at the end.', Symbols.co_present),
  flashcards(FeatureGroup.ai, 'Flashcards', 'Learn flashcards in the learning hub: your maths mistakes, decks from Anki, and cards the assistant makes from a document (that part needs the assistant).', Symbols.style),

  calendar(FeatureGroup.organising, 'Calendar and tasks', 'The calendar, the week view, tasks and syncing them.', Symbols.calendar_month),
  automations(FeatureGroup.organising, 'Automations', 'Rules that sort, title and file notes by themselves.', Symbols.bolt),
  history(FeatureGroup.organising, 'History', 'Earlier versions of a note, to compare and go back to.', Symbols.history),
  live(FeatureGroup.organising, 'Working together', 'Live sessions and shared copies of notes with other people.', Symbols.group),
  noteFiles(FeatureGroup.organising, 'Note files', 'Save a note as a Notation file (.notation) and open one.', Symbols.save_alt_rounded);

  final FeatureGroup group;
  final String title;
  final String description;
  final IconData icon;

  const Feature(this.group, this.title, this.description, this.icon);

  /// The tools that were merged into another: the old id and the tool it is part of now. (A list saved with an old id has the merged
  /// tool on if any of its parts was.)
  static const _alias = {'straighten': shapes, 'alignLines': arrange, 'mathInk': checkMaths, 'dictate': audio, 'readAloud': audio, 'flipbook': present};

  /// Whether [id] is the id of a tool that no longer exists on its own.
  static bool isMerged(String id) => _alias.containsKey(id);

  /// The tool [id] names (the one a merged tool is part of now), null for one this version does not know.
  static Feature? byId(String id) => values.where((f) => f.name == id).firstOrNull ?? _alias[id];
}

/// What a person uses the app for, which decides what is switched on to begin with.
enum UseArea {
  everyday('Everyday notes and meetings', 'Lists, meeting notes, to-dos and things to remember.', Symbols.edit_note),
  maths('Mathematics and physics', 'Formulas, proofs, problem sheets and graphs.', Symbols.functions),
  sciences('Chemistry, biology and medicine', 'Diagrams, tables, lab notes and a lot to learn by heart.', Symbols.biotech),
  computing('Computer science and engineering', 'Diagrams, tables, specifications and code.', Symbols.terminal),
  humanities('Philosophy, history and literature', 'Reading texts closely, quoting and arguing in writing.', Symbols.menu_book),
  languages('Languages', 'Vocabulary, grammar and texts in more than one language.', Symbols.translate),
  society('Law, business, economics and social sciences', 'Cases, tables, readings and deadlines.', Symbols.balance),
  arts('Art and design', 'Sketches, pictures and layouts.', Symbols.palette),
  together('Working with others', 'Sharing notes and writing them together.', Symbols.groups);

  final String title;
  final String description;
  final IconData icon;

  const UseArea(this.title, this.description, this.icon);

  /// A short name, for a toolbar profile.
  String get shortTitle => switch (this) {
        UseArea.everyday => 'Everyday',
        UseArea.maths => 'Maths',
        UseArea.sciences => 'Sciences',
        UseArea.computing => 'Computing',
        UseArea.humanities => 'Humanities',
        UseArea.languages => 'Languages',
        UseArea.society => 'Society',
        UseArea.arts => 'Art and design',
        UseArea.together => 'Together',
      };

  /// Which way of working this use is: uses of one kind share most of their tools and are often at hand together (maths and the
  /// sciences), uses of different kinds are seldom (maths and art). Working with others and everyday notes are no way of working
  /// of their own (they go with any): -1.
  int get _kind => switch (this) {
        UseArea.maths || UseArea.sciences || UseArea.computing => 0,
        UseArea.humanities || UseArea.languages || UseArea.society => 1,
        UseArea.arts => 2,
        UseArea.together || UseArea.everyday => -1,
      };

  /// Whether this use goes with every other (its tools are in each toolbar profile, and it gets none of its own).
  bool get general => _kind < 0;

  /// Whether [areas] are of different kinds (maths and art), so that a person may well use them one at a time: the uses to
  /// offer a toolbar profile each for.
  static bool unrelated(Iterable<UseArea> areas) => {for (final a in areas) a._kind}.where((k) => k >= 0).length >= 2;

  /// The tools this use adds to the ones everybody gets ([FeaturePresets.basics]).
  Set<Feature> get features => switch (this) {
        UseArea.maths => {Feature.solve, Feature.plots, Feature.checkMaths, Feature.handwriting, Feature.tables, Feature.shapes},
        UseArea.sciences => {Feature.studyTape, Feature.diagrams, Feature.tables, Feature.citations, Feature.shapes, Feature.flashcards, Feature.coach, Feature.assistant, Feature.handwriting, Feature.plots, Feature.solve, Feature.echoes, Feature.present},
        UseArea.computing => {Feature.diagrams, Feature.tables, Feature.shapes, Feature.automations, Feature.lookup, Feature.assistant, Feature.noteFiles},
        UseArea.humanities => {Feature.studyTape, Feature.diagrams, Feature.citations, Feature.lookup, Feature.assistant, Feature.flashcards, Feature.coach, Feature.themeImages, Feature.handwriting, Feature.neaten, Feature.audio, Feature.outline, Feature.echoes},
        UseArea.languages => {Feature.vocabulary, Feature.studyTape, Feature.lookup, Feature.flashcards, Feature.coach, Feature.assistant, Feature.handwriting, Feature.neaten, Feature.translate, Feature.audio},
        UseArea.society => {Feature.studyTape, Feature.diagrams, Feature.tables, Feature.citations, Feature.lookup, Feature.assistant, Feature.flashcards, Feature.coach, Feature.automations, Feature.present, Feature.outline},
        UseArea.arts => {Feature.diagrams, Feature.shapes, Feature.themeImages, Feature.handwriting, Feature.neaten, Feature.brushes, Feature.symmetry, Feature.stabiliser, Feature.layers, Feature.pictureEdit, Feature.guides, Feature.arrange, Feature.stamps, Feature.ideas, Feature.exportImages, Feature.pathText, Feature.colorPicker, Feature.fillBucket, Feature.freeTransform, Feature.insertSpace, Feature.roller, Feature.present},
        UseArea.together => {Feature.live, Feature.history, Feature.noteFiles, Feature.present},
        UseArea.everyday => {Feature.shapes, Feature.tables, Feature.handwriting, Feature.audio, Feature.lock, Feature.outline, Feature.noteFiles},
      };
}

/// Ready-made sets of tools.
class FeaturePresets {
  /// What everybody gets, whatever they use the app for: what a notebook with a pen, a highlighter, pictures and PDFs needs, and
  /// the reminders, the calendar and the history that keep what is written safe and in time. Tools that are used now and then
  /// (lock, presenting, sounds, translation, dictation, reading aloud, the outline, the roller pen, note files) are a switch away.
  /// Working together is among them: a device without it takes no part in the live
  /// sessions of the person's own devices (its editor does not register), whatever the others do.
  static const basics = {Feature.live, Feature.favorites, Feature.reminders, Feature.highlighter, Feature.lasso, Feature.insertSpace, Feature.images, Feature.pdf, Feature.spelling, Feature.history, Feature.calendar};

  /// Only what a notebook with a pen needs.
  static const minimal = <Feature>{Feature.pdf};

  /// Every tool.
  static Set<Feature> get everything => {...Feature.values};

  /// The tools for a person who uses the app for [areas]: the basics and what each use adds. No uses: the basics.
  static Set<Feature> forAreas(Iterable<UseArea> areas) => {...basics, for (final a in areas) ...a.features};
}

/// Which tools are on. Without anything saved, every one is (the app as it always was).
class FeatureSettings extends ChangeNotifier {
  static const enabledKey = 'features_enabled';
  static const areasKey = 'features_areas';
  static const knownKey = 'features_known';

  /// The setting that says whether lines and shapes drawn with the pen are straightened ('0': not; the button of the drawing bar).
  static const straightenSetting = 'straighten_lines';

  /// The tools that came after the lists of tools were first saved. A list saved without a record of what it knew leaves these on
  /// (a new tool is there for a person who never chose against it).
  static const _added = {Feature.citations, Feature.diagrams, Feature.brushes, Feature.symmetry, Feature.stabiliser, Feature.layers, Feature.pictureEdit, Feature.guides, Feature.arrange, Feature.stamps, Feature.ideas, Feature.exportImages, Feature.favorites, Feature.lock, Feature.reminders, Feature.outline, Feature.echoes, Feature.present, Feature.audio, Feature.translate, Feature.colorPicker, Feature.fillBucket, Feature.freeTransform, Feature.insertSpace, Feature.neaten};

  /// Tools that belong to one use and are not switched on for everybody when they come after a list was saved (a person who chose
  /// other uses does not get them; one who has every tool does).
  static const _ofUse = {Feature.vocabulary: UseArea.languages};

  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;

  FeatureSettings(this._read, this._write);

  Set<Feature> _enabled = FeaturePresets.everything;
  Set<UseArea> _areas = {};

  /// The tools that are on.
  Set<Feature> get enabled => Set.unmodifiable(_enabled);

  /// Whether the chemistry pack (chemical equations checked for atoms and charge, molar masses) is on: only for someone who chose the
  /// sciences. Nobody else gets it, whatever tools are on.
  bool get chemistry => _areas.contains(UseArea.sciences);

  /// The uses the person chose in the intro (empty if they picked "everything", or never chose).
  Set<UseArea> get areas => Set.unmodifiable(_areas);

  /// Whether a list of tools was ever saved (chosen in the intro or the settings); false: every tool is on because nobody chose.
  bool get chosen => _chosen;
  bool _chosen = false;

  /// Whether this tool is on. (Flashcards are on without the assistant: cards from Anki and from maths mistakes are reviewed
  /// without AI; only making cards from a note needs the assistant, and is offered only where it is.)
  bool on(Feature f) => _enabled.contains(f);

  /// Whether every tool is on.
  bool get allOn => _enabled.length == Feature.values.length;

  Future<void> load() async {
    final text = await _read(enabledKey);
    _chosen = text != null;
    // a list saved by a version with tools that are merged now: written again without their old ids
    var migrate = false;
    if (text != null) {
      try {
        final ids = [for (final id in jsonDecode(text) as List) id as String];
        _enabled = {for (final id in ids) ?Feature.byId(id)};
        // tools the saved list did not know of are on
        final known = await _read(knownKey);
        final knownIds = known == null ? null : [for (final id in jsonDecode(known) as List) id as String];
        final knew = knownIds == null ? {for (final f in Feature.values) if (!_added.contains(f)) f} : {for (final id in knownIds) ?Feature.byId(id)};
        final saved = await _read(areasKey);
        final chosen = {for (final id in (saved == null ? const [] : jsonDecode(saved) as List)) ...UseArea.values.where((a) => a.name == id)};
        // (a tool of one use is not added for a person who chose others; a list that has every tool the app knew has it)
        final everything = Feature.values.where((f) => knew.contains(f)).every(_enabled.contains);
        _enabled = {for (final f in _enabled) f, for (final f in Feature.values) if (!knew.contains(f) && (!_ofUse.containsKey(f) || everything || chosen.contains(_ofUse[f]))) f};
        // straightening was a tool of its own: Shapes on and Straight lines off keeps straightening off, with the setting that says so
        final hadStraighten = knownIds == null || knownIds.contains('straighten');
        if (hadStraighten && ids.contains('shapes') && !ids.contains('straighten')) {
          await _write(straightenSetting, '0');
          migrate = true;
        }
        migrate = migrate || ids.any(Feature.isMerged) || (knownIds?.any(Feature.isMerged) ?? false);
      } catch (_) {
        _enabled = FeaturePresets.everything;
        migrate = false;
      }
    }
    final areas = await _read(areasKey);
    if (areas != null) {
      try {
        _areas = {for (final id in jsonDecode(areas) as List) ...UseArea.values.where((a) => a.name == id)};
      } catch (_) {
        _areas = {};
      }
    }
    if (migrate) await _save();
    notifyListeners();
  }

  Future<void> _save() async {
    _chosen = true;
    await _write(enabledKey, jsonEncode([for (final f in Feature.values) if (_enabled.contains(f)) f.name]));
    await _write(areasKey, jsonEncode([for (final a in UseArea.values) if (_areas.contains(a)) a.name]));
    await _write(knownKey, jsonEncode([for (final f in Feature.values) f.name]));
  }

  /// Switches one tool on or off.
  Future<void> set(Feature f, bool value) async {
    if (value == _enabled.contains(f)) return;
    _enabled = {..._enabled};
    value ? _enabled.add(f) : _enabled.remove(f);
    await _save();
    notifyListeners();
  }

  /// Switches on exactly [features], remembering that they came from [areas] (none for a preset that is not made of uses).
  Future<void> apply(Set<Feature> features, {Set<UseArea> areas = const {}}) async {
    _enabled = {...features};
    _areas = {...areas};
    await _save();
    notifyListeners();
  }

  /// Every tool on.
  Future<void> showAll() => apply(FeaturePresets.everything);
}

/// The tools that are on, for the widgets below it (null: all of them).
class FeatureScope extends InheritedWidget {
  final FeatureSettings? features;

  const FeatureScope({super.key, required this.features, required super.child});

  static FeatureSettings? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<FeatureScope>()?.features;

  @override
  bool updateShouldNotify(FeatureScope old) => !identical(old.features, features);
}
