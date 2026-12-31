import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// How the app is put together (lib/bootstrap/), read from the source: which part is loaded in which wave and in which order, what is
/// disposed, and what is handed to a service only after it was built. See docs/architecture/01-bootstrap-core-di.md.
///
/// The names are compared without a module in front (`calendarModule.caldav.load` is `caldav.load`): moving code changes none of them.

/// The most lines service_wiring.dart may have. Lower it when it shrinks.
const _maxLines = 863;

/// Waited for before the first frame.
const _firstFrame = [
  'caldav.load', 'device.load', 'ics.load', 'appTheme.load', 'accessibility.load', 'stylus.load', 'shortcuts.load', 'style.load', //
  'profile.load', 'features.load', 'BrushLibrary().load', 'aiSwitch.load', 'ai.load', 'reminders.load', 'updates.load updates.checkIfDue',
];

/// The waves after the first frame (see runDeferredStart): the name of each step, then what it calls.
const _waves = <String, List<String>>{
  'editor': [
    'The handwriting reader: handwriting.load',
    'The formula reader: math.load',
    'The extensions: extensions.load',
    'The chat model: summaryModel.load',
  ],
  'local': [
    'The speech model: speech.load',
    'The spelling: spell.load glm.stopWaitingForPrompt',
    'The text reader of pictures: ocr.load',
    'The subject model: subject.load',
    'The title model: llm.load',
    'The sentence model: embeddings.load',
    'Emptying the old trash of tasks and reminders: tasks.purgeTrashed reminders.purgeTrashed',
  ],
  'keystore': [
    'The S3 storage: s3.load',
    'The Notation Server account: notationServer.load',
    's.label: s.load',
    'The relay for connections: ice.load',
    'The AI provider in the cloud: cloudModel.load',
    'The agent connection: mcp.load',
  ],
  'later': [
    'The citations: citations.load',
    'The courses: courses.load',
    'The focus timer: focus.load',
    'The timetables: timetable.load',
    'The study plans: planner.load planner.start mirror.load caldav.addListener mirror.runSoon mirror.runSoon reminders.start',
    'The sharing and the sync: keystore.done markers.load collab.load cloudSync.load sync.load nativeShares.load nativeShares.refreshIncoming '
        'NetworkWatch.guarded RtcChannel.dropAll collab.wake sync.wake nativeShares.wake',
  ],
};

/// What is started while wiring, in this order (before the first frame is up).
const _started = [
  'settings.readAhead(', 'settings.dropReadAhead(', 'checkStoreUpdates(', 'FileGc.schedule(', 'NoteEventSource(', 'IdleSource(', //
  'addGlobalRoute(', 'addHandler(', 'BackgroundInkReading(', 'transcription.start(', 'ActivitySource(', 'MinuteSource(', 'TickSource(',
];

/// What `dispose` of the wired app does, in this order.
const _disposed = ['knowledge.stopIndexing', 'studentContext.dispose', 'masteryService.dispose', 'graphs.dispose'];

