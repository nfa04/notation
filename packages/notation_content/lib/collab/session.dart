import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart' show visibleForTesting;

import '../notifier.dart';
import '../src/web_flag.dart';

import '../data/note_data.dart';
import '../models/canvas_models.dart';
import '../models/authorship.dart' show Author;
import '../pdf/page_arrangement.dart';
import 'blind_link.dart';
import 'guest_link.dart';
import 'host_desk.dart';
import 'invite.dart';
import 'link_stats.dart';
import 'note_holder.dart';
import 'page_presence.dart';
import 'pdf_transfer.dart';
import 'replica.dart';
import 'roster.dart';
import 'secure_box.dart';
import 'succession.dart' show Score;
import 'session_heartbeat.dart';
import 'session_hub.dart';
import 'session_peer.dart';
import 'session_readings.dart';
import 'session_roster.dart';
import 'session_succession.dart';
import 'session_types.dart';
import 'text_collector.dart';
import 'transport.dart';
import 'warm_links.dart';
import 'wet_ink.dart';
import 'wet_ink_lanes.dart';
import '../core/content_text.dart';

export 'pdf_transfer.dart' show SharedPdf, PdfLayoutChange;
export 'session_types.dart';

/// One live session on one note, as the host or as a guest. All traffic is sealed with the key
/// of the invite: the host relays what a guest sends to the others (as sealed data it can
/// read, being a member, but the transport and the signalling server never can).
///
/// The session is the hub of a few parts that each own one thing (see [SessionHub]): the roster ([RosterKeeper]), the choice of
/// successors ([SuccessionKeeper]) and the links to them ([WarmLinks]), the watching of the links ([Heartbeat]), the PDF ([PdfTransfer]),
/// the lines being drawn ([WetInkLanes]), the page everybody has in view ([PagePresence]), who reads for whom ([ReadingsShare]), the
/// collection of deleted text ([TextCollector]), the note itself ([NoteHolder]), and the host's door ([HostDesk]) and the guest's link
/// ([GuestLink]). The session keeps the state that all of them share, the ops that go out and come in, and the end.
class CollabSession extends ChangeNotifier implements SessionHub {
  @override
  final SessionRole role;
  @override
  final SessionInvite invite;
  @override
  final String name;
  @override
  final String site;
  @override
  late Replica replica = Replica(site, collectAfter: timings.collectTextsAfter);

  /// The version of what this app says in a session, sent in `join` and `welcome`. 1 (or none): texts go whole, and the last change of
  /// a text wins. 2: texts are merged character by character ([Replica]), lines are seen while they are drawn ([WetBook]), and what was
  /// deleted from the texts is collected now and then ([CollabSession.collectEvery]). A host of 2 speaks 1 to a guest of 1: it gives it
  /// whole texts, and takes its whole texts in as its own changes; a guest of 2 with a host of 1 does as an app of 1.
  static const protocolVersion = 2;

  @override
  int get pv => replica.mergesTexts ? protocolVersion : 1;

  /// How often a guest tells the host where its texts are, and the host sees whether everybody is where it is (to collect what was
  /// deleted from them: see [Replica.collectTexts]).
  Duration get collectEvery => timings.collectEvery;

  /// On a guest: the version of the host (see [protocolVersion]).
  @override
  int hostPv = 1;

  SessionState _state = SessionState.starting;
  String? _endReason;
  @override
  final List<Participant> people = [];
  @override
  final List<SessionPeer> peers = [];
  @override
  SessionPeer? hostPeer;
  Timer? _debounce;
  @override
  late final SecureBox box = SecureBox(invite.messageKey);

  /// Called on a guest when the host has let it in.
  @override
  void Function(Welcome welcome)? onWelcome;

  /// Set on a guest of a session between devices of one person: when the host leaves (or cannot be reached any more), the session
  /// ends quietly and this is called; the devices arrange a new one among themselves (see `DeviceSyncService`). The session is ended
  /// before it is called, with [handedOver] set.
  @override
  void Function(CollabSession session)? onHostLost;

