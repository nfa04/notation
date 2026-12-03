import 'dart:async';
import 'dart:io';

import '../l10n/language.dart';

/// What a sign-in on a computer waits for (see [LoopbackRedirect]; a test puts its own).
abstract interface class RedirectListener {
  int get port;
  Future<Uri> get redirect;
  Future<void> close();
}

/// The return address of a sign-in on a computer, for services that do not allow an address of the app's own (Google: a "Desktop app"
/// client has to return to `http://127.0.0.1:<port>`): listens on this device only, for one request, answers it with a small page that
/// says the person may go back to the app, and hands the address that was asked for to whoever waits for [redirect]. It is closed after
/// that, or after [wait].
class LoopbackRedirect implements RedirectListener {
  final HttpServer _server;
  final _done = Completer<Uri>();
  Timer? _timer;

  LoopbackRedirect._(this._server, Duration wait) {
    _timer = Timer(wait, () => close());
    _server.listen(_handle, onError: (_) {}, cancelOnError: false);
  }

  /// Listens on a free port of the loopback address.
  static Future<LoopbackRedirect> start({Duration wait = const Duration(minutes: 5)}) async =>
      LoopbackRedirect._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0), wait);

  @override
  int get port => _server.port;

  /// The address the browser came back to (with `code` and `state`, or `error`). Never completes when closed without an answer.
  @override
  Future<Uri> get redirect => _done.future;

  /// Whether [uri] (path and query of a request) is a return of a sign-in: the service sends `code` or `error` and always the `state`.
  static bool isReturn(Uri uri) =>
      uri.path == '/' && uri.queryParameters.containsKey('state') && (uri.queryParameters.containsKey('code') || uri.queryParameters.containsKey('error'));

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    if (request.method != 'GET' || !isReturn(request.uri) || _done.isCompleted) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    final failed = request.uri.queryParameters['error'] != null;
    response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.html
      ..write('<!doctype html><meta charset="utf-8"><title>Notation</title>'
          '<body style="font-family:sans-serif;margin:3em"><p>'
          '${failed ? _escape(tr('Signing in failed: {why}', {'why': request.uri.queryParameters['error_description'] ?? request.uri.queryParameters['error']})) : _escape(tr('You are signed in. You can close this tab and go back to Notation.'))}'
          '</p></body>');
    await response.close();
    _done.complete(Uri.parse('http://127.0.0.1:$port').resolveUri(request.uri));
    await close();
  }

  static String _escape(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

  @override
  Future<void> close() async {
    _timer?.cancel();
    await _server.close(force: true);
  }
}
