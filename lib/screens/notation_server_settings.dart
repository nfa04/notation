import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart' hide Text;

import '../cloudsync/cloud_folder.dart';
import '../collab/collab_service.dart';
import '../devicesync/server_profile_adoption.dart';
import '../collab/notation_server_account.dart';
import '../collab/notation_server_storage.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';
import 'server_admin_settings.dart';
import '../widgets/paper.dart';

/// The setup of the Notation Server as a cloud folder: the address (with a test), then sign in, or sign up with an invite, or sign out.
class NotationServerSection extends StatefulWidget {
  final NotationServerStorage storage;

  /// What the keybag of a new account keeps for the other devices: the secret of this profile (null when there is none yet).
  final Uint8List? Function() profileSecret;

  /// The name this device has in the list of devices on the server.
  final String Function() deviceName;

  /// Takes the secret of the profile out of the keybag as this device's own (see [adoptServerProfile]); null in tests of the form.
  final Future<ProfileAdoption> Function(Uint8List? secret, Future<bool> Function() confirmReplace)? adoptProfile;

  /// Makes the server the signalling address of the device sync (`wss://host/api`); null hides the button.
  final Future<void> Function(String url)? useForSync;

  /// The signalling address now in use by the device sync (to show whether the button is needed).
  final String? Function()? syncServer;

  /// Called after a sign-out with the signalling address of the account that was removed: the device sync stops using it if it still does.
  final Future<void> Function(String url)? releaseSync;

  /// Makes the server the service of the sync through a cloud folder (and switches that sync on); null hides the button.
  final Future<void> Function()? useForCloud;

  /// Whether the sync through a cloud folder is on and uses this server now.
  final bool Function()? cloudInUse;

  /// Makes sure this device has a profile (before an account is made, so its keybag holds the secret, and before an empty keybag is
  /// filled at a sign-in); null in tests of the form.
  final Future<void> Function()? ensureProfile;

  /// After a sign-in or a new account, with what happened to the profile ([ProfileAdoption.joined] etc.; [ProfileAdoption.same] for a new
  /// account): sets up the sync through the server. Returns words for the person, or null.
  final Future<String?> Function(ProfileAdoption adoption)? afterSignIn;

  /// For the live session of a note on the server; null hides it.
  final CollabService? collab;

  /// Shows how a join goes (the app passes `showJoinAttempt`).
  final Future<Object?> Function(BuildContext context, JoinAttempt attempt)? showJoin;

  const NotationServerSection({
    super.key,
    required this.storage,
    required this.profileSecret,
    required this.deviceName,
    this.adoptProfile,
    this.useForSync,
    this.syncServer,
    this.releaseSync,
    this.useForCloud,
    this.cloudInUse,
    this.ensureProfile,
    this.afterSignIn,
    this.collab,
    this.showJoin,
  });

  @override
  State<NotationServerSection> createState() => _NotationServerSectionState();
}

class _NotationServerSectionState extends State<NotationServerSection> {
  late final _address = TextEditingController(text: widget.storage.address ?? '');
  final _user = TextEditingController();
  final _password = TextEditingController();
  final _invite = TextEditingController();
  final _notePath = TextEditingController();
  bool _transparent = false, _busy = false, _ok = false;
  String? _result;

  @override
  void initState() {
    super.initState();
    // (an account that signed in before the app knew about admins: one question, kept)
    if (widget.storage.available && widget.storage.isAdmin == null) unawaited(widget.storage.refreshAdmin());
  }

