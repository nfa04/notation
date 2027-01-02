import 'dart:convert';
import 'dart:typed_data';
import '../core/content_text.dart';
import 'ink_look.dart';
import 'note_pdfs.dart';
import '../models/canvas_models.dart';
import '../models/image_item.dart';
import '../models/layers.dart';
import '../models/page_background.dart';
import '../models/page_format.dart';
import '../models/pdf_models.dart';
import '../models/rich_text.dart';

export 'ink_look.dart';

/// Whether a title says nothing: empty, or the English "Untitled Note" that notes were given before (stored, so it is not
/// translated: it is shown as "Untitled" in the language of the app).
bool isUntitled(String title) {
  final t = title.trim();
  return t.isEmpty || t == 'Untitled Note';
}

/// Row of the dashboard list.
class NoteSummary {
  final String id;
  final String title;
  final DateTime updatedAt;
  final bool isPdf;
  final String? folderId;

  /// Path of the note's banner image, if any.
  final String? themeImage;

  /// Starred by the person.
  final bool favorite;

  /// 0 not locked, 1 locked with a passcode, 2 encrypted (see `NoteLockService`).
  final int lockMode;

  /// When the note was made (null: not read; then [createdAt] is the time of the last change).
  final DateTime? created;

  DateTime get createdAt => created ?? updatedAt;

  bool get locked => lockMode != 0;

  /// What the lists call the note: its title, or that it is locked (a locked note shows nothing of itself).
  String get shownTitle => locked ? contentTr('Locked note') : (isUntitled(title) ? contentTr('Untitled') : title);

  const NoteSummary({
    required this.id,
    required this.title,
    required this.updatedAt,
    required this.isPdf,
    this.folderId,
    this.themeImage,
    this.favorite = false,
    this.lockMode = 0,
    this.created,
  });
}

/// A passage of a note, with the vector that tells what it is about (null when no model was there to read it).
class StoredChunk {
  final int? page;
  final String label;
  final String text;
  final Float32List? vector;

  /// Its words as the search holds them (see `PassageTerms` in the app); null: not worked out yet.
  final Uint8List? terms;

  /// For something that was said: the recording and the moment (in ms) it begins at.
  final String audioId;
  final int? at;
  const StoredChunk(this.page, this.label, this.text, this.vector, {this.terms, this.audioId = '', this.at});
}

/// A place that something made (a kept answer, a summary, a card, a quiz question) rests on: a note, the page in it (from 0; null: the note
/// as a whole) and what on the page: the ids of the strokes, comma-separated, or the id of a block (empty: the page). Stroke ids only, never
/// a hash of the strokes: a hash of this kind differs from run to run.
class CitedPlace {
  final String noteId;
  final int? page;
  final String anchor;
  const CitedPlace(this.noteId, {this.page, this.anchor = ''});

  List<String> get strokeIds => anchor.isEmpty || anchor.startsWith(_moment) ? const [] : anchor.split(',');

  static const _moment = 't:';

  /// The anchor of a moment of a recording of the note: what rests on something that was said cites the moment, not strokes.
  static String momentAnchor(String audioId, int ms) => '$_moment$audioId:$ms';

  /// The recording and the moment (in ms from its start) this place is, or null when it is no moment.
  ({String audioId, int ms})? get moment {
    if (!anchor.startsWith(_moment)) return null;
    final colon = anchor.lastIndexOf(':');
    if (colon <= _moment.length) return null;
    final ms = int.tryParse(anchor.substring(colon + 1));
    return ms == null || ms < 0 ? null : (audioId: anchor.substring(_moment.length, colon), ms: ms);
  }

  Map<String, Object?> toJson() => {'n': noteId, if (page != null) 'p': page, if (anchor.isNotEmpty) 'a': anchor};

  /// The places in [json], a list of [toJson]; anything else in it is left out.
  static List<CitedPlace> listFrom(Object? json) => [
        if (json is List)
          for (final j in json)
            if (j is Map && j['n'] is String && (j['n'] as String).isNotEmpty)
              CitedPlace(j['n'] as String, page: j['p'] is int && (j['p'] as int) >= 0 ? j['p'] as int : null, anchor: j['a'] is String ? j['a'] as String : ''),
      ];

  @override
  bool operator ==(Object other) => other is CitedPlace && other.noteId == noteId && other.page == page && other.anchor == anchor;

  @override
  int get hashCode => Object.hash(noteId, page, anchor);
}

/// Something the AI made of a note, kept with it: [kind] says what ('summary', 'presentation', ...), [key] tells apart several of a kind.
class NoteAiRow {
  final String noteId;
  final String kind;
  final String key;
  final String content;

  /// A hash of the text of the note when this was made; differs from the note's now when the note has changed since.
  final int sourceHash;
  final String model;
  final DateTime createdAt;

  /// The places it rests on (see [CitedPlace]); they travel with it.
  final List<CitedPlace> cites;

  const NoteAiRow({required this.noteId, required this.kind, this.key = '', required this.content, this.sourceHash = 0, this.model = '', required this.createdAt, this.cites = const []});

  /// The [model] of a text the person wrote from nothing, and the start of the [model] of one made by the AI and changed by hand.
  static const handModel = 'hand', editedPrefix = 'edited:';

  /// Written or changed by the person: making it again asks first.
  bool get byHand => model == handModel || model.startsWith(editedPrefix);

  /// The [kind] of the record of a text the assistant put into the note (where it came from, see `lib/ai/origin.dart`); it is no item
  /// of its own and is shown nowhere but at its text.
  static const originKind = 'origin';

  /// What only the person can bring back if it is lost: written or changed by hand, an answer they kept ('saved'), or the record of
  /// where a text of the note came from.
  bool get userMade => byHand || kind == 'saved' || kind == originKind;
}

