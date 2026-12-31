import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../core/content_text.dart';
import '../models/authorship.dart' show Author;
import '../models/canvas_models.dart';
import '../ui_types.dart' show Offset;
import 'backoff.dart';
import 'blind_frame.dart';
import 'compression.dart';
import 'pdf_transfer.dart';
import 'replica.dart';
import 'session.dart';
import 'session_hub.dart';
import 'transport.dart';

/// A guest's link to a blind-mode Notation server room: sequenced ops, sealed client snapshots,
/// collection watermark, ephemeral relay, and drop/resume recovery.
class BlindLink {
  final SessionHub hub;
  BlindLink(this.hub);

  String get site => hub.site;
  String get name => hub.name;
  String? get userId => hub.userId;
  Replica get replica => hub.replica;

  PeerChannel? channel;
  JoinTransport? joinTransport;

  String? _resumeToken;
  int lastSeq = 0;
  int snapshotSeq = 0;
  int watermark = 0;

  /// The link on which a change was missing ([_misses]): it is given up, and nothing more is taken from it.
  PeerChannel? _gapped;

  /// The [lastSeq] from which the server was last asked again for a missing change.
  int? _askedAgainFrom;

  int _nextClientSeq = 1;
  final Map<int, List<Map<String, Object?>>> _inFlightOps = {};
  final Set<String> _connectedPeerIds = {};
  final Map<String, Participant> _peerInfo = {};

  bool welcomed = false;
  bool _reconnecting = false;
  bool _lostAgain = false;
  Completer<void>? _resumed;
  Completer<void>? _nudge;

  List<CollabOp> offline = const [];
  SharedPdf? _welcomePdf;

  int _lastSeenSent = 0;
  bool _snapshotInFlight = false;
  Future<void> _sendChain = Future.value();
  Future<void> _inbox = Future.value();

  bool get _isDesignatedLeader {
    if (_connectedPeerIds.isEmpty) return true;
    final sorted = _connectedPeerIds.toList()..sort();
    return sorted.first == site;
  }

  /// The app is back in front: tries to reconnect immediately.
  void wake() {
    if (_nudge != null && !_nudge!.isCompleted) _nudge!.complete();
  }

  Future<void> _enqueueSend(PeerChannel target, Future<Uint8List> Function() build) {
    final done = _sendChain.then((_) async {
      if (!identical(target, channel)) return;
      final frame = await build();
      if (!identical(target, channel)) return;
      await target.send(frame);
    });
    _sendChain = done.then((_) {}, onError: (Object _) {});
    return done;
  }

  Future<void> connect(PeerChannel ch) async {
    channel = ch;
    _lostAgain = false;
    ch.messages.listen(
      (data) {
        _inbox = _inbox.then((_) => _receive(ch, data)).catchError((Object e) {
          contentLog('[live-blind] message error: $e');
        });
      },
      onDone: () => _afterInbox(() => _channelGone(ch)),
    );
    unawaited(ch.closed.then((_) => _afterInbox(() => _channelGone(ch))));
    await _enqueueSend(
      ch,
      () async => encodeBlindFrame({
        't': 'hello',
        'peer_id': site,
        if (_resumeToken != null) 'resume_token': _resumeToken,
        'last_seq': lastSeq,
      }),
    );
  }

  void _afterInbox(void Function() fn) {
    _inbox = _inbox.then((_) => fn()).catchError((Object e) {
      contentLog('[live-blind] $e');
    });
  }

  Future<void> sendOps(List<Map<String, Object?>> ops) async {
    if (ops.isEmpty) return;
    final cseq = _nextClientSeq++;
    _inFlightOps[cseq] = ops;
    final ch = channel;
    if (ch == null) return;
    try {
      await _enqueueSend(ch, () => _sealFrame({'t': 'op', 'client_seq': cseq}, {'ops': ops}));
    } catch (_) {
      // Kept in _inFlightOps and resent on reconnect.
    }
  }

  Future<void> sendEphemeral(Map<String, Object?> message) async {
    final ch = channel;
    if (ch == null) return;
    try {
      await _enqueueSend(ch, () => _sealFrame({'t': 'ephemeral'}, message));
    } catch (_) {
      // Ephemeral messages are best-effort.
    }
  }

  Future<Uint8List> _sealFrame(Map<String, Object?> header, Map<String, Object?> body) async {
    final raw = Uint8List.fromList(utf8.encode(jsonEncode(body)));
    final sealed = await hub.box.seal(await packMessage(raw));
    return encodeBlindFrame(header, sealed);
  }

