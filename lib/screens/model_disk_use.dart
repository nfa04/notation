import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../ink/ink_recognizer.dart' show HandwritingStatus;
import '../llm/model_files.dart';
import '../widgets/paper.dart';

/// The room the downloaded models take on the device, in all and one by one, with a button to remove each.
/// A size in bytes as the person reads it (KB, MB or GB).
String byteSizeText(int bytes) => _ModelDiskUseState._size(bytes);

class ModelDiskUse extends StatefulWidget {
  /// The models to list, with the name they are shown under.
  final List<({String name, ModelFilesService service})> models;

  const ModelDiskUse({super.key, required this.models});

  @override
  State<ModelDiskUse> createState() => _ModelDiskUseState();
}

class _ModelDiskUseState extends State<ModelDiskUse> {
  /// Name -> bytes on the device (null while it is being counted).
  Map<String, int>? _bytes;
  String? _asking; // (the model whose Remove is waiting for a yes)
  String? _removing;

  @override
  void initState() {
    super.initState();
    _count();
  }

  Future<void> _count() async {
    final found = <String, int>{};
    for (final m in widget.models) {
      try {
        found[m.name] = await m.service.diskBytes();
      } catch (_) {
        found[m.name] = 0;
      }
    }
    if (mounted) setState(() => _bytes = found);
  }

  static String _size(int bytes) => bytes < 1 << 20
      ? tr('{n} KB', {'n': (bytes / 1024).ceil()})
      : bytes < 1 << 30
          ? tr('{n} MB', {'n': (bytes / (1 << 20)).round()})
          : tr('{n} GB', {'n': (bytes / (1 << 30)).toStringAsFixed(1)});

  Future<void> _remove(({String name, ModelFilesService service}) m) async {
    setState(() {
      _asking = null;
      _removing = m.name;
    });
    try {
      await m.service.remove();
    } catch (_) {}
    _removing = null;
    await _count();
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    final scheme = Theme.of(context).colorScheme;
    final total = bytes == null ? 0 : bytes.values.fold<int>(0, (a, b) => a + b);
    final held = [for (final m in widget.models) if ((bytes?[m.name] ?? 0) > 0) m];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Downloaded models', style: PaperSection.style(context)),
      const SizedBox(height: 8),
      Text(bytes == null ? tr('Counting ...') : tr('The models on this device take {size} in all.', {'size': _size(total)}),
          key: const ValueKey('model-disk-total'), style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
      for (final m in held)
        Padding(
          key: ValueKey('model-disk-${m.name}'),
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(child: Text.verbatim('${tr(m.name)}: ${_size(bytes![m.name]!)}')),
            if (_removing == m.name)
              const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            else if (_asking == m.name) ...[
              Text('Remove the files?', style: TextStyle(color: scheme.error, fontSize: 12)),
              TextButton(key: ValueKey('model-disk-yes-${m.name}'), onPressed: () => _remove(m), child: const Text('Remove')),
              TextButton(key: ValueKey('model-disk-no-${m.name}'), onPressed: () => setState(() => _asking = null), child: const Text('Keep')),
            ] else
              TextButton.icon(
                key: ValueKey('model-disk-remove-${m.name}'),
                onPressed: m.service.status == HandwritingStatus.downloading ? null : () => setState(() => _asking = m.name),
                icon: const Icon(Symbols.delete, size: 18),
                label: const Text('Remove'),
              ),
          ]),
        ),
    ]);
  }
}
