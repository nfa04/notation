import '../util/user_message.dart';
import 'package:material_symbols_icons/symbols.dart';
import '../widgets/paper.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:share_plus/share_plus.dart';

import '../cloudsync/cloud_sync_service.dart';
import '../cloudsync/outside_changes.dart';
import '../data/settings_repository.dart';
import '../devicesync/device_sync_service.dart';
import '../devicesync/sync_link.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import 'advanced_section.dart';
import 'cloud_sign_in_ui.dart';
import 'sync_summary.dart';
import 'qr_code_view.dart';
import 'scan_link_screen.dart';
import '../style/motion.dart';
import '../style/platform_dialog.dart';

/// Settings: the profile on several devices - which devices are in it, adding one, syncing now, and the opt-in automatic sync.
class SyncSettings extends StatefulWidget {
  final DeviceSyncService service;

  const SyncSettings({super.key, required this.service});

  @override
  State<SyncSettings> createState() => _SyncSettingsState();
}

/// Browser with a temporary session: asks, then signs out (the button in the menu and the one in the sync settings both come here).
Future<void> confirmSignOut(
  BuildContext context,
  DeviceSyncService service,
) async {
  final unsynced = service.unsynced;
  final yes = await showDialog<bool>(
    context: context,
    builder: (context) => PlatformAlertDialog(
      title: const Text('Sign out of this browser?'),
      content: Text(
        unsynced
            ? 'There are changes here that no other device has yet. They are lost when you sign out. Press "Sync now" first and wait until it is done to keep them. '
                  'This browser forgets the notes and the profile either way.'
            : service.temporary || service.peers.isNotEmpty
            ? 'This browser forgets the notes and the profile. Your other devices keep everything.'
            : 'This browser forgets the notes and the profile. No other device is connected, so notes that are only here are lost.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('sync-sign-out-confirm'),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Sign out'),
        ),
      ],
    ),
  );
  if (yes == true) await service.signOutTemporary();
}

