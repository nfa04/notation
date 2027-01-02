import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import 'package:notation_content/properties/note_property.dart';
import 'note_picker_dialog.dart';
import '../style/paper_tokens.dart';
import '../style/platform_dialog.dart';

/// The name a type is shown with.
String propertyTypeLabel(PropertyType t) => switch (t) {
      PropertyType.text => tr('Text'),
      PropertyType.number => tr('Number'),
      PropertyType.date => tr('Date'),
      PropertyType.checkbox => tr('Checkbox'),
      PropertyType.select => tr('Select'),
      PropertyType.multiSelect => tr('Multi-select'),
      PropertyType.link => tr('Link to a note'),
    };

/// How a property's value is shown in a chip or a cell.
String propertyDisplay(NoteProperty p, Map<String, String> noteTitles) => switch (p.type) {
      PropertyType.checkbox => p.checked ? tr('Yes') : tr('No'),
      PropertyType.multiSelect => p.items.join(', '),
      PropertyType.link => noteTitles[p.value] ?? '',
      _ => p.value,
    };

/// The properties of a note as a row of chips above it, with a button to add one. A chip opens the editor of that property.
class NotePropertiesStrip extends StatefulWidget {
  final String noteId;
  final NoteRepository repository;
  const NotePropertiesStrip({super.key, required this.noteId, required this.repository});

  @override
  State<NotePropertiesStrip> createState() => _NotePropertiesStripState();
}

class _NotePropertiesStripState extends State<NotePropertiesStrip> {
  List<NoteProperty> _props = const [];
  Map<String, String> _titles = const {};
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.repository.properties.changes.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final props = await widget.repository.properties.forNote(widget.noteId);
    var titles = _titles;
    if (props.any((p) => p.type == PropertyType.link)) {
      titles = {for (final n in await widget.repository.listNotes()) n.id: n.shownTitle};
    }
    if (!mounted) return;
    setState(() {
      _props = props;
      _titles = titles;
    });
  }

  @override
  Widget build(BuildContext context) {
    // (a note without properties takes no room: the first one is added from the palette or the note's menu)
    if (_props.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return SizedBox(
      height: 40,
      child: ListView(
        key: const ValueKey('properties-strip'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: Paper.gapM, vertical: Paper.gapS),
        children: [
          for (final p in _props)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: Paper.gapS),
              child: InkWell(
                key: ValueKey('property-chip-${p.key}'),
                borderRadius: BorderRadius.circular(Paper.radius),
                onTap: () => editNoteProperty(context, widget.repository, widget.noteId, existing: p),
                child: Container(
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: Paper.gapM),
                  decoration: BoxDecoration(border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(Paper.radius)),
                  child: Text.verbatim('${p.key}: ${propertyDisplay(p, _titles)}', style: text.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ),
          TextButton.icon(
            key: const ValueKey('property-add'),
            onPressed: () => editNoteProperty(context, widget.repository, widget.noteId),
            icon: const Icon(Symbols.add, size: 16),
            label: Text('Property'),
          ),
        ],
      ),
    );
  }
}

/// Adds a property to a note, or changes [existing]; the dialog also removes it. Returns whether something was written.
Future<bool> editNoteProperty(BuildContext context, NoteRepository repository, String noteId, {NoteProperty? existing}) async {
  final keys = await repository.properties.keys();
  final notes = await repository.listNotes();
  if (!context.mounted) return false;
  final done = await showDialog<bool>(
    context: context,
    builder: (_) => _PropertyDialog(repository: repository, noteId: noteId, existing: existing, keys: keys, notes: notes),
  );
  return done ?? false;
}

class _PropertyDialog extends StatefulWidget {
  final NoteRepository repository;
  final String noteId;
  final NoteProperty? existing;
  final Map<String, PropertyType> keys;
  final List<NoteSummary> notes;
  const _PropertyDialog({required this.repository, required this.noteId, required this.existing, required this.keys, required this.notes});

  @override
  State<_PropertyDialog> createState() => _PropertyDialogState();
}

class _PropertyDialogState extends State<_PropertyDialog> {
  late final TextEditingController _key = TextEditingController(text: widget.existing?.key ?? '');
  late final TextEditingController _value = TextEditingController(text: _initialText());
  late PropertyType _type = widget.existing?.type ?? PropertyType.text;
  bool _checked = false;
  String _link = '';
  List<String> _options = const [];
  bool _invalid = false;

  String _initialText() {
    final e = widget.existing;
    if (e == null) return '';
    return e.type == PropertyType.multiSelect ? e.items.join(', ') : e.value;
  }

  @override
  void initState() {
    super.initState();
    _checked = widget.existing?.checked ?? false;
    _link = widget.existing?.type == PropertyType.link ? widget.existing!.value : '';
    _loadOptions();
  }

  @override
  void dispose() {
    _key.dispose();
    _value.dispose();
    super.dispose();
  }

  Future<void> _loadOptions() async {
    final k = normalizePropertyKey(_key.text);
    final o = k == null ? const <String>[] : await widget.repository.properties.valuesOf(k);
    if (mounted) setState(() => _options = o);
  }

  String get _valueText => switch (_type) {
        PropertyType.checkbox => _checked ? 'true' : 'false',
        PropertyType.link => _link,
        _ => _value.text,
      };

