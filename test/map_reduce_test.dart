import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/ai/text_provider.dart';

/// A model with little room: it answers a request for notes on a part with the marks it sees in the part, and any other request
/// with the marks it was given.
class _SmallModel extends ChangeNotifier implements TextModelProvider, ContextSized {
  _SmallModel(this.contextChars);
  @override
  final int contextChars;
  final prompts = <String>[];
  void Function(int call)? onCall;

  @override
  String get id => 'small';
  @override
  String get label => 'Small';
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
    prompts.add(prompt.user);
    onCall?.call(prompts.length);
    final marks = RegExp(r'MARK\d+').allMatches(prompt.user).map((m) => m.group(0)).toSet().join(' ');
    if (prompt.system.contains('Write notes') || prompt.user.contains('Write notes on this part')) return 'notes: $marks';
    if (prompt.user.contains('flashcards') || prompt.user.contains('cards')) return 'Q: question $marks\nA: answer\n\nQ: another $marks\nA: answer two';
    return 'answer: $marks';
  }
}

/// [n] paragraphs of about 480 characters, each with its own mark; the marks of the middle are what a cut would lose.
String _longNote(int n) => [for (var i = 0; i < n; i++) 'MARK$i ${'filler words about the subject. ' * 14}'].join('\n\n');

void main() {
  test('a short note is summarised in one call', () async {
    final model = _SmallModel(1500);
    final ai = AiService(providers: [model]);
    final summary = await ai.summarize('MARK0 ${'a short note about the subject. ' * 5}');
    expect(model.prompts, hasLength(1));
    expect(summary, contains('MARK0'));
  });

  test('a long note is read part by part and its middle reaches the summary', () async {
    final model = _SmallModel(1500);
    final ai = AiService(providers: [model]);
    final text = _longNote(40); // about 19 000 characters, far more than one call takes
    final lines = <String>[];
    final summary = await ai.summarize(text, onProgress: lines.add);
    expect(model.prompts.length, greaterThan(2));
    expect(model.prompts.length, lessThanOrEqualTo(AiService.maxParts + 1 + 3));
    // the middle of the note is in what the last call was given (a plain cut would have left it out)
    expect(summary, contains('MARK20'));
    expect(summary, contains('MARK0'));
    expect(summary, contains('MARK39'));
    expect(lines.first, contains('Reading part 1 of'));
    // the last request is the summary of the notes, not of the note
    expect(model.prompts.last, contains('notes: '));
  });

  test('stopping ends the reading and no further call is made', () async {
    final model = _SmallModel(1500);
    final ai = AiService(providers: [model]);
    final cancel = AiCancel();
    model.onCall = (n) {
      if (n == 2) cancel.cancel();
    };
    await expectLater(ai.summarize(_longNote(40), cancel: cancel), throwsStateError);
    expect(model.prompts, hasLength(2));
  });

  test('notes that are still too long are read again, and a note of any length takes a bounded number of calls', () async {
    final model = _SmallModel(1500);
    final ai = AiService(providers: [model]);
    final notes = await ai.condense(AiService.splitParts(_longNote(400), 4000), budget: 4000);
    expect(notes.length, lessThanOrEqualTo(4000));
    expect(model.prompts.length, lessThanOrEqualTo(AiService.maxParts * 3));
  });

  test('a long text is cut into at most maxParts parts, the first and the last among them', () {
    final parts = AiService.splitParts(_longNote(400), 2000);
    expect(parts.length, AiService.maxParts);
    expect(parts.first, contains('MARK0 '));
    expect(parts.last, contains('MARK399'));
  });

  test('flashcards of a long note come from every part, in turn', () async {
    final model = _SmallModel(1500);
    final ai = AiService(providers: [model]);
    final lines = <String>[];
    final answer = await ai.flashcards(_longNote(20), 6, onProgress: lines.add);
    expect(model.prompts.length, greaterThan(1));
    final cards = parseFlashcards(answer);
    final firstMarks = cards.take(model.prompts.length).map((c) => c.front).toSet();
    expect(firstMarks.length, greaterThan(1), reason: 'the first cards are from different parts');
    expect(cards.any((c) => c.front.contains('MARK19')), isTrue);
    expect(lines, isNotEmpty);
    // a short text: one call
    final one = _SmallModel(1500);
    await AiService(providers: [one]).flashcards('MARK0 ${'short. ' * 20}', 6);
    expect(one.prompts, hasLength(1));
  });

  test('a document is handed over in parts that keep their places', () {
    final index = DocumentIndex([for (var i = 0; i < 6; i++) DocChunk('Page ${i + 1}', i, 'MARK$i ${'x' * 400}')]);
    final parts = index.parts(1000);
    expect(parts.length, greaterThan(1));
    expect(parts.join('\n'), allOf(contains('[Page 1]'), contains('[Page 6]')));
    expect(parts.every((p) => p.length < 1100), isTrue);
  });
}
