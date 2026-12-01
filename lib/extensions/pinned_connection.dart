import 'dart:io';

import '../util/public_host.dart';
import 'extension_host.dart';

/// Turns a name into addresses (the system's lookup unless a test brings its own).
typedef HostResolver = Future<List<InternetAddress>> Function(String host);

/// Opens a connection to one address (a test records which one instead of connecting).
typedef AddressConnector = Future<ConnectionTask<Socket>> Function(InternetAddress address, int port);

/// Looks [host] up and gives the address to connect to. Refuses when ANY address the name has is one of this device or of a private
/// network (loopback, 10/8, 172.16/12, 192.168/16, 100.64/10, link-local, unique-local, multicast, unspecified, 0.0.0.0/8, and an IPv4
/// address wrapped in an IPv6 one): a name with one public and one private address is a rebinding trick, not a website.
Future<InternetAddress> checkedAddress(String host, {HostResolver? resolve}) async {
  final name = host.toLowerCase();
  final refuse = ExtensionError('This extension may not reach addresses on this device or in a private network.');
  if (name == 'localhost' || name.endsWith('.localhost') || name.endsWith('.local') || name.endsWith('.internal')) throw refuse;
  final List<InternetAddress> found;
  try {
    found = await (resolve ?? InternetAddress.lookup)(name);
  } on SocketException {
    throw ExtensionError('The address $host could not be found.');
  }
  if (found.isEmpty) throw ExtensionError('The address $host could not be found.');
  if (found.any(isPrivateAddress)) throw refuse;
  return found.first;
}

/// The function an [HttpClient] calls to open a socket. The name is looked up and checked here, and the connection goes to the very
/// address that was checked, so the name cannot be answered differently between the check and the connect (DNS rebinding).
///
/// When a connection factory is set the client uses the socket as it comes, it does no TLS of its own: so for https the raw socket to the
/// checked address is secured here, for the original host (the name is sent as SNI and the certificate is checked against it, not
/// against the address). A certificate for another name, or one that is not trusted, fails the connection. [context] is for tests.
Future<ConnectionTask<Socket>> Function(Uri, String?, int?) pinnedConnectionFactory({HostResolver? resolve, AddressConnector? connect, SecurityContext? context}) {
  return (Uri url, String? proxyHost, int? proxyPort) async {
    // (no proxy is used, see [pinnedHttpClient]: a proxy would look the name up itself)
    if (proxyHost != null) throw ExtensionError('Extensions are not sent through a proxy.');
    final address = await checkedAddress(url.host, resolve: resolve);
    final secure = url.scheme == 'https';
    final port = url.hasPort ? url.port : (secure ? 443 : 80);
    final task = await (connect ?? (a, p) => Socket.startConnect(a, p))(address, port);
    if (!secure) return task;
    return ConnectionTask.fromSocket(task.socket.then<Socket>((raw) => SecureSocket.secure(raw, host: url.host, context: context)), task.cancel);
  };
}

/// An [HttpClient] that only connects to checked addresses, and does not use a proxy of the system.
HttpClient pinnedHttpClient({HostResolver? resolve, AddressConnector? connect, SecurityContext? context}) {
  return HttpClient()
    ..autoUncompress = true
    ..findProxy = ((_) => 'DIRECT')
    ..connectionFactory = pinnedConnectionFactory(resolve: resolve, connect: connect, context: context);
}
