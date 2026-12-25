// Asks the real assistant of one note the questions of cases.dart with a real model, and writes down what came of each. It is run by
// hand with the person's own key (see README.md); it is not in test/, so CI does not run it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/openai_provider.dart';
import 'package:notes/ai/search_passages.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/editor/rich_text_controller.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/extensions/note_format.dart';
import 'package:notes/markdown/markdown_formatting.dart' show decideChanges;
import 'package:notes/sync/caldav_service.dart' show SecretStore;

import 'cases.dart';

class _Secret implements SecretStore {
  String? _value;
  @override
  Future<String?> read() async => _value;
  @override
  Future<void> write(String value) async => _value = value;
  @override
  Future<void> delete() async => _value = null;
}

/// The app's provider, counting what it is asked. (A subclass, so that it keeps everything else the app looks for in a provider.)
class _Counted extends OpenAiProvider {
  _Counted() : super(secret: _Secret());
  int requests = 0, sent = 0;

  void _count(AiPrompt p, List<AiToolSpec> tools) {
    requests++;
    sent += p.system.length + p.user.length;
    for (final t in p.history) {
      sent += t.text.length + [for (final c in t.calls) c.name.length + jsonEncode(c.args).length].fold(0, (a, b) => a + b);
    }
    for (final t in tools) {
      sent += t.name.length + t.description.length + (t.parameters == null ? 0 : jsonEncode(t.parameters).length);
    }
  }

  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) {
    _count(prompt, const []);
    return super.complete(prompt, maxTokens: maxTokens, onPartial: onPartial, cancel: cancel);
  }

  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) {
    _count(prompt, tools);
    return super.completeWithTools(prompt, tools, maxTokens: maxTokens, onPartial: onPartial, cancel: cancel);
  }
}

/// A made note in memory: what the assistant reads and, in Agent mode, changes.
class _Note extends ExtensionApi {
  _Note(this.made, String extra)
      : title = made.title,
        body = RichInlineTextController()..text = [made.pages.first.document, if (extra.isNotEmpty) extra].join('\n\n');

  final MadeNote made;
  String title;
  final RichInlineTextController body;
  final tasks = <String>[];

  /// The passages as the editor makes them: only the written text of the first page can have changed.
  DocumentIndex index() => DocumentIndex(passagesOfPages(title, {
        for (final (i, p) in made.pages.indexed)
          i: PageText()
            ..pdf = p.pdf
            ..document = i == 0 ? body.text : p.document
            ..ink.addAll(p.ink),
      }));

  @override
  Future<Map<String, Object?>> note() async => {'id': 'bench', 'title': title, 'text': made.pages.length == 1 && made.pages.first.ink.isEmpty ? body.text : index().chunks.map((c) => '[${c.where}]\n${c.text}').join('\n\n')};
  @override
  Future<List<Map<String, Object?>>> pages() async => [for (var i = 0; i < made.pages.length; i++) {'page': i + 1, 'kind': made.pages[i].pdf.isEmpty ? 'notebook' : 'pdf'}];
  @override
  Future<void> insertText(String text) async => insertNoteText([body], text);
  @override
  Future<void> insertTextAt(String text, {String? after, String? before, bool atStart = false}) async => insertNoteText([body], text, after: after, before: before, atStart: atStart);
  @override
  Future<int> replaceText(String find, String replacement, {bool all = false}) async => replaceNoteText([body], find, replacement, all: all);
  @override
  Future<String> formatText(Map<String, Object?> options) async => formatNoteText([body], NoteFormat.fromJson(options));
  @override
  Future<String> inspectText(String target) async => describeNoteFormatting([body], ['Document'], target: target);
  @override
  Future<void> setTitle(String t) async => title = t;
  @override
  Future<void> addTask(String t, {String? due}) async => tasks.add(due == null || due.isEmpty ? t : '$t (due $due)');
  @override
  Future<int> resolveChanges({required bool accept}) async {
    final edits = decideChanges(body.text, accept: accept);
    body.replaceRanges(edits);
    return edits.length;
  }
}

/// One question of [c] put to the chat: how long until something of the answer showed, and until it was done (ms).
Future<(int?, int)> _ask(AssistantChat chat, String question) async {
  final watch = Stopwatch()..start();
  int? first;
  void listen() {
    final m = chat.messages.lastOrNull;
    if (m == null || m.fromUser) return;
    if (first == null && !m.failed && m.text.isNotEmpty) first = watch.elapsedMilliseconds;
    // (every permission the Agent mode asks for is given, once)
    if (m.steps.any((s) => s.state == AgentStepState.asking)) scheduleMicrotask(() => chat.decide(AgentChoice.once));
  }

  chat.addListener(listen);
  try {
    await chat.ask(question).timeout(const Duration(minutes: 6), onTimeout: chat.stop);
  } finally {
    chat.removeListener(listen);
  }
  return (first, watch.elapsedMilliseconds);
}

