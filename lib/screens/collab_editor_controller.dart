import 'package:flutter/foundation.dart';

import 'package:notation_content/collab/session.dart';

/// The live session as the editor shows it: which session the editor takes part in, what it last told the others (how many were
/// there, which page and sheet is in view) and who reads the handwriting as it was last seen. The editor owns it.
///
/// Who is in the session, which page each has in view and the state of the link are shown by the page frames, the dots beside the
/// page scrollbar and the button for the session; those listen to this and are built when the session says something changed
/// ([changed]), so that somebody else turning to another page builds them and not the whole editor. The ink of the others is
/// painted from the session's own lanes, which have their own repaints.
class CollabEditorController extends ChangeNotifier {
  /// The session this editor takes part in; null when there is none.
  CollabSession? session;

  /// How many were in the session when the view was last told, and the page and sheet last told to the others.
  int announcedPeople = 0;
  int? announcedPage;
  int announcedSheet = 0;

  /// The state the session was in when [CollabEditorController.changed] last heard from it (to say once that it ended).
  SessionState? lastState;

  /// Who reads what as it was last seen (to see when that changes: a host that left, a guest that was left by its host, a guest that
  /// switched its maths check on, a host that can or cannot read formulas).
  (bool, bool, bool) readingHere = (true, false, false);

  /// How many times the session was heard from.
  int version = 0;

  /// The session said something changed: what shows it is built again.
  void changed() {
    version++;
    notifyListeners();
  }
}
