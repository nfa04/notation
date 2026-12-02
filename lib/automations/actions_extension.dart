import 'package:flutter/foundation.dart';

import '../ai/ai_service.dart';
import '../citations/citation_repository.dart';
import '../data/card_repository.dart';
import '../data/note_repository.dart';
import '../data/tag_repository.dart';
import '../events/event_bus.dart';
import '../extensions/extension_doors.dart' show FieldType;
import '../extensions/extension_service.dart';
import '../extensions/extension_host.dart';
import '../extensions/more_api.dart';
import '../extensions/shared_api.dart';
import '../l10n/language.dart';
import 'automation.dart';
import 'automation_hub.dart';

/// What the extensions do in the automations: the action of an extension that a rule runs, and the reactions of the extensions that ask
/// to hear about an event (and the capture handlers of a page that was kept).
class ExtensionActions {
  final AutomationHub _hub;
  ExtensionActions(this._hub);

  AutomationApi _api(ExtensionService svc, String? noteId, String? title) =>
      AutomationApi(svc, _hub.notes, noteId, title, tags: _hub.tags, cards: _hub.cards, ai: _hub.ai, citations: _hub.citations?.repository);

  /// The action of an extension that a rule runs.
  Future<String> runAction(Automation a, String? noteId, String title, AutomationEvent? event, Map<String, Object?> data) async {
    final svc = _hub.extensions;
    if (svc == null) return tr('Extensions are not available here');
    final parts = (a.params['extension'] ?? '').split('/');
    final ext = parts.length == 2 ? svc.byId(parts[0]) : null;
    final def = ext?.manifest.actions.where((x) => x.id == parts[1]).firstOrNull;
    if (ext == null || def == null) return tr('The extension action is not installed any more');
    if (!ext.enabled) return tr('The extension is switched off (see Settings)');
    final params = <String, Object?>{
      for (final f in def.fields)
        f.id: () {
          final raw = a.params['p.${f.id}'];
          if (raw == null) return f.initial;
          return switch (f.type) {
            FieldType.number => num.tryParse(raw) ?? f.initial,
            FieldType.boolean => raw == 'true',
            _ => raw,
          };
        }(),
    };
    return svc.runAction(ext, def, params: params, event: {'event': event?.name, 'note': {'id': noteId, 'title': title}, if (data.isNotEmpty) 'data': {...data}..remove('found')..remove('todo')}, api: _api(svc, noteId, title));
  }

  /// The extensions that ask in their manifest to hear about an event (`on`) and the capture handlers for a page that was kept run for
  /// it, without a rule of the person's; a failure of one of them is its own business and holds up nothing.
  Future<void> react(AppEvent e) async {
    final svc = _hub.extensions;
    if (svc == null || e.type.startsWith('ext:')) return; // (an extension's own events are for rules: no loops)
    try {
      final data = {...e.data}..remove('found')..remove('todo');
      final context = {'event': e.type, 'note': {'id': e.noteId, 'title': e.title}, if (data.isNotEmpty) 'data': data};
      for (final r in svc.reactingTo(e.type)) {
        if (!svc.allowReaction(r.extension.id)) continue;
        await svc.runAction(r.extension, r.action, event: context, api: _api(svc, e.noteId, e.title));
      }
      final url = e.data['url'];
      if (e.type == AutomationEvent.captureReceived.name && url is String && e.noteId != null) {
        final host = Uri.tryParse(url)?.host ?? '';
        for (final h in svc.captureFor(host)) {
          if (!svc.allowReaction(h.extension.id)) continue;
          final text = await _hub.notes.text.noteText(e.noteId!, limit: 20000);
          await svc.runCapture(h.extension, h.handler, {'url': url, 'site': host, 'title': e.title, 'text': text, 'note': context['note']}, _api(svc, e.noteId, e.title));
        }
      }
    } catch (err) {
      debugPrint('[extensions] reaction to ${e.type}: $err');
    }
  }
}

/// What an extension can do in an automation: read the note the event is about, and add tasks.
class AutomationApi extends SharedExtensionApi with MoreApi {
  final NoteRepository _notes;
  final String? _noteId;
  final String? _title;
  final TagRepository? tags;
  final CardRepository? cards;
  final AiService? ai;
  final CitationRepository? citations;

  AutomationApi(super.service, this._notes, this._noteId, this._title, {this.tags, this.cards, this.ai, this.citations});

  @override
  NoteRepository? get moreNotes => _notes;
  @override
  TagRepository? get moreTags => tags;
  @override
  CardRepository? get moreCards => cards;
  @override
  AiService? get moreAi => ai;
  @override
  CitationRepository? get moreCitations => citations;
  @override
  String? get moreNoteId => _noteId;

  @override
  Future<Map<String, Object?>> note() async {
    final id = _noteId;
    if (id == null) throw ExtensionError('There is no note here.');
    return {'id': id, 'title': _title ?? '', 'text': await _notes.text.noteText(id, limit: 20000)};
  }
}
