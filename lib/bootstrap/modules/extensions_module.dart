import '../../events/event_bus.dart';
import '../../extensions/extension_service.dart';
import '../../data/settings_repository.dart';
import '../../data/task_repository.dart';

/// The event bus, which holds what happens until the automation rules listen, and the extensions.
class ExtensionsModule {
  final EventBus events;
  final ExtensionService extensions;

  ExtensionsModule._(this.events, this.extensions);

  factory ExtensionsModule({required SettingsRepository settings, required TaskRepository tasks}) {
    // (what happens before the rules are read - a shared page, the start of the app itself - waits for them)
    final events = EventBus()..hold();
    final extensions = ExtensionService(settings.get, settings.set, bus: events, addTask: (title, due) async {
      await tasks.createTask(title, dueDate: due, auto: true);
    });
    return ExtensionsModule._(events, extensions);
  }
}