  Future<Map<String, Object?>?> _openBody(Uint8List payload) async {
    if (payload.isEmpty) return null;
    try {
      final plain = await unpackMessage(await hub.box.open(payload));
      final decoded = jsonDecode(utf8.decode(plain));
      return decoded is Map ? decoded.cast<String, Object?>() : null;
    } catch (_) {
      return null;
    }
  }

  /// The server's numbers have no gaps, and each peer is told of every one (its own as `ack`). Whether changes before [seq] did not come:
  /// a server whose queue for this peer is full leaves some out and may still send later ones before it closes the link. To count on from
  /// [seq] would lose them for good (and a snapshot made here would take them from the server too), so the link is made again and the
  /// server gives everything after [lastSeq]. What is missing then as well, it does not have any more: the session goes on without it.
  bool _misses(PeerChannel ch, int seq, {bool all = false}) {
    if (!welcomed || seq <= (all ? lastSeq : lastSeq + 1)) return false;
    if (_askedAgainFrom == lastSeq) {
      contentLog('[live-blind] the server has no changes between $lastSeq and $seq');
      return false;
    }
    contentLog('[live-blind] changes between $lastSeq and $seq did not come: asking again');
    _askedAgainFrom = lastSeq;
    _gapped = ch;
    unawaited(ch.close().then((_) {}, onError: (Object _) {}));
    _channelGone(ch);
    return true;
  }

  Future<void> _receive(PeerChannel ch, Uint8List data) async {
    if (!identical(ch, channel) || identical(ch, _gapped) || hub.disposed) return;
    final frame = decodeBlindFrame(data);
    if (frame == null) return;
    final hdr = frame.header;
    switch (hdr['t']) {
      case 'snapshot':
        final seq = (hdr['seq'] as num?)?.toInt() ?? 0;
        final body = await _openBody(frame.payload);
        if (body == null) return;
        if (seq > snapshotSeq) snapshotSeq = seq;
        if (seq > lastSeq) lastSeq = seq;
        final pdf = PdfTransfer.from(body['pdf']);
        if (!welcomed) {
          if (pdf != null) _welcomePdf = pdf;
          _applyToHeadless(body['ops']);
        } else {
          hub.holder.takeRemote({'ops': body['ops']});
        }
      case 'op':
        final seq = (hdr['seq'] as num?)?.toInt() ?? 0;
        if (_misses(ch, seq)) return;
        final body = await _openBody(frame.payload);
        if (seq > lastSeq) lastSeq = seq; // (also one that cannot be read: it is no better when it comes again)
        if (body == null) return;
        if (!welcomed) {
          _applyToHeadless(body['ops']);
        } else if (hub.state == SessionState.live || hub.state == SessionState.reconnecting) {
          hub.holder.takeRemote({'ops': body['ops']});
        }
        _maybeReportSeen();
        _maybeUploadSnapshot();
      case 'welcome':
        _resumeToken = hdr['resume_token'] is String ? hdr['resume_token'] as String : _resumeToken;
        if (_misses(ch, (hdr['seq'] as num?)?.toInt() ?? 0, all: true)) return;
        final sSeq = (hdr['snapshot_seq'] as num?)?.toInt();
        if (sSeq != null && sSeq > snapshotSeq) snapshotSeq = sSeq;
        final seq = (hdr['seq'] as num?)?.toInt() ?? 0;
        if (seq > lastSeq) lastSeq = seq;
        final wm = (hdr['watermark'] as num?)?.toInt() ?? 0;
        if (wm > watermark) watermark = wm;
        _updatePeers(hdr['peers']);

        if (!welcomed) {
          welcomed = true;
          final headless = hub.holder.headless!;
          if (offline.isNotEmpty) {
            final saver = hub.headlessImageSaver ?? (id, bytes, ext) => throw StateError('no place for pictures');
            final raw = Replica('offline');
            for (final op in offline) {
              raw.apply(
                headless,
                op,
                makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
                saveImage: saver,
                onNoteField: (f, d) => Replica.applyNoteField(headless, f, d),
              );
            }
            offline = const [];
          }
          final mine = replica.localChanges(headless, readImage: hub.imageReader);
          hub.setState(SessionState.live);
          if (mine.isNotEmpty) {
            unawaited(sendOps([for (final o in mine) o.toJson()]));
          }
          unawaited(_announceSelf());
          _maybeReportSeen();
          if (hdr['need_snapshot'] == true) {
            _maybeUploadSnapshot(force: true);
          }
          final pdf = _welcomePdf;
          _welcomePdf = null;
          hub.onWelcome?.call(Welcome(headless, pdf));
        } else {
          hub.setState(SessionState.live);
          if (!(_resumed?.isCompleted ?? true)) _resumed!.complete();
          await _resendInFlight(ch);
          if (hub.holder.binding == null && hub.holder.headless == null) {
            hub.holder.sendAll();
          } else {
            hub.flushAny();
          }
          unawaited(_announceSelf());
          hub.presence.sendOwn();
          _maybeReportSeen();
          if (hdr['need_snapshot'] == true) {
            _maybeUploadSnapshot(force: true);
          }
        }
      case 'ack':
        final seq = (hdr['seq'] as num?)?.toInt() ?? 0;
        final cseq = (hdr['client_seq'] as num?)?.toInt();
        if (cseq != null) _inFlightOps.remove(cseq);
        if (_misses(ch, seq)) return;
        if (seq > lastSeq) lastSeq = seq;
        _maybeReportSeen();
        _maybeUploadSnapshot();
      case 'ephemeral':
        final body = await _openBody(frame.payload);
        if (body == null) return;
        await _handleEphemeral(body);
      case 'peer_joined':
        _updatePeers(hdr['peers']);
        unawaited(_announceSelf());
        hub.presence.sendOwn();
      case 'peer_left':
        _updatePeers(hdr['peers']);
      case 'watermark':
        final wm = (hdr['seq'] as num?)?.toInt() ?? 0;
        if (wm > watermark) watermark = wm;
        _tryWatermarkCollect();
      case 'snapshot_ok':
      case 'snapshot_saved':
        final sSeq = (hdr['seq'] as num?)?.toInt() ?? 0;
        if (sSeq > snapshotSeq) snapshotSeq = sSeq;
    }
  }

