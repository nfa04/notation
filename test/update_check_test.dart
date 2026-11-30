import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/screens/about_settings.dart';
import 'package:notes/util/update_check.dart';
import 'package:notes/widgets/update_notice.dart';

const _release = '{"tag_name":"v0.3.0","html_url":"https://github.com/nfa04/notation/releases/tag/v0.3.0"}';

void main() {
  tearDown(() => UpdateCheck.instance = null);

  group('versions', () {
    test('compare by numbers, not by text, and ignore build numbers', () {
      expect(isNewerVersion('0.2.0', '0.1.0'), isTrue);
      expect(isNewerVersion('0.1.0', '0.2.0'), isFalse);
      expect(isNewerVersion('0.10.0', '0.9.9'), isTrue);
      expect(isNewerVersion('v1.0.0', '0.99.99'), isTrue);
      expect(isNewerVersion('0.2.0', '0.2.0+5'), isFalse);
      expect(isNewerVersion('0.2.0+5', '0.2.0'), isFalse);
      expect(compareVersions('0.2.0+5', '0.2.0'), 0);
      expect(compareVersions('1.2', '1.2.0'), 0);
      expect(isNewerVersion('0.2.1', '0.2.0+99'), isTrue);
    });

    test('something that is no version never counts as newer', () {
      expect(isNewerVersion('nightly', '0.1.0'), isFalse);
      expect(isNewerVersion('0.2.0', ''), isFalse);
    });
  });

  test('the check is due once a day', () {
    final now = DateTime(2026, 12, 1, 12);
    expect(updateCheckDue(null, now), isTrue);
    expect(updateCheckDue(now.subtract(const Duration(hours: 23)), now), isFalse);
    expect(updateCheckDue(now.subtract(const Duration(hours: 24)), now), isTrue);
    expect(updateCheckDue(now.add(const Duration(hours: 5)), now), isTrue, reason: 'a clock that was set back');
  });

  test('the answer of GitHub is read, a bad one is not', () {
    final r = parseLatestRelease(_release)!;
    expect(r.version, '0.3.0');
    expect(r.url.toString(), 'https://github.com/nfa04/notation/releases/tag/v0.3.0');
    expect(parseLatestRelease('not json'), isNull);
    expect(parseLatestRelease('{"tag_name":"v0.3.0"}'), isNull);
    expect(parseLatestRelease('{"tag_name":"latest","html_url":"https://github.com/x"}'), isNull);
    expect(parseLatestRelease('{"tag_name":"v0.3.0","html_url":"javascript:alert(1)"}'), isNull);
    expect(parseLatestRelease('[]'), isNull);
    expect(parseLatestRelease(null), isNull);
  });

  test('a store build and the browser have no update check', () {
    expect(updateCheckExists(store: false, web: false), isTrue);
    expect(updateCheckExists(store: true, web: false), isFalse);
    expect(updateCheckExists(store: false, web: true), isFalse);
  });

  group('the service', () {
    late Map<String, String> kept;
    late DateTime now;
    late int requests;
    Object? Function() answer = () => _release;

    UpdateCheck make({bool exists = true}) => UpdateCheck(
          (k) async => kept[k],
          (k, v) async => kept[k] = v,
          fetch: () async {
            requests++;
            return answer();
          },
          clock: () => now,
          exists: exists,
          currentVersion: () => '0.2.0',
        );

    setUp(() {
      kept = {};
      now = DateTime(2026, 12, 1, 12);
      requests = 0;
      answer = () => _release;
    });

    test('off by default: no request', () async {
      final c = make();
      await c.load();
      await c.checkIfDue();
      expect(c.on, isFalse);
      expect(requests, 0);
      expect(c.newer, isNull);
    });

    test('a store build never asks, even when asked to', () async {
      final c = make(exists: false);
      await c.load();
      await c.setOn(true);
      await c.checkIfDue();
      expect(requests, 0);
      expect(c.on, isFalse);
      expect(kept, isEmpty);
    });

    test('turned on: asks once, then not again before a day has passed', () async {
      final c = make();
      await c.load();
      await c.setOn(true);
      expect(requests, 1);
      expect(c.newer!.version, '0.3.0');
      await c.checkIfDue();
      now = now.add(const Duration(hours: 23));
      await c.checkIfDue();
      expect(requests, 1);
      now = now.add(const Duration(hours: 2));
      await c.checkIfDue();
      expect(requests, 2);
    });

    test('what was found is kept across a restart, without asking again', () async {
      await (make()..load()).setOn(true);
      final again = make();
      await again.load();
      await again.checkIfDue();
      expect(requests, 1);
      expect(again.on, isTrue);
      expect(again.newer!.version, '0.3.0');
    });

    test('an equal or older release says nothing', () async {
      answer = () => '{"tag_name":"v0.2.0","html_url":"https://github.com/nfa04/notation/releases/tag/v0.2.0"}';
      final c = make();
      await c.load();
      await c.setOn(true);
      expect(c.newer, isNull);
      expect(c.noticeVisible, isFalse);
    });

    test('a failure is silent, and is not tried again in a loop', () async {
      for (final failing in <Object? Function()>[() => throw Exception('offline'), () => 'not json', () => '{"message":"API rate limit exceeded"}']) {
        kept = {};
        requests = 0;
        answer = failing;
        final c = make();
        await c.load();
        await c.setOn(true);
        await c.checkIfDue();
        await c.checkIfDue();
        expect(requests, 1);
        expect(c.newer, isNull);
      }
    });

    test('the notice is dismissed for one version only', () async {
      final c = make();
      await c.load();
      await c.setOn(true);
      expect(c.noticeVisible, isTrue);
      await c.dismissNotice();
      expect(c.noticeVisible, isFalse);
      expect(c.newer, isNotNull, reason: 'About still says it');
      final restarted = make();
      await restarted.load();
      expect(restarted.noticeVisible, isFalse);
      // a still newer version comes out a day later
      answer = () => '{"tag_name":"v0.4.0","html_url":"https://github.com/nfa04/notation/releases/tag/v0.4.0"}';
      now = now.add(const Duration(days: 2));
      await restarted.checkIfDue();
      expect(restarted.newer!.version, '0.4.0');
      expect(restarted.noticeVisible, isTrue);
    });
  });

  group('screens', () {
    Future<UpdateCheck> on({bool exists = true}) async {
      final kept = <String, String>{};
      final c = UpdateCheck((k) async => kept[k], (k, v) async => kept[k] = v, fetch: () async => _release, exists: exists, currentVersion: () => '0.2.0');
      await c.load();
      UpdateCheck.instance = c;
      return c;
    }

    testWidgets('About: the switch is there and off; turned on it says which version is out', (tester) async {
      final c = await on();
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: AboutSettings()))));
      expect(tester.widget<SwitchListTile>(find.byKey(const ValueKey('about-update-check'))).value, isFalse);
      expect(find.byKey(const ValueKey('about-update-available')), findsNothing);
      await tester.runAsync(() => c.setOn(true));
      await tester.pump();
      expect(find.text('Version 0.3.0 is available'), findsOneWidget);
      expect(find.byKey(const ValueKey('about-update-open')), findsOneWidget);
    });

    testWidgets('About: a store build shows no setting', (tester) async {
      await on(exists: false);
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: AboutSettings()))));
      expect(find.byKey(const ValueKey('about-update-check')), findsNothing);
    });

    testWidgets('dashboard notice: shows for a newer version, goes with a dismissal', (tester) async {
      final c = await on();
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: UpdateNotice())));
      expect(find.byKey(const ValueKey('update-notice')), findsNothing);
      await tester.runAsync(() => c.setOn(true));
      await tester.pump();
      expect(find.byKey(const ValueKey('update-notice')), findsOneWidget);
      expect(find.text('Version 0.3.0 is available'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('update-notice-dismiss')));
      await tester.pump();
      expect(find.byKey(const ValueKey('update-notice')), findsNothing);
    });
  });
}
