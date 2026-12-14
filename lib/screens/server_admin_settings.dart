import 'dart:async';
import 'package:material_symbols_icons/symbols.dart';

import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';

import '../cloudsync/cloud_folder.dart';
import '../collab/notation_server_admin.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';
import '../style/platform_dialog.dart';
import '../widgets/paper.dart';

String _bytes(int n) {
  if (n >= 1 << 30) return '${(n / (1 << 30)).toStringAsFixed(n >= 10 * (1 << 30) ? 0 : 1)} GB';
  if (n >= 1 << 20) return '${(n / (1 << 20)).toStringAsFixed(n >= 10 * (1 << 20) ? 0 : 1)} MB';
  if (n >= 1 << 10) return '${(n / (1 << 10)).toStringAsFixed(0)} KB';
  return '$n B';
}

String _when(int? seconds) {
  if (seconds == null) return '-';
  final d = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}

String _duration(int secs) {
  final d = secs ~/ 86400, h = secs % 86400 ~/ 3600, m = secs % 3600 ~/ 60;
  if (d > 0) return '$d d $h h';
  if (h > 0) return '$h h $m min';
  return '$m min';
}

String _words(Object e) => e is CloudFolderException ? e.message : tr('Could not reach the server: {error}', {'error': e});

void _say(BuildContext context, String text) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text.verbatim(text)));

Future<bool> _confirm(BuildContext context, {required String title, required String body, required String action}) async {
  final yes = await showDialog<bool>(
    context: context,
    builder: (context) => PlatformAlertDialog(
      title: Text.verbatim(title),
      content: Text.verbatim(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(key: const ValueKey('admin-confirm'), onPressed: () => Navigator.pop(context, true), child: Text.verbatim(action)),
      ],
    ),
  );
  return yes ?? false;
}

/// The admin screen of a Notation Server: overview, users, invites, settings and the audit log. [api] is the admin API with the token of
/// an admin account; [selfUsername] is the signed-in account (it cannot be disabled or deleted here).
class ServerAdminScreen extends StatelessWidget {
  final ServerAdminApi api;
  final String? selfUsername;

  const ServerAdminScreen({super.key, required this.api, this.selfUsername});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 5,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Manage this server'),
          bottom: TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [
            Tab(key: const ValueKey('admin-tab-overview'), text: tr('Overview')),
            Tab(key: const ValueKey('admin-tab-users'), text: tr('Users')),
            Tab(key: const ValueKey('admin-tab-invites'), text: tr('Invites')),
            Tab(key: const ValueKey('admin-tab-settings'), text: tr('Server settings')),
            Tab(key: const ValueKey('admin-tab-audit'), text: tr('Audit log')),
          ]),
        ),
        body: TabBarView(children: [
          _OverviewTab(api: api),
          _UsersTab(api: api, selfUsername: selfUsername),
          _InvitesTab(api: api),
          _SettingsTab(api: api),
          _AuditTab(api: api),
        ]),
      ),
    );
  }
}

/// Loads something, shows a spinner and the failure with a retry, and builds the loaded data.
class _Loaded<T> extends StatefulWidget {
  final Future<T> Function() load;
  final Widget Function(BuildContext context, T data, Future<void> Function() reload) builder;

  const _Loaded({super.key, required this.load, required this.builder});

  @override
  State<_Loaded<T>> createState() => _LoadedState<T>();
}

class _LoadedState<T> extends State<_Loaded<T>> {
  T? _data;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    if (mounted) setState(() => _loading = true);
    try {
      final d = await widget.load();
      if (!mounted) return;
      setState(() {
        _data = d;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _words(e);
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_data == null) {
      if (_loading) return const Center(child: CircularProgressIndicator());
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(Paper.gapL),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text.verbatim(_error ?? '', key: const ValueKey('admin-error'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
            const SizedBox(height: Paper.gapM),
            OutlinedButton(onPressed: _reload, child: const Text('Try again')),
          ]),
        ),
      );
    }
    return RefreshIndicator(onRefresh: _reload, child: widget.builder(context, _data as T, _reload));
  }
}

class _OverviewTab extends StatelessWidget {
  final ServerAdminApi api;
  const _OverviewTab({required this.api});

