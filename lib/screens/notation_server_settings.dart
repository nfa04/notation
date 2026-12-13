import 'dart:typed_data';

import 'package:flutter/material.dart' hide Text;

import '../cloudsync/cloud_folder.dart';
import '../collab/notation_server_account.dart';
import '../collab/notation_server_storage.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';
import '../widgets/paper.dart';

/// The setup of the Notation Server as a cloud folder: the address (with a test), then sign in, or sign up with an invite, or sign out.
class NotationServerSection extends StatefulWidget {
  final NotationServerStorage storage;

  /// What the keybag of a new account keeps for the other devices: the secret of this profile (null when there is none yet).
  final Uint8List? Function() profileSecret;

  /// The name this device has in the list of devices on the server.
  final String Function() deviceName;

  const NotationServerSection({super.key, required this.storage, required this.profileSecret, required this.deviceName});

  @override
  State<NotationServerSection> createState() => _NotationServerSectionState();
}

class _NotationServerSectionState extends State<NotationServerSection> {
  late final _address = TextEditingController(text: widget.storage.address ?? '');
  final _user = TextEditingController();
  final _password = TextEditingController();
  final _invite = TextEditingController();
  bool _transparent = false, _busy = false, _ok = false;
  String? _result;

  @override
  void dispose() {
    for (final c in [_address, _user, _password, _invite]) {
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
        final login = create
            ? await acc.register(
                address: a,
                invite: _invite.text,
                username: _user.text,
                password: _password.text,
                mode: _transparent ? 'transparent' : 'blind',
                deviceName: widget.deviceName(),
                profileSecret: widget.profileSecret())
            : await acc.login(address: a, username: _user.text, password: _password.text, deviceName: widget.deviceName());
        await widget.storage.save(a, login.session);
        _password.clear();
        _invite.clear();
        return create ? tr('The account is made and this device is signed in.') : tr('Signed in.');
      });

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
            const SizedBox(height: Paper.gapM),
            OutlinedButton(
              key: const ValueKey('nserver-signout'),
              onPressed: _busy ? null : () => _run(() async {
                await s.signOut();
                return tr('Signed out.');
              }),
              child: const Text('Sign out'),
            ),
          ] else ...[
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
