import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/collab/nextcloud_storage.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/export/note_export_service.dart';
import 'package:notes/export/note_publisher.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/publish_dialog.dart';
import 'package:notes/sync/caldav_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Secret implements SecretStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

/// A Nextcloud in memory behind the HTTP client: files by WebDAV and public links by the Share API. No socket is opened.
class _FakeNextcloud implements HttpClientAdapter {
  final files = <String, Uint8List>{};
  final shares = <String, String>{}; // id -> path
  final log = <String>[];
  var nextShare = 7;

  /// A server without the Share API (plain WebDAV).
  bool noOcs = false;

  @override
  void close({bool force = false}) {}

  ResponseBody _text(int code, String body, {bool json = false}) =>
      ResponseBody.fromString(body, code, headers: {Headers.contentTypeHeader: [json ? 'application/json' : 'text/plain']});

  String _ocs(int status, Object? data) => jsonEncode({'ocs': {'meta': {'statuscode': status, 'status': status < 300 ? 'ok' : 'failure', 'message': ''}, 'data': data}});

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    final bytes = body == null ? Uint8List(0) : Uint8List.fromList([for (final c in await body.toList()) ...c]);
    final path = Uri.decodeComponent(o.uri.path);
    log.add('${o.method} $path');
    const dav = '/remote.php/dav/files/alice/';
    if (path.startsWith(dav)) {
      final rel = path.substring(dav.length);
      switch (o.method) {
        case 'MKCOL':
          return _text(201, '');
        case 'PUT':
          final had = files.containsKey(rel);
          files[rel] = bytes;
          return _text(had ? 204 : 201, '');
        case 'DELETE':
          return _text(files.remove(rel) == null ? 404 : 204, '');
      }
    }
    const api = '/ocs/v2.php/apps/files_sharing/api/v1/shares';
    if (path.startsWith(api)) {
      if (noOcs) return _text(404, '');
      final id = path.length > api.length ? path.substring(api.length + 1) : null;
      if (o.method == 'POST') {
        final form = Uri.splitQueryString(utf8.decode(bytes));
        log.add('  form $form');
        if (!files.containsKey(form['path']!.substring(1))) return _text(404, _ocs(404, null), json: true);
        final made = '${nextShare++}';
        shares[made] = form['path']!;
        return _text(200, _ocs(200, {'id': made, 'token': 'tok$made', 'url': 'https://cloud.test/s/tok$made'}), json: true);
      }
      if (o.method == 'GET') return shares.containsKey(id) ? _text(200, _ocs(200, [{'id': id}]), json: true) : _text(404, _ocs(404, null), json: true);
      if (o.method == 'DELETE') return shares.remove(id) != null ? _text(200, _ocs(200, null), json: true) : _text(404, _ocs(404, null), json: true);
    }
    return _text(400, 'unexpected ${o.method} $path');
  }
}

