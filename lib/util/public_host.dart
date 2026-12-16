import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;

import '../l10n/language.dart';

/// Whether [a] is an address of this device or of a private network (loopback, link-local, 10/8, 172.16/12, 192.168/16, 100.64/10,
/// fc00::/7, an IPv4 address inside an IPv6 one): a page on the web has no business there.
bool isPrivateAddress(InternetAddress a) {
  final r = a.rawAddress;
  if (r.length == 16) {
    final mapped = r.sublist(0, 10).every((b) => b == 0) && r[10] == 0xff && r[11] == 0xff;
    if (mapped) return isPrivateAddress(InternetAddress.fromRawAddress(Uint8List.fromList(r.sublist(12))));
    if (r.every((b) => b == 0) || (r.sublist(0, 15).every((b) => b == 0) && r[15] == 1)) return true; // :: and ::1
    // NAT64 (64:ff9b::/96) carries an IPv4 address in its last four bytes
    if (r[0] == 0x00 && r[1] == 0x64 && r[2] == 0xff && r[3] == 0x9b && r.sublist(4, 12).every((b) => b == 0)) {
      return isPrivateAddress(InternetAddress.fromRawAddress(Uint8List.fromList(r.sublist(12))));
    }
    return r[0] == 0xff || (r[0] & 0xfe) == 0xfc || (r[0] == 0xfe && (r[1] & 0xc0) == 0x80); // ff00::/8, fc00::/7, fe80::/10
  }
  return r[0] == 0 ||
      r[0] == 10 ||
      r[0] == 127 ||
      (r[0] == 100 && r[1] >= 64 && r[1] < 128) ||
      r[0] >= 224 || // multicast, reserved, broadcast
      (r[0] == 198 && (r[1] == 18 || r[1] == 19)) || // benchmarking
      (r[0] == 192 && r[1] == 0 && r[2] == 0) ||
      (r[0] == 169 && r[1] == 254) ||
      (r[0] == 172 && r[1] >= 16 && r[1] < 32) ||
      (r[0] == 192 && r[1] == 168);
}

/// Turns a name into addresses (the system's lookup unless a test brings its own).
typedef HostResolver = Future<List<InternetAddress>> Function(String host);

/// Opens a connection to one address (a test records which one instead of connecting).
typedef AddressConnector = Future<ConnectionTask<Socket>> Function(InternetAddress address, int port);

const _privateHostMessage = 'Pages on this device or in a private network cannot be saved.';
const _unreachableHostMessage = 'The server could not be reached. Check the internet connection and try again.';

/// Resolves [host] (or parses it when it is an IP literal) and returns the public address to connect to.
/// Fails closed on any private/local address, empty result, or lookup failure ([SocketException]).
Future<InternetAddress> resolvePublicAddress(String host, {HostResolver? resolve}) async {
  final name = host.toLowerCase();
  final refuse = StateError(tr(_privateHostMessage));
  if (name.isEmpty || name == 'localhost' || name.endsWith('.localhost') || name.endsWith('.local') || name.endsWith('.internal')) {
    throw refuse;
  }
  final literal = InternetAddress.tryParse(name);
  if (literal != null) {
    if (isPrivateAddress(literal)) throw refuse;
    return literal;
  }
  final List<InternetAddress> found;
  try {
    found = await (resolve ?? InternetAddress.lookup)(name);
  } on SocketException {
    throw StateError(tr(_unreachableHostMessage));
  }
  if (found.isEmpty) {
    throw StateError(tr(_unreachableHostMessage));
  }
  if (found.any(isPrivateAddress)) throw refuse;
  return found.first;
}

/// Throws [StateError] if the host of [url] is, or names, an address of this device or of a private network, or cannot be resolved.
Future<void> checkPublicHost(Uri url, {HostResolver? lookup}) async {
  if (kIsWeb) {
    final host = url.host.toLowerCase();
    final refuse = StateError(tr(_privateHostMessage));
    if (host.isEmpty || host == 'localhost' || host.endsWith('.localhost') || host.endsWith('.local') || host.endsWith('.internal')) throw refuse;
    final literal = InternetAddress.tryParse(host);
    if (literal != null && isPrivateAddress(literal)) throw refuse;
    return; // (a browser makes the request, and has its own rules)
  }
  await resolvePublicAddress(url.host, resolve: lookup);
}

/// A connection factory that validates [url.host] once per connection and connects directly to the validated public address,
/// securing HTTPS sockets with the original host for SNI and certificate verification.
Future<ConnectionTask<Socket>> Function(Uri, String?, int?) publicConnectionFactory({
  HostResolver? resolve,
  AddressConnector? connect,
  SecurityContext? context,
}) {
  return (Uri url, String? proxyHost, int? proxyPort) async {
    if (proxyHost != null) throw StateError(tr(_privateHostMessage));
    final address = await resolvePublicAddress(url.host, resolve: resolve);
    final secure = url.scheme == 'https';
    final port = url.hasPort ? url.port : (secure ? 443 : 80);
    final task = await (connect ?? Socket.startConnect)(address, port);
    if (!secure) return task;
    return ConnectionTask.fromSocket(
      task.socket.then<Socket>((raw) => SecureSocket.secure(raw, host: url.host, context: context)),
      task.cancel,
    );
  };
}

/// An [HttpClient] that resolves and validates hosts once per connection, connects directly to the validated public IP,
/// and bypasses any system proxy (`DIRECT`).
HttpClient publicPinnedHttpClient({
  HostResolver? resolve,
  AddressConnector? connect,
  SecurityContext? context,
}) {
  return HttpClient()
    ..autoUncompress = true
    ..findProxy = ((_) => 'DIRECT')
    ..connectionFactory = publicConnectionFactory(resolve: resolve, connect: connect, context: context);
}
