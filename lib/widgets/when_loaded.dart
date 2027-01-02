import 'dart:async';

import 'package:flutter/material.dart' hide Text;

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../util/availability.dart';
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

/// Builds [builder] with whether something is there, still loading, or not there and why; again once [part] is loaded. After [patience] it
/// is no longer said to be loading (a keystore may never answer).
class AvailabilityBuilder extends StatefulWidget {
  final Loaded? part;
  final bool Function() ready;
  final String Function() because;
  final Widget Function(BuildContext context, Availability availability) builder;
  final Duration patience;

  const AvailabilityBuilder({super.key, required this.part, required this.ready, required this.because, required this.builder, this.patience = const Duration(seconds: 8)});

  @override
  State<AvailabilityBuilder> createState() => _AvailabilityBuilderState();
}

class _AvailabilityBuilderState extends State<AvailabilityBuilder> {
  bool _gaveUp = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _wait();
  }

  @override
  void didUpdateWidget(AvailabilityBuilder old) {
    super.didUpdateWidget(old);
    if (!identical(old.part, widget.part)) _wait();
  }

  void _wait() {
    _timer?.cancel();
    _gaveUp = false;
    final part = widget.part;
    if (part == null || part.isDone) return;
    _timer = Timer(widget.patience, () {
      if (mounted) setState(() => _gaveUp = true);
    });
    unawaited(part.done.then((_) {
      if (!mounted || !identical(part, widget.part)) return;
      _timer?.cancel();
      setState(() {});
    }));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, Availability.of(ready: widget.ready(), part: _gaveUp ? null : widget.part, because: widget.because));
}

/// A line that says something is still being loaded, where it would otherwise say it is not set up.
class LoadingLine extends StatelessWidget {
  const LoadingLine({super.key});

  @override
  Widget build(BuildContext context) => const Row(key: ValueKey('loading-line'), mainAxisSize: MainAxisSize.min, children: [
        SizedBox(width: 14, height: 14, child: CircularProgressIndicator.adaptive(strokeWidth: 2)),
        SizedBox(width: 10),
        Text('Loading...'),
      ]);
}