  /// This session ended because the host was lost and [onHostLost] took the matter up: the person need not be told it ended.
  bool handedOver = false;

  /// On the host: whether a request to join may come in without the host being asked (the guest proves that it
  /// has the link of a copy of the note, which the host made). Given the request.
  @override
  bool Function(Map<String, Object?> request)? trust;

  /// On the host: called when someone has come in (also when they were let in without being asked).
  @override
  void Function(Participant who)? onJoined;

  /// The proof that a guest has [key], the key of a shared copy, for the request with [guestNonce].
  static String copyProof(Uint8List key, String guestNonce) =>
      Hmac(sha256, key).convert(utf8.encode('notation-copy-join|$guestNonce')).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// Where the pictures that others send are put when there is no screen yet to do it.
  @override
  ImageSaver? headlessImageSaver;

  /// Reads pictures when there is no screen attached (falls back to [Replica]'s guarded reader).
  @override
  ImageReader? headlessImageReader;

  @override
  ImageReader? get imageReader => holder.binding?.readImage ?? headlessImageReader;

  /// How a link that does not watch itself is watched by the session (a WebRTC link watches itself): a sealed question every
  /// [heartbeatEvery], and a link that was silent for [heartbeatDeadAfter] is closed (a guest then makes a new one, the host forgets the
  /// guest until it is back).
  Duration get heartbeatEvery => timings.heartbeatEvery;
  Duration get heartbeatDeadAfter => timings.heartbeatDeadAfter;

  /// How long a guest waits before it tries again to reach a successor that could not be reached.
  Duration get warmRetryAfter => timings.warmRetryAfter;

  /// How many of the successors the guests keep links to.
  static const warmSuccessors = 2;

  @override
  final bool isBlind;

  /// Whether this device is a web page (said in the request to join; see [RosterMember.web]).
  @override
  bool isWeb = kIsWeb;

  // ---- the parts
  @override
  late final Heartbeat heartbeat = Heartbeat(this);
  @override
  late final RosterKeeper rosters = RosterKeeper(this);
  @override
  late final SuccessionKeeper successors = SuccessionKeeper(this);
  @override
  late final WarmLinks warm = WarmLinks(this);
  @override
  late final PdfTransfer pdfs = PdfTransfer(this);
  @override
  late final PagePresence presence = PagePresence(this);
  @override
  late final ReadingsShare readings = ReadingsShare(this);
  @override
  late final WetInkLanes lanes = WetInkLanes(this);
  @override
  late final NoteHolder holder = NoteHolder(this);
  @override
  late final TextCollector collector = TextCollector(this);
  @override
  late final HostDesk desk = HostDesk(this);
  @override
  late final GuestLink guestLink = GuestLink(this);
  @override
  late final BlindLink blindLink = BlindLink(this);

  /// The id of the person here ([UserProfile.id]), sent to the others so that people of one name can be told apart.
  @override
  final String? userId;

  /// How often and how long this session waits for the things it does on a timer (tests make them short).
  @override
  final CollabTimings timings;

  CollabSession._(this.role, this.invite, this.name, this.site, {this.userId, this.timings = const CollabTimings(), this.isBlind = false});