/// What a service gets after it was built, and why. Nothing is added here; what goes away is struck off.
const _late = <String, String>{
  // cycles: each side needs the other
  'sync.cloud': 'cycle: the cloud sync is built on the device sync, which asks it what it carries',
  'cloudSync': 'cycle: the same, the local name the device sync reads',
  'nativeSharesRef': 'cycle: the device sync reloads the shares, which are built on it',
  'collab.serverRoom': 'cycle: rooms need the cloud sync and the shares, both built on the live sessions',
  'collab.nativeShares': 'cycle: the shares are built on the live sessions',
  'locks.devicesWithoutLocks': 'cycle: the sync is built on the locks, which ask it for the other devices',
  'focus.announce': 'cycle: reminders need the planner, which needs the focus log, which announces through reminders',
  // the window: what the screens answer (the one place for this is AppServices._connect)
  'automations.openEditor': 'window',
  'sync.library.busy': 'window',
  'exporter.host': 'window',
  'reminders.onOpen': 'window',
  'planner.mastery': 'window: also set by the shell for tests',
  'planner.topics': 'window: made where the services of a test are connected too',
  'planner.maker': 'window: made where the services of a test are connected too',
  'planner.facts': 'layer: what answers it lives with the screens',
  // process-wide
  'ReconnectingSocket.tokenFor': 'global',
  'UpdateCheck.instance': 'global',
  'CustomBrushes.keeper': 'global',
  'CustomBrushes.extensionKeeper': 'global',
  'AppLanguage.instance': 'global',
  'FirstWeekday.instance': 'global',
  'AppDatabase.damaged.value': 'global',
  'AppDatabase.tidying.value': 'global',
  'ErrorWidget.builder': 'global',
  'FlutterError.onError': 'global',
  'PlatformDispatcher.instance.onError': 'global',
  'currentHandProfile.value': 'global',
  // to be handed to the constructor instead
  'noteFiles.audio': 'order',
  'noteFiles.history': 'order',
  'autoTraining': 'order',
  'handwriting.auto': 'order',
  'handwriting.glm.personalWords': 'order',
  'handwriting.glm.wordCheck': 'order',
  '..lockedNotes': 'order', // planner.lockedNotes
  '..noteRepository': 'order', // planner.noteRepository
  'planner.focusMinutes': 'order',
  '..keepOff': 'order', // mirror.keepOff
  '..studyStart': 'order', // reminders.studyStart
  '..eventAlarms': 'order', // reminders.eventAlarms
  '..editedOf': 'order', // share.markers.editedOf
  '..exportOf': 'order', // share.markers.exportOf
  'collab.attachShare()': 'order: it starts timers and the inbox, so the call stays where it is',
  'collab.history': 'order',
  '..beforeContent': 'order', // sync.library.beforeContent
  '..afterContent': 'order', // sync.library.afterContent
  '..onLockChanged': 'order', // sync.library.onLockChanged
  'collab.useProfile()': 'order',
  'sync.live': 'order',
  'nativeShares.live': 'order',
  'nativeShares.onReceived': 'order',
  '..onCaptured': 'order', // capture.onCaptured
};

/// [source] without its comments.
String _code(String source) => source.replaceAllMapped(
      RegExp(r'''('(?:\\.|[^'\\\n])*'|"(?:\\.|[^"\\\n])*")|//[^\n]*'''),
      (m) => m.group(1) ?? '',
    );

/// What is between the bracket at [open] and the one that closes it.
String _inside(String code, int open) {
  var depth = 0;
  String? quote;
  for (var i = open; i < code.length; i++) {
    final c = code[i];
    if (quote != null) {
      if (c == r'\') {
        i++;
      } else if (c == quote) {
        quote = null;
      }
    } else if (c == "'" || c == '"') {
      quote = c;
    } else if ('([{'.contains(c)) {
      depth++;
    } else if (')]}'.contains(c)) {
      if (--depth == 0) return code.substring(open + 1, i);
    }
  }
  throw StateError('no closing bracket after $open');
}

/// The elements of a list, from what is between its brackets.
List<String> _elements(String list) {
  final out = <String>[];
  var depth = 0, from = 0;
  String? quote;
  for (var i = 0; i < list.length; i++) {
    final c = list[i];
    if (quote != null) {
      if (c == r'\') {
        i++;
      } else if (c == quote) {
        quote = null;
      }
    } else if (c == "'" || c == '"') {
      quote = c;
    } else if ('([{'.contains(c)) {
      depth++;
    } else if (')]}'.contains(c)) {
      depth--;
    } else if (c == ',' && depth == 0) {
      out.add(list.substring(from, i));
      from = i + 1;
    }
  }
  out.add(list.substring(from));
  return [for (final e in out) if (e.trim().isNotEmpty) e.trim()];
}

const _verbs = 'load|start|runSoon|refreshIncoming|addListener|purgeTrashed|wake|dropAll|guarded|done|stopWaitingForPrompt|checkIfDue|stopIndexing|dispose';

String _calls(String code) => [
      for (final m in RegExp('(BrushLibrary\\(\\w+\\)|\\b\\w+)[!?]?\\.($_verbs)\\b').allMatches(code))
        '${m.group(1)!.replaceFirst(RegExp(r'\(.*\)'), '()')}.${m.group(2)}',
    ].join(' ');

