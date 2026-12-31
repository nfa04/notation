import 'dart:async';

import 'package:flutter/material.dart' hide Text;

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../util/startup_loads.dart';

/// Builds [builder] once [parts] are loaded, so that a page never shows a service as off or empty that is only not read yet. After
/// [patience] it builds all the same (a keystore may never answer), and says that something is missing.
class WhenLoaded extends StatefulWidget {
  final List<Loaded> parts;
  final WidgetBuilder builder;
  final Duration patience;

  const WhenLoaded({super.key, required this.parts, required this.builder, this.patience = const Duration(seconds: 8)});

  @override
  State<WhenLoaded> createState() => _WhenLoadedState();
}

class _WhenLoadedState extends State<WhenLoaded> {
  bool _gaveUp = false;
  Timer? _timer;

  bool get _loaded => widget.parts.every((p) => p.isDone);

  @override
  void initState() {
    super.initState();
    if (_loaded) return;
    _timer = Timer(widget.patience, () {
      if (mounted) setState(() => _gaveUp = true);
    });
    unawaited(Future.wait([for (final p in widget.parts) p.done]).then((_) {
      _timer?.cancel();
      if (mounted) setState(() {});
    }));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loaded && !_gaveUp) return widget.builder(context);
    if (!_gaveUp) return const Center(child: CircularProgressIndicator.adaptive());
    // (the page keeps its place when the rest arrives and the notice goes: what was being filled in is not thrown away)
    return Column(children: [
      if (!_loaded)
        Material(
          color: Theme.of(context).colorScheme.errorContainer,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text(tr('Some things are still loading, so they may show as not set up. If the system asks to unlock its keystore, do that first.'), style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer)),
          ),
        ),
      Expanded(child: widget.builder(context)),
    ]);
  }
}