  static String _newSite() {
    final r = Random.secure();
    return List.generate(5, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  @override
  SessionState get state => _state;
  String? get endReason => _endReason;

  /// What a guest should show while it waits for the host to say yes.
  String? get verificationCode => guestLink.code;
  List<Participant> get participants => List.unmodifiable(people);
  List<PendingJoin> get pending => desk.pending;
  bool get isLive => _state == SessionState.live;
  @override
  bool get disposed => _disposed;

  // ---- what the parts keep, as the screens ask for it

  /// The page (zero-based) each participant ([Participant.site]) has in view, for those who have told.
  Map<String, int> get viewing => Map.unmodifiable(presence.viewing);

  /// Which sheet of the page in [viewing] each participant has in view, for a page shown as several sheets (a written document longer
  /// than a page); 0 when not told (older versions do not say).
  Map<String, int> get viewingSheet => Map.unmodifiable(presence.sheets);

  /// Tells the others which page this device has in view, and which [sheet] of it when the page is shown as several.
  void announcePage(int page, {int sheet = 0}) => presence.announcePage(page, sheet: sheet);

  /// Tells the others that the pages of the PDF were arranged here (see [PageArrangement]); the same is done to their copy of the file.
  void announcePages(PageArrangement arrangement) => pdfs.announcePages(arrangement);

  /// Tells the others that the PDF is this one now (a change of its pages was taken back).
  void announcePdf(SharedPdf pdf) => pdfs.announcePdf(pdf);

  /// Tells the others that the pages of the note's several PDFs are in another order (the files are the same: see [PdfLayoutChange]).
  void announceLayout(PdfLayoutChange change) => pdfs.announceLayout(change);

  /// Tells the others that pages of a notebook went elsewhere here (see [PdfTransfer.announceRenumber]).
  void announceRenumber(String id, Map<String, Object?> move) => pdfs.announceRenumber(id, move);

  Future<void> Function(NoteData note, String id, Object? move)? get onHeadlessRenumber => pdfs.onHeadlessRenumber;
  set onHeadlessRenumber(Future<void> Function(NoteData note, String id, Object? move)? f) => pdfs.onHeadlessRenumber = f;

  /// Called while no screen shows the note, when somebody arranged the pages of its PDF: the file of [note] is to get them.
  Future<void> Function(NoteData note, PageArrangement arrangement)? get onHeadlessPages => pdfs.onHeadlessPages;
  set onHeadlessPages(Future<void> Function(NoteData note, PageArrangement arrangement)? f) => pdfs.onHeadlessPages = f;

  /// Called while no screen shows the note, when somebody put another PDF in its place: [note] is to get it.
  Future<void> Function(NoteData note, SharedPdf pdf)? get onHeadlessPdf => pdfs.onHeadlessPdf;
  set onHeadlessPdf(Future<void> Function(NoteData note, SharedPdf pdf)? f) => pdfs.onHeadlessPdf = f;

  /// Called while no screen shows the note, when somebody gave its PDFs another order of pages.
  Future<void> Function(NoteData note, PdfLayoutChange change)? get onHeadlessLayout => pdfs.onHeadlessLayout;
  set onHeadlessLayout(Future<void> Function(NoteData note, PdfLayoutChange change)? f) => pdfs.onHeadlessLayout = f;

  /// Called (a moment after) changes from others were applied while no screen shows the note: the note that holds them is to be kept.
  void Function(NoteData note)? get onHeadlessChanged => holder.onHeadlessChanged;
  set onHeadlessChanged(void Function(NoteData note)? f) => holder.onHeadlessChanged = f;

  /// Whether this device is the one that reads the handwriting of the note in the background: the host (or a note not in a session).
  bool get readsInk => readings.readsInk;
  void offerInkReading(bool can) => readings.offerInkReading(can);
  void announceReadings(Map<String, Object?> readings) => this.readings.announceReadings(readings);
  void sendReadingFix(Map<String, Object?> readings) => this.readings.sendReadingFix(readings);
  void wantMathCheck(bool on) => readings.wantMathCheck(on);
  bool get othersCheckMaths => readings.othersCheckMaths;
  void offerMathReading(bool can) => readings.offerMathReading(can);
  bool get hostReadsMaths => readings.hostReadsMaths;

  /// Who is in the session as the host has signed it (see [RosterKeeper]).
  Roster? get roster => rosters.roster;
  int get hostKeyChanges => rosters.hostKeyChanges;

  /// The number of hosts the session has had (the first is 1).
  int get epoch => rosters.roster?.epoch ?? 1;

  /// [RosterKeeper.acceptRoster], for the tests of what is believed and what is not.
  @visibleForTesting
  Future<void> acceptRosterForTest(Roster? r, {bool restarted = false}) => rosters.acceptRoster(r, restarted: restarted);

  /// How good the link of [site] to the host is. On the host: measured on the link to that guest. On a guest: its own link is measured
  /// here (so is the host's, being the same link), the others' are what the host measured. [LinkBand.unknown] when nothing is known.
  LinkBand bandOf(String site) => heartbeat.bandOf(site);

  /// Whether the link of [site] to the host goes through a relay (TURN), as far as is known: the relay's bandwidth is spent on it.
  bool relayedVia(String site) => heartbeat.relayedVia(site);

  /// The site of the host, once a guest has been let in (the host's own is [site]).
  @override
  String? get hostSite => role == SessionRole.host ? site : guestLink.hostSite;

  /// What this device should show of its own situation: a guest's link to the host; for the host the worst of its guests' links.
  LinkBand get linkBand => heartbeat.linkBand;

  /// What is measured on the link to the host (a guest) - for the tests and for what is built on it.
  LinkStats get hostLink => heartbeat.hostStats;

  /// What is measured on the links to the guests (the host).
  Map<String, LinkStats> get guestLinks => Map.unmodifiable(heartbeat.guestStats);

  /// The successors in the roster this device holds, in order (empty until there are any).
  List<String> get succession => successors.list;

  /// The host's: how [site] is judged as a successor, from what the host and the guests measured on their links to it.
  Score scoreOf(String site) => successors.scoreOf(site);

  /// The host's: why the guest [site] said it should not take over ('battery', 'metered'), or null.
  String? vetoOf(String site) => successors.vetoOf(site);

  /// The successors this guest has a checked link to (for the tests).
  Set<String> get warmLinks => warm.links;

  /// How many guests have a checked link to this one, a successor (for the tests).
  int get warmIncoming => warm.incoming;

  /// Whether this guest waits for links as a successor (for the tests).
  bool get listensAsSuccessor => warm.listens;

  /// What this guest measured on its link to [successor] (for the tests).
  LinkStats? warmStatsOf(String successor) => warm.statsOf(successor);

  // ---- the host

  /// Starts a session on a note that [binding] gives access to. [transport] is how guests connect.
  static CollabSession host(SessionInvite invite, HostTransport transport, CollabBinding binding,
      {String name = 'Host', String? userId, CollabTimings timings = const CollabTimings()}) {
    final s = CollabSession._(SessionRole.host, invite, name, _newSite(), userId: userId, timings: timings);
    s.holder.binding = binding;
    s.pdfs.provider = binding.pdf;
    s.people.add(Participant(s.site, name, uid: userId));
    s.desk.listen(transport);
    s.replica
      ..wholeTexts = false // (a guest of an older version is given them: see [relayOps])
      ..translatesWholeTexts = true;
    s.setState(SessionState.live);
    // the note as it is, so that what is already on it counts as the host's own, first
    s.replica.localChanges(binding.note(), readImage: s.imageReader);
    return s;
  }

  /// The host says yes to a request: the guest is given the note as it is now, and every change from then on.
  Future<void> approve(String pendingId) => desk.approve(pendingId);

  Future<void> deny(String pendingId, {String reason = 'The host did not accept the request'}) => desk.deny(pendingId, reason: reason);

  /// Gives [message] to every guest (but [except]). It is handed to all of the links at once, not one after the other: a message
  /// that waits for the links before it in the list would come after a later one on the links behind them (a list of who is there,
  /// made when somebody went, arriving after the one made when they came back), and with ten guests the waiting adds up.
  @override
  Future<void> broadcast(Map<String, Object?> message, {SessionPeer? except}) async {
    final sends = <Future<void>>[];
    for (final p in List.of(peers)) {
      if (identical(p, except)) continue;
      // a link that is going down: its own close handler takes it off the list
      sends.add(p.send(message).then((_) {}, onError: (Object _) {}));
    }
    await Future.wait(sends);
  }

  @override
  void tell(Map<String, Object?> message) {
    if (isBlind) {
      unawaited(blindLink.sendEphemeral(message));
    } else if (role == SessionRole.host) {
      unawaited(broadcast(message));
    } else {
      unawaited(hostPeer?.send(message).then((_) {}, onError: (Object _) {}));
    }
  }

  // ---- a guest

  /// How long a guest keeps trying to get back before it gives up.
  static const reconnectFor = Duration(minutes: 10);

  /// How long a guest of a session between a person's own devices tries to reach the host before the oldest guest takes over.
  static const giveUpOnHostAfter = Duration(seconds: 20);

  /// Joins a session. [onWelcome] is called with the note once the host has said yes; the host may not
  /// answer for a while ([state] is waiting, [verificationCode] is set).
  ///
  /// With [into], the note the person has already, the host's note is taken into it (what the person changed
  /// meanwhile, [offline], stays, and goes to the host) instead of making a new note. [proofKey] is the key of the
  /// copy the person has, which lets them in without the host being asked.
  static Future<CollabSession> join(SessionInvite invite, JoinTransport transport,
      {String name = 'Guest',
      void Function(Welcome)? onWelcome,
      ImageSaver? imageSaver,
      ImageReader? imageReader,
      NoteData? into,
      List<CollabOp> offline = const [],
      Uint8List? proofKey,
      String? userId,
      WarmNet? warmNet,
      bool? web,
      ValueListenable<String?>? budget,
      CollabTimings timings = const CollabTimings()}) async {
    final s = CollabSession._(SessionRole.guest, invite, name, _newSite(), userId: userId, timings: timings)
      ..isWeb = web ?? kIsWeb
      ..onWelcome = onWelcome
      ..headlessImageSaver = imageSaver
      ..headlessImageReader = imageReader;
    s.warm.net = warmNet;
    s.successors.budget = budget;
    s.guestLink
      ..offline = offline
      ..proofKey = proofKey
      ..joinTransport = transport;
    s.holder.headless = into ?? NoteData(id: '');
    budget?.addListener(s.successors.reportVeto);
    await s.guestLink.connect(await transport.connect());
    return s;
  }

  /// Joins a blind-mode server room (sequencing relay, op log, sealed client snapshots, watermark collection).
  static Future<CollabSession> joinBlind(
    SessionInvite invite,
    JoinTransport transport, {
    String name = 'Guest',
    void Function(Welcome)? onWelcome,
    ImageSaver? imageSaver,
    ImageReader? imageReader,
    NoteData? into,
    List<CollabOp> offline = const [],
    String? userId,
    bool? web,
    CollabTimings timings = const CollabTimings(),
  }) async {
    final s = CollabSession._(SessionRole.guest, invite, name, _newSite(), userId: userId, timings: timings, isBlind: true)
      ..isWeb = web ?? kIsWeb
      ..onWelcome = onWelcome
      ..headlessImageSaver = imageSaver
      ..headlessImageReader = imageReader
      ..hostPv = protocolVersion;
    s.replica
      ..wholeTexts = false
      ..mergesTexts = true;
    s.blindLink
      ..offline = offline
      ..joinTransport = transport;
    s.holder.headless = into ?? NoteData(id: '');
    await s.blindLink.connect(await transport.connect());
    return s;
  }

  /// The host is gone for good: the session ends here, or - for a session between a person's own devices - the guests carry on without it.
  @override
  void hostLeft(String reason) {
    if (_state == SessionState.ended) return;
    final carryOn = onHostLost;
    if (carryOn != null) handedOver = true;
    finish(reason);
    if (carryOn != null) carryOn(this);
  }

  @override
  void setParticipants(Object? list) {
    if (list is! List) return;
    people
      ..clear()
      ..addAll([
        for (final p in list.whereType<Map>())
          if (p['site'] is String && p['name'] is String)
            Participant(
              p['site'] as String,
              p['name'] as String,
              uid: p['uid'] is String && Author.isId(p['uid'] as String) ? p['uid'] as String : null,
            ),
      ]);
    presence.pruneViewing();
    notifyListeners();
  }

  /// The app is back in front: a host makes sure it can be reached again; a guest that lost the host tries now.
  void wake() {
    if (_state == SessionState.ended) return;
    if (isBlind) {
      blindLink.wake();
    } else if (role == SessionRole.host) {
      desk.wake();
    } else {
      guestLink.wake();
    }
  }

  // ---- both: the note

  /// The note's owner (the editor) takes over a note that was made from the welcome: from now on changes
  /// go to and come from the screen.
  void attach(CollabBinding binding) => holder.attach(binding);

  /// The screen that showed the note is gone (the person went elsewhere in the app); the session goes
  /// on with [note], the note as it was saved, taking in changes from others until a screen takes over again.
  void detach(NoteData note) => holder.detach(note);

  /// The screen is going away: until [detach] gives the session a note to hold, what comes in is kept aside.
  void suspend() => holder.suspend();

  /// Gives the note that was made from the welcome (with its id) to the session to keep up to date while there is no screen.
  void adoptNote(NoteData note) => holder.adopt(note);

  bool get hasScreen => holder.binding != null;

  /// Takes in changes that did not come over the session (made on a copy while its owner was away) as if the
  /// person here had made them: put into the note, and sent to the others. They replace what is there.
  void applyExternal(List<CollabOp> ops) {
    if (_state == SessionState.ended) return;
    holder.applyExternal(ops);
  }

  // ---- lines being drawn (wet ink)

  /// The lines that are being drawn right now, here and by the others (see [WetBook]); the screen shows the others' with [WetBook.on].
  WetBook get wet => lanes.wet;

  /// The person here draws [stroke] on [page] (call it when the pen goes down and as it moves; it is cheap): the others see it grow.
  /// It is not a change of the note until [drawingEnded].
  void drawing(int page, DrawingStroke stroke) => lanes.drawing(page, stroke);

  /// The pen was lifted from the line [id]. [kept]: it is a line of the note now (and goes as a change of it), or it was not kept.
  void drawingEnded(String id, {required bool kept}) => lanes.drawingEnded(id, kept: kept);

  // ---- ops: what changed here goes out, what comes in is applied

  /// The person here changed the note: what changed goes to the others shortly. Called as often as
  /// you like; the work is done once things settle.
  @override
  void localChanged() {
    // what was typed goes into the texts at once, change by change (also while the link is being made again): see [Replica.capture]
    final binding = holder.binding;
    if (binding != null && _state != SessionState.ended) replica.capture(binding.note());
    if (_state != SessionState.live) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 120), flushLocal);
  }

