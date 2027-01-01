// Takes the concepts and relations out of a folder of text pages with the app's own prompt, parser, quote check and merge, and writes
// sheets to be judged by hand (see README.md). BENCH_PAGES is the folder of pages, BENCH_OUT the folder to write, BENCH_LLM and
// BENCH_LLM_MODEL (and BENCH_LLM_KEY) the model, BENCH_REPLAY the answers.jsonl of an earlier run. It reads the .txt files of BENCH_PAGES and nothing else: it never opens the app's
// library, so none of anyone's notes can get into it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/ai/openai_provider.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/concept_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/graph/concept_extractor.dart';
import 'package:notes/graph/concept_merge.dart';
import 'package:notes/graph/concept_model.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notes/llm/embedding_service.dart';
import 'package:notes/sync/caldav_service.dart' show SecretStore;

class _Secret implements SecretStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

/// The requests and answers of a run, written to `answers.jsonl` as they come, and those of an earlier run that are given again.
class _Answers {
  _Answers(File out, String? replay) {
    // (read first: the file may be the one that is about to be written)
    final lines = replay == null ? const <String>[] : File(replay).readAsLinesSync();
    for (final line in lines.where((l) => l.trim().isNotEmpty)) {
      final r = (jsonDecode(line) as Map).cast<String, Object?>();
      model ??= r['model'] as String;
      context ??= r['context'] as int;
      (_kept[_key(r['system'] as String, r['user'] as String)] ??= []).add(r);
    }
    _out = out..writeAsStringSync('');
  }

  late final File _out;
  final _kept = <String, List<Map<String, Object?>>>{};

  /// The model and the room (characters) of the run that is replayed.
  String? model;
  int? context;

  /// How many requests found no kept answer and no model to ask.
  int missed = 0, replayed = 0, asked = 0;

  static String _key(String system, String user) => jsonEncode([system, user]);

  /// The next kept answer to this request; several identical ones are answered in their order.
  Map<String, Object?>? take(AiPrompt prompt) {
    final list = _kept[_key(prompt.system, prompt.user)];
    return list == null || list.isEmpty ? null : list.removeAt(0);
  }

  void write(Map<String, Object?> record) => _out.writeAsStringSync('${jsonEncode(record)}\n', mode: FileMode.append, flush: true);
}

/// The app's own client for the service (none: only kept answers), with every answer kept, so that what the gate dropped can be
/// counted and a later run can be given the same.
class _Records extends ChangeNotifier implements TextModelProvider, ContextSized, ParallelRequests {
  _Records(this._inner, this._log, this._model);
  final OpenAiProvider? _inner;
  final _Answers _log;
  final String _model;
  final answers = <String>[];

  // (the windows of a note depend on the room, so a replay without a model has the room of the run it replays)
  @override
  int get contextChars => _inner?.contextChars ?? _log.context!;
  @override
  int get parallelRequests => _inner?.parallelRequests ?? 1;
  @override
  String get id => _inner?.id ?? 'replay';
  @override
  String get label => _inner?.label ?? 'Replay';
  @override
  String get description => _inner?.description ?? '';
  @override
  ProviderState get state => _inner?.state ?? ProviderState.ready;
  @override
  String? get reason => _inner?.reason;
  @override
  Future<void> prepare() async => _inner?.prepare();

  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    final kept = _log.take(prompt);
    final String answer;
    final bool cut;
    if (kept != null) {
      _log.replayed++;
      answer = kept['answer'] as String;
      cut = kept['cut'] as bool;
      // (a cut answer is asked again with more room, as it was then)
      if (cut) cancel?.cutOff = true;
    } else {
      final inner = _inner;
      if (inner == null) {
        _log.missed++;
        throw StateError('No kept answer to this request and BENCH_LLM is not set. It begins: ${prompt.user.substring(0, prompt.user.length < 200 ? prompt.user.length : 200)}');
      }
      _log.asked++;
      answer = await inner.complete(prompt, maxTokens: maxTokens, onPartial: onPartial, cancel: cancel);
      cut = cancel?.cutOff ?? false;
    }
    _log.write({'model': _model, 'context': contextChars, 'system': prompt.system, 'user': prompt.user, 'answer': answer, 'cut': cut});
    answers.add(answer);
    return answer;
  }
}

/// The sentence model the app downloads, run by the script of the retrieval bench.
class _Embedder implements TextEmbedder {
  _Embedder(this._p) : _lines = StreamIterator(_p.stdout.transform(utf8.decoder).transform(const LineSplitter()));
  final Process _p;
  final StreamIterator<String> _lines;
  Future<void> _queue = Future.value();
  @override
  String get modelId => 'multilingual-minilm';

  Future<void> ready() async => expect(await _lines.moveNext(), isTrue);