class _SyncSettingsState extends State<SyncSettings> {
  late final _deviceName = TextEditingController(text: widget.service.deviceName);
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    // while this is in front, who is online is asked again every half minute
    // (it tells the listeners of the service, which may be built already: not while this is built)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.service.refreshStatus();
    });
    _refresh = Timer.periodic(const Duration(seconds: 30), (_) => widget.service.refreshStatus());
  }

  @override
  void dispose() {
    _refresh?.cancel();
    _deviceName.dispose();
    super.dispose();
  }

  Future<void> _leave() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: const Text('Leave this profile?'),
        content: const Text('This device stops syncing and forgets the other devices. The notes on it stay. The other devices keep the profile.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('sync-leave-confirm'), onPressed: () => Navigator.pop(context, true), child: const Text('Leave')),
        ],
      ),
    );
    if (yes == true) await widget.service.leave();
  }

  Future<void> _signOut() => confirmSignOut(context, widget.service
    );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = TextStyle(color: scheme.onSurfaceVariant, fontSize: 13);
    return ListenableBuilder(
      listenable: widget.service,
      builder: (context, _) {
        final s = widget.service;
        return Smooth(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Sync profile', style: PaperSection.style(context)),
          const SizedBox(height: 6),
          Text('Use Notation on several devices as one person: the same notes, folders and settings everywhere.', style: muted),
          const SizedBox(height: 12),
          SyncSummary(service: s),
          const SizedBox(height: 16),
          Text('Your devices', style: PaperSection.style(context)),
          const SizedBox(height: 4),
          Text('Devices of your profile sync directly with each other when they are online together. A signalling server only introduces them.', style: muted),
          const SizedBox(height: 8),
          if (!s.isSetUp)
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(key: const ValueKey('sync-add'), onPressed: () => showAddDeviceDialog(context, s), icon: const Icon(Symbols.add_link, size: 18), label: const Text('Add a device')),
              OutlinedButton.icon(key: const ValueKey('sync-join'), onPressed: () => showJoinDialog(context, s), icon: const Icon(Symbols.link, size: 18), label: const Text('Use a link from another device'),
                  ),
                  if (s.cloud != null)
                    OutlinedButton.icon(
                      key: const ValueKey('sync-signin'),
                      onPressed: () => showCloudSignInDialog(context, s.cloud!),
                      icon: const Icon(Symbols.cloud_download, size: 18),
                      label: const Text('Sign in with your cloud folder')),
                  if (s.cloud != null && s.cloud!.providers.any((p) => p.id == 'notation-server'))
                    OutlinedButton.icon(
                        key: const ValueKey('sync-signin-server'),
                        onPressed: () => showNotationServerSignInDialog(context, s.cloud!),
                        icon: const Icon(Symbols.dns, size: 18),
                        label: const Text('Sign in with a Notation server')),
              if (kIsWeb)
                OutlinedButton.icon(key: const ValueKey('sync-connect'), onPressed: () => showConnectDialog(context, s), icon: const Icon(Symbols.qr_code_2, size: 18), label: const Text('Connect temporarily')),
              if (canScanQr)
                OutlinedButton.icon(key: const ValueKey('sync-scan-web'), onPressed: () => scanAndAnswerConnect(context, s), icon: const Icon(Symbols.qr_code_scanner, size: 18), label: const Text('Scan the code of the web version')),
            ]),
            if (kIsWeb) ...[
              const SizedBox(height: 8),
              Text(
                'On a computer that is not yours: "Connect temporarily" shows a code that you scan with your phone. Your notes are listed here, and each one comes when you open it. This browser forgets them '
                'again when the tab is closed.',
                style: muted,
              ),
            ],
          if (!s.isSetUp && s.cloud != null) ...[
            const SizedBox(height: 20),
            _CloudSyncCard(service: s.cloud!, settings: s.settings),
          ],
          if (s.isSetUp) ...[
            TextField(
              key: const ValueKey('sync-device-name'),
              controller: _deviceName,
              decoration: InputDecoration(labelText: tr('Name of this device'), border: const OutlineInputBorder(), isDense: true),
              onSubmitted: s.setDeviceName,
              onTapOutside: (_) => s.setDeviceName(_deviceName.text),
            ),
            const SizedBox(height: 12),
            if (s.temporary) ...[
              Container(
                key: const ValueKey('sync-temporary'),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: scheme.secondaryContainer, borderRadius: BorderRadius.circular(8)),
                child: Text(
                  s.unsynced
                      ? 'This browser is connected temporarily. There are changes that no other device has yet: they are lost if you close the tab before the next sync.'
                      : 'This browser is connected temporarily. Everything here is on your other devices; it is forgotten when you sign out or close the tab.',
                  style: TextStyle(color: scheme.onSecondaryContainer, fontSize: 13),
                ),
              ),
              const SizedBox(height: 12),
            ],
            SyncPeers(service: s),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                key: const ValueKey('sync-now'),
                onPressed: s.lookingForDevices ? null : s.syncNow,
                icon: const Icon(Symbols.sync, size: 18),
                label: Text(s.lookingForDevices ? 'Looking for your other devices...' : 'Sync now'),
              ),
              OutlinedButton.icon(key: const ValueKey('sync-add'), onPressed: () => showAddDeviceDialog(context, s), icon: const Icon(Symbols.add_link, size: 18), label: const Text('Add a device')),
              if (canScanQr)
                OutlinedButton.icon(key: const ValueKey('sync-scan-web'), onPressed: () => scanAndAnswerConnect(context, s), icon: const Icon(Symbols.qr_code_scanner, size: 18), label: const Text('Scan the code of the web version')),
            ]),
            const SizedBox(height: 8),
            SwitchListTile.adaptive(
              key: const ValueKey('sync-auto'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Keep my devices in sync automatically'),
              subtitle: Text(
                'Syncs by itself whenever two of your devices are online at the same time. This needs the signalling server: '
                'the device stays connected to it, which tells it that a device of yours is online (it cannot tell which, or what is in your notes). Off: '
                'only when you press "Sync now".',
                style: muted,
              ),
              value: s.auto,
              onChanged: s.setAuto,
            ),
            // (staying connected already finds the others, so looking from time to time is offered only without it)
            if (!s.auto)
              SwitchListTile.adaptive(
                key: const ValueKey('sync-check'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Look for my other devices from time to time'),
                subtitle: Text(
                  'When the app starts, when it comes to the front and every ten minutes, this device joins the meeting room for a minute and syncs if another device of yours is there. '
                  'The server only learns of these short visits. Two devices that both only look from time to time meet only when their visits overlap; one that stays connected is always found.',
                  style: muted,
                ),
                value: s.check,
                onChanged: s.setCheck,
              ),
            SwitchListTile.adaptive(
              key: const ValueKey('sync-live'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Work on a note on two devices at the same time'),
              subtitle: Text(
                'While a note is open, this device is connected to the signalling server and tells your other devices which notes are open; a note that is '
                'open on two of them is edited together live. What it tells them is encrypted: the server cannot see which note it is, nor that the same '
                'note is opened again. Off: the server hears nothing from this device while a note is open, and a note changed on two devices is brought '
                'together at the next sync.',
                style: muted,
              ),
              value: s.liveTogether,
              onChanged: s.setLiveTogether,
            ),
            if (s.cloudCarries)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'Your notes are also kept in sync through the cloud folder below, also when your devices are not online at the same time.',
                  key: const ValueKey('sync-by-cloud'),
                  style: muted,
                ),
              ),
            if (s.problem != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text.verbatim(s.problem!, key: const ValueKey('sync-problem'), style: TextStyle(color: scheme.error, fontSize: 13))),
            if (s.cloud != null) ...[
              const SizedBox(height: 20),
              _CloudSyncCard(service: s.cloud!, settings: s.settings),
            ],
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: s.temporary || kIsWeb
                  ? FilledButton.tonal(key: const ValueKey('sync-sign-out'), onPressed: _signOut, child: const Text('Sign out and forget everything here'))
                  : TextButton(key: const ValueKey('sync-leave'), onPressed: _leave, child: const Text('Leave this profile')),
            ),
          ],
        ]));
      },
    );
  }
}

