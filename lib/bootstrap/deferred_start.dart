import 'dart:async';

import '../util/startup_loads.dart';

typedef StartStep = Future<void> Function();

/// Loads what the first screen does not need, after it is up, in the order the parts depend on each other:
///  - [editor] and [local] (files and plugins) and [keystore] start together;
///  - [automations] after all of them, so that a rule finds its models and accounts. The keystore is only waited for [keystorePatience];
///    then [release] lets through the events that were announced meanwhile;
///  - [later] beside it: what was never needed for a screen (each waits for what it needs itself).
///
/// Every step is expected to catch its own failures (see `withKeystore` and `step` in the wiring).
Future<void> runDeferredStart({
  required StartupLoads loads,
  required List<StartStep> editor,
  required List<StartStep> local,
  required List<StartStep> keystore,
  required StartStep automations,
  required void Function() release,
  required List<StartStep> later,
  Duration keystorePatience = const Duration(seconds: 10),
}) async {
  // (typed void, not a list: [Future.timeout] below needs an `onTimeout` of the future's own type)
  Future<void> all(List<StartStep> steps) => Future.wait([for (final s in steps) s()]).then<void>((_) {});
  final editorDone = all(editor).whenComplete(loads.editor.complete);
  final Future<void> localDone = Future.wait([editorDone, all(local)]).then<void>((_) {}).whenComplete(loads.local.complete);
  final keystoreDone = all(keystore).whenComplete(loads.keystore.complete);
  Future<void> rules() async {
    try {
      await localDone;
      await keystoreDone.timeout(keystorePatience, onTimeout: () {});
      await automations();
    } finally {
      release();
      loads.automations.complete();
    }
  }

  await Future.wait([rules(), keystoreDone, all(later)]);
}
