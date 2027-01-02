import 'dart:io';
import 'dart:typed_data';

import 'package:notes/collab/s3_storage.dart';

/// A key in a listing, escaped as S3 does.
String _xml(String k) => k.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll("'", '&apos;').replaceAll('"', '&quot;');

/// An S3 that checks signatures, with listing.
class FakeS3 {
  late HttpServer server;
  final objects = <String, Uint8List>{};
  final signer = const SigV4(accessKey: 'AKID', secretKey: 'topsecret', region: 'auto');
  int rejected = 0;
  int copies = 0;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = Uint8List.fromList(await req.fold<List<int>>([], (a, b) => a..addAll(b)));
      final host = '127.0.0.1:${server.port}';
      void reply(int code, [String text = '']) {
        req.response
          ..statusCode = code
          ..write(text);
        req.response.close();
      }

      final auth = req.headers.value('authorization') ?? '';
      final hash = req.headers.value('x-amz-content-sha256') ?? '';
      final signed = RegExp(r'SignedHeaders=([^,]+)').firstMatch(auth)?.group(1)?.split(';') ?? const <String>[];
      final headers = {for (final h in signed) h: h == 'host' ? host : req.headers.value(h) ?? ''};
      final time = req.headers.value('x-amz-date') ?? '20200101T000000Z';
      final when = DateTime.parse('${time.substring(0, 4)}-${time.substring(4, 6)}-${time.substring(6, 8)}T${time.substring(9, 11)}:${time.substring(11, 13)}:${time.substring(13, 15)}Z');
      final expected = signer.sign(method: req.method, path: req.uri.path, headers: headers, payloadHash: hash, now: when, query: req.uri.queryParameters);
      if (expected['Authorization'] != auth || hash != SigV4.sha256Hex(body)) {
        rejected++;
        return reply(403, '<Error><Code>SignatureDoesNotMatch</Code></Error>');
      }
      if (!req.uri.path.startsWith('/bucket')) return reply(404, '<Error><Code>NoSuchBucket</Code></Error>');
      if (req.method == 'GET' && req.uri.queryParameters['list-type'] == '2') {
        final prefix = req.uri.queryParameters['prefix'] ?? '';
        final token = int.tryParse(req.uri.queryParameters['continuation-token'] ?? '') ?? 0;
        final flat = req.uri.queryParameters['delimiter'] == '/';
        final keys = [for (final k in objects.keys) if (k.startsWith(prefix) && (!flat || !k.substring(prefix.length).contains('/'))) k]..sort();
        final page = keys.skip(token).take(2).toList();
        final more = keys.length > token + 2;
        return reply(200, '<ListBucketResult>${[for (final k in page) '<Contents><Key>${_xml(k)}</Key></Contents>'].join()}<IsTruncated>$more</IsTruncated>${more ? '<NextContinuationToken>${token + 2}</NextContinuationToken>' : ''}</ListBucketResult>');
      }
      final key = Uri.decodeFull(req.uri.path.substring('/bucket/'.length));
      switch (req.method) {
        case 'PUT':
          final copy = req.headers.value('x-amz-copy-source');
          if (copy != null) {
            copies++;
            // as documented, the source is URL-encoded (a space, a '#' or a letter with an accent is no header value as it is)
            if (copy != SigV4.encode(Uri.decodeComponent(copy), keepSlash: true)) return reply(400, '<Error><Code>InvalidArgument</Code><Message>x-amz-copy-source must be URL-encoded</Message></Error>');
            if (Uri.decodeComponent(copy) == '/bucket/$key') return reply(400, '<Error><Code>InvalidRequest</Code></Error>'); // (a copy onto itself)
            final source = objects[Uri.decodeComponent(copy).substring('/bucket/'.length)];
            if (source == null) return reply(404, '<Error><Code>NoSuchKey</Code></Error>');
            objects[key] = source;
            return reply(200, '<CopyObjectResult><ETag>x</ETag></CopyObjectResult>');
          }
          objects[key] = body;
          return reply(200);
        case 'GET':
          final o = objects[key];
          if (o == null) return reply(404, '<Error><Code>NoSuchKey</Code></Error>');
          req.response
            ..statusCode = 200
            ..add(o);
          return req.response.close();
        case 'DELETE':
          objects.remove(key);
          return reply(204);
      }
      reply(404);
    });
  }

  Future<void> stop() => server.close(force: true);
}
