import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:notes/collab/blind_frame.dart';
import 'package:notes/collab/transport.dart';

class LoggedBlindOp {
  final int seq;
  final String from;
  final Uint8List payload;
  LoggedBlindOp(this.seq, this.from, this.payload);
}

class _ServerPeer {
  final int connId;
  final String peerId;
  final _MemoryChannel channel;
  int seenSeq;
  _ServerPeer(this.connId, this.peerId, this.channel, this.seenSeq);
}

class _MemoryChannel implements PeerChannel {
  final _in = StreamController<Uint8List>();
  final _closed = Completer<void>();
  bool _isClosed = false;
  void Function(Uint8List data)? onOutgoing;
  void Function()? onCloseCallback;

  void pushIncoming(Uint8List data) {
    if (!_isClosed && !_in.isClosed) _in.add(data);
  }

  void sendToPeer(Uint8List data) {
    if (!_isClosed) onOutgoing?.call(data);
  }

  @override
  Stream<Uint8List> get messages => _in.stream;

  @override
  Future<void> send(Uint8List message) async {
    if (_isClosed) throw StateError('closed');
    onOutgoing?.call(message);
  }

  @override
  Future<String> binding() async => 'fake-blind';

  @override
  Future<void> get closed => _closed.future;

  @override
  Future<void> close() async {
    if (_isClosed) return;
    _isClosed = true;
    if (!_closed.isCompleted) _closed.complete();
    if (!_in.isClosed) await _in.close();
    onCloseCallback?.call();
  }
}

/// In-process Dart fake of the Rust `/api/blind-room/{path}` server for deterministic testing.
class FakeBlindServer {
  final int snapshotIntervalOps;
  final int maxPeers;
  int currentSeq = 0;
  int snapshotSeq = 0;
  Uint8List? snapshotPayload;
  int lastWatermark = 0;
  int _nextConnId = 1;

  /// How many of the next changes are not sent to a peer (by its id), as when the server's queue for it is full; later ones are.
  final Map<String, int> leaveOut = {};

  /// Whether snapshots are kept (false: as when the file of one is gone from the disk).
  bool keepsSnapshots = true;

  final List<LoggedBlindOp> opLog = [];
  final List<_ServerPeer> _peers = [];
  final List<Uint8List> allWireFrames = [];

  FakeBlindServer({this.snapshotIntervalOps = 50, this.maxPeers = 8});

  Set<String> get connectedPeerIds => {for (final p in _peers) p.peerId};

  PeerChannel acceptConnection() {
    final clientSide = _MemoryChannel();
    final serverSide = _MemoryChannel();

    clientSide.onOutgoing = (d) {
      allWireFrames.add(d);
      serverSide.pushIncoming(d);
    };
    serverSide.onOutgoing = (d) {
      allWireFrames.add(d);
      clientSide.pushIncoming(d);
    };
    clientSide.onCloseCallback = () => unawaited(serverSide.close());
    serverSide.onCloseCallback = () => unawaited(clientSide.close());

    _attachServerPeer(serverSide);
    return clientSide;
  }

  Future<void> cutAll() async {
    for (final p in List.of(_peers)) {
      await p.channel.close();
    }
  }

