import 'dart:async';

import 'package:dio/dio.dart' show DioException, DioExceptionType;
import 'package:flutter/foundation.dart';

import '../cloudsync/cloud_folder.dart' show CloudFolderException;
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
  if (error is DioException) {
    final code = error.response?.statusCode;
    if (code != null) return explainError(CloudFolderException(error.message ?? '', code));
    if (error.type == DioExceptionType.badCertificate) return _certificateProblem();
    if (error.type == DioExceptionType.connectionTimeout || error.type == DioExceptionType.sendTimeout || error.type == DioExceptionType.receiveTimeout) {
      return tr('The request took too long. Check the connection and try again.');
    }
    if (error.error != null && error.error is! DioException) return explainError(error.error!);
    return tr('The server could not be reached. Check the internet connection and try again.');
  }
  if (type.contains('HandshakeException') || type.contains('TlsException') || low.contains('certificate_verify_failed') || low.contains('certificate verify failed') ||
      low.contains('self signed certificate') || low.contains('self-signed certificate') || low.contains('certificate has expired') || low.contains('bad certificate')) {
    return _certificateProblem();
  }
  if (error is CloudFolderException && error.status != null) {
    final code = error.status!;
    if (code == 401 || code == 403) return tr('The cloud service did not accept the sign-in. Sign in again in the settings under Sync and sharing.');
    if (code == 404) return tr('The sync folder was moved or deleted. Choose the folder again in the settings under Sync and sharing.');
    if (code == 412) return tr('The file was changed on another device meanwhile. The sync tries again by itself.');
    if (code == 423) return tr('The file is locked on the cloud service right now. The sync tries again later.');
    if (code == 507) return tr('The cloud storage is full. Free some space there, or choose another folder.');
  }
  if (low.contains('quota') || low.contains('insufficient storage') || low.contains('storage is full') || low.contains('out of storage')) {
    return tr('The cloud storage is full. Free some space there, or choose another folder.');
  }
  if (error is TimeoutException || type.contains('Timeout') || low.contains('timed out') || low.contains('timeout')) return tr('The request took too long. Check the connection and try again.');
  if (type.contains('SocketException') || type.contains('ClientException') || type.contains('WebSocket') || low.contains('failed host lookup') || low.contains('connection refused') ||
      low.contains('connection reset') || low.contains('network is unreachable') || low.contains('no address associated') || low.contains('xmlhttprequest error')) {
    return tr('The server could not be reached. Check the internet connection and try again.');
  }
  final status = RegExp(r'\b(?:HTTP|status(?: code)?|error)\s*:?\s*([1-5]\d\d)\b', caseSensitive: false).firstMatch(raw)?.group(1);
  if (status != null) {
    final code = int.parse(status);
    if (code == 401 || code == 403) return tr('The server did not accept the sign-in or the key. Check them and try again.');
    if (code == 412) return tr('The file was changed on another device meanwhile. The sync tries again by itself.');
    if (code == 423) return tr('The file is locked on the cloud service right now. The sync tries again later.');
    if (code == 507) return tr('The cloud storage is full. Free some space there, or choose another folder.');
    if (code == 404) return tr('The server has nothing at that address.');
    if (code == 429) return tr('The service is busy or the limit is used up. Try again in a little while.');
    if (code >= 500) return tr('The server has a problem right now. Try again later.');
    if (code >= 400) return tr('The server refused the request.');
  }
  if (type.contains('OutOfMemory') || low.contains('out of memory') || low.contains('failed to allocate') || low.contains('std::bad_alloc')) {
    return tr('The device ran out of memory. Close other apps, or try with less at a time.');
  }
  if (low.contains('webdav') && (low.contains('propfind') || low.contains('multistatus') || low.contains('xml') || low.contains('unexpected'))) {
    return tr('The WebDAV server answered in a way the app did not understand. Check the address and the folder in the settings under Sync and sharing.');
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

String _certificateProblem() => tr('The secure connection could not be checked: the server certificate is not trusted or has expired. Check the address and the date on this device.');
