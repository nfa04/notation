import 'dart:math' as math;

import '../llm/model_files.dart';
import '../models/brush.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'adapter_auto_training.dart';
import 'glm_adapter_trainer.dart';
import 'glm_ocr_service.dart';
import 'ink_grouping.dart';
import 'ink_recognizer.dart';
import 'paddle_vl_service.dart';

/// Which model reads the handwriting: GLM-OCR (MIT; the standard) or PaddleOCR-VL (Apache 2.0; slower on a tablet and it often writes
/// in capitals). Both are big vision-language models that read a whole line as a picture; see [GlmOcrService] and [PaddleVlService].
enum HandwritingReader { glm, paddle }

/// Reads handwriting with the model the person chose: it delegates the download, the status and the reading to the service of
/// that model, and remembers the choice (and how carefully GLM-OCR looks) in the settings.
class HandwritingService extends InkRecognizer {
  static const readerKey = 'handwriting_reader';

  /// How carefully GLM-OCR looks (kept): see [GlmQuality].
  static const qualityKey = 'handwriting_quality';

  /// Which vision network GLM-OCR uses (kept): see [GlmWeights].
  static const weightsKey = 'handwriting_weights';

  /// How readily words are marked as uncertain (kept): 0 to 1, see [uncertainty].
  static const uncertaintyKey = 'handwriting_uncertainty';

  /// Whether GLM-OCR is steered to the person's own words ('0' off; on otherwise): see [GlmWordBias].
  static const wordBiasKey = 'handwriting_word_bias';

  /// GLM-OCR, the standard reader.
  final GlmOcrService glm;

  /// PaddleOCR-VL; null: not offered.
  final PaddleVlService? paddle;
  final Future<String?> Function(String key)? _readSetting;
  final Future<void> Function(String key, String value)? _writeSetting;
  final Future<bool> Function()? _prefersFp16;

  HandwritingService({
    GlmOcrService? glm,
    this.paddle,
    Future<String?> Function(String key)? readSetting,
    Future<void> Function(String key, String value)? writeSetting,
    Future<bool> Function()? prefersFp16,
    this.trainingPairs,
    GlmAdapterTrainer? trainer,
    this.mayTrainNow,
    AdapterAutoTraining Function(HandwritingService service)? autoTraining,
  })  : glm = glm ?? GlmOcrService(),
        _trainer = trainer,
        _prefersFp16 = prefersFp16,
        _readSetting = readSetting,
        _writeSetting = writeSetting {
    this.glm.addListener(notifyListeners);
    paddle?.addListener(notifyListeners);
    auto = autoTraining?.call(this);
  }

  /// The lines the person corrected, which the reader can learn from (see [GlmAdapterTrainer]); null: no training is offered.
  final GlmTrainingPairs? trainingPairs;
  GlmAdapterTrainer? _trainer;

  /// Whether training may go on now; null: what [auto] says (charging, and the app quiet for a run that started by itself), and without it
  /// only charging (see [glmMayTrainNow]).
  final Future<bool> Function()? mayTrainNow;

  /// The training that starts by itself, made with the service (the app's); null: only by the button.
  AdapterAutoTraining? auto;

  /// The training of the person's adapter (made when first asked for); null when there is no source of corrected lines.
  GlmAdapterTrainer? get trainer {
    final pairs = trainingPairs;
    if (_trainer == null && pairs != null) _trainer = GlmAdapterTrainer.forService(glm, pairs, quality: () async => _quality, mayRun: mayTrainNow ?? auto?.mayRun);
    return _trainer;
  }

  /// How many corrected lines there are to train on (without the synthetic ones and those without text or ink).
  Future<int> trainingLines() async => [for (final x in await (trainingPairs?.pairs() ?? Future.value(const <GlmTrainingPair>[]))) if (x.usable) x].length;

  HandwritingReader _reader = HandwritingReader.glm;
  HandwritingReader get reader => _reader;

  GlmQuality _quality = GlmQuality.standard;
  GlmQuality get quality => _quality;

  double _uncertainty = 0.5;

  /// How readily the reader marks a word as uncertain (yellow line): 0 is rarely, 1 is often, 0.5 the standard (see
  /// [GlmOcrService.unsureBelow]). It counts for what is read from now on; what was read before keeps its marks.
  double get uncertainty => _uncertainty;

  /// The log probability under which a token makes its word uncertain: -1.5 at 0, -0.5 at 0.5, -0.17 at 1.
  static double limitFor(double uncertainty) => GlmOcrService.unsureBelow * math.pow(3, 1 - 2 * uncertainty.clamp(0.0, 1.0)).toDouble();

  Future<void> setUncertainty(double v) async {
    v = v.clamp(0.0, 1.0);
    if (v == _uncertainty) return;
    _uncertainty = v;
    glm.unsureLimit = limitFor(v);
    await _writeSetting?.call(uncertaintyKey, v.toString());
    notifyListeners();
  }

