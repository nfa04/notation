import 'dart:async';

import 'package:flutter/foundation.dart';

import 'ai_prompt.dart';

/// Lets the person who asked stop a request that is taking long.
class AiCancel {
  final AiCancel? _parent;
  AiCancel([this._parent]);

  bool _cancelled = false;
  bool get cancelled => _cancelled || (_parent?.cancelled ?? false);
  void cancel() => _cancelled = true;

  /// Set by the provider when the answer stopped because it reached the most it may write (not because it was finished): the
  /// person can then ask for the rest.
  bool cutOff = false;
}

/// A provider that can answer several requests at the same time, as many as the person allowed (1: one after the other).
abstract class ParallelRequests {
  int get parallelRequests;
}

/// How many requests may be open at once with [provider] (1 when it does not say, as for a model on the device).
int parallelOf(Object? provider) => provider is ParallelRequests ? provider.parallelRequests.clamp(1, 64) : 1;

/// A limit on how many requests of one long job are open at once, shared by the parts of that job that each fan out on their own (the
/// notes of a graph, and the windows of each note): however they are spread, no more than [width] run.
class AiPool {
  final int width;
  int _busy = 0;
  final List<Completer<void>> _waiting = [];

  AiPool(int width) : width = width < 1 ? 1 : width;

  /// A pool as wide as [provider] allows.
  factory AiPool.of(Object? provider) => AiPool(parallelOf(provider));

  Future<T> run<T>(Future<T> Function() job) async {
    if (_busy >= width) {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future; // (the slot is handed over, [_busy] stays)
    } else {
      _busy++;
    }
    try {
      return await job();
    } finally {
      if (_waiting.isNotEmpty) {
        _waiting.removeAt(0).complete();
      } else {
        _busy--;
      }
    }
  }
}

/// Runs [run] for every item of [items], [width] at a time, and gives the results in the order of the items. Nothing new is started
/// once [cancel] is cancelled (those results are null). When one fails, nothing new is started, the ones under way finish, and the first
/// error is thrown.
Future<List<R?>> runParallel<T, R>(List<T> items, int width, Future<R> Function(T item, int index) run, {AiCancel? cancel}) async {
  final out = List<R?>.filled(items.length, null);
  var next = 0;
  Object? failure;
  StackTrace? trace;
  Future<void> worker() async {
    while (failure == null && !(cancel?.cancelled ?? false)) {
      final i = next++;
      if (i >= items.length) return;
      try {
        out[i] = await run(items[i], i);
      } catch (e, t) {
        failure ??= e;
        trace ??= t;
      }
    }
  }

  await Future.wait([for (var k = 0; k < (width < 1 ? 1 : width).clamp(1, items.isEmpty ? 1 : items.length); k++) worker()]);
  if (failure != null) Error.throwWithStackTrace(failure!, trace!);
  return out;
}

/// Why a provider cannot be used right now.
enum ProviderState {
  /// Ready to answer.
  ready,

  /// Would work after a download (a model on the device).
  needsDownload,

  /// Being downloaded.
  downloading,

  /// Will not work here (too little memory, no key, ...); see [TextModelProvider.reason].
  unavailable,
}

/// Something that answers a prompt with text: a model on the device now, a
/// cloud service later. Everything that asks (summaries, and what else may
/// come) goes through this, and builds its prompt as an [AiPrompt], so a new
/// provider needs nothing else.
abstract class TextModelProvider implements Listenable {
  /// Stable name, stored in the settings.
  String get id;

  /// What the person sees ("On this device").
  String get label;

  /// One sentence for the settings.
  String get description;

  ProviderState get state;

  /// For [ProviderState.unavailable]: why, in words.
  String? get reason;

  /// Makes the provider ready (downloads a model); a no-op where nothing is needed.
  Future<void> prepare();

  /// The answer to [prompt]. [onPartial] gets the text so far as it grows; once
  /// [cancel] is cancelled the answer so far is returned. Throws if the
  /// provider cannot answer.
  Future<String> complete(
    AiPrompt prompt, {
    int maxTokens = 256,
    void Function(String partial)? onPartial,
    AiCancel? cancel,
  });
}


/// A provider whose service takes tools (functions) with the request and answers with calls to them, so that no model has to write
/// a call as text.
abstract class ToolCalling {
  /// The answer to [prompt] when the model may call [tools]. Throws [ToolsNotSupported] when this service or model cannot.
  Future<AiToolReply> completeWithTools(
    AiPrompt prompt,
    List<AiToolSpec> tools, {
    int maxTokens = 256,
    void Function(String partial)? onPartial,
    AiCancel? cancel,
  });
}

/// A provider that may send what it is given to a service somewhere else (not on this device, not on this computer).
abstract class OffDevice {
  /// True when the text leaves the device (a cloud service); false for a model on the device or a server on this computer.
  bool get sendsOffDevice;

  /// Who gets it, for the person to read ("api.openai.com").
  String get destination;
}

/// The service does not take tools (many models of a server of your own do not).
class ToolsNotSupported implements Exception {
  final String message;
  ToolsNotSupported(this.message);
  @override
  String toString() => message;
}

/// A provider that may understand pictures alongside text.
abstract class VisionCapable {
  bool get supportsImages;
}

/// The service or chosen model refused the pictures (a text-only model behind an OpenAI-compatible server).
class ImagesNotSupported implements Exception {
  final String message;
  ImagesNotSupported(this.message);
  @override
  String toString() => message;
}

/// A provider that can say how much text it is sensible to hand it at once
/// (in characters): a small model on a phone reads a few pages, a cloud model
/// a whole book.
abstract class ContextSized {
  int get contextChars;
}

/// One choice in a provider that offers several models.
class ModelOption {
  final String id;
  final String label;

  /// Size and the like, for the list.
  final String detail;
  final bool installed;

  /// False when this device cannot run it; [reason] says why.
  final bool supported;
  final String? reason;

  /// A model too small to give good answers: the list shows it only when asked (or when it is the one in use).
  final bool extraSmall;

  const ModelOption({
    required this.id,
    required this.label,
    required this.detail,
    required this.installed,
    required this.supported,
    this.reason,
    this.extraSmall = false,
  });
}

/// A provider with a choice of models (different sizes of the same kind).
abstract class SelectableModels {
  List<ModelOption> get modelOptions;
  String get selectedModelId;
  Future<void> selectModel(String id);

  /// The model that suits this device (marked in the settings); null: no advice.
  String? get recommendedModelId;
}
