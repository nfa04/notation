part of 'assistant_chat.dart';

/// Taking in what was said elsewhere (the card beside a selection).
extension AssistantAdopt on AssistantChat {
  /// Appends a finished question and its answer to the conversation, with [quote] beside the question, and keeps it. [drew] are the
  /// notes the answer rests on. False (and nothing done) while an answer is being written.
  bool adopt({required String question, required String answer, SelectionReading? quote, Set<String>? drew}) {
    if (_busy || question.trim().isEmpty || answer.trim().isEmpty) return false;
    messages
      ..add(ChatMessage(true, question.trim())..quote = quote)
      ..add(ChatMessage(false, answer.trim())..drew = drew);
    _keepChat();
    _notify();
    return true;
  }
}