  void _attachServerPeer(_MemoryChannel ch) {
    _ServerPeer? current;
    Future<void> queue = Future.value();

    void handleFrame(Uint8List bytes) {
      final frame = decodeBlindFrame(bytes);
      if (frame == null) {
        unawaited(ch.close());
        return;
      }
      final hdr = frame.header;
      final type = hdr['t'];
      if (current == null) {
        if (type != 'hello' || hdr['peer_id'] is! String) {
          unawaited(ch.close());
          return;
        }
        final peerId = hdr['peer_id'] as String;
        final rawLast = (hdr['last_seq'] as num?)?.toInt() ?? 0;
        final alreadyIn = _peers.any((p) => p.peerId == peerId);
        if (!alreadyIn && _peers.length >= maxPeers) {
          unawaited(ch.close());
          return;
        }
        final effectiveLast = rawLast > currentSeq ? 0 : rawLast;
        final needSnap = snapshotSeq > 0 && (effectiveLast == 0 || effectiveLast < snapshotSeq);
        final int opsAfter;
        if (needSnap && snapshotPayload != null) {
          ch.sendToPeer(encodeBlindFrame({'t': 'snapshot', 'seq': snapshotSeq}, snapshotPayload));
          opsAfter = snapshotSeq;
        } else {
          opsAfter = effectiveLast;
        }
        for (final op in opLog) {
          if (op.seq > opsAfter) {
            ch.sendToPeer(encodeBlindFrame({'t': 'op', 'seq': op.seq, 'from': op.from}, op.payload));
          }
        }
        _peers.removeWhere((p) => p.peerId == peerId);
        final peer = _ServerPeer(_nextConnId++, peerId, ch, effectiveLast);
        _peers.add(peer);
        current = peer;
        lastWatermark = _peers.map((p) => p.seenSeq).reduce(min);
        final peersList = [for (final p in _peers) p.peerId];
        final needUpload = (snapshotSeq == 0 && currentSeq > 0) || (currentSeq - snapshotSeq >= snapshotIntervalOps);
        ch.sendToPeer(encodeBlindFrame({
          't': 'welcome',
          'peer_id': peerId,
          'resume_token': 'tok-${peer.connId}',
          'seq': currentSeq,
          'snapshot_seq': snapshotSeq,
          'peers': peersList,
          'watermark': lastWatermark,
          'need_snapshot': needUpload,
        }));
        final joined = encodeBlindFrame({'t': 'peer_joined', 'peer_id': peerId, 'peers': peersList});
        for (final other in _peers) {
          if (other.connId != peer.connId) other.channel.sendToPeer(joined);
        }
        return;
      }

      final me = current!;
      if (!_peers.any((p) => p.connId == me.connId)) return;

      switch (type) {
        case 'op':
          if (frame.payload.isEmpty) return;
          final seq = ++currentSeq;
          opLog.add(LoggedBlindOp(seq, me.peerId, Uint8List.fromList(frame.payload)));
          me.channel.sendToPeer(encodeBlindFrame({
            't': 'ack',
            'seq': seq,
            if (hdr['client_seq'] != null) 'client_seq': hdr['client_seq'],
          }));
          final out = encodeBlindFrame({'t': 'op', 'seq': seq, 'from': me.peerId}, frame.payload);
          for (final other in _peers) {
            if (other.connId == me.connId) continue;
            final left = leaveOut[other.peerId] ?? 0;
            if (left > 0) {
              leaveOut[other.peerId] = left - 1;
            } else {
              other.channel.sendToPeer(out);
            }
          }
        case 'ephemeral':
          if (frame.payload.isEmpty) return;
          final out = encodeBlindFrame({'t': 'ephemeral', 'from': me.peerId}, frame.payload);
          for (final other in _peers) {
            if (other.connId != me.connId) other.channel.sendToPeer(out);
          }
        case 'seen':
          final seq = ((hdr['seq'] as num?)?.toInt() ?? 0).clamp(0, currentSeq);
          if (seq > me.seenSeq) me.seenSeq = seq;
          final minSeen = _peers.isEmpty ? 0 : _peers.map((p) => p.seenSeq).reduce(min);
          if (minSeen > lastWatermark) {
            lastWatermark = minSeen;
            final wmFrame = encodeBlindFrame({'t': 'watermark', 'seq': minSeen});
            for (final p in _peers) {
              p.channel.sendToPeer(wmFrame);
            }
          }
        case 'snapshot':
          final seq = (hdr['seq'] as num?)?.toInt() ?? 0;
          if (seq > currentSeq || frame.payload.isEmpty || !keepsSnapshots) return;
          if (seq <= snapshotSeq) {
            me.channel.sendToPeer(encodeBlindFrame({'t': 'snapshot_ok', 'seq': snapshotSeq}));
            return;
          }
          snapshotSeq = seq;
          snapshotPayload = Uint8List.fromList(frame.payload);
          opLog.removeWhere((o) => o.seq <= seq);
          me.channel.sendToPeer(encodeBlindFrame({'t': 'snapshot_ok', 'seq': seq}));
          final saved = encodeBlindFrame({'t': 'snapshot_saved', 'seq': seq});
          for (final other in _peers) {
            if (other.connId != me.connId) other.channel.sendToPeer(saved);
          }
        case 'bye':
          unawaited(ch.close());
      }
    }

    ch.messages.listen(
      (data) {
        queue = queue.then((_) => handleFrame(data)).catchError((Object e, StackTrace st) {
          // ignore: avoid_print
          print('FakeBlindServer error: $e\n$st');
        });
      },
      onDone: () {
        queue = queue.then((_) {
          final me = current;
          if (me == null) return;
          final idx = _peers.indexWhere((p) => p.connId == me.connId);
          if (idx < 0) return;
          _peers.removeAt(idx);
          if (_peers.isEmpty) return;
          final peersList = [for (final p in _peers) p.peerId];
          final left = encodeBlindFrame({'t': 'peer_left', 'peer_id': me.peerId, 'peers': peersList});
          for (final p in _peers) {
            p.channel.sendToPeer(left);
          }
          final minSeen = _peers.map((p) => p.seenSeq).reduce(min);
          if (minSeen > lastWatermark) {
            lastWatermark = minSeen;
            final wm = encodeBlindFrame({'t': 'watermark', 'seq': minSeen});
            for (final p in _peers) {
              p.channel.sendToPeer(wm);
            }
          }
        });
      },
    );
  }
}

/// Flaky [JoinTransport] for a blind-room client, mirroring `Link` in `flaky_network.dart`.
class BlindClientLink implements JoinTransport {
  final FakeBlindServer server;
  final Random random;
  bool down = false;
  bool silent = false;
  int slowMs = 0;
  final List<PeerChannel> _open = [];
  int _cuts = 0;

  BlindClientLink(this.server, this.random);

  @override
  void Function(String stage)? onStage;

  @override
  Future<PeerChannel> connect() async {
    if (down) throw StateError('no network');
    final cutsBefore = _cuts;
    final inner = server.acceptConnection();
    final wrapped = _FlakyBlindChannel(inner, this, 10);
    _open.add(wrapped);
    unawaited(inner.closed.then((_) => _open.remove(wrapped)));
    if (_cuts != cutsBefore) unawaited(wrapped.close());
    return wrapped;
  }

  Future<void> cut() async {
    _cuts++;
    for (final c in List.of(_open)) {
      await c.close();
    }
  }
}

class _FlakyBlindChannel implements PeerChannel {
  final PeerChannel inner;
  final BlindClientLink link;
  final int jitterMs;
  _FlakyBlindChannel(this.inner, this.link, this.jitterMs);

  @override
  Stream<Uint8List> get messages => inner.messages.where((_) => !link.silent);

  @override
  Future<void> send(Uint8List message) async {
    final r = link.random.nextInt(jitterMs + 1);
    if (r > 0) await Future<void>.delayed(Duration(milliseconds: r));
    if (link.slowMs > 0) await Future<void>.delayed(Duration(milliseconds: link.slowMs));
    if (link.silent) return;
    await inner.send(message);
  }

  @override
  Future<String> binding() => inner.binding();

  @override
  Future<void> get closed => inner.closed;

  @override
  Future<void> close() => inner.close();
}
