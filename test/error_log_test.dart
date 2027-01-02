import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/screens/about_settings.dart' show CrashLogSetting;
import 'package:notes/util/error_log.dart';
import 'package:notes/widgets/crash_banner.dart';
import 'support/temp_dir.dart';

void main() {
  late Directory dir;
  var now = DateTime.utc(2026, 11, 30, 10);
  DateTime clock() => now = now.add(const Duration(seconds: 1));
  ErrorLog make({int maxBytes = 256 * 1024, bool? enabled = true}) =>
      ErrorLog(directory: () async => dir, clock: clock, memoryOnly: false, platform: () => 'testos 1', maxBytes: maxBytes, enabled: enabled);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('error_log_test');
    now = DateTime.utc(2026, 11, 30, 10);
  });
  tearDown(() => deleteTreeSync(dir));

  test('an entry lands in the file with time, version, platform, error and stack', () async {
    final log = make();
    await log.record(StateError('boom'), StackTrace.fromString('#0 here (file.dart:1)'));
    final text = File('${dir.path}/error_log.txt').readAsStringSync();
    expect(text, startsWith('## 2026-11-30T10:00:01.000Z '));
    expect(text, contains('testos 1'));
    expect(text, contains('Bad state: boom'));
    expect(text, contains('#0 here (file.dart:1)'));
    expect(text, contains(RegExp(r'v\S+ testos')));
  });

  test('lastRunClosedProperly tells whether the run before ended properly, and is false when that cannot be told', () async {
    final first = make(enabled: null);
    expect(first.lastRunClosedProperly, isFalse);
    await first.start();
    expect(first.lastRunClosedProperly, isTrue);
    // (no cleanExit: the app was killed)
    final second = make(enabled: null);
    await second.start();
    expect(second.lastRunClosedProperly, isFalse);
    second.cleanExit();
    final third = make(enabled: null);
    await third.start();
    expect(third.lastRunClosedProperly, isTrue);
    await third.setEnabled(false);
    final off = make(enabled: null);
    await off.start();
    expect(off.lastRunClosedProperly, isFalse);
  });

  test('a run that ended out of sight counts as closed properly, one that was back in front does not', () async {
    final first = make(enabled: null);
    first.setAway(true); // (before the start there is no marker to note it in)
    await first.start();
    await first.record(StateError('boom'), null);
    first.setAway(true);
    // (no cleanExit: the system stopped the app)
    final second = make(enabled: null);
    await second.start();
    expect(second.lastRunClosedProperly, isTrue);
    expect(second.pendingReport, contains('boom')); // (the report does not depend on where the app was)
    second.setAway(true);
    second.setAway(false);
    final third = make(enabled: null);
    await third.start();
    expect(third.lastRunClosedProperly, isFalse);
  });

  test('rotation keeps two files of at most the limit each', () async {
    final log = make(maxBytes: 2000);
    for (var i = 0; i < 60; i++) {
      await log.record('error number $i ${'x' * 100}', null);
    }
    final files = dir.listSync().whereType<File>().map((f) => f.uri.pathSegments.last).where((n) => n.startsWith('error_log')).toList()..sort();
    expect(files, ['error_log.1.txt', 'error_log.txt']);
    for (final f in files) {
      expect(File('${dir.path}/$f').lengthSync(), lessThanOrEqualTo(2000));
    }
    expect(File('${dir.path}/error_log.txt').readAsStringSync(), contains('error number 59'));
  });

  test('on by default; turned off nothing is written, not even the marker, and the choice is kept for the next start', () async {
    final log = make(enabled: null);
    await log.start();
    expect(log.enabled, isTrue);
    await log.record('kept', null);
    expect(File('${dir.path}/error_log.txt').readAsStringSync(), contains('kept'));
    await log.setEnabled(false);
    expect(log.enabled, isFalse);
    expect(dir.listSync().whereType<File>().map((f) => f.uri.pathSegments.last).toList(), ['error_log.disabled']);
    await log.record('not kept', null);
    await log.flush();
    expect(File('${dir.path}/error_log.txt').existsSync(), isFalse);
    final next = make(enabled: null);
    await next.start();
    expect(next.enabled, isFalse);
    expect(File('${dir.path}/running.marker').existsSync(), isFalse);
    await next.setEnabled(true);
    expect(File('${dir.path}/running.marker').existsSync(), isTrue);
    await next.record('kept again', null);
    expect(File('${dir.path}/error_log.txt').readAsStringSync(), contains('kept again'));
    expect(ErrorLog(directory: () async => dir, memoryOnly: false).enabled, isTrue);
  });

  test('an entry keeps at most 20 lines, and the default cap is 256 KB', () async {
    final log = make();
    await log.record('boom', StackTrace.fromString([for (var i = 0; i < 100; i++) '#$i frame'].join('\n')));
    final text = File('${dir.path}/error_log.txt').readAsStringSync();
    expect(text, contains('#18 frame'));
    expect(text, isNot(contains('#19 frame')));
    expect(text, contains('[cut]'));
    expect(ErrorLog().maxBytes, 256 * 1024);
  });

  test('a write that cannot happen does not throw', () async {
    final log = ErrorLog(directory: () async => throw const FileSystemException('no'), memoryOnly: false, enabled: true);
    await log.record('x', null);
    await log.start();
    log.cleanExit();
  });

  test('a clean exit removes the marker; no banner next time', () async {
    final first = make();
    await first.start();
    expect(File('${dir.path}/running.marker').existsSync(), isTrue);
    await first.record('an error', null);
    first.cleanExit();
    expect(File('${dir.path}/running.marker').existsSync(), isFalse);
    final second = make();
    await second.start();
    expect(second.pendingReport, isNull);
  });

  test('a leftover marker with entries since shows the report; older entries alone do not', () async {
    final first = make();
    await first.record('old error', null); // (before the run that did not end well)
    await first.start();
    await first.record('the crash', StackTrace.fromString('#0 x'));
    // (no cleanExit: the app was killed)
    final second = make();
    await second.start();
    expect(second.pendingReport, contains('the crash'));
    expect(second.pendingReport, isNot(contains('old error')));
    expect(second.pendingReport, startsWith('Notation '));
    // a leftover marker and nothing logged since
    final third = make();
    await third.start(); // (the second run left its marker too)
    expect(third.pendingReport, isNull);
  });

  test('diagnostics gives the last lines, clear empties the log', () async {
    final log = make();
    for (var i = 0; i < 10; i++) {
      await log.record('e$i', StackTrace.fromString('#0 a\n#1 b'));
    }
    final d = await log.diagnostics(lines: 5);
    expect(d, startsWith('Notation '));
    expect(d.split('\n').where((l) => l == '#1 b').length, greaterThan(0));
    expect(d, isNot(contains('e0')));
    await log.clear();
    expect(File('${dir.path}/error_log.txt').existsSync(), isFalse);
  });

  test('in memory only (the web) nothing is written to disk', () async {
    final log = ErrorLog(directory: () async => dir, memoryOnly: true, enabled: true);
    await log.record('x', null);
    expect(dir.listSync(), isEmpty);
    expect(await log.diagnostics(), contains('x'));
  });

  test('the report address is well formed and cut to fit', () {
    final small = ErrorLog.issueUrl('Closed unexpectedly', 'hello & world\nline');
    expect(small.host, 'github.com');
    expect(small.path, '/nfa04/notation/issues/new');
    expect(small.queryParameters['title'], 'Closed unexpectedly');
    expect(small.queryParameters['body'], 'hello & world\nline');
    final big = ErrorLog.issueUrl('t', 'ä€ \n' * 5000);
    expect(big.toString().length, lessThanOrEqualTo(7000));
    expect(big.queryParameters['body'], contains('[cut'));
  });

  testWidgets('the banner shows the report in an editable field', (tester) async {
    final log = make();
    await tester.runAsync(() async {
      await log.start();
      await log.record('the crash', null);
      final next = make();
      await next.start();
      log.pendingReport = next.pendingReport;
    });
    expect(log.pendingReport, isNotNull);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: CrashBanner(log: log)))));
    expect(find.text('Notation closed unexpectedly last time.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('crash-send')));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('crash-report-text'));
    expect(field, findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, contains('the crash'));
    await tester.enterText(field, 'edited');
    expect(tester.widget<TextField>(field).controller!.text, 'edited');
    expect(find.byKey(const ValueKey('crash-issue')), findsOneWidget);
    expect(find.byKey(const ValueKey('crash-copy')), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('crash-dismiss')));
    await tester.pump();
    expect(find.byKey(const ValueKey('crash-banner')), findsNothing);
    expect(log.pendingReport, isNull);
  });

  testWidgets('the setting is on at first; the log shows with share and clear, and turning it off stops it', (tester) async {
    final log = make(enabled: null);
    await tester.runAsync(() => log.start());
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: CrashLogSetting(log: log)))));
    expect(tester.widget<SwitchListTile>(find.byKey(const ValueKey('about-crash-log'))).value, isTrue);
    await tester.runAsync(() async {
      await log.record('the failure', StackTrace.fromString('#0 here'));
    });
    await tester.pump();
    expect(log.enabled, isTrue);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('about-crash-log-show')));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('crash-log-text')), findsOneWidget);
    expect(tester.widget<SelectableText>(find.byKey(const ValueKey('crash-log-text'))).data, contains('the failure'));
    expect(find.byKey(const ValueKey('crash-log-share')), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('crash-log-clear')));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(File('${dir.path}/error_log.txt').existsSync(), isFalse);
    await tester.runAsync(() async {
      await tester.tap(find.byType(Switch));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(log.enabled, isFalse);
    expect(find.byKey(const ValueKey('about-crash-log-show')), findsNothing);
  });
}
