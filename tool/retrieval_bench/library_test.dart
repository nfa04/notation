// Asks the assistant of all notes the questions of a made library, with a model that only keeps what it was sent, and writes down whether the
// text with the answer was in it. Without the lines marked (concepts) it uses nothing newer than the app of 2026-12-24, so that older
// versions can be measured by it too.
// See README.md: BENCH_DIR is where library.json is, BENCH_MODEL minilm, english or e5, BENCH_OUT the file to write; BENCH_SET multihop
// asks multihop.json instead, BENCH_BOOST 1 follows the relations between concepts.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/chat_scope.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/llm/embedding_service.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/search/search_query.dart';

import 'concepts.dart'; // (concepts)

class _Keeps extends ChangeNotifier implements TextModelProvider, ContextSized {
  _Keeps(this.contextChars);
  @override
  final int contextChars;
  String sent = '';
  @override
  String get id => 'keeps';
  @override
  String get label => 'Keeps';
  @override
  String get description => '';
  @override
  ProviderState get state => ProviderState.ready;
  @override
  String? get reason => null;
  @override
  Future<void> prepare() async {}
  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    sent = prompt.user;
    return 'ok';
  }
}

class _Embedder implements TextEmbedder {
  _Embedder(this.modelId, this._p) : _lines = StreamIterator(_p.stdout.transform(utf8.decoder).transform(const LineSplitter()));
  @override
  final String modelId;
  final Process _p;
  final StreamIterator<String> _lines;
  Future<void> _queue = Future.value();
  bool question = false;
  int calls = 0;

  Future<void> ready() async => expect(await _lines.moveNext(), isTrue);
  void stop() => _p.kill();

  @override
  Future<Float32List> embed(String text) {
    final q = question;
    final r = _queue.then((_) async {
      calls++;
      _p.stdin.writeln(jsonEncode({'t': text, 'q': q}));
      await _lines.moveNext();
      return Float32List.fromList([for (final x in jsonDecode(_lines.current) as List) (x as num).toDouble()]);
    });
    _queue = r.then((_) {}, onError: (_) {});
    return r;
  }
}

