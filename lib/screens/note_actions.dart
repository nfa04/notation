import 'package:flutter/material.dart' hide Text;

import '../data/card_repository.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/note_file_service.dart';
import '../data/note_repository.dart';
import '../data/tag_repository.dart';
import '../export/note_publisher.dart' show NotePublisher;
import '../extensions/extension_service.dart' show ExtensionService;
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../navigation/navigation_requests.dart';
import '../reminders/reminder.dart';
import '../reminders/reminder_service.dart';
import '../review/study_planner.dart';
import '../speech/speech_to_text.dart';
import '../style/platform_dialog.dart';
import '../templates/templates.dart';
import '../util/user_message.dart';
import '../widgets/note_properties_strip.dart';
import 'bulk_note_actions.dart';
import 'folder_picker.dart';
import 'note_file_actions.dart';
import 'publish_dialog.dart';
import 'reminders_screen.dart';
import '../app/app_services.dart';
import 'study_now.dart';
import 'study_session_screen.dart' show OpenNoteAt;
import 'tag_dialogs.dart';
import 'template_picker.dart';
import 'transcript_import.dart';

/// What can be done with a note from a list of notes.
enum NoteAction { open, star, select, rename, move, tags, property, remind, study, template, file, publish, transcript, coach, trash }

/// The one menu of a note, the same wherever notes are listed (the card of the dashboard, a row of a folder, a right click or a long press
/// on either): the same entries, the same words, in the same order, each present when the service behind it is. A screen builds one of
/// these with what it has and the way it reloads itself, and asks it for the [items] of a note, for [showAt] a place (a right click or a
/// long press) or for a [button] (the ⋮).
class NoteActions {
  final NoteRepository repository;
  final ValueChanged<String> onOpenNote;

  /// Called after something changed that the list shows (a title, a place, a tag, the trash): the screen reloads.
  final VoidCallback onChanged;

  /// Selecting several notes starts from one: null leaves "Select" out (a place where notes cannot be selected).
  final ValueChanged<String>? onSelect;
  final TagRepository? tags;
  final ReminderService? reminders;
  final TemplateService? templates;
  final NoteFileService? noteFiles;
  final NotePublisher? publisher;
  final StudyPlanner? planner;
  final CardRepository? cards;
  final OpenNoteAt? onOpenNoteAt;

  /// Whether "Coach me through it" is offered (the tool is on).
  final bool Function()? coach;
  final ExtensionService? extensions;
  final SpeechToText? speech;

  /// The folders when the screen has them at hand (else they are read when "Move to..." is chosen).
  final List<FolderEntry> Function()? folders;

  const NoteActions({
    required this.repository,
    required this.onOpenNote,
    required this.onChanged,
    this.onSelect,
    this.tags,
    this.reminders,
    this.templates,
    this.noteFiles,
    this.publisher,
    this.planner,
    this.cards,
    this.onOpenNoteAt,
    this.coach,
    this.extensions,
    this.speech,
    this.folders,
  });

  /// The actions the menu of [n] holds, in order.
  List<NoteAction> actionsOf(NoteSummary n) => [
        NoteAction.open,
        NoteAction.star,
        if (onSelect != null) NoteAction.select,
        if (!n.locked) NoteAction.rename,
        NoteAction.move,
        if (tags != null) NoteAction.tags,
        if (!n.locked) NoteAction.property,
        if (reminders != null) NoteAction.remind,
        if (planner != null && !n.locked) NoteAction.study,
        if ((coach?.call() ?? false) && onOpenNoteAt != null && !n.locked) NoteAction.coach,
        if (templates != null && !n.locked) NoteAction.template,
        if (noteFiles != null && !n.locked) NoteAction.file,
        if (publisher != null && !n.locked) NoteAction.publish,
        if (!n.locked) NoteAction.transcript,
        NoteAction.trash,
      ];

  /// The keys the entries had before there was one menu (tests and screens look for them).
  static const _keyPrefix = {NoteAction.property: 'property-menu', NoteAction.remind: 'remind-menu', NoteAction.tags: 'tags-menu', NoteAction.study: 'study-now-menu', NoteAction.publish: 'publish-menu'};

  /// The words of an action in the menu (also its key, `note-action-<name>-<id>`, for tests).
  static String labelOf(NoteAction a, NoteSummary n, {bool narrow = false}) => tr(switch (a) {
        NoteAction.open => 'Open',
        NoteAction.star => n.favorite ? 'Remove from favourites' : 'Add to favourites',
        NoteAction.select => 'Select',
        NoteAction.rename => 'Rename',
        NoteAction.move => 'Move to...',
        NoteAction.tags => 'Tags...',
        NoteAction.property => 'Add property...',
        NoteAction.remind => 'Remind me...',
        NoteAction.study => 'Study now',
        NoteAction.coach => 'Coach me through it',
        NoteAction.template => 'Save as a template...',
        NoteAction.file => 'Save as a file...',
        NoteAction.publish => 'Publish...',
        NoteAction.transcript => 'Add a transcript...',
        NoteAction.trash => narrow ? 'Move to trash' : 'Delete',
      });

