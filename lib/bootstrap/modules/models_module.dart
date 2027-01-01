import '../../images/subject_service.dart';
import '../../ink/handwriting_service.dart';
import '../../ink/ink_recognizer.dart' show HandwritingStatus;
import '../../ink/math_service.dart';
import '../../llm/embedding_service.dart';
import '../../llm/llm_service.dart';
import '../../llm/model_memory.dart';
import '../../llm/model_registry.dart';
import '../../llm/onnx_chat_provider.dart';
import '../../speech/speech_to_text.dart';

/// The models that are downloaded: the memory they share and the list of what is on the device.
class ModelsModule {
  final ModelMemoryCoordinator memory;
  final ModelRegistry models;

  ModelsModule._(this.memory, this.models);

  factory ModelsModule({required SpeechToText speech, required MathService math, required HandwritingService handwriting, required SubjectService subject, required LlmService llm, required OnnxChatProvider summaryModel, required EmbeddingService embeddings}) {
    // the models that load and let go of themselves share one budget of memory (the others open per use and are not counted: the
    // formula reader of Pix2Text, PaddleOCR and PaddleOCR-VL)
    final memory = ModelMemoryCoordinator();
    summaryModel.joinMemory(memory, 'chat model');
    llm.joinMemory(memory, 'title model');
    embeddings.joinMemory(memory, 'sentence model');
    speech.joinMemory(memory, 'speech model');
    math.joinMemory(memory, 'formula model');
    handwriting.glm.joinMemory(memory, 'handwriting model');
    subject.joinMemory(memory, 'subject model');
    final models = ModelRegistry(
      memory: memory,
      entries: [
        ModelEntry(id: 'chat', displayName: 'chat model', isInstalled: () => summaryModel.installed, diskBytes: () => summaryModel.sizeMb * 1024 * 1024, estimatedMemoryBytes: () => (summaryModel.sizeMb * summaryModel.memoryFactor * 1024 * 1024).round(), unload: summaryModel.unload),
        ModelEntry(id: 'title', displayName: 'title model', isInstalled: () => llm.installed, diskBytes: () => llm.sizeMb * 1024 * 1024, estimatedMemoryBytes: () => (llm.sizeMb * llm.memoryFactor * 1024 * 1024).round(), unload: llm.unload),
        ModelEntry(id: 'embeddings', displayName: 'sentence model', isInstalled: () => embeddings.installed, diskBytes: () => embeddings.sizeMb * 1024 * 1024, estimatedMemoryBytes: () => (embeddings.sizeMb * embeddings.memoryFactor * 1024 * 1024).round(), unload: embeddings.unload),
        ModelEntry(id: 'speech', displayName: 'speech model', isInstalled: () => speech.installed, diskBytes: () => speech.sizeMb * 1024 * 1024, estimatedMemoryBytes: () => (speech.sizeMb * speech.memoryFactor * 1024 * 1024).round(), unload: speech.unload),
        ModelEntry(id: 'math', displayName: 'formula model', isInstalled: () => math.status == HandwritingStatus.installed, diskBytes: () => math.sizeMb * 1024 * 1024, estimatedMemoryBytes: () => (math.sizeMb * math.memoryFactor * 1024 * 1024).round(), unload: math.unload),
        ModelEntry(id: 'handwriting', displayName: 'handwriting model', isInstalled: () => handwriting.glm.installed, diskBytes: () => handwriting.glm.sizeMb * 1024 * 1024, estimatedMemoryBytes: () => (handwriting.glm.sizeMb * handwriting.glm.memoryFactor * 1024 * 1024).round(), unload: handwriting.glm.unload),
        ModelEntry(id: 'subject', displayName: 'subject model', isInstalled: () => subject.installed, diskBytes: () => subject.sizeMb * 1024 * 1024, estimatedMemoryBytes: () => (subject.sizeMb * subject.memoryFactor * 1024 * 1024).round(), unload: subject.unload),
      ],
    );
    return ModelsModule._(memory, models);
  }
}