  @override
  Future<Float32List> embed(String text) {
    final r = _queue.then((_) async {
      _p.stdin.writeln(jsonEncode({'t': text, 'q': false}));
      await _lines.moveNext();
      return Float32List.fromList([for (final x in jsonDecode(_lines.current) as List) (x as num).toDouble()]);
    });
    _queue = r.then((_) {}, onError: (_) {});
    return r;
  }
}

/// A line of a CSV file.
String _row(List<Object?> cells) => cells.map((c) => '"${'${c ?? ''}'.replaceAll('"', '""')}"').join(',');

/// A page file is a note; a line that says only `=== page ===` begins its next page.
final _pageBreak = RegExp(r'^=== page ===\s*$', multiLine: true);

/// Which merges there are in [concepts]: for each concept, what one note calls and says of it against what every other note (or other
/// name in the same note) does.
Iterable<({Concept concept, String how, ConceptMention main, ConceptMention other})> _merges(List<Concept> concepts, List<ConceptAnswer> answers, List<ConceptRelationRow> said) sync* {
  String norm(String name) => conceptNorm(splitAcronym(name).base);
  for (final c in concepts) {
    final groups = <(String, String), ConceptMention>{};
    for (final m in c.mentions) {
      final key = (m.noteId, m.norm);
      if (groups[key] == null || groups[key]!.definition.isEmpty) groups[key] = m;
    }
    if (groups.length < 2) continue;
    final main = groups.values.where((m) => m.norm == c.norm && m.definition == c.definition).firstOrNull ?? groups.values.first;
    for (final m in groups.values) {
      if (identical(m, main)) continue;
      final asked = answers.any((a) => a.same && (a.nameA == m.norm || a.nameB == m.norm));
      final inText = said.any((r) => r.kind == ConceptRelation.alsoCalled && (r.noteId == m.noteId || r.noteId == main.noteId) && (norm(r.from) == m.norm || norm(r.to) == m.norm));
      yield (concept: c, how: m.norm == main.norm ? 'same name' : inText ? 'said in the text' : asked ? 'model said yes' : 'plural or abbreviation', main: main, other: m);
    }
  }
}

void main() {
  final env = Platform.environment, pages = env['BENCH_PAGES'];
  test('the pages', () async {
    AppDatabase.initFfi();
    final out = Directory(env['BENCH_OUT']!)..createSync(recursive: true);
    // (a sheet that may have been judged is never written over)
    expect(File('${out.path}/relations.csv').existsSync(), isFalse, reason: 'BENCH_OUT holds the sheets of an earlier run');

    final log = _Answers(File('${out.path}/answers.jsonl'), env['BENCH_REPLAY']);
    OpenAiProvider? inner;
    if (env['BENCH_LLM'] case final String url) {
      inner = OpenAiProvider(secret: _Secret());
      await inner.save(OpenAiConfig(baseUrl: url, model: env['BENCH_LLM_MODEL']!, contextTokens: int.parse(env['BENCH_CONTEXT_TOKENS'] ?? '0')), env['BENCH_LLM_KEY'] ?? '');
    } else {
      expect(log.context, isNotNull, reason: 'set BENCH_LLM, or BENCH_REPLAY with the answers of an earlier run');
    }
    final model = env['BENCH_LLM_MODEL'] ?? log.model!;
    // (the answers of one model are not to be counted as another's)
    if (log.model != null) expect(model, log.model, reason: 'BENCH_REPLAY holds the answers of another model');
    final process = await Process.start('python3', [File('tool/retrieval_bench/embed.py').absolute.path, out.absolute.path, 'minilm']);
    unawaited(process.stderr.transform(utf8.decoder).forEach(stderr.write));
    final embedder = _Embedder(process);
    await embedder.ready();

    final relations = [_row(['verdict', 'language', 'model', 'file', 'page', 'from', 'relation', 'to', 'quote'])];
    final concepts = [_row(['verdict', 'language', 'model', 'file', 'page', 'name', 'kind', 'definition', 'quote'])];
    final aliases = [_row(['verdict', 'language', 'model', 'file', 'page', 'name', 'other name', 'quote'])];
    final merges = [_row(['verdict', 'language', 'model', 'how', 'concept', 'name a', 'definition a', 'quote a', 'file a', 'name b', 'definition b', 'quote b', 'file b'])];
    final stats = <Map<String, Object?>>[];

    // (each language is a library of its own, as one person's notes of a subject would be)
    final languages = Directory(pages!).listSync().whereType<Directory>().toList()..sort((a, b) => a.path.compareTo(b.path));
    for (final folder in languages) {
      final language = folder.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
      final db = File('${out.path}/concept_bench_$language.db');
      if (db.existsSync()) db.deleteSync();
      final repo = NoteRepository(await AppDatabase.open(path: db.absolute.path));
      final store = ConceptRepository(repo.database);
      final provider = _Records(inner, log, model);
      final names = <String, String>{};
      final count = <String, int>{'pages': 0, 'relationsWritten': 0, 'relationsQuoteNotFound': 0, 'relationsKept': 0, 'conceptsWritten': 0, 'conceptsQuoteNotFound': 0, 'conceptsKept': 0, 'unreadWindows': 0, 'otherNamesWritten': 0, 'otherNamesKept': 0, 'relationsChecked': 0, 'relationsTurned': 0, 'relationsDroppedByCheck': 0, 'relationsUnanswered': 0, 'relationsMadeIsA': 0, 'relationsMadeRelated': 0, 'relationsDroppedUnclear': 0, 'relationsDroppedNegated': 0};
      void add(String key, int n) => count[key] = count[key]! + n;

      final files = folder.listSync().whereType<File>().where((f) => f.path.endsWith('.txt')).toList()..sort((a, b) => a.path.compareTo(b.path));
      for (final file in files) {
        final name = file.uri.pathSegments.last;
        final id = await repo.createNote(title: name.substring(0, name.length - 4));
        names[id] = name;
        final text = file.readAsStringSync().split(_pageBreak).map((p) => p.trim()).toList();
        await repo.text.savePdfText(id, text);
        add('pages', text.length);

        provider.answers.clear();
        final extractor = ConceptExtractor(repo, embedder, asked: provider);
        await extractor.extract(id);
        add('unreadWindows', extractor.unreadWindows);
        add('relationsChecked', extractor.checkedRelations);
        add('relationsTurned', extractor.turnedRelations);
        add('relationsMadeIsA', extractor.madeIsARelations);
        add('relationsMadeRelated', extractor.madeRelatedRelations);
        add('relationsDroppedByCheck', extractor.droppedRelations);
        add('relationsUnanswered', extractor.unansweredRelations);
        add('relationsDroppedUnclear', extractor.unclearRelations);
        add('relationsDroppedNegated', extractor.negatedRelations);
        final finder = QuoteFinder([for (final c in await chunksOfNote(repo, id)) (text: c.text, page: c.page)]);
        for (final answer in provider.answers) {
          final written = parseConcepts(answer);
          final related = written.relations.where((r) => r.relation != ConceptRelation.alsoCalled).toList();
          add('otherNamesWritten', written.relations.length - related.length);
          add('relationsWritten', related.length);
          add('relationsQuoteNotFound', related.where((r) => finder.find(r.quote) == null).length);
          add('conceptsWritten', written.concepts.length);
          add('conceptsQuoteNotFound', written.concepts.where((c) => finder.find(c.quote) == null).length);
        }
        for (final r in await store.relationsOf(id)) {
          if (r.kind == ConceptRelation.alsoCalled) {
            add('otherNamesKept', 1);
            aliases.add(_row(['', language, model, name, r.page == null ? null : r.page! + 1, r.from, r.to, r.quote]));
            continue;
          }
          add('relationsKept', 1);
          relations.add(_row(['', language, model, name, r.page == null ? null : r.page! + 1, r.from, r.kind.name, r.to, r.quote]));
        }
        for (final m in await store.mentionsOf(id)) {
          add('conceptsKept', 1);
          concepts.add(_row(['', language, model, name, m.page == null ? null : m.page! + 1, m.name, m.kind.name, m.definition, m.quote]));
        }
        stdout.writeln('READ $language/$name');
      }

      // the merge as the app makes it, with its questions to the model about names that may be one concept
      final graphs = GraphService(repo, ai: AiService(providers: [provider]), embedder: embedder, embedderReady: () => true)..nameTopics = false;
      await graphs.generate('concepts');
      // (the app goes on when a question about names fails; a replay that lacks an answer must not)
      expect(log.missed, 0, reason: 'requests without a kept answer: set BENCH_LLM to ask them');
      final answers = await store.answers();
      final said = await store.allRelations();
      final merged = mergeConcepts(await store.allMentions(), answers: answers, said: said);
      for (final m in _merges(merged.concepts, answers, said)) {
        merges.add(_row(['', language, model, m.how, m.concept.name, m.main.name, m.main.definition, m.main.quote, names[m.main.noteId], m.other.name, m.other.definition, m.other.quote, names[m.other.noteId]]));
      }
      stats.add({'language': language, 'model': model, ...count, 'questionsAnswered': answers.length});
      await repo.database.close();
    }

    File('${out.path}/relations.csv').writeAsStringSync('${relations.join('\n')}\n');
    File('${out.path}/concepts.csv').writeAsStringSync('${concepts.join('\n')}\n');
    File('${out.path}/aliases.csv').writeAsStringSync('${aliases.join('\n')}\n');
    File('${out.path}/merges.csv').writeAsStringSync('${merges.join('\n')}\n');
    File('${out.path}/stats.json').writeAsStringSync(const JsonEncoder.withIndent('  ').convert(stats));
    process.kill();
    stdout.writeln('DONE: ${log.replayed} answers replayed, ${log.asked} asked of the model');
  }, skip: pages == null ? 'needs BENCH_PAGES (see README.md)' : null, timeout: Timeout.none);
}
