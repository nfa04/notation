import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/collab/notation_server_account.dart';
import 'package:notes/collab/notation_server_admin.dart';
import 'package:notes/collab/notation_server_storage.dart';
import 'package:notes/screens/notation_server_settings.dart';
import 'package:notes/screens/server_admin_settings.dart';
import 'package:notes/sync/caldav_service.dart' show SecretStore;

import 'support/fake_notation_server.dart';

class _Secret implements SecretStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

ServerUser _u(String id, String name, {bool admin = false}) =>
    ServerUser(id: id, username: name, mode: 'blind', isAdmin: admin, disabled: false, quotaBytes: 1 << 30, usedBytes: 1000, createdAt: 1700000000, lastSeen: null, deviceCount: 1);

class _Api implements ServerAdminApi {
  final users_ = [_u('1', 'root', admin: true), _u('2', 'alice')];
  final invites_ = <ServerInvite>[];
  final deleted = <String>[];
  final List<String> calls = [];

  @override
  Future<ServerStats> stats() async => const ServerStats(
      version: '0.0.1', uptimeSecs: 90000, users: 2, totalBytes: 5, liveRooms: 0, syncRooms: 1, transparentRooms: 0, worker: ServerWorkerState(state: 'ready', usable: true, benched: false));
  @override
  Future<List<ServerUser>> users() async => List.of(users_);
  @override
  Future<ServerUserDetail> user(String id) async =>
      ServerUserDetail(users_.firstWhere((u) => u.id == id), 4, const [ServerAdminDevice(id: 'd1', name: 'Pixel', createdAt: 1700000000, lastSeen: 1700000100)]);
  @override
  Future<ServerUserDetail> patchUser(String id, {int? quotaBytes, bool? disabled, bool? isAdmin}) async {
    calls.add('patch $id disabled=$disabled admin=$isAdmin');
    return user(id);
  }

  @override
  Future<void> revokeDevice(String userId, String deviceId) async => calls.add('revoke $deviceId');
  @override
  Future<bool> deleteUser(String id, String confirm) async {
    deleted.add('$id:$confirm');
    users_.removeWhere((u) => u.id == id);
    return true;
  }

  @override
  Future<List<ServerInvite>> invites() async => List.of(invites_);
  @override
  Future<ServerNewInvite> createInvite({String? username, bool grantsAdmin = false, int? ttlDays}) async {
    calls.add('invite $username admin=$grantsAdmin days=$ttlDays');
    invites_.add(ServerInvite(id: 'i1', username: username, grantsAdmin: grantsAdmin, createdAt: 1, expiresAt: 4102444800, used: false));
    return ServerNewInvite(id: 'i1', token: 'the-one-time-code', username: username, grantsAdmin: grantsAdmin, expiresAt: 4102444800);
  }

  @override
  Future<void> deleteInvite(String id) async {
    calls.add('delete invite $id');
    invites_.removeWhere((i) => i.id == id);
  }

  @override
  Future<ServerAdminSettings> settings() async => const ServerAdminSettings(registration: 'invite', defaultQuotaBytes: 1 << 30);
  @override
  Future<ServerAdminSettings> putSettings({String? registration, int? defaultQuotaBytes}) async {
    calls.add('put $registration $defaultQuotaBytes');
    return ServerAdminSettings(registration: registration ?? 'invite', defaultQuotaBytes: defaultQuotaBytes ?? 1 << 30);
  }

  @override
  Future<List<ServerAuditEntry>> audit({int limit = 100}) async => const [ServerAuditEntry(id: '1', at: 1700000000, action: 'user.delete', actorUsername: 'root', target: 'x', targetUsername: 'bob')];
}

