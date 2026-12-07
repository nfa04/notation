import 'dart:typed_data';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import '../llm/accelerator_plans.dart';
import '../l10n/language.dart' show tr;
import '../llm/onnx_session.dart';
import '../llm/warm_session.dart' show WarmSession;
import 'glm_ocr.dart';
import 'onnx_glm_ocr.dart' show glmVisionShapeOk;
import 'ink_image.dart' show glmPaddedColumns, glmPaddedWidths;
import 'glm_ocr_service.dart';

/// How long the handwriting reader's vision network takes for a line of writing (the part that can run on an accelerator), on the
/// accelerator and on the processor, so that the person can see whether the accelerator is worth it on this device. Returns one text
/// per way: what it ran on, the median of [runs] runs, and the time to load the model's plan. The picture is one of the sizes a reading
/// uses ([rows] rows, [columns] columns of 28 pixels: a width of [glmPaddedWidths]), through the reader's own session: the accelerator is
/// timed only when that size's plan is READY (see [AcceleratorPlans]); else the text says it has to be prepared first.
Future<List<String>> benchmarkGlmVision(GlmOcrService glm, {int runs = 5, int rows = 10, int columns = 96}) async {
  final width = glmPaddedColumns(columns);
  final grid = width * 2;
  final count = rows * grid;
  final key = glmPlanKey(rows, width);
  final patches = Float32List(count * 3 * 2 * glmPatch * glmPatch);
  for (var i = 0; i < patches.length; i++) {
    patches[i] = ((i * 2654435761) % 2000) / 1000 - 1; // (the same numbers every time)
  }
  final positions = glmPatchPositions(rows, grid);
  Future<Map<String, OrtValue>> inputs() async => {
        'pixel_values': await OrtValue.fromList(patches, [count, 3 * 2 * glmPatch * glmPatch]),
        'pos_ids': await int64Value(positions, [count, 2]),
      };
  bool accept(Map<String, OrtValue> out) => glmVisionShapeOk(out.values.first.shape, count, count ~/ 4 * glmHidden);

  Future<String> time(WarmSession vision, bool accelerated, String name, int openedMs) async {
    final times = <int>[];
    for (var i = 0; i < runs + 1; i++) {
      final watch = Stopwatch()..start();
      final out = await vision.run(inputs, key: key, accept: accept, onProcessor: !accelerated);
      await out.values.first.asFlattenedList();
      watch.stop();
      for (final v in out.values) {
        await v.dispose();
      }
      if (accelerated && vision.lastOnAccelerator != true) return '$name: ${tr('the accelerator did not answer; the processor did')}';
      if (i > 0) times.add(watch.elapsedMilliseconds); // (the first run warms up)
    }
    times.sort();
    return '$name: ${times[times.length ~/ 2]} ms per line (best ${times.first}, worst ${times.last}), ${tr('loaded in {ms} ms', {'ms': '$openedMs'})}';
  }

  final path = (await glm.file(glm.visionFile)).path;
  final lines = <String>[];
  await glm.withVision((vision) async {
    final label = '($key)';
    if (await AcceleratorPlans.isReady(path, key)) {
      final opening = Stopwatch()..start();
      if (await vision.warm(key, inputs, accept: accept)) {
        opening.stop();
        lines.add(await time(vision, true, '${onnxSessionReport[glm.visionFile] ?? tr('Accelerator')} $label', opening.elapsedMilliseconds));
      } else {
        lines.add('${tr('Accelerator')} $label: ${tr('could not be loaded; the processor reads this size')}');
      }
    } else {
      lines.add('${tr('Accelerator')} $label: ${tr('the plan of this size is not made yet: press "Precompile picture sizes" first. Until then it is read on the processor.')}');
    }
    final opening = Stopwatch()..start();
    final first = await vision.run(inputs, key: key, accept: null, onProcessor: true); // (opens the processor's session)
    opening.stop();
    for (final v in first.values) {
      await v.dispose();
    }
    lines.add(await time(vision, false, '${OrtProvider.CPU.name} $label', opening.elapsedMilliseconds));
  });
  return lines;
}