/// A fact taken from a note, for the graph view.
class StoredFact {
  final int? id;
  final String noteId;
  final int? page;
  final String title;
  final String tag;
  final String sentence;
  final List<String> keywords;
  final Float32List? vector;
  const StoredFact({this.id, required this.noteId, this.page, required this.title, this.tag = 'Fact', required this.sentence, this.keywords = const [], this.vector});
}

/// A note in the trash.
class TrashedNote {
  final String id;
  final String title;
  final DateTime deletedAt;
  final bool isPdf;
  final int lockMode;
  const TrashedNote({required this.id, required this.title, required this.deletedAt, required this.isPdf, this.lockMode = 0});
  String get shownTitle => lockMode != 0 ? contentTr('Locked note') : (isUntitled(title) ? contentTr('Untitled') : title);
}

/// A template the person saved.
class SavedTemplate {
  final String id;
  final String name;
  final DateTime created;
  const SavedTemplate(this.id, this.name, this.created);
}

/// A folder with the number of notes directly inside it.
class FolderEntry {
  final String id;
  final String? parentId;
  final String name;
  final int noteCount;

  /// Path of the banner image shown at the top of the folder, if any.
  final String? themeImage;

  const FolderEntry({
    required this.id,
    required this.parentId,
    required this.name,
    required this.noteCount,
    this.themeImage,
  });
}

/// Everything stored for one note, in the editor's own model types.
class NoteData {
  final String id;
  String title;
  PageBackground background;
  PageFormat pageFormat;
  String? themeImage;

  /// Banner of the note's folder, shown while the note has none (not saved).
  String? folderThemeImage;

  /// How the note was locked when it was read: 0 not, 1 with a passcode, 2 encrypted (not saved: a lock is set and taken off by
  /// `NoteLockService` alone).
  final int lockMode;
  bool landscape;
  double marginLeft;
  double marginRight;
  double marginTop;
  double marginBottom;
  String documentText;
  List<TextSpanAttribute> documentSpans;

  String? pdfName;
  String? pdfPath;
  String? pdfSha256;
  int? pdfPageCount;

  /// A note with several PDFs: the files and the page of which each page is (see [NotePdfs]). Null for a note with one PDF or none; then
  /// [pdfName], [pdfPath] and [pdfSha256] are its file. With it they are the first file's, and [pdfPageCount] is the pages of the note.
  NotePdfs? pdfs;

  /// The pages (zero-based) of the PDF that are notebook pages: added ones, which show the note's paper instead of what the file has.
  Set<int> nativePages;

  /// In a note from a PDF: the page (one of [nativePages]) the written document starts on. It moves with its page when pages are moved.
  /// Null: the first of the pages added after the PDF's last page (see `documentPageOf`), as before it was kept.
  int? documentPage;

  /// What was filled into the form fields of the note's PDFs, by field key (see `pdf_forms.dart`): the text of a text field, the name of
  /// the "on" state (or `Off`) of a checkbox or radio group, the chosen values of a choice. A field that is not here has what its PDF gave it.
  Map<String, List<String>> formValues;

  /// The handwriting that is shown as text (or was, and was switched back), by the id of the look (see [InkLook]).
  Map<String, InkLook> inkLooks;

  /// The layers lines are drawn on (see `layers.dart`).
  LayerStack layers;

  Map<int, List<DrawingStroke>> strokes;
  Map<int, List<TextBoxWidgetModel>> textBoxes;
  Map<int, List<PdfHighlight>> highlights;
  Map<int, List<ImageItem>> images;

  NoteData({
    required this.id,
    this.title = '',
    this.background = PageBackground.blank,
    this.pageFormat = PageFormat.a4,
    this.themeImage,
    this.folderThemeImage,
    this.lockMode = 0,
    this.landscape = false,
    this.marginLeft = 56,
    this.marginRight = 56,
    this.marginTop = 56,
    this.marginBottom = 56,
    this.documentText = '',
    List<TextSpanAttribute>? documentSpans,
    this.pdfName,
    this.pdfPath,
    this.pdfSha256,
    this.pdfPageCount,
    this.pdfs,
    Set<int>? nativePages,
    this.documentPage,
    this.layers = LayerStack.plain,
    Map<String, List<String>>? formValues,
    Map<String, InkLook>? inkLooks,
    Map<int, List<DrawingStroke>>? strokes,
    Map<int, List<TextBoxWidgetModel>>? textBoxes,
    Map<int, List<PdfHighlight>>? highlights,
    Map<int, List<ImageItem>>? images,
  })  : documentSpans = documentSpans ?? [],
        nativePages = nativePages ?? {},
        formValues = formValues ?? {},
        inkLooks = inkLooks ?? {},
        strokes = strokes ?? {},
        textBoxes = textBoxes ?? {},
        highlights = highlights ?? {},
        images = images ?? {};
}

/// [values] (see [NoteData.formValues]) as the JSON text a note keeps them in; null when there are none.
String? encodeFormValues(Map<String, List<String>> values) => values.isEmpty ? null : jsonEncode(values);

/// What [encodeFormValues] made; an entry that is not a list of texts is left out, and a text that is not JSON is no values.
Map<String, List<String>> decodeFormValues(Object? json) {
  try {
    final raw = json is String ? (json.isEmpty ? null : jsonDecode(json)) : json;
    if (raw is! Map) return {};
    return {
      for (final e in raw.entries)
        if (e.key is String && e.value is List && (e.value as List).every((v) => v is String)) e.key as String: (e.value as List).cast<String>().toList(),
    };
  } catch (_) {
    return {};
  }
}
