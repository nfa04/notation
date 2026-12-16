import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/lock_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/mcp/mcp_approvals.dart';
import 'package:notes/mcp/mcp_bridge.dart';
import 'package:notes/mcp/mcp_notes.dart';
import 'package:notes/mcp/mcp_protocol.dart';
import 'package:notes/mcp/mcp_server.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _RecordingApprover implements McpApprover {
  final List<McpApprovalRequest> asked = [];
  McpDecision nextDecision = McpDecision.once;

  @override
  Future<McpDecision> ask(McpApprovalRequest request) async {
    asked.add(request);
    return nextDecision;
  }
}

class _GatedApprover implements McpApprover {
  final Completer<void> gate;
  final Completer<void> twoStarted;
  int _count = 0;

  _GatedApprover(this.gate, this.twoStarted);

  @override
  Future<McpDecision> ask(McpApprovalRequest request) async {
    _count++;
    if (_count == 2 && !twoStarted.isCompleted) twoStarted.complete();
    await gate.future;
    return McpDecision.once;
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  group('M1: locked note protection before approval prompt', () {
    late Database db;
    late NoteRepository repo;
    late TaskRepository tasks;
    late McpNotes notes;
    late _RecordingApprover approver;
    late McpProtocol protocol;

    setUp(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      for (final t in ['notes', 'folders', 'tasks', 'note_locks']) {
        await db.delete(t);
      }
      repo = NoteRepository(db);
      tasks = TaskRepository(db);
      notes = McpNotes(repository: repo, tasks: tasks);
      approver = _RecordingApprover();
      protocol = McpProtocol(tools: () => notes.tools, canChange: () => true, approver: approver);
    });

    tearDown(() => db.close());

    test('locked note is rejected before approver prompt and never leaks note title', () async {
      final lockedId = await repo.createNote(title: 'Top Secret Diary');
      await repo.locks.putLock(lockedId, LockRow(mode: 1, salt: Uint8List(16), iterations: 1));

      final init = await protocol.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2025-06-18', 'clientInfo': {'name': 'Agent', 'version': '1'}},
      });
      final session = init!.headers['Mcp-Session-Id']!;

      for (final (tool, args) in [
        ('set_note_text', {'note_id': lockedId, 'text': 'overwrite'}),
        ('delete_page', {'note_id': lockedId, 'page': 1}),
        ('delete_text_box', {'note_id': lockedId, 'id': 'tb1'}),
        ('delete_image', {'note_id': lockedId, 'id': 'img1'}),
      ]) {
        final reply = await protocol.handle(
          {'jsonrpc': '2.0', 'id': 2, 'method': 'tools/call', 'params': {'name': tool, 'arguments': args}},
          McpHeaders(version: '2025-06-18', session: session),
        );
        final res = reply!.body['result'] as Map;
        final text = ((res['content'] as List).single as Map)['text'] as String;
        expect(res['isError'], isTrue, reason: tool);
        expect(text, contains('locked'), reason: tool);
        expect(text, isNot(contains('Top Secret Diary')), reason: tool);
        expect(approver.asked, isEmpty, reason: '$tool must not prompt for a locked note');
      }
    });

    test('non-note destructive tools still reach approval prompt', () async {
      final taskId = await tasks.createTask('Buy milk');
      final init = await protocol.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2025-06-18', 'clientInfo': {'name': 'Agent', 'version': '1'}},
      });
      final session = init!.headers['Mcp-Session-Id']!;