  /// Sends what changed here, now.
  void flush() {
    _debounce?.cancel();
    flushLocal();
  }

  @override
  void flushLocal() {
    final binding = holder.binding;
    if (_state != SessionState.live || binding == null) return;
    final ops = replica.localChanges(binding.note(), readImage: imageReader);
    retryHeldPictures();
    if (ops.isEmpty) return;
    for (final o in ops) {
      if (o.kind == ElementKind.stroke) wet.finished(o.id); // (the line goes as it is now: its wet form is not needed any more)
    }
    _sendOwn(ops);
  }

  /// Sends changes made here: the host to every guest, a guest to the host.
  void _sendOwn(List<CollabOp> ops) {
    final json = [for (final o in ops) o.toJson()];
    if (isBlind) {
      unawaited(blindLink.sendOps(json));
    } else if (role == SessionRole.host) {
      unawaited(relayOps(json));
    } else {
      unawaited(hostPeer?.send({'t': 'ops', 'ops': json}).then((_) {}, onError: (Object _) {}));
    }
  }

  /// What changed here goes out now, with the screen or without it (a note kept up to date while nobody looks at it).
  @override
  void flushAny() {
    if (_state != SessionState.live) return;
    if (holder.binding != null) {
      _debounce?.cancel();
      flushLocal();
      return;
    }
    final note = holder.headless;
    if (note == null) return;
    final ops = replica.localChanges(note, readImage: imageReader);
    retryHeldPictures();
    if (ops.isNotEmpty) _sendOwn(ops);
  }

