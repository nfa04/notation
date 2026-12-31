import 'dart:typed_data';

import 'package:dio/dio.dart';

/// A transport in front of the fake services that can turn the account away or lose a connection in the middle of an upload.
class FaultyAdapter implements HttpClientAdapter {
  final HttpClientAdapter inner;
  FaultyAdapter([HttpClientAdapter? inner]) : inner = inner ?? HttpClientAdapter();

  /// Every request to the service is answered 401 (the address that renews a sign-in still answers).
  bool refuse = false;

  /// A request that sends more than this is read half way and then the connection drops: the service never gets it.
  int? cutUploadsOver;

  int cuts = 0;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    if (refuse && !options.uri.path.contains('token')) {
      await requestStream?.drain<void>();
      return ResponseBody.fromString('{"error":"unauthorized","error_summary":"invalid_access_token/","message":"unauthorized"}', 401, headers: {
        Headers.contentTypeHeader: ['application/json'],
      });
    }
    final limit = cutUploadsOver;
    if (limit == null || requestStream == null) return inner.fetch(options, requestStream, cancelFuture);
    final body = BytesBuilder();
    await for (final chunk in requestStream) {
      body.add(chunk);
      if (body.length > limit) {
        cuts++;
        throw DioException.connectionError(requestOptions: options, reason: 'the connection dropped');
      }
    }
    return inner.fetch(options, Stream.value(body.takeBytes()), cancelFuture);
  }

  @override
  void close({bool force = false}) => inner.close(force: force);
}