  Future<void> _save() async {
    final ok = await widget.repository.properties.set(widget.noteId, _key.text, _type, _valueText);
    if (!mounted) return;
    if (!ok) {
      setState(() => _invalid = true);
      return;
    }
    // (a key written in another case than the one it had is that property; one that was renamed leaves the old one behind)
    final old = widget.existing?.key;
    if (old != null && normalizePropertyKey(_key.text)?.toLowerCase() != old.toLowerCase()) await widget.repository.properties.remove(widget.noteId, old);
    if (mounted) Navigator.pop(context, true);
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final d = await showDatePicker(context: context, initialDate: parsePropertyDate(_value.text) ?? now, firstDate: DateTime(1900), lastDate: DateTime(2200));
    if (d != null) setState(() => _value.text = formatPropertyDate(d));
  }

  Future<void> _pickNote() async {
    final id = await showDialog<String>(context: context, builder: (_) => NotePickerDialog(notes: [for (final n in widget.notes) if (n.id != widget.noteId) n], title: 'Link to a note'));
    if (id != null) setState(() => _link = id);
  }

  /// Whether the keyboard may learn from what is typed: not for a locked note.
  bool get _keyboardLearns => !widget.repository.locks.unlocked.contains(widget.noteId);

  Widget _valueField() {
    switch (_type) {
      case PropertyType.checkbox:
        return SwitchListTile(key: const ValueKey('property-checkbox'), contentPadding: EdgeInsets.zero, title: Text('Checked'), value: _checked, onChanged: (v) => setState(() => _checked = v));
      case PropertyType.link:
        final title = widget.notes.where((n) => n.id == _link).map((n) => n.shownTitle).firstOrNull;
        return ListTile(
          key: const ValueKey('property-link'),
          contentPadding: EdgeInsets.zero,
          title: title == null ? Text('No note chosen') : Text.verbatim(title),
          trailing: const Icon(Symbols.link),
          onTap: _pickNote,
        );
      case PropertyType.date:
        return TextField(
          key: const ValueKey('property-value'),
          enableIMEPersonalizedLearning: _keyboardLearns,
          controller: _value,
          decoration: InputDecoration(labelText: tr('Value'), hintText: tr('YYYY-MM-DD'), suffixIcon: IconButton(tooltip: tr('Pick a date'), icon: const Icon(Symbols.calendar_month), onPressed: _pickDate)),
        );
      case PropertyType.select:
      case PropertyType.multiSelect:
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            key: const ValueKey('property-value'),
            enableIMEPersonalizedLearning: _keyboardLearns,
            controller: _value,
            decoration: InputDecoration(labelText: tr('Value'), helperText: _type == PropertyType.multiSelect ? tr('Separate the values with commas') : null),
          ),
          Wrap(spacing: Paper.gapS, children: [
            for (final o in _options.take(12))
              ActionChip(
                label: Text.verbatim(o),
                onPressed: () => setState(() {
                  if (_type == PropertyType.select) {
                    _value.text = o;
                  } else {
                    final have = decodePropertyList(_value.text);
                    if (!have.contains(o)) _value.text = [...have, o].join(', ');
                  }
                }),
              ),
          ]),
        ]);
      default:
        return TextField(
          key: const ValueKey('property-value'),
          enableIMEPersonalizedLearning: _keyboardLearns,
          controller: _value,
          keyboardType: _type == PropertyType.number ? const TextInputType.numberWithOptions(decimal: true, signed: true) : TextInputType.text,
          decoration: InputDecoration(labelText: tr('Value')),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return PlatformAlertDialog(
      title: Text(widget.existing == null ? 'Add a property' : 'Property'),
      scrollable: true,
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Autocomplete<String>(
            initialValue: TextEditingValue(text: _key.text),
            optionsBuilder: (v) => [for (final k in widget.keys.keys) if (k.toLowerCase().contains(v.text.toLowerCase())) k],
            onSelected: (k) {
              _key.text = k;
              final t = widget.keys[k];
              if (t != null) setState(() => _type = t);
              _loadOptions();
            },
            fieldViewBuilder: (context, controller, focus, onSubmit) {
              controller.addListener(() => _key.text = controller.text);
              return TextField(key: const ValueKey('property-key'), enableIMEPersonalizedLearning: _keyboardLearns, controller: controller, focusNode: focus, autofocus: widget.existing == null, decoration: InputDecoration(labelText: tr('Name')));
            },
          ),
          const SizedBox(height: Paper.gapM),
          DropdownButtonFormField<PropertyType>(
            key: const ValueKey('property-type'),
            initialValue: _type,
            decoration: InputDecoration(labelText: tr('Type')),
            items: [for (final t in PropertyType.values) DropdownMenuItem(value: t, child: Text.verbatim(propertyTypeLabel(t)))],
            onChanged: (t) => setState(() {
              if (t != null) _type = t;
            }),
          ),
          const SizedBox(height: Paper.gapM),
          _valueField(),
          if (_invalid) Padding(padding: const EdgeInsets.only(top: Paper.gapM), child: Text('That is not a valid value for this type.', style: TextStyle(color: Theme.of(context).colorScheme.error))),
        ]),
      ),
      actions: [
        if (widget.existing != null)
          TextButton(
            key: const ValueKey('property-remove'),
            onPressed: () async {
              await widget.repository.properties.remove(widget.noteId, widget.existing!.key);
              if (context.mounted) Navigator.pop(context, true);
            },
            child: const Text('Remove'),
          ),
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(key: const ValueKey('property-save'), onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