  /// [narrow]: a phone, where the note goes to the trash and the menu says so.
  List<PopupMenuEntry<NoteAction>> items(NoteSummary n, {bool narrow = false}) => [
        for (final a in actionsOf(n)) PopupMenuItem(key: ValueKey('${_keyPrefix[a] ?? 'note-action-${a.name}'}-${n.id}'), value: a, child: Text.verbatim(labelOf(a, n, narrow: narrow))),
      ];

  /// The ⋮ button of a note.
  Widget button(NoteSummary n, {Key? key, double iconSize = 18, Color? color}) => Builder(
        builder: (context) => PopupMenuButton<NoteAction>(
          key: key ?? ValueKey('note-actions-${n.id}'),
          tooltip: tr('Note actions'),
          padding: EdgeInsets.zero,
          iconSize: iconSize,
          iconColor: color,
          onSelected: (a) => run(context, a, n),
          itemBuilder: (_) => items(n, narrow: MediaQuery.sizeOf(context).width < 600),
        ),
      );

  /// The menu at a place on screen: where a right click or a long press landed.
  Future<void> showAt(BuildContext context, NoteSummary n, Offset global, {AnimationStyle? popUpAnimationStyle, Color? shadowColor}) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final choice = await showMenu<NoteAction>(
      context: context,
      position: RelativeRect.fromRect(global & const Size(1, 1), Offset.zero & overlay.size),
      items: items(n, narrow: MediaQuery.sizeOf(context).width < 600),
      popUpAnimationStyle: popUpAnimationStyle,
      shadowColor: shadowColor,
    );
    if (choice != null && context.mounted) await run(context, choice, n);
  }

  /// Does [a] to [n].
  Future<void> run(BuildContext context, NoteAction a, NoteSummary n) async {
    switch (a) {
      case NoteAction.open:
        onOpenNote(n.id);
      case NoteAction.star:
        await repository.setFavorite(n.id, !n.favorite);
        onChanged();
      case NoteAction.select:
        onSelect?.call(n.id);
      case NoteAction.rename:
        final title = await _askTitle(context, n);
        if (title != null) {
          await repository.renameNote(n.id, title);
          onChanged();
        }
      case NoteAction.move:
        final known = folders?.call() ?? await repository.listFolders();
        if (!context.mounted) return;
        final target = await pickFolder(context, folders: known, title: tr('Move "{name}" to', {'name': n.shownTitle}), current: n.folderId);
        if (target != null) {
          try {
            await repository.moveNote(n.id, target.$1);
          } catch (e) {
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(userMessage(e))));
          }
          onChanged();
        }
      case NoteAction.tags:
        await editNoteTags(context, tags!, n.id, title: n.shownTitle);
        onChanged();
      case NoteAction.property:
        await editNoteProperty(context, repository, n.id);
        onChanged();
      case NoteAction.remind:
        await showRemindDialog(context, reminders!, kind: ReminderKind.note, refId: n.id, title: n.shownTitle);
      case NoteAction.study:
        await openStudyNow(context, planner: planner!, repository: repository, cards: cards, onOpenNoteAt: onOpenNoteAt, noteIds: [n.id]);
      case NoteAction.coach:
        AppScope.of(context).navigation.go(AtCoach(n.id));
        onOpenNoteAt!(n.id, null);
      case NoteAction.template:
        await saveNoteAsTemplate(context, templates!, n.id, n.title);
      case NoteAction.file:
        await saveNoteAsFile(context, noteFiles!, n.id, n.title);
      case NoteAction.publish:
        await showPublishDialog(context, publisher!, n.id, n.title);
      case NoteAction.transcript:
        await showTranscriptImport(context, repository: repository, onOpenNote: onOpenNote, sources: extensions?.transcriptChoices ?? const [], speech: speech, addToNoteId: n.id);
        onChanged();
      case NoteAction.trash:
        await trashNotes(context, repository, [n.id], onRestored: onChanged);
        onChanged();
    }
  }

  Future<String?> _askTitle(BuildContext context, NoteSummary n) => showDialog<String>(
        context: context,
        builder: (_) => _NoteTitleDialog(initial: n.title),
      );
}

class _NoteTitleDialog extends StatefulWidget {
  final String initial;
  const _NoteTitleDialog({required this.initial});

  @override
  State<_NoteTitleDialog> createState() => _NoteTitleDialogState();
}

class _NoteTitleDialogState extends State<_NoteTitleDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: Text.verbatim(tr('Rename')),
        content: TextField(key: const ValueKey('note-rename-field'), controller: _controller, autofocus: true, onSubmitted: (v) => Navigator.pop(context, v.trim())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text.verbatim(tr('Cancel'))),
          FilledButton(key: const ValueKey('note-rename-ok'), onPressed: () => Navigator.pop(context, _controller.text.trim()), child: Text.verbatim(tr('Rename'))),
        ],
      );
}