/// Makes the link that adds a device and waits for it: shows the link, and when a device asks, the code to compare.
///
/// With [connect] (the code of a browser) no link is made: this device waits in the room of the code for the browser, and lets it in
/// only after the person compared the digits.
Future<void> showAddDeviceDialog(BuildContext context, DeviceSyncService service, {ConnectLink? connect}) async {
  SyncLink? link;
  String? problem;
  try {
    if (connect != null) {
      await service.answerConnect(connect);
    } else {
      link = await service.offerLink();
    }
  } catch (e) {
    problem = userMessage(e);
  }
  if (!context.mounted) return;
  // when a device has asked and been answered, the dialog shows "Done" for a moment and closes itself
  final navigator = Navigator.of(context);
  var open = true, sawRequest = false, closing = false;
  void watch() {
    if (service.requests.isNotEmpty) sawRequest = true;
    final over = link != null ? service.offeredLink == null : connect != null && !service.answeringConnect;
    if (problem == null && over && sawRequest && !closing && service.requests.isEmpty) {
      closing = true;
      Future.delayed(const Duration(milliseconds: 1500), () {
        if (open && navigator.mounted) navigator.pop();
      });
    }
  }

  service.addListener(watch);
  await showDialog<void>(
    context: context,
    builder: (context) => _AddDeviceDialog(service: service, link: link, connect: problem == null ? connect : null, problem: problem),
  );
  open = false;
  service.removeListener(watch);
  service.stopOffering();
}

/// The other devices of the profile with their state, and the progress of a sync that runs: in the settings and in the phone's menu.
class SyncPeers extends StatefulWidget {
  final DeviceSyncService service;

  const SyncPeers({super.key, required this.service});

  @override
  State<SyncPeers> createState() => _SyncPeersState();
}

class _SyncPeersState extends State<SyncPeers> {
  // (while this is on screen the person can be asked about big deletions from another device, see BulkDeleteGuard)
  @override
  void initState() {
    super.initState();
    widget.service.bulkDelete.attach();
  }

  @override
  void dispose() {
    widget.service.bulkDelete.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.service;
    final s = service;
    final scheme = Theme.of(context).colorScheme;
    final muted = TextStyle(color: scheme.onSurfaceVariant, fontSize: 13);
    return ListenableBuilder(
      listenable: Listenable.merge([s, s.library.peerLocks]),
      builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (s.peers.isEmpty)
              Text('No other device yet. Add one with a link.', key: const ValueKey('sync-no-peers'), style: muted)
            else
              for (final p in s.peers)
                ListTile(
                  key: ValueKey('sync-peer-${p.id}'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: Icon(Symbols.circle, size: 14, color: p.syncing ? scheme.primary : (p.online ? Colors.green : scheme.outline)),
                  title: Text.verbatim(p.name),
                  subtitle: Text.verbatim([
                    if (p.temporary) tr('temporary'),
                    if (s.cloud?.signIn.pending.containsKey(p.id) ?? false)
                      tr('signed in with the recovery key, waiting for your approval (you can revoke it for a week)')
                    else if (s.cloud?.signIn.signedIn.containsKey(p.id) ?? false)
                      tr('signed in with the recovery key'),
                    if (p.syncing) tr('Syncing...') else if (p.online) tr('Online') else if (s.connected) tr('Not online') else tr('Online status not known'),
                    if (p.lastSync != null) tr('synced {when}', {'when': agoText(p.lastSync!)}),
                    if (p.problem != null) p.problem!,
                    if (s.library.peerLocks.value[p.id] case final Object locks when locks == false)
                      tr('This device cannot read notes that are locked here: a note it has already stays readable there. Update Notation on it.')
                    else if (s.library.peerLocks.value[p.id] case final int n when n > 0)
                      tr('Notes locked here that are not locked on this device yet: {n}. Open Notation on it, and update it if it is older than 0.3.0.', {'n': n}),
                  ].join(' - ')),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (s.cloud?.signIn.pending.containsKey(p.id) ?? false) ...[
                      TextButton(
                        key: ValueKey('sync-approve-${p.id}'),
                        onPressed: () => s.cloud!.signIn.approve(p.id),
                        child: const Text('Keep'),
                      ),
                      TextButton(
                        key: ValueKey('sync-revoke-${p.id}'),
                        onPressed: () => s.cloud!.signIn.revoke(p.id),
                        child: const Text('Revoke'),
                      ),
                    ],
                    IconButton(
                      key: ValueKey('sync-remove-${p.id}'),
                      tooltip: tr('Take this device out of the profile'),
                      icon: const Icon(Symbols.link_off, size: 20),
                      onPressed: () async {
                        final sure = await showDialog<bool>(
                          context: context,
                          builder: (context) => PlatformAlertDialog(
                            title: Text(tr('Remove this device?')),
                            content: Text.verbatim(tr('"{name}" will be removed from the profile and a new profile secret will be made for your remaining devices.', {'name': p.name})),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                              FilledButton(key: ValueKey('sync-remove-confirm-${p.id}'), onPressed: () => Navigator.pop(context, true), child: const Text('Remove')),
                            ],
                          ),
                        );
                        if (sure == true && mounted) s.removeDevice(p.id);
                      },
                    ),
                  ]),
                ),
            for (final d in s.heldDevices)
              ListTile(
                key: ValueKey('sync-held-${d.id}'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Icon(Symbols.warning, size: 18, color: scheme.error),
                title: Text.verbatim(d.name),
                subtitle: const Text('added by a device that was taken out of the profile, waiting for your approval. Keep it only if it is yours.'),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  TextButton(key: ValueKey('sync-held-keep-${d.id}'), onPressed: () => s.approveDevice(d.id), child: const Text('Keep')),
                  TextButton(key: ValueKey('sync-held-remove-${d.id}'), onPressed: () => s.removeDevice(d.id), child: const Text('Remove')),
                ]),
              ),
            for (final r in s.bulkDelete.requests)
              Card(
                key: ValueKey('sync-bulk-delete'),
                margin: const EdgeInsets.only(top: 8),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text.verbatim(tr('{device} wants to delete {n} notes and folders here. Delete them?', {'device': r.from, 'n': r.count})),
                    const SizedBox(height: 8),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      FilledButton(key: const ValueKey('sync-bulk-yes'), onPressed: () => s.bulkDelete.answer(r, true), child: const Text('Delete them')),
                      OutlinedButton(key: const ValueKey('sync-bulk-no'), onPressed: () => s.bulkDelete.answer(r, false), child: const Text('Keep them')),
                    ]),
                  ]),
                ),
              ),
            if (s.bulkDelete.held case final held? when s.bulkDelete.requests.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text.verbatim(
                  tr('{n} deletions from {device} were not applied, because there were many. Keep this screen open and press "Sync now" to be asked.', {'n': held.count, 'device': held.from}),
                  key: const ValueKey('sync-bulk-held'),
                  style: TextStyle(color: scheme.error, fontSize: 13),
                ),
              ),
            if (s.devicesWithoutNewSecret > 0)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text.verbatim(
                  tr('A new secret was made for the profile when a device was taken out. {n} of your devices still have to be given it: open the app on them.', {'n': s.devicesWithoutNewSecret}),
                  key: const ValueKey('sync-rotation-owed'),
                  style: muted,
                ),
              ),
            if (!s.connected && s.peers.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'This device is not in the meeting room, so it cannot see which of your other devices are online. Turn on the automatic sync below, or press "Sync now" on both devices.',
                  key: const ValueKey('sync-status-unknown'),
                  style: muted,
                ),
              ),
            if (s.progress != null) ...[
              const SizedBox(height: 4),
              LinearProgressIndicator(value: s.fraction),
              Text.verbatim(s.progress!, style: muted),
            ],
      ]),
    );
  }
}