  Timer? _heldPictures;
  Set<String> _heldBefore = {};
  Duration _heldWait = _firstHeldWait;
  static const _firstHeldWait = Duration(seconds: 1), _longestHeldWait = Duration(seconds: 60);

  /// Looks again when a picture was left out of what was just sent because its file was not loaded yet: after 1 s, then 2, 4 and so
  /// on up to a minute; from 1 s again when one of them has gone out or another one is held.
  @override
  void retryHeldPictures() {
    final held = replica.heldPictures;
    final other = held.length < _heldBefore.length || !_heldBefore.containsAll(held);
    if (held.isEmpty || other) {
      _heldPictures?.cancel();
      _heldWait = _firstHeldWait;
    }
    _heldBefore = {...held};
    if (held.isEmpty || (_heldPictures?.isActive ?? false)) return;
    _heldPictures = Timer(_heldWait, flushAny);
    final next = _heldWait * 2;
    _heldWait = next > _longestHeldWait ? _longestHeldWait : next;
  }

  /// The host gives changes ([ops], as they are sent; from the guest [from], or made here) to the guests: to those of an older version
  /// (see [protocolVersion]) with whole texts. Whole texts from a guest of an older version were taken in here as changes of this device
  /// (see [Replica.translatesWholeTexts]): the others of a newer version get them as such, right after, and not as they came (they would
  /// start the text again from them, and lose what they merged).
  @override
  Future<void> relayOps(Object? ops, {SessionPeer? from}) async {
    final list = ops is List ? ops.cast<Object?>() : const <Object?>[];
    final legacy = from != null && from.pv < 2;
    List<Object?>? toNew, toOld;
    final sends = <Future<void>>[];
    for (final p in List.of(peers)) {
      if (identical(p, from)) continue;
      final out = p.pv >= 2
          ? toNew ??= legacy ? [for (final o in list) if (!Replica.isWholeText(o)) o] : list
          : toOld ??= legacy ? list : replica.withWholeTexts(list, to: [for (final q in peers) if (q.pv < 2 && q.site != null) q.site!]);
      if (out.isEmpty) continue;
      sends.add(p.send({'t': 'ops', 'ops': out}).then((_) {}, onError: (Object _) {}));
    }
    if (legacy && list.any(Replica.isWholeText)) {
      replica.passBases(from.site ?? '', [for (final q in peers) if (q.pv < 2 && !identical(q, from) && q.site != null) q.site!], list);
      flushAny();
    }
    await Future.wait(sends);
  }