/// A step as `name: calls`.
String _step(String element) {
  final named = RegExp(r'''\b(?:step|kept)\(\s*(?:'([^']*)'|([\w.]+))''').firstMatch(element);
  return '${named?.group(1) ?? named?.group(2)}: ${_calls(element)}';
}

void main() {
  final wiring = File('lib/bootstrap/service_wiring.dart').readAsStringSync();
  final bootstrap = [
    for (final f in Directory('lib/bootstrap').listSync(recursive: true).whereType<File>().toList()..sort((a, b) => a.path.compareTo(b.path)))
      if (f.path.endsWith('.dart')) _code(f.readAsStringSync()),
  ];
  // the file that runs the start
  final plan = bootstrap.firstWhere((c) => c.contains('await runDeferredStart('));

  test('what is waited for before the first frame', () {
    final end = plan.indexOf('settings.dropReadAhead(');
    final list = _inside(plan, plan.lastIndexOf('Future.wait([', end) + 'Future.wait('.length);
    expect([for (final e in _elements(list)) _calls(e)], _firstFrame);
  });

  test('which step is in which wave after it, in which order', () {
    final call = _inside(plan, plan.indexOf('await runDeferredStart(') + 'await runDeferredStart'.length);
    for (final wave in _waves.entries) {
      final list = _inside(call, call.indexOf('${wave.key}: [') + wave.key.length + 2);
      expect([for (final e in _elements(list)) _step(e)], wave.value, reason: wave.key);
    }
    expect(call, contains("automations: () => step('The automations', automations.load)"));
    expect(call, contains('release: events.release'));
  });

  test('what is started while wiring keeps its order', () {
    var at = 0;
    for (final s in _started) {
      final next = plan.indexOf(s, at);
      expect(next, isNonNegative, reason: '$s is gone or moved before what it came after');
      at = next;
    }
  });

  test('what is disposed, in which order', () {
    expect(_calls(_inside(plan, plan.indexOf('{', plan.indexOf('dispose: ()')))), _disposed.join(' '));
  });

  test('no new assignment after construction', () {
    final services = _code(File('lib/app_services.dart').readAsStringSync());
    final connect = _inside(services, services.indexOf('{', services.indexOf('void _connect()')));
    final found = <String>{};
    for (final code in [...bootstrap, connect]) {
      final text = code.replaceAll(RegExp(r'\b\w+Module\.'), '');
      // a member of something that exists: `a.b = `, `a.b ??= `, and in a cascade `..b = `
      for (final m in RegExp(r'(?<![\w.])([A-Za-z_]\w*(?:[!?]?\.\w+)+)\s*(?:\?\?)?=(?![=>])').allMatches(text)) {
        found.add(m.group(1)!.replaceAll(RegExp('[!?]'), ''));
      }
      for (final m in RegExp(r'(?<!\.)\.\.(\w+)\s*(?:\?\?)?=(?![=>])').allMatches(text)) {
        found.add('..${m.group(1)}'); // (in a cascade: by the member's name)
      }
      for (final m in RegExp(r'\b(\w+)\.((?:attach|use)(?:Share|Profile)\w*)\(').allMatches(text)) {
        found.add('${m.group(1)}.${m.group(2)}()');
      }
      // a local that is only filled later
      for (final m in RegExp(r'^\s*(?:late final \w+ |\w+\? )(\w+);', multiLine: true).allMatches(text)) {
        if (const {'cloudSync', 'nativeSharesRef', 'autoTraining'}.contains(m.group(1))) found.add(m.group(1)!);
      }
    }
    expect(found.difference(_late.keys.toSet()), isEmpty, reason: 'hand it to the constructor; a real cycle is named in this list');
    expect(_late.keys.toSet().difference(found), isEmpty, reason: 'these are gone: take them out of the list');
  });

  test('service_wiring.dart does not grow', () {
    expect('\n'.allMatches(wiring).length, lessThanOrEqualTo(_maxLines), reason: 'a part of the app brings its own module (lib/bootstrap/modules/)');
  });
}