DrawingStroke _line() => DrawingStroke(
      points: [for (var i = 0; i < 12; i++) Offset(100.0 + i * 10, 300 + (i % 3) * 4)],
      color: const Color(0xFF000000),
      width: 3,
    );

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late SettingsRepository settings;
  late _FakeNextcloud cloud;
  late NotePublisher publisher;

  Future<NotePublisher> connected({bool connect = true}) async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    repo = NoteRepository(db);
    settings = SettingsRepository(db);
    cloud = _FakeNextcloud();
    final caldav = CalDavService(settings, TaskRepository(db), secret: _Secret());
    if (connect) await caldav.save('https://cloud.test/remote.php/dav', 'alice', 'pw', taskCalendar: null, eventCalendars: {});
    final dio = Dio(BaseOptions(validateStatus: (s) => s != null && s < 500))..httpClientAdapter = cloud;
    return publisher = NotePublisher(NoteExportService(repo), settings, cloud: NextcloudStorage(caldav, dio: dio, settings: settings));
  }

  Future<String> notebook(String title, {String document = '', bool stroke = false}) async {
    final id = await repo.createNote(title: title);
    final note = (await repo.loadNote(id))!;
    note.documentText = document;
    if (stroke) note.strokes[0] = [_line()];
    await repo.saveNote(note);
    return id;
  }

  setUp(() async => publisher = await connected());

  group('the page', () {
    test('has the text, its own CSS, light and dark, and asks for nothing from the web', () async {
      final id = await notebook('Heaps & trees', document: 'A *binary heap* keeps its largest item at the [root](https://example.org/root).\n\n![far](https://example.org/p.png)');
      final page = await publisher.page(id);
      final html = utf8.decode(page.bytes);
      expect(html, contains('<title>Heaps &amp; trees</title>'));
      expect(html, contains('binary heap'));
      expect(html, contains('width=device-width'));
      expect(html, contains('prefers-color-scheme: dark'));
      expect(html, isNot(contains('<script')));
      expect(html, isNot(contains('<link')));
      expect(html, isNot(contains('@import')));
      expect(html, isNot(contains('url(')));
      expect(RegExp(r'''\bsrc\s*=\s*["'](?!data:)''').hasMatch(html), isFalse, reason: 'no picture is loaded from an address');
      // the only address in it is the note's own link
      final hrefs = RegExp(r'''href\s*=\s*["']([^"']*)["']''').allMatches(html).map((m) => m.group(1)).toList();
      expect(hrefs, ['https://example.org/root']);
      expect(page.fileName, endsWith('.html'));
    });

    test('has the pages of handwriting as embedded pictures (a document alone has no picture)', () async {
      final lines = await notebook('Lines', stroke: true);
      final html = utf8.decode((await publisher.page(lines)).bytes);
      final pictures = RegExp(r'src="data:image/png;base64,([A-Za-z0-9+/=]+)"').allMatches(html).toList();
      expect(pictures, hasLength(1));
      expect(base64Decode(pictures.single.group(1)!).take(4).toList(), [0x89, 0x50, 0x4E, 0x47]);
      final text = await notebook('Only words', document: 'Just words');
      expect(utf8.decode((await publisher.page(text)).bytes), isNot(contains('data:image/png')));
    });

    test('a locked note is not published, and nothing is written to the account', () async {
      final id = await notebook('Secret', document: 'hidden', stroke: true);
      await repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [id]);
      await expectLater(publisher.page(id), throwsA(isA<ExportException>().having((e) => '$e', 'message', 'This note is locked')));
      await expectLater(publisher.publishToCloud(id), throwsA(isA<ExportException>()));
      expect(cloud.files, isEmpty);
    });
  });

  group('on a Nextcloud', () {
    test('uploads the file, makes a read-only public link, and keeps both when published again', () async {
      final id = await notebook('Heaps', document: 'one');
      final first = await publisher.publishToCloud(id);
      expect(first.linkProblem, isNull);
      expect(first.note.url, 'https://cloud.test/s/tok7');
      expect(first.note.path, startsWith('Notation published/Heaps '));
      expect(cloud.files.keys, [first.note.path]);
      expect(utf8.decode(cloud.files[first.note.path]!), contains('one'));
      expect(cloud.log.where((l) => l.startsWith('  form')).single, allOf(contains('shareType: 3'), contains('permissions: 1')));
      expect((await publisher.published(id))!.url, first.note.url);

      // edited and published again: the same file, the same link, no second share
      final note = (await repo.loadNote(id))!..documentText = 'two';
      await repo.saveNote(note);
      final again = await publisher.publishToCloud(id);
      expect(again.note.path, first.note.path);
      expect(again.note.url, first.note.url);
      expect(again.note.shareId, '7');
      expect(cloud.shares, hasLength(1));
      expect(cloud.files, hasLength(1));
      expect(utf8.decode(cloud.files[first.note.path]!), contains('two'));
    });

    test('a link taken down on the server is made again', () async {
      final id = await notebook('Heaps', document: 'one');
      await publisher.publishToCloud(id);
      cloud.shares.clear();
      final again = await publisher.publishToCloud(id);
      expect(again.note.url, 'https://cloud.test/s/tok8');
      expect(cloud.shares, hasLength(1));
    });

    test('unpublishing deletes the share and the file, and forgets the note', () async {
      final id = await notebook('Heaps', document: 'one');
      await publisher.publishToCloud(id);
      await publisher.unpublish(id);
      expect(cloud.shares, isEmpty);
      expect(cloud.files, isEmpty);
      expect(await publisher.published(id), isNull);
    });

    test('a server without the Share API keeps the file and says where it is', () async {
      final id = await notebook('Heaps', document: 'one');
      cloud.noOcs = true;
      final out = await publisher.publishToCloud(id);
      expect(out.note.url, isNull);
      expect(out.linkProblem, isNotNull);
      expect(cloud.files.keys, [out.note.path]);
      expect((await publisher.published(id))!.path, out.note.path);
      await publisher.unpublish(id);
      expect(cloud.files, isEmpty);
    });

    test('without an account nothing is uploaded', () async {
      final bare = await connected(connect: false);
      final id = await notebook('Heaps', document: 'one');
      expect(bare.canUpload, isFalse);
      await expectLater(bare.publishToCloud(id), throwsA(isA<ExportException>()));
      expect(cloud.log, isEmpty);
    });
  });

  group('the dialog', () {
    Future<void> open(WidgetTester tester, String id, {Future<String?> Function(PublishedPage)? pick}) async {
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (context) => TextButton(onPressed: () => showPublishDialog(context, publisher, id, 'Heaps', pickFile: pick), child: const Text('go'))),
      ));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
    }

    Future<void> let(WidgetTester tester) async {
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 20));
        if (find.byType(LinearProgressIndicator).evaluate().isEmpty) break;
      }
    }

    testWidgets('publishes, shows the link with Copy and the privacy line, and unpublishes', (tester) async {
      late String id;
      await tester.runAsync(() async => id = await notebook('Heaps', document: 'one'));
      final copied = <String?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String?);
        return null;
      });
      await open(tester, id);
      expect(find.text('Anyone with the link can read this page.'), findsOneWidget);
      expect(find.byKey(const ValueKey('publish-unpublish')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('publish-cloud')));
      await let(tester);
      expect(find.byKey(const ValueKey('publish-link')), findsOneWidget);
      expect(find.text('https://cloud.test/s/tok7'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('publish-copy')));
      await tester.pump();
      expect(copied, ['https://cloud.test/s/tok7']);

      await tester.tap(find.byKey(const ValueKey('publish-unpublish')));
      await let(tester);
      expect(find.byKey(const ValueKey('publish-link')), findsNothing);
      expect(cloud.files, isEmpty);
      expect(cloud.shares, isEmpty);
    });

    testWidgets('saves the page to a folder, and says so; a locked note says why not', (tester) async {
      late String id, locked;
      await tester.runAsync(() async {
        id = await notebook('Heaps', document: 'one');
        locked = await notebook('Secret', document: 'x');
        await repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [locked]);
      });
      PublishedPage? saved;
      await open(tester, id, pick: (p) async {
        saved = p;
        return '/tmp/x.html';
      });
      await tester.tap(find.byKey(const ValueKey('publish-folder')));
      await let(tester);
      expect(saved?.fileName, endsWith('.html'));
      expect(find.textContaining('/tmp/x.html'), findsOneWidget);

      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await open(tester, locked, pick: (p) async => '/tmp/never.html');
      await tester.tap(find.byKey(const ValueKey('publish-folder')));
      await let(tester);
      expect(find.text('This note is locked'), findsOneWidget);
    });
  });
}
