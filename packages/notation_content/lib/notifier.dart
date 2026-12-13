/// The little part of Flutter's `foundation` library that the live session uses to tell whoever shows it that something changed
/// (`ChangeNotifier`, `Listenable`, `ValueListenable`). In the app they are Flutter's own classes, so the widgets listen to a session
/// exactly as they always did; in a program without Flutter (a server) they are the small copies in `src/notifier_pure.dart`, which
/// do the same. Picked as `ui_types.dart` is picked, see there for why `dart:cli` decides.
library;

export 'src/notifier_flutter.dart' if (dart.library.cli) 'src/notifier_pure.dart';
