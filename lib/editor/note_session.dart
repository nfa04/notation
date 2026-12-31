import 'dart:async';
import 'dart:math' as math;

import '../models/canvas_models.dart';
import '../models/image_item.dart';
import '../models/undo_stack.dart';
import 'note_doc.dart';
import 'note_saver.dart';
import 'note_undo.dart';

/// A line, a box and a picture together with where each of them was.
typedef RemovedStroke = ({int page, int index, DrawingStroke stroke});
typedef RemovedBox = ({int page, int index, TextBoxWidgetModel box});
typedef RemovedImage = ({int page, int index, ImageItem image});

/// The open note with what can be taken back and how it is written: the ways a change is made to it. Nothing here builds anything; the
/// editor redraws what it has to.
class NoteSession {
  NoteSession(this.doc, this.undo, this.saver, {required void Function() save, required void Function() scheduleSave})
      : _save = save,
        _scheduleSave = scheduleSave;

  final NoteDoc doc;
  final NoteUndo undo;
  final NoteSaver saver;

  /// Writes the note now (see [NoteSaver.save]).
  final void Function() _save;

  /// What the editor does after any change; it comes to [touched].
  final void Function() _scheduleSave;

  /// Something may have changed: it is written shortly after the last change, and looked at for the undo button.
  void touched() {
    saver.changes++; // (the word changes only when something is really written: opening a note asks for saves that find nothing new)
    saver.ctrl.scheduleDebounce(const Duration(milliseconds: 800), _save);
    undo.soon(); // so is what changed that is not a stroke, for the undo button
  }

  /// The lines just written on [page], which are there already, as one step.
  void commitStroke(int page, List<DrawingStroke> lines) => undo.stack.push(UndoStep(
        () => doc.strokes[page]?.removeWhere(lines.contains),
        () => doc.strokes.putIfAbsent(page, () => []).addAll(lines),
      ));

  void _putBack(List<RemovedStroke> removed) {
    final ordered = [...removed]..sort((a, b) => a.index.compareTo(b.index));
    for (final r in ordered) {
      final list = doc.strokes.putIfAbsent(r.page, () => []);
      list.insert(r.index.clamp(0, list.length), r.stroke);
    }
  }

  /// A step that took [removed] (and [boxes] and [images]) away, which are gone already: undone by putting them back.
  void commitRemoval(List<RemovedStroke> removed, {List<RemovedBox> boxes = const [], List<RemovedImage> images = const []}) {
    if (removed.isEmpty && boxes.isEmpty && images.isEmpty) return;
    final copy = List.of(removed), boxCopy = List.of(boxes), imageCopy = List.of(images);
    undo.stack.push(UndoStep(
      () {
        _putBack(copy);
        for (final r in boxCopy..sort((a, b) => a.index.compareTo(b.index))) {
          final list = doc.textBoxes.putIfAbsent(r.page, () => []);
          list.insert(r.index.clamp(0, list.length), r.box);
        }
        for (final r in imageCopy..sort((a, b) => a.index.compareTo(b.index))) {
          final list = doc.images.putIfAbsent(r.page, () => []);
          list.insert(r.index.clamp(0, list.length), r.image);
        }
      },
      () {
        for (final r in copy) {
          doc.strokes[r.page]?.remove(r.stroke);
        }
        for (final r in boxCopy) {
          doc.textBoxes[r.page]?.remove(r.box);
        }
        for (final r in imageCopy) {
          doc.images[r.page]?.remove(r.image);
        }
      },
    ));
  }

  /// One gesture of the eraser, done already: the lines it took ([removed]) and the [pieces] that were left of those it cut.
  void commitErase(List<RemovedStroke> removed, Map<int, List<DrawingStroke>> pieces) {
    if (removed.isEmpty) return;
    if (pieces.values.every((l) => l.isEmpty)) return commitRemoval(removed);
    // one step for the whole gesture: the lines it cut (and took) come back and the pieces go, or the other way round
    undo.stack.push(UndoStep(
      () {
        for (final e in pieces.entries) {
          doc.strokes[e.key]?.removeWhere(e.value.contains);
        }
        _putBack(removed);
      },
      () {
        final at = <int, int>{}; // (the pieces go where the first of the lines they came from was)
        for (final r in removed) {
          at[r.page] = math.min(at[r.page] ?? r.index, r.index);
          doc.strokes[r.page]?.remove(r.stroke);
        }
        for (final e in pieces.entries) {
          final list = doc.strokes.putIfAbsent(e.key, () => []);
          list.insertAll((at[e.key] ?? list.length).clamp(0, list.length), e.value);
        }
      },
    ));
  }

  /// Does [change] as one step of its own; [changed] redraws.
  T edit<T>(T Function() change, {required void Function() changed}) {
    undo.flush();
    final result = change();
    changed();
    undo.record();
    _scheduleSave();
    return result;
  }

  /// Does [change], a write that takes a while and may make several steps, and joins them into one with what [after] adds to it. When
  /// [after] says nothing was written, the steps are left as they are.
  Future<T> write<T>(Future<T> Function() change, {required bool Function() after}) async {
    undo.flush();
    final mark = undo.stack.mark;
    final result = await change();
    if (!after()) return result;
    undo.record();
    _scheduleSave();
    undo.stack.joinSince(mark);
    return result;
  }

  /// A change of the others in a live session: it is written, but not a step to take back.
  void applyRemote(void Function() change) {
    change();
    undo.absorb();
    _scheduleSave();
  }
}