      approver.nextDecision = McpDecision.once;
      final reply = await protocol.handle(
        {'jsonrpc': '2.0', 'id': 2, 'method': 'tools/call', 'params': {'name': 'delete_task', 'arguments': {'id': taskId}}},
        McpHeaders(version: '2025-06-18', session: session),
      );
      expect((reply!.body['result'] as Map)['isError'], isFalse);
      expect(approver.asked, hasLength(1));
      expect(approver.asked.single.target, contains('Buy milk'));
    });
  });

  group('M2: McpRateLimiter global limit and bounded buckets', () {
    test('rotating client names cannot bypass global rate limit', () {
      var now = DateTime(2026, 12, 1, 12);
      final limiter = McpRateLimiter(
        clock: () => now,
        perMinute: const {McpKind.write: 30, McpKind.destructive: 5},
        globalPerMinute: const {McpKind.write: 10, McpKind.destructive: 6},
      );

      for (var i = 0; i < 6; i++) {
        expect(limiter.take('rotating-$i', McpKind.destructive), isNull, reason: 'call $i');
      }
      final blocked = limiter.take('rotating-6', McpKind.destructive);
      expect(blocked, isNotNull);

      now = now.add(const Duration(minutes: 1));
      expect(limiter.take('rotating-7', McpKind.destructive), isNull);
    });

    test('bucket map is bounded when hundreds of distinct client names appear', () {
      var now = DateTime(2026, 12, 1, 12);
      final limiter = McpRateLimiter(
        clock: () => now,
        perMinute: const {McpKind.write: 1, McpKind.destructive: 1},
        globalPerMinute: const {McpKind.write: 1000, McpKind.destructive: 1000},
      );

      // Exhaust client-0 first, then push > maxBuckets distinct clients so client-0 is evicted.
      expect(limiter.take('client-0', McpKind.write), isNull);
      expect(limiter.take('client-0', McpKind.write), isNotNull);

      for (var i = 1; i <= McpRateLimiter.maxBuckets + 10; i++) {
        expect(limiter.take('client-$i', McpKind.write), isNull);
      }

      // Since client-0 was evicted as oldest, its per-client bucket starts fresh while global limit still applies.
      expect(limiter.take('client-0', McpKind.write), isNull);
    });
  });

  group('M10: sessionless clients cannot persist McpDecision.forClient', () {
    late _RecordingApprover approver;
    late McpProtocol protocol;

    setUp(() {
      approver = _RecordingApprover()..nextDecision = McpDecision.forClient;
      protocol = McpProtocol(
        canChange: () => true,
        approver: approver,
        tools: () => [
          McpTool(
            name: 'wipe',
            description: 'Destructive.',
            inputSchema: const {'type': 'object'},
            destructive: true,
            run: (_) async => 'done',
          ),
        ],
      );
    });

    test('stateless named client downgrades forClient to once', () async {
      Map<String, Object?> callBody(int id) => {
            'jsonrpc': '2.0',
            'id': id,
            'method': 'tools/call',
            'params': {
              'name': 'wipe',
              '_meta': {
                'io.modelcontextprotocol/protocolVersion': mcpModernVersion,
                'io.modelcontextprotocol/clientInfo': {'name': 'SpoofedAgent', 'version': '1'},
              },
            },
          };
      const headers = McpHeaders(version: mcpModernVersion, method: 'tools/call', name: 'wipe');

      await protocol.handle(callBody(1), headers);
      await protocol.handle(callBody(2), headers);
      expect(approver.asked, hasLength(2), reason: 'sessionless named client must still be prompted every time');
    });

    test('unnamed client downgrades forClient to once', () async {
      Map<String, Object?> callBody(int id) => {
            'jsonrpc': '2.0',
            'id': id,
            'method': 'tools/call',
            'params': {'name': 'wipe'},
          };

      await protocol.handle(callBody(1));
      await protocol.handle(callBody(2));
      expect(approver.asked, hasLength(2), reason: 'unnamed client must still be prompted every time');
    });

    test('verified session client honors forClient', () async {
      final init = await protocol.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2025-06-18', 'clientInfo': {'name': 'RealAgent', 'version': '1'}},
      });
      final session = init!.headers['Mcp-Session-Id']!;
      final headers = McpHeaders(version: '2025-06-18', session: session);

      await protocol.handle({'jsonrpc': '2.0', 'id': 2, 'method': 'tools/call', 'params': {'name': 'wipe'}}, headers);
      await protocol.handle({'jsonrpc': '2.0', 'id': 3, 'method': 'tools/call', 'params': {'name': 'wipe'}}, headers);
      expect(approver.asked, hasLength(1));
    });
  });

  group('M2/L2: McpHttpServer & McpBridge robustness', () {
    setUp(() => HttpOverrides.global = null);

    test('sameToken handles empty expected token without throwing RangeError', () {
      expect(McpHttpServer.sameToken('abc', ''), isFalse);
      expect(McpHttpServer.sameToken('', 'abc'), isFalse);
      expect(McpHttpServer.sameToken('', ''), isFalse);
      expect(McpHttpServer.sameToken('secret', 'secret'), isTrue);
    });

    test('returns HTTP 408 when request body stalls past bodyTimeout', () async {
      final server = McpHttpServer(
        McpProtocol(canChange: () => true, tools: () => const []),
        token: () => 'tok',
        bodyTimeout: const Duration(milliseconds: 80),
      );
      await server.start(0);
      addTearDown(server.stop);

      final socket = await Socket.connect(InternetAddress.loopbackIPv4, server.port);
      addTearDown(socket.destroy);
      socket.write(
        'POST /mcp HTTP/1.1\r\n'
        'Host: 127.0.0.1:${server.port}\r\n'
        'Authorization: Bearer tok\r\n'
        'Content-Type: application/json\r\n'
        'Content-Length: 100\r\n'
        'Connection: close\r\n'
        '\r\n',
      );
      await socket.flush();

      final response = await utf8.decoder.bind(socket).join().timeout(const Duration(seconds: 2));
      expect(response, startsWith('HTTP/1.1 408'));
    });

    test('caps concurrent in-flight requests and returns HTTP 503 when exceeded', () async {
      final gate = Completer<void>();
      final started = Completer<void>();
      final server = McpHttpServer(
        McpProtocol(
          canChange: () => true,
          approver: _GatedApprover(gate, started),
          tools: () => [
            McpTool(
              name: 'slow',
              description: 'Slow.',
              inputSchema: const {'type': 'object'},
              destructive: true,
              run: (_) async => 'ok',
            ),
          ],
        ),
        token: () => 'tok',
        maxInFlight: 2,
      );
      await server.start(0);
      addTearDown(server.stop);

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      Future<int> sendSlow(int id) async {
        final req = await client.postUrl(Uri.parse('http://127.0.0.1:${server.port}/mcp'));
        req.headers.set('Authorization', 'Bearer tok');
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(jsonEncode({'jsonrpc': '2.0', 'id': id, 'method': 'tools/call', 'params': {'name': 'slow'}})));
        final res = await req.close();
        await res.drain<void>();
        return res.statusCode;
      }

      final f1 = sendSlow(1);
      final f2 = sendSlow(2);
      await started.future;

      final overflow = await sendSlow(3);
      expect(overflow, HttpStatus.serviceUnavailable);

      gate.complete();
      expect(await f1, HttpStatus.ok);
      expect(await f2, HttpStatus.ok);
      expect(await sendSlow(4), HttpStatus.ok);
    });

    test('runMcpBridge sets connectionTimeout and handles requestTimeout cleanly', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final sub = server.listen((req) {
        // Deliberately leave response open so bridge times out.
      });
      addTearDown(sub.cancel);

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final out = <String>[];

      await runMcpBridge(
        Stream.value(jsonEncode({'jsonrpc': '2.0', 'id': 42, 'method': 'ping'})),
        out.add,
        url: Uri.parse('http://127.0.0.1:${server.port}/mcp'),
        token: 'tok',
        client: client,
        requestTimeout: const Duration(milliseconds: 80),
      );

      expect(client.connectionTimeout, const Duration(seconds: 15));
      expect(out, hasLength(1));
      final reply = jsonDecode(out.single) as Map;
      expect(reply['id'], 42);
      expect((reply['error'] as Map)['code'], -32000);
    });
  });
}