  // ---- state and end

  @override
  void setState(SessionState s) {
    _state = s;
    if (s == SessionState.live && !isBlind) collector.start();
    if (s == SessionState.live && role == SessionRole.guest && !isBlind) {
      final h = hostPeer;
      if (h != null && !h.watched) heartbeat.start(h, heartbeat.hostStats);
    }
    notifyListeners();
  }

  @override
  void finish(String reason) {
    if (_state == SessionState.ended) return;
    _endReason = reason;
    _debounce?.cancel();
    _heldPictures?.cancel();
    lanes.stop();
    heartbeat.stopAll();
    successors.stop();
    collector.stop();
    setState(SessionState.ended);
    warm.check(); // (closes them all)
  }

  /// Leaves the session (a guest) or ends it for everyone (the host). The note stays as it is.
  Future<void> end() async {
    if (_state == SessionState.ended) return;
    flushLocal();
    final wasHost = role == SessionRole.host;
    finish(wasHost ? contentTr('You ended the session') : contentTr('You left the session'));
    if (wasHost) {
      await desk.close();
    } else if (isBlind) {
      await blindLink.leave();
    } else {
      await guestLink.leave();
    }
  }

  @override
  void changed() => notifyListeners();

  bool _disposed = false;

  /// A session that was disposed still gets what a link that is not closed yet delivers; nobody listens any more, so nobody is told.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    successors.stop();
    collector.stop();
    _disposed = true;
    successors.budget?.removeListener(successors.reportVeto);
    warm.check(); // (nothing is wanted of a disposed session: closes the links to and from successors)
    _debounce?.cancel();
    _heldPictures?.cancel();
    lanes.dispose();
    heartbeat.stopAll();
    holder.dispose();
    super.dispose();
  }
}
