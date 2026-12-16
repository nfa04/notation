import 'dart:io';

import '../l10n/language.dart';
import '../util/public_host.dart';
import 'extension_host.dart';

export '../util/public_host.dart' show AddressConnector, HostResolver;

ExtensionError _toExtensionError(StateError e, String host) {
  final refused = e.message == tr('Pages on this device or in a private network cannot be saved.');
  return ExtensionError(refused ? 'This extension may not reach addresses on this device or in a private network.' : 'The address $host could not be found.');
}

/// Looks [host] up and gives the address to connect to. Refuses when ANY address the name has is one of this device or of a private
/// network (loopback, 10/8, 172.16/12, 192.168/16, 100.64/10, link-local, unique-local, multicast, unspecified, 0.0.0.0/8, and an IPv4
/// address wrapped in an IPv6 one): a name with one public and one private address is a rebinding trick, not a website.
Future<InternetAddress> checkedAddress(String host, {HostResolver? resolve}) async {
  try {
    return await resolvePublicAddress(host, resolve: resolve);
  } on StateError catch (e) {
    throw _toExtensionError(e, host);
  }
}

/// The function an [HttpClient] calls to open a socket. The name is looked up and checked here, and the connection goes to the very
/// address that was checked, so the name cannot be answered differently between the check and the connect (DNS rebinding).
///
/// When a connection factory is set the client uses the socket as it comes, it does no TLS of its own: so for https the raw socket to the
/// checked address is secured here, for the original host (the name is sent as SNI and the certificate is checked against it, not
/// against the address). A certificate for another name, or one that is not trusted, fails the connection. [context] is for tests.
Future<ConnectionTask<Socket>> Function(Uri, String?, int?) pinnedConnectionFactory({HostResolver? resolve, AddressConnector? connect, SecurityContext? context}) {
  final open = publicConnectionFactory(resolve: resolve, connect: connect, context: context);
  return (Uri url, String? proxyHost, int? proxyPort) async {
    // (no proxy is used, see [pinnedHttpClient]: a proxy would look the name up itself)
    if (proxyHost != null) throw ExtensionError('Extensions are not sent through a proxy.');
    try {
      return await open(url, proxyHost, proxyPort);
    } on StateError catch (e) {
      throw _toExtensionError(e, url.host);
    }
  };
}

/// An [HttpClient] that only connects to checked addresses, and does not use a proxy of the system.
HttpClient pinnedHttpClient({HostResolver? resolve, AddressConnector? connect, SecurityContext? context}) {
  return HttpClient()
    ..autoUncompress = true
    ..findProxy = ((_) => 'DIRECT')
    ..connectionFactory = pinnedConnectionFactory(resolve: resolve, connect: connect, context: context);
}