Future<Map<String, Object?>> _run(BenchCase c, _Counted provider, AiService ai) async {
  final note = _Note(madeNotes[c.note]!, c.extra);
  final chat = AssistantChat(
    ai: ai,
    index: () async => note.index(),
    // (the app gives the assistant the agent also when it only answers: it may then read more of the note)
    agent: NoteAgent(api: note, copies: () => [scratchCopy(note.body)]),
    acting: c.acting,
    whereAmI: () => NoteContext(title: note.title, page: c.page - 1, pageCount: note.made.pages.length),
  );
  try {
    for (final q in c.before) {
      await _ask(chat, q);
      if (chat.messages.last.failed) return {'passed': false, 'why': ['the question before failed: ${chat.messages.last.text}'], 'answer': ''};
    }
    provider
      ..requests = 0
      ..sent = 0;
    final (first, total) = await _ask(chat, c.question);
    final m = chat.messages.last;
    final check = m.check;
    final outcome = Outcome(
      m.text,
      cited: {for (final s in check?.sources ?? const []) if (s.mark.page case final int p) p + 1},
      title: note.title,
      body: note.body.text,
      tasks: note.tasks,
    );
    final why = m.failed ? ['request failed: ${m.text}'] : judge(c, outcome);
    return {
      'passed': why.isEmpty,
      'why': why,
      'firstTextMs': first,
      'totalMs': total,
      'requests': provider.requests,
      'sentChars': provider.sent,
      'citations': (check?.sources.length ?? 0) + (check?.unknown.length ?? 0),
      'doubted': (check?.sources.where((s) => !s.supported).length ?? 0) + (check?.unknown.length ?? 0),
      'answer': m.text,
      if (c.acting) 'note': {'title': note.title, 'text': note.body.text, 'tasks': note.tasks},
    };
  } finally {
    chat.dispose();
    note.body.dispose();
  }
}

void main() {
  final env = Platform.environment;
  final url = env['BENCH_URL'] ?? '', model = env['BENCH_MODEL'] ?? '', key = env['BENCH_KEY'] ?? '';
  final skip = url.isEmpty || model.isEmpty ? 'Set BENCH_URL and BENCH_MODEL (and BENCH_KEY) to run it, see tool/assistant_bench/README.md' : null;
  final only = {for (final id in (env['BENCH_ONLY'] ?? '').split(',')) if (id.trim().isNotEmpty) id.trim()};
  final runs = int.tryParse(env['BENCH_RUNS'] ?? '') ?? 1;
  final size = env['BENCH_SIZE'] ?? 'balanced';

  // (what a service says in an error may quote the key: it is never written or printed)
  String clean(String s) {
    final out = key.isEmpty ? s : s.replaceAll(key, '[key]');
    return out.replaceAll(RegExp(r'\b(?:sk|key|gsk|AIza)[-_A-Za-z0-9*]{8,}'), '[key]');
  }

  final results = <Map<String, Object?>>[];
  final provider = _Counted();
  final ai = AiService(providers: [provider]);

  setUpAll(() async {
    if (skip != null) return;
    // (a widget binding would answer every request with 400)
    HttpOverrides.global = null;
    await provider.save(OpenAiConfig(baseUrl: url, model: model, pauseSeconds: int.tryParse(env['BENCH_PAUSE'] ?? '') ?? 0), key);
    await ai.setInputSize(AiInputSize.byName(size));
  });

  void write() {
    final path = env['BENCH_OUT'];
    if (path == null || path.isEmpty) return;
    final commit = '${Process.runSync('git', ['rev-parse', '--short', 'HEAD']).stdout}'.trim();
    File(path).writeAsStringSync(clean(const JsonEncoder.withIndent(' ').convert({'model': model, 'date': DateTime.now().toIso8601String(), 'commit': commit, 'size': size, 'cases': results})));
  }

  final chosen = [for (final c in benchCases) if (only.isEmpty || only.contains(c.id)) c];
  for (var run = 1; run <= runs; run++) {
    for (final c in chosen) {
      test('${c.id} ($run)', () async {
        final r = await _run(c, provider, ai);
        results.add({'id': c.id, 'kind': c.kind, 'run': run, ...r});
        // (after every case, so that a run that is stopped keeps what it paid for)
        write();
        // ignore: avoid_print
        print(clean('${r['passed'] == true ? 'pass' : 'FAIL'}  ${c.id}  ${(r['why'] as List).join('; ')}'));
      }, skip: skip, timeout: const Timeout(Duration(minutes: 30)));
    }
  }
}
