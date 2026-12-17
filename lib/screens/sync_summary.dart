import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../cloudsync/cloud_sync_service.dart';
import '../devicesync/device_sync_service.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';
import '../widgets/paper.dart';
import 'sync_settings.dart' show agoText;

/// The state of all syncing of this device in a few plain lines, at the top of the sync settings: whether it is in a profile, which cloud
/// service the cloud folder sync goes through (or that it is off), and how the devices sync directly.
class SyncSummary extends StatelessWidget {
  final DeviceSyncService service;
  const SyncSummary({super.key, required this.service});

  @override
  Widget build(BuildContext context) {
    final cloud = service.cloud;
    return ListenableBuilder(
      listenable: Listenable.merge([service, ?cloud]),
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final text = Theme.of(context).textTheme;
        final others = service.peers.length;
        final rows = <Widget>[
          _row(
            context,
            Symbols.devices,
            service.isSetUp
                ? (others == 0 ? tr('This device is in your profile, with no other device yet.') : trCount(others, 'This device is in your profile, with one other device.', 'This device is in your profile, with {n} other devices.'))
                : tr('This device is not in a profile yet.'),
            key: const ValueKey('sync-summary-profile'),
          ),
          if (cloud != null) _cloudRow(context, cloud),
          if (service.isSetUp) _directRow(context),
        ];
        return PaperPanel(
          key: const ValueKey('sync-summary'),
          tinted: true,
          padding: const EdgeInsets.all(Paper.gapM + Paper.gapS),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Right now', style: text.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
            const SizedBox(height: Paper.gapS),
            for (final r in rows) Padding(padding: const EdgeInsets.symmetric(vertical: Paper.gapS), child: r),
          ]),
        );
      },
    );
  }

  Widget _cloudRow(BuildContext context, CloudSyncService c) {
    final scheme = Theme.of(context).colorScheme;
    final p = c.provider;
    final String line;
    var ok = true;
    if (!c.enabled) {
      line = tr('Not syncing through a cloud folder.');
    } else if (p == null) {
      line = tr('The cloud folder sync is on, but no service is chosen.');
      ok = false;
    } else if (!p.available()) {
      line = tr('The cloud folder sync is on, but {service} is not connected on this device.', {'service': p.label});
      ok = false;
    } else {
      line = tr('Syncing through {service}, folder "{folder}", {kind}.', {
        'service': p.label,
        'folder': c.folderName,
        'kind': c.encrypted ? tr('files sealed') : tr('files readable in the cloud'),
      });
    }
    final detail = [if (c.what != null) c.what!, if (c.lastRun != null) tr('last run {when}', {'when': agoText(c.lastRun!)})].join(' - ');
    return _row(
      context,
      c.enabled && ok ? Symbols.cloud_sync : (c.enabled ? Symbols.cloud_alert : Symbols.cloud_off),
      line,
      key: const ValueKey('sync-summary-cloud'),
      detail: c.enabled && detail.isNotEmpty ? detail : null,
      problem: c.enabled ? c.problem : null,
      error: !ok,
      color: scheme.onSurface,
    );
  }

  Widget _directRow(BuildContext context) {
    final server = service.signalServer;
    final String line;
    if (service.auto) {
      line = server == null ? tr('Direct sync between your devices: automatic.') : tr('Direct sync between your devices: automatic, introduced by the signalling server {server}.', {'server': server});
    } else {
      line = tr('Direct sync between your devices: only when you press "Sync now".');
    }
    return _row(context, Symbols.sync_alt, line, key: const ValueKey('sync-summary-direct'));
  }

  Widget _row(BuildContext context, IconData icon, String line, {Key? key, String? detail, String? problem, bool error = false, Color? color}) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Row(key: key, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, size: 18, color: error ? scheme.error : scheme.onSurfaceVariant),
      const SizedBox(width: Paper.gapM),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text.verbatim(line, style: text.bodyMedium?.copyWith(color: error ? scheme.error : color)),
          if (detail != null) Text.verbatim(detail, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
          if (problem != null) Text.verbatim(problem, style: text.bodySmall?.copyWith(color: scheme.error)),
        ]),
      ),
    ]);
  }
}
