import '../../ai/ai_prompt.dart';
import '../../ai/ai_service.dart';
import '../../ai/ai_switch.dart';
import '../../ai/ai_texts.dart';
import '../../ai/note_knowledge.dart';
import '../../ai/openai_provider.dart';
import '../../automations/note_sorter.dart';
import '../../data/app_secure_storage.dart';
import '../../graph/graph_service.dart';
import '../../llm/embedding_service.dart';
import '../../llm/llm_service.dart';
import '../../llm/onnx_chat_provider.dart';
import '../../sync/caldav_service.dart';
import '../../data/settings_repository.dart';
import '../../data/note_repository.dart';
import '../../citations/citation_service.dart';

/// The AI switch, the text models and the assistant, and what is made of all notes: the passages and the graph.
class AiModule {
  final AiSwitch aiSwitch;
  final EmbeddingService embeddings;
  final OnnxChatProvider summaryModel;
  final OpenAiProvider cloudModel;
  final LlmService llm;
  final AiService ai;
  final GraphService graphs;
  final NoteKnowledge knowledge;

  AiModule._(this.aiSwitch, this.embeddings, this.summaryModel, this.cloudModel, this.llm, this.ai, this.graphs, this.knowledge);

  factory AiModule({required SettingsRepository settings, required NoteRepository repository, required CitationService citations}) {
    final embeddings = EmbeddingService(settings: settings);
    final summaryModel = OnnxChatProvider(settings: settings);
    final aiSwitch = AiSwitch(settings);
    final llm = LlmService(
      fallbackTitle: (input) async {
        if (!aiSwitch.enabled || !summaryModel.installed) return null;
        return summaryModel.complete(
          AiPrompt(system: AiTexts.taskTitle.fill(), user: input, exact: true),
          maxTokens: 24,
        );
      },
    );
    final cloudModel = OpenAiProvider(settings: settings, secret: const KeystoreSecretStore(appSecureStorage, 'ai_openai_key'), secretFor: (id) => KeystoreSecretStore(appSecureStorage, 'ai_openai_key_$id'));
    final ai = AiService(settings: settings, providers: [summaryModel, cloudModel]);
    // turning AI off also lets go of the models in memory
    aiSwitch.addListener(() {
      if (!aiSwitch.enabled) {
        llm.unload();
        summaryModel.unload();
        embeddings.unload();
      }
    });
    final graphs = GraphService(
      repository,
      ai: ai,
      enabled: () => aiSwitch.enabled,
      embedder: embeddings,
      embedderReady: () => aiSwitch.enabled && embeddings.installed,
      joinByCitations: () => citations.enabled(),
      isSource: (key) => citations.has(key),
    );
    final knowledge = NoteKnowledge(
      repository,
      embeddings,
      NoteSorter(repository, embeddings, ready: () => aiSwitch.enabled && embeddings.installed),
      ready: () => aiSwitch.enabled && embeddings.installed,
      citations: citations,
    );
    return AiModule._(aiSwitch, embeddings, summaryModel, cloudModel, llm, ai, graphs, knowledge);
  }
}