  @override
  void dispose() {
    for (final c in [_address, _user, _password, _invite, _notePath]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _run(Future<String?> Function() job) async {
    setState(() {
      _busy = true;
      _result = null;
    });
    String? done;
    var ok = false;
    try {
      done = await job();
      ok = done != null;
    } on CloudFolderException catch (e) {
      done = e.message;
    } catch (e) {
      done = tr('Could not reach the server: {error}', {'error': e});
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _ok = ok;
      _result = done;
    });
  }

  String? get _normal => normalizeServerAddress(_address.text);

  Future<ServerInfo?> _check() async {
    final a = _normal;
    if (a == null) {
      _result = tr('The address must start with https://');
      return null;
    }
    final i = await widget.storage.account.info(a);
    return i;
  }

  Future<void> _test() => _run(() async {
        final i = await _check();
        if (i == null) throw CloudFolderException(tr('The address must start with https://'));
        return i.registration == 'invite'
            ? tr('It works. New accounts need an invite.')
            : tr('It works. Notation Server {version}.', {'version': i.version});
      });

  Future<void> _enter({required bool create}) => _run(() async {
        final a = _normal;
        if (a == null) throw CloudFolderException(tr('The address must start with https://'));
        if (_user.text.trim().isEmpty || _password.text.isEmpty) throw CloudFolderException(tr('Fill in the user name and the password.'));
        await _check();
        final acc = widget.storage.account;
        if (create) await widget.ensureProfile?.call();
        final login = create
            ? await acc.register(
                address: a,
                invite: _invite.text,
                username: _user.text,
                password: _password.text,
                mode: _transparent ? 'transparent' : 'blind',
                deviceName: widget.deviceName(),
                profileSecret: widget.profileSecret())
            : await acc.login(
                address: a,
                username: _user.text,
                password: _password.text,
                deviceName: widget.deviceName(),
                fillEmptyKeybag: widget.ensureProfile == null
                    ? null
                    : () async {
                        await widget.ensureProfile!();
                        return widget.profileSecret();
                      });
        await widget.storage.save(a, login.session);
        _password.clear();
        _invite.clear();
        final done = create ? tr('The account is made and this device is signed in.') : tr('Signed in.');
        final adopt = widget.adoptProfile;
        // a device that signs in takes over the profile secret of the account, so it reads the same library without a pairing
        final taken = create || adopt == null ? ProfileAdoption.same : await adopt(login.profileSecret, _askReplace);
        final words = [done, adoptionMessage(taken), await widget.afterSignIn?.call(taken)];
        return words.whereType<String>().join(' ');
      });

  Future<bool> _askReplace() async {
    if (!mounted) return false;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Another profile on this device'),
        content: Text('This device is in a profile of its own. Your account has another one. Joining it ends the sync of this device with the devices of the profile it has now. Your notes stay.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Keep this profile')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text('Join the profile of the account')),
        ],
      ),
    );
    return yes ?? false;
  }

  Future<void> _joinRoom() async {
    final c = widget.collab;
    if (c == null) return;
    await _run(() async {
      final attempt = await c.joinServerRoom(widget.storage, _notePath.text);
      if (!mounted) return null;
      final show = widget.showJoin;
      if (show != null) await show(context, attempt);
      return attempt.error == null ? tr('Joined the live session.') : throw CloudFolderException(attempt.error!);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.storage;
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => PaperPanel(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text.verbatim(s.label, style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: Paper.gapS),
          if (s.available) ...[
            Text.verbatim(tr('Signed in as {user} at {host} ({mode})', {
              'user': s.username ?? '',
              'host': Uri.tryParse(s.address ?? '')?.authority ?? '',
              'mode': s.mode == 'blind' ? tr('sealed on this device') : tr('readable by the server'),
            })),
            if (widget.useForSync != null && !s.isSignalAddress(widget.syncServer?.call())) ...[
              const SizedBox(height: Paper.gapM),
              Text('Your devices can find each other through this server, and no other server is needed.', style: muted),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const ValueKey('nserver-use-sync'),
                  onPressed: _busy ? null : () => _run(() async {
                    await widget.useForSync!(s.signalAddress!);
                    return tr('Device sync now uses this server.');
                  }),
                  child: const Text('Use this server for device sync'),
                ),
              ),
            ],
            if (widget.useForCloud != null && widget.cloudInUse?.call() != true) ...[
              const SizedBox(height: Paper.gapM),
              Text('Your notes can also be kept in sync through this server\'s storage, also when your devices are not online at the same time.', style: muted),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const ValueKey('nserver-use-cloud'),
                  onPressed: _busy ? null : () => _run(() async {
                    await widget.useForCloud!();
                    return tr('The cloud folder sync now uses this server.');
                  }),
                  child: const Text('Use this server for the cloud folder sync'),
                ),
              ),
            ],
            if (widget.collab != null && s.roomsPossible) ...[
              const SizedBox(height: Paper.gapM),
              Text('Live on the server', style: const TextStyle(fontWeight: FontWeight.w600)),
              Text('Work on a note of your account together with your other devices. The server keeps the session going.', style: muted),
              TextField(key: const ValueKey('nserver-note-path'), controller: _notePath, decoration: InputDecoration(labelText: tr('Note on the server (for example notes/a.uninote)'))),
              Align(alignment: Alignment.centerLeft, child: TextButton(key: const ValueKey('nserver-join-room'), onPressed: _busy ? null : _joinRoom, child: const Text('Join live'))),
            ],
            if (s.isAdmin == true && s.admin() != null) ...[
              const SizedBox(height: Paper.gapM),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonal(
                  key: const ValueKey('nserver-manage'),
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ServerAdminScreen(api: s.admin()!, selfUsername: s.username))),
                  child: const Text('Manage this server'),
                ),
              ),
            ],
            const SizedBox(height: Paper.gapM),
            OutlinedButton(
              key: const ValueKey('nserver-signout'),
              onPressed: _busy ? null : () => _run(() async {
                final signal = s.signalAddress;
                await s.signOut();
                if (signal != null) await widget.releaseSync?.call(signal);
                return tr('Signed out.');
              }),
              child: const Text('Sign out'),
            ),
          ] else ...[
            if (s.address != null) ...[
              // (an address without a token, e.g. when the keystore could not be read: there is no account to sign out of, but it can be forgotten)
              Text.verbatim(tr('Not signed in to {host}.', {'host': Uri.tryParse(s.address!)?.authority ?? s.address!})),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(
                  key: const ValueKey('nserver-forget'),
                  onPressed: _busy ? null : () => _run(() async {
                    final signal = s.signalAddress;
                    await s.signOut();
                    if (signal != null) await widget.releaseSync?.call(signal);
                    _address.clear();
                    return tr('Signed out.');
                  }),
                  child: const Text('Forget this server'),
                ),
              ),
              const SizedBox(height: Paper.gapM),
            ],
            Text('Your own server for syncing notes. Sealed (blind) accounts keep your notes unreadable to the server; a readable account lets the server and its admin read them.', style: muted),
            const SizedBox(height: Paper.gapM),
            TextField(
              key: const ValueKey('nserver-address'),
              controller: _address,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(labelText: tr('Server address')),
            ),
            const SizedBox(height: Paper.gapS),
            Align(alignment: Alignment.centerLeft, child: TextButton(key: const ValueKey('nserver-test'), onPressed: _busy ? null : _test, child: const Text('Test'))),
            TextField(key: const ValueKey('nserver-user'), controller: _user, decoration: InputDecoration(labelText: tr('User name'))),
            TextField(key: const ValueKey('nserver-password'), controller: _password, obscureText: true, decoration: InputDecoration(labelText: tr('Password'))),
            TextField(key: const ValueKey('nserver-invite'), controller: _invite, decoration: InputDecoration(labelText: tr('Invite (only to make an account)'))),
            SwitchListTile(
              key: const ValueKey('nserver-readable'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Let the server read my notes'),
              subtitle: Text('Off keeps the notes sealed. It is chosen when the account is made.', style: muted),
              value: _transparent,
              onChanged: (v) => setState(() => _transparent = v),
            ),
            Wrap(spacing: Paper.gapM, children: [
              FilledButton(key: const ValueKey('nserver-signin'), onPressed: _busy ? null : () => _enter(create: false), child: const Text('Sign in')),
              OutlinedButton(key: const ValueKey('nserver-register'), onPressed: _busy ? null : () => _enter(create: true), child: const Text('Make an account')),
            ]),
          ],
          if (_busy) const Padding(padding: EdgeInsets.only(top: Paper.gapM), child: LinearProgressIndicator()),
          if (_result != null)
            Padding(
              padding: const EdgeInsets.only(top: Paper.gapM),
              child: Text.verbatim(_result!, key: const ValueKey('nserver-result'), style: TextStyle(color: _ok ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.error)),
            ),
        ]),
      ),
    );
  }
}
