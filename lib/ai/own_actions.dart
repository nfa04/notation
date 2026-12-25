import 'dart:convert';

/// An action of the person's own on a selection: a name and what the model is asked to do with the selected passage.
class OwnAction {
  final String id, name, prompt;
  const OwnAction({required this.id, required this.name, required this.prompt});

  static String encode(List<OwnAction> actions) => jsonEncode([for (final a in actions) {'id': a.id, 'name': a.name, 'prompt': a.prompt}]);

  static List<OwnAction> decode(String? source) {
    if (source == null) return const [];
    try {
      return [
        for (final m in (jsonDecode(source) as List).whereType<Map>())
          if (m['id'] is String && m['name'] is String && m['prompt'] is String && (m['name'] as String).trim().isNotEmpty && (m['prompt'] as String).trim().isNotEmpty)
            OwnAction(id: m['id'] as String, name: m['name'] as String, prompt: m['prompt'] as String),
      ];
    } catch (_) {
      return const [];
    }
  }
}
