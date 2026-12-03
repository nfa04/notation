import 'dart:async';

import 'package:flutter/foundation.dart';

import '../ink/ink_spelling.dart';
import '../ink/math_marks.dart';

/// What the editor shows of the handwriting reader's work: the marks of the maths check, the underlines of the words that are not
/// spelled right, and the timers and flags that bring them up to date. The editor owns it. (What is read, and when, is
/// `NoteInkReader`'s and the background reader's; this is only what is shown of it.)
///
/// The page tiles and the buttons over a selection listen to it, so that a reading that arrives builds those and not the whole editor.
/// It does not tell the reader anything and does not start the editor's idle wait: that is the reader's own, started by the writing
/// changing (see the editor's `_inkMaybeChanged`), not by anything built.
class InkReaderController extends ChangeNotifier {
  /// The lines of maths that were checked, and who checks.
  final marker = MathMarker();
  List<MathMark> marks = const [];

  /// The words of the handwriting that are not spelled right, and the timer that works them out again soon after a change.
  List<InkMisspelling> spelling = const [];
  Timer? spellTimer;

  /// The misspellings of each block of writing that has been read (by its page, key and text): a reading that arrives checks only
  /// its own block, not the whole note again. Cleared when the dictionaries change.
  final Map<String, List<InkMisspelling>> spellByBlock = {};

  /// Whether the refresh after readings arrived is due at the next frame.
  bool refreshDue = false;

  /// Whether the person hid the chip that says the writing is being read.
  bool chipHidden = false;

  /// The marks of the maths check are looked at again a moment after a change, not at every one.
  Timer? marksTimer;

  /// What the reader last was told about the writing (a stamp of it), to tell it only when the writing is not what it was.
  int seen = 0;

  /// How many times what is shown changed.
  int version = 0;

  /// What is shown of the readings changed (marks, underlines, whether a selection is read): the tiles and the buttons are built again.
  void changed() {
    version++;
    notifyListeners();
  }

  @override
  void dispose() {
    marksTimer?.cancel();
    spellTimer?.cancel();
    super.dispose();
  }
}
