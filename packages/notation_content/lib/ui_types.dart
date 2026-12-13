/// The few types of `dart:ui` the note content uses (points, sizes, rectangles, colours, blend modes). In the app they are the real
/// ones of `dart:ui`; in a program without Flutter (a server) they are the copies in `src/ui_types_pure.dart`, which do the same
/// as the real ones (the app's `test/ui_types_parity_test.dart` checks that).
///
/// What picks the copies is `dart:cli`, a library the plain Dart VM has and Flutter's VM (also its builds for phones) and Flutter on
/// the web do not. (The obvious `dart.library.ui` would be right when the program runs, but the analyzer takes the first, default
/// branch of every conditional export whatever the condition says, and the Flutter analyzer has to see the real types: so the real
/// ones are the default. The CI job of this package analyzes it with the copies put in by hand, see `.github/workflows/ci.yml`.)
library;

export 'src/ui_types_flutter.dart' if (dart.library.cli) 'src/ui_types_pure.dart';