  /// Whether GLM-OCR keeps to the person's own words (see [GlmWordBias]).
  bool get wordBias => glm.useWordBias;

  Future<void> setWordBias(bool on) async {
    if (on == glm.useWordBias) return;
    glm.useWordBias = on;
    glm.wordsChanged();
    await _writeSetting?.call(wordBiasKey, on ? '1' : '0');
    notifyListeners();
  }

  bool get _usesPaddle => _reader == HandwritingReader.paddle && paddle != null;

  /// The service of the chosen reader.
  ModelFilesService get _current => _usesPaddle ? paddle! : glm;

  /// Chooses the model that reads (kept), and looks at what is on the device for it.
  Future<void> setReader(HandwritingReader r) async {
    if (r == _reader) return;
    _reader = r;
    await _writeSetting?.call(readerKey, r.name);
    await load();
  }

  GlmWeights get weights => glm.weights;

  GlmWeights _recommended = GlmWeights.platformDefault;

  /// The vision network that suits this device (see [GlmWeights.deviceDefault]): used while nobody chose, and marked in the settings.
  GlmWeights get recommendedWeights => _recommended;

  /// Switches the vision network; the new file is fetched with the install button (the other two files stay).
  Future<void> setWeights(GlmWeights w) async {
    if (w == glm.weights) return;
    await _writeSetting?.call(weightsKey, w.name);
    await glm.useWeights(w);
    notifyListeners();
  }

  Future<void> setQuality(GlmQuality q) async {
    if (q == _quality) return;
    _quality = q;
    await _writeSetting?.call(qualityKey, q.name);
    notifyListeners();
  }

  @override
  HandwritingStatus get status => _current.status;
  bool get installed => status == HandwritingStatus.installed;
  @override
  double get progress => _current.progress;
  @override
  String? get error => _current.error;
  @override
  int get sizeMb => _current.sizeMb;

  @override
  Future<void> load() async {
    final wanted = await _readSetting?.call(readerKey);
    // (nobody, or a reader that is not offered any more, gets GLM-OCR)
    _reader = HandwritingReader.values.where((r) => r.name == wanted).firstOrNull ?? HandwritingReader.glm;
    final w = await _readSetting?.call(weightsKey);
    _recommended = await GlmWeights.deviceDefault(prefersFp16: _prefersFp16);
    await glm.useWeights(GlmWeights.values.where((v) => v.name == w).firstOrNull ?? await _unchosenWeights());
    final q = await _readSetting?.call(qualityKey);
    _quality = GlmQuality.values.where((v) => v.name == q).firstOrNull ?? GlmQuality.standard;
    _uncertainty = (double.tryParse(await _readSetting?.call(uncertaintyKey) ?? '') ?? 0.5).clamp(0.0, 1.0);
    glm.unsureLimit = limitFor(_uncertainty);
    glm.useWordBias = await _readSetting?.call(wordBiasKey) == '1';
    await _current.load();
    notifyListeners();
  }

  /// The vision network while nobody chose: the one recommended for this device, unless only another one is downloaded (someone who
  /// installed the reader before the recommendation changed, or before a graphics card runtime was picked, keeps reading without a
  /// new download; the settings offer the recommended one).
  Future<GlmWeights> _unchosenWeights() async {
    if (await glm.hasFilesOf(_recommended)) return _recommended;
    for (final w in GlmWeights.values) {
      if (w != _recommended && await glm.hasFilesOf(w)) return w;
    }
    return _recommended;
  }

  @override
  Future<void> install() => _current.install();

  @override
  Future<void> remove() => _current.remove();

  /// The text written by [strokes]: lines top to bottom. Throws if the model is not installed or cannot run on this device.
  @override
  Future<String> recognize(List<DrawingStroke> strokes) async => (await recognizeScored(strokes)).text;

  /// `paddle`, or what [GlmOcrService.readerTag] says (the personal adapter is part of it).
  @override
  Future<String> readerTag() async => _usesPaddle ? 'paddle' : glm.readerTag();

  @override
  Future<({String text, List<String> unsure})> recognizeScored(List<DrawingStroke> strokes) async {
    if (!installed) throw StateError('The handwriting model is not installed.');
    final lines = groupIntoLines([for (final s in strokes) if (s.color.a > 0.9 && Brushes.writes(s.brush)) s]); // not the highlighter
    if (lines.isEmpty) return (text: '', unsure: const <String>[]);
    if (_usesPaddle) {
      return (
        text: (await paddle!.readLines([
          for (final line in lines) [for (final chunk in line) ...chunk.strokes],
        ])).join('\n'),
        unsure: const <String>[],
      );
    }
    final read = await glm.readChunkedLinesScored(lines, quality: _quality);
    return (text: read.lines.join('\n'), unsure: read.unsure);
  }
}