class _AddDeviceDialog extends StatelessWidget {
  final DeviceSyncService service;
  final SyncLink? link;

  /// The code of a browser this device answers (instead of a link it offers).
  final ConnectLink? connect;
  final String? problem;

  const _AddDeviceDialog({required this.service, this.link, this.connect, this.problem});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final done = service.requests.isEmpty && (link != null ? service.offeredLink == null : connect != null && !service.answeringConnect);
        return PlatformAlertDialog(
          title: const Text('Add a device'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (problem != null)
                  Text.verbatim(problem!, key: const ValueKey('sync-add-problem'), style: TextStyle(color: scheme.error))
                else if (done)
                  const Text('Done: the device is part of your profile now.', key: ValueKey('sync-add-done'))
                else if (connect != null) ...[
                  if (service.requests.isEmpty)
                    Row(children: [
                      const SizedBox(width: 16, height: 16, child: CircularProgressIndicator.adaptive(strokeWidth: 2)),
                      const SizedBox(width: 10),
                      const Expanded(child: Text('Waiting for the browser...', key: ValueKey('sync-connect-waiting'))),
                    ]),
                  const SizedBox(height: 8),
                  Text(
                    'Nothing of your profile goes to the browser until you compare the six digits and say yes.',
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ] else ...[
                  const Text('On the other device open Notation, go to Settings → Sync and sharing → Sync profile → "Use a link from another device" (or the first screen of the app) and enter this link:'),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(8)),
                    child: SelectableText(link!.toLink(), key: const ValueKey('sync-link'), style: const TextStyle(fontSize: 12)),
                  ),
                  const SizedBox(height: 12),
                  Center(child: QrCodeView(key: const ValueKey('sync-qr'), data: link!.toLink())),
                  const SizedBox(height: 4),
                  Center(child: Text('Or scan this code with the camera of the other device.', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant))),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS || Platform.isWindows))
                      FilledButton.icon(
                        icon: const Icon(Symbols.ios_share, size: 16),
                        label: const Text('Share the link'),
                        onPressed: () => SharePlus.instance.share(ShareParams(text: link!.toLink(), subject: tr('Notation: add a device'))),
                      ),
                    OutlinedButton.icon(
                      key: const ValueKey('sync-copy'),
                      icon: const Icon(Symbols.content_copy, size: 16),
                      label: const Text('Copy the link'),
                      onPressed: () => Clipboard.setData(ClipboardData(text: link!.toLink())),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  Text(
                    'The link holds the secret of your profile: send it only to yourself. It works for ten minutes, and a device in it still has to be let in here.',
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ],
                for (final r in service.requests) ...[
                  const Divider(height: 24),
                  Text.verbatim(tr('{name} wants to join your profile', {'name': r.deviceName}), key: ValueKey('sync-request-${r.id}'), style: const TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 4),
                  const Text('Is this the code on that device?'),
                  const SizedBox(height: 6),
                  Text.verbatim(r.code, key: const ValueKey('sync-request-code'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold, letterSpacing: 2, fontFamily: 'monospace')),
                  const SizedBox(height: 8),
                  Row(children: [
                    TextButton(key: const ValueKey('sync-deny'), onPressed: () => service.answer(r.id, false), child: const Text('No, that is not my device')),
                    const Spacer(),
                    FilledButton(key: const ValueKey('sync-allow'), onPressed: () => service.answer(r.id, true), child: const Text('Yes, let it in')),
                  ]),
                ],
              ]),
            ),
          ),
          actions: [TextButton(key: const ValueKey('sync-add-close'), onPressed: () => Navigator.pop(context), child: Text(done ? 'Close' : 'Cancel'))],
        );
      },
    );
  }
}

