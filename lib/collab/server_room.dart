import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../l10n/language.dart';
import 'package:notation_content/collab/backoff.dart';
import 'notation_server_account.dart';
import 'package:notation_content/collab/transport.dart';

/// The live session of a note that a Notation server hosts itself (a readable account): the guest side. The server's host worker is the
/// host of the session; this device joins it like any guest, over one binary WebSocket per link to `<server>/api/room/<path>`. The frames
/// are the session's sealed messages, one per WebSocket frame; the server never interprets them.

/// How a WebSocket is opened (a test gives a fake one). [protocols] holds the `notation-token.<token>` subprotocol: browsers cannot set
/// a header on a WebSocket, so the token travels as the subprotocol on every platform (the server echoes it).
typedef RoomSocketOpener = WebSocketChannel Function(Uri uri, Iterable<String> protocols);

WebSocketChannel _defaultOpener(Uri uri, Iterable<String> protocols) => WebSocketChannel.connect(uri, protocols: protocols);

/// Derives the 32-byte session secret for a blind-mode room from the profile's [cloudKey] and [path].
Future<Uint8List> deriveBlindRoomKey(Uint8List cloudKey, String path) async {
  final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  final key = await hkdf.deriveKey(secretKey: SecretKey(cloudKey), nonce: const [], info: utf8.encode('notation-server blind-room v1\n$path'));
  return Uint8List.fromList(await key.extractBytes());
}

/// The subprotocol that carries the device token.
String tokenSubprotocol(String token) => 'notation-token.$token';

/// The WebSocket address of a server for a http(s) [address] (`https://host` gives `wss://host`).
String webSocketAddress(String address) => address.replaceFirst(RegExp(r'^http', caseSensitive: false), 'ws');

/// The address of the room of the note at store path [path] on [address] (a normalised http(s) address).
Uri roomUri(String address, String path, {String? roomPath}) {
  final base = webSocketAddress(address);
  if (roomPath != null && roomPath.startsWith('/')) {
    // (the server says where; it is relative to the host, and a server under a path prefix keeps its prefix)
    final u = Uri.parse(base);
    final prefix = u.path.endsWith('/') ? u.path.substring(0, u.path.length - 1) : u.path;
    return u.replace(path: roomPath.startsWith(prefix) && prefix.isNotEmpty ? roomPath : '$prefix$roomPath');
  }
  final segments = [for (final s in path.split('/')) if (s.isNotEmpty) s];
  final u = Uri.parse(base);
  return u.replace(pathSegments: [...u.pathSegments.where((s) => s.isNotEmpty), 'api', 'room', ...segments]);
}

/// A room that could not be entered, with words for the person. [retry]: it may work in a moment (the worker is restarting, the room is
/// full); otherwise asking again will not help.
class ServerRoomException extends ServerException {
  final bool retry;
  const ServerRoomException(String message, {this.retry = false, int? status, String? code}) : super(message, status, code);
}

/// The words for an upgrade the server answered with an HTTP status instead.
ServerRoomException roomRefusal(Object error) {
  final text = '$error';
  final m = RegExp(r'\b(401|404|409|422|429|503|507)\b').firstMatch(text);
  final status = m == null ? null : int.parse(m.group(1)!);
  return switch (status) {
    401 => ServerRoomException(tr('This device is not signed in to the server (any more). Sign in again.'), status: 401),
    404 => ServerRoomException(tr('The server has no such note.'), status: 404),
    409 => ServerRoomException(tr('Live sessions on the server need a readable account.'), status: 409, code: 'blind_account'),
    422 => ServerRoomException(tr('The server could not open that note.'), status: 422),
    429 => ServerRoomException(tr('The server is busy. Try again in a moment.'), retry: true, status: 429),
    503 => ServerRoomException(tr('The live service of the server is starting again. Try again in a moment.'), retry: true, status: 503),
    507 => ServerRoomException(tr('Your space on the server is full.'), status: 507),
    _ => ServerRoomException(tr('Could not reach the server: {error}', {'error': text.replaceFirst('WebSocketChannelException: ', '')}), retry: true),
  };
}

/// One link to the room of a note, as a [PeerChannel]: every message is one binary frame, unchanged. A text frame is not part of the
/// protocol and is dropped.
class ServerRoomChannel implements PeerChannel {
  final WebSocketChannel _socket;
  final Uri uri;
  final _messages = StreamController<Uint8List>();
  final _closed = Completer<void>();
  bool _gone = false;

