import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/note_agent.dart' show PlacingApi;
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/mcp/agent_editable.dart';
import 'package:notes/mcp/stored_note_api.dart';
import 'package:notes/models/canvas_models.dart';
import 'package:notes/models/editor_handles.dart';
import 'package:notes/models/image_item.dart';
import 'package:notes/models/page_format.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'support/note_shape.dart';

/// The same write through the open editor's API and through [StoredNoteApi] on a note that is not open: today the two do not do quite
/// the same, and [knownDifferences] says where. The list may only get shorter: a new difference fails, and so does one that is gone and
/// still listed.
///
/// A path is what differs in the note that is left (see [noteShape]), in what the call gave back (`returns`), in the refusal (`error`)
/// or in the record of where text came from (`origin`).
const knownDifferences = <String, Set<String>>{
  // the editor gives the title back, StoredNoteApi nothing; a caller waits for neither
  'setTitle': {'returns'},
  // a note that is not open offers no moving of text (MCP has no such tool either)
  'moveText': {'document', 'error', 'returns'},
  'arrangeText': {'document', 'error', 'returns'},
  // the ids of new boxes are made differently
  'addTextBox': {'returns'},
  'addTextBox without a place': {'returns'},
  'addTextBox on a canvas': {'returns'},
  // the editor writes where there is room in what is in view; without one, the box goes below everything, and is wider
  'insertText on a canvas': {'boxes.width', 'boxes.x', 'boxes.y'},
};

typedef _Call = Future<Object?> Function(ExtensionApi api, AgentEditable? open);

/// The calls that only an editor has so far.
PlacingApi _placing(ExtensionApi api) => api is PlacingApi ? api as PlacingApi : (throw ExtensionError('Not offered for a note that is not open.'));

const _document = 'Alpha beta gamma.\n\n## Part two\n\nThe quick brown fox {++jumps++} high.';

const _line = [
  {'points': [[100, 100], [200, 140]], 'width': 3, 'color': '#336699'},
];

final _cases = <String, ({_Call call, bool canvas})>{
  for (final (name, call) in <(String, _Call)>[
    ('insertText', (api, _) => api.insertText('Added at the end.')),
    ('insertTextAt after', (api, _) => api.insertTextAt('Added after.', after: 'Alpha beta gamma.')),
    ('insertTextAt atStart', (api, _) => api.insertTextAt('Added first.', atStart: true)),
    ('replaceText', (api, _) => api.replaceText('quick', 'slow')),
    ('replaceText in a box', (api, _) => api.replaceText('box words', 'other words')),
    ('formatText', (api, _) => api.formatText({'target': 'quick brown', 'bold': true})),
    ('setTitle', (api, _) => api.setTitle('A new title')),
    ('setDocument', (api, open) async => open != null ? open.agentSetDocument('Only this now.') : (api as StoredNoteApi).setDocument('Only this now.')),
    ('resolveChanges', (api, _) => api.resolveChanges(accept: true)),
    ('moveText', (api, _) => _placing(api).moveText('Alpha beta gamma.', atEnd: true)),
    ('arrangeText', (api, _) async => (await _placing(api).arrangeText('## Part two\n\nThe quick brown fox {++jumps++} high.\n\nAlpha beta gamma.')).changed),
    ('addTextBox', (api, _) => api.addTextBox('A new box.', page: 1, x: 100, y: 200)),
    ('addTextBox without a place', (api, _) => api.addTextBox('A new box.')),
    ('moveTextBox', (api, _) => api.moveTextBox('box1', page: 2, x: 50, y: 60, width: 300)),
    ('deleteTextBox', (api, _) => api.deleteTextBox('box1')),
    ('moveImage', (api, _) => api.moveImage('img1', page: 2, x: 30, y: 40, width: 120)),
    ('deleteImage', (api, _) => api.deleteImage('img1')),
    ('drawStrokes', (api, _) => api.drawStrokes(_line, page: 1)),
    ('setupPage', (api, _) => api.setupPage({'paper': 'a5', 'orientation': 'landscape', 'background': 'grid', 'margins': {'left': 20}})),
    ('addPage', (api, _) => api.addPage(at: 2)),
    ('deletePage', (api, _) => api.deletePage(2)),
    ('movePage', (api, _) => api.movePage(2, 3)),
    ('pages', (api, _) => api.pages()),
    ('textBoxes', (api, _) => api.textBoxes()),
    ('images', (api, _) => api.images()),
    ('inspectText', (api, _) => api.inspectText('quick')),
    ('note', (api, _) => api.note()),
  ])
    name: (call: call, canvas: false),
  'insertText on a canvas': (call: (api, _) => api.insertText('Added to the canvas.'), canvas: true),
  'addTextBox on a canvas': (call: (api, _) => api.addTextBox('A new box.', x: 100, y: 200), canvas: true),
  'drawStrokes on a canvas': (call: (api, _) => api.drawStrokes(_line), canvas: true),
};