/// Asks for a link from another device (or takes [initial]) and joins its profile: shows the code to compare, and the result.
///
/// [underWay]: the join was started already (a browser that showed its code), the dialog only follows it.
Future<bool> showJoinDialog(BuildContext context, DeviceSyncService service, {SyncLink? initial, bool underWay = false}) async {
  final joined = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _JoinDialog(service: service, initial: initial, underWay: underWay),
  );
  return joined ?? false;
}

class _JoinDialog extends StatefulWidget {
  final DeviceSyncService service;
  final SyncLink? initial;
  final bool underWay;

  const _JoinDialog({required this.service, this.initial, this.underWay = false});

  @override
  State<_JoinDialog> createState() => _JoinDialogState();
}

class _JoinDialogState extends State<_JoinDialog> {
  late final _link = TextEditingController(text: widget.initial?.toLink() ?? '');
  String? _error;
  late bool _started = widget.underWay;

  @override
  void initState() {
    super.initState();
    if (widget.initial != null && !widget.underWay) WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    final link = await scanSyncLink(context);
    if (link == null || !mounted) return;
    _link.text = link.toLink();
    await _start();
  }

  Future<void> _start() async {
    final link = SyncLink.parse(_link.text);
    if (link == null) {
      setState(() => _error = tr('That is not a link to add a device.'));
      return;
    }
    setState(() {
      _error = null;
      _started = true;
    });
    await widget.service.joinWith(link);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final s = widget.service;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        final waiting = _started && s.joining;
        final failed = _started && !s.joining && !s.joined;
        return PlatformAlertDialog(
          title: const Text('Use a link from another device'),
          content: SizedBox(
            width: 460,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (s.joined)
                const Text('Done: this device is part of the profile now. Its notes, folders and settings are being brought together.', key: ValueKey('sync-join-done'))
              else if (waiting) ...[
                Row(children: [
                  const SizedBox(width: 18, height: 18, child: CircularProgressIndicator.adaptive(strokeWidth: 2,)),
                  const SizedBox(width: 12),
                  Expanded(child: Text(s.joinCode == null ? 'Looking for the device that made the link...' : 'Waiting for the other device to say yes')),
                ]),
                if (s.joinCode == null && s.problem != null)
                  Padding(padding: const EdgeInsets.only(top: 8), child: Text.verbatim(s.problem!, key: const ValueKey('sync-join-trouble'), style: TextStyle(fontSize: 12, color: scheme.error))),
                if (s.joinCode != null) ...[
                  const SizedBox(height: 14),
                  const Text('This code must be the same on the other device:'),
                  const SizedBox(height: 6),
                  Text.verbatim(s.joinCode!, key: const ValueKey('sync-join-code'), style: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold, letterSpacing: 2, fontFamily: 'monospace')),
                  const SizedBox(height: 8),
                  Text('If it differs, say so: someone else may be in the way. Nothing of the other device is taken over until you say it is the same.', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                  if (s.joinCodeNeedsAnswer) ...[
                    const SizedBox(height: 12),
                    Row(children: [
                      OutlinedButton(key: const ValueKey('sync-join-different'), onPressed: () => s.confirmJoinCode(false), child: const Text('It is different')),
                      const Spacer(),
                      FilledButton(key: const ValueKey('sync-join-same'), onPressed: () => s.confirmJoinCode(true), child: const Text('It is the same')),
                    ]),
                  ],
                ],
              ] else ...[
                const Text('On a device that is already in the profile, go to Settings → Sync and sharing → Sync profile → "Add a device". Scan the code it shows or paste the link:'),
                const SizedBox(height: 10),
                if (canScanQr) ...[
                  FilledButton.icon(key: const ValueKey('sync-join-scan'), onPressed: _scan, icon: const Icon(Symbols.qr_code_scanner, size: 18), label: const Text('Scan the code')),
                  const SizedBox(height: 10),
                ],
                TextField(
                  key: const ValueKey('sync-join-link'),
                  controller: _link,
                  autofocus: true,
                  minLines: 2,
                  maxLines: 4,
                  decoration: InputDecoration(hintText: 'notation://sync?...', border: const OutlineInputBorder(), errorText: _error),
                ),
                const SizedBox(height: 8),
                Text(
                  'This device takes over the id and name of that profile. Its own notes stay and are brought together with the others.',
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
                if (failed && s.joinProblem != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text.verbatim(s.joinProblem!, key: const ValueKey('sync-join-problem'), style: TextStyle(color: scheme.error))),
              ],
            ]),
          ),
          actions: [
            TextButton(
              key: const ValueKey('sync-join-cancel'),
              onPressed: () {
                if (waiting) s.cancelJoin();
                Navigator.pop(context, s.joined);
              },
              child: Text(s.joined ? 'Close' : 'Cancel'),
            ),
            if (!waiting && !s.joined) FilledButton(key: const ValueKey('sync-join-go'), onPressed: _start, child: const Text('Connect')),
          ],
        );
      },
    );
  }
}

