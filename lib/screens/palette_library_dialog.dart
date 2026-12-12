import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../data/settings_repository.dart';
import '../export/file_dialogs.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../palette/swatch_formats.dart';
import '../style/platform_dialog.dart';
import '../util/user_message.dart';

/// Takes the palette in [bytes] (an .ase or .gpl file called [fileName]) into [palettes]: a palette with the same name is replaced.
/// Returns the palette taken, or null when the file is not a palette file. It changes only the list it is given; the caller keeps it.
SwatchPalette? importPaletteInto(List<SwatchPalette> palettes, Uint8List bytes, String fileName) {
  final p = tryParseSwatches(bytes, fileName: fileName);
  if (p == null) return null;
  final at = palettes.indexWhere((x) => x.name == p.name);
  if (at >= 0) {
    palettes[at] = p;
  } else {
    palettes.add(p);
  }
  return p;
}

/// The palettes imported from .ase and .gpl files: import one, look at its colours, take colours into the pen colours, export it as
/// .gpl or remove it. Pops the colours to take (the first is the one to draw with), or null.
class PaletteLibraryDialog extends StatefulWidget {
  final SettingsRepository settings;

  /// The pen colours the person added, offered for "Export my colours" (empty: no such button).
  final List<Color> penColours;

  const PaletteLibraryDialog({super.key, required this.settings, this.penColours = const []});

  @override
  State<PaletteLibraryDialog> createState() => _PaletteLibraryDialogState();
}

class _PaletteLibraryDialogState extends State<PaletteLibraryDialog> {
  List<SwatchPalette> _palettes = [];
  SwatchPalette? _open;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    widget.settings.palettes().then((p) {
      if (!mounted) return;
      setState(() {
        _palettes = p;
        _loaded = true;
      });
    });
  }

  void _say(String text) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text.verbatim(text)));

  Future<void> _import() async {
    try {
      final files = await FilePicker.pickFiles();
      if (files.isEmpty || !mounted) return;
      final next = List.of(_palettes);
      SwatchPalette? last;
      var bad = 0;
      for (final f in files) {
        final p = importPaletteInto(next, await f.readAsBytes(), f.name);
        if (p == null) {
          bad++;
        } else {
          last = p;
        }
      }
      if (last != null) {
        await widget.settings.setPalettes(next);
        if (!mounted) return;
        setState(() {
          _palettes = next;
          _open = last;
        });
      }
      if (bad > 0) _say(tr('{n} files are not .ase or .gpl palettes and were left out.', {'n': '$bad'}));
    } catch (e) {
      _say(userMessage(e));
    }
  }

  Future<void> _remove(SwatchPalette p) async {
    final next = List.of(_palettes)..remove(p);
    await widget.settings.setPalettes(next);
    if (!mounted) return;
    setState(() {
      _palettes = next;
      if (_open == p) _open = null;
    });
  }

  Future<void> _export(SwatchPalette p) async {
    try {
      final name = p.name.replaceAll(RegExp(r'[^A-Za-z0-9 _-]'), '_').trim();
      final where = await saveWithDialog(dialogTitle: tr('Export palette'), fileName: '${name.isEmpty ? 'palette' : name}.gpl', bytes: Uint8List.fromList(utf8.encode(writeGpl(p))), extension: 'gpl');
      if (where != null && mounted) _say(tr('Palette exported.'));
    } catch (e) {
      _say(userMessage(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mine = widget.penColours.isEmpty ? null : SwatchPalette(tr('My colours'), [for (final c in widget.penColours) Swatch('', c.toARGB32())]);
    final open = _open;
    return PlatformAlertDialog(
      title: open == null ? Text(tr('Palettes')) : Text.verbatim(open.name),
      content: SizedBox(
        width: 320,
        child: open != null
            ? SingleChildScrollView(
                child: Wrap(spacing: 10, runSpacing: 10, children: [
                  for (final (i, s) in open.swatches.indexed)
                    Tooltip(
                      message: s.name,
                      child: InkWell(
                        key: ValueKey('palette-swatch-$i'),
                        customBorder: const CircleBorder(),
                        onTap: () => Navigator.pop(context, [Color(s.argb)]),
                        child: Container(width: 40, height: 40, decoration: BoxDecoration(color: Color(s.argb), shape: BoxShape.circle, border: Border.all(color: scheme.outlineVariant, width: 2))),
                      ),
                    ),
                ]),
              )
            : !_loaded
                ? const SizedBox(height: 48, child: Center(child: CircularProgressIndicator.adaptive()))
                : Column(mainAxisSize: MainAxisSize.min, children: [
                    if (_palettes.isEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(tr('Import a palette from an .ase (Adobe) or .gpl (GIMP, Inkscape) file to use its colours as pen colours.'))),
                    Flexible(
                      child: ListView(shrinkWrap: true, children: [
                        for (final p in _palettes)
                          ListTile(
                            key: ValueKey('palette-${p.name}'),
                            dense: true,
                            title: Text.verbatim(p.name),
                            subtitle: Text(tr('{n} colours', {'n': '${p.swatches.length}'})),
                            onTap: () => setState(() => _open = p),
                            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                              IconButton(tooltip: tr('Export palette'), icon: const Icon(Symbols.ios_share, size: 18), onPressed: () => _export(p)),
                              IconButton(key: ValueKey('palette-remove-${p.name}'), tooltip: tr('Remove palette'), icon: const Icon(Symbols.delete, size: 18), onPressed: () => _remove(p)),
                            ]),
                          ),
                      ]),
                    ),
                    if (mine != null) TextButton.icon(key: const ValueKey('palette-export-mine'), icon: const Icon(Symbols.ios_share, size: 18), label: Text(tr('Export my colours...')), onPressed: () => _export(mine)),
                  ]),
      ),
      actions: [
        if (open != null) TextButton(onPressed: () => setState(() => _open = null), child: Text(tr('Back'))),
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
        if (open == null) FilledButton(key: const ValueKey('palette-import'), onPressed: _import, child: Text(tr('Import palette...'))),
        if (open != null && open.swatches.length > 1)
          FilledButton(key: const ValueKey('palette-take-all'), onPressed: () => Navigator.pop(context, [for (final s in open.swatches) Color(s.argb)]), child: Text(tr('Add all'))),
      ],
    );
  }
}