void main() {
  Future<void> open(WidgetTester tester, _Api api) async {
    await tester.pumpWidget(MaterialApp(home: ServerAdminScreen(api: api, selfUsername: 'root')));
    await tester.pumpAndSettle();
  }

  testWidgets('the overview shows the stats', (tester) async {
    await open(tester, _Api());
    expect(find.text('0.0.1'), findsOneWidget);
    expect(find.text('ready'), findsOneWidget);
  });

  testWidgets('creating an invite shows its code once, with a copy button', (tester) async {
    final api = _Api();
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await open(tester, api);
    await tester.tap(find.byKey(const ValueKey('admin-tab-invites')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('admin-invite-make')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('admin-invite-username')), 'Bob');
    await tester.tap(find.byKey(const ValueKey('admin-invite-admin')));
    await tester.tap(find.byKey(const ValueKey('admin-invite-create')));
    await tester.pumpAndSettle();
    expect(api.calls, ['invite Bob admin=true days=7']);
    expect(find.text('the-one-time-code'), findsOneWidget);
    expect(find.textContaining('only once'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('admin-invite-copy')));
    await tester.pumpAndSettle();
    expect(copied, 'the-one-time-code');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('the-one-time-code'), findsNothing);
    expect(find.byKey(const ValueKey('admin-invite-i1')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('admin-invite-delete-i1')));
    await tester.pumpAndSettle();
    expect(api.calls.last, startsWith('invite'), reason: 'not yet: it asks first');
    await tester.tap(find.byKey(const ValueKey('admin-confirm')));
    await tester.pumpAndSettle();
    expect(api.calls.last, 'delete invite i1');
  });

  testWidgets('deleting a user needs the typed name', (tester) async {
    final api = _Api();
    await open(tester, api);
    await tester.tap(find.byKey(const ValueKey('admin-tab-users')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('admin-user-2')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('admin-delete')));
    await tester.tap(find.byKey(const ValueKey('admin-delete')));
    await tester.pumpAndSettle();
    FilledButton confirm() => tester.widget<FilledButton>(find.byKey(const ValueKey('admin-delete-confirm')));
    expect(confirm().onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('admin-delete-field')), 'alic');
    await tester.pump();
    expect(confirm().onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('admin-delete-field')), 'alice');
    await tester.pump();
    expect(confirm().onPressed, isNotNull);
    await tester.tap(find.byKey(const ValueKey('admin-delete-confirm')));
    await tester.pumpAndSettle();
    expect(api.deleted, ['2:alice']);
    expect(find.byKey(const ValueKey('admin-user-2')), findsNothing, reason: 'back at the list, which is loaded again');
  });

  testWidgets('a user can be switched off, made admin and a device signed out; your own account has no delete', (tester) async {
    final api = _Api();
    await open(tester, api);
    await tester.tap(find.byKey(const ValueKey('admin-tab-users')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('admin-user-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('admin-delete')), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('admin-user-2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('admin-disabled')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('admin-is-admin')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('admin-revoke-d1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('admin-confirm')));
    await tester.pumpAndSettle();
    expect(api.calls, ['patch 2 disabled=true admin=null', 'patch 2 disabled=null admin=true', 'revoke d1']);
  });

  testWidgets('the settings and the audit log are there', (tester) async {
    final api = _Api();
    await open(tester, api);
    await tester.tap(find.byKey(const ValueKey('admin-tab-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('admin-registration')));
    await tester.pumpAndSettle();
    expect(api.calls, ['put closed null']);
    await tester.tap(find.byKey(const ValueKey('admin-tab-audit')));
    await tester.pumpAndSettle();
    expect(find.textContaining('root deleted the account bob'), findsOneWidget);
  });

  group('the button in the account section', () {
    Future<void> pumpSection(WidgetTester tester, {required bool admin}) async {
      final dio = Dio()..httpClientAdapter = FakeNotationServer();
      final storage = NotationServerStorage(null, secret: _Secret(), dio: dio, account: NotationServerAccount(dio: dio));
      await tester.runAsync(() => storage.save('https://s.org', ServerSession(token: 't', deviceId: 'd', accountId: 'a', username: 'root', mode: 'blind', isAdmin: admin)));
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: NotationServerSection(storage: storage, profileSecret: () => null, deviceName: () => 'x')))));
      await tester.pump();
    }

    testWidgets('an admin sees it', (tester) async {
      await pumpSection(tester, admin: true);
      expect(find.byKey(const ValueKey('nserver-manage')), findsOneWidget);
    });

    testWidgets('an ordinary account does not', (tester) async {
      await pumpSection(tester, admin: false);
      expect(find.byKey(const ValueKey('nserver-manage')), findsNothing);
      expect(find.byKey(const ValueKey('nserver-signout')), findsOneWidget);
    });
  });
}
