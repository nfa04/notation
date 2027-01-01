import 'blind_link.dart';
import 'guest_link.dart';
import 'host_desk.dart';
import 'invite.dart';
import 'note_holder.dart';
import 'page_presence.dart';
import 'pdf_transfer.dart';
import 'replica.dart';
import 'secure_box.dart';
import 'session.dart';
import 'session_heartbeat.dart';
import 'session_peer.dart';
import 'session_readings.dart';
import 'session_roster.dart';
import 'session_succession.dart';
import 'text_collector.dart';
import 'warm_links.dart';
import 'wet_ink_lanes.dart';

/// What the parts of a [CollabSession] (the roster, the successors, the heartbeat, the transfer of the PDF, the lines being drawn, the host's
/// door, the guest's link, the note it works on) may ask of the session and of each other. The session is the only implementation: this is
/// the one place that says what the parts share, and the parts keep their own state.
abstract class SessionHub {
  SessionRole get role;
  SessionInvite get invite;
  String get name;
  String get site;
  String? get userId;
  CollabTimings get timings;
  SessionState get state;

  /// Whether the session was disposed: what a link that is not closed yet still delivers is not acted on.
  bool get disposed;
  SecureBox get box;

  /// Whether this session uses the server's blind-mode sequencing relay.
  bool get isBlind;

  /// Whether this device is a web page (said in the request to join).
  bool get isWeb;

  /// The texts and the ops of the note (it is replaced when the screen takes over from a note that was made from the welcome).
  Replica get replica;
  set replica(Replica r);

  /// The version this device speaks in the session (see [CollabSession.protocolVersion]), and that of the host (on a guest).
  int get pv;
  int get hostPv;
  set hostPv(int v);

  /// Who is in the session (the list itself, not a copy).
  List<Participant> get people;

  /// The host's: the links to the guests that came in or are being let in. A guest's: the one to the host is [hostPeer].
  List<SessionPeer> get peers;
  SessionPeer? get hostPeer;
  set hostPeer(SessionPeer? peer);

  /// The site of the host: the own one for a host, the one of the first welcome for a guest.
  String? get hostSite;

  /// Where the pictures that others send are put when there is no screen yet to do it.
  ImageSaver? get headlessImageSaver;
  ImageReader? get headlessImageReader;
  ImageReader? get imageReader;
  bool Function(Map<String, Object?> request)? get trust;
  void Function(Participant who)? get onJoined;
  void Function(Welcome welcome)? get onWelcome;
  void Function(CollabSession session)? get onHostLost;

  /// Tells whoever shows the session that something changed.
  void changed();

  /// Gives [message] to every guest (but [except]), all at once.
  Future<void> broadcast(Map<String, Object?> message, {SessionPeer? except});

  /// Gives [message] to the others: the host to every guest, a guest to the host.
  void tell(Map<String, Object?> message);

  void setState(SessionState state);

  /// The session is over, for this reason.
  void finish(String reason);

  /// The host is gone for good.
  void hostLeft(String reason);

  /// A guest takes the list of who is in the session that the host sent.
  void setParticipants(Object? list);

  /// The person here changed the note.
  void localChanged();
  void flushLocal();
  void flushAny();

  /// Flushes again in a moment if a picture was left out because its file was not loaded ([Replica.picturesHeld]).
  void retryHeldPictures();

  /// The host gives changes to the guests (see [CollabSession.protocolVersion]).
  Future<void> relayOps(Object? ops, {SessionPeer? from});

  // ---- the parts
  Heartbeat get heartbeat;
  RosterKeeper get rosters;
  SuccessionKeeper get successors;
  WarmLinks get warm;
  PdfTransfer get pdfs;
  PagePresence get presence;
  ReadingsShare get readings;
  WetInkLanes get lanes;
  NoteHolder get holder;
  TextCollector get collector;
  HostDesk get desk;
  GuestLink get guestLink;
  BlindLink get blindLink;
}
