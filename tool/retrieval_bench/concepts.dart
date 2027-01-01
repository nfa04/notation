// The concepts of the bench's library, for measuring the boost by the relations between them (see README.md). A language model reads them
// out of the notes, as in the app, once; they are kept in a file, so that both runs that are compared have the same.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/concept_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/graph/concept_extractor.dart';
import 'package:notes/graph/concept_model.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notes/llm/embedding_service.dart';

/// A model behind an OpenAI-compatible address (BENCH_LLM, as http://localhost:11434/v1, with BENCH_LLM_MODEL and BENCH_LLM_KEY), asked
/// BENCH_PARALLEL things at a time (1 when not set). With BENCH_ANSWERS, a file, every answer is kept there as it comes, and a run that was
/// broken off asks only what is not in it.
class _Served extends ChangeNotifier implements TextModelProvider, ContextSized, ParallelRequests {
  final env = Platform.environment;
  final _client = HttpClient();
  late final File? _file = env['BENCH_ANSWERS'] == null ? null : File(env['BENCH_ANSWERS']!);
  late final Map<String, String> _answers = _kept();

  Map<String, String> _kept() {
    final file = _file, out = <String, String>{};
    if (file == null || !file.existsSync()) return out;
    // (the last line may be cut off, where the run was broken off; what comes next starts on a line of its own)
    for (final line in const LineSplitter().convert(utf8.decode(file.readAsBytesSync(), allowMalformed: true))) {
      try {
        final [String asked, String answer] = jsonDecode(line) as List;
        out[asked] = answer;
      } on Object {
        continue;
      }
    }
    file.writeAsStringSync('\n', mode: FileMode.append);
    stdout.writeln('CONCEPTS ${out.length} answers kept from before');
    return out;
  }

  @override
  int get contextChars => 16000;
  @override
  int get parallelRequests => int.tryParse(env['BENCH_PARALLEL'] ?? '') ?? 1;
  @override
  String get id => 'served';
  @override
  String get label => 'Served';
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
    final asked = jsonEncode([env['BENCH_LLM_MODEL'], maxTokens, prompt.noThinking, prompt.system, prompt.user]);
    if (_answers[asked] case final String answer) {
      onPartial?.call(answer);
      return answer;
    }
    final request = await _client.postUrl(Uri.parse('${env['BENCH_LLM']}/chat/completions'));
    request.headers.contentType = ContentType.json;
    if (env['BENCH_LLM_KEY'] case final String key) request.headers.set('authorization', 'Bearer $key');
    request.add(utf8.encode(jsonEncode({
      'model': env['BENCH_LLM_MODEL'],
      'temperature': 0,
      'max_tokens': maxTokens,
      'stream': true,
      // (a small model that thinks uses up the room for its answer)
      if (prompt.noThinking) 'reasoning_effort': 'none',
      'messages': [
        if (prompt.system.isNotEmpty) {'role': 'system', 'content': prompt.system},
        {'role': 'user', 'content': prompt.user},
      ],
    })));
    final response = await request.close();
    if (response.statusCode != 200) throw StateError('${response.statusCode}: ${await response.transform(utf8.decoder).join()}');
    var answer = '', whole = false;
    // (told of as it comes, so that an answer that runs away is ended as in the app; leaving the loop closes the connection, and the
    // server stops writing)
    await for (final line in response.transform(utf8.decoder).transform(const LineSplitter())) {
      if (!line.startsWith('data:')) continue;
      final data = line.substring(5).trim();
      if (data == '[DONE]') {
        whole = true;
        break;
      }
      final part = jsonDecode(data) as Map;
      if (part['error'] != null) throw StateError('${part['error']}');
      final choice = (part['choices'] as List).firstOrNull as Map?;
      if (choice == null) continue;
      if (choice['finish_reason'] != null) whole = true;
      final text = (choice['delta'] as Map?)?['content'] as String?;
      if (text == null || text.isEmpty) continue;
      answer += text;
      onPartial?.call(answer);
      if (cancel?.cancelled ?? false) {
        whole = true;
        break;
      }
    }
    // (a connection that broke off is no answer)
    if (!whole) throw StateError('the answer broke off');
    _answers[asked] = answer;
    _file?.writeAsStringSync('${jsonEncode([asked, answer])}\n', mode: FileMode.append, flush: true);
    return answer;
  }
}

/// Puts the concepts of [file] into the notes ([ids]: the id in the library -> the id in the app). When there is no such file, a model
/// reads them first (BENCH_LLM) and the file is written. Without either there are none, and it says so.
Future<void> loadConcepts(File file, NoteRepository repo, TextEmbedder embedder, Map<String, String> ids) async {
  final store = ConceptRepository(repo.database);
  final library = {for (final e in ids.entries) e.value: e.key};
  if (!file.existsSync()) {
    if (Platform.environment['BENCH_LLM'] == null) throw StateError('BENCH_BOOST needs ${file.path}, or BENCH_LLM to make it.');
    final graphs = GraphService(repo, ai: AiService(providers: [_Served()]), embedder: embedder, embedderReady: () => true)..nameTopics = false;
    await graphs.generate('concepts', progress: (what, done) => stdout.writeln('CONCEPTS $what ${done ?? ''}'));
    final notes = <String, Map<String, List<Object?>>>{};
    Map<String, List<Object?>> of(String id) => notes[library[id]!] ??= {'mentions': [], 'relations': []};
    for (final m in await store.allMentions()) {
      of(m.noteId)['mentions']!.add([m.page, m.name, m.kind.name, m.definition, m.quote]);
    }
    for (final r in await store.allRelations()) {
      of(r.noteId)['relations']!.add([r.page, r.from, r.kind.name, r.to, r.quote]);
    }
    file.writeAsStringSync(jsonEncode({'notes': notes, 'same': [for (final a in await store.answers()) [a.nameA, a.scopeA, a.nameB, a.scopeB, a.same]]}));
    return;
  }
  final data = jsonDecode(file.readAsStringSync()) as Map;
  for (final e in (data['notes'] as Map).entries) {
    final id = ids[e.key]!;
    final mentions = <ConceptMention>[
      for (final [page, name, kind, definition, quote] in ((e.value as Map)['mentions'] as List).cast<List>())
        ConceptMention(noteId: id, page: page as int?, name: name as String, kind: ConceptKind.of(kind as String), definition: definition as String, quote: quote as String),
    ];
    await store.replaceNote(id, 0, embedder.modelId, ConceptExtractor.version, [
      for (final m in mentions) m.withVector(await embedder.embed(m.definition.isNotEmpty ? m.definition : '${m.name}. ${m.quote}')),
    ], [
      for (final [page, from, kind, to, quote] in ((e.value as Map)['relations'] as List).cast<List>())
        ConceptRelationRow(noteId: id, page: page as int?, from: from as String, kind: ConceptRelation.of(kind as String), to: to as String, quote: quote as String),
    ]);
  }
  await store.keepAnswers([for (final [a, sa, b, sb, same] in (data['same'] as List).cast<List>()) ConceptAnswer(a as String, sa as String, b as String, sb as String, same as bool)]);
}
