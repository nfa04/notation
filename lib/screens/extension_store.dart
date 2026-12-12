import '../util/user_message.dart';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../extensions/extension_manifest.dart';
import '../extensions/extension_service.dart';
import '../extensions/extension_store.dart';
import '../extensions/store_defaults.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/platform_dialog.dart';
import 'extension_review.dart';

/// The names of the store's categories as the person sees them.
const _categoryNames = {
  'writing': 'Writing',
  'study': 'Study',
  'productivity': 'Productivity',
  'math': 'Maths',
  'code': 'Code',
  'drawing': 'Drawing',
  'import': 'Import',
  'automation': 'Automation',
  'other': 'Other',
};

bool isNewerVersion(String offered, String have) => ExtensionService.isNewerVersion(offered, have);

/// Opens the store: what extensions there are, with what each says about itself, and a button to install one. Installing goes the
/// way a file does (the same checks, the same dialog that shows what the extension asks to be allowed to do): the store only fetches the file.
Future<void> showExtensionStore(BuildContext context, ExtensionService service, {ExtensionStoreClient? client}) async {
  final use = client ?? await ExtensionStoreClient.forSettings();
  if (!context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ExtensionStorePage(service: service, client: use)));
}

/// Fetches the zip of [e], checks that it is the one listed and what the listing says it is, and installs it. A new extension, and an
/// update that asks for more permissions or websites than the installed version, are shown to the person first (the new asks marked);
/// an update that asks for nothing more goes in place and keeps the settings and data. Gives what to tell the person, or null when they
/// said no.
Future<String?> installFromStore(BuildContext context, ExtensionService service, ExtensionStoreClient client, StoreEntry e) async {
  try {
    final package = await service.fetchStorePackage(client, e);
    final m = package.manifest;
    if (!context.mounted) return null;
    final before = service.byId(m.id)?.manifest;
    if (ExtensionService.needsApproval(before, m) && !await confirmInstall(context, m, before: before)) return null;
    await service.installStorePackage(package, client);
    return before == null ? tr('Installed {name}. It is off until you switch it on in Settings → Extensions.', {'name': m.name}) : tr('Updated {name} to {version}.', {'name': m.name, 'version': m.version});
  } on StoreException catch (x) {
    return tr(x.message, x.args);
  } on ManifestException catch (x) {
    return tr('Could not install it: {error}', {'error': x.message});
  } catch (x) {
    return tr('Could not install it: {error}', {'error': userMessage(x)});
  }
}

class ExtensionStorePage extends StatefulWidget {
  final ExtensionService service;
  final ExtensionStoreClient client;
  const ExtensionStorePage({super.key, required this.service, required this.client});

  @override
  State<ExtensionStorePage> createState() => _ExtensionStorePageState();
}

class _ExtensionStorePageState extends State<ExtensionStorePage> {
  // what the store sent for the current search and filter (the store does the searching, a page at a time)
  final List<StoreEntry> _entries = [];
  Map<String, int> _categories = {};
  int _total = 0;
  Object? _error;
  bool _loading = false;
  bool _loaded = false;
  int _generation = 0;
  Timer? _debounce;
  String _query = '';
  String? _category;
  final _logos = <String, Future<Uint8List?>>{};
  final _busy = <String>{};

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _reload() {
    _logos.clear();
    _load(more: false);
  }

