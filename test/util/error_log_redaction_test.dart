import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/util/error_log.dart';

import '../support/temp_dir.dart';

void main() {
  group('ErrorLog.redact', () {
    test('scrubs Authorization, Bearer, and Basic credentials', () {
      const input = 'Header Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig '
          'and authorization=Basic dXNlcjpwYXNz '
          'and standalone Bearer tok_123456 '
          'and Basic QWxhZGRpbjpvcGVuIHNlc2FtZQ==';
      final redacted = ErrorLog.redact(input);
      expect(redacted, isNot(contains('eyJhbGciOiJIUzI1NiJ9')));
      expect(redacted, isNot(contains('dXNlcjpwYXNz')));
      expect(redacted, isNot(contains('tok_123456')));
      expect(redacted, isNot(contains('QWxhZGRpbjpvcGVuIHNlc2FtZQ==')));
      expect(redacted, contains('Bearer [redacted]'));
      expect(redacted, contains('Basic [redacted]'));
    });

    test('scrubs notation:// query and fragment payloads', () {
      const input = 'Link notation://sync?room=abc&key=topsecret#frag and notation://open#private-note failed';
      final redacted = ErrorLog.redact(input);
      expect(redacted, isNot(contains('topsecret')));
      expect(redacted, isNot(contains('room=abc')));
      expect(redacted, isNot(contains('private-note')));
      expect(redacted, contains('notation://sync?[redacted]'));
      expect(redacted, contains('notation://open#[redacted]'));
    });

    test('scrubs sensitive HTTP(S) query parameters while keeping benign ones', () {
      const input = 'GET https://api.example.org/cb?state=ok&code=auth123&token=t1&key=k2&secret=s3&password=p4'
          '&access_token=a5&refresh_token=r6&sig=s7&X-Amz-Signature=deadbeef99&page=2';
      final redacted = ErrorLog.redact(input);
      for (final secret in ['auth123', 't1', 'k2', 's3', 'p4', 'a5', 'r6', 's7', 'deadbeef99']) {
        expect(redacted, isNot(contains(secret)));
      }
      expect(redacted, contains('state=ok'));
      expect(redacted, contains('page=2'));
      expect(redacted, contains('X-Amz-Signature=[redacted]'));
    });

    test('scrubs macOS, Linux, and Windows home-directory usernames', () {
      const input = 'Failed reading /Users/alice/Documents/notes.db, '
          '/home/bob/.local/share/notes.log, '
          r'and C:\Users\Carol\AppData\Local\notes\db.sqlite';
      final redacted = ErrorLog.redact(input);
      expect(redacted, isNot(contains('alice')));
      expect(redacted, isNot(contains('bob')));
      expect(redacted, isNot(contains('Carol')));
      expect(redacted, contains('/Users/[redacted]/Documents/notes.db'));
      expect(redacted, contains('/home/[redacted]/.local/share/notes.log'));
      expect(redacted, contains(r'C:\Users\[redacted]\AppData\Local\notes\db.sqlite'));
    });

    test('preserves ordinary error messages and stack frames', () {
      const input = 'Bad state: boom\n#0 here (package:notes/app.dart:12)';
      expect(ErrorLog.redact(input), input);
    });
  });

  group('ErrorLog integration with redaction', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('error_log_redact_'));
    tearDown(() => deleteTreeSync(dir));

    test('record() writes redacted error, stack, and context to disk and diagnostics', () async {
      final log = ErrorLog(
        directory: () async => dir,
        clock: () => DateTime.utc(2026, 12, 1, 10),
        memoryOnly: false,
        platform: () => 'testos 1',
        enabled: true,
      );
      await log.record(
        StateError('Auth failed with Bearer secret-abc on https://sync.example/auth?token=tok999'),
        StackTrace.fromString('#0 load (/Users/alice/src/app.dart:10)'),
        context: 'notation://sync?key=secretkey',
      );
      final onDisk = File('${dir.path}/error_log.txt').readAsStringSync();
      final diag = await log.diagnostics();
      for (final text in [onDisk, diag]) {
        expect(text, isNot(contains('secret-abc')));
        expect(text, isNot(contains('tok999')));
        expect(text, isNot(contains('alice')));
        expect(text, isNot(contains('secretkey')));
        expect(text, contains('[redacted]'));
      }
    });

    test('issueUrl() redacts both title and body', () {
      final url = ErrorLog.issueUrl(
        'Crash for /home/noel/file',
        'Authorization: Bearer my-secret-jwt\nhttps://x.example/?X-Amz-Signature=sig123\nnotation://clip?u=secret',
      );
      final title = url.queryParameters['title']!;
      final body = url.queryParameters['body']!;
      expect(title, isNot(contains('noel')));
      expect(title, contains('/home/[redacted]/file'));
      expect(body, isNot(contains('my-secret-jwt')));
      expect(body, isNot(contains('sig123')));
      expect(body, isNot(contains('u=secret')));
      expect(body, contains('Bearer [redacted]'));
      expect(body, contains('X-Amz-Signature=[redacted]'));
      expect(body, contains('notation://clip?[redacted]'));
    });
  });
}