  ServerRoomChannel._(this._socket, this.uri) {
    _socket.stream.listen(
      (data) {
        if (data is Uint8List) {
          if (!_messages.isClosed) _messages.add(data);
        } else if (data is List<int>) {
          if (!_messages.isClosed) _messages.add(Uint8List.fromList(data));
        }
      },
      onDone: _end,
      onError: (Object _) => _end(),
    );
  }

  /// Opens the room link. Throws a [ServerRoomException] when the server refuses (the token, a blind account, no such note...) or
  /// cannot be reached in [timeout].
  static Future<ServerRoomChannel> open(Uri uri, String token, {RoomSocketOpener? opener, Duration timeout = const Duration(seconds: 12)}) async {
    final socket = (opener ?? _defaultOpener)(uri, [tokenSubprotocol(token)]);
    try {
      await socket.ready.timeout(timeout);
    } on TimeoutException {
      unawaited(socket.sink.close().then((_) {}, onError: (Object _) {}));
      throw ServerRoomException(tr('No answer from {host}', {'host': uri.host}), retry: true);
    } catch (e) {
      unawaited(socket.sink.close().then((_) {}, onError: (Object _) {}));
      throw roomRefusal(e);
    }
    return ServerRoomChannel._(socket, uri);
  }

  /// The close code the server ended the link with (1013: try again; 1008: policy; 1001: going away), once it is closed.
  int? get closeCode => _socket.closeCode;

  /// Whether the server asked for another try in a moment (the worker restarts, the link was too slow, the room closed).
  bool get serverAskedToRetry => closeCode == 1013;

  void _end() {
    if (_gone) return;
    _gone = true;
    if (!_closed.isCompleted) _closed.complete();
    if (!_messages.isClosed) unawaited(_messages.close());
  }

  @override
  Stream<Uint8List> get messages => _messages.stream;

  @override
  Future<void> send(Uint8List message) async {
    if (_gone) throw StateError('the link is closed');
    _socket.sink.add(message);
  }

  /// The server is the host and ends the encryption of the session itself; there is nobody in between to tell apart.
  @override
  Future<String> binding() async => 'server-room:${uri.authority}';

  @override
  Future<void> get closed => _closed.future;

  @override
  Future<void> close() async {
    if (_gone) return;
    _end();
    try {
      await _socket.sink.close(1000);
    } catch (_) {
      // already gone
    }
  }
}

/// [JoinTransport] for the room of a note on the Notation server: makes a [ServerRoomChannel] (again after every loss: [GuestLink]
/// asks for a new one, with its own waits, and resumes the session with the token the host gave it, or, when the worker has restarted
/// and forgot it, is welcomed again and merges). A link the server closed with 1013 is not tried again at once: the worker is
/// restarting, so [restartWait] passes first.
class ServerRoomJoin implements JoinTransport {
  @override
  void Function(String stage)? onStage;

  final Uri uri;

  /// The token of this device, asked for at every connection (the person may have signed in again).
  final String? Function() token;
  final RoomSocketOpener? opener;

  /// How many times the first connection is tried when the server says "later" (not the ones after a loss: the guest loop makes those).
  final int attempts;
  final Duration restartWait;
  final Backoff _backoff;
  ServerRoomChannel? _last;

  ServerRoomJoin(this.uri, this.token,
      {this.opener, this.attempts = 3, this.restartWait = const Duration(seconds: 2), Backoff? backoff})
      : _backoff = backoff ?? Backoff(base: const Duration(milliseconds: 500), max: const Duration(seconds: 5));

  @override
  Future<PeerChannel> connect() async {
    final before = _last;
    if (before != null && before.serverAskedToRetry) await Future<void>.delayed(restartWait);
    Object? last;
    for (var i = 0; i < attempts; i++) {
      final t = token();
      if (t == null) throw ServerRoomException(tr('This device is not signed in to the server (any more). Sign in again.'), status: 401);
      onStage?.call(tr('Connecting to the server...'));
      try {
        final channel = await ServerRoomChannel.open(uri, t, opener: opener);
        _backoff.reset();
        return _last = channel;
      } on ServerRoomException catch (e) {
        if (!e.retry) rethrow;
        last = e;
        if (i + 1 < attempts) await Future<void>.delayed(_backoff.next());
      }
    }
    throw last!;
  }
}
