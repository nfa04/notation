import 'startup_loads.dart';

/// Whether a part of the app can be used: it is there, it is still being loaded after the first frame, or it is not, and why. A screen
/// that says something is not set up asks this first, so that it never says so of what is only not read yet.
sealed class Availability {
  const Availability();

  /// [ready] wins; else it is [Loading] while [part] is (null: nothing is loaded late here), and then [Unavailable] with [because].
  factory Availability.of({required bool ready, required Loaded? part, required String Function() because}) {
    if (ready) return const Ready();
    if (part != null && !part.isDone) return const Loading();
    return Unavailable(because());
  }
}

final class Ready extends Availability {
  const Ready();
}

final class Loading extends Availability {
  const Loading();
}

final class Unavailable extends Availability {
  final String because;

  const Unavailable(this.because);
}