/// Settings: syncing through a folder on cloud storage that all the devices of the profile can reach.
class _CloudSyncCard extends StatefulWidget {
  final CloudSyncService service;
  final SettingsRepository settings;

  const _CloudSyncCard({required this.service, required this.settings});

  @override
  State<_CloudSyncCard> createState() => _CloudSyncCardState();
}

class _CloudSyncCardState extends State<_CloudSyncCard> {
  late final _folder = TextEditingController(text: widget.service.folderName);
  bool _outside = false;

  @override
  void initState() {
    super.initState();
    takesOutsideChanges(widget.settings).then((v) {
      if (mounted) setState(() => _outside = v);
    });
  }

  Future<void> _setOutside(bool on) async {
    setState(() => _outside = on);
    await setTakesOutsideChanges(widget.settings, on);
  }

  @override
  void dispose() {
    _folder.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = TextStyle(color: scheme.onSurfaceVariant, fontSize: 13);
    return ListenableBuilder(
      listenable: widget.service,
      builder: (context, _) {
        final c = widget.service;
        if (_folder.text != c.folderName && !FocusScope.of(context).hasFocus) _folder.text = c.folderName;
        final usable = c.usable;
        final inUse = c.enabled ? c.provider : null;
        return Smooth(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Cloud folder', style: PaperSection.style(context)),
          const SizedBox(height: 4),
          Text('Devices that are not online together sync through one folder on a cloud service. Being signed in to a service does not turn this on.', style: muted),
          const SizedBox(height: 8),
          SwitchListTile.adaptive(
            key: const ValueKey('cloud-on'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Sync through a cloud folder'),
            subtitle: Text(
              c.enabled
                  ? 'On: each device puts what changed in the folder and takes in what the others put there, without the signalling server. Handing the cloud accounts to your other devices and working on one note together still need the signalling server.'
                  : 'Off: nothing is synced through a cloud folder, whatever accounts are connected below.',
              style: muted,
            ),
            value: c.enabled,
            onChanged: c.setEnabled,
          ),
          if (usable.isEmpty && c.provider == null && c.enabled)
            Text('No cloud account is connected on this device. Connect one (Nextcloud in the settings under Sync and sharing, or S3, Dropbox, OneDrive or Google Drive under sharing), or sync directly with the device that has one.',
                key: const ValueKey('cloud-no-account'), style: TextStyle(color: scheme.error, fontSize: 13))
          else if (c.providers.isNotEmpty) ...[
            const SizedBox(height: 4),
            KeyedSubtree(
              key: ValueKey('cloud-provider-${c.providerId}'),
              child: DropdownButtonFormField<String>(
                key: const ValueKey('cloud-provider'),
                initialValue: c.providerId != null && c.providers.any((p) => p.id == c.providerId) ? c.providerId : null,
                decoration: InputDecoration(labelText: tr('Service the cloud folder uses'), border: const OutlineInputBorder(), isDense: true),
                items: [
                  for (final p in c.providers)
                    DropdownMenuItem(value: p.id, enabled: p.available(), child: Text.verbatim(p.available() ? p.label : '${p.label} (${tr('not connected')})')),
                ],
                onChanged: (id) => id == null ? null : c.setProvider(id),
              ),
            ),
          ],
          if (c.enabled) ...[
            const SizedBox(height: 10),
            Row(children: [
              FilledButton.icon(
                key: const ValueKey('cloud-now'),
                onPressed: c.running ? null : c.syncNow,
                icon: const Icon(Symbols.cloud_sync, size: 18),
                label: Text(c.running ? 'Syncing...' : 'Sync through the folder now'),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text.verbatim(
                  [if (c.what != null) c.what!, if (c.lastRun != null) tr('last run {when}', {'when': agoText(c.lastRun!)})].join(' - '),
                  key: const ValueKey('cloud-status'),
                  style: muted,
                ),
              ),
            ]),
            if (c.problem != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text.verbatim(c.problem!, key: const ValueKey('cloud-problem'), style: TextStyle(color: scheme.error, fontSize: 13))),
            AdvancedSection(label: 'Folder and encryption', changed: !c.encrypted || c.folderName != CloudSyncService.defaultFolder, children: [
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('cloud-folder'),
                controller: _folder,
                decoration: InputDecoration(labelText: tr('Folder name'), border: const OutlineInputBorder(), isDense: true),
                onSubmitted: c.setFolderName,
                onTapOutside: (_) => c.setFolderName(_folder.text),
              ),
              const SizedBox(height: 10),
              RadioGroup<bool>(
                groupValue: c.encrypted,
                onChanged: (v) => v == null ? null : c.setEncrypted(v),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  RadioListTile<bool>.adaptive(
                    key: const ValueKey('cloud-encrypted'),
                    contentPadding: EdgeInsets.zero,
                    value: true,
                    title: const Text('Encrypted'),
                    subtitle: Text('Every file is sealed with a key from your profile, and the names say nothing. The cloud holds files nobody can read; only your devices can.', style: muted),
                  ),
                  RadioListTile<bool>.adaptive(
                    key: const ValueKey('cloud-plain'),
                    contentPadding: EdgeInsets.zero,
                    value: false,
                    title: const Text('Not encrypted'),
                    subtitle: Text('Notes are normal Notation files and the list is readable text, so you can open them yourself from the cloud. Anyone who can see the folder can read your notes.', style: muted),
                  ),
                ]),
              ),
              if (!c.encrypted) ...[
                Text('In the folder your notes are ordinary Notation files under their titles, in folders like yours, so you can open them from the cloud.', key: const ValueKey('cloud-plain-hint'), style: muted),
                AdvancedSection(label: 'Changes made in the folder', changed: _outside && (c.provider?.capabilities.changeStamps ?? false), children: [
                  if (!(c.provider?.capabilities.changeStamps ?? false))
                    Text('Taking in changes made in the folder works with Nextcloud for now.', key: const ValueKey('cloud-outside-unavailable'), style: muted)
                  else
                    SwitchListTile.adaptive(
                      key: const ValueKey('cloud-outside'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Take in changes made in the cloud folder'),
                      subtitle: Text(
                        'Notes added, edited, renamed, moved or deleted in the folder (for example in the Nextcloud web page) are taken in on the next sync. '
                        'When this is off, such changes are ignored and overwritten the next time the note is changed in the app.',
                        style: muted,
                      ),
                      value: _outside,
                      onChanged: _setOutside,
                    ),
                ]),
              ],
            ]),
          ],
          if (c.providers.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text('Cloud accounts', style: PaperSection.style(context)),
            const SizedBox(height: 4),
            Text('Accounts connected on this device. Only the one marked "In use" carries the cloud folder sync.', style: muted),
            const SizedBox(height: 4),
            for (final p in c.providers) _accountRow(context, p, inUse: inUse?.id == p.id, chosen: c.providerId == p.id),
          ],
          // (the Notation server has no place of its own in the sharing settings: its account is made here)
          for (final p in c.providers.where((p) => p.id == 'notation-server' && p.setup != null))
            ExpansionTile(
              key: const ValueKey('cloud-notation-server'),
              tilePadding: EdgeInsets.zero,
              initiallyExpanded: !p.available(),
              title: Text.verbatim(tr('Notation server account')),
              subtitle: Text.verbatim(p.available() ? tr('{service} is connected.', {'service': p.label}) : tr('not connected'), style: muted),
              children: [Padding(padding: const EdgeInsets.only(bottom: 8), child: p.setup!(context))],
            ),
          if (c.enabled || c.signIn.enabled) ...[
            AdvancedSection(label: 'Sign in with the cloud folder', changed: c.signIn.enabled, children: [
              const SizedBox(height: 8),
              CloudSignInCard(cloud: c),
            ]),
          ],
        ]));
      },
    );
  }

  /// One cloud account with what it does for this device: carrying the cloud folder sync, or only being connected.
  Widget _accountRow(BuildContext context, CloudProvider p, {required bool inUse, required bool chosen}) {
    final scheme = Theme.of(context).colorScheme;
    final connected = p.available();
    final state = inUse
        ? tr('In use for the cloud folder sync')
        : !connected
            ? tr('Not connected')
            : chosen
                ? tr('Connected, chosen, but the cloud folder sync is off')
                : tr('Connected, not used');
    return Padding(
      key: ValueKey('cloud-account-${p.id}'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        Icon(inUse ? Symbols.check_circle : (connected ? Symbols.cloud_done : Symbols.cloud_off), size: 18, color: inUse ? scheme.primary : scheme.onSurfaceVariant),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.verbatim(p.label),
            Text.verbatim(state, key: ValueKey('cloud-account-state-${p.id}'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: inUse ? scheme.primary : scheme.onSurfaceVariant)),
          ]),
        ),
      ]),
    );
  }
}