  /// Asks the store for the first page of the current search, or for the next one; an answer to an earlier search is dropped.
  Future<void> _load({required bool more}) async {
    if (!widget.client.configured) return;
    final mine = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      if (!more) _loaded = false;
    });
    try {
      final page = await widget.client.page(query: _query, category: _category, offset: more ? _entries.length : 0);
      if (!mounted || mine != _generation) return;
      final off = await widget.service.applyRevocations(widget.client.base.host, page.revoked);
      if (off.isNotEmpty) _say(tr('The store revoked {names}: switched off.', {'names': off.join(', ')}));
      for (final e in page.entries) {
        widget.service.noteUpdate(e, widget.client.base.host);
      }
      if (!mounted || mine != _generation) return;
      setState(() {
        if (!more) _entries.clear();
        final known = {for (final e in _entries) e.id};
        _entries.addAll(page.entries.where((e) => !known.contains(e.id)));
        _total = page.total;
        if (page.categories.isNotEmpty || _category == null) _categories = page.categories;
        _loaded = true;
        _loading = false;
        // a page that brought nothing new ends the list, whatever the total says
        if (page.entries.isEmpty) _total = _entries.length;
      });
    } catch (x) {
      if (!mounted || mine != _generation) return;
      setState(() {
        _error = x;
        _loading = false;
      });
    }
  }

  void _search(String v) {
    _query = v;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () => _load(more: false));
  }

  void _pickCategory(String? c) {
    _category = c;
    _load(more: false);
  }

  Future<Uint8List?> _logo(StoreEntry e) => _logos.putIfAbsent(e.id, () => widget.client.logo(e));

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(text), duration: const Duration(seconds: 8)));
  }

  /// Installs or updates [e] (see [installFromStore]) and says how it went.
  Future<void> _install(StoreEntry e) async {
    if (_busy.contains(e.id)) return;
    setState(() => _busy.add(e.id));
    try {
      final done = await installFromStore(context, widget.service, widget.client, e);
      if (done != null) _say(done);
    } finally {
      if (mounted) setState(() => _busy.remove(e.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: widget.client.base.host == Uri.parse(extensionStoreAddress).host ? const Text('Extension store') : Text.verbatim('${tr('Extension store')} · ${widget.client.base.host}'),
        actions: [IconButton(key: const ValueKey('store-reload'), tooltip: tr('Reload'), onPressed: _reload, icon: const Icon(Symbols.refresh))],
      ),
      body: ListenableBuilder(
        listenable: widget.service,
        builder: (context, _) {
          if (!widget.client.configured) return _message(tr('No extension store is set up in this version of the app.'), icon: Symbols.storefront);
          if (_error != null && !_loaded) {
            final x = _error;
            return _message(x is StoreException ? tr(x.message, x.args) : tr('The store could not be reached.'), icon: Symbols.cloud_off, retry: true);
          }
          // the first answer has not come yet (and nothing has been asked yet: the first page is asked for in initState)
          if (!_loaded && _entries.isEmpty && _query.isEmpty && _category == null) return const Center(child: CircularProgressIndicator());
          return _list(context);
        },
      ),
    );
  }

  Widget _message(String text, {required IconData icon, bool retry = false}) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 40, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text.verbatim(text, textAlign: TextAlign.center),
            if (retry) ...[
              const SizedBox(height: 12),
              OutlinedButton(key: const ValueKey('store-retry'), onPressed: _reload, child: const Text('Try again')),
            ],
          ]),
        ),
      );

  Widget _list(BuildContext context) {
    final categories = _categories.keys.where((c) => c.isNotEmpty).toList()..sort();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        if (!widget.service.canRun)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(tr('The script engine is not available on this device: extensions can be installed but not run.'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        TextField(
          key: const ValueKey('store-search'),
          decoration: InputDecoration(prefixIcon: const Icon(Symbols.search, size: 18), hintText: tr('Search extensions'), isDense: true, border: const OutlineInputBorder()),
          onChanged: _search,
        ),
        if (categories.length > 1 || _category != null) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 4, children: [
            ChoiceChip(key: const ValueKey('store-category-all'), label: const Text('All'), selected: _category == null, onSelected: (_) => _pickCategory(null)),
            for (final c in categories)
              ChoiceChip(key: ValueKey('store-category-$c'), label: Text.verbatim(tr(_categoryNames[c] ?? c)), selected: _category == c, onSelected: (_) => _pickCategory(c)),
          ]),
        ],
        const SizedBox(height: 8),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Center(child: Text.verbatim(_error is StoreException ? tr((_error as StoreException).message, (_error as StoreException).args) : tr('The store could not be reached.'))),
          )
        else if (_loaded && _entries.isEmpty)
          Padding(padding: const EdgeInsets.all(24), child: Center(child: Text(_query.trim().isEmpty && _category == null ? tr('The store has no extensions yet.') : tr('Nothing matches.'))))
        else
          for (final e in _entries) _card(context, e),
        if (_loading) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
        if (!_loading && _loaded && _entries.length < _total)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Center(child: OutlinedButton(key: const ValueKey('store-more'), onPressed: () => _load(more: true), child: const Text('Show more'))),
          ),
      ],
    );
  }

  Widget _logoBox(StoreEntry e, double size) => SizedBox(
        width: size,
        height: size,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(size / 5),
          child: FutureBuilder<Uint8List?>(
            future: _logo(e),
            builder: (context, snap) {
              final bytes = snap.data;
              if (bytes == null) return ColoredBox(color: Theme.of(context).colorScheme.surfaceContainerHighest, child: Icon(Symbols.extension, size: size * 0.5));
              return Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => const Icon(Symbols.extension));
            },
          ),
        ),
      );

  Widget _button(StoreEntry e) {
    final installed = widget.service.byId(e.id);
    final busy = _busy.contains(e.id);
    final upToDate = installed != null && !isNewerVersion(e.version, installed.manifest.version);
    final label = upToDate ? tr('Installed') : installed != null ? tr('Update') : tr('Install');
    final install = FilledButton.tonal(
      key: ValueKey('store-install-${e.id}'),
      onPressed: busy || upToDate ? null : () => _install(e),
      child: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : Text.verbatim(label),
    );
    if (installed == null) return install;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
      install,
      TextButton(
        key: ValueKey('store-remove-${e.id}'),
        style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
        onPressed: busy ? null : () => _remove(e),
        child: Text(tr('Remove')),
      ),
    ]);
  }

  /// Asks, then deletes the extension's files and its saved state.
  Future<void> _remove(StoreEntry e) async {
    final name = widget.service.byId(e.id)?.manifest.name ?? e.name;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text.verbatim(tr('Remove {name}?', {'name': name})),
        content: Text(tr('The extension is deleted from this device. You can install it again from the store.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
          TextButton(key: const ValueKey('store-remove-confirm'), onPressed: () => Navigator.pop(context, true), child: Text(tr('Remove'))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.service.remove(e.id);
      _say(tr('Removed {name}.', {'name': name}));
    } catch (x) {
      _say(tr('Could not remove it: {error}', {'error': userMessage(x)}));
    }
  }

  Widget _card(BuildContext context, StoreEntry e) {
    final scheme = Theme.of(context).colorScheme;
    final asks = e.permissions.isEmpty ? tr('Asks for no permission') : tr('Asks for {count} permissions', {'count': e.permissions.length});
    return Card(
      key: ValueKey('store-entry-${e.id}'),
      margin: const EdgeInsets.only(top: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _details(e),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _logoBox(e, 56),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.verbatim('${e.name}  ·  ${e.version}', style: Theme.of(context).textTheme.titleSmall),
                if (e.author.isNotEmpty) Text.verbatim(e.author, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
                const SizedBox(height: 2),
                Text.verbatim(e.summary),
                const SizedBox(height: 4),
                Text.verbatim(asks, style: TextStyle(color: e.permissions.isEmpty ? scheme.onSurfaceVariant : scheme.error, fontSize: 12)),
                if (widget.service.byId(e.id) case final have? when isNewerVersion(e.version, have.manifest.version))
                  Text(tr('Update available (you have {version})', {'version': have.manifest.version}), key: ValueKey('store-update-${e.id}'), style: TextStyle(color: scheme.primary, fontSize: 12, fontWeight: FontWeight.w600)),
              ]),
            ),
            const SizedBox(width: 8),
            _button(e),
          ]),
        ),
      ),
    );
  }

  /// A longer page for one extension: what it says about itself and what it asks for, before anything is downloaded.
  void _details(StoreEntry e) {
    showDialog<void>(
      context: context,
      builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        return PlatformAlertDialog(
          key: ValueKey('store-details-${e.id}'),
          title: Row(children: [_logoBox(e, 40), const SizedBox(width: 12), Expanded(child: Text.verbatim(e.name))]),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.verbatim([e.version, if (e.author.isNotEmpty) e.author, if (e.updated.isNotEmpty) e.updated, '${(e.size / 1024).ceil()} KB'].join('  ·  '), style: TextStyle(color: scheme.onSurfaceVariant)),
                const SizedBox(height: 8),
                Text.verbatim(e.description.isEmpty ? e.summary : e.description),
                const SizedBox(height: 12),
                Text(tr('It asks to be allowed to:'), style: Theme.of(context).textTheme.labelLarge),
                if (e.permissions.isEmpty) Text(tr('Nothing: it only works on the text it is given.')),
                for (final id in e.permissions)
                  Text.verbatim('• ${ExtensionPermission.byId(id) == null ? id : tr(ExtensionPermission.byId(id)!.description)}${id == 'network' && e.hosts.isNotEmpty ? ' (${e.hosts.join(', ')})' : ''}',
                      style: TextStyle(color: scheme.error)),
                if (e.tags.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text.verbatim(e.tags.map((t) => '#$t').join('  '), style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
                ],
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
            ListenableBuilder(
              listenable: widget.service,
              builder: (context, _) => _button(e),
            ),
          ],
        );
      },
    );
  }
}
