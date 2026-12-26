import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/ai/work_check.dart';

import 'support/fake_model.dart';

class _Seeing extends FakeModel implements VisionCapable {
  _Seeing([super.answer]);

  @override
  bool supportsImages = true;
}

WorkRow _row(int i, String? latex) => WorkRow(key: 'k$i', bounds: Rect.fromLTWH(100, 100.0 * i, 200, 40), latex: latex);

/// The example of the mock-up: a set-up only a picture can judge, two right steps, a mistake and a line that carries it on.
const _frame = <String?>[r'(x-4)(x-3) - 2 = 0', r'x^2 - 7x + 12 - 2 = 0', r'x^2 - 7x + 10 = 0', r'x^2 + 3x - 10 = 0', r'(x+5)(x-2) = 0'];

void main() {
  var pictures = 0;
  var maySend = true;

  setUp(() {
    pictures = 0;
    maySend = true;
  });

  WorkCheck check(List<String?> lines, {FakeModel? model, Future<List<String>> Function(WorkRow)? again}) => WorkCheck(
        rows: (page, area, cancel) async => [for (var i = 0; i < lines.length; i++) _row(i, lines[i])],
        again: again,
        ai: model == null ? null : AiService(providers: [model]),
        picture: (page, area) async {
          pictures++;
          return AiImage(Uint8List(4));
        },
        maySend: () async => maySend,
        language: () => 'en',
      );

  List<WorkVerdict> verdicts(WorkResult r) => [for (final l in r.lines) l.verdict];

  test('the example of the mock-up: right, right, right, wrong, carried', () async {
    final model = _Seeing('1 | right | Fits the task');
    final result = await check(_frame, model: model).run(page: 0);
    expect(verdicts(result), [WorkVerdict.right, WorkVerdict.right, WorkVerdict.right, WorkVerdict.wrong, WorkVerdict.carried]);
    expect([for (final l in result.lines) l.source], [WorkSource.ai, WorkSource.checker, WorkSource.checker, WorkSource.checker, WorkSource.checker]);
    expect(result.lines[3].from, 3);
    expect(result.lines[3].hint, isNotEmpty);
    expect(result.summary, 'Lines 1 to 3 are right. The mistake is in line 4.');
    expect(model.prompts.single.images, hasLength(1));
    expect(model.prompts.single.user, contains('Judge these lines: 1'));
  });

  test('the checker wins over the model, and invented line numbers are dropped', () async {
    final model = _Seeing('1 | right | ok\n2 | wrong | no\n4 | right | looks fine\n9 | wrong | made up');
    final result = await check(_frame, model: model).run(page: 0);
    expect(result.lines, hasLength(5));
    expect(result.lines[1].verdict, WorkVerdict.right);
    expect(result.lines[3].verdict, WorkVerdict.wrong);
    expect(result.lines[3].source, WorkSource.checker);
  });

  test('a reply that cannot be read, or that leaves a line out, is "not sure"', () async {
    final result = await check([r'x', r'y'], model: _Seeing('Both of them look great, well done!')).run(page: 0);
    expect(verdicts(result), [WorkVerdict.unsure, WorkVerdict.unsure]);
    expect(result.lines.every((l) => l.judged), isTrue);
  });

  test('no picture leaves when the model cannot see or the page may not be sent', () async {
    final blind = _Seeing('1 | wrong | no')..supportsImages = false;
    var result = await check(_frame, model: blind).run(page: 0);
    expect(pictures, 0);
    expect(blind.prompts, isEmpty);
    expect(result.lines.first.judged, isFalse, reason: 'only the checker\'s results show');
    expect(result.summary, contains('only what the app could work out'));

    maySend = false;
    final model = _Seeing('1 | wrong | no');
    result = await check(_frame, model: model).run(page: 0);
    expect(pictures, 0);
    expect(model.prompts, isEmpty);
    expect(result.judged.map((l) => l.number), [2, 3, 4, 5]);
  });

  test('a mistake that another reading does not show is "not sure"', () async {
    final result = await check([r'2x = 8', r'x = 5'], again: (row) async => row.key == 'k1' ? [r'x = 4'] : const []).run(page: 0);
    expect(result.lines[1].verdict, WorkVerdict.unsure);
  });

  test('going back to the right line after a mistake is right, not a second cross', () async {
    final result = await check([r'2x = 8', r'x = 5', r'x = 4']).run(page: 0);
    expect(verdicts(result).sublist(1), [WorkVerdict.wrong, WorkVerdict.right]);
  });

  test('a step that loses a solution is "not sure", never a cross', () async {
    final result = await check([r'x^2 = 4', r'x = 2']).run(page: 0);
    expect(result.lines[1].verdict, WorkVerdict.unsure);
  });

  test('"carried" from the model needs an earlier mistake', () async {
    final result = await check([r'a', r'b'], model: _Seeing('1 | carried | ?\n2 | right | ok')).run(page: 0);
    expect(verdicts(result), [WorkVerdict.unsure, WorkVerdict.right]);
  });

  test('a page with no writing says so', () async {
    final result = await check(const []).run(page: 0);
    expect(result.lines, isEmpty);
    expect(result.summary, 'There is no writing to check on this page.');
  });
}