  @override
  Widget build(BuildContext context) => _Loaded<ServerStats>(
        load: api.stats,
        builder: (context, s, reload) {
          final w = s.worker;
          final worker = switch (w.state) {
            'ready' => tr('ready'),
            'idle' => tr('not started yet'),
            'down' => tr('down, restarting'),
            'refused' => tr('refused (another edit format)'),
            _ => tr('not set up'),
          };
          Widget row(String label, String value) => ListTile(dense: true, title: Text.verbatim(label), trailing: Text.verbatim(value));
          return ListView(padding: const EdgeInsets.all(Paper.gapM), children: [
            PaperPanel(
              child: Column(children: [
                row(tr('Version'), s.version),
                row(tr('Running for'), _duration(s.uptimeSecs)),
                row(tr('Accounts'), '${s.users}'),
                row(tr('Space used'), _bytes(s.totalBytes)),
                row(tr('Rooms with someone in them'), '${s.liveRooms + s.syncRooms}'),
                row(tr('Rooms the server hosts'), '${s.transparentRooms}'),
                row(tr('Host worker'), worker),
                if (w.reason != null) Padding(padding: const EdgeInsets.all(Paper.gapS), child: Text.verbatim(w.reason!)),
              ]),
            ),
          ]);
        },
      );
}

class _UsersTab extends StatelessWidget {
  final ServerAdminApi api;
  final String? selfUsername;
  const _UsersTab({required this.api, this.selfUsername});

  @override
  Widget build(BuildContext context) => _Loaded<List<ServerUser>>(
        load: api.users,
        builder: (context, users, reload) => ListView(children: [
          for (final u in users)
            ListTile(
              key: ValueKey('admin-user-${u.id}'),
              title: Text.verbatim(u.username),
              subtitle: Text.verbatim(tr('{used} of {quota} used, {n} devices', {'used': _bytes(u.usedBytes), 'quota': _bytes(u.quotaBytes), 'n': u.deviceCount})),
              trailing: Wrap(spacing: Paper.gapS, children: [
                if (u.isAdmin) Chip(label: Text('Admin')),
                if (u.disabled) Chip(label: Text('Switched off')),
              ]),
              onTap: () async {
                final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => _UserPage(api: api, id: u.id, selfUsername: selfUsername)));
                if (changed == true) await reload();
              },
            ),
        ]),
      );
}

class _UserPage extends StatefulWidget {
  final ServerAdminApi api;
  final String id;
  final String? selfUsername;
  const _UserPage({required this.api, required this.id, this.selfUsername});

  @override
  State<_UserPage> createState() => _UserPageState();
}