Future<String> _seed(NoteRepository repo, {required bool canvas}) async {
  final id = await repo.createNote(title: 'Parity');
  final note = (await repo.loadNote(id))!;
  if (canvas) {
    note.pageFormat = PageFormat.infinite;
  } else {
    note.documentText = _document;
  }
  note.textBoxes = {
    0: [TextBoxWidgetModel(id: 'box1', position: const Offset(60, 600), size: const Size(260, 40), initialText: 'box words here')],
  };
  note.images = {
    0: [ImageItem(id: 'img1', path: '/tmp/nonexistent.png', position: const Offset(400, 600), size: const Size(80, 60))],
  };
  note.strokes = {
    0: [DrawingStroke(id: '$id-a', color: const Color(0xff000000), width: 2, points: const [Offset(100, 800), Offset(300, 820)])],
    if (!canvas) 1: [DrawingStroke(id: '$id-b', color: const Color(0xff000000), width: 2, points: const [Offset(100, 100), Offset(300, 120)])],
  };
  await repo.saveNote(note);
  return id;
}

/// What a call gave back or how it refused, with the ids that are made anew each time left out.
Future<Map<String, Object?>> _outcome(Future<Object?> Function() call, String noteId) async {
  Object? plain(Object? v) {
    if (v is Map) return {for (final e in v.entries) '${e.key}': plain(e.value)};
    if (v is List) return [for (final x in v) plain(x)];
    if (v is String) return v.replaceAll(noteId, '<note>').replaceAll(RegExp(r'(mcp-)?\d{9,}[\w-]*'), '<id>');
    return v;
  }

  try {
    return {'returns': plain(await call())};
  } on ExtensionError catch (e) {
    return {'error': plain('$e')};
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  /// Waits for something begun on the screen's clock: the database takes real time, and what follows each step of it a pump.
  Future<T> drive<T>(WidgetTester tester, Future<T> Function() start) async {
    late T value;
    Object? failure;
    var done = false;
    start().then((v) {
      value = v;
      done = true;
    }, onError: (Object e) {
      failure = e;
      done = true;
    });
    for (var i = 0; i < 300 && !done; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(done, isTrue, reason: 'the call did not come to an end');
    if (failure != null) throw failure!;
    return value;
  }

  for (final MapEntry(key: name, value: c) in _cases.entries) {
    testWidgets('open and stored: $name', (tester) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late NoteRepository repo;
      late String open, stored;
      await tester.runAsync(() async {
        repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
        open = await _seed(repo, canvas: c.canvas);
        stored = await _seed(repo, canvas: c.canvas);
      });

      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(open), noteId: open, repository: repo)));
      await settleEditor(tester);
      final state = tester.state(find.byType(FixedPageNoteEditor));
      final editor = state as AgentEditable;
      final onScreen = await drive(tester, () => _outcome(() => c.call(editor.agentApi, editor), open));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      await drive(tester, () => (state as NoteEditorHandle).saveNow());
      await letRead(tester, 600); // (where text came from is written after the save)
      await closeEditor(tester);

      final differences = (await tester.runAsync(() async {
        final api = StoredNoteApi(repo, stored);
        final offScreen = await _outcome(() => c.call(api, null), stored);
        Future<Map<String, Object?>> left(String id, Map<String, Object?> outcome) async => {
              ...noteShape((await repo.loadNote(id))!),
              ...outcome,
              'origin': [for (final r in await repo.ai.of(id)) '${r.kind.replaceAll(RegExp(r'\d+'), '#')} ${r.model}'],
            };
        final a = await left(open, onScreen), b = await left(stored, offScreen);
        return (paths: shapeDifferences(a, b), open: a, stored: b);
      }))!;

      if (name == 'insertText on a canvas') {
        final boxes = [for (final b in differences.open['boxes']! as List) b as Map];
        final old = boxes.first, added = boxes.last;
        expect((added['y'] as double) >= (old['y'] as double) + (old['height'] as double) || (added['x'] as double) >= (old['x'] as double) + (old['width'] as double), isTrue,
            reason: 'the new box stands on the one that was there: $boxes');
      }

      final known = knownDifferences[name] ?? const <String>{};
      expect(differences.paths, known,
          reason: "now: '$name': {${(differences.paths.toList()..sort()).map((p) => "'$p'").join(', ')}},\n"
              'open: ${differences.open}\nstored: ${differences.stored}');
    });
  }
}
