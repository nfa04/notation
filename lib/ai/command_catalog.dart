import '../extensions/extension_manifest.dart';

/// Canonical risk level for a capability exposed via the AI agent, extensions runtime, or MCP server.
enum CommandRisk { read, write, destructive }

/// One capability entry uniting its AI Agent tool name, extension API call & permission, and MCP tool name.
class CommandSpec {
  final String id;
  final CommandRisk risk;
  final String? agentTool;
  final String? mcpTool;
  final String? extensionCall;
  final ExtensionPermission? extensionPermission;

  const CommandSpec({
    required this.id,
    required this.risk,
    this.agentTool,
    this.mcpTool,
    this.extensionCall,
    this.extensionPermission,
  });
}

/// Single catalog mapping Notation's note/study/calendar/task commands across Agent Mode, extensions, and MCP.
class CommandCatalog {
  const CommandCatalog._();

  static const List<CommandSpec> all = [
    // ---- Read: notes, PDF, layout, ink, citations, study ----
    CommandSpec(id: 'work.check', risk: CommandRisk.read, agentTool: 'work.check'),
    CommandSpec(id: 'note.get', risk: CommandRisk.read, agentTool: 'note.get', extensionCall: 'note.get', extensionPermission: ExtensionPermission.noteRead),
    CommandSpec(id: 'note.inspect', risk: CommandRisk.read, agentTool: 'note.inspect', mcpTool: 'inspect_note_formatting', extensionCall: 'note.inspect', extensionPermission: ExtensionPermission.noteRead),
    CommandSpec(id: 'pdf.read', risk: CommandRisk.read, agentTool: 'pdf.read', mcpTool: 'read_pdf', extensionCall: 'pdf.read', extensionPermission: ExtensionPermission.noteRead),
    CommandSpec(id: 'pdf.search', risk: CommandRisk.read, agentTool: 'pdf.search', mcpTool: 'search_pdf', extensionCall: 'pdf.search', extensionPermission: ExtensionPermission.noteRead),
    CommandSpec(id: 'pages.list', risk: CommandRisk.read, agentTool: 'pages.list', mcpTool: 'list_pages', extensionCall: 'pages.list', extensionPermission: ExtensionPermission.noteRead),
    CommandSpec(id: 'textBoxes.list', risk: CommandRisk.read, agentTool: 'textBoxes.list', mcpTool: 'list_text_boxes', extensionCall: 'textBoxes.list', extensionPermission: ExtensionPermission.noteRead),
    CommandSpec(id: 'images.list', risk: CommandRisk.read, agentTool: 'images.list', mcpTool: 'list_images', extensionCall: 'images.list', extensionPermission: ExtensionPermission.noteRead),
    CommandSpec(id: 'ink.read', risk: CommandRisk.read, mcpTool: 'read_handwriting', extensionCall: 'ink.read', extensionPermission: ExtensionPermission.noteRead),
    CommandSpec(id: 'ink.strokes', risk: CommandRisk.read, extensionCall: 'ink.strokes', extensionPermission: ExtensionPermission.noteRead),
    CommandSpec(id: 'notes.list', risk: CommandRisk.read, agentTool: 'notes.list', mcpTool: 'list_notes', extensionCall: 'notes.list', extensionPermission: ExtensionPermission.notesReadAll),
    CommandSpec(id: 'notes.search', risk: CommandRisk.read, agentTool: 'notes.search', mcpTool: 'search_notes', extensionCall: 'notes.search', extensionPermission: ExtensionPermission.notesReadAll),
    CommandSpec(id: 'notes.read', risk: CommandRisk.read, agentTool: 'notes.read', mcpTool: 'read_note', extensionCall: 'notes.read', extensionPermission: ExtensionPermission.notesReadAll),
    CommandSpec(id: 'notes.concept', risk: CommandRisk.read, agentTool: 'notes.concept', mcpTool: 'get_concept', extensionPermission: ExtensionPermission.notesReadAll),
    CommandSpec(id: 'notes.origins', risk: CommandRisk.read, mcpTool: 'list_text_origins', extensionCall: 'notes.origins', extensionPermission: ExtensionPermission.notesReadAll),
    CommandSpec(id: 'notes.citedPlaces', risk: CommandRisk.read, mcpTool: 'list_cited_places', extensionCall: 'notes.citedPlaces', extensionPermission: ExtensionPermission.notesReadAll),
    CommandSpec(id: 'notes.links', risk: CommandRisk.read, extensionCall: 'notes.links', extensionPermission: ExtensionPermission.notesReadAll),
    CommandSpec(id: 'notes.backlinks', risk: CommandRisk.read, extensionCall: 'notes.backlinks', extensionPermission: ExtensionPermission.notesReadAll),
    CommandSpec(id: 'notes.byTag', risk: CommandRisk.read, extensionCall: 'notes.byTag', extensionPermission: ExtensionPermission.notesReadAll),
    CommandSpec(id: 'notes.listTrash', risk: CommandRisk.read, mcpTool: 'list_trash'),
    CommandSpec(id: 'folders.list', risk: CommandRisk.read, agentTool: 'folders.list', mcpTool: 'list_folders', extensionCall: 'folders.list', extensionPermission: ExtensionPermission.notesReadAll),
    CommandSpec(id: 'tags.list', risk: CommandRisk.read, mcpTool: 'list_tags', extensionCall: 'tags.list', extensionPermission: ExtensionPermission.notesReadAll),
    CommandSpec(id: 'cards.list', risk: CommandRisk.read, extensionCall: 'cards.list', extensionPermission: ExtensionPermission.notesReadAll),
    CommandSpec(id: 'citations.search', risk: CommandRisk.read, extensionCall: 'citations.search', extensionPermission: ExtensionPermission.notesReadAll),
    CommandSpec(id: 'tasks.list', risk: CommandRisk.read, agentTool: 'tasks.list', mcpTool: 'list_tasks', extensionCall: 'tasks.list', extensionPermission: ExtensionPermission.tasksManage),
    CommandSpec(id: 'study.list', risk: CommandRisk.read, agentTool: 'study.list', extensionPermission: ExtensionPermission.tasksManage),
    CommandSpec(id: 'calendar.events', risk: CommandRisk.read, agentTool: 'calendar.events', mcpTool: 'list_calendar_events', extensionCall: 'calendar.events', extensionPermission: ExtensionPermission.calendarManage),
    CommandSpec(id: 'reminders.list', risk: CommandRisk.read, agentTool: 'reminders.list', mcpTool: 'list_reminders', extensionCall: 'reminders.list', extensionPermission: ExtensionPermission.remindersManage),

    // ---- Write: notes, pages, canvas, filing, tasks, calendar, reminders, cards ----
    CommandSpec(id: 'notes.create', risk: CommandRisk.write, agentTool: 'notes.create', mcpTool: 'create_note', extensionCall: 'notes.create', extensionPermission: ExtensionPermission.notesManage),
    CommandSpec(id: 'note.insertText', risk: CommandRisk.write, agentTool: 'note.insertText', mcpTool: 'append_to_note', extensionCall: 'note.insertText', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'note.replaceText', risk: CommandRisk.write, agentTool: 'note.replaceText', mcpTool: 'replace_in_note', extensionCall: 'note.replaceText', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'note.format', risk: CommandRisk.write, agentTool: 'note.format', mcpTool: 'format_note_text', extensionCall: 'note.format', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'note.setTitle', risk: CommandRisk.write, agentTool: 'note.setTitle', mcpTool: 'set_note_title', extensionCall: 'note.setTitle', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'note.resolveChanges', risk: CommandRisk.write, agentTool: 'note.resolveChanges', mcpTool: 'resolve_tracked_changes', extensionCall: 'note.resolveChanges', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'note.arrange', risk: CommandRisk.write, agentTool: 'note.arrange', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'note.moveText', risk: CommandRisk.write, agentTool: 'note.moveText', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'note.undo', risk: CommandRisk.write, agentTool: 'note.undo', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'selection.replace', risk: CommandRisk.write, extensionCall: 'selection.replace', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'note.addTags', risk: CommandRisk.write, agentTool: 'note.addTags', extensionCall: 'note.addTags', extensionPermission: ExtensionPermission.notesManage),
    CommandSpec(id: 'note.moveToFolder', risk: CommandRisk.write, agentTool: 'note.moveToFolder', extensionCall: 'note.moveToFolder', extensionPermission: ExtensionPermission.notesManage),
    CommandSpec(id: 'cards.add', risk: CommandRisk.write, agentTool: 'cards.add', mcpTool: 'add_flashcards', extensionCall: 'cards.add', extensionPermission: ExtensionPermission.cardsAdd),
    CommandSpec(id: 'citations.add', risk: CommandRisk.write, extensionCall: 'citations.add', extensionPermission: ExtensionPermission.notesManage),
    CommandSpec(id: 'pages.add', risk: CommandRisk.write, agentTool: 'pages.add', mcpTool: 'add_page', extensionCall: 'pages.add', extensionPermission: ExtensionPermission.pagesEdit),
    CommandSpec(id: 'pages.move', risk: CommandRisk.write, agentTool: 'pages.move', mcpTool: 'move_page', extensionCall: 'pages.move', extensionPermission: ExtensionPermission.pagesEdit),
    CommandSpec(id: 'pages.setup', risk: CommandRisk.write, agentTool: 'pages.setup', mcpTool: 'set_up_pages', extensionCall: 'pages.setup', extensionPermission: ExtensionPermission.pagesEdit),
    CommandSpec(id: 'textBoxes.add', risk: CommandRisk.write, agentTool: 'textBoxes.add', mcpTool: 'add_text_box', extensionCall: 'textBoxes.add', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'textBoxes.move', risk: CommandRisk.write, agentTool: 'textBoxes.move', mcpTool: 'move_text_box', extensionCall: 'textBoxes.move', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'images.move', risk: CommandRisk.write, agentTool: 'images.move', mcpTool: 'move_image', extensionCall: 'images.move', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'draw.shape', risk: CommandRisk.write, agentTool: 'draw.shape', mcpTool: 'draw_shape', extensionCall: 'draw.shape', extensionPermission: ExtensionPermission.drawPage),
    CommandSpec(id: 'draw.strokes', risk: CommandRisk.write, agentTool: 'draw.strokes', mcpTool: 'draw_strokes', extensionCall: 'draw.strokes', extensionPermission: ExtensionPermission.drawPage),
    CommandSpec(id: 'notes.addText', risk: CommandRisk.write, agentTool: 'notes.addText', extensionPermission: ExtensionPermission.notesManage),
    CommandSpec(id: 'notes.replaceText', risk: CommandRisk.write, agentTool: 'notes.replaceText', extensionPermission: ExtensionPermission.notesManage),
    CommandSpec(id: 'notes.move', risk: CommandRisk.write, agentTool: 'notes.move', mcpTool: 'move_note', extensionCall: 'notes.move', extensionPermission: ExtensionPermission.notesManage),
    CommandSpec(id: 'notes.tag', risk: CommandRisk.write, agentTool: 'notes.tag', mcpTool: 'set_note_tags', extensionCall: 'notes.tag', extensionPermission: ExtensionPermission.notesManage),
    CommandSpec(id: 'notes.favorite', risk: CommandRisk.write, agentTool: 'notes.favorite', mcpTool: 'set_note_favorite', extensionCall: 'notes.favorite', extensionPermission: ExtensionPermission.notesManage),
    CommandSpec(id: 'notes.trash', risk: CommandRisk.write, agentTool: 'notes.trash', mcpTool: 'trash_note', extensionCall: 'notes.trash', extensionPermission: ExtensionPermission.notesDelete),
    CommandSpec(id: 'notes.restore', risk: CommandRisk.write, agentTool: 'notes.restore', mcpTool: 'restore_note', extensionCall: 'notes.restore', extensionPermission: ExtensionPermission.notesDelete),
    CommandSpec(id: 'notes.export', risk: CommandRisk.write, mcpTool: 'export_note'),
    CommandSpec(id: 'folders.create', risk: CommandRisk.write, agentTool: 'folders.create', mcpTool: 'create_folder', extensionCall: 'folders.create', extensionPermission: ExtensionPermission.notesManage),
    CommandSpec(id: 'folders.rename', risk: CommandRisk.write, agentTool: 'folders.rename', mcpTool: 'rename_folder', extensionCall: 'folders.rename', extensionPermission: ExtensionPermission.notesManage),
    CommandSpec(id: 'folders.move', risk: CommandRisk.write, mcpTool: 'move_folder'),
    CommandSpec(id: 'tasks.add', risk: CommandRisk.write, agentTool: 'tasks.add', mcpTool: 'add_task', extensionCall: 'tasks.add', extensionPermission: ExtensionPermission.tasks),
    CommandSpec(id: 'tasks.complete', risk: CommandRisk.write, agentTool: 'tasks.complete', mcpTool: 'set_task_done', extensionCall: 'tasks.complete', extensionPermission: ExtensionPermission.tasksManage),
    CommandSpec(id: 'tasks.update', risk: CommandRisk.write, agentTool: 'tasks.update', mcpTool: 'update_task', extensionCall: 'tasks.update', extensionPermission: ExtensionPermission.tasksManage),
    CommandSpec(id: 'study.replan', risk: CommandRisk.write, agentTool: 'study.replan', extensionPermission: ExtensionPermission.tasksManage),
    CommandSpec(id: 'calendar.addEvent', risk: CommandRisk.write, agentTool: 'calendar.addEvent', mcpTool: 'add_calendar_event', extensionCall: 'calendar.addEvent', extensionPermission: ExtensionPermission.calendarManage),
    CommandSpec(id: 'reminders.add', risk: CommandRisk.write, agentTool: 'reminders.add', mcpTool: 'add_reminder', extensionCall: 'reminders.add', extensionPermission: ExtensionPermission.remindersManage),
    CommandSpec(id: 'clipboard.write', risk: CommandRisk.write, agentTool: 'clipboard.write', extensionCall: 'clipboard.write', extensionPermission: ExtensionPermission.clipboard),
    CommandSpec(id: 'ai.complete', risk: CommandRisk.write, extensionCall: 'ai.complete', extensionPermission: ExtensionPermission.aiUse),
    CommandSpec(id: 'network.fetch', risk: CommandRisk.write, extensionCall: 'network.fetch', extensionPermission: ExtensionPermission.network),
    CommandSpec(id: 'events.emit', risk: CommandRisk.write, extensionCall: 'events.emit', extensionPermission: ExtensionPermission.eventsEmit),

    // ---- Destructive: irreversible overwrite or deletion ----
    CommandSpec(id: 'note.setText', risk: CommandRisk.destructive, mcpTool: 'set_note_text'),
    CommandSpec(id: 'note.deleteText', risk: CommandRisk.destructive, agentTool: 'note.deleteText', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'pages.delete', risk: CommandRisk.destructive, agentTool: 'pages.delete', mcpTool: 'delete_page', extensionCall: 'pages.delete', extensionPermission: ExtensionPermission.pagesEdit),
    CommandSpec(id: 'textBoxes.delete', risk: CommandRisk.destructive, agentTool: 'textBoxes.delete', mcpTool: 'delete_text_box', extensionCall: 'textBoxes.delete', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'images.delete', risk: CommandRisk.destructive, agentTool: 'images.delete', mcpTool: 'delete_image', extensionCall: 'images.delete', extensionPermission: ExtensionPermission.noteWrite),
    CommandSpec(id: 'folders.delete', risk: CommandRisk.destructive, mcpTool: 'delete_folder'),
    CommandSpec(id: 'tasks.remove', risk: CommandRisk.destructive, agentTool: 'tasks.remove', mcpTool: 'delete_task', extensionCall: 'tasks.remove', extensionPermission: ExtensionPermission.tasksManage),
    CommandSpec(id: 'reminders.update', risk: CommandRisk.write, agentTool: 'reminders.update', extensionPermission: ExtensionPermission.remindersManage),
    CommandSpec(id: 'reminders.remove', risk: CommandRisk.destructive, agentTool: 'reminders.remove', mcpTool: 'remove_reminder', extensionCall: 'reminders.remove', extensionPermission: ExtensionPermission.remindersManage),
  ];

  static final Map<String, CommandSpec> _byMcp = {
    for (final c in all)
      if (c.mcpTool != null) c.mcpTool!: c,
  };

  static final Map<String, CommandSpec> _byAgent = {
    for (final c in all)
      if (c.agentTool != null) c.agentTool!: c,
  };

  static final Map<String, CommandSpec> _byExtension = {
    for (final c in all)
      if (c.extensionCall != null) c.extensionCall!: c,
  };

  static CommandSpec? byMcpTool(String name) => _byMcp[name];
  static CommandSpec? byAgentTool(String name) => _byAgent[name];
  static CommandSpec? byExtensionCall(String name) => _byExtension[name];
  static CommandRisk? riskOfMcpTool(String name) => _byMcp[name]?.risk;
}
