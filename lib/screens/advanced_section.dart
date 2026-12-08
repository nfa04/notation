import 'package:flutter/material.dart' hide Text;
import '../data/settings_repository.dart';
import '../l10n/text.dart';

/// Settings that most people never need. They are shown only while "Show advanced settings" is on (one switch for the whole settings
/// page, see [AdvancedScope]), and then open, under a small "Advanced" tag: nothing to unfold one by one.
/// A block that is [changed] (something in it is not at its default) is shown even while the switch is off, so that a setting somebody
/// changed never disappears from sight.
/// Outside an [AdvancedScope] (a section shown on its own) the block is always shown.
class AdvancedSection extends StatelessWidget {
  final List<Widget> children;

  /// What the block is about ('Prompts', 'Server and relay'); the plain 'Advanced' when it is a few loose settings.
  final String label;
  final bool changed;

  const AdvancedSection({super.key, required this.children, this.label = 'Advanced', this.changed = false});

  @override
  Widget build(BuildContext context) {
    if (!changed && !AdvancedScope.shown(context)) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(key: ValueKey('advanced-$label'), children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(4)),
            child: Text('Advanced', style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
          ),
          if (label != 'Advanced') ...[
            const SizedBox(width: 8),
            Flexible(child: Text(label, style: Theme.of(context).textTheme.titleSmall)),
          ],
        ]),
      ),
      ...children,
    ]);
  }
}

/// Whether the advanced settings are shown, for everything below it. It is a setting of this device only (it does not sync:
/// see `syncedSetting`), off at first.
class AdvancedScope extends StatefulWidget {
  final SettingsRepository? settings;
  final Widget child;

  const AdvancedScope({super.key, required this.settings, required this.child});

  static const settingKey = 'settings_advanced';

  /// The saved choice of each settings store, read once at the start of the app ([preload]); not read when the page opens, so that opening
  /// it does no database work (a store that was not preloaded starts with them hidden).
  static final _saved = Expando<bool>();

  static Future<void> preload(SettingsRepository settings) async {
    try {
      _saved[settings] = await settings.get(settingKey) == 'true';
    } catch (_) {
      // (hidden, as at first)
    }
  }

  /// Whether advanced settings are shown here (outside a scope: yes).
  static bool shown(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_AdvancedShown>()?.notifier?.value ?? true;

  /// The switch of the scope around [context], to turn it on or off (none outside a scope).
  static ValueNotifier<bool>? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_AdvancedShown>()?.notifier;

  @override
  State<AdvancedScope> createState() => _AdvancedScopeState();
}

class _AdvancedScopeState extends State<AdvancedScope> {
  late final _shown = ValueNotifier(widget.settings == null ? false : AdvancedScope._saved[widget.settings!] ?? false);

  @override
  void initState() {
    super.initState();
    _shown.addListener(_save);
  }

  void _save() {
    final settings = widget.settings;
    if (settings == null) return;
    AdvancedScope._saved[settings] = _shown.value;
    settings.set(AdvancedScope.settingKey, '${_shown.value}');
  }

  @override
  void dispose() {
    _shown.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _AdvancedShown(notifier: _shown, child: widget.child);
}

class _AdvancedShown extends InheritedNotifier<ValueNotifier<bool>> {
  const _AdvancedShown({required super.notifier, required super.child});
}

/// The "Show advanced settings" switch of the [AdvancedScope] around it.
class AdvancedSwitch extends StatelessWidget {
  const AdvancedSwitch({super.key});

  @override
  Widget build(BuildContext context) {
    final shown = AdvancedScope.of(context);
    if (shown == null) return const SizedBox.shrink();
    // (one node for a screen reader: the switch, labelled by its text)
    return MergeSemantics(child: Row(mainAxisSize: MainAxisSize.min, children: [
      Text(MediaQuery.sizeOf(context).width < 600 ? 'Advanced' : 'Show advanced settings', style: Theme.of(context).textTheme.bodyMedium),
      const SizedBox(width: 4),
      Switch.adaptive(key: const ValueKey('settings-advanced'), value: shown.value, onChanged: (v) => shown.value = v),
      const SizedBox(width: 8),
    ]));
  }
}
