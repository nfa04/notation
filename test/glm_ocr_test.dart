import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/llm/onnx_session.dart' show onnxAccelerationEnabled;
import 'package:notes/ink/glm_ocr.dart';
import 'package:notes/ink/glm_ocr_service.dart';
import 'package:notes/ink/glm_vision_bench.dart' show glmSizesToPrepare;
import 'package:notes/ink/handwriting_service.dart';
import 'package:notes/ink/ink_grouping.dart';
import 'package:notes/ink/ink_image.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:path/path.dart' as p;
import 'support/temp_dir.dart';

/// The numbers in test/fixtures/glm_golden.json come from the Python of the model (the HF processor, `get_rope_index`):
/// `python3 tool/handwriting_bench/glm_onnx/patches_check.py test/fixtures`.
void main() {
  final golden = jsonDecode(File('test/fixtures/glm_golden.json').readAsStringSync()) as Map<String, dynamic>;

  group('the picture and the prompt, as the reference implementation does them', () {
    test('the patches have the same numbers, in the same order', () {
      final w = golden['width'] as int, h = golden['height'] as int;
      final rgba = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          for (var c = 0; c < 3; c++) {
            rgba[4 * (y * w + x) + c] = (x * 7 + y * 13 + c * 31) % 256;
          }
          rgba[4 * (y * w + x) + 3] = 255;
        }
      }
      final patches = glmPatches(rgba, w, h);
      expect(patches.length, golden['count']);
      expect(patches.length, (golden['patches'] as int) * 1176);
      var sum = 0.0;
      for (final v in patches) {
        sum += v;
      }
      expect(sum, closeTo(golden['sum'] as double, 0.5));
      for (final s in golden['samples'] as List) {
        expect(patches[s[0] as int], closeTo((s[1] as num).toDouble(), 1e-5), reason: 'at ${s[0]}');
      }
    });

    test('the patches have the positions the reference gives them', () {
      final small = [for (final pair in golden['vision_pos_small'] as List) ...(pair as List).cast<int>()];
      expect(glmPatchPositions(8, 10), small);
      expect(glmPatchPositions(10, 24).fold<int>(0, (a, b) => a + b), golden['vision_pos_big_sum']);
    });

    test('the prompt and the position of every token of it are the reference\'s', () {
      expect(glmPrompt(8, 10), (golden['prompt_small'] as List).cast<int>());
      List<int> flat(String key) => [for (final row in golden[key] as List) ...(row as List).cast<int>()];
      expect(glmPromptPositions(8, 10), flat('text_pos_small'));
      expect(glmPromptPositions(10, 24), flat('text_pos_big'));
      final positions = glmPromptPositions(10, 24);
      expect(positions.length, 3 * glmPrompt(10, 24).length);
    });
  });

  group('the prompt follows the language', () {
    final golden = (jsonDecode(File('test/fixtures/glm_prompt_golden.json').readAsStringSync()) as Map<String, dynamic>)['prompts'] as List;
    List<int> ids(int i) => ((golden[i] as Map)['ids'] as List).cast<int>();

    test('every question is the tokens of the tokenizer between the end of the picture and the assistant', () {
      expect(GlmPromptKind.plain.after, [59257, ...ids(0), 59254, 10]);
      expect(GlmPromptKind.german.after, [59257, ...ids(1), 59254, 10]);
      expect(GlmPromptKind.english.after, [59257, ...ids(2), 59254, 10]);
      expect(GlmPromptKind.plain.after, glmPromptAfter);
    });

    test('the prompt and its positions have the question in them and stay one position a token', () {
      for (final kind in GlmPromptKind.values) {
        final prompt = glmPrompt(8, 10, kind);
        expect(prompt.sublist(prompt.length - kind.after.length), kind.after);
        expect(prompt.length, glmPromptBefore.length + 4 * 5 + kind.after.length);
        final positions = glmPromptPositions(8, 10, kind);
        expect(positions.length, 3 * prompt.length);
        final rows = [for (var r = 0; r < 3; r++) positions.sublist(r * prompt.length, (r + 1) * prompt.length)];
        for (final row in rows) {
          final from = prompt.length - kind.after.length;
          expect(row[from], 5 + 5, reason: 'the words after the picture go on from where it began plus its longer side');
          expect(row.last, row[from] + kind.after.length - 1);
        }
      }
      expect(glmPrompt(8, 10), glmPrompt(8, 10, GlmPromptKind.plain));
    });

    test('the dictionaries choose the question; the tag says which', () {
      expect(GlmPromptKind.forLanguages(const []), GlmPromptKind.plain);
      expect(GlmPromptKind.forLanguages(const ['fr_FR', 'es_ES']), GlmPromptKind.plain);
      expect(GlmPromptKind.forLanguages(const ['de_DE']), GlmPromptKind.german);
      expect(GlmPromptKind.forLanguages(const ['de_CH', 'fr_FR']), GlmPromptKind.german);
      expect(GlmPromptKind.forLanguages(const ['en_GB']), GlmPromptKind.english);
      expect(GlmPromptKind.forLanguages(const ['de_DE', 'en_US']), GlmPromptKind.english);
      expect([for (final k in GlmPromptKind.values) k.tag], ['', 'p-de', 'p-en']);
    });

    test('the reader tag has the prompt, and a change tells the listeners', () async {
      final dir = await Directory.systemTemp.createTemp('glm_prompt');
      addTearDown(() => deleteTree(dir));
      final glm = GlmOcrService(modelDirectory: () async => dir);
      var told = 0;
      glm.addListener(() => told++);
      expect(await glm.readerTag(), 'glm');
      glm.usePromptFor(const ['de_DE']);
      expect(await glm.readerTag(), 'glm/p-de');
      glm.usePromptFor(const ['de_DE']);
      expect(told, 1, reason: 'the same question tells nobody');
      glm.usePromptFor(const ['en_GB']);
      expect(await glm.readerTag(), 'glm/p-en');
      glm.usePromptFor(const []);
      expect(await glm.readerTag(), 'glm');
      expect(told, 3);
      glm.dispose();
    });
  });

  group('the words', () {
    final vocabulary = GlmVocabulary.parse(File('assets/glm_ocr/vocab.txt').readAsStringSync());

    test('the vocabulary of the app is the model\'s: ids written by the model give the text it wrote', () {
      expect(vocabulary.pieces.length, glmOrdinaryTokens);
      expect(vocabulary.decode([5731, 16211, 596, 59253]), 'Subtraction'); // (the last is the end, left out)
      expect(vocabulary.decode([10606, 8310]), 'product register');
      expect(vocabulary.decode([70, 97, 393, 27318, 1265, 2840, 10743, 4868, 32, 49, 59253]), 'Faul-adder mit carry-in 1');
    });

    test('a letter that is spelt in several bytes is put together, a space is a space, special tokens are left out', () {
      const small = GlmVocabulary(['Hello', 'Ġworld', 'Ã¼', 'Ċ', '!']);
      expect(small.decode([0, 1, 4]), 'Hello world!');
      expect(small.decode([0, 3, 1]), 'Hello\n world'.trim());
      expect(small.decode([2, 59246, 59280]), 'ü');
    });

    test('the words the model was unsure of are those with a token under the line, whole, with the marks they were written with', () {
      const small = GlmVocabulary(['Hello', 'Ġworld', 'Ã¼', 'Ġbe', 'ing', '!']);
      // "Hello world!": "world" was given 0.2 (log -1.6), the rest was sure
      expect(small.unsureWords([0, 1, 5], [-0.01, -1.6, -0.02], -0.5), ['world!']);
      expect(small.unsureWords([0, 1, 5], [-0.01, -0.3, -0.02], -0.5), isEmpty);
      // a word of two tokens is as unsure as its worse token
      expect(small.unsureWords([0, 3, 4], [-0.01, -0.01, -0.9], -0.5), ['being']);
      expect(small.unsureWords([0, 3, 4], [-0.9, -0.01, -0.01], -0.5), ['Hello']);
      // a letter of two bytes is one piece
      expect(small.unsureWords([2, 1], [-2.0, -0.01], -0.5), ['ü']);
      expect(small.unsureWords([], [], -0.5), isEmpty);
    });
  });

  group('the table of word vectors', () {
    test('a row is the whole numbers of its place times the scale of its row', () async {
      final dir = await Directory.systemTemp.createTemp('glm_table');
      addTearDown(() => deleteTree(dir));
      final path = p.join(dir.path, 'embeddings.bin');
      final file = await File(path).open(mode: FileMode.write);
      await file.setPosition(5 * glmHidden);
      await file.writeFrom([for (var i = 0; i < glmHidden; i++) i % 3 == 0 ? 254 : (i % 3 == 1 ? 10 : 0)]); // -2, 10, 0
      await file.setPosition(glmTableRows * glmHidden + 5 * 4);
      await file.writeFrom((ByteData(4)..setFloat32(0, 0.5, Endian.little)).buffer.asUint8List());
      await file.setPosition(glmTableRows * glmHidden + glmTableRows * 4 - 1);
      await file.writeByte(0);
      await file.close();
      final table = await GlmEmbeddings.open(path);
      final row = await table.row(5);
      expect(row.length, glmHidden);
      expect(row.sublist(0, 3), [-1.0, 5.0, 0.0]);
      expect(await table.row(5), same(row)); // (kept)
      await table.close();
    });
  });

  group('what is not writing', () {
    test('of a drawing the reader writes an empty block of markdown or dashes, or anything with little confidence: none of it is kept', () {
      expect(GlmOcrService.isWriting('```markdown\n\n```', 0.97), isFalse);
      expect(GlmOcrService.isWriting('---', 0.92), isFalse);
      expect(GlmOcrService.isWriting('Tricycle', 0.3), isFalse);
      expect(GlmOcrService.isWriting('', 1), isFalse);
    });

    test('writing is kept, a lone number too (an answer on its own line), and a sure reading of a sign', () {
      expect(GlmOcrService.isWriting('nach through rate', 0.98), isTrue);
      expect(GlmOcrService.isWriting(r'$ x=\frac{1}{2} $', 0.9), isTrue);
      expect(GlmOcrService.isWriting('4', 0.9), isTrue);
      expect(GlmOcrService.isWriting('★', 0.68), isTrue);
    });
  });

  group('the reader', () {
    test('a line of ink becomes a picture of the sizes the model wants', () async {
      final line = [
        _stroke(10, 10, 110, 60),
        _stroke(120, 10, 300, 50),
      ];
      for (final rows in [6, 8, 10]) {
        final picture = await renderInkForGlmOcr(line, rows: rows);
        expect(picture.gridHeight, rows);
        expect(picture.gridWidth.isEven, isTrue);
        expect(picture.gridWidth * glmPatch * picture.gridHeight * glmPatch, greaterThanOrEqualTo(glmMinPixels));
        expect(picture.patches.length, picture.count * 1176);
        expect(picture.patches.any((v) => v < -1.5), isTrue); // (there is ink)
        expect(picture.patches.any((v) => v > 1.8), isTrue); // (and paper)
      }
      // a very long line is made smaller, not wider than the position table of the network
      final long = await renderInkForGlmOcr([_stroke(0, 0, 200000, 40)]);
      expect(long.gridWidth, lessThanOrEqualTo(glmMaxPatchesPerSide));
      // a short word is still as big a picture as the model's smallest
      final dot = await renderInkForGlmOcr([_stroke(0, 0, 4, 4)]);
      expect(dot.gridWidth * dot.gridHeight * 196, greaterThanOrEqualTo(glmMinPixels));
    });

    test('padding gives a picture one of a few widths', () async {
      final widths = <int>{};
      for (var right = 60.0; right < 3000; right += 37) {
        final line = [_stroke(10, 10, right, 60)];
        final plain = await renderInkForGlmOcr(line);
        final padded = await renderInkForGlmOcr(line, pad: true);
        expect(padded.gridHeight, plain.gridHeight);
        expect(glmPaddedWidths, contains(padded.gridWidth ~/ 2));
        expect(padded.gridWidth, greaterThanOrEqualTo(plain.gridWidth));
        expect(padded.gridWidth, lessThanOrEqualTo(plain.gridWidth * 1.5));
        widths.add(padded.gridWidth);
      }
      expect(widths.length, lessThanOrEqualTo(glmPaddedWidths.length));
      expect(glmPaddedColumns(5), 6);
      expect(glmPaddedColumns(300), 300);
    });

    test('under CoreML every line is one of three widths: a longer one is drawn smaller, not wider', () async {
      final widths = <int>{};
      for (var right = 60.0; right < 20000; right *= 1.3) {
        for (final rows in [6, 8, 10]) {
          final picture = await renderInkForGlmOcr([_stroke(10, 10, right, 60)], rows: rows, padTo: glmCoreMlWidths);
          expect(glmCoreMlWidths, contains(picture.gridWidth ~/ 2), reason: 'right $right, rows $rows');
          expect(picture.gridHeight, rows);
          expect(picture.patches.length, picture.count * 1176);
          widths.add(picture.gridWidth ~/ 2);
        }
      }
      expect(widths, glmCoreMlWidths.toSet(), reason: 'short, middle and long lines use all three');
    });

    test('chunks of a line are put together up to a width, and not beyond', () {
      InkChunk chunk(double left, double right) =>
          InkChunk([_stroke(left, 0, right, 20)], Rect.fromLTRB(left, 0, right, 20));
      final pieces = GlmOcrService.joinChunks([chunk(0, 200), chunk(210, 400), chunk(410, 600), chunk(610, 640)]);
      expect(pieces.length, 2); // (24 x the height of 20 is 480)
      expect(pieces[0].length, 2);
      expect(pieces[1].length, 2);
      expect(GlmOcrService.joinChunks([]), isEmpty);
    });

    // An update of the app must not turn the reader off: `load` counts a model with a file missing as not installed, and nothing fetches
    // the file by itself. A new file the reader needs goes into the app, or is fetched with `fetchFile` while the old ones still read.
    testWidgets('the files 0.3.2 downloaded are a whole model for this version', (tester) async {
      await tester.runAsync(() async {
        const by032 = {
          GlmWeights.standard: ['vision.onnx', 'text.onnx', 'embeddings.bin'],
          GlmWeights.gpu: ['vision-gpu.onnx', 'vision-gpu.onnx.data', 'text.onnx', 'embeddings.bin'],
        };
        for (final e in by032.entries) {
          expect(GlmOcrService.filesFor(e.key).keys.toSet().difference(e.value.toSet()), isEmpty, reason: 'needed by ${e.key.name} and not on the device after an update');
        }
        final dir = await Directory.systemTemp.createTemp('glm_ocr_032');
        addTearDown(() => deleteTree(dir));
        for (final f in by032[GlmWeights.standard]!) {
          File(p.join(dir.path, f)).writeAsStringSync('x');
        }
        final glm = GlmOcrService(modelDirectory: () async => dir, weights: GlmWeights.standard);
        addTearDown(glm.dispose);
        await glm.load();
        expect(glm.installed, isTrue);
      });
    });

    testWidgets('the service reads each line as a picture and writes the words (stand-in networks here), and the reader and the quality can be chosen', (tester) async {
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('glm_ocr');
        addTearDown(() => deleteTree(dir));
        final seen = <GlmPicture>[];
        final settings = <String, String>{};
        final glm = GlmOcrService(
          modelDirectory: () async => dir,
          loadVocab: () async => 'He\nllo\nĠworld\n!\n',
          checksums: const {},
          read: (vision, text, embeddings, pictures) async {
            seen.addAll(pictures);
            return [for (var i = 0; i < pictures.length; i++) i.isEven ? [0, 1, 2, 59253] : [0, 3]];
          },
          download: (url, path, progress) async {
            File(path).writeAsStringSync('x');
            progress(1);
          },
        );
        final hw = HandwritingService(
          glm: glm,
          readSetting: (k) async => settings[k],
          writeSetting: (k, v) async => settings[k] = v,
        );
        await hw.load();
        expect(hw.reader, HandwritingReader.glm); // (the standard)
        expect(hw.quality, GlmQuality.standard);
        expect(hw.installed, isFalse);
        expect(hw.sizeMb, 815);
        expect(() => hw.recognize([_stroke(0, 0, 40, 40)]), throwsStateError);

        await hw.install();
        expect(hw.installed, isTrue);
        final text = await hw.recognize([_stroke(0, 0, 40, 40), _stroke(0, 200, 40, 240)]);
        expect(text, 'Hello world\nHe!');
        expect(seen.length, 2);
        expect(seen.first.gridHeight, 10);

        await hw.setQuality(GlmQuality.quick);
        expect(settings[HandwritingService.qualityKey], 'quick');
        seen.clear();
        await hw.recognize([_stroke(0, 0, 40, 40)]);
        expect(seen.single.gridHeight, 8);

        await hw.setQuality(GlmQuality.light);
        expect(settings[HandwritingService.qualityKey], 'light');
        seen.clear();
        await hw.recognize([_stroke(0, 0, 40, 40)]);
        expect(seen.single.gridHeight, 6);

        final again = HandwritingService(
          glm: glm,
          readSetting: (k) async => settings[k],
        );
        await again.load();
        expect(again.reader, HandwritingReader.glm);
        expect(again.quality, GlmQuality.light);
        expect(again.installed, isTrue);

        // how readily words are marked as uncertain: standard in the middle, kept, and handed to the reader
        expect(hw.uncertainty, 0.5);
        expect(glm.unsureLimit, closeTo(-0.5, 1e-9));
        await hw.setUncertainty(1);
        expect(glm.unsureLimit, greaterThan(-0.2)); // (often: even a slightly doubtful token marks its word)
        await hw.setUncertainty(0);
        expect(glm.unsureLimit, closeTo(-1.5, 1e-9));
        expect(settings[HandwritingService.uncertaintyKey], '0.0');
        await again.load();
        expect(again.uncertainty, 0.0);
      });
    });

    testWidgets('a download that is not the published file is thrown away', (tester) async {
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('glm_ocr_sum');
        addTearDown(() async {
          if (await dir.exists()) await deleteTree(dir);
        });
        final glm = GlmOcrService(
          modelDirectory: () async => dir,
          checksums: const {'vision.onnx': 'not-the-sum'},
          download: (url, path, progress) async {
            File(path).writeAsStringSync('x');
            progress(1);
          },
        );
        await glm.load();
        await glm.install();
        expect(glm.installed, isFalse);
        expect(glm.error, contains('checksum'));
        expect(await dir.list().toList(), isEmpty, reason: 'the file that was not the published one is not kept, nor a half download');
      });
    });
  });

  testWidgets('with models on the processor the graphics card file is not used (no gain there, 1 GB more memory); both are kept', (tester) async {
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('glm_ocr_cpu');
      addTearDown(() async {
        onnxAccelerationEnabled = true;
        if (await dir.exists()) await deleteTree(dir);
      });
      final fetched = <String>[];
      final glm = GlmOcrService(
        modelDirectory: () async => dir,
        checksums: const {},
        weights: GlmWeights.gpu,
        download: (url, path, progress) async {
          fetched.add(url.split('/').last);
          File(path).writeAsStringSync('x');
          progress(1);
        },
      );
      await glm.load();
      await glm.install();
      expect(glm.visionFile, 'vision-gpu.onnx');
      onnxAccelerationEnabled = false; // (the setting: processor only)
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(glm.weights, GlmWeights.gpu); // (the choice stays)
      expect(glm.inUse, GlmWeights.standard);
      expect(glm.visionFile, 'vision.onnx');
      expect(glm.installed, isFalse); // (its file is not there yet)
      await glm.install();
      expect(fetched.where((f) => f == 'vision.onnx'), hasLength(1));
      expect(File('${dir.path}/vision-gpu.onnx').existsSync(), isTrue, reason: 'kept for when the card is used again');
      onnxAccelerationEnabled = true;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(glm.visionFile, 'vision-gpu.onnx');
      expect(glm.installed, isTrue); // (no download)
    });
  });

  test('on Android the 16-bit vision network comes as parts, each file with a published checksum; elsewhere as the whole', () {
    final android = GlmOcrService.filesFor(GlmWeights.gpu, android: true);
    expect(android.keys, isNot(contains('vision-gpu.onnx')));
    for (final (file, _) in GlmWeights.gpuParts) {
      expect(android.keys, containsAll([file, '$file.data']));
    }
    expect(android.keys, containsAll(['text.onnx', 'embeddings.bin']));
    for (final f in android.keys) {
      expect(GlmOcrService.publishedChecksums[f], isNotNull, reason: f);
    }
    final total = android.values.fold<int>(0, (a, f) => a + f.megabytes);
    expect(total, closeTo(GlmWeights.gpu.megabytes + 297 + 88, 10)); // (the parts are the whole network)

    final desktop = GlmOcrService.filesFor(GlmWeights.gpu, android: false);
    expect(desktop.keys, containsAll(['vision-gpu.onnx', 'vision-gpu.onnx.data']));
    expect(desktop.keys.where((f) => f.contains('part')), isEmpty);
    expect(GlmOcrService.filesFor(GlmWeights.standard, android: true).keys, contains('vision.onnx'));
  });

  group('the language model with adapter inputs', () {
    final sums = GlmOcrService.publishedChecksums;

    test('the file list has text.onnx, or text-lora.onnx in its place; both, the training graph and its data have published checksums', () {
      final plain = GlmOcrService.filesFor(GlmWeights.standard, android: false);
      expect(plain.keys, contains('text.onnx'));
      expect(plain.keys, isNot(contains('text-lora.onnx')));
      final lora = GlmOcrService.filesFor(GlmWeights.standard, android: false, adapterText: true);
      expect(lora.keys, contains('text-lora.onnx'));
      expect(lora.keys, isNot(contains('text.onnx')));
      expect(lora['text-lora.onnx']!.url, endsWith('/nfa04/glm-ocr-onnx/resolve/main/text-lora.onnx'));
      expect(lora.values.fold<int>(0, (a, f) => a + f.megabytes), plain.values.fold<int>(0, (a, f) => a + f.megabytes), reason: 'the same size');
      for (final f in ['text.onnx', 'text-lora.onnx', 'train_step.onnx', 'train_step.onnx.data']) {
        expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(sums[f] ?? ''), isTrue, reason: f);
      }
      expect(sums['text.onnx'], '1c886fa00f1b62c3a58728cadc49718c44fb046dca4e12171c1734cec9f00a41', reason: 'the file released apps download is untouched');
      expect(!{...plain.keys, ...lora.keys}.any((f) => f.startsWith('train_step')), isTrue, reason: 'a device that never trains does not download the training graph');
    });

    test('an install of before keeps text.onnx, with no download; a training fetches text-lora.onnx once and replaces it, the model staying installed', () async {
      await Future.sync(() async {
        final dir = await Directory.systemTemp.createTemp('glm_ocr_lora');
        addTearDown(() async {
          if (await dir.exists()) await deleteTree(dir);
        });
        for (final f in ['vision.onnx', 'text.onnx', 'embeddings.bin']) {
          File(p.join(dir.path, f)).writeAsStringSync('old $f');
        }
        final fetched = <String>[];
        GlmOcrService make({Map<String, String> checksums = const {}}) => GlmOcrService(
              modelDirectory: () async => dir,
              checksums: checksums,
              weights: GlmWeights.standard,
              download: (url, path, progress) async {
                fetched.add(url.split('/').last);
                File(path).writeAsStringSync('lora model');
                progress(1);
              },
            );
        final glm = make();
        await glm.load();
        expect(glm.installed, isTrue, reason: 'no new download for what is there');
        expect(glm.textFileInUse, 'text.onnx');
        expect(glm.hasAdapterText, isFalse);
        expect(fetched, isEmpty);

        await glm.ensureAdapterText();
        expect(fetched, ['text-lora.onnx']);
        expect(glm.installed, isTrue);
        expect(glm.textFileInUse, 'text-lora.onnx');
        expect(File(p.join(dir.path, 'text-lora.onnx')).existsSync(), isTrue);
        expect(File(p.join(dir.path, 'text.onnx')).existsSync(), isFalse, reason: 'the same weights: one copy');
        await glm.ensureAdapterText();
        expect(fetched, ['text-lora.onnx'], reason: 'only once');

        final later = make(); // (the next start of the app)
        await later.load();
        expect(later.installed, isTrue);
        expect(later.textFileInUse, 'text-lora.onnx');
        expect(later.files.keys, contains('text-lora.onnx'));
        expect(later.files.keys, isNot(contains('text.onnx')));
        expect(fetched, ['text-lora.onnx']);
      });
    });

    test('a text-lora.onnx that is not the published file is not kept, and the first language model is left alone', () async {
      await Future.sync(() async {
        final dir = await Directory.systemTemp.createTemp('glm_ocr_lora_sum');
        addTearDown(() async {
          if (await dir.exists()) await deleteTree(dir);
        });
        for (final f in ['vision.onnx', 'text.onnx', 'embeddings.bin']) {
          File(p.join(dir.path, f)).writeAsStringSync('old $f');
        }
        final glm = GlmOcrService(
          modelDirectory: () async => dir,
          checksums: const {'text-lora.onnx': 'not-the-sum'},
          weights: GlmWeights.standard,
          download: (url, path, progress) async => File(path).writeAsStringSync('x'),
        );
        await glm.load();
        await expectLater(glm.ensureAdapterText(), throwsA(anything));
        expect(glm.installed, isTrue);
        expect(glm.textFileInUse, 'text.onnx');
        expect(File(p.join(dir.path, 'text.onnx')).existsSync(), isTrue);
        expect(await dir.list().map((e) => p.basename(e.path)).toSet(), {'vision.onnx', 'text.onnx', 'embeddings.bin'});
      });
    });
  });

  test('plans are made only for the widths a line can have', () {
    final sizes = glmSizesToPrepare();
    expect(sizes.first, 4);
    expect(sizes.last, 128); // (a piece is at most 24 times its height: 120 columns)
    expect(sizes.every(glmPaddedWidths.contains), isTrue);
  });
}

DrawingStroke _stroke(double left, double top, double right, double bottom) =>
    DrawingStroke(color: const Color(0xFF000000), width: 3, points: [Offset(left, top), Offset((left + right) / 2, bottom), Offset(right, top)]);
