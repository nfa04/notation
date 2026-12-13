import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/openai_provider.dart';
import 'package:notes/ai/text_provider.dart';

void main() {
  test('the amount of requests at once is kept in the config and bounded', () {
    expect(OpenAiConfig.decode(const OpenAiConfig(model: 'm', parallel: 6).encode()).parallel, 6);
    expect(OpenAiConfig.decode(const OpenAiConfig(model: 'm').encode()).parallel, 1);
    expect(OpenAiConfig.decode('{"baseUrl":"x","model":"m","parallel":999}').parallel, OpenAiConfig.maxParallel);
    expect(OpenAiConfig.decode('{"baseUrl":"x","model":"m","parallel":-3}').parallel, 1);
    expect(OpenAiConfig.decode('{"baseUrl":"x","model":"m"}').parallel, 1);
  });

  test('runParallel keeps the order, never exceeds the width and rethrows the first error', () async {
    var open = 0, most = 0;
    final out = await runParallel(List.generate(10, (i) => i), 3, (i, _) async {
      most = open + 1 > most ? open + 1 : most;
      open++;
      await Future<void>.delayed(Duration(milliseconds: 10 - i));
      open--;
      return i * 2;
    });
    expect(out, [for (var i = 0; i < 10; i++) i * 2]);
    expect(most, 3);
    await expectLater(runParallel([1, 2, 3], 2, (i, _) async => i == 2 ? throw StateError('no') : i), throwsStateError);
  });

  test('runParallel starts nothing once cancelled; a pool holds the width across jobs', () async {
    final cancel = AiCancel();
    final out = await runParallel([1, 2, 3, 4], 1, (i, _) async {
      if (i == 2) cancel.cancel();
      return i;
    }, cancel: cancel);
    expect(out, [1, 2, null, null]);

    final pool = AiPool(2);
    var open = 0, most = 0;
    await Future.wait([
      for (var i = 0; i < 8; i++)
        pool.run(() async {
          open++;
          most = open > most ? open : most;
          await Future<void>.delayed(const Duration(milliseconds: 5));
          open--;
        }),
    ]);
    expect(most, 2);
  });
}
