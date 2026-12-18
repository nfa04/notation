import 'dart:async';

import 'package:flutter/foundation.dart';

import '../l10n/language.dart';

/// A short, plain sentence for [error], to show a person instead of the raw exception. Messages the app wrote itself (a `StateError`
/// or `Exception` with a readable text, the app's own exception classes) are shown as they are, without the class prefix; the
/// common technical causes (no network, a timeout, an HTTP status, a file that cannot be read or written, a full disk, a broken
/// file, a missing model) get a sentence of their own; anything else becomes "Something went wrong." The raw text always goes to
/// the debug log, so nothing is lost for a bug report.
String userMessage(Object error) {
  final raw = '$error';
  debugPrint('userMessage: ${error.runtimeType}: $raw');
  return explainError(error);
}

/// The sentence of [userMessage] without the log line (for tests and for places that ask twice).
String explainError(Object error) {
  final raw = '$error';
  final type = error.runtimeType.toString();
  final low = raw.toLowerCase();
  if (error is TimeoutException || type.contains('Timeout') || low.contains('timed out') || low.contains('timeout')) return tr('The request took too long. Check the connection and try again.');
  if (type.contains('SocketException') || type.contains('ClientException') || type.contains('WebSocket') || low.contains('failed host lookup') || low.contains('connection refused') ||
      low.contains('connection reset') || low.contains('network is unreachable') || low.contains('no address associated') || low.contains('xmlhttprequest error')) {
    return tr('The server could not be reached. Check the internet connection and try again.');
  }
  final status = RegExp(r'\b(?:HTTP|status(?: code)?|error)\s*:?\s*([1-5]\d\d)\b', caseSensitive: false).firstMatch(raw)?.group(1);
  if (status != null) {
    final code = int.parse(status);
    if (code == 401 || code == 403) return tr('The server did not accept the sign-in or the key. Check them and try again.');
    if (code == 404) return tr('The server has nothing at that address.');
    if (code == 429) return tr('The service is busy or the limit is used up. Try again in a little while.');
    if (code >= 500) return tr('The server has a problem right now. Try again later.');
    if (code >= 400) return tr('The server refused the request.');
  }
  if (type.contains('OutOfMemory') || low.contains('out of memory') || low.contains('failed to allocate') || low.contains('std::bad_alloc')) {
    return tr('The device ran out of memory. Close other apps, or try with less at a time.');
  }
  if (low.contains('no space left') || low.contains('disk full') || low.contains('errno = 28')) return tr('The disk is full. Free some space and try again.');
  if (low.contains('permission denied') || low.contains('operation not permitted') || low.contains('errno = 13') || low.contains('access is denied')) {
    return tr('The app is not allowed to use that file or folder.');
  }
  if (type.contains('FileSystemException') || type.contains('PathNotFound') || low.contains('no such file') || low.contains('cannot open file') || low.contains('not found (os error')) {
    return tr('The file could not be read or written. It may have been moved or deleted.');
  }
  if (error is FormatException || type.contains('FormatException') || low.contains('unexpected character') || low.contains('invalid argument(s)') && low.contains('base64')) {
    return tr('The file or the answer is not in the form the app expected.');
  }
  if (low.contains('model') && (low.contains('not downloaded') || low.contains('not installed') || low.contains('missing') || low.contains('not found'))) {
    return tr('The model for this is not on the device yet. Download it and try again.');
  }
  if (type.contains('PlatformException') || type.contains('MissingPluginException')) return tr('This is not available on this device.');
  final technical = error is Error && error is! StateError && error is! UnsupportedError ||
      low.contains('instance of') || low.contains('null check operator') || low.contains("type '") || low.contains('dart:') || low.contains('stack trace') || low.contains('nosuchmethod');
  if (technical) return tr('Something went wrong.');
  final text = raw.replaceFirst(RegExp(r'^(?:Bad state|Exception|Unsupported operation|Invalid argument\(s\)): '), '').trim();
  if (text.isEmpty || text.length > 300) return tr('Something went wrong.');
  return text;
}