/// Browser: shows the code of a temporary connection and waits as a device that joins; when the phone has answered it goes on with
/// the usual join (the six digits to compare, then the profile and the notes come over). True when the browser joined.
Future<bool> showConnectDialog(BuildContext context, DeviceSyncService service) async {
  ConnectLink? code;
  String? problem;
  try {
    code = await service.startConnect();
  } catch (e) {
    problem = userMessage(e);
  }
  if (!context.mounted) return false;
  final answered = await showDialog<bool>(
    context: context,
    builder: (context) => _ConnectDialog(service: service, code: code, problem: problem),
  );
  if (answered != true) {
    service.stopConnect();
    return false;
  }
  if (!service.takeConnect() || !context.mounted) {
    service.stopConnect();
    return false;
  }
  return showJoinDialog(context, service, underWay: true);
}

class _ConnectDialog extends StatefulWidget {
  final DeviceSyncService service;
  final ConnectLink? code;
  final String? problem;

  const _ConnectDialog({required this.service, this.code, this.problem});

  @override
  State<_ConnectDialog> createState() => _ConnectDialogState();
}

class _ConnectDialogState extends State<_ConnectDialog> {
  @override
  void initState() {
    super.initState();
    widget.service.addListener(_check);
  }

  @override
  void dispose() {
    widget.service.removeListener(_check);
    super.dispose();
  }