/// BENCH_MODEL none: no sentence model, the words alone.
class _NoModel implements _Embedder {
  @override
  String get modelId => '';
  @override
  bool question = false;
  @override
  int calls = 0;
  @override
  Future<Float32List> embed(String text) => throw StateError('There is no sentence model.');
  @override
  void stop() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String _norm(String t) => t.replaceAll('✎', ' ').replaceAll(RegExp(r'\s+'), ' ');

void main() {
  final env = Platform.environment, dir = env['BENCH_DIR'];
  test('the library', () async {
    AppDatabase.initFfi();
    final set = env['BENCH_SET'] ?? 'library', boost = env['BENCH_BOOST'] == '1';
    final data = jsonDecode(File('$dir/$set.json').readAsStringSync()) as Map;
    final out = File(env['BENCH_OUT']!).openWrite();
    final file = File('${env['BENCH_OUT']}.db');
    if (file.existsSync()) file.deleteSync();
    final repo = NoteRepository(await AppDatabase.open(path: file.path));
    final words = env['BENCH_MODEL'] == 'none';
    final _Embedder embedder;
    if (words) {
      embedder = _NoModel();
    } else {
      final process = await Process.start('python3', [File('tool/retrieval_bench/embed.py').absolute.path, dir!, env['BENCH_MODEL']!]);
      unawaited(process.stderr.transform(utf8.decoder).forEach(stderr.write));
      embedder = _Embedder(const {'minilm': 'multilingual-minilm', 'english': 'minilm-l6'}[env['BENCH_MODEL']] ?? env['BENCH_MODEL']!, process);
      await embedder.ready();
    }

    final folders = <String, String>{}, ids = <String, String>{};
    final starts = <String, List<String>>{};
    for (final n in (data['notes'] as List).cast<Map>()) {
      final id = ids[n['id'] as String] = await repo.createNote(title: n['title'] as String);
      final pages = [for (final p in n['pages'] as List) (p as List).cast<String>()];
      starts[n['id'] as String] = [for (final p in n['starts'] as List) for (final s in p as List) _norm('$s')];
      switch (n['kind']) {
        case 'document':
          final note = (await repo.loadNote(id))!..documentText = [for (final p in pages) p.join(' ')].join('\n\n');
          await repo.saveNote(note);
        case 'boxes':
          final note = (await repo.loadNote(id))!;
          for (final (i, p) in pages.indexed) {
            note.textBoxes[i] = [for (final (k, t) in p.indexed) TextBoxWidgetModel(id: '$id-$i-$k', position: Offset(10, 10.0 + k * 90), initialText: t)];
          }
          await repo.saveNote(note);
        case 'pdf':
          await repo.text.savePdfText(id, [for (final p in pages) p.join(' ')]);
        case 'ink':
          final read = [
            for (final (i, p) in pages.indexed)
              for (final (k, t) in p.indexed) InkText(key: 'k$i-$k', page: i, text: t, bounds: Rect.fromLTWH(20, 40.0 * k, 300, 30)),
          ];
          await repo.text.saveInkText(id, read, {for (final r in read) r.key});
      }
      if (n['folder'] case final String f) await repo.moveNote(id, folders[f] ??= await repo.createFolder(f));
    }
    if (boost) await loadConcepts(File('$dir/concepts-$set.json'), repo, embedder, ids); // (concepts)
    NoteKnowledge start() => NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => !words), ready: () => !words,
        conceptBoost: boost); // (concepts)
    var knowledge = start();
    final watch = Stopwatch()..start();
    while (await knowledge.indexInBackground(batch: 100, pdf: false) > 0) {
      stdout.writeln('INDEX ${embedder.calls} ${watch.elapsed.inSeconds}s');
    }
    out.writeln(jsonEncode({'type': 'index', 'calls': embedder.calls, 's': watch.elapsed.inSeconds, 'notes': ids.length}));

    Future<void> ask(Map q, int room, {bool cold = false}) async {
      final model = _Keeps(room);
      final chat = AssistantChat(ai: AiService(providers: [model]), knowledge: knowledge, scoping: ScopeSource(repo, knowledge, const ScopeItem(ScopeKind.all)));
      if (q['type'] == 'course') chat.scope = ChatScope([const ScopeItem(ScopeKind.all, on: false), ScopeItem(ScopeKind.folder, id: folders[q['folder']]!, title: '${q['folder']}')]);
      final calls = embedder.calls, w = Stopwatch()..start();
      embedder.question = true;
      await chat.ask('${q['q']}');
      embedder.question = false;
      final a = chat.messages.last, sent = _norm(model.sent);
      double share(String note) => starts[note]!.where(sent.contains).length / starts[note]!.length;
      final r = <String, Object?>{'type': cold ? 'cold' : q['type'], 'id': q['id'], 'room': room, 'lang': q['lang'], 'kind': q['kind'], 'ms': w.elapsedMilliseconds, 'calls': embedder.calls - calls, 'chars': sent.length, 'sent': NoteSorter.hashOf(sent), 'sources': a.sources.length, 'weak': model.sent.contains('Nothing in the notes clearly fits'), 'error': a.text == 'ok' ? null : a.text};
      if (q['note'] case final String note) {
        final id = ids[note]!, need = [for (final t in q['need'] as List) _norm('$t')];
        r['note'] = share(note) > 0 || (need.isNotEmpty && need.any(sent.contains));
        r['share'] = share(note);
        if (need.isNotEmpty) r['hit'] = need.every(sent.contains);
        final mark = a.known.where((k) => k.noteId == id && k.page == q['page']).firstOrNull;
        r['link'] = mark != null && !a.known.any((k) => k.noteId != id && k.mark == mark.mark);
      }
      // (a question of several steps: how many of them had their text given, and whether all had)
      if (q['hops'] case final List l) {
        final reached = [for (final h in l) (h['need'] as List).every((t) => sent.contains(_norm('$t')))];
        r['hops'] = reached.where((x) => x).length / reached.length;
        r['all'] = reached.every((x) => x);
      }
      if (q['notes'] case final List l) r['covered'] = l.where((n) => share('$n') > 0).length / l.length;
      if (q['notes'] case final List l) r['pages'] = l.map((n) => share('$n')).reduce((a, b) => a + b) / l.length;
      if (q['sides'] case final List l) r['both'] = l.every((s) => (s as List).any((n) => share('$n') > 0));
      out.writeln(jsonEncode(r));
      chat.dispose();
    }

    final questions = (data['questions'] as List).cast<Map>();
    for (final (i, q) in questions.indexed) {
      for (final room in [3500, 48000]) {
        await ask(q, room);
      }
      if (i % 100 == 0) stdout.writeln('ASKED $i ${watch.elapsed.inSeconds}s');
    }
    // right after the start of the app, with nothing read by the sentence model yet
    for (final q in questions.where((q) => q['type'] == 'fact').take(60)) {
      await repo.database.delete('note_chunks');
      await repo.database.delete('note_chunk_state');
      knowledge = start();
      await ask(q, 48000, cold: true);
    }
    await out.close();
    embedder.stop();
    stdout.writeln('DONE ${watch.elapsed.inSeconds}s');
  }, skip: dir == null ? 'needs BENCH_DIR (see README.md)' : null, timeout: Timeout.none);
}
