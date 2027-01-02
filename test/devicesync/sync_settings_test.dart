import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/devicesync/device_sync_service.dart';
import 'package:notes/features/feature.dart';
import 'package:notes/profile/user_profile.dart';
import 'package:notes/screens/intro_screen.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/devicesync/sync_link.dart';
import 'package:notes/screens/sync_settings.dart';

import '../support/temp_dir.dart';
import 'fakes.dart';
import 'harness.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('a device that a removed one had let in is shown as waiting, and Keep or Remove answers', (tester) async {
    late Directory root;
    late Device a;
    late DeviceSyncService service;
    late DeviceIdentity one, two;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('syncheld_');
      a = await Device.create('Laptop', root);
      service = DeviceSyncService(settings: a.settings, keys: MemorySyncKeys(), library: a.library, profile: a.profile, serverOf: () => 'wss://signal.example',
          openRoom: (srv, secret) async => throw StateError('no room'), makeLinker: (room, me) => throw StateError('no line'));
      await service.load();
      await service.ensureProfile();
      final gone = await DeviceIdentity.create(), other = await DeviceIdentity.create();
      one = await DeviceIdentity.create();
      two = await DeviceIdentity.create();
      final phone = PairedDevice(id: gone.id, name: 'Phone', publicKey: gone.publicKey, addedAt: 1);
      final tablet = PairedDevice(id: other.id, name: 'Tablet', publicKey: other.publicKey, addedAt: 1);
      await service.book.add(phone);
      await service.book.add(tablet);
      for (final (d, name) in [(one, 'First'), (two, 'Second')]) {
        await service.book.add(await PairedDevice(id: d.id, name: name, publicKey: d.publicKey, addedAt: 2).approvedWith(gone));
      }
      await service.book.merge([phone.removed(5), tablet], from: other.id, self: service.deviceId);
    });
    addTearDown(() async {
      service.dispose();
      await a.db.close();
      await deleteTree(root);
    });
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: SyncPeers(service: service)))));
    expect(find.byKey(ValueKey('sync-held-${one.id}')), findsOneWidget);
    expect(find.byKey(ValueKey('sync-peer-${one.id}')), findsNothing);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(ValueKey('sync-held-keep-${one.id}')));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    expect(find.byKey(ValueKey('sync-held-${one.id}')), findsNothing);
    expect(find.byKey(ValueKey('sync-peer-${one.id}')), findsOneWidget);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(ValueKey('sync-held-remove-${two.id}')));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump();
    expect(find.byKey(ValueKey('sync-held-${two.id}')), findsNothing);
    expect(service.book.find(two.id), isNull);
    expect(service.book.published.any((d) => d.id == two.id && d.takenOut), isTrue, reason: 'the others are told');
  });

  testWidgets('settings: add a device shows the link, then the profile lists devices and the automatic sync is off until chosen', (tester) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Directory root;
    late Device a;
    late DeviceSyncService service;
    final server = FakeServer();
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('syncui_');
      a = await Device.create('Laptop', root);
      service = DeviceSyncService(
        settings: a.settings,
        keys: MemorySyncKeys(),
        library: a.library,
        profile: a.profile,
        serverOf: () => 'wss://signal.example',
        openRoom: (srv, secret) async => FakeRoom(server, (await secret.roomKeys()).room),
        makeLinker: (room, me) => FakeLinker(server, (room as FakeRoom).name, me),
      );
      await service.load();
    });
    addTearDown(() async {
      service.dispose();
      await a.db.close();
      await deleteTree(root);
    });

    // (the keys, the database and the rooms answer in real time: waited for what they bring, not for a fixed time)
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: SyncSettings(service: service)))));
    expect(find.byKey(const ValueKey('sync-add')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync-join')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync-auto')), findsNothing); // nothing to keep in sync yet

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('sync-add')));
    });
    await until(() => find.byKey(const ValueKey('sync-link')).evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('sync-qr')), findsOneWidget); // (the same link, as a code to scan)
    final text = tester.widget<SelectableText>(find.byKey(const ValueKey('sync-link'))).data!;
    expect(SyncLink.parse(text), isNotNull);
    expect(text.split('#').first, isNot(contains(SyncLink.parse(text)!.secret.toText())));

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('sync-add-close')));
    });
    await until(() => find.byKey(const ValueKey('sync-add-close')).evaluate().isEmpty && find.byKey(const ValueKey('sync-auto')).evaluate().isNotEmpty && server.rooms.values.every((r) => r.isEmpty));
    expect(find.byKey(const ValueKey('sync-no-peers')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync-status-unknown')), findsNothing); // (no other device to be unsure about)
    expect(find.byKey(const ValueKey('sync-auto')), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byKey(const ValueKey('sync-auto'))).value, isFalse); // opt-in
    expect(server.rooms.values.every((r) => r.isEmpty), isTrue); // and nothing says this device is online

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('sync-auto')));
    });
    await until(() => service.auto && server.rooms.values.any((r) => r.isNotEmpty));
    expect(service.auto, isTrue);
    expect(server.rooms.values.any((r) => r.isNotEmpty), isTrue);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('sync-auto')));
    });
    await until(() => !service.auto);
    expect(service.auto, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
  });

  testWidgets('the first screen offers to use the profile of another device, and the join dialog takes a pasted link', (tester) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Directory root;
    late Device a;
    late DeviceSyncService service;
    final server = FakeServer();
    final store = <String, String>{};
    final profile = UserProfile((k) async => store[k], (k, v) async => store[k] = v);
    final features = FeatureSettings((k) async => store[k], (k, v) async => store[k] = v);
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('syncui_');
      a = await Device.create('Tablet', root);
      service = DeviceSyncService(
        settings: a.settings,
        keys: MemorySyncKeys(),
        library: a.library,
        profile: a.profile,
        serverOf: () => 'wss://signal.example',
        openRoom: (srv, secret) async => FakeRoom(server, (await secret.roomKeys()).room),
        makeLinker: (room, me) => FakeLinker(server, (room as FakeRoom).name, me),
      );
      await service.load();
      await profile.load();
      await features.load();
    });
    addTearDown(() async {
      service.dispose();
      await a.db.close();
      await deleteTree(root);
    });

    await tester.pumpWidget(MaterialApp(home: IntroScreen(profile: profile, features: features, sync: service)));
    expect(find.byKey(const ValueKey('intro-sync')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('intro-sync')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('sync-join-link')), 'this is not a link');
    await tester.tap(find.byKey(const ValueKey('sync-join-go')));
    await tester.pump();
    expect(find.text('That is not a link to add a device.'), findsOneWidget);
    expect(server.joined, isEmpty); // nothing was connected
    await tester.tap(find.byKey(const ValueKey('sync-join-cancel')));
    await tester.pumpAndSettle();

    // without the service the first screen is as it was
    await tester.pumpWidget(MaterialApp(home: IntroScreen(profile: profile, features: features)));
    expect(find.byKey(const ValueKey('intro-sync')), findsNothing);
  });

  testWidgets('a browser code that is opened as a link is answered only after a yes, with a warning when its server is not the profile\'s', (tester) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Directory root;
    late Device a;
    late DeviceSyncService service;
    final server = FakeServer();
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('syncui_connect_');
      a = await Device.create('Phone', root);
      service = DeviceSyncService(
        settings: a.settings,
        keys: MemorySyncKeys(),
        library: a.library,
        profile: a.profile,
        serverOf: () => 'wss://signal.example',
        openRoom: (srv, secret) async => FakeRoom(server, (await secret.roomKeys()).room),
        makeLinker: (room, me) => FakeLinker(server, (room as FakeRoom).name, me),
      );
      await service.load();
    });
    addTearDown(() async {
      service.dispose();
      await a.db.close();
      await deleteTree(root);
    });

    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const Scaffold();
    })));

    // a code that names another server: the person is warned, and Cancel answers nothing
    unawaited(answerConnectCode(context, service, ConnectLink('wss://evil.example', SyncSecret.create())));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('evil.example'), findsWidgets);
    expect(find.byKey(const ValueKey('sync-connect-other-server')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sync-connect-ask-no')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(service.answeringConnect, isFalse);
    expect(server.opened, isEmpty);

    // the profile's own server: no warning; with Continue the phone waits for the browser in the room of the code
    final code = ConnectLink('wss://signal.example/', SyncSecret.create());
    unawaited(answerConnectCode(context, service, code));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('sync-connect-other-server')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('sync-connect-ask-yes')));
    await tester.pump();
    for (var i = 0; i < 10 && !service.answeringConnect; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump(const Duration(milliseconds: 300));
    expect(service.answeringConnect, isTrue);
    expect(find.byKey(const ValueKey('sync-connect-waiting')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync-link')), findsNothing); // (no link of the profile is shown or made for a code)
    final codeRoom = await tester.runAsync(() async => (await code.secret.roomKeys()).room);
    expect(server.opened.map((r) => r.name), [codeRoom]);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('sync-add-close')));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump(const Duration(milliseconds: 300));
    expect(service.answeringConnect, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
  });
}