  void _check() {
    if (widget.service.connectAnswered && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = TextStyle(fontSize: 12, color: scheme.onSurfaceVariant);
    return PlatformAlertDialog(
      title: const Text('Connect temporarily'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (widget.problem != null)
              Text.verbatim(widget.problem!, key: const ValueKey('sync-connect-problem'), style: TextStyle(color: scheme.error))
            else ...[
              const Text('Scan this code with your phone: with the camera, or in Notation under Settings → Sync and sharing → Sync profile → "Scan the code of the web version".'),
              const SizedBox(height: 12),
              Center(child: QrCodeView(key: const ValueKey('sync-connect-qr'), data: widget.code!.toLink())),
              const SizedBox(height: 12),
              Row(children: [
                const SizedBox(width: 16, height: 16, child: CircularProgressIndicator.adaptive(strokeWidth: 2)),
                const SizedBox(width: 10),
                const Expanded(child: Text('Waiting for your phone...')),
              ]),
              const SizedBox(height: 10),
              Text(
                'This browser is signed in until you sign out or close the tab, and then forgets your notes. The code works for ten minutes and only once; '
                'your phone still asks you before it lets this browser in.',
                style: muted,
              ),
            ],
          ]),
        ),
      ),
      actions: [TextButton(key: const ValueKey('sync-connect-close'), onPressed: () => Navigator.pop(context, false), child: const Text('Cancel'))],
    );
  }
}

/// Phone: scans the code that the web version shows and waits for the browser in the room of the code; then the usual "let it in?" dialog.
Future<void> scanAndAnswerConnect(BuildContext context, DeviceSyncService service) async {
  final code = await scanConnectLink(context);
  if (code == null || !context.mounted) return;
  await answerConnectCode(context, service, code);
}

/// Phone: the code of a browser is known (scanned, or opened as a link - which any web page can do). The person is asked first, with
/// the server the code names, and warned when it is not the server of the profile's devices; then this device waits for the browser.
Future<void> answerConnectCode(BuildContext context, DeviceSyncService service, ConnectLink code) async {
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => _ConnectAskDialog(code: code, ownServer: service.signalServer),
  );
  if (go != true || !context.mounted) return;
  await showAddDeviceDialog(context, service, connect: code);
}

/// The host (and port, if one is given) of a signalling server address, for people to read.
String serverHost(String server) {
  final uri = Uri.tryParse(server);
  if (uri == null || uri.host.isEmpty) return server;
  return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
}

/// Whether two signalling server addresses are the same server (the scheme, host, port and path; a trailing slash does not count).
bool sameServer(String a, String b) {
  String norm(String s) {
    final t = s.trim();
    return (t.endsWith('/') ? t.substring(0, t.length - 1) : t).toLowerCase();
  }

  return norm(a) == norm(b);
}

class _ConnectAskDialog extends StatelessWidget {
  final ConnectLink code;
  final String? ownServer;

  const _ConnectAskDialog({required this.code, this.ownServer});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final other = ownServer != null && ownServer!.isNotEmpty && !sameServer(ownServer!, code.server);
    return PlatformAlertDialog(
      title: const Text('Let a browser connect?'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text.verbatim(tr('A browser asks to use your profile for a while. It reaches this device through the server {host}.', {'host': serverHost(code.server)})),
          if (other) ...[
            const SizedBox(height: 10),
            Text.verbatim(
              tr('This code uses another server ({host}) than your devices ({own}). Go on only if you made this code yourself just now, in a browser in front of you.', {
                'host': serverHost(code.server),
                'own': serverHost(ownServer!),
              }),
              key: const ValueKey('sync-connect-other-server'),
              style: TextStyle(color: scheme.error),
            ),
          ],
          const SizedBox(height: 10),
          Text('Nothing of your profile goes to the browser until you compare the six digits and say yes.', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        ]),
      ),
      actions: [
        TextButton(key: const ValueKey('sync-connect-ask-no'), onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(key: const ValueKey('sync-connect-ask-yes'), onPressed: () => Navigator.pop(context, true), child: const Text('Continue')),
      ],
    );
  }
}