  void _applyToHeadless(Object? opsJson) {
    final headless = hub.holder.headless;
    if (headless == null || opsJson is! List) return;
    final saver = hub.headlessImageSaver ?? (id, bytes, ext) => throw StateError('no place for pictures');
    for (final j in opsJson.map(CollabOp.fromJson).whereType<CollabOp>()) {
      replica.apply(
        headless,
        j,
        makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
        saveImage: saver,
        onNoteField: (f, d) => Replica.applyNoteField(headless, f, d),
      );
    }
  }

  void _updatePeers(Object? list) {
    _connectedPeerIds
      ..clear()
      ..addAll((list is List ? list : const []).whereType<String>());
    _syncParticipants();
  }

  void _syncParticipants() {
    final list = <Participant>[
      for (final id in _connectedPeerIds)
        _peerInfo[id] ?? (id == site ? Participant(site, name, uid: userId) : Participant(id, id)),
    ];
    if (!_connectedPeerIds.contains(site)) {
      list.insert(0, Participant(site, name, uid: userId));
    }
    hub.people
      ..clear()
      ..addAll(list);
    hub.presence.pruneViewing();
    hub.changed();
  }

  Future<void> _announceSelf() => sendEphemeral({
        't': 'peer_info',
        'site': site,
        'name': name,
        if (userId != null) 'uid': userId,
      });

  Future<void> _handleEphemeral(Map<String, Object?> m) async {
    switch (m['t']) {
      case 'peer_info':
        final pSite = m['site'];
        final pName = m['name'];
        if (pSite is String && pName is String) {
          final pUid = m['uid'] is String && Author.isId(m['uid'] as String) ? m['uid'] as String : null;
          final prev = _peerInfo[pSite];
          _peerInfo[pSite] = Participant(pSite, pName, uid: pUid);
          if (prev == null || prev.name != pName || prev.uid != pUid) {
            _syncParticipants();
          }
        }
      case 'wet':
        if (hub.state == SessionState.live && hub.lanes.wet.take(m, self: site)) hub.lanes.pumpSoon();
      case 'at':
        hub.presence.takePage(m['site'] is String ? m['site'] as String : null, m['page'], m['sheet'], m['q']);
      case 'pages':
        if (hub.state == SessionState.live) await hub.pdfs.takePages(m['a']);
      case 'renumber':
        if (hub.state == SessionState.live) await hub.pdfs.takeRenumber(m['id'], m['a']);
      case 'pdf':
        if (hub.state == SessionState.live) await hub.pdfs.takePdf(m['f']);
      case 'layout':
        if (hub.state == SessionState.live) await hub.pdfs.takeLayout(m['c']);
      case 'inkread':
        hub.readings.takeReadings(m);
      case 'checker':
        hub.readings.takeChecker(m);
      case 'inkreader':
        hub.readings.takeInkReader(m);
    }
  }

  void _maybeReportSeen() {
    if (hub.state != SessionState.live || _inFlightOps.isNotEmpty || lastSeq <= _lastSeenSent) return;
    final ch = channel;
    if (ch == null) return;
    replica.reportTexts();
    final seq = lastSeq;
    _lastSeenSent = seq;
    unawaited(_enqueueSend(ch, () async => encodeBlindFrame({'t': 'seen', 'seq': seq})).then((_) {}, onError: (Object _) {}));
  }