class _UserPageState extends State<_UserPage> {
  ServerUserDetail? _d;
  String? _error;
  bool _busy = false, _changed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final d = await widget.api.user(widget.id);
      if (mounted) setState(() => _d = d);
    } catch (e) {
      if (mounted) setState(() => _error = _words(e));
    }
  }

  Future<void> _do(Future<void> Function() job) async {
    setState(() => _busy = true);
    try {
      await job();
    } catch (e) {
      if (mounted) _say(context, _words(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _patch({int? quotaBytes, bool? disabled, bool? isAdmin}) => _do(() async {
        final d = await widget.api.patchUser(widget.id, quotaBytes: quotaBytes, disabled: disabled, isAdmin: isAdmin);
        _changed = true;
        if (mounted) setState(() => _d = d);
      });

  Future<void> _editQuota(ServerUser u) async {
    final gb = await showDialog<double>(context: context, builder: (context) => _QuotaDialog(quotaBytes: u.quotaBytes));
    if (gb == null) return;
    if (gb < 0) {
      if (mounted) _say(context, tr('The space must be a number that is not negative.'));
      return;
    }
    await _patch(quotaBytes: (gb * (1 << 30)).round());
  }

  Future<void> _revoke(ServerAdminDevice dev) async {
    if (!await _confirm(context, title: tr('Sign this device out?'), body: tr('{device} will have to sign in again.', {'device': dev.name}), action: tr('Sign out'))) return;
    await _do(() async {
      await widget.api.revokeDevice(widget.id, dev.id);
      _changed = true;
      await _load();
    });
  }

  Future<void> _delete(ServerUser u) async {
    final ok = await showDialog<bool>(context: context, builder: (context) => _DeleteUserDialog(username: u.username));
    if (ok != true) return;
    await _do(() async {
      final removed = await widget.api.deleteUser(widget.id, u.username);
      if (!mounted) return;
      if (!removed) _say(context, tr('The account is deleted, but its files could not be removed. Remove them on the server by hand.'));
      Navigator.pop(context, true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: Scaffold(
        appBar: AppBar(title: Text.verbatim(d?.user.username ?? '')),
        body: d == null
            ? Center(child: _error == null ? const CircularProgressIndicator() : Text.verbatim(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)))
            : _body(context, d),
      ),
    );
  }

  Widget _body(BuildContext context, ServerUserDetail d) {
    final u = d.user;
    final self = u.username == widget.selfUsername;
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return ListView(padding: const EdgeInsets.all(Paper.gapM), children: [
      if (_busy) const LinearProgressIndicator(),
      PaperPanel(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text.verbatim(tr('{mode} account, made {date}', {'mode': u.mode == 'blind' ? tr('Sealed') : tr('Readable'), 'date': _when(u.createdAt)})),
          Text.verbatim(tr('Last seen {date}', {'date': _when(u.lastSeen)})),
          Text.verbatim(tr('{n} files, {used} of {quota} used', {'n': d.fileCount, 'used': _bytes(u.usedBytes), 'quota': _bytes(u.quotaBytes)})),
          Align(alignment: Alignment.centerLeft, child: TextButton(key: const ValueKey('admin-quota'), onPressed: _busy ? null : () => _editQuota(u), child: const Text('Change the space'))),
        ]),
      ),
      SwitchListTile(
        key: const ValueKey('admin-disabled'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Switched off'),
        subtitle: Text('A switched-off account cannot sign in or sync. Its notes stay.', style: muted),
        value: u.disabled,
        onChanged: _busy || self ? null : (v) => _patch(disabled: v),
      ),
      SwitchListTile(
        key: const ValueKey('admin-is-admin'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Admin'),
        subtitle: Text('An admin can manage the users and the settings of this server.', style: muted),
        value: u.isAdmin,
        onChanged: _busy || self ? null : (v) => _patch(isAdmin: v),
      ),
      const SizedBox(height: Paper.gapM),
      Text('Devices', style: const TextStyle(fontWeight: FontWeight.w600)),
      for (final dev in d.devices)
        ListTile(
          key: ValueKey('admin-device-${dev.id}'),
          contentPadding: EdgeInsets.zero,
          title: Text.verbatim(dev.name),
          subtitle: Text.verbatim(dev.revoked ? tr('Signed out {date}', {'date': _when(dev.revokedAt)}) : tr('Last seen {date}', {'date': _when(dev.lastSeen)})),
          trailing: dev.revoked ? null : TextButton(key: ValueKey('admin-revoke-${dev.id}'), onPressed: _busy ? null : () => _revoke(dev), child: const Text('Sign out')),
        ),
      const SizedBox(height: Paper.gapL),
      if (!self)
        OutlinedButton(
          key: const ValueKey('admin-delete'),
          style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
          onPressed: _busy ? null : () => _delete(u),
          child: const Text('Delete this account'),
        ),
    ]);
  }
}

class _InvitesTab extends StatefulWidget {
  final ServerAdminApi api;
  const _InvitesTab({required this.api});

  @override
  State<_InvitesTab> createState() => _InvitesTabState();
}

class _InvitesTabState extends State<_InvitesTab> {
  int _generation = 0;

  Future<void> _make() async {
    final made = await showDialog<ServerNewInvite>(context: context, builder: (context) => _MakeInviteDialog(api: widget.api));
    if (made == null || !mounted) return;
    setState(() => _generation++);
    await showDialog<void>(context: context, builder: (context) => _InviteCodeDialog(invite: made));
  }

  Future<void> _delete(ServerInvite i) async {
    if (!await _confirm(context, title: tr('Delete this invite?'), body: tr('It can no longer be used to make an account.'), action: tr('Delete'))) return;
    try {
      await widget.api.deleteInvite(i.id);
      if (mounted) setState(() => _generation++);
    } catch (e) {
      if (mounted) _say(context, _words(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return Column(children: [
      Align(
        alignment: Alignment.centerLeft,
        child: Padding(padding: const EdgeInsets.all(Paper.gapM), child: FilledButton(key: const ValueKey('admin-invite-make'), onPressed: _make, child: const Text('Make an invite'))),
      ),
      Expanded(
        child: _Loaded<List<ServerInvite>>(
          key: ValueKey(_generation),
          load: widget.api.invites,
          builder: (context, invites, reload) => invites.isEmpty
              ? ListView(children: [Padding(padding: const EdgeInsets.all(Paper.gapM), child: Text('There are no invites.'))])
              : ListView(children: [
                  for (final i in invites)
                    ListTile(
                      key: ValueKey('admin-invite-${i.id}'),
                      title: Text.verbatim(i.username ?? tr('Any name')),
                      subtitle: Text.verbatim([
                        if (i.grantsAdmin) tr('makes an admin'),
                        i.used ? tr('used {date}', {'date': _when(i.usedAt)}) : (i.expiredAt(now) ? tr('ran out {date}', {'date': _when(i.expiresAt)}) : tr('valid until {date}', {'date': _when(i.expiresAt)})),
                      ].join(', ')),
                      trailing: IconButton(key: ValueKey('admin-invite-delete-${i.id}'), tooltip: tr('Delete'), icon: const Icon(Symbols.delete), onPressed: () => _delete(i)),
                    ),
                ]),
        ),
      ),
    ]);
  }
}

class _MakeInviteDialog extends StatefulWidget {
  final ServerAdminApi api;
  const _MakeInviteDialog({required this.api});

  @override
  State<_MakeInviteDialog> createState() => _MakeInviteDialogState();
}

class _MakeInviteDialogState extends State<_MakeInviteDialog> {
  final _user = TextEditingController(), _days = TextEditingController(text: '7');
  bool _admin = false, _busy = false;
  String? _error;

  @override
  void dispose() {
    _user.dispose();
    _days.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final days = int.tryParse(_days.text.trim());
    if (days == null || days < 1 || days > 365) {
      setState(() => _error = tr('Days must be a number from 1 to 365.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final made = await widget.api.createInvite(username: _user.text, grantsAdmin: _admin, ttlDays: days);
      if (mounted) Navigator.pop(context, made);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = _words(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: const Text('Make an invite'),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(key: const ValueKey('admin-invite-username'), controller: _user, decoration: InputDecoration(labelText: tr('User name (empty: any name)'))),
          SwitchListTile(key: const ValueKey('admin-invite-admin'), contentPadding: EdgeInsets.zero, title: const Text('Makes an admin'), value: _admin, onChanged: (v) => setState(() => _admin = v)),
          TextField(key: const ValueKey('admin-invite-days'), controller: _days, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr('Valid for (days)'))),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: Paper.gapS), child: Text.verbatim(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
        ]),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('admin-invite-create'), onPressed: _busy ? null : _create, child: const Text('Make the invite')),
        ],
      );
}

class _InviteCodeDialog extends StatelessWidget {
  final ServerNewInvite invite;
  const _InviteCodeDialog({required this.invite});

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: const Text('Invite made'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('This code is shown only once. Copy it now and send it to the person: the server keeps no copy of it.'),
          const SizedBox(height: Paper.gapM),
          SelectableText(invite.token, key: const ValueKey('admin-invite-code'), style: const TextStyle(fontFamily: 'monospace')),
        ]),
        actions: [
          TextButton(
            key: const ValueKey('admin-invite-copy'),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: invite.token));
              if (context.mounted) _say(context, tr('Copied.'));
            },
            child: const Text('Copy'),
          ),
          FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
        ],
      );
}

class _SettingsTab extends StatefulWidget {
  final ServerAdminApi api;
  const _SettingsTab({required this.api});

  @override
  State<_SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<_SettingsTab> {
  final _quota = TextEditingController();
  ServerAdminSettings? _s;
  bool _busy = false;

  @override
  void dispose() {
    _quota.dispose();
    super.dispose();
  }

  void _take(ServerAdminSettings s) {
    _s = s;
    _quota.text = (s.defaultQuotaBytes / (1 << 30)).toStringAsFixed(2).replaceAll(RegExp(r'\.?0+$'), '');
  }

  Future<void> _put({String? registration, int? quota}) async {
    setState(() => _busy = true);
    try {
      final s = await widget.api.putSettings(registration: registration, defaultQuotaBytes: quota);
      if (mounted) setState(() => _take(s));
      if (mounted) _say(context, tr('Saved.'));
    } catch (e) {
      if (mounted) _say(context, _words(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return _Loaded<ServerAdminSettings>(
      load: () async {
        final s = await widget.api.settings();
        _take(s);
        return s;
      },
      builder: (context, loaded, reload) {
        final s = _s ?? loaded;
        return ListView(padding: const EdgeInsets.all(Paper.gapM), children: [
          SwitchListTile(
            key: const ValueKey('admin-registration'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Let new people register'),
            subtitle: Text('On: a valid invite makes an account. Off: nobody can register, even with an invite. Signing in is not affected.', style: muted),
            value: s.registration == 'invite',
            onChanged: _busy ? null : (v) => _put(registration: v ? 'invite' : 'closed'),
          ),
          const SizedBox(height: Paper.gapM),
          TextField(key: const ValueKey('admin-default-quota'), controller: _quota, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr('Space for new accounts (GB)'))),
          Text('Accounts that exist keep their space.', style: muted),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const ValueKey('admin-default-quota-save'),
              onPressed: _busy
                  ? null
                  : () {
                      final gb = double.tryParse(_quota.text.trim().replaceAll(',', '.'));
                      if (gb == null || gb < 0) {
                        _say(context, tr('The space must be a number that is not negative.'));
                        return;
                      }
                      _put(quota: (gb * (1 << 30)).round());
                    },
              child: const Text('Save'),
            ),
          ),
        ]);
      },
    );
  }
}

class _AuditTab extends StatelessWidget {
  final ServerAdminApi api;
  const _AuditTab({required this.api});

  static String _action(String a) => switch (a) {
        'user.set_quota' => tr('changed the space of'),
        'user.disable' => tr('switched off'),
        'user.enable' => tr('switched on'),
        'user.make_admin' => tr('made an admin'),
        'user.remove_admin' => tr('took the admin rights from'),
        'user.delete' => tr('deleted the account'),
        'device.revoke' => tr('signed out a device of'),
        'invite.create' => tr('made an invite'),
        'invite.delete' => tr('deleted an invite'),
        'settings.update' => tr('changed the setting'),
        _ => a,
      };

  @override
  Widget build(BuildContext context) => _Loaded<List<ServerAuditEntry>>(
        load: () => api.audit(limit: 100),
        builder: (context, entries, reload) => entries.isEmpty
            ? ListView(children: [Padding(padding: const EdgeInsets.all(Paper.gapM), child: Text('Nothing has been changed yet.'))])
            : ListView(children: [
                for (final e in entries)
                  ListTile(
                    dense: true,
                    title: Text.verbatim('${e.actorUsername ?? tr('command line')} ${_action(e.action)}${(e.targetUsername ?? e.target) == null ? '' : ' ${e.targetUsername ?? e.target}'}'),
                    subtitle: Text.verbatim(_when(e.at)),
                  ),
              ]),
      );
}

class _QuotaDialog extends StatefulWidget {
  final int quotaBytes;
  const _QuotaDialog({required this.quotaBytes});

  @override
  State<_QuotaDialog> createState() => _QuotaDialogState();
}

class _QuotaDialogState extends State<_QuotaDialog> {
  late final _field = TextEditingController(text: (widget.quotaBytes / (1 << 30)).toStringAsFixed(2).replaceAll(RegExp(r'\.?0+$'), ''));

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: const Text('Space for this account'),
        content: TextField(key: const ValueKey('admin-quota-field'), controller: _field, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr('Space in GB'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('admin-quota-save'), onPressed: () => Navigator.pop(context, double.tryParse(_field.text.trim().replaceAll(',', '.')) ?? -1), child: const Text('Save')),
        ],
      );
}

/// Asks for the user name to be typed before an account is deleted.
class _DeleteUserDialog extends StatefulWidget {
  final String username;
  const _DeleteUserDialog({required this.username});

  @override
  State<_DeleteUserDialog> createState() => _DeleteUserDialogState();
}

class _DeleteUserDialogState extends State<_DeleteUserDialog> {
  final _field = TextEditingController();

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: const Text('Delete this account?'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text.verbatim(tr('This deletes {user} and all of their notes on the server. It cannot be undone. Type the user name to confirm.', {'user': widget.username})),
          TextField(key: const ValueKey('admin-delete-field'), controller: _field, autofocus: true, onChanged: (_) => setState(() {}), decoration: InputDecoration(labelText: tr('User name'))),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('admin-delete-confirm'),
            onPressed: _field.text.trim() == widget.username ? () => Navigator.pop(context, true) : null,
            child: const Text('Delete the account'),
          ),
        ],
      );
}
