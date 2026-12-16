import 'dart:async';
import 'dart:typed_data';

import 'package:notation_content/collab/blind_frame.dart';
import 'package:notation_content/collab/invite.dart';
import 'package:notation_content/collab/session.dart';
import 'package:notation_content/collab/transport.dart';
import 'package:test/test.dart';

class _MemPipe implements PeerChannel {
  final _in = StreamController<Uint8List>();
  final _closed = Completer<void>();
  void Function(Uint8List)? onSend;

  void push(Uint8List d) => _in.add(d);

  @override
  Stream<Uint8List> get messages => _in.stream;

  @override
  Future<void> send(Uint8List message) async => onSend?.call(message);

  @override
  Future<String> binding() async => 'mem';

  @override
  Future<void> get closed => _closed.future;

  @override
  Future<void> close() async {
    if (!_closed.isCompleted) _closed.complete();
    if (!_in.isClosed) await _in.close();
  }
}

void main() {
  test('BlindLink join receives welcome', () async {
    final invite = SessionInvite.create('ws://localhost:1');
    final pipe = _MemPipe();
    final receivedHeaders = <Map<String, Object?>>[];
    pipe.onSend = (bytes) {
      final f = decodeBlindFrame(bytes);
      receivedHeaders.add(f!.header);
      if (f.header['t'] == 'hello') {
        pipe.push(encodeBlindFrame({
          't': 'welcome',
          'peer_id': f.header['peer_id'],
          'resume_token': 'tok',
          'seq': 0,
          'snapshot_seq': 0,
          'peers': [f.header['peer_id']],
          'watermark': 0,
          'need_snapshot': false,
        }));
      }
    };
    final welcomed = Completer<Welcome>();
    final s = await CollabSession.joinBlind(
      invite,
      _SingleTransport(pipe),
      name: 'Alice',
      onWelcome: welcomed.complete,
    );
    final w = await welcomed.future.timeout(const Duration(seconds: 2));
    expect(w.note, isNotNull);
    expect(s.state, SessionState.live);
    await s.end();
    s.dispose();
  });
}

class _SingleTransport implements JoinTransport {
  final PeerChannel ch;
  _SingleTransport(this.ch);
  @override
  void Function(String stage)? onStage;
  @override
  Future<PeerChannel> connect() async => ch;
}