  void _tryWatermarkCollect() {
    if (hub.state != SessionState.live || !_isDesignatedLeader || _inFlightOps.isNotEmpty || watermark < lastSeq) return;
    hub.flushAny();
    if (replica.collectTexts(const []).isEmpty) return;
    hub.flushAny();
  }

  void _maybeUploadSnapshot({bool force = false}) {
    if (hub.state != SessionState.live || _snapshotInFlight) return;
    if (lastSeq <= snapshotSeq) return;
    final due = force || (_isDesignatedLeader && (snapshotSeq == 0 || lastSeq - snapshotSeq >= hub.timings.snapshotEveryOps));
    if (!due) return;
    unawaited(uploadSnapshot());
  }

  Future<void> uploadSnapshot() async {
    final ch = channel;
    if (ch == null || _snapshotInFlight || lastSeq <= snapshotSeq) return;
    final note = hub.holder.binding?.note() ?? hub.holder.headless;
    if (note == null) return;
    _snapshotInFlight = true;
    final targetSeq = lastSeq;
    try {
      final ops = replica.state(note, readImage: hub.imageReader, includeDeleted: true);
      final pdf = await hub.pdfs.provider?.call();
      final body = <String, Object?>{
        'ops': [for (final o in ops) o.toJson()],
        if (pdf != null) 'pdf': PdfTransfer.json(pdf),
      };
      final raw = Uint8List.fromList(utf8.encode(jsonEncode(body)));
      final sealed = await hub.box.seal(await packMessage(raw));
      await _enqueueSend(ch, () async => encodeBlindFrame({'t': 'snapshot', 'seq': targetSeq}, sealed));
    } catch (_) {
      // Another peer or next interval will retry.
    } finally {
      _snapshotInFlight = false;
    }
  }

  Future<void> _resendInFlight(PeerChannel ch) async {
    if (_inFlightOps.isEmpty) return;
    final entries = _inFlightOps.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    for (final e in entries) {
      await _enqueueSend(ch, () => _sealFrame({'t': 'op', 'client_seq': e.key}, {'ops': e.value}));
    }
  }

  Future<void> leave() async {
    final ch = channel;
    if (ch != null) {
      if (_isDesignatedLeader && lastSeq > snapshotSeq) {
        await uploadSnapshot();
      }
      try {
        await _enqueueSend(ch, () async => encodeBlindFrame({'t': 'bye'}));
      } catch (_) {
        // already gone
      }
      await ch.close();
    }
  }

  void _channelGone(PeerChannel ch) {
    if (!identical(ch, channel) || hub.state == SessionState.ended) return;
    if (_reconnecting && hub.state == SessionState.live) {
      _lostAgain = true;
      return;
    }
    if (hub.state == SessionState.live && joinTransport != null) {
      unawaited(_reconnect());
    } else if (hub.state != SessionState.reconnecting) {
      hub.hostLeft(contentTr('The connection to the host was lost'));
    }
  }

  Future<void> _reconnect() async {
    if (_reconnecting) return;
    _reconnecting = true;
    hub.setState(SessionState.reconnecting);
    final deadline = DateTime.now().add(hub.onHostLost != null ? CollabSession.giveUpOnHostAfter : CollabSession.reconnectFor);
    final backoff = Backoff(base: const Duration(seconds: 1), max: const Duration(seconds: 10));
    while (hub.state == SessionState.reconnecting && DateTime.now().isBefore(deadline)) {
      _resumed = Completer<void>();
      PeerChannel? ch;
      try {
        ch = await joinTransport!.connect();
        if (hub.state != SessionState.reconnecting) {
          await ch.close();
          break;
        }
        await connect(ch);
        await Future.any([_resumed!.future, ch.closed]).timeout(const Duration(seconds: 45));
        if (hub.state == SessionState.live) break;
      } catch (_) {
        // retry after backoff
      }
      if (hub.state != SessionState.reconnecting) break;
      if (ch != null) unawaited(ch.close().then((_) {}, onError: (Object _) {}));
      _nudge = Completer<void>();
      final nudge = _nudge!;
      await Future.any([Future<void>.delayed(backoff.next()), nudge.future]);
      if (nudge.isCompleted) backoff.reset();
    }
    _reconnecting = false;
    if (hub.state == SessionState.reconnecting) {
      hub.hostLeft(contentTr('The connection to the host was lost'));
    } else if (hub.state == SessionState.live && _lostAgain) {
      _lostAgain = false;
      unawaited(_reconnect());
    }
  }
}
