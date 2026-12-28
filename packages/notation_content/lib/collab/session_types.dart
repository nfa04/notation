
import '../data/note_data.dart';
import '../models/authorship.dart' show Author;
import '../pdf/page_arrangement.dart';
import 'link_stats.dart';
import 'pdf_transfer.dart';
import 'replica.dart';
import 'succession.dart';
import 'text_crdt.dart' show TextCrdt;

/// Whether this device started the session (the host decides who joins) or joined it (a guest).
enum SessionRole { host, guest }

enum SessionState {
  /// Connecting (a guest) or starting (the host).
  starting,

  /// A guest that has asked to join and waits for the host to say yes.
  waiting,
  live,

  /// A guest whose link to the host broke (the app was in the background, the network changed) and
  /// that is making it again; the host lets it back in without asking.
  reconnecting,
  ended,
}

/// A person in a session: [site] names the device within the session, [name] is shown to the others.
class Participant {
  final String site;
  final String name;

  /// The id of the person ([UserProfile.id]), when they have one: two people with one name differ by it.
  final String? uid;

  const Participant(this.site, this.name, {this.uid});

  Map<String, String> toJson() => {'site': site, 'name': name, 'uid': ?uid};

  /// What to show for [p] among [all]: the name, with the start of the id after it if another has the same name.
  static String labelOf(Participant p, Iterable<Participant> all) {
    final clash = all.any((o) => !identical(o, p) && o.name == p.name && o.site != p.site);
    return clash && p.uid != null ? '${p.name} (#${Author.shortId(p.uid!)})' : p.name;
  }
}

/// Someone who asked to join, and whom the host has not answered yet.
class PendingJoin {
  final String id;
  final String name;

  /// The id of the person who asks, if they have one.
  final String? uid;

  /// Both screens show this; if it is not the same on both, it is not who was expected.
  final String code;

  const PendingJoin(this.id, this.name, this.code, {this.uid});
}

/// What the owner of the note gives a session to work with: the note as it is now, and ways to
/// change it that the screen knows about (they redraw and save).
class CollabBinding {
  /// The note as it is now: its pages, strokes, boxes. Changes made to it are what the person sees.
  final NoteData Function() note;

  /// Runs [change], which alters the note, and makes the screen take it in.
  final void Function(void Function() change) change;
  final BoxMaker makeBox;
  final ImageSaver saveImage;
  final ImageReader? readImage;
  final NoteFieldSink onNoteField;

  /// The PDF of a note that was made from one (only the host is asked).
  final Future<SharedPdf?> Function()? pdf;

  /// Gives the PDF of the note the pages somebody else arranged (moved, added, deleted); what is on them follows with the other changes.
  final Future<void> Function(PageArrangement arrangement)? onPages;

  /// Gives the note the PDF somebody else put in its place (a change of its pages taken back).
  final Future<void> Function(SharedPdf pdf)? onPdf;

  /// Gives a note with several PDFs the order of pages somebody else gave it.
  final Future<void> Function(PdfLayoutChange change)? onLayout;

  /// Keeps where somebody else moved the pages of a notebook (see [CollabSession.announceRenumber]).
  final Future<void> Function(String id, Object? move)? onRenumber;

  /// Gives the note what the host read of its handwriting (see [CollabSession.announceReadings]): the guests do not read it themselves.
  final void Function(Map<String, Object?> readings)? onReadings;

  const CollabBinding({
    required this.note,
    required this.change,
    required this.makeBox,
    required this.saveImage,
    this.readImage,
    required this.onNoteField,
    this.pdf,
    this.onPages,
    this.onPdf,
    this.onLayout,
    this.onRenumber,
    this.onReadings,
  });
}

/// What a guest receives when the host lets it in: the note as it is, to make a note from.
class Welcome {
  final NoteData note;
  final SharedPdf? pdf;

  /// File names of pictures were made by [CollabSession]'s image saver.
  const Welcome(this.note, this.pdf);
}

/// The waits of a session: what it does now and then on a timer, and how long it holds on to things. The defaults are what the app uses;
/// tests make them short.
class CollabTimings {
  /// How often a guest tells the host where its texts are, and the host sees whether everybody is where it is (to collect what was
  /// deleted from them: see `Replica.collectTexts`).
  final Duration collectEvery;

  /// How a link that does not watch itself is watched by the session: a sealed question every [heartbeatEvery], and a link that was
  /// silent for [heartbeatDeadAfter] is closed (a guest then makes a new one, the host forgets the guest until it is back).
  final Duration heartbeatEvery, heartbeatDeadAfter;

  /// How long a guest waits before it tries again to reach a successor that could not be reached.
  final Duration warmRetryAfter;

  /// How long the host's list of successors keeps who is on it (see [Succession]).
  final Duration successionHold;

  /// How many deleted characters a text has before they are worth collecting (see [TextCrdt.collectAfter]).
  final int collectTextsAfter;

  /// How often what is new of the lines being drawn goes out (at most).
  final Duration wetEvery;

  /// How long a line being drawn by another device is kept without news, how long one whose pen was lifted waits for its finished form,
  /// and when a line of this device that nothing happened to counts as ended (see [WetBook]).
  final Duration wetStaleAfter, wetEndedFor, wetAbandonedAfter;

  /// The times past which a link is fair or poor (see [LinkStats.timing]).
  final LinkTiming linkTiming;

  /// How many sequenced ops a blind-mode room accumulates before the designated leader uploads a sealed snapshot.
  final int snapshotEveryOps;

  const CollabTimings({
    this.collectEvery = const Duration(seconds: 5),
    this.heartbeatEvery = const Duration(seconds: 10),
    this.heartbeatDeadAfter = const Duration(seconds: 35),
    this.warmRetryAfter = const Duration(seconds: 20),
    this.successionHold = const Duration(minutes: 10),
    this.collectTextsAfter = TextCrdt.defaultCollectAfter,
    this.wetEvery = const Duration(milliseconds: 40),
    this.wetStaleAfter = const Duration(seconds: 5),
    this.wetEndedFor = const Duration(seconds: 3),
    this.wetAbandonedAfter = const Duration(seconds: 30),
    this.linkTiming = const LinkTiming(),
    this.snapshotEveryOps = 50,
  });
}