/// The picture widths (in columns of 28 pixels) a line of handwriting can have when pictures are padded (see [glmPaddedWidths]): a piece is
/// never wider than [GlmOcrService.widestPiece] times its height, so the wider sizes are never met.
List<int> glmSizesToPrepare({int rows = 10}) {
  final widest = (GlmOcrService.widestPiece * rows / 2).ceil();
  final out = <int>[];
  for (final w in glmPaddedWidths) {
    out.add(w);
    if (w >= widest) break;
  }
  return out;
}

/// The size of a picture of [rows] rows and [columns] columns of 28 pixels as the reader names it for its plans ([GlmPicture.gridHeight] x
/// [GlmPicture.gridWidth], in patches of 14).
String glmPlanKey(int rows, int columns) => '${rows}x${columns * 2}';

/// The picture sizes of [rows] whose plan is not on disk yet, (the sizes with a `ready` folder, see [AcceleratorPlans]), in columns of 28 pixels; null
/// when the graphics card file of the reader is not installed.
Future<List<int>?> glmSizesMissing(GlmOcrService glm, {int rows = 10}) async {
  if (glm.inUse != GlmWeights.gpu || !glm.installed || !await onnxNeedsFixedShapes()) return null; // (plans are made only where the accelerator compiles for exact sizes: MIGraphX)
  final have = await AcceleratorPlans.sizes((await glm.file(glm.visionFile)).path);
  return [for (final w in glmSizesToPrepare(rows: rows)) if (!have.contains(AcceleratorPlans.sizeName(glmPlanKey(rows, w)))) w];
}

/// Makes the accelerator's plan for every picture size of the handwriting reader now (AMD: 4 to 8 minutes each the first time, kept on disk
/// in a folder for each size, see [AcceleratorPlans]), so that no reading has to wait for one or read on the processor. It goes through
/// the reader's own vision session ([GlmOcrService.withVision]), so no second session is made for a size; the readings that go on meanwhile
/// read the size being made on the processor. A size that is READY already is left as it is. Needs the vision file for graphics cards.
/// [progress] gets the number done and the total; [cancelled] is asked between sizes (a plan being made is finished first).
///
/// Which sizes: the padded widths up to the widest a piece can have at [rows] ([glmSizesToPrepare]). The widths 192 and 256 (10 x 384 and
/// 10 x 512 patches) are not made: a piece is never wider than that and a plan of them would take ever longer; if one is met it is read
/// on the processor.
Future<void> precompileGlmSizes(GlmOcrService glm, {int rows = 10, void Function(int done, int total)? progress, bool Function()? cancelled}) async {
  if (glm.inUse != GlmWeights.gpu) {
    throw StateError('Plans can only be made for the graphics card file of the handwriting model (Settings > Handwriting > Size of the model).');
  }
  if (!await onnxNeedsFixedShapes()) throw StateError('Plans are only made where the graphics card compiles for exact sizes (AMD, MIGraphX); CoreML and QNN build a size when it is first read, CUDA takes any size.');
  final path = (await glm.file(glm.visionFile)).path;
  final widths = glmSizesToPrepare(rows: rows);
  progress?.call(0, widths.length);
  await glm.withVision((vision) async {
    for (var i = 0; i < widths.length; i++) {
      if (cancelled?.call() ?? false) return;
      final key = glmPlanKey(rows, widths[i]);
      if (!await AcceleratorPlans.isReady(path, key)) {
        final count = rows * widths[i] * 2;
        // (blank pictures: the plan is for the size)
        await vision.prepare(
          key,
          () async => {
            'pixel_values': await OrtValue.fromList(Float32List(count * 3 * 2 * glmPatch * glmPatch), [count, 3 * 2 * glmPatch * glmPatch]),
            'pos_ids': await int64Value(glmPatchPositions(rows, widths[i] * 2), [count, 2]),
          },
          accept: (out) => glmVisionShapeOk(out.values.first.shape, count, count ~/ 4 * glmHidden),
        );
      }
      progress?.call(i + 1, widths.length);
    }
  });
}
